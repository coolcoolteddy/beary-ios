#!/usr/bin/env python3
"""Draft source-clear admission contracts, isolated model; no real user data."""
from pathlib import Path
from threading import Lock
import unittest
APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SYNC = (APP / "BearyDraftSync.swift").read_text()
INCOMING = (APP / "BearyLANSyncIncoming.swift").read_text().split("case Self.opSyncDrafts:",1)[1].split("case Self.opSyncTemplates:",1)[0]
SERVER = (APP / "BearyLANLocalStoreServer.swift").read_text().split("func serveSyncDrafts(",1)[1].split("func serveSyncTemplates(",1)[0]
OWNER = SYNC.split("struct BearyDraftExchangeOwner",1)[1].split("/// Same-version media",1)[0]
APPLY = SYNC.split("private func applyExchangeResult(",1)[1].split("// MARK: - 触发",1)[0]
MEDIA = SYNC.split("static func installDraftMediaBytes(",1)[1].split("/// 本地全集快照",1)[0]
CLEAR = (APP / "BearyDraftStore.swift").read_text().split("static func clearExplicitLocalBucketDraftFiles(",1)[1].split("\n    }",1)[0]

class Contract(unittest.TestCase):
    def test_capture_before_decode_and_queue_and_existing_epoch(self):
        self.assertIn("clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch", OWNER)
        self.assertIn("BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch", OWNER)
        self.assertLess(INCOMING.index("let owner = BearyDraftExchangeOwner"), INCOMING.index("BearyLANJSON.decode"))
        self.assertIn("owner: owner", INCOMING)
        self.assertEqual(SERVER.count("owner: owner"), 2)
        peer = SYNC.split("func serveExchange(remote:",1)[1].split("private func applyExchangeResult(",1)[0]
        self.assertNotIn("let owner = BearyDraftExchangeOwner", peer)
        self.assertIn("owner.isCurrent()", peer)

    def test_archive_sidecar_and_ack_order_preserves_existing_media(self):
        self.assertIn("writeLock.lock()", CLEAR)
        self.assertIn("invalidateDraftClearStateUnderWriteLock()", CLEAR)
        self.assertLess(APPLY.index("BearyDraftStore.writeLock.lock()"), APPLY.index("BearyDraftStore.applySyncedDrafts"))
        self.assertLess(APPLY.index("BearyDraftStore.applySyncedDrafts"), APPLY.index("installDraftMediaBytes"))
        self.assertLess(APPLY.index("installDraftMediaBytes"), APPLY.index("confirmedDeletionIDs"))
        self.assertIn("Self.installDraftMediaBytes(records: records, accountId: accountId, shouldContinue: current)", APPLY)
        self.assertIn("guard current(), deletionLease(accountId: accountId) == lease else { return false }", APPLY)
        self.assertIn("strictDeletionSettlementDrafts", APPLY)
        self.assertIn("currentCommittedVersion() == committedVersion", APPLY)
        self.assertIn("owner.isCurrent()", APPLY)
        # Existing best-effort media behavior remains: missing/hash mismatch
        # skips copy, existing file is never overwritten, no new ACK rule.
        self.assertEqual(MEDIA.count("try? FileManager.default.copyItem(at: cached, to: dest)"), 2)
        self.assertEqual(MEDIA.count("!FileManager.default.fileExists(atPath: dest.path)"), 2)
        self.assertEqual(MEDIA.count("BearyDiaryAttachmentStore.fileHash(at: cached) == hash, shouldContinue()"), 2)
        self.assertNotIn("return false", MEDIA)
        self.assertNotIn("acceptedRemoteRecords", SYNC)

    def test_lan_fetch_retains_media_lookup_and_owner(self):
        incoming = (APP / "BearyLANSyncIncoming.swift").read_text().split("case Self.opFetchMediaBytes:", 1)[1].split("case Self.opSyncBooks:", 1)[0]
        self.assertLess(incoming.index("BearyDraftExchangeOwner"), incoming.index("localSnapshot"))
        self.assertIn("shouldContinue: owner.isCurrent", incoming)
        self.assertIn("BearyCloudKitSync.localMediaFileURL(forKey: hash)", incoming)
        self.assertIn("isCancelled: { !owner.isCurrent() }", incoming)
        self.assertIn("uploaded.key == hash && owner.isCurrent()", incoming)
        self.assertIn("return owner.isCurrent() ? bytes : nil", incoming)
        self.assertIn("func localSnapshot(accountId: Int, shouldContinue:", SYNC)

    def test_capture_while_pending_cannot_reacquire_after_resolution(self):
        self.assertIn("admittedAtCapture = !BearyLocalClearDurableState.hasUnresolved", OWNER)
        self.assertIn("admittedAtCapture && !BearyLocalClearDurableState.hasUnresolved", OWNER)
        self.assertIn("guard owner.isCurrent()", APPLY)
        # The old request and the request captured while the durable marker
        # was active both stay rejected when the new generation opens.
        def current(captured, admitted, current_epoch, unresolved):
            return admitted and not unresolved and captured == current_epoch
        self.assertFalse(current(1, True, 2, True))
        self.assertFalse(current(2, False, 2, True))
        self.assertFalse(current(2, False, 2, False))
        self.assertTrue(current(2, True, 2, False))

    def test_synthetic_old_request_clear_and_new_write(self):
        lock = Lock()
        epoch, version = 1, 1
        captured = (epoch, version)
        archive = {"old": 1}
        with lock:
            epoch += 1
            archive.clear()
            version += 1
        archive["new"] = 2
        version += 1
        self.assertNotEqual(captured, (epoch, version))
        self.assertEqual(archive, {"new":2})
        # The same gate covers active sidecar publication, not just metadata.
        with lock:
            allowed = captured == (epoch, version)
            if allowed:
                archive["old-media"] = 1
        self.assertFalse(allowed)
        self.assertNotIn("old-media", archive)


if __name__ == "__main__":
    unittest.main()
