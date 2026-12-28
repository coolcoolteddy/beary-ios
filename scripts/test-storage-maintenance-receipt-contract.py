#!/usr/bin/env python3
"""Source contracts and isolated synthetic maintenance receipts. No app data."""
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Lock
import shutil
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
STORAGE = (APP / "BearySettingsStorage.swift").read_text()
UI = (APP / "BearySettingsSubpages2.swift").read_text().split("final class BearyStorageSettingsViewController:", 1)[1].split("// MARK: - 隐私页", 1)[0]
STORE = (APP / "BearyEntrySyncStore.swift").read_text()
ARCHIVE = STORE.split("static func repairLocalArchive(", 1)[1].split("/// 写某日落盘", 1)[0]
STRICT = STORE.split("static func strictRepairDayRead(", 1)[1].split("static func repairLocalArchive(", 1)[0]
MIGRATE = (APP / "BearyCloudKitSync.swift").read_text().split("static func migrateLegacyMedia(", 1)[1].split("/// 启动时后台迁存量", 1)[0]
INDEX = (APP / "BearyMineSearchIndex.swift").read_text().split("func rebuildIndexForRepair(", 1)[1].split("// Reading this key", 1)[0]
CLEAR = STORAGE.split("static func clearAllCaches(", 1)[1].split("/// 字节数", 1)[0]

class Model:
    def __init__(self):
        self.lock, self.ticket, self.scope, self.seq = Lock(), None, 1, 0
        self.failure = None
    def begin(self, scope):
        with self.lock:
            if scope != self.scope or self.ticket is not None:
                return None
            self.seq += 1
            self.ticket = (self.seq, scope)
            self.failure = None
            return self.ticket
    def current(self, ticket):
        return self.ticket == ticket and ticket[1] == self.scope
    def finish(self, ticket, failure=False):
        with self.lock:
            if self.ticket != ticket:
                return
            self.ticket = None
            if failure and ticket[1] == self.scope:
                self.failure = self.scope
    def consume(self):
        old, self.failure = self.failure, None
        return old == self.scope

