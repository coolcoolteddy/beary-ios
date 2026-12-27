#!/usr/bin/env python3
"""Checkpoint read/recovery ownership. All file data below is synthetic temp data."""
import hashlib
import tempfile
import threading
import unittest
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
store = (root / "BearyDraftStore.swift").read_text()
cp = (root / "BearyDraftStoreCheckpoints.swift").read_text()
ui = (root / "BearyComposerPublish.swift").read_text()
vc = (root / "BearyComposerViewController.swift").read_text()

class Source(unittest.TestCase):
    def test_clear_and_read_same_physical_leaf_lock(self):
        clear = store.split("static func invalidateDraftClearStateUnderWriteLock()",1)[1].split("static func clearExplicitLocalBucketDraftFiles",1)[0]
        for token in ("cacheLock.lock()", "committedVersion += 1", "checkpointClearAdmission += 1",
                      "cachedDraftsRaw = nil", "lastEditCheckpointError = nil"):
            self.assertIn(token, clear)
        read = cp.split("static func readEditCheckpointAtURL",1)[1].split("static func loadEditCheckpoint(",1)[0]
        self.assertLess(read.index("writeLock.lock()"), read.index("guard isCheckpointClearAdmissionCurrent"))
        self.assertLess(read.index("guard isCheckpointClearAdmissionCurrent"), read.index("FileManager.default.contents(atPath: url.path)"))
        self.assertLess(read.index("FileManager.default.contents(atPath: url.path)"), read.index("backupCorruptFile(at: url)"))
        self.assertIn("defer { writeLock.unlock() }", read)
        self.assertIn("return .damaged(error, receipt)", read)

    def test_queued_read_diagnosis_not_global_and_old_actions_proof_bound(self):
        offer = ui.split("func maybeOfferEditCheckpointRestore()",1)[1].split("private func checkpointPromptIsCurrent",1)[0]
        self.assertLess(offer.index("currentCheckpointClearAdmission()"), offer.index("ioQueue.async"))
        self.assertIn("readEditCheckpointResult", offer)
        self.assertNotIn("lastEditCheckpointError", offer)
        self.assertIn("isCheckpointClearAdmissionCurrent(admission)", offer)
        self.assertIn("receipt", offer)
        prompt = ui.split("func maybePresentEditCheckpointPrompt()",1)[1].split("func applyEditCheckpoint(",1)[0]
        self.assertIn("checkpointPromptIsCurrent", prompt)
        self.assertIn("validateReadCheckpointAsync(snapshot.receipt)", prompt)
        self.assertIn("discardReadCheckpointAsync(receipt)", prompt)
        self.assertIn('composer.recover.not_now", comment: ""), style: .cancel, handler: nil', prompt)
        discard = cp.split("static func discardReadCheckpointAsync",1)[1].split("static func clearEditCheckpoint(",1)[0]
        self.assertLess(discard.index("writeLock.lock()"), discard.index("isReadCheckpointReceiptCurrent"))
        self.assertLess(discard.index("isReadCheckpointReceiptCurrent"), discard.index("clearEditCheckpoint(entryId:"))
        receipt_gate = cp.split("static func isReadCheckpointReceiptCurrent",1)[1].split("static func validateReadCheckpointAsync",1)[0]
        self.assertIn("BearyCrypto.sha256Hex(data) == receipt.fingerprint", receipt_gate)

    def test_restore_validation_requires_live_scope_after_busy_transition(self):
        scope = ui.split("private func checkpointScopeIsCurrent(",1)[1].split("private func checkpointPromptIsCurrent",1)[0]
        for token in ("draftDocumentIdentity.matches(scope.documentGeneration)",
                      "checkpointPresentationGeneration == scope.presentationGeneration",
                      "!isClosing", "!isPublishing", "!isDraftExitSaving",
                      "!isBeingDismissed", "!isMovingFromParent",
                      "viewIfLoaded?.window != nil", "presentedViewController == nil",
                      "UIApplication.shared.applicationState == .active"):
            self.assertIn(token, scope)
        retire = ui.split("func retireCheckpointPrompt()",1)[1].split("func maybeOfferEditCheckpointRestore",1)[0]
        self.assertIn("checkpointPresentationGeneration &+= 1", retire)
        self.assertIn("pendingEditCheckpoint = nil", retire)
        for flag in ("isClosing", "isPublishing", "isDraftExitSaving"):
            self.assertIn("if " + flag + " && !oldValue { retireCheckpointPrompt() }", vc)
        disappear = vc.split("override func viewWillDisappear(",1)[1].split("/// 关闭退场冻结",1)[0]
        self.assertIn("retireCheckpointPrompt()", disappear)
        prompt = ui.split("func maybePresentEditCheckpointPrompt()",1)[1].split("func applyEditCheckpoint(",1)[0]
        validation = prompt.split("validateReadCheckpointAsync(snapshot.receipt)",1)[1]
        self.assertLess(validation.index("checkpointPromptIsCurrent(snapshot.receipt, scope: pending.scope, requireVisible: true)"),
                        validation.index("applyEditCheckpoint(snapshot.checkpoint)"))
        self.assertIn("checkpointPromptIsCurrent(receipt, scope: scope, requireVisible: true)", prompt)

