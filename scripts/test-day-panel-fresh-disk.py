#!/usr/bin/env python3
"""Source contract tests; UIKit and real disks still require native validation."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
DAY = (ROOT / "BearyTimelineDayPanel.swift").read_text()
VC = (ROOT / "BearyTimelineViewController.swift").read_text()
FETCH = (ROOT / "BearyTimelineFetch.swift").read_text()
ENTRY = (ROOT / "BearyTimelineEntry.swift").read_text()


class DayPanelContracts(unittest.TestCase):
    def test_fresh_worker_carries_disk_and_guards_every_stale_boundary(self):
        branch = DAY.split("let requestAccountId = SessionManager.shared.currentUser?.id", 1)[1].split("// N3：旧日卡片退场", 1)[0]
        self.assertIn("dayDiskReadQueue.async", branch)
        self.assertIn("entries: BearyEntrySyncStore.loadDay", branch)
        for guard in ("staggerGeneration == switchGeneration", "selectedDayKey == key",
                      "dayLoadSeq == requestDaySeq", "authEpoch == requestEpoch",
                      "currentUser?.id == requestAccountId", "dayPanelMutationVersion == requestMutation",
                      "dayCacheVersions[key] ?? 0) == requestCacheVersion",
                      "localGuest == stillLocalGuest"):
            self.assertIn(guard, branch)
        stale = branch.split("localGuest == stillLocalGuest else {", 1)[1].split("if let disk = freshDisk?.entries", 1)[0]
        self.assertNotIn("freshDisk:", stale)
        self.assertIn("showCachedDayPanel(entries: cached", stale)
        self.assertIn("showNetworkDayPanel(key: key", stale)
        # A real file change must reject the captured worker bytes *before*
        # cache assignment or rendering, even if the UI mutation version
        # hasn't changed. This branch never falls back to the old cache.
        physical_guard = branch.split("if let disk = freshDisk, !disk.matchesCurrentFile(key: key) {", 1)[1].split("guard self.dayPanelMutationVersion", 1)[0]
        self.assertIn("showNetworkDayPanel(key: key", physical_guard)
        self.assertIn("return", physical_guard)
        self.assertNotIn("showCachedDayPanel", physical_guard)
        self.assertNotIn("freshDisk:", physical_guard)
        self.assertLess(branch.index("!disk.matchesCurrentFile(key: key)"), branch.index("self.dayEntriesCache[key] = disk"))
        self.assertLess(branch.index("!disk.matchesCurrentFile(key: key)"), branch.index("showCachedDayPanel(entries: disk"))
        self.assertIn("dayPanelMutationVersion += 1", VC.split("var dayEntries: [Entry]", 1)[1].split("var dayState",1)[0])
        self.assertIn("dayPanelMutationVersion += 1", VC.split("var dayEntriesCache:", 1)[1].split("var dayCacheVersions",1)[0])

    def test_guest_local_server_keep_routes(self):
        fetch = DAY.split("private func fetchDayEntries(key:", 1)[1].split("/// 相邻日预取",1)[0]
        guest = fetch.split("if SessionManager.shared.currentUser == nil, !SessionManager.shared.hasPriorSession {",1)[1].split("// MCP",1)[0]
        self.assertIn("let uid = BearySampleDiaries.guestAccountId", guest)
        self.assertIn("let local = readDay(accountId: uid) ?? []", guest)
        self.assertNotIn("fetchTimelineDay", guest)
        local = fetch.split("if let uid = SessionManager.shared.currentUser?.id,",1)[1].split("// 本地先行",1)[0]
        self.assertIn("isServerListRetired(userId: uid)", local)
        self.assertIn("roadKind(for: uid) == .local", local)
        self.assertIn(".filter { !$0.isArchived }", local)
        self.assertNotIn("fetchTimelineDay", local)
        server = fetch.split("// 本地先行",1)[1]
        self.assertIn("readDay(accountId: localAccountId)", server)
        self.assertIn("fetchTimelineDay(date: key)", server)
        self.assertIn("guard requestDaySeq == strongSelf.dayLoadSeq", server)

    def test_actual_disk_source_and_no_false_cache_hit(self):
        public = DAY.split("func fetchDayEntries(key: String, clear: Bool) {",1)[1].split("private func fetchDayEntries",1)[0]
        self.assertIn("freshDisk: nil", public)
        helper = DAY.split("func readDay(accountId: Int)",1)[1].split("func hasAlreadyPainted",1)[0]
        self.assertIn("disk.accountId == accountId", helper)
        self.assertIn("return disk.entries", helper)
        self.assertIn("dayFileFingerprint(accountId: accountId, dayKey: key) == fingerprint", DAY)
        self.assertIn("disk.matchesCurrentFile(key: key) ? disk : nil", DAY)
        self.assertIn("dayFileFingerprint(accountId: uid, dayKey: key)", DAY)
        # A fresh disk read now registers its original footer owner before returning.
        read = helper.index("let entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: key)")
        guard = helper.index("if let entries, sourceOwner.accountId == accountId")
        register = helper.index("registerFooterCorpus(entries: entries, owner: sourceOwner)")
        self.assertLess(helper.index("return disk.entries"), read)
        self.assertLess(read, guard)
        self.assertLess(guard, register)
        self.assertLess(register, helper.index("return entries"))
        self.assertNotIn("dayEntriesCache", helper)
        self.assertIn("let usableDisk = dayPanelMutationVersion == renderedVersion ? freshDisk : nil", DAY)

    def test_repaint_only_skipped_same_fresh_source_and_no_filter_removals(self):
        helper = DAY.split("func hasAlreadyPainted",1)[1].split("// 在途守卫",1)[0]
        self.assertIn("alreadyPaintedFreshDisk", helper)
        self.assertIn("verifiedFreshDisk?.accountId == accountId", helper)
        self.assertIn("verifiedFreshDisk?.entries?.count == local.count", helper)
        self.assertIn("dayEntriesKey == key && dayState == .loaded", helper)
        self.assertEqual(DAY.count("if hasAlreadyPainted(local, accountId: uid) { return }"), 2)
        self.assertIn("paintedLocalDay && !hasAlreadyPainted(localDay, accountId: localAccountId)", DAY)

    def test_pull_local_first_page_only_updates_projection(self):
        pull = ENTRY.split("func beginCustomPullRefresh()", 1)[1].split("func endCustomPullRefresh()", 1)[0]
        self.assertLess(pull.index("reloadTimeline(keepSelectedDay: true)"),
                        pull.index("BearyEntrySync.shared.syncNow()"))
        terminal = FETCH.split("private func loadTimelineLocalFirstPage(", 1)[1].split(
            "private func loadTimelineLocalNextPage", 1)[0]
        self.assertIn("deriveDayPanelFromFirstPageIfCovered(key: deferredKey, source: .localArchive)", terminal)
        derive = DAY.split("func deriveDayPanelFromFirstPageIfCovered", 1)[1].split("func firstPageCoversDay", 1)[0]
        self.assertIn("guard selectedDayKey == key", derive)
        self.assertIn("fetchDayEntries(key: key, clear: false)", derive)
        local, server = derive.split("case .server:", 1)
        self.assertIn("case .localArchive:", local)
        self.assertIn("cacheProjectedDay(key: key, entries: derived)", local)
        self.assertIn("cacheDayEntries(key: key, entries: derivedFromTimeline, premerged: derived)", server)
        project = DAY.split("func cacheProjectedDay(", 1)[1].split("\n    }", 1)[0]
        self.assertIn("dayCacheVersions[key, default: 0] += 1", project)
        self.assertIn("dayEntriesCache[key] = entries", project)
        overlay = FETCH.split("func mergeLocalOnlyIntoTimeline(", 1)[1].split("// MARK:", 1)[0]
        self.assertIn("self.mergingDiskLocalOnly(key: key, entries: self.dayEntries)", overlay)
        self.assertIn("self.cacheProjectedDay(key: key, entries: self.dayEntries)", overlay)
        for branch in (terminal, local, project, overlay):
            for write in ("cacheDayEntries(", "runDiaryDiskWrite", "saveDay", "diaryWriteSequence", "BearySyncOutbox"):
                self.assertNotIn(write, branch)

    def test_server_derivation_merges_once_with_raw_write(self):
        server = FETCH.split("private func fetchTimelineFirstPageFromServer(", 1)[1].split(
            "private func loadTimelineLocalFirstPage(", 1)[0]
        self.assertEqual(server.count("deriveDayPanelFromFirstPageIfCovered(key: deferredKey, source: .server)"), 2)
        derive = DAY.split("func deriveDayPanelFromFirstPageIfCovered",1)[1].split("func firstPageCoversDay",1)[0]
        self.assertIn("mergingDiskLocalOnly(key: key, entries: derivedFromTimeline)", derive)
        self.assertIn("cacheDayEntries(key: key, entries: derivedFromTimeline, premerged: derived)", derive)
        cache = VC.split("func cacheDayEntries",1)[1].split("let dayDiskReadQueue",1)[0]
        self.assertIn("premerged ?? mergingDiskLocalOnly(key: key, entries: entries)", cache)
        self.assertIn("dayCacheVersions[key, default: 0] += 1", cache)
        self.assertIn("saveDayPreservingLocalOnly(accountId: uid, dayKey: key, entries: entries)", cache)

if __name__ == "__main__":
    unittest.main()
