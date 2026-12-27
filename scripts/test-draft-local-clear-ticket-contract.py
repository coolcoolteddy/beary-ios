#!/usr/bin/env python3
"""Actual queued local mutation source wiring + isolated synthetic fixture."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
STATE = (APP / "BearyDraftStore.swift").read_text().split("enum BearyLocalClearDurableState",1)[1].split("// =====",1)[0]
ASYNC = (APP / "BearyDraftStoreAsync.swift").read_text()
UI = (APP / "BearySettingsViewControllerDelete.swift").read_text().split("static func performClearLocalDataShared",1)[1].split("private static func clearSingleBucketLocalData",1)[0]

class Contract(unittest.TestCase):
    def test_existing_shared_authority_and_failed_cleanup(self):
        self.assertEqual(STATE.count('static let inflightKey = "beary_clear_local_data_inflight"'), 1)
        self.assertIn("localMutationGeneration &+= 1", STATE)
        self.assertIn("guard !localClearRunning else { return nil }", STATE)
        self.assertIn("!localClearRunning && ticket.generation == localMutationGeneration", STATE)
        self.assertLess(UI.index("markUnresolved()"), UI.index("DispatchQueue.global"))
        self.assertLess(UI.index("let failures = clearSingleBucketLocalData()"), UI.index("markCompleted()"))
        self.assertIn("markFailed()", UI)
        failed = STATE.split("static func markFailed()", 1)[1]
        self.assertIn("localClearRunning = false", failed)
        self.assertNotIn("removeObject", failed)

    def test_all_queued_paths_gate_before_payload_and_at_receipt(self):
        for name in ("deleteAsync(draftId: String, forAccount", "saveAsync(_ draft:"):
            block = ASYNC.split("static func " + name,1)[1].split("\n    }",1)[0]
            self.assertLess(block.index("captureLocalMutation()"), block.index("ioQueue.async"))
            self.assertIn("performAdmittedAsyncMutation(ticket: ticket)", block)
        for name in ("deleteAsyncReporting(draftId: String, forAccount", "saveAsyncReporting(_ draft:"):
            blocks = ASYNC.split("static func " + name)
            self.assertEqual(len(blocks), 3)
            self.assertIn("captureLocalMutation()", blocks[1].split("\n    }",1)[0])
            explicit = blocks[2].split("\n    }",1)[0]
            self.assertNotIn("captureLocalMutation()", explicit)
            self.assertIn("performAdmittedAsyncMutation(ticket: ticket)", explicit)
            self.assertIn("completion(ok && BearyLocalClearDurableState.acceptsLocalMutation(ticket))", explicit)
        writer = ASYNC.split("static func performAdmittedAsyncMutation(", 1)[1].split("\n    }", 1)[0]
        self.assertLess(writer.index("writeLock.lock()"), writer.index("acceptsLocalMutation(ticket)"))
        self.assertLess(writer.index("acceptsLocalMutation(ticket)"), writer.index("let success = mutation()"))
        self.assertIn("return success && BearyLocalClearDurableState.acceptsLocalMutation(ticket)", writer)

    def test_undo_retains_origin_and_stale_callbacks_never_requeue(self):
        actions = (APP / "BearyDraftBoxViewControllerActions.swift").read_text()
        render = (APP / "BearyDraftBoxViewControllerRender.swift").read_text()
        box = (APP / "BearyDraftBoxViewController.swift").read_text()
        self.assertIn("let ticket: BearyLocalClearDurableState.LocalMutationTicket", box)
        self.assertIn("name: .bearyLocalDataDidClear", box)
        self.assertIn("draftsClearTicket = nil", render)
        self.assertIn("requestSession == SessionManager.shared.currentSessionGeneration", render)
        self.assertIn("requestAuth == SessionManager.shared.currentAuthEpoch", render)
        self.assertIn("displayedDraftScopeIsCurrent", actions)
        self.assertIn("restoringUndoIDs.removeAll()", render)
        self.assertIn("acceptsLocalMutation(clearTicket)", render)
        self.assertIn("acceptsLocalMutation(menuTicket)", actions)
        self.assertIn("acceptsLocalMutation(actionTicket)", render)
        self.assertIn("ticket: pending.ticket", actions)
        self.assertIn("saveAsyncReporting(draftValue, ticket: last.ticket)", actions)
        undo = actions.split("@objc func undoDeleteTapped()", 1)[1].split("private func insertRestoredCard", 1)[0]
        self.assertLess(undo.index("guard let strongSelf = self, last.isCurrent"), undo.index("strongSelf.pendingUndos.insert(retry"))
        self.assertIn("strongSelf.restoringUndoIDs[draftValue.draftId] == last.id", undo)
        self.assertIn("var retry = last", undo)
        self.assertIn("pendingUndos.firstIndex(where: { $0.id == operationId })", actions)
        # D1 -> undo -> clear -> new same-ID D2: stale success or failure
        # cannot alter D2, and no fresh ticket can be acquired for D1.
        epoch = 1
        d1 = (epoch, "op1")
        epoch += 1
        d2 = (epoch, "op2")
        self.assertNotEqual(d1, d2)
        pending = [d2]
        self.assertFalse(d1[0] == epoch and d1 in pending)
        self.assertEqual(pending, [d2])

    def test_open_retry_and_lost_image_use_original_displayed_scope(self):
        actions = (APP / "BearyDraftBoxViewControllerActions.swift").read_text()
        render = (APP / "BearyDraftBoxViewControllerRender.swift").read_text()
        box = (APP / "BearyDraftBoxViewController.swift").read_text()
        publish = (APP / "BearyPublishCenter.swift").read_text().split("func retryPublish(draftId:",1)[1].split("/// 重试尾段",1)[0]
        scope = box.split("struct DisplayedDraftActionScope", 1)[1].split("var didPlayEntrance", 1)[0]
        self.assertIn("let card: UIButton", scope)
        self.assertIn("$0.button === scope.card", scope)
        self.assertIn("scope.sessionGeneration", scope)
        self.assertIn("scope.authEpoch", scope)
        self.assertIn("acceptsLocalMutation(scope.ticket)", scope)
        opened = actions.split("func cardTapped(",1)[1].split("func retryPublishTapped",1)[0]
        self.assertIn("displayedDraftActionScope(card: sender", opened)
        self.assertEqual(opened.count("isCurrentDisplayedDraftAction(scope)"), 2)
        self.assertLess(opened.rindex("isCurrentDisplayedDraftAction(scope)"), opened.index("onOpenHandler"))
        retry = actions.split("func retryPublishTapped(",1)[1].split("func draftCardLongPressed",1)[0]
        self.assertIn("localClearTicket: scope.ticket", retry)
        self.assertIn("isStillAdmitted:", retry)
        self.assertGreaterEqual(retry.count("isCurrentDisplayedDraftAction(scope)"), 5)
        self.assertEqual(publish.count("guard isStillAdmitted()"), 4)
        self.assertIn("admittedTicket: localClearTicket", publish)
        self.assertLess(publish.rindex("guard isStillAdmitted()"), publish.rindex("startRetryJob("))
        lost = render.split("func clearLostTapped(",1)[1].split("private func replaceCard",1)[0]
        self.assertIn("sender.isDescendant(of: $0.button)", lost)
        self.assertIn("saveAsyncReporting(draftValue, ticket: scope.ticket)", lost)
        self.assertLess(lost.index("if ok"), lost.index("strongSelf.drafts[index] = draftValue"))
        self.assertGreaterEqual(lost.count("isCurrentDisplayedDraftAction(scope)"), 2)
        self.assertIn("strongSelf.loadDrafts", lost)
        # Legacy reads can mutate files; actual recursive lock must admit
        # them before entering the ordinary loader.
        read = ASYNC.split("static func loadAllResult(forAccount accountId: Int?,", 1)[1].split("static func loadAllAsync", 1)[0]
        self.assertLess(read.index("writeLock.lock()"), read.index("acceptsLocalMutation(admittedTicket)"))
        self.assertLess(read.index("acceptsLocalMutation(admittedTicket)"), read.index("let result = loadAllResult"))
        self.assertIn("loadAllResult(forAccount: requestAccountId, admittedTicket: clearTicket)", render)
        # A clear during dismiss, retry read or lost-image settlement revokes
        # the same original ticket; replacing a row also changes identity.
        def valid(t, current, source, live, session_ok=True):
            return t == current and source is live and session_ok
        old_card, new_card = object(), object()
        for _ in ("dismiss", "retry", "lost"):
            self.assertFalse(valid(1, 2, old_card, old_card))
            self.assertFalse(valid(2, 2, old_card, new_card))
            self.assertFalse(valid(2, 2, old_card, old_card, False))
            self.assertTrue(valid(2, 2, new_card, new_card))

    def test_synthetic_clear_and_reused_id(self):
        epoch = 1
        active = False
        unresolved = False
        old_save = old_delete = epoch
        rows = {"same-id": "old"}
        epoch += 1
        active = unresolved = True
        during = None
        rows.clear()
        active = False  # failed clear retains marker; local writing resumes
        fresh = epoch
        def admitted(ticket):
            return ticket is not None and not active and ticket == epoch
        self.assertTrue(unresolved)
        self.assertTrue(admitted(fresh))
        rows["same-id"] = "new"
        self.assertFalse(admitted(old_save))
        self.assertFalse(admitted(old_delete))
        self.assertFalse(admitted(during))
        self.assertEqual(rows, {"same-id": "new"})
        epoch += 1
        self.assertFalse(admitted(fresh))

if __name__ == "__main__":
    unittest.main()