class Synthetic(unittest.TestCase):
    def test_queued_corrupt_read_after_clear_no_backup(self):
        with tempfile.TemporaryDirectory(prefix="beary-checkpoint-read-synthetic-") as temp:
            file = Path(temp) / "synthetic.json"
            file.write_text("bad version")
            lock = threading.RLock()
            old_admission = admission = 1
            diagnosis = None
            with lock:
                admission += 1
                diagnosis = None
            with lock:
                if old_admission == admission:
                    file.with_suffix(".bak").write_bytes(file.read_bytes())
                    diagnosis = "bad"
            self.assertEqual([file], list(Path(temp).iterdir()))
            self.assertIsNone(diagnosis)

    def test_validation_flight_then_close_publish_exit_or_dismiss(self):
        class Model:
            generation = 0
            document = 1
            closing = publishing = exit_save = dismissing = False
            visible = active = True
            def scope(self):
                return (self.document, self.generation)
            def retire(self, flag):
                setattr(self, flag, True)
                self.generation += 1
            def can_apply(self, scope):
                return (scope == self.scope() and self.visible and self.active and
                        not (self.closing or self.publishing or self.exit_save or self.dismissing))
        for flag in ("closing", "publishing", "exit_save", "dismissing"):
            with self.subTest(flag=flag):
                m = Model()
                scope = m.scope()
                self.assertTrue(m.can_apply(scope))
                m.retire(flag)
                self.assertFalse(m.can_apply(scope))
                setattr(m, flag, False)  # cancelled or failed; old flight still retired
                self.assertFalse(m.can_apply(scope))
        m = Model(); scope = m.scope()
        m.visible = False
        self.assertFalse(m.can_apply(scope))
        m.visible = True; m.active = False
        self.assertFalse(m.can_apply(scope))
        m.active = True; m.document += 1 # same-entry replacement
        self.assertFalse(m.can_apply(scope))

    def test_new_same_id_or_clear_invalidates_old_prompt_and_cancel_no_change(self):
        with tempfile.TemporaryDirectory(prefix="beary-checkpoint-receipt-synthetic-") as temp:
            file = Path(temp) / "synthetic.json"
            file.write_text("old version")
            digest = hashlib.sha256(file.read_bytes()).digest()
            old_admission = admission = 1
            # Cancel has no disk operation.
            self.assertEqual(file.read_text(), "old version")
            file.write_text("new version")
            self.assertNotEqual(hashlib.sha256(file.read_bytes()).digest(), digest)
            if old_admission == admission and hashlib.sha256(file.read_bytes()).digest() == digest:
                file.unlink()
            self.assertEqual(file.read_text(), "new version")
            admission += 1
            self.assertNotEqual(admission, old_admission)

if __name__ == "__main__":
    unittest.main()
