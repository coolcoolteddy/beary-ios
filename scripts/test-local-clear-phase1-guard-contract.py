#!/usr/bin/env python3
"""Emergency P0 mitigation contracts.

Production source wiring + intentionally limited synthetic temp files. This is NOT
the future immutable deletion batch or whole-app writer-admission implementation.
The last test proves that an old write snapshot remains an independent HOLD.
"""
import tempfile
import unittest
import threading
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
settings = (APP / "BearySettingsViewControllerDelete.swift").read_text()
sync = (APP / "BearySyncSettingsViewController.swift").read_text()
scene = (APP / "SceneDelegate.swift").read_text()
store = (APP / "BearyDraftStore.swift").read_text()
crud = (APP / "BearyDraftStoreCRUD.swift").read_text()
async_store = (APP / "BearyDraftStoreAsync.swift").read_text()
composer = (APP / "BearyComposerDraft.swift").read_text()
publish = (APP / "BearyPublishCenter.swift").read_text()
app = (APP / "AppDelegate.swift").read_text()

def span(source, before, after):
    return source.split(before, 1)[1].split(after, 1)[0]

class Source(unittest.TestCase):
    def test_cold_start_never_reuses_legacy_boolean_for_deletion(self):
        cold = span(settings, "static func resumeClearLocalDataIfNeeded()", "/// 清后刷新")
        self.assertIn("guard hasUnresolvedLocalClear", cold)
        for forbidden in ("clearSingleBucketLocalData", "performClearLocalDataShared",
                          "contentsOfDirectory", "removeItem", "removeObject",
                          "broadcastAfterClearLocalData", "isRunning = true", "DispatchQueue"):
            self.assertNotIn(forbidden, cold)
        self.assertIn("resumeClearLocalDataIfNeeded()", app)
        self.assertIn("BearyLocalClearDurableState.hasUnresolved", settings)
        self.assertIn('static let inflightKey = "beary_clear_local_data_inflight"', store)
        self.assertIn("UserDefaults.standard.bool(forKey: inflightKey)", store)

    def test_local_retry_is_a_new_explicit_scope_and_device_check(self):
        selection = span(sync, "@objc func deleteDataRowTapped()", "private func requestDeleteData")
        self.assertIn("prepareLocalClearIntent()", selection)
        self.assertIn("requestDeleteData(scope: scope, intent: intent)", selection)
        self.assertIn("onCancel:", selection)
        self.assertIn("cancelLocalClearIntent(intent)", selection)
        self.assertIn("if isBeingDismissed && !resolved", sync)
        self.assertIn("guard !resolved, let selectedScope", sync)
        request = span(sync, "private func requestDeleteData", "private func verifyThenPerformDeleteData")
        self.assertIn("guard scope != .cloud", request)
        self.assertIn("intent.requiresFreshConfirmation || forceConfirmation", request)
        self.assertIn("confirmNewLocalDeleteAfterFailure(scope: scope, intent: intent)", request)
        self.assertIn("acknowledgedUnresolved: false", request)
        retry = span(sync, "private func showDeleteDataFailed", "private func showCloudDeleteError")
        self.assertIn("self.requestDeleteData(scope: .local", retry)
        self.assertIn("forceConfirmation: true", retry)
        self.assertIn("settings.clear_local_data.retry_new_message", retry)
        self.assertIn("settings.clear_local_data.retry_both_message", retry)
        self.assertIn("style: .destructive", retry)
        self.assertIn("verifyThenPerformDeleteData(scope: scope, intent: intent, acknowledgedUnresolved: true)", retry)
        self.assertIn('BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel"', retry)
        self.assertIn("cancelLocalClearIntent(intent)", retry)
        self.assertIn("self.deleteDataRowTapped()", retry)
        self.assertNotIn("performDeleteData(scope: retryScope)", retry)
        verify = span(sync, "private func verifyThenPerformDeleteData", "private func performDeleteData")
        self.assertIn("BearyAppLockSettings.evaluate", verify)
        self.assertLess(verify.index("guard success, BearySettingsViewController.isCurrentLocalClearIntent(intent)"),
                        verify.index("self.performDeleteData(scope: scope, intent: intent"))
        self.assertIn("hasUnresolvedLocalClear", sync)
        self.assertIn("rowAccessibility", sync)

    def test_shared_entry_and_failure_not_success(self):
        shared = span(settings, "static func performClearLocalDataShared", "private static func clearSingleBucketLocalData")
        self.assertIn("guard isCurrentLocalClearIntent(intent)", shared)
        self.assertIn("!intent.requiresFreshConfirmation || acknowledgedUnresolved", shared)
        self.assertLess(shared.index("requestGeneration += 1"), shared.index("BearyLocalClearDurableState.markUnresolved()"))
        self.assertIn("BearyClearLocalDataState.isRunning = false", shared)
        self.assertLess(shared.index("if failures == 0"), shared.index("BearyLocalClearDurableState.markCompleted()"))
        self.assertIn("broadcastAfterClearLocalData(failures: failures)", shared)
        self.assertIn('"diaryFailed": failures != 0', settings)
        d22 = span(scene, "private func performClearLocalForICloudGate(", "static var chrome")
        self.assertIn("performClearLocalDataShared(intent: intent", d22)
        self.assertNotIn("clearSingleBucketLocalData()", d22)
        self.assertLess(d22.index("guard failures == 0"), d22.index("acceptICloudGateAndSync()"))
        self.assertLess(d22.index("isCurrentLocalClearOwner(intent)"), d22.index("acceptICloudGateAndSync()"))
        d22_confirm = span(scene, "private func verifyThenClearLocalForICloudGate()", "private func performClearLocalForICloudGate(")
        for token in ("prepareLocalClearIntent()", "BearyAppLockSettings.evaluate",
                      "isCurrentLocalClearIntent(intent)", "message: intent.requiresFreshConfirmation",
                      "settings.clear_local_data.retry_new_message", "cancelLocalClearIntent(intent)",
                      "performClearLocalForICloudGate(intent: intent, acknowledgedUnresolved: intent.requiresFreshConfirmation)"):
            self.assertIn(token, d22_confirm)
        intent_gate = span(settings, "static func isCurrentLocalClearIntent(", "static func resumeClearLocalDataIfNeeded()")
        for token in ("intent.generation == BearyClearLocalDataState.requestGeneration",
                      "isCurrentLocalClearOwner(intent)", "intent.requiresFreshConfirmation == hasUnresolvedLocalClear",
                      "requestGeneration += 1"):
            self.assertIn(token, intent_gate)
        actual = span(sync, "private func performDeleteData", "private func finishDeletingData")
        self.assertIn("isCurrentLocalClearIntent(intent)", actual)
        self.assertEqual(actual.count("clearLocalData(intent: intent, acknowledgedUnresolved: acknowledgedUnresolved)"), 2)

    def test_draft_clear_lock_and_cache_diagnosis_invalidation(self):
        clear = span(store, "static func clearExplicitLocalBucketDraftFiles()", "private static let fileName")
        self.assertLess(clear.index("writeLock.lock()"), clear.index("contentsOfDirectory"))
        self.assertIn("defer { writeLock.unlock() }", clear)
        self.assertIn("invalidateDraftClearStateUnderWriteLock()", clear)
        self.assertIn("defer { invalidateDraftClearStateUnderWriteLock() }", clear)
        self.assertIn("else { return 1 }", clear)
        self.assertIn("failures += 1", clear)
        helper = span(store, "static func invalidateDraftClearStateUnderWriteLock()", "static func clearExplicitLocalBucketDraftFiles")
        for token in ("committedVersion += 1", "checkpointClearAdmission += 1", "cachedDraftsRaw = nil",
                      "loadGeneration += 1", "lastLoadError = nil",
                      "lastPartialRecovery = nil", "lastEditCheckpointError = nil"):
            self.assertIn(token, helper)
        generic = settings.split("private static func clearSingleBucketLocalData()", 1)[1]
        self.assertIn("BearyDraftStore.clearExplicitLocalBucketDraftFiles()", generic)
        for prefix in ('"beary_draft_v3_-1"', '"beary_draft_images_-1"',
                       '"beary_draft_attachments_-1"', '"beary_edit_checkpoint_-1_"'):
            self.assertIn(prefix, clear)
            self.assertNotIn(prefix, generic)
        self.assertIn("invalidateDraftClearStateUnderWriteLock()", crud)
        self.assertIn("invalidateDraftClearStateUnderWriteLock()", async_store)
        cache = span(store, "static func cachedDrafts(forAccount", "private static func storeCachedRawDrafts")
        self.assertLess(cache.index("let version = currentCommittedVersion()"), cache.index("sortedNormalized"))
        self.assertIn("guard currentCommittedVersion() == version else { return nil }", cache)

    def test_explicitly_track_remaining_writer_admission_hold(self):
        # A queued snapshot still calls save without a clear-epoch ticket. This is
        # recorded as a known boundary, not a test that claims writer fencing exists.
        self.assertIn("BearyDraftStore.save(draft, forAccount: saveAccountId)", composer)
        self.assertIn("BearyDraftStore.ioQueue.async", composer)
        self.assertIn("BearyDraftStore.save(draft, forAccount: accountId)", publish)
        self.assertIn("static func saveAsyncReporting", async_store)
        self.assertIn("let ok = performAdmittedAsyncMutation(ticket: ticket)", async_store)
        self.assertIn("save(draft, forAccount: accountId)", async_store)