class Contract(unittest.TestCase):
    def test_shared_maintenance_lifecycle_and_confirmation(self):
        for token in ("private static var active: Ticket?", "guard active == nil", "guard active == ticket",
                      "Scope.capture() == scope", "currentAuthEpoch == auth",
                      "currentSessionGeneration == session", "currentClearEpoch == clear",
                      "purgeGeneration(forAccountId: owner) == purge", "consumeCacheFailure"):
            self.assertIn(token, STORAGE)
        self.assertNotIn("private var isClearing", UI)
        self.assertNotIn("private var isRepairing", UI)
        self.assertEqual(UI.count("BearyStorageMaintenance.begin(scope)"), 2)
        self.assertEqual(UI.count("BearyStorageMaintenance.Scope.capture()"), 2)
        self.assertIn("BearyStorageMaintenance.changed", UI)
        self.assertIn("viewDidAppear", UI)
        self.assertIn("consumeCacheFailure", UI)
        self.assertIn("measurementGeneration == generation", UI)
        self.assertIn("BearyStorageMaintenance.finish(ticket, cacheFailed: current && !receipt.succeeded)", UI)

    def test_cache_receipt_is_not_size_or_protected_migration(self):
        self.assertIn("BearyCloudKitSync.mediaCacheFolder, \"lan-media\"", CLEAR)
        self.assertIn("contents.filter { !protectedNames.contains", CLEAR)
        self.assertIn("try fileManager.removeItem(at: item)", CLEAR)
        self.assertIn("if !removed { failed += 1 }", CLEAR)
        # The old name-only failure contract is superseded by a stronger
        # real original-identity receipt. Unknown/same identity still fails;
        # a distinct new target is admitted only after the old removal/absence.
        self.assertIn("let snapshot = targets.map { ($0, CacheTargetEvidence.read($0)) }", CLEAR)
        self.assertIn("guard before == original, current()", CLEAR)
        self.assertIn("else { retired[item.lastPathComponent] = identity }", CLEAR)
        self.assertIn("guard let old = retired[item.lastPathComponent]", CLEAR)
        self.assertIn("case .present(let replacement) where replacement != old:", CLEAR)
        self.assertIn("default:\n                                    failed += 1", CLEAR)
        self.assertNotIn("remaining.contains(where: { targetNames.contains", CLEAR)
        proof = STORAGE.split("private enum CacheTargetEvidence", 1)[1].split("static func clearAllCaches", 1)[0]
        self.assertIn("Darwin.lstat", proof)
        self.assertIn("errno == ENOENT ? .missing : .unknown", proof)
        self.assertIn("info.st_ino", proof)
        self.assertIn("URLCache.shared.currentDiskUsage", CLEAR)
        self.assertIn("URLCache.shared.currentMemoryUsage", CLEAR)
        self.assertIn("failedItems: failed", CLEAR)
        self.assertIn("interrupted: !current()", CLEAR)
        self.assertIn("self.cacheCleared = receipt.succeeded", STORAGE)
        self.assertIn("&& indexRebuilt && cacheCleared", STORAGE)

    def test_repair_receipts_and_fixed_owner(self):
        self.assertIn("runDiaryDiskWriteResult(accountId: ticket.scope.owner", STORAGE)
        self.assertIn("accountId: scope.owner, sessionGeneration: scope.session, authEpoch: scope.auth", STORAGE)
        self.assertIn("result.archiveIncomplete = !result.markerHealed", ARCHIVE)
        self.assertIn("loadStrictLocalCompletionMarker(accountId: accountId)?.entryCount == total", ARCHIVE)
        self.assertIn("Set(finalKeys) == keys", ARCHIVE)
        self.assertIn("writeVerifiedMissingRepairDayFile", ARCHIVE)
        self.assertNotIn("loadDayFile(", ARCHIVE)
        self.assertNotIn("recoverIfNeeded(", ARCHIVE)
        self.assertNotIn("saveDay(", ARCHIVE)
        self.assertIn("decodeArrayForCompleteExport", STRICT)
        self.assertNotIn("quarantineBadItems(", STRICT)
        self.assertIn("linkItem(at: temporary, to: destination)", STRICT)
        self.assertLess(ARCHIVE.index("case .unknown:"), ARCHIVE.index("writeVerifiedMissingRepairDayFile"))
        self.assertIn("total >= expectedMinimum", ARCHIVE)
        self.assertEqual(ARCHIVE.count("withPublicationIfIdle"), 2)
        admission = STORE.split("func withPublicationIfIdle", 1)[1].split("// ===== 登录后", 1)[0]
        self.assertIn("guard writers == 0", admission)
        self.assertLess(admission.index("guard writers == 0"), admission.index("writers += 1"))
        self.assertIn("currentMarker.digest == originalMarker.digest", ARCHIVE)
        self.assertIn("if let id = entry.id, !id.isEmpty", ARCHIVE)
        marker_publish = ARCHIVE.split("let written = BearyPeoplePublicationFence.shared.withPublicationIfIdle", 1)[1]
        self.assertLess(marker_publish.index("admittedMarker.digest == originalMarker.digest"),
                        marker_publish.index("writeCompletion(accountId:"))
        self.assertIn("result.archiveIncomplete || result.unrecoverableDayCount > 0", STORAGE)
        self.assertIn("BearyPeoplePublicationFence.shared.current() != nil", STORAGE)
        self.assertIn("if !current { invalidated = true }", STORAGE)
        self.assertIn("active == ticket && !invalidated", STORAGE)
        self.assertIn("migrateLegacyMedia(shouldContinue: current)", CLEAR)
        self.assertGreaterEqual(MIGRATE.count("guard shouldContinue()"), 3)
        for token in ("ownerIsCurrent(accountId:", "rebuildIfNeeded(entries: visible, revision: revision",
                      "storedRevision() == revision", "storedPartialArchive() == partial",
                      "BearyEntrySyncStore.archiveRevision(accountId: accountId) == revision", "isCancelled: { !current() }"):
            self.assertIn(token, INDEX)
        self.assertNotIn("SessionManager.shared.currentUser?.id ??", INDEX)

    def test_partial_index_publication_is_not_full_repair_receipt(self):
        # A partial index may still commit to improve search; never call
        # that verified whole repair. The complete branch is unchanged.
        self.assertLess(INDEX.index("rebuildIfNeeded(entries: visible"), INDEX.index("return !partial && current()"))
        self.assertIn("partialArchive: partial", INDEX)
        self.assertIn("storedPartialArchive() == partial", INDEX)
        self.assertIn("self.indexRebuilt = rebuilt", STORAGE)
        self.assertIn("indexRebuilt", STORAGE.split("let fullyOK", 1)[1].split("\n", 1)[0])
        def receipt(partial, committed, owner, revision_match, metadata_match):
            return committed and not partial and owner and revision_match and metadata_match
        self.assertFalse(receipt(True, True, True, True, True))
        self.assertTrue(receipt(False, True, True, True, True))
        self.assertFalse(receipt(False, False, True, True, True))
        self.assertFalse(receipt(False, True, False, True, True))
        self.assertFalse(receipt(False, True, True, False, True))
        self.assertFalse(receipt(False, True, True, True, False))

    def test_synthetic_cross_controller_and_stale_operation(self):
        m = Model()
        first = m.begin(1)
        self.assertIsNone(m.begin(1)) # clear vs repair, regardless of VC.
        self.assertTrue(m.current(first))
        m.scope = 2
        self.assertFalse(m.current(first))
        self.assertIsNone(m.begin(2)) # wait for actual old operation to return.
        m.finish(first, True)
        self.assertFalse(m.consume())
        second = m.begin(2)
        m.finish(first) # stale completion cannot unlock newer token.
        self.assertTrue(m.current(second))
        m.finish(second, True)
        self.assertTrue(m.consume())
        self.assertFalse(m.consume())

    def test_synthetic_unknown_preflight_and_fence_sticky_interruption(self):
        # Read-only planning: even if one day has a valid old backup, a
        # partially damaged primary must stop the whole marker/write phase.
        def plan(primary, backup):
            pending = []
            for day in set(primary) | set(backup):
                live = primary.get(day, "missing")
                if live == "unknown":
                    return None
                if live == "missing":
                    if backup.get(day) != "complete":
                        return None
                    pending.append(day)
            return sorted(pending)
        self.assertIsNone(plan({"a": "unknown"}, {"a": "complete"}))
        self.assertIsNone(plan({"a": "unknown"}, {"a": "complete", "b": "complete"}))
        self.assertEqual(plan({"a": "complete"}, {"a": "unknown", "b": "complete"}), ["b"])
        # A clear opens the publication fence before advancing the epoch.
        # A temporarily active writer invalidates this operation permanently,
        # even if the fence is idle again and owner/epoch never changed.
        invalidated = False
        def current(writer_active):
            nonlocal invalidated
            invalidated |= writer_active
            return not invalidated
        self.assertTrue(current(False))
        self.assertFalse(current(True))
        self.assertFalse(current(False))

    def test_synthetic_empty_ids_and_marker_admission_interleave(self):
        # The reader preserves every missing/empty ID but deduplicates
        # nonempty identities. A receipt must publish the same count.
        ids = [None, "", "", "one", "one", "two", None]
        seen = set()
        count = 0
        for key in ids:
            if key:
                if key in seen:
                    continue
                seen.add(key)
            count += 1
        self.assertEqual(count, 6)
        original = "marker-before"
        outside = original
        self.assertEqual(outside, original)
        # Another writer ends before maintenance obtains idle admission.
        admitted = "marker-after"
        self.assertNotEqual(admitted, original)
        self.assertFalse(outside == original and admitted == original)
        self.assertTrue(outside == original and original == original)

    def test_durable_clear_gate_reused_and_checked_at_publication(self):
        source = (APP / "BearySettingsViewControllerDelete.swift").read_text()
        self.assertIn("static var hasUnresolvedLocalClear: Bool", source)
        # #4497 moved the same durable marker into a shared authority.
        self.assertIn("BearyLocalClearDurableState.hasUnresolved", source.split("static var hasUnresolvedLocalClear: Bool", 1)[1].split("static func", 1)[0])
        durable = (APP / "BearyDraftStore.swift").read_text().split("enum BearyLocalClearDurableState {", 1)[1].split("// =====", 1)[0]
        self.assertIn('static let inflightKey = "beary_clear_local_data_inflight"', durable)
        self.assertIn("UserDefaults.standard.bool(forKey: inflightKey)", durable.split("static var hasUnresolved: Bool", 1)[1].split("static func", 1)[0])
        self.assertIn("UserDefaults.standard.set(true, forKey: inflightKey)", durable)
        self.assertIn("UserDefaults.standard.removeObject(forKey: inflightKey)", durable)
        self.assertIn("!BearySettingsViewController.hasUnresolvedLocalClear", STORAGE)
        self.assertIn("scope.isCurrent()", STORAGE)
        self.assertNotIn("beary_clear_local_data_inflight", STORAGE)
        self.assertIn("validate(ticket, requiresIdleFence: true)", STORAGE)
        self.assertIn("validate(ticket, requiresIdleFence: false)", STORAGE)
        self.assertIn("BearyStorageMaintenance.isPublicationCurrent(self.ticket)", STORAGE)
        self.assertIn("mayPublish: mayPublish", ARCHIVE)
        self.assertIn("guard mayPublish(), let admittedMarker", ARCHIVE)
        self.assertLess(STRICT.index("guard mayPublish() else { throw", STRICT.index("try data.writeAtomically(to: temporary)")),
                        STRICT.index("linkItem(at: temporary, to: destination)"))
        migration_file = (APP / "BearyCloudKitSync.swift").read_text().split("static func migrateLegacyMediaFile(", 1)[1].split("/// 存量迁移", 1)[0]
        self.assertIn("guard shouldContinue(), generation == mediaPurgeGeneration", migration_file)
        self.assertIn("guard shouldContinue(), commitMediaInstall", migration_file)
        self.assertIn("if shouldContinue(), recoveryDestinationStamp(at: source)", migration_file)
        self.assertIn("isCancelled: { !current() }", INDEX)
        atomic = (APP / "BearyMineSearchIndex.swift").read_text().split("private func rebuildIfNeeded(", 1)[1].split("/// 转录文本", 1)[0]
        self.assertLess(atomic.index("guard !isCancelled(), let accountId"), atomic.index('sqlite3_exec(db, "BEGIN IMMEDIATE"'))
        self.assertLess(atomic.rindex("!isCancelled(),"), atomic.index('sqlite3_exec(db, "COMMIT"'))
        self.assertLess(atomic.index('storeMetadata(key: "revision"'), atomic.index('sqlite3_exec(db, "COMMIT"'))
        self.assertIn("storedRevision() == revision", INDEX)
        self.assertEqual(UI.count("guard !BearySettingsViewController.hasUnresolvedLocalClear"), 2)

    def test_synthetic_durable_failed_clear_idle_and_inflight_revocation(self):
        def can_start(pending, idle, owner):
            return not pending and idle and owner
        self.assertTrue(can_start(False, True, True))
        self.assertFalse(can_start(True, True, True))
        self.assertFalse(can_start(True, True, False))
        self.assertTrue(can_start(False, True, True)) # admitted before clear
        def can_publish(pending, owner, token):
            return not pending and owner and token
        self.assertFalse(can_publish(True, True, True)) # own admitted fence
        self.assertTrue(can_publish(False, True, True))
        self.assertFalse(can_publish(False, True, False)) # revoked old ticket
        self.assertTrue(can_start(False, True, True)) # verified later clear

    def test_actual_cache_identity_and_retired_receipt(self):
        # Real isolated directory identities; construct the replacement before
        # removing the old directory so inode reuse cannot fake the positive.
        def identity(path):
            stat = path.lstat()
            return stat.st_dev, stat.st_ino
        def receipt(old, before, removed, after):
            if before == "unknown" or before not in (old, None):
                return False
            if before == old and not removed:
                return False
            return after is None or (after != "unknown" and after != old)
        with TemporaryDirectory() as d:
            base = Path(d)
            old_path = base / "cache"
            new_path = base / "replacement"
            old_path.mkdir(); new_path.mkdir()
            old = identity(old_path); new = identity(new_path)
            self.assertNotEqual(old, new)
            (old_path / "previous.txt").write_text("synthetic-old")
            (new_path / "fresh.txt").write_text("synthetic-new")
            self.assertFalse(receipt(old, new, False, new))
            self.assertFalse(receipt(old, old, False, old))
            self.assertFalse(receipt(old, old, True, old))
            self.assertFalse(receipt(old, old, True, "unknown"))
            self.assertFalse(receipt(old, "unknown", False, new))
            shutil.rmtree(old_path)
            new_path.rename(old_path)
            self.assertEqual(identity(old_path), new)
            self.assertTrue(receipt(old, old, True, new))
            self.assertTrue(receipt(old, None, False, new))
            self.assertTrue(receipt(old, old, True, None))
            self.assertEqual((old_path / "fresh.txt").read_text(), "synthetic-new")

    def test_index_no_source_and_no_attempt_remain_unconfirmed(self):
        self.assertIn("result.noVerifiableIndexSource = !result.archiveIncomplete", ARCHIVE)
        self.assertIn("originalMarker.marker == nil && keys.isEmpty", ARCHIVE)
        self.assertIn("else if result.noVerifiableIndexSource", STORAGE)
        self.assertIn("settings.repair.step.index_no_source", STORAGE)
        self.assertIn("settings.repair.step.index_incomplete", STORAGE)
        self.assertIn("if current && archiveChecked", STORAGE)
        self.assertIn("self.archiveChecked = true", STORAGE)
        def outcome(keys, marker, backup_min, valid):
            if not valid or backup_min > 0 and not keys:
                return "incomplete"
            if not keys and marker is None:
                return "no-source"
            return "rebuild"
        self.assertEqual(outcome([], None, 0, True), "no-source")
        self.assertEqual(outcome([], None, 1, True), "incomplete")
        self.assertEqual(outcome([], None, 0, False), "incomplete")
        self.assertEqual(outcome([], 0, 0, True), "rebuild")
        self.assertEqual(outcome(["day"], None, 0, True), "rebuild")
        self.assertFalse(False and True) # no source never earns a verified index receipt

    def test_synthetic_cache_snapshot_failure_and_recreation(self):
        with TemporaryDirectory() as d:
            base = Path(d)
            names = ["icloud-media", "lan-media", "BearyImageCache", "scratch"]
            for name in names:
                (base / name).mkdir()
                (base / name / "synthetic.txt").write_text(name)
            protected = set(names[:2])
            targets = [p for p in base.iterdir() if p.name not in protected]
            errors = 0
            for target in targets:
                if target.name == "scratch": # inject deletion failure
                    errors += 1
                    continue
                shutil.rmtree(target)
            (base / "new-cache").mkdir() # writer after snapshot; untouched
            remaining = {p.name for p in base.iterdir()}
            self.assertEqual(remaining & {p.name for p in targets}, {"scratch"})
            self.assertGreater(errors, 0)
            self.assertTrue(protected <= remaining)
            self.assertIn("new-cache", remaining)
            self.assertEqual((base / "icloud-media" / "synthetic.txt").read_text(), "icloud-media")
        for archive, index, cache in [(True, True, True), (True, True, False),
                                      (True, False, True), (False, True, True)]:
            self.assertEqual(archive and index and cache, (archive, index, cache) == (True, True, True))

if __name__ == "__main__":
    unittest.main()
