#!/usr/bin/env python3
"""Synthetic decision/production wiring checks for a CloudKit-only recovery."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
CLOUD = (ROOT / "BearyCloudKitSync.swift").read_text()
DRAFT = (ROOT / "BearyDraftSync.swift").read_text()


def reattach(existing, requested, remote_owned, verified):
    if len(existing) != len(set(existing)) or not set(existing) <= set(remote_owned):
        return None
    if not all(h in verified for h in existing):
        return None
    result = existing + [h for h in dict.fromkeys(requested)
                         if h in remote_owned and h not in existing and h in verified]
    return result if len(result) > len(existing) else None


class RepairBoundaryTests(unittest.TestCase):
    def test_existing_pair_failure_defers_everything(self):
        self.assertIsNone(reattach(["old"], ["new"], {"old", "new"}, {"new"}))
        self.assertEqual(reattach(["old"], ["new"], {"old", "new"}, {"old", "new"}), ["old", "new"])
        self.assertIsNone(reattach(["old"], ["new"], {"new"}, {"old", "new"}))

    def test_no_expired_remote_urls_reused(self):
        block = CLOUD.split("private func appendMissingDraftMediaAssets", 1)[1].split(
            "static func isVerifiedDraftRepairFile", 1)[0]
        self.assertIn("BearyDraftAssetReattachment.build", block)
        self.assertIn("Self.verifiedCanonicalDraftRepairURL", block)
        self.assertNotIn("localMediaCandidates", block)
        self.assertIn("let base = BearyPaths.appSupport", block)
        self.assertIn("isVerifiedDraftRepairFile(url, hash: hash)", block)
        self.assertIn("pairs.map { CKAsset(fileURL: $0.1) }", block)
        self.assertNotIn("existingAssets.append", block)
        self.assertNotIn("existingAssets.map", block)

    def test_legacy_scope_and_no_payload_rewrite(self):
        self.assertIn("cloudLegacyReferences: Bool = false", DRAFT)
        self.assertIn('object["media_hashes"] == nil, object["mediaHashes"] == nil', DRAFT)
        self.assertEqual(CLOUD.count("cloudLegacyReferences: true"), 2)
        block = CLOUD.split("private func appendMissingDraftMediaAssets", 1)[1].split(
            "private func enqueueDraftAssetRepair", 1)[0]
        self.assertNotIn('record["payload"] =', block)

    def test_leases_checked_on_provider_batch_and_ack(self):
        provide = CLOUD.split("private func provideDraftSave", 1)[1].split(
            "private func revalidateDraftRepairBatch", 1)[0]
        self.assertIn("pendingSaves[recordID] === outgoing", provide)
        self.assertIn("draftMirror[draftId] === repair.original", provide)
        self.assertIn("Self.isVerifiedDraftRepairFile", provide)
        self.assertIn("self.revalidateDraftRepairBatch(draftSaveIDs", CLOUD)
        ack = CLOUD.split("private func settleDraftSave", 1)[1].split(
            "func nextRecordZoneChangeBatch", 1)[0]
        self.assertLess(ack.index("actual == expected"), ack.index("providedDraftSaves.removeValue"))
        self.assertIn("sameIdentity(current: pendingSaves[id], sent: lease.outgoing)", ack)
        self.assertIn("sameIdentity(current: draftMirror[lease.draftId], sent: lease.baseline)", ack)
        self.assertIn("else if pendingSaves[id] != nil", ack)

    def test_old_engine_cannot_settle_or_release_new_cycle(self):
        call = CLOUD.split("func handleEvent", 1)[1].split("private func handleAuthorizedEvent", 1)[0]
        self.assertIn("handleAuthorizedEvent(event, syncEngine: syncEngine)", call)
        sent = CLOUD.split("case .sentRecordZoneChanges(let sent):", 1)[1].split("case .accountChange:", 1)[0]
        self.assertIn("let accepted = stateLock.withLock", sent)
        self.assertLess(sent.index("guard engine === syncEngine"), sent.index("settleDraftSave"))
        self.assertIn("guard accepted else { return }", sent)
        did = CLOUD.split("case .didSendChanges:", 1)[1].split("case .sentDatabaseChanges", 1)[0]
        self.assertIn("guard engine === syncEngine", did)
        self.assertIn("$0.value.cycle == active.token", did)
        self.assertNotIn("providedDraftSaves.removeAll()", did)
        batch_release = CLOUD.split("private func releaseRejectedDraftBatch", 1)[1].split(
            "private func settleDraftSave", 1)[0]
        self.assertIn("guard engine === syncEngine", batch_release)
        self.assertIn("$0.value.batch == batch", batch_release)
        self.assertNotIn("pendingSaves.removeValue", batch_release)

    def test_pending_draft_prevents_false_success_after_held_send(self):
        block = CLOUD.split("private func pushThenPullDrafts", 1)[1].split(
            "private func appendMissingDraftMediaAssets", 1)[0]
        self.assertIn("guard engine === expectedEngine else { return true }", block)
        self.assertIn("guard !unresolved else { throw APIError.cancelled }", block)
        self.assertLess(block.index("guard !unresolved"), block.rindex("try await pullLatest()"))


if __name__ == "__main__":
    unittest.main()
