#!/usr/bin/env python3
"""Source ordering contracts, not native disk or sync proof."""
import pathlib
import unittest

APP = pathlib.Path(__file__).resolve().parents[1] / "ios/App/App"
STORE = (APP / "BearyDiaryBookStore.swift").read_text()
EDITOR = (APP / "BearyDiaryBookEditViewController.swift").read_text()
CLEAR = (APP / "BearySettingsViewControllerDelete.swift").read_text()
NATIVE = (APP.parent / "BearyCoreTests/BearyDiaryBookStoreTests.swift").read_text()

class Contract(unittest.TestCase):
    def test_staged_bytes_before_one_publication(self):
        body = STORE.split("func commit(name:", 1)[1].split("static func saveEditorBook", 1)[0]
        self.assertLess(body.index("stage(file, data)"), body.index("publish(baseline, state)"))
        self.assertEqual(body.count("publish(baseline, state)"), 1)
        self.assertLess(body.index("publish(baseline, state)"), body.index("didCommit(book)"))
        self.assertIn("load() == state", body)
        self.assertIn("original != nil || lastAttempt == nil || current != nil", body)
        naming = STORE.split("static func versionedCoverFileName", 1)[1].split("private static func loadVerifiedImmutableCover", 1)[0]
        self.assertIn("BearyCrypto.sha256Hex(bookId)", naming)
        self.assertIn("versionedCoverFileName(bookId: bookId, hash: BearyCrypto.sha256Hex(data))", body)
        self.assertIn("current == original || (lastAttempt != nil && current == lastAttempt)", body)

    def test_ui_has_one_real_receipt_and_no_early_save_or_upload(self):
        body = EDITOR.split("@objc private func didTapSave()", 1)[1].split("// MARK: - 自定义封面入口", 1)[0]
        self.assertEqual(body.count("saveEditorBook("), 1)
        for stale in ("createBook(", "renameBook(", "saveCoverImage(", "uploadCoverImageKey("):
            self.assertNotIn(stale, EDITOR)
        self.assertLess(body.index("guard let committed"), body.index("dismiss(animated:"))
        self.assertIn("self.onSaved?(committed)", body)
        self.assertIn("guard let self = self, self.editorOwnerIsCurrent", body)
        self.assertIn("guard !name.isEmpty, !didCommitSave", body)
        for prop in ("editorAccountId", "editorAuthEpoch", "editorSessionGeneration", "editorTransaction.admission"):
            self.assertIn(prop, EDITOR.split("private var editorOwnerIsCurrent", 1)[1].split("@objc private func didTapSave", 1)[0])

    def test_actual_clear_admission_covers_all_shared_calls(self):
        body = CLEAR.split("static func clearSingleBucketLocalData() -> Int", 1)[1]
        self.assertLess(body.index("beginEditorClear()"), body.index("filePrefixes"))
        self.assertIn("defer { BearyDiaryBookStore.endEditorClear() }", body)
        body = STORE.split("static func saveEditorBook", 1)[1].split("static let allThemeRawValues", 1)[0]
        self.assertLess(body.index("editorCommitLock.lock()"), body.index("transaction.commit("))
        self.assertIn("transaction.admission == editorClearGeneration", body)
        self.assertIn("editorClearDepth == 0", body)
        self.assertIn("saveState(accountId: accountId, state: proposed)", body)
        self.assertIn("completeExportState(accountId: accountId) == baseline", body)
        self.assertIn("load: { completeExportState(accountId: accountId) }", body)
        self.assertNotIn("loadStateStrict", body)
        self.assertNotIn("deleteCoverImage", body)
        self.assertIn("ownerIsCurrent()", body)
        stage = STORE.split("private static func stageImmutableCover", 1)[1].split("enum EditorCover", 1)[0]
        self.assertIn("guard isCurrent(), !data.isEmpty", stage)
        self.assertIn("FileManager.default.linkItem", stage)
        self.assertIn("stageImmutableCover(accountId:", body)
        self.assertIn("if isCurrent() { BearyBookSync.shared.noteLocalChange", body)

    def test_cover_intent_persists_across_nested_sheet(self):
        self.assertIn("self == .image || !previousWasCustom", STORE)
        self.assertIn("self.coverIntent.acceptingCustom", EDITOR)
        self.assertIn("self.coverIntent = nextIntent", EDITOR)
        self.assertIn("coverIntent = .theme", EDITOR)
        self.assertNotIn("pendingCoverImageChanged", EDITOR)

    def test_native_fixture_coverage_present(self):
        for name in (
            "testEditorReceiptStagesBeforeSinglePublicationAndKeepsOldImageOnFailure",
            "testEditorRetryAfterUnknownReadbackReusesStableIdentityAndActualUniqueName",
            "testEditorRejectsDeletedOrChangedBookBeforeStaging",
            "testEditorClearAdmissionRejectsOldTransactionWithoutDiskAccess",
            "testEditorUnknownFirstPublicationCannotResurrectAbsentBook",
            "testEditorCoverIntentDoesNotLosePendingImageOnReopen",
            "testEditorOwnerChangeDuringStageOrPublishCannotReportSuccess",
            "testEditorPrimaryProofRejectsMissingPrimaryWithRecoveryRemnants",
        ):
            self.assertIn("func " + name, NATIVE)

if __name__ == "__main__":
    unittest.main()
