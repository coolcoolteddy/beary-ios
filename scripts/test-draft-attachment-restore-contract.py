#!/usr/bin/env python3
"""The app-only restore path has no authority to collect draft documents."""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    code = (APP / f"Beary{name}.swift").read_text(encoding="utf-8")
    return re.sub(r"//[^\n]*", "", code)


def body(name, signature):
    code = source(name)
    start = code.index(signature)
    return code[start:code.index("\n    }", start)]


def ordered(code, *fragments):
    pos = 0
    for fragment in fragments:
        pos = code.index(fragment, pos) + len(fragment)


class DraftAttachmentRestore(unittest.TestCase):
    def test_restore_only_sweeps_images_and_video(self):
        restore = body("ComposerDraft", "func restoreDraft()")
        self.assertNotRegex(restore, r"AttachmentStore|draftDirectory|removeItem|deleteDraftFile")
        ordered(restore, "let ticket = editDocumentClearTicket", "BearyDraftStore.ioQueue.async",
                "withLocalMutation(ticket,", "loadAllResult(forAccount: restoreAccountId)",
                "case .success(let allDrafts)", "guard let draft = allDrafts.first, draft.hasContent",
                "withLocalMutation(ticket)", "withStrictReferencedLocalFiles(forAccount: restoreAccountId)",
                "BearyDraftImageStore.sweep(keeping: referenced, accountId: restoreAccountId)",
                "DispatchQueue.main.async", "self.editDocumentClearIsCurrent",
                "self.draftDocumentIdentity.matches", "self.editorEditVersion == restoreBaselineVersion",
                "self.replaceDraftDocument(with: draft")
        self.assertEqual(restore.count(".sweep("), 1)

    def test_remove_the_unproven_delete_primitive_itself(self):
        store = source("DiaryAttachments")
        self.assertNotRegex(store, r"\bfunc\s+sweep\b|sweepGracePeriod")
        self.assertIn('draftDirectoryName = "beary_draft_attachments"', store)
        self.assertIn(r'"\(draftDirectoryName)_-1"', body("DiaryAttachments", "func draftDirectory("))
        images = source("DraftImageStore")
        self.assertIn('directoryName = "beary_draft_images"', images)
        self.assertNotIn("draft_attachments", images)
        self.assertNotIn("draftDirectory(", images)

    def test_strict_inventory_and_existing_locks(self):
        ordered(body("DraftStore", "func withLocalMutation<"), "localMutationLock.lock()",
                "ticket.generation == localMutationGeneration", "admittedLocalMutations += 1",
                "localMutationLock.unlock()", "defer", "admittedLocalMutations -= 1", "return work()")
        ordered(body("DraftStoreCRUD", "func withStrictReferencedLocalFiles("), "writeLock.lock()",
                "defer { writeLock.unlock() }", "completeExportDrafts(", "strictPhysicalReferences(",
                "else { return }", "body(referenced)")
        ordered(body("DraftImageStore", "func sweep(keeping referencedFullNames: Set<String>, accountId:"),
                "directory(forAccount:", "mediaLeases.referencedNames", "sweepCandidates(",
                "mediaLeases.withUnleasedFiles", "delete(name, accountId:")

    def test_import_precedes_durable_ownership(self):
        ordered(body("DiaryAttachments", "func saveDraftFile("), "acceptsLocalMutation(clearTicket)",
                "prepareDraftFile(sourceURL: sourceURL", "prepared.publish(accountId: accountId,clearTicket: clearTicket)")
        ordered(body("DiaryAttachments", "func prepareDraftFile("), "copyItem(at: sourceURL",
                "isWithinQuota(", "fileHash(at: staged)", "return PreparedDraftFile(staged,BearyDiaryAttachment(")
        ordered(body("DiaryAttachments", "func publish(accountId: Int?,clearTicket:"),
                "withLocalMutation(clearTicket)", "draftDirectory(", "RENAME_EXCL",
                "BearyPeoplePublicationFence.shared.installRefetch(", "authorized: authorized,install: install",
                "guard authorized()", "moveItem(at: staged,to: dest)", "return item")
        ordered(body("ComposerMedia", "func addAttachmentFiles("), "let clearTicket = editDocumentClearTicket",
                "attachmentImportQueue.async", "prepareAttachmentFile(", "DispatchQueue.main.async",
                "prepared.publish(", "clearTicket: clearTicket", "guard stillCurrent(editor)",
                "attachmentItems.append(item)", "scheduleDraftSave()")
        ordered(body("ComposerDraft", "func scheduleDraftSave()"), "timer.arm(now: now)", "if isEditMode",
                "self.saveEditCheckpointNow()")
        ordered(source("ComposerPublish"), "attachments: attachmentItems", "attachmentOriginals: originalAttachments",
                "let checkpoint = buildEditCheckpoint", "let ticket = editDocumentClearTicket",
                "BearyDraftStore.ioQueue.async", "performAdmittedAsyncMutation(ticket: ticket)",
                "saveEditCheckpoint(checkpoint", "checkpoint.attachmentOriginals { originalAttachments = before }",
                "attachmentItems = attachments")

    def test_keep_deliberate_deletes_and_failed_publish_retry(self):
        ordered(body("ComposerMedia", "func commitPendingAttachmentRemoval()"), "if !pending.wasOriginal",
                "BearyDiaryAttachmentStore.deleteDraftFile(pending.item")
        ordered(body("DraftStoreCRUD", "func delete(draftId: String, forAccount accountId:"),
                "files: .live(accountId)", "removeAttachments: { BearyDiaryAttachmentStore.deleteDraftFiles($0, accountId: accountId)")
        deletion = body("DraftStoreCRUD", "func delete(draftId: String, matchingFingerprint: String?, files:")
        ordered(deletion, "guard files.retire(", "let doomedAttachments", "if kept.isEmpty {",
                "try FileManager.default.removeItem(at: url)", "files.committed()", "removeAttachments(doomedAttachments)",
                "let ok = saveAll(kept", "if ok {", "removeAttachments(doomedAttachments)")
        self.assertEqual(deletion.count("removeAttachments("), 2)
        ordered(source("ComposerPublish"), "let attachments = copyRequested ? nil :", "prepareEditAttachments(",
                "let assembled = assembled, (copyRequested || attachments != nil)", "self.failEditSave()",
                "if let attachments, !copyRequested", "if copyRequested {", "saveConflictCopy(proposed: updated",
                "return", "guard let attachments else { failEditSave(); return }",
                "commitPreparedEditAttachments(attachments)", "guard complete, attemptIsCurrent() else",
                "if editConflict {", "saveEditCheckpointNow", "if saved { self.presentEditConflictCopy(",
                "self.failEditSave()", "return", "self.finishCommittedEditAttachments()")
        ordered(source("PublishCenter"), "adoptDraftAttachments(", "guard success else { return false }",
                "BearyDraftStore.delete(draftId:")
        ordered(body("DraftStore", "func clearExplicitLocalBucketDraftFiles()"), "writeLock.lock()",
                '"beary_draft_attachments_-1"', "removeItem(")


if __name__ == "__main__":
    unittest.main()
