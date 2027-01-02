#!/usr/bin/env python3
"""Source proof for user-only autosave, without opening or writing a diary."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
Q = (APP / "BearyComposerQuote.swift").read_text()
V = (APP / "BearyComposerViewController.swift").read_text()
D = (APP / "BearyComposerDraft.swift").read_text()
P = (APP / "BearyComposerPublish.swift").read_text()

class BookAutosave(unittest.TestCase):
    def test_all_user_entrypoints_share_one_commit(self):
        menu = Q.split("func makeBookMenu()", 1)[1].split("func refreshBookMenu()", 1)[0]
        created = Q.split("func presentCreateBookSheet()", 1)[1].split("func didTapQuotePanelRetry()", 1)[0]
        helper = Q.split("private func commitUserBookSelection", 1)[1].split("func makeBookMenu()", 1)[0]
        self.assertIn("commitUserBookSelection(nil, owner: owner)", menu)
        self.assertIn("commitUserBookSelection(book.id, owner: owner)", menu)
        self.assertIn("commitUserBookSelection(book.id, owner: owner)", created)
        for part in (menu, created):
            self.assertNotRegex(part, r"selectedBookId\s*=(?!=)")
            self.assertNotIn("scheduleDraftSave()", part)
        self.assertIn("guard selectedBookId != bookId else { return }", helper)
        self.assertLess(helper.index("selectedBookId = bookId"), helper.index("scheduleDraftSave()"))
        self.assertLess(helper.index("bookSelectionChanged = true"), helper.index("scheduleDraftSave()"))
        self.assertEqual(helper.count("scheduleDraftSave()"), 1)
        self.assertNotIn("noteLastUsedBook", helper)  # no implicit assignment for the next diary

    def test_existing_autosave_paths_preserve_both_snapshot_fields(self):
        schedule = D.split("func scheduleDraftSave()", 1)[1].split("func showDraftSavingUI()", 1)[0]
        self.assertIn("if isEditMode", schedule)
        self.assertIn("self.saveEditCheckpointNow()", schedule)
        self.assertIn("self.saveDraftNow()", schedule)
        self.assertIn("bookId: selectedBookId", D)
        self.assertIn("bookSelectionChanged: bookSelectionChanged", P)
        self.assertIn("bookId: selectedBookId", P)
        self.assertIn("if bookSelectionChanged { return true }", P)
        self.assertIn("if checkpoint.bookSelectionChanged == true", P)
        self.assertIn("if !hasRealContent", D)
        # Selecting a book alone is still not diary content.
        empty = D.split("var hasRealContent =", 1)[1].split("if !hasRealContent", 1)[0]
        self.assertNotIn("selectedBookId", empty)

    def test_restore_and_old_callbacks_do_not_autosave(self):
        setter = V.split("var selectedBookId: String?", 1)[1].split("var bookSelectionChanged", 1)[0]
        self.assertIn("oldValue != selectedBookId", setter)
        self.assertIn("editorEditVersion += 1", setter)
        self.assertNotIn("scheduleDraftSave()", setter)
        owner_guard = Q.split("private func canAcceptBookSelection", 1)[1].split("private func commitUserBookSelection", 1)[0]
        for token in ("!isClosing", "!isPublishing", "!isDraftExitSaving", "!editOriginFrozen",
                      "!isPublishOriginMismatch()", "!isEditOriginMismatch()", "owner == currentBookMenuOwner()"):
            self.assertIn(token, owner_guard)
        owner = Q.split("private func currentBookMenuOwner", 1)[1].split("private func canAcceptBookSelection", 1)[0]
        self.assertIn("currentAuthEpoch", owner)
        self.assertIn("currentSessionGeneration", owner)
        created = Q.split("func presentCreateBookSheet()", 1)[1].split("func didTapQuotePanelRetry()", 1)[0]
        self.assertIn("draftDocumentIdentity.generation", owner)
        self.assertIn("entryId: editingEntry?.id", owner)
        self.assertIn("let owner = currentBookMenuOwner()", created)
        self.assertIn("commitUserBookSelection(book.id, owner: owner)", created)
        menu = Q.split("func makeBookMenu()", 1)[1].split("func refreshBookMenu()", 1)[0]
        self.assertIn("UIDeferredMenuElement.uncached", menu)
        self.assertIn("let owner = self.currentBookMenuOwner()", menu)
        self.assertIn("completion(self.currentBookMenuActions(owner: owner))", menu)
        helper = Q.split("private func commitUserBookSelection", 1)[1].split("func makeBookMenu()", 1)[0]
        self.assertIn("completeExportState", helper)
        self.assertIn("state.books.contains(where: { $0.id == bookId })", helper)

if __name__ == "__main__":
    unittest.main()
