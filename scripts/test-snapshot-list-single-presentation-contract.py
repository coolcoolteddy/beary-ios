#!/usr/bin/env python3
"""Static wiring + synthetic visual-commit traces, not UIKit execution."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SOURCE = (APP / "BearySnapshotListViewController.swift").read_text()
LOAD = SOURCE.split("private func loadSnapshots()", 1)[1].split("private func presentLoadedSnapshots", 1)[0]
CACHE = LOAD.split("BearySnapshotCache.load(", 1)[1].split("// 路线门", 1)[0]
PRESENT = SOURCE.split("private func presentLoadedSnapshots", 1)[1].split("private func handleServerResult", 1)[0]


class VisualFixture:
    def __init__(self, seq=1, owner=7, snapshots=(), pending_clear=False):
        self.seq = seq
        self.owner = owner
        self.snapshots = list(snapshots)
        self.pending_clear = pending_clear
        self.events = []
        self.saves = 0

    def cache(self, *, seq, owner, record, local_only, held=False):
        if seq != self.seq or owner != self.owner:
            return
        if record is not None:
            self.snapshots = list(record)
            if self.pending_clear:
                self.snapshots = [i for i in self.snapshots if i < 0]
        if local_only:
            if self.pending_clear:
                self.snapshots = [i for i in self.snapshots if i < 0]
            self.events.append(("fade" if record is not None else "reload", tuple(self.snapshots)))
            self.saves += 1
        else:
            if record is not None:
                self.events.append(("fade", tuple(self.snapshots)))
            if held:
                self.events.append(("consume-held-server",))


class SnapshotSinglePresentation(unittest.TestCase):
    def test_one_actual_presentation_path_and_old_read_gates(self):
        self.assertNotIn("if true {", LOAD)
        self.assertIn("guard let self = self, self.loadSeq == seq,", CACHE)
        self.assertIn("== capturedAccountId else { return }", CACHE)
        self.assertIn("self.cacheLoadedSeq = seq", CACHE)
        self.assertIn("BearySnapshotCache.pruned(", CACHE)
        self.assertIn("mergedPending[snapshotId] = self.pendingStarred[snapshotId]", CACHE)
        self.assertIn("cached[row].starred = starred ? 1 : 0", CACHE)
        record = CACHE.split("if let record = record {", 1)[1].split("if self.localOnlySeq == seq", 1)[0]
        for forbidden in ("reloadData(", "refreshEmptyState(", "updateTableHeight(", "presentLoadedSnapshots(", "saveCache("):
            self.assertNotIn(forbidden, record)
        local, remote = CACHE.split("if self.localOnlySeq == seq", 1)[1].split("} else {", 1)
        self.assertEqual(local.count("presentLoadedSnapshots("), 1)
        self.assertLess(local.index("self.snapshots.filter"), local.index("presentLoadedSnapshots("))
        self.assertLess(local.index("presentLoadedSnapshots("), local.index("saveCache("))
        self.assertEqual(local.count("saveCache("), 1)
        self.assertIn("if record != nil { self.presentLoadedSnapshots(crossfade: true) }", remote)
        self.assertLess(remote.index("presentLoadedSnapshots("), remote.index("handleServerResult("))

    def test_helper_preserves_ui_and_route(self):
        for token in ("isLoading = false", "loadingIndicator.stopAnimating()", "loadFailed = false",
                      "refreshEmptyState()", "updateTableHeight()"):
            self.assertEqual(PRESENT.count(token), 1)
        self.assertIn("if crossfade {", PRESENT)
        self.assertIn("BearyMotion.crossfade(tableView) { self.tableView.reloadData() }", PRESENT)
        self.assertIn("} else {\n            tableView.reloadData()", PRESENT)
        self.assertIn("guard capturedAccountId != SessionManager.localAccountId,", LOAD)
        self.assertIn("!entry.isDeviceOnly,", LOAD)
        self.assertIn("BearySyncRouter.allowsBearyServerSync(accountId: capturedAccountId)", LOAD)
        self.assertIn("BearyAPI.shared.fetchSnapshots(entryId: entryId)", LOAD)
        cache_loader = (APP / "BearySnapshot.swift").read_text().split("static func load(accountId: Int, entryId: String", 1)[1].split("static func save", 1)[0]
        self.assertIn("ioQueue.async", cache_loader)
        self.assertIn("DispatchQueue.main.async { completion(result) }", cache_loader)

    def test_local_cached_partial_filter_and_one_render(self):
        fixture = VisualFixture(pending_clear=True)
        fixture.cache(seq=1, owner=7, record=[12, -2, -1], local_only=True)
        self.assertEqual(fixture.events, [("fade", (-2, -1))])
        self.assertEqual(fixture.saves, 1)

    def test_nil_and_empty_cache_have_single_final_ui(self):
        no_cache = VisualFixture()
        no_cache.cache(seq=1, owner=7, record=None, local_only=True)
        self.assertEqual(no_cache.events, [("reload", ())])
        self.assertEqual(no_cache.saves, 1)
        empty_cache = VisualFixture()
        empty_cache.cache(seq=1, owner=7, record=[], local_only=True)
        self.assertEqual(empty_cache.events, [("fade", ())])
        self.assertEqual(empty_cache.saves, 1)

    def test_held_server_and_stale_same_or_different_owner(self):
        f = VisualFixture(seq=2, owner=8)
        f.cache(seq=1, owner=8, record=[99], local_only=True)
        f.cache(seq=2, owner=7, record=[99], local_only=True)
        self.assertEqual(f.events, [])
        self.assertEqual(f.saves, 0)
        f.cache(seq=2, owner=8, record=[1], local_only=False, held=True)
        self.assertEqual(f.events, [("fade", (1,)), ("consume-held-server",)])
        self.assertEqual(f.saves, 0)


if __name__ == "__main__":
    unittest.main()
