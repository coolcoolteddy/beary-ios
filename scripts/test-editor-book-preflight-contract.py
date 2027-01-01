"""Source ordering and synthetic admission cases. No real notebooks or writes."""
from pathlib import Path
from itertools import product
import json
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SOURCE = (APP / "BearyComposerPublish.swift").read_text(encoding="utf-8")
EDIT = SOURCE.split("private func commitEditSave(", 1)[1].split("// MARK: - 编辑媒体组装", 1)[0]


class BookPreflight(unittest.TestCase):
    def test_refuse_before_any_published_change(self):
        ordered = (
            "let writeBook = bookSelectionChanged",
            "runDiaryDiskWriteResult(",
            "let admitsEdit = {",
            "if writeBook {",
            "BearyDiaryBookStore.completeExportState(accountId: bucketAccountId)",
            "bookId.map({ id in catalog.books.contains { $0.id == id } }) ?? true",
            "bookUnavailable = true",
            "return false",
            "guard admitsEdit() else { return false }",
            "BearySnapshotCache.recordLocalSnapshotVerified(",
            "BearyCommitCompletion.run(primary:",
            "BearyEntrySyncStore.upsertEntry(",
            "!writeBook || BearyDiaryBookStore.assign(",
        )
        at = 0
        for marker in ordered:
            at = EDIT.index(marker, at) + len(marker)
        preflight = EDIT.split("if writeBook {", 1)[1].split("BearySnapshotCache.recordLocalSnapshotVerified", 1)[0]
        self.assertNotIn("loadStateStrict(", preflight)
        self.assertNotIn("saveState(", preflight)
        self.assertNotIn("assign(", preflight)

    def test_checkpoint_and_copy(self):
        self.assertIn("if bookUnavailable && attemptIsCurrent()", EDIT)
        self.assertIn('self.failEditSave(message: NSLocalizedString("composer.edit.book_unavailable"', EDIT)
        failure = SOURCE.split("private func failEditSave(", 1)[1].split("\n    }", 1)[0]
        self.assertLess(failure.index("saveEditCheckpointNow()"), failure.index("showAlert(message: message ??"))
        self.assertIn("isEditOriginMismatch()", failure)
        catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))
        locales = catalog["strings"]["composer.edit.book_unavailable"]["localizations"]
        for lang in ("en", "zh-Hans"):
            self.assertTrue(locales[lang]["stringUnit"]["value"].strip())

    def test_synthetic_contract(self):
        for changed, choice, books, active in product((True, False), (None, "A", "B"),
                                                     (None, (), ("A",)), (True, False)):
            allowed = active and (not changed or (books is not None and (choice is None or choice in books)))
            if not active:
                self.assertFalse(allowed)
            elif not changed:
                self.assertTrue(allowed)
            elif books is None:
                self.assertFalse(allowed)
            elif choice is None:
                self.assertTrue(allowed)
            else:
                self.assertEqual(allowed, books == ("A",) and choice == "A")


if __name__ == "__main__":
    unittest.main()
