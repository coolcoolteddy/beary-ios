#!/usr/bin/env python3
"""Static source + synthetic operation model; no actual paired devices or diary data."""
from pathlib import Path
from dataclasses import dataclass
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App"
WATCH = (ROOT / "BearyWatch/BearyWatchApp.swift").read_text()
SHARED = (ROOT / "BearyWatch/BearyWatchShared.swift").read_text()
BRIDGE = (ROOT / "App/BearyWatchBridge.swift").read_text()
STORE = (ROOT / "App/BearyDraftStoreCRUD.swift").read_text()

@dataclass
class Submission:
    draft: str
    operation: str
    text: str
    token: str
    state: str = "pending"

    def apply(self, draft, operation, token, outcome):
        if (self.draft, self.operation, self.token) != (draft, operation, token):
            return
        self.state = {
            ("pending", "saved"): "saved",
            ("pending", "rejected"): "saveFailed",
            ("deleting", "deleted"): "deleted",
            ("deleting", "rejected"): "deleteFailed",
        }.get((self.state, outcome), self.state)


class Contract(unittest.TestCase):
    def test_watch_text_and_immutable_operation(self):
        send = WATCH.split("func sendDraft(", 1)[1].split("func undoSavedDraft(", 1)[0]
        self.assertIn("let id = UUID().uuidString", send)
        self.assertIn("recordId: recordId, draftId: id, text: content", send)
        self.assertIn("self.recordId == recordId && self.text == text", SHARED)
        self.assertIn("store.status(recordId: recordId, text: content)", WATCH)
        self.assertNotIn("pendingDraftId", WATCH)
        a = Submission("a","a","first","scope")
        self.assertNotEqual(a.text, "edited")
        b = Submission("b","b","edited","scope")
        b.apply("a","a","scope","saved")
        self.assertEqual(b.state, "pending")
        b.apply("b","b","scope","saved")
        self.assertEqual(b.state, "saved")

    def test_undo_is_separate_operation(self):
        self.assertIn("current.status == .saved, current.sessionToken == draftSessionToken", WATCH)
        self.assertIn("current.operationId = UUID().uuidString", WATCH)
        self.assertIn('"id": current.draftId, "operationId": current.operationId', WATCH)
        self.assertIn('undo["undoToken"] == saved.undoToken', BRIDGE)
        a = Submission("a","ua","first","scope","deleting")
        b = Submission("b","b","next","scope")
        b.apply("a","ua","scope","deleted")
        a.apply("a","ua","scope","deleted")
        self.assertEqual(b.state,"pending")
        self.assertEqual(a.state,"deleted")
        self.assertEqual(b.text,"next")

    def test_scope_and_legacy_fail_closed(self):
        for term in ("currentSessionGeneration","currentAuthEpoch","purgeGeneration(forAccountId:",
                     "BearyCloudKitCheckpointStore.currentClearEpoch","request[\"sessionToken\"] == scope.token"):
            self.assertIn(term, BRIDGE)
        self.assertIn("draftProtocolVersion == BearyWatchShared.draftProtocolVersion", WATCH)
        self.assertNotIn("decoded.lastAckDraftId", WATCH)
        self.assertIn("next.submission?.sessionChanged()", WATCH)
        self.assertIn("watch.update_phone_for_draft", WATCH)
        for key in ("draftOperationKey", "deleteDraftOperationKey"):
            self.assertIn("BearyWatchShared." + key, WATCH)
            self.assertIn("BearyWatchShared." + key, BRIDGE)
        self.assertNotIn("BearyWatchShared.draftKey", BRIDGE)
        self.assertNotIn("BearyWatchShared.deleteDraftKey", BRIDGE)
        a = Submission("a","a","keep","new")
        a.apply("a","a","old","saved")
        self.assertEqual(a.state,"pending")

    def test_actual_disk_receipts_lock_and_fingerprint(self):
        save = STORE.split("static func saveWatchDraft(", 1)[1].split("static func deleteWatchDraft(", 1)[0]
        delete = STORE.split("static func deleteWatchDraft(", 1)[1].split("static func recordCommittedEntry(", 1)[0]
        for fn in (save, delete):
            self.assertIn("writeLock.lock()", fn)
            self.assertIn("defer { writeLock.unlock() }", fn)
            self.assertEqual(fn.count("completeExportDrafts(forAccount: accountId)"), 2)
            self.assertIn("publicationFingerprint", fn)
            self.assertIn("updatedAt", fn)
            self.assertIn("committedReceipt == nil", fn)
            self.assertIn("isCurrent()", fn)
        self.assertIn("guard mayCreate else { return .uncertain }", save)
        self.assertIn("guard !mayCreate, matching.count == 1", save)
        self.assertIn("case .notStarted:", BRIDGE)
        self.assertIn("attempt.mayCreate = false", BRIDGE)
        self.assertIn("attempt.expected == expected, attempt.contentDigest == contentDigest", BRIDGE)
        self.assertIn("delete(draftId: id, forAccount: accountId, matchingFingerprint: proof.fingerprint)", delete)
        self.assertIn("!after.contains(where: { $0.draftId == id })", delete)
        self.assertNotIn("BearyDraftStore.loadAll(forAccount: accountId).contains", BRIDGE)

    def test_context_replay_and_privacy_fields(self):
        self.assertIn("draftReceipts.firstIndex(where: { $0.operationId == operation })", BRIDGE)
        self.assertIn("self.draftReceipts.remove(at: index)", BRIDGE)
        self.assertIn("self.draftReceipts.append(previous)", BRIDGE)
        self.assertIn("if previous.outcome != .rejected", BRIDGE)
        self.assertIn("draftReceipts?.first(where: { $0.operationId == operationId })", WATCH)
        self.assertIn("draftReceipts.suffix(32)", BRIDGE)
        dto = SHARED.split("struct BearyWatchDraftReceipt",1)[1].split("struct BearyWatchDraftSubmission",1)[0]
        for field in ("operationId","draftId","outcome","undoToken"):
            self.assertIn(field,dto)
        for field in ("accountId","content","fingerprint","updatedAt"):
            self.assertNotIn(field,dto)
        self.assertIn("static let snapshotVersion = 2",SHARED)

    def test_protected_local_editor_before_transfer(self):
        persistence = WATCH.split("private enum BearyWatchDraftPersistence",1)[1].split("final class BearyWatchStore",1)[0]
        for guard in ("applicationSupportDirectory", "isExcludedFromBackup = true",
                      ".atomic, .completeFileProtection", "return written == bytes",
                      "case loaded(BearyWatchDraftEditorState), missing, unavailable"):
            self.assertIn(guard, persistence)
        enqueue = WATCH.split("private func enqueue(",1)[1].split("private func markUnconfirmed(",1)[0]
        self.assertLess(enqueue.index("guard persist(next)"), enqueue.index("session.transferUserInfo"))
        self.assertIn("session.outstandingUserInfoTransfers", enqueue)
        self.assertIn("frozen.deadline", enqueue)
        self.assertIn("editor = saved; loadedDraft = true; draftReadBlocked = false", WATCH)
        self.assertIn("case .unavailable:\n                draftReadBlocked = true", WATCH)
        self.assertIn("current.sessionToken != token", WATCH)
        self.assertIn("guard delay > 0, delay <= Self.receiptTimeout", WATCH)
        self.assertIn("private static let receiptTimeout: TimeInterval = 30", WATCH)
        self.assertIn("var current = unresolvedSubmission", WATCH)
        self.assertIn("sessionInvalidated", SHARED)
        self.assertIn("(.saveFailed, .saved)", SHARED)

    def test_single_durable_unresolved_slot_fences_replacement(self):
        send = WATCH.split("func sendDraft(", 1)[1].split("private func enqueueSave(", 1)[0]
        self.assertIn("unresolvedSubmission == nil", send)
        enqueue = WATCH.split("private func enqueue(",1)[1].split("private func markUnconfirmed(",1)[0]
        self.assertIn("guard editor.permitsEnqueue(submission) else { return }", enqueue)
        self.assertIn("existing.requiresResolution", SHARED)
        for match in ("candidate.operationId == existing.operationId", "candidate.draftId == existing.draftId",
                      "candidate.text == existing.text", "candidate.sessionToken == existing.sessionToken"):
            self.assertIn(match, SHARED)
        retry = WATCH.split("func retryUnconfirmedOperation()",1)[1].split("func abandonUnconfirmedOperation(",1)[0]
        self.assertIn("var current = unresolvedSubmission", retry)
        self.assertNotIn("UUID()", retry)
        abandon = WATCH.split("func abandonUnconfirmedOperation(",1)[1].split("private func enqueue(",1)[0]
        self.assertIn("current.operationId == id", abandon)
        self.assertIn("next.submission = nil", abandon)
        self.assertNotIn("next.text =", abandon)
        self.assertIn("persist(next, preserveExistingOnFailure: true)", abandon)
        self.assertLess(abandon.index("persist(next"), abandon.index("transfer.cancel()"))
        self.assertIn(".confirmationDialog", WATCH)
        self.assertIn("if let unresolved = store.unresolvedSubmission", WATCH)
        # Model current editing content and frozen previous submission as
        # two different persisted fields. Retry cannot replace the old UUID.
        old = Submission("old", "old", "frozen text", "scope", "pending")
        editor_text = "new edited text"
        new = Submission("new", "new", editor_text, "scope")
        def permits(existing, candidate):
            if existing.state in ("saved", "deleted"): return True
            return (existing.draft, existing.operation, existing.text, existing.token) == (
                    candidate.draft, candidate.operation, candidate.text, candidate.token)
        self.assertFalse(permits(old, new))
        self.assertTrue(permits(old, old))
        old.apply("old", "old", "scope", "saved")
        self.assertEqual(editor_text, "new edited text")
        self.assertTrue(permits(old, new))

    def test_synthetic_retry_after_receipt_eviction_or_unknown_write(self):
        # A confirmed reply is moved back into the latest context rather than
        # writing again. An uncertain attempted write may only verify the
        # same existing record, never create it after deletion.
        receipts = [str(i) for i in range(40)]
        original = receipts.pop(receipts.index("0"))
        receipts.append(original)
        self.assertIn("0", receipts[-32:])
        def decision(may_create, exists_exact):
            if exists_exact:
                return "confirm" if not may_create else "reject"
            return "create" if may_create else "preserve-text"
        self.assertEqual(decision(False, False), "preserve-text")
        self.assertEqual(decision(False, True), "confirm")
        self.assertEqual(decision(True, False), "create")
        self.assertEqual(decision(True, True), "reject")

if __name__ == "__main__":
    unittest.main()
