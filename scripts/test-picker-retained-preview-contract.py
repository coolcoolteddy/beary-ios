#!/usr/bin/env python3
"""Regression wiring for bounded retained album previews. No real images."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]/"ios/App/App"
CROP=(ROOT/"BearyComposerCrop.swift").read_text()
PREP=(ROOT/"BearyNativeImagePrep.swift").read_text()
PICK=CROP.split("func picker(_ picker: PHPickerViewController", 1)[1].split("func fetchOriginalResourceData",1)[0]
# Two actual provider-based album branches; camera and explicit crop unchanged.
class PickerPreviewContract(unittest.TestCase):
    def test_both_picker_branches_prepare_bounded_preview_before_binding(self):
        branches=PICK.split("func startUpload",1)[0]
        self.assertEqual(branches.count("BearyImagePrep.preparePickerPreview(image)"), 2)
        self.assertEqual(branches.count("self?.installPickerPreview(preview, item: item"), 2)
        self.assertNotIn("item.imageView.image = image", branches)
        body=PREP.split("func preparePickerPreview",1)[1].split("func dataURL",1)[0]
        self.assertIn("autoreleasepool",body)
        self.assertIn("BearyPickerPreviewBudget.decodePreparedJPEG(full.data)",body)
        self.assertIn("jpegData(image, maxSide: 1600, quality: 0.92)",body)
        self.assertIn("thumbData(image, maxSide: 480)",body)
    def test_original_and_live_resource_routes_unchanged(self):
        self.assertIn("fetchOriginalPhotoResource(photoResource)",PICK)
        self.assertIn("fetchOriginalFile(provider: provider)",PICK)
        self.assertIn("readAssetResource(videoResource, maxBytes: BearyLivePhoto.maxVideoBytes)",PICK)
        self.assertIn("videoDataByStrippingLocation",PICK)
        self.assertIn("applyOriginalData(fetchedData",PICK)
        self.assertIn("insertImageItem(item)",PICK)
    def test_preview_never_overwrites_reused_or_cropped_item(self):
        install=CROP.split("func installPickerPreview",1)[1].split("func picker",1)[0]
        for proof in ("imageItems.contains(where: { $0 === item })", "item.localFile == nil", "scope.permits(current: currentPickerPreviewScope()", "item.imageView.image == nil"):
            self.assertIn(proof,install)
        self.assertIn("item.imageView.image = preview",install)
    def test_preview_failure_does_not_mark_confirmed_local_media_failed(self):
        mode=CROP.split("func applyUploadMode",1)[1].split("func startOriginalUpload",1)[0]
        self.assertLess(mode.index("if settlePickerLocalImage(item)"),mode.index("markFailed(item)"))
        settle=CROP.split("func settlePickerLocalImage",1)[1].split("func installPickerPreview",1)[0]
        self.assertIn("item.localFile != nil",settle)
        self.assertIn("recoverPickerLocalPreview(item)",settle)
        self.assertNotIn("markFailed",settle)
        retry=CROP.split("func recoverPickerLocalPreview",1)[1].split("func settlePickerLocalImage",1)[0]
        for proof in ("scope.permits(current: self.currentPickerPreviewScope()", "item.localFile == name", "item.imageView.image == nil", "item.localPreviewRequest == request"):
            self.assertIn(proof,retry)
        self.assertIn("BearyDraftImageStore.boundedPreparedPreview(fullName: name)",retry)
        self.assertNotIn("markFailed",retry)
        tap=(ROOT/"BearyComposerText.swift").read_text().split("func activateImageItem",1)[1].split("func openImagePreview",1)[0]
        self.assertIn("!item.failed, item.imageView.image == nil, item.localFile != nil",tap)
        self.assertIn("recoverPickerLocalPreview(item",tap)
    def test_fresh_local_scope_not_blocked_by_network_or_opening_epoch(self):
        scope=CROP.split("func currentPickerPreviewScope",1)[1].split("func recoverPickerLocalPreview",1)[0]
        self.assertIn("isLocalDataClearRunning",scope)
        self.assertIn("editDocumentClearIsCurrent, let ticket = editDocumentClearTicket",scope)
        self.assertNotIn("captureLocalMutation()",scope)
        self.assertNotIn("currentClearEpoch",scope)
        self.assertNotIn("videoPreviewOriginClearEpoch",scope)
        self.assertNotIn("identityResolved",scope)
        self.assertNotIn("cloudSessionExpired",scope)
        self.assertNotIn("authUnknown",scope)
    def test_album_ticket_is_bound_before_presentation_and_no_fresh_scope_on_return(self):
        media=(ROOT/"BearyComposerMedia.swift").read_text()
        clear=(ROOT/"BearySettingsViewControllerDelete.swift").read_text()
        scene=(ROOT/"SceneDelegate.swift").read_text()
        bind=media.split("func bindVideoPicker",1)[1].split("func consumeVideoPicker",1)[0]
        consume=media.split("func consumeVideoPicker",1)[1].split("func cancelVideoPicker",1)[0]
        self.assertIn("includeLocalPreviewScope: controller is PHPickerViewController",bind)
        self.assertIn("includeLocalPreviewScope: controller is PHPickerViewController",consume)
        self.assertIn("let pickerPreviewScope = presentation.localPreviewScope",PICK)
        self.assertIn("pickerPreviewScope == currentPickerPreviewScope()",PICK)
        self.assertLess(PICK.index("pickerPreviewScope == currentPickerPreviewScope()"),PICK.index("for result in results"))
        self.assertNotIn("let pickerPreviewScope = currentPickerPreviewScope()",PICK)
        self.assertEqual(PICK.count("item.pickerPreviewOriginScope = pickerPreviewScope"),2)
        retry=CROP.split("func recoverPickerLocalPreview",1)[1].split("func settlePickerLocalImage",1)[0]
        self.assertEqual(retry.count("item.pickerPreviewOriginScope.map({ $0 == scope })"),2)
        # D22 and Settings use the same actual running flag, not the durable
        # unresolved marker that blocks *remote* admission after failure.
        d22=scene.split("func performClearLocalForICloudGate",1)[1].split("static var chrome",1)[0]
        self.assertIn("performClearLocalDataShared(intent:",d22)
        self.assertEqual(clear.count("let failures = clearSingleBucketLocalData()"),1)
        self.assertIn("isLocalDataClearRunning: Bool { BearyClearLocalDataState.isRunning }",clear)
        actual=clear.split("func performClearLocalDataShared",1)[1].split("func clearSingleBucketLocalData",1)[0]
        self.assertLess(actual.index("isRunning = true"),actual.index("clearSingleBucketLocalData()"))
        self.assertLess(actual.index("clearSingleBucketLocalData()"),actual.index("isRunning = false"))
        scope=CROP.split("func currentPickerPreviewScope",1)[1].split("func recoverPickerLocalPreview",1)[0]
        self.assertNotIn("hasUnresolved",scope)
        self.assertNotIn("BearyDraftExchangeOwner",scope)
    def test_album_disk_and_receipt_use_original_shared_ticket(self):
        self.assertEqual(PICK.count("Self.admittedPickerMediaWrite(pickerPreviewScope)"), 3)
        self.assertEqual(PICK.count("pickerScope: pickerPreviewScope, accountId: pickAccountId"), 2)
        self.assertNotIn("BearyDraftImageStore.deletePair(", PICK.split("func startUpload",1)[0])
        self.assertIn("let pickAccountId = BearyDraftStore.currentAccountId",PICK)
        self.assertEqual(PICK.count("let pickAccountId = BearyDraftStore.currentAccountId"), 1)
        wrapper=CROP.split("func admittedPickerMediaWrite",1)[1].split("func picker",1)[0]
        self.assertEqual(wrapper.count("withLocalMutation(scope.localMutationTicket)"), 2)
        orig=CROP.split("func applyOriginalData",1)[1].split("func presentPlusPage",1)[0]
        self.assertIn("Self.admittedPickerMediaWrite(pickerScope)",orig)
        self.assertIn("accountId: accountId",orig)
        self.assertIn("item.localFile == stillName",orig)
        self.assertIn("pickerScope == self.currentPickerPreviewScope(allowBusyCompletion: true)",orig)
        self.assertNotIn("captureLocalMutation",PICK.split("func startUpload",1)[0])
        self.assertGreaterEqual(PICK.count("pickerPreviewScope == self.currentPickerPreviewScope(allowBusyCompletion: true)"), 10)
        actual=(ROOT/"BearyDraftStoreAsync.swift").read_text().split("func performAdmittedAsyncMutation",1)[1].split("func deleteAsync",1)[0]
        self.assertLess(actual.index("writeLock.lock()"),actual.index("acceptsLocalMutation(ticket)"))
        self.assertLess(actual.index("let success = mutation()"),actual.rindex("acceptsLocalMutation(ticket)"))
if __name__=="__main__":unittest.main()
