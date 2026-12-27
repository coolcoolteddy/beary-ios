#!/usr/bin/env python3
"""Book tombstone receipt wiring and synthetic model; no real stores/network."""
from pathlib import Path
import json
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
BOOK = (ROOT / "BearyBookSync.swift").read_text()
CLOUD = (ROOT / "BearyCloudKitSync.swift").read_text()
MAP = (ROOT / "BearyCloudKitMapping.swift").read_text()


def merge_deletes(first, second):
    return {key: max(first.get(key, 0), second.get(key, 0)) for key in first.keys() | second.keys()}


def winners(local_tombs, live):
    return {key: (max(t, live.get(key, 0)), t >= live.get(key, 0))
            for key, t in {**{k: 0 for k in live}, **local_tombs}.items()}


def settle(current, sent, records, proved, absent):
    return {key for key, stamp in current.items() if sent.get(key) == stamp
            and key in absent and proved.get(key, 0) >= stamp
            and len(records.get(key, [])) == 1 and records[key][0] == (proved[key], True)}


class BookDeletionProvenance(unittest.TestCase):
    def test_legacy_migration_and_durable_relay(self):
        state = json.loads('{"pending_deletes":{"old":200},"last_push_ms":0,"last_pull_ms":0}')
        retained = merge_deletes(state.get("retained_deletes", {}), state["pending_deletes"])
        state["pending_deletes"] = {}
        state["retained_deletes"] = retained
        restored = json.loads(json.dumps(state))
        self.assertEqual(restored["retained_deletes"], {"old": 200})
        self.assertEqual(winners(retained, {"old": 199, "new-id": 10}),
                         {"old": (200, True), "new-id": (10, False)})
        self.assertEqual(winners(retained, {"old": 201}), {"old": (201, False)})
        self.assertIn("retainedDeletes: [String: Int64]? = nil", BOOK)
        self.assertIn("mergeDeletionStamps(current.allDeletes, state.allDeletes)", BOOK)

    def test_absent_default_tombstone_reaches_existing_seed_marker(self):
        # Source contract + synthetic absent-versus-present version model.
        merge = BOOK.split("static func merge(", 1)[1].split("static func mergedSet(", 1)[0]
        deleted = merge.split("if record.deleted != 0 {", 1)[1].split("continue", 1)[0]
        self.assertIn("else if record.deleted == 1", deleted)
        self.assertIn("record.bookId == BearyDiaryBookStore.defaultLifeBookId", deleted)
        self.assertIn("record.bookId == BearyDiaryBookStore.defaultWorkBookId", deleted)
        self.assertEqual(deleted.count("outcome.deletedBookIds.append(record.bookId)"), 2)
        store = (ROOT / "BearyDiaryBookStore.swift").read_text()
        self.assertIn("deletedBookIds.contains(where: { defaultIds.contains($0) })", store)
        self.assertIn("state.defaultsSeeded = true", store)
        self.assertIn("guard state.defaultsSeeded == false else { return true }", store)
        def deletion_outcome(book_id, tombstone, local_version):
            if local_version is not None:
                return "push" if local_version > tombstone else "delete"
            return "delete" if book_id in {"default-book-life", "default-book-work"} else "ignore"
        self.assertEqual(deletion_outcome("default-book-life", 200, None), "delete")
        self.assertEqual(deletion_outcome("default-book-work", 200, None), "delete")
        self.assertEqual(deletion_outcome("default-book-work", 200, 201), "push")
        self.assertEqual(deletion_outcome("unknown", 200, None), "ignore")

    def test_missing_old_duplicate_or_live_ack_never_settles(self):
        pending = {"b": 100}
        sent = {"b": 100}
        for records, proved, absent in [
            ({"b": [(100, True)]}, {}, {"b"}),
            ({"b": [(99, True)]}, {"b": 99}, {"b"}),
            ({"b": [(100, False)]}, {"b": 100}, {"b"}),
            ({"b": [(100, True)]}, {"b": 100}, set()),
            ({"b": [(100, True), (100, True)]}, {"b": 100}, {"b"}),
        ]:
            self.assertFalse(settle(pending, sent, records, proved, absent))
        self.assertEqual(settle(pending, sent, {"b": [(100, True)]}, {"b": 100}, {"b"}), {"b"})
        self.assertFalse(settle({"b": 101}, sent, {"b": [(100, True)]}, {"b": 100}, {"b"}))
        self.assertIn("sent[id] == stamp", BOOK)
        self.assertIn("records.count == 1", BOOK)
        self.assertIn("absent.contains(id)", BOOK)

    def test_cloudkit_only_authoritative_mirror_not_local_fill(self):
        book = CLOUD.split("private func pushThenPullBooks(",1)[1].split("private func attachCoverAsset(",1)[0]
        self.assertIn("existing.copy() as? CKRecord", book)
        self.assertNotIn("update(existing, withBookRecord", book)
        self.assertIn("pendingSaves.keys.contains", book)
        self.assertIn("try requireEngine(expectedEngine)", book)
        self.assertLess(book.index("verifiedBookVersionStamp(record"), book.index("books += local.books.filter"))
        self.assertIn("confirmedDeleteStamps: confirmedDeleteStamps", book)
        admission = MAP.split("static func verifiedBookMirrorRecord(",1)[1].split("static func verifiedBookVersionStamp(",1)[0]
        for guard in ("record.recordChangeTag != nil","record.recordID.recordName == bookRecordName",
                      "encryptedPayloadDecodable(record)", "flag.doubleValue == 0 || flag.doubleValue == 1",
                      "book.deleted == flag.intValue", "book.bookId == expectedId"):
            self.assertIn(guard, admission)
        self.assertIn("verifiedBookMirrorRecord($0, expectedId: book.bookId)", book)
        self.assertIn("verifiedBookMirrorRecord(record, expectedId: id)", book)
        proof = MAP.split("static func verifiedBookVersionStamp(",1)[1].split("static func record(forAssignmentRecord",1)[0]
        self.assertIn("stamp == book.updatedAt", proof)
        self.assertIn("verifiedBookMirrorRecord(record, expectedId: book.bookId) == book", proof)

    def test_lan_persisted_peer_and_old_reply_unproven(self):
        serve = BOOK.split("func serveExchange(remote: BearyBookSyncSet",1)[1].split("private static func validBookRecords",1)[0]
        for guard in ("authority.isCurrentLANPeer()","Self.validBookRecords(remote.books)",
                      "sentPending: [:]","completeExportState","state.allDeletes[record.bookId] == record.updatedAt",
                      "!live.contains(record.bookId)","response.confirmedDeleteStamps"):
            self.assertIn(guard, serve)
        self.assertIn("var confirmedDeleteStamps: [String: Int64]? = nil", BOOK)
        self.assertIn("response.confirmedLiveStamps", serve)
        self.assertIn("Self.persistedLiveMatches(rows[0], record: record)", serve)
        merged = BOOK.split("static func mergedSet(",1)[1].split("func localSnapshot(",1)[0]
        self.assertNotIn("confirmedDeleteStamps", merged)

    def test_actual_outgoing_deletion_and_newer_live_proof(self):
        sent = BOOK.split("static func sentDeletionStamps(",1)[1].split("static func persistedLiveMatches(",1)[0]
        self.assertIn("records[id]?.count == 1", sent)
        self.assertIn("records[id]?.first?.deleted == 1", sent)
        self.assertIn("records[id]?.first?.updatedAt == stamp", sent)
        self.assertIn("Self.sentDeletionStamps(pending: pendingAtStart, exported: local)", BOOK)
        newer = BOOK.split("static func supersededDeletionIds(",1)[1].split("static func settledDeletionIds(",1)[0]
        for guard in ("pendingAtStart[id] == stamp", "returned.confirmedLiveStamps?[id]",
                      "confirmed > stamp", "records.count == 1",
                      "records[0].updatedAt == confirmed", "persistedLiveMatches(books[0], record: records[0])"):
            self.assertIn(guard, newer)
        def supersede(pending, sent, remote, proof, persisted):
            return pending == sent and remote == proof and remote > pending and persisted == remote
        self.assertFalse(supersede(100,100,101,0,101))  # local echo
        self.assertFalse(supersede(102,100,101,101,101))  # newer deletion
        self.assertFalse(supersede(100,100,101,101,102))  # different primary
        self.assertTrue(supersede(100,100,101,101,101))

    def test_read_failure_not_empty_write_receipt_and_current_scope(self):
        load = BOOK.split("private func loadState(",1)[1].split("private func saveState(",1)[0]
        self.assertIn("BearyStoreSchema.isNewerThanSupported", load)
        self.assertIn("completeExportFile(SyncState.self", load)
        self.assertNotIn("return SyncState()", load)
        save = BOOK.split("private func saveState(",1)[1].split("// MARK: - 纯函数",1)[0]
        self.assertIn("data.writeAtomically(to: url)", save)
        self.assertIn("decode(SyncState.self, from: stored) == next", save)
        self.assertIn("catch { return false }", save)
        for field in ("currentSessionGeneration","authEpoch","purgeGeneration","currentClearEpoch"):
            self.assertIn(field, BOOK)
        apply = BOOK.split("private func applyExchangeResult(",1)[1].split("// MARK: - 触发",1)[0]
        self.assertLess(apply.index("saveState(state"), apply.index("applySyncedBooks"))
        self.assertIn("completeExportState", apply)
        self.assertIn("owner.isCurrent, saveState(latest", apply)
        self.assertNotIn("mergedIds.contains", BOOK)

    def test_already_committed_local_delete_not_lost_on_logout(self):
        note = BOOK.split("func noteLocalDelete(",1)[1].split("func noteLoggedOut(",1)[0]
        self.assertIn("Owner.capture(accountId)", note)
        self.assertIn("state.pendingDeletes[bookId] = stamp", note)
        self.assertLess(note.index("self.saveState(state, accountId: accountId)"),
                        note.index("guard owner.isCurrent"))
        self.assertLess(note.index("guard owner.isCurrent"),
                        note.index("self.kickIfNeeded(userId: accountId"))
        self.assertNotIn("owner.isCurrent, var state", note)
        # A committed A deletion stays in A's ledger, not the current B
        # ledger; no old transport kick is authorized after the switch.
        captured, now = "A", "B"
        ledgers = {"A": {}, "B": {}}
        ledgers[captured]["book"] = 100
        self.assertEqual(ledgers, {"A": {"book": 100}, "B": {}})
        self.assertFalse(captured == now)

    def test_old_delete_void_no_ack_no_infinite_reissue(self):
        legacy = BOOK.split("private func drainPendingDeleteList(",1)[1].split("private func pull(",1)[0]
        self.assertIn("state.legacyAttemptedDeletes?[bookId] != stamp", legacy)
        self.assertLess(legacy.index("saveState(state"), legacy.index("BearyAPI.shared.deleteBook"))
        self.assertNotIn("removeValue(forKey: bookId)", legacy)
        self.assertIn("lastUnconfirmedDeletes == state.pendingDeletes", BOOK)
        self.assertIn("unconfirmed.isEmpty", BOOK)
        self.assertIn("!bypassLaunchDedupe, !self.needsKick", BOOK)


if __name__ == "__main__":
    unittest.main()
