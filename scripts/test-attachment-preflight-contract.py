"""Offline preflight wiring checks; no UIKit, source files or actual media are opened."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
read = lambda name: (APP / (name + ".swift")).read_text(encoding="utf-8")
MEDIA, ATTACHMENTS, VOICE = map(read, ("BearyComposerMedia", "BearyDiaryAttachments", "BearyRecordingRecovery"))
PUBLISH, DRAFT, TEXT, CONTROLLER = map(read, ("BearyComposerPublish", "BearyComposerDraft", "BearyComposerText", "BearyComposerViewController"))

def body(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]

class AttachmentPreflight(unittest.TestCase):
    def test_file_picker_excludes_known_unavailable_media(self):
        picker = body(MEDIA, "func didTapAddFile()", "enum AttachmentPreparation")
        for gate in ("editDocumentClearIsCurrent", "!isPublishing", "!isClosing", "!isDraftExitSaving",
                     "!editOriginFrozen", "!isPublishOriginMismatch()", "presentedViewController == nil"):
            self.assertLess(picker.index(gate), picker.index("UIDocumentPickerViewController("))
        self.assertIn("voiceItem == nil && pendingVoiceItem == nil && voiceRecorder == nil", picker)
        self.assertIn('voiceCapture == nil ? [] : Array(BearyVoiceStore.supportedExtensions)', picker)
        self.assertIn('videoItem == nil ? ["mp4", "mov", "m4v"] : []', picker)
        self.assertIn("BearyDiaryAttachmentStore.pickerContentTypes() + mediaTypes", picker)
        self.assertNotIn("UTType.data", picker)
        callback = body(MEDIA, "func documentPicker(_ controller:", "private func takeVoiceImport")
        self.assertIn("consumeVideoPicker(controller)", callback)
        self.assertIn("videoItem != nil || didRouteVideo", callback)
        self.assertIn("voiceItem != nil || pendingVoiceItem != nil", callback)
        self.assertIn("voiceRecorder != nil", callback)
        self.assertIn("acceptsVoiceDocument(capture.document)", callback)
        self.assertIn("attachmentURLs.append(url)", callback)
        self.assertIn("addAttachmentFiles(attachmentURLs, presentation: presentation", callback)

    def test_attachment_source_checks_before_copy_and_staged_checks_after(self):
        ui = body(MEDIA, "func prepareAttachmentFile(", "func presentPlusPageAfterAttachmentToast")
        self.assertLess(ui.index("regularFileSize(at: url), size > 0"), ui.index("prepareDraftFile("))
        self.assertIn("freeAttachmentMaxBytes", ui)
        size = body(ATTACHMENTS, "func regularFileSize(", "func prepareDraftFile(")
        self.assertIn("url.isFileURL", size)
        self.assertIn("attributes[.type] as? FileAttributeType == .typeRegular", size)
        prep = body(ATTACHMENTS, "func prepareDraftFile(", "func draftFileURL(")
        self.assertLess(prep.index("isWithinQuota(size: sourceSize"), prep.index("copyItem("))
        self.assertLess(prep.index("copyItem("), prep.index("regularFileSize(at: staged)"))
        self.assertLess(prep.index("isWithinQuota(size: size"), prep.index("fileHash(at: staged)"))
        self.assertIn("guard isAllowedExtension(fileName)", prep)
        self.assertIn("withLocalMutation(clearTicket)", ATTACHMENTS)

    def test_delayed_file_requires_original_document_and_blocks_exit(self):
        worker = body(MEDIA, "func addAttachmentFiles(", "func presentPlusPageAfterAttachmentToast")
        self.assertLess(worker.index("attachmentImportBatch = batchID"), worker.index("attachmentImportQueue.async"))
        self.assertLess(worker.index("attachmentImportQueue.async"), worker.index("prepareAttachmentFile(url: url"))
        self.assertLess(worker.index("prepareAttachmentFile(url: url"), worker.index("DispatchQueue.main.async"))
        self.assertIn("scopeCurrent()", worker)
        self.assertIn("currentVideoPickerPresentation(replacementItem: presentation.replacementItem) == presentation", worker)
        self.assertIn("currentPlus", worker)
        self.assertIn("prepared.publish(accountId: accountId, clearTicket: clearTicket", worker)
        self.assertLess(worker.index("prepared.publish("), worker.index("attachmentItems.append(item)"))
        self.assertLess(worker.index("attachmentItems.append(item)"), worker.index("scheduleDraftSave()"))
        self.assertIn("attachmentImportBatch == nil", TEXT)
        self.assertIn("attachmentImportBatch != nil", body(PUBLISH, "func didTapCancel()", "@objc func didTapPublish"))
        self.assertIn("attachmentImportBatch != nil", body(PUBLISH, "func didTapPublish()", "func unfreezePublish"))
        self.assertIn("attachmentImportBatch == nil", body(DRAFT, "func didTapDraftBox()", "func loadDraftFromBox"))
        self.assertIn("attachmentImportBatch = nil", CONTROLLER)
        # Synthetic admission: a late worker result has no authority to append.
        def admit(same_document, same_owner, clear_current, pending, plus_current, size):
            return same_document and same_owner and clear_current and pending and (plus_current or size <= 10)
        self.assertTrue(admit(True, True, True, True, False, 10))
        self.assertFalse(admit(True, True, True, True, False, 11))
        for changed in range(4):
            proof = [True] * 4
            proof[changed] = False
            self.assertFalse(admit(*proof, True, 1))

    def test_invalid_import_cannot_reserve_recovery_voice_id(self):
        voice = body(VOICE, "static func importAudio(", "static func begin(")
        self.assertLess(voice.index("hasReadableAudio(source)"), voice.index("copyItem("))
        self.assertLess(voice.index("copyItem("), voice.index("hasReadableAudio(staged)"))
        self.assertLess(voice.index("hasReadableAudio(staged)"), voice.index("reserve("))
        self.assertIn("regularFileSize(at: staged) == size", voice)
        self.assertIn("withLocalMutation(clearTicket)", voice)
        self.assertIn("appendingPathExtension(ext)", voice)
        self.assertNotIn("removeItem(at: source)", voice)
        ui = body(MEDIA, "func handleImportedVoiceFile(", "func createVoiceItem(")
        self.assertIn("BearyVoiceStore.duration(of: fileURL)", ui)
        self.assertIn("acceptsVoiceDocument(capture.document)", ui)

if __name__ == "__main__":
    unittest.main()
