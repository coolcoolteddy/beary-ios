#!/usr/bin/env python3
"""Static wiring and synthetic interruption model; not native execution."""
from pathlib import Path
import unittest

ENTRY = (Path(__file__).resolve().parents[1] / "ios/App/App/BearyEntrySyncStore.swift").read_text()
RETIRE = ENTRY.split("enum BearyLegacyRetirement {",1)[1].split("/// In-process exposure",1)[0]
MIGRATE = ENTRY.split("static func migrateLegacyBucketsToSingleBucket()",1)[1].split("private static func saveSingleBucketReport",1)[0]
RUN = ENTRY.split("private static func runPreparedLegacyImport",1)[1].split("/// Former backup names",1)[0]


def reconcile(plan, source, backup, fail_after=None):
    """Source and backup are maps of identity/digest tokens, not real files."""
    if not plan["admitted"]:
        return False, source, backup
    if set(source) | set(backup) != set(plan["members"]) or set(source) & set(backup):
        return False, source, backup
    if {**source, **backup} != plan["members"]:
        return False, source, backup
    s, b = dict(source), dict(backup)
    for count, name in enumerate(sorted(s)):
        if count == fail_after:
            return False, s, b
        b[name] = s.pop(name)
    return True, s, b


class LegacyRetirementReceiptContract(unittest.TestCase):
    def test_incomplete_import_never_replays_or_moves(self):
        plan = {"admitted": False, "members": {"a": 1}}
        self.assertEqual(reconcile(plan, {"a": 1}, {}), (False, {"a": 1}, {}))
        self.assertIn("BearyLegacyRetirement.prepare(", MIGRATE)
        self.assertLess(RUN.index("BearyLegacyRetirement.beginImport"), RUN.index("let result = mergeLegacyBucket"))
        self.assertLess(RUN.index("phase: .receipt"), RUN.index("admitVerifiedImport"))
        self.assertIn("started.importStarted = true", RETIRE)
        self.assertIn("if !prior.importStarted", MIGRATE)
        self.assertIn("pending.importStarted && !pending.admittedForRetirement", MIGRATE)
        self.assertIn("plan.admittedForRetirement", RETIRE)

    def test_partial_move_resume_exact_manifest(self):
        plan = {"admitted": True, "members": {"a": 1, "b": 2}}
        ok, source, backup = reconcile(plan, plan["members"], {}, fail_after=1)
        self.assertFalse(ok)
        self.assertEqual(source, {"b": 2})
        self.assertEqual(backup, {"a": 1})
        self.assertEqual(reconcile(plan, source, backup), (True, {}, plan["members"]))

    def test_unknown_missing_or_conflicting_source_denied(self):
        plan = {"admitted": True, "members": {"a": 1, "b": 2}}
        self.assertFalse(reconcile(plan, {"b": 2}, {"a": 9})[0])
        self.assertFalse(reconcile(plan, {"a": 1, "b": 2}, {"a": 1})[0])
        self.assertFalse(reconcile(plan, {"b": 2}, {})[0])

    def test_durable_readback_exclusive_move_and_no_source_removal(self):
        for token in ("renamex_np(src, dst, UInt32(RENAME_EXCL))",
                      "load(base: base, sourceId: plan.sourceId) == plan",
                      "absent(source), manifest(destination) == proof",
                      "currentDefaults() == plan.defaults",
                      "currentNames()?.isEmpty == true", "completed.completedAtMs"):
            self.assertIn(token, RETIRE)
        self.assertNotIn("removeItem(at: source)", RETIRE)
        self.assertNotIn("removeItem(at: destination)", RETIRE)
        self.assertLess(RETIRE.index("persist(plan, base: base, previous: nil)"),
                        RETIRE.index("static func finish("))

    def test_old_done_and_old_backup_are_not_new_receipts(self):
        self.assertIn("oldDone || reportedBefore.contains(sourceId)", MIGRATE)
        self.assertIn("unverifiedHistory.insert(sourceId)", MIGRATE)
        self.assertIn("!hasUnknownHistoricalBackup(base: base, sourceId: sourceId, admitted: nil)", MIGRATE)
        self.assertIn("report.failedSourceAccountIds.isEmpty", MIGRATE)
        self.assertIn("else if BearyLegacyRetirement.absent(receiptURL)", MIGRATE)
        self.assertIn("BearyLegacyRetirement.finish(base: base, plan: prior", MIGRATE)

    def test_expiry_only_actual_receipt_and_proven_scope(self):
        cleanup = ENTRY.split("private static func cleanupExpiredSingleBucketBackups",1)[1].split("static func migrateLegacyBucketsToSingleBucket",1)[0]
        self.assertIn("retirementExpiryAllowed(", cleanup)
        self.assertIn("BearyLegacyRetirement.canExpire(", cleanup)
        self.assertIn("plan.backupName", cleanup)
        self.assertIn("plan.expiryAllowed, expirySafeInputs", RETIRE)
        self.assertIn('defaults.values.allSatisfy({ $0 == "absent" })', RETIRE)
        self.assertIn("Entry.sampleEntryIds.contains(String(top))", RETIRE)
        self.assertIn("unresolvedLegacyControlIds", ENTRY)
        self.assertIn("completed < cutoffMs", RETIRE)
        self.assertIn("backupMatches(base: base, plan: plan)", RETIRE)
        self.assertIn("retiredAwaitingSemanticProof", MIGRATE)
        self.assertIn("beary_book_sync_", ENTRY)
        self.assertIn("beary_draft_sync_", ENTRY)

    def test_clear_marker_gates_real_mutations(self):
        self.assertIn('UserDefaults.standard.object(forKey: "beary_clear_local_data_inflight") != nil', RETIRE)
        self.assertIn("guard !clearPending(), currentDefaults()", RETIRE)
        self.assertIn("guard !BearyLegacyRetirement.clearPending()", MIGRATE)
        self.assertIn("if !BearyLegacyRetirement.clearPending()", MIGRATE)


if __name__ == "__main__":
    unittest.main()