class Fixture(unittest.TestCase):
    def test_failure_new_same_name_and_reboot_do_not_delete(self):
        with tempfile.TemporaryDirectory(prefix="beary-clear-phase1-synthetic-") as directory:
            path = Path(directory) / "beary_entry_sync_-1.synthetic"
            path.write_text("old synthetic")
            unresolved = True  # simulated failed initial delete
            path.write_text("new offline synthetic")
            # Launch: the legacy boolean only changes visibility of failure, not disk.
            visible_failed = unresolved
            self.assertTrue(visible_failed)
            self.assertEqual(path.read_text(), "new offline synthetic")
            # Dismissing retry or failing authentication cannot start a fresh clear.
            for selected, authenticated, request_epoch, current_epoch, account in (
                (False, True, 1, 1, "A"), (True, False, 2, 2, "B"),
                (False, False, 3, 3, "guest"), (True, True, 1, 2, "B")):
                if selected and authenticated and request_epoch == current_epoch:
                    path.unlink()
                self.assertTrue(path.exists(), account)
            # Fresh explicit authorization can delete the present synthetic target.
            selected = authenticated = True
            if selected and authenticated:
                path.unlink()
                unresolved = False
            self.assertFalse(path.exists())
            self.assertFalse(unresolved)

    def test_unknown_directory_or_partial_failure_preserves_failure(self):
        for enumeration_available, per_item_failure in ((False, False), (True, True)):
            unresolved = True
            failures = 0 if enumeration_available and not per_item_failure else 1
            if failures == 0:
                unresolved = False
            self.assertTrue(unresolved)
            self.assertTrue(failures != 0)  # diaryFailed, not success

    def test_cache_lock_invalidates_raw_and_new_save_does_not_merge_old_cache(self):
        with tempfile.TemporaryDirectory(prefix="beary-draft-cache-synthetic-") as directory:
            path = Path(directory) / "beary_draft_v3_-1.synthetic"
            path.write_text("old")
            lock = threading.RLock()
            cache = {"version": 3, "raw_version": 3, "raw": ["old"], "diagnosis": "old"}
            starting_version = cache["version"]
            read_cache = list(cache["raw"])
            # Clear uses the actual leaf lock concept; fixture never touches App Support.
            with lock:
                cache.update(version=4, raw=None, diagnosis=None)
                path.unlink()
                cache.update(version=5, raw=None, diagnosis=None)
            self.assertNotEqual(cache["version"], starting_version)
            self.assertIsNone(cache["raw"])
            self.assertIsNone(cache["diagnosis"])
            # An interrupted cached read must drop the old snapshot.
            self.assertEqual(read_cache, ["old"])
            self.assertNotEqual(starting_version, cache["version"])
            with lock:
                latest = path.read_text().split(",") if path.exists() else []
                latest.append("new")
                path.write_text(",".join(latest))
            self.assertEqual(path.read_text(), "new")

    def test_all_entrypoints_new_confirmation_and_single_use_intent(self):
        class IntentModel:
            def __init__(self):
                self.generation = 0
                self.owner = 1
                self.unresolved = True
                self.running = False
            def issue(self):
                if self.running:
                    return None
                self.generation += 1
                return (self.generation, self.owner, self.unresolved)
            def current(self, intent):
                return not self.running and intent == (self.generation, self.owner, self.unresolved)
            def cancel(self, intent):
                if self.current(intent):
                    self.generation += 1
            def start(self, intent, explicitly_confirmed, authenticated):
                if not self.current(intent) or not authenticated or (intent[2] and not explicitly_confirmed):
                    return False
                self.generation += 1
                self.running = True
                self.unresolved = True
                return True
            def finish(self, ok):
                self.running = False
                if ok:
                    self.unresolved = False
        for entry in ("ordinary-local", "ordinary-both", "retry", "icloud-gate"):
            with self.subTest(entry=entry):
                m = IntentModel()
                t = m.issue()
                self.assertFalse(m.start(t, False, True))  # selecting only, no new confirmation
                self.assertFalse(m.start(t, True, False))  # authentication refused/cancelled
                m.cancel(t)
                self.assertFalse(m.start(t, True, True))
                self.assertTrue(m.unresolved)
                t = m.issue()
                self.assertTrue(m.start(t, True, True))
                m.finish(False)
                self.assertFalse(m.start(t, True, True))  # old consumed ticket
                t2 = m.issue()
                m.owner = 2
                self.assertFalse(m.start(t2, True, True))  # different session during auth/cloud
                fresh = m.issue()
                self.assertTrue(m.start(fresh, True, True))
                m.finish(True)
                self.assertFalse(m.unresolved)

    def test_old_external_snapshot_can_still_write_without_ticket_hold(self):
        with tempfile.TemporaryDirectory(prefix="beary-draft-ticket-hold-") as directory:
            path = Path(directory) / "draft.synthetic"
            path.write_text("old")
            old_payload = path.read_text()
            # Even a shared leaf lock cannot distinguish a snapshot captured
            # before clear and submitted after it. R4 admission remains needed.
            with threading.RLock():
                path.unlink()
                path.write_text(old_payload)
            self.assertEqual(path.read_text(), "old")

if __name__ == "__main__":
    unittest.main()
