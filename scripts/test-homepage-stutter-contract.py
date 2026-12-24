#!/usr/bin/env python3
"""Verify homepage source wiring; real UIKit and storage fixtures run on Mac."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parent.parent / "ios/App/App"

def read(name):
    return (APP / name).read_text()

class HomepageStutterContract(unittest.TestCase):
    def test_known_local_route_never_schedules_provisional_read(self):
        first = read("BearyTimelineFetch.swift").split("func loadTimelineFirstPage(", 1)[1].split(
            "private func fetchTimelineFirstPageFromServer", 1)[0]
        local = first.split("dayDiskReadQueue.async", 1)[0]
        self.assertIn("SessionManager.localAccountId, authEpoch", local)
        self.assertIn("BearyMCPInboxSync.isServerListRetired", local)
        self.assertIn("roadKind(for: uid) == .local", local)
        self.assertNotIn("paintLocalFirstPageIfEmpty", local)
        self.assertNotIn("mergeLocalOnlyIntoTimeline", local)
        fallback = first.split("if let localComplete", 1)[1]
        self.assertIn("completeSnapshot: stable ? localComplete : nil", fallback)
        self.assertIn("revision > 0", first)

        self.assertIn("paintLocalFirstPageIfEmpty(seq: seq, completion: startServer)", fallback)
        self.assertIn("mergeLocalOnlyIntoTimeline(seq: seq, completion: startServer)", fallback)

    def test_terminal_uses_revision_guard_and_preserves_model_contract(self):
        fetch = read("BearyTimelineFetch.swift")
        terminal = fetch.split("private func loadTimelineLocalFirstPage", 1)[1].split(
            "private func loadTimelineLocalNextPage", 1)[0]
        self.assertIn("archiveRevision(accountId: SessionManager.localAccountId) == snapshotRevision", terminal)
        self.assertIn("Self.timelineLocalOrder(completeSnapshot)", terminal)
        self.assertIn("!= reusedRevision", terminal)
        self.assertIn("reusedRevision = nil", terminal)
        self.assertIn("retiredLocalEntries(userId: userId)", terminal)
        for field in ["timelineEntries", "timelineHasMore", "countsValue", "trashCountValue",
                      "BearyTimelineCache.save", "finishTimelineFirstPage(diffEligible: true"]:
            self.assertIn(field, terminal)
        self.assertIn("SessionManager.shared.currentAuthEpoch == authEpoch", terminal)
        self.assertIn("defer { completion?() }", fetch.split("private func paintLocalFirstPageIfEmpty", 1)[1])
        self.assertIn("defer { completion?() }", fetch.split("func mergeLocalOnlyIntoTimeline", 1)[1])

    def test_welcome_reads_and_chooses_in_background_with_current_scope(self):
        header = read("BearyTimelineHeader.swift")
        refresh = header.split("func refreshWelcomeBackCard()", 1)[1].split(
            "private func evaluateWelcomeBack", 1)[0]
        before, after = refresh.split("dayDiskReadQueue.async", 1)
        self.assertNotIn("loadAllEntries", before)
        self.assertNotIn("loadWelcomeBackArchive", before)
        self.assertIn("loadWelcomeBackArchive", after)
        self.assertIn("welcomeBackActiveRead == read", after)
        self.assertIn("welcomeBackGeneration == read.generation", after)
        self.assertIn("currentWelcomeBackScope == scope", after)
        self.assertIn("guard readable else", after)
        self.assertIn("revision > 0", after)
        self.assertIn("guard stable,", after)
        self.assertIn("archiveRevision(accountId: scope.accountId) == revision", after.split("DispatchQueue.main.async", 1)[1])
        self.assertNotIn("scheduleWelcomeBackRefresh()", after)
        strict = read("BearyEntrySyncStore.swift").split("static func loadWelcomeBackArchive", 1)[1].split(
            "static func hasCompleteLocalEntries", 1)[0]
        self.assertIn("decodeArrayStrict", strict)
        self.assertIn("ids.insert(id).inserted", strict)
        self.assertIn("entry.isContentVisible", strict)
        self.assertIn("ids.count == marker.entryCount", strict)
        self.assertNotIn("loadDay(", strict)
        self.assertNotIn("backupDir(", strict)

    def test_deferred_insertion_and_shown_mark_only_actual_card(self):
        header = read("BearyTimelineHeader.swift")
        consume = header.split("private var canApplyWelcomeBackAtTop", 1)[1].split(
            "private func invalidateWelcomeBackRead", 1)[0]
        for guard in ["!tableView.isTracking", "!tableView.isDragging", "!tableView.isDecelerating",
                      "foregroundActive", "presentedViewController == nil", "candidate.read.generation == welcomeBackGeneration"]:
            self.assertIn(guard, consume)
        self.assertIn("candidate.revision > 0", consume)
        self.assertIn("archiveRevision(accountId: candidate.read.scope.accountId) == candidate.revision", consume)
        self.assertLess(consume.index("candidate.revision > 0"), consume.index("showWelcomeBackCard(entry: candidate.entry"))
        show = header.split("private func showWelcomeBackCard", 1)[1].split(
            "private func redactWelcomeBackPresentation", 1)[0]
        self.assertLess(show.index("card.isHidden = false"), show.index("UserDefaults.standard.set(id"))
        self.assertIn('!id.hasPrefix("dev-fake")', show)
        self.assertEqual(header.count("UserDefaults.standard.set(id, forKey: Self.welcomeBackShownEntryIdKey)"), 1)
        redact = header.split("func redactKeepingHeight()", 1)[1].split("func restoreAfterRedaction", 1)[0]
        self.assertIn("clearSensitiveContent()", redact)
        self.assertIn("heightAnchor.constraint(equalToConstant: bounds.height)", redact)
        self.assertIn("accessibilityElementsHidden = true", redact)
        change = header.split("func handleWelcomeBackArchiveChange", 1)[1].split(
            "func handleWelcomeBackSceneActivation", 1)[0]
        self.assertIn("invalidateWelcomeBackRead()", change)
        self.assertIn("redactWelcomeBackPresentation()", change)

if __name__ == "__main__":
    unittest.main(verbosity=2)
