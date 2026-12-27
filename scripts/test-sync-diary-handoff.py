"""Production wiring checks. The suspension/ABA fixtures run in BearyCloudKitSyncTests."""
import unittest
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
cloud = (app / "BearyCloudKitSync.swift").read_text("utf8")
batch = cloud.split("func nextRecordZoneChangeBatch(", 1)[1].split("enum BearyCloudBatchBoundary", 1)[0]


class DiaryHandoff(unittest.TestCase):
    def test_replacements_invalidate_even_when_ids_are_reused(self):
        for head, end, revoke, write in [
            ("private func enqueueSave(", "private func enqueueDelete(", "replaced(record.recordID)", "pendingSaves[record.recordID] = record"),
            ("private func enqueueDelete(", "BearySyncOutbox.upsert", "replaced(id)", "pendingDeletes.insert(id)"),
            ("private func purgeLegacyRecordsIfNeeded(", "try await sendPending()", "replaced(id)", "pendingDeletes.insert(id)"),
        ]:
            body = cloud.split(head, 1)[1].split(end, 1)[0]
            self.assertLess(body.index("stateLock.withLock"), body.index(revoke))
            self.assertLess(body.index(revoke), body.index(write))
        self.assertIn("self.diaryBuilds = .init()", cloud.split("private func resetEngine()", 1)[1])

    def test_build_scope_and_provider_use_original_identity(self):
        points = ["let owner = DiaryBatchOwner(self)", "RowSnapshot.capture()",
                  "diaryBuilds.begin(batch)", "if !handedOff { stateLock.withLock { diaryBuilds.end(batch)",
                  "await BearyCloudBatchBoundary.build", "diarySaves.contains(recordID)",
                  "diaryBuilds.unchanged(batch, ids: [recordID])", "return self.pendingSaves[recordID]",
                  "guard let result, !Task.isCancelled", "acceptsDiaryHandoff(batch", "return result"]
        positions = [batch.index(p) for p in points]
        self.assertEqual(positions, sorted(positions))
        self.assertNotIn("await ", batch.split("acceptsDiaryHandoff(batch", 1)[1])
        self.assertIn("releaseRejectedDraftBatch", batch)
        self.assertIn("diaryBuilds.unchanged(batch, ids: blockedIDs)", batch)
        self.assertIn("diaryBuilds.unchanged(batch, ids: requested)", cloud)

    def test_handoff_uses_existing_fences_and_no_io(self):
        gate = cloud.split("private func acceptsDiaryHandoff(", 1)[1].split("func nextRecordZoneChangeBatch(", 1)[0]
        points = ["owner.commit(source, on: self)", "transportLifetime.tryPerformIfActive", "stateLock.try()",
                  "defer { stateLock.unlock() }", "engine === syncEngine",
                  "draftSendCycle?.permits", "diaryBuilds.accepts(",
                  "withConfirmedAccountPhotoCommit", "Self.deletingLock.try()", "!Self.deletingCloudData", "diaryBuilds.end(batch)"]
        positions = [gate.index(p) for p in points]
        self.assertEqual(positions, sorted(positions))
        for forbidden in ["await ", "BearySyncOutbox.", "stateLock.withLock", "syncEngine.state.", "Data("]:
            self.assertNotIn(forbidden, gate)
        self.assertNotIn("acknowledge(", batch)

    def test_cleared_owner_and_router_epochs_are_checked(self):
        router = (app / "BearySyncRouting.swift").read_text("utf8")
        owner = cloud.split("private struct DiaryBatchOwner", 1)[1].split("private func acceptsDiaryHandoff", 1)[0]
        for marker in ("BearyTransportCommitIdentity(accountId:", "ticket.isCurrent(transport: transport)",
                       "identity.isCurrent(transport: transport)", "matchesDiaryAccount(",
                       "currentSessionGeneration == session", "currentClearEpoch == clear",
                       "rowOwnerGeneration == owner", "withLocalMutation", "installRefetch(source:",
                       "withPhotoRecoveryEpoch(identity.routeEpoch", "localBucketAccountId) == bucket"):
            self.assertIn(marker, owner)
        self.assertNotIn("RefetchOwner(", batch)
        identity = router.split("struct BearyTransportCommitIdentity", 1)[1].split("func commit(transport:", 1)[0]
        for marker in ("transportId == ObjectIdentifier(transport)", "identityResolved ? SessionManager.localAccountId : nil",
                       "self.authEpoch == authEpoch", "self.purgeGeneration == purgeGeneration",
                       "self.routeEpoch == routeEpoch", "self.accountId == accountId"):
            self.assertIn(marker, identity)


if __name__ == "__main__":
    unittest.main()
