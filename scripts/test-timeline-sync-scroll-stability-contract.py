#!/usr/bin/env python3
"""Proven production wiring for timeline sync/read and header geometry; native probes are separate."""
from pathlib import Path
import os
import subprocess
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = "ios/App/App/"

def read(name):
    path = APP + name
    ref = os.getenv("BEARY_SOURCE_REF")
    return (subprocess.check_output(["git", "show", f"{ref}:{path}"], cwd=ROOT, text=True)
            if ref else (ROOT / path).read_text())

class TimelineScrollStabilityContract(unittest.TestCase):
    def test_live_header_is_not_zeroed_to_measure_or_restored_each_layout(self):
        header = read("BearyTimelineHeader.swift")
        section = header.split("func refreshHeaderHeight()", 1)[1].split("/// TL-4", 1)[0]
        fitting = section.split("func fittingHeaderHeight()", 1)[1]
        self.assertNotIn("headerContainer.frame =", fitting)
        self.assertNotIn("height: 0)", section)
        self.assertIn("abs(headerContainer.frame.height - size) >= 0.5", section)
        self.assertEqual(section.count("tableView.tableHeaderView = headerContainer"), 1)
        layout = read("BearyTimelineViewController.swift")
        fitting_call = layout.split("let fitting = fittingHeaderHeight()", 1)[1].split("updateStickyHeader()", 1)[0]
        self.assertNotIn("headerContainer.frame =", fitting_call)

    def test_refresh_is_single_flight_authorized_and_rejects_unstable_read(self):
        entry = read("BearyTimelineEntry.swift")
        refresh = entry.split("func refreshTimelineFromLocalAfterSync(accountId: Int)", 1)[1].split("private struct SyncViewportAnchor", 1)[0]
        self.assertIn("timelineSyncRefresh.request(blocked: syncRefreshBlocksLayout)", refresh)
        self.assertIn("BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket))", refresh)
        self.assertIn("self.timelineSyncRefresh.finish(token)", refresh)
        self.assertIn("authority.admits(self.timelineReadContext(bucket))", refresh)
        self.assertIn("revisionBeforeRead == revisionAfterRead", refresh)
        self.assertIn("revisionAfterRead == BearyEntrySyncStore.archiveRevision(accountId: accountId)", refresh)
        self.assertIn("self.timelineSyncRefresh.deferUnstableReadOnce()", refresh)
        self.assertLess(refresh.index("authority.admits"), refresh.index("self.applySyncedLocalTimeline"))
        self.assertIn("tableView.isTracking || tableView.isDragging || tableView.isDecelerating", entry)
        self.assertIn("timelineSyncRefresh.retire()", read("BearyTimelineViewController.swift"))

    def test_changed_snapshot_restores_verified_visible_occurrence_after_header_and_footer(self):
        entry = read("BearyTimelineEntry.swift")
        capture = entry.split("private func captureSyncViewportAnchors()", 1)[1].split("private func restoreSyncViewport", 1)[0]
        self.assertIn("cell.displayedEntryId == occurrence.entryID", capture)
        restore = entry.split("private func restoreSyncViewport(", 1)[1].split("/// 同步后本地全量落表", 1)[0]
        self.assertIn("anchor.occurrence.resolve(in: identities)", restore)
        self.assertIn("BearyScrollAnchor.clampedOffsetY", restore)
        apply = entry.split("func applySyncedLocalTimeline(", 1)[1]
        self.assertIn("let anchors = wasAtTop ? [] : captureSyncViewportAnchors()", apply)
        self.assertLess(apply.index("let anchors = wasAtTop ? [] : captureSyncViewportAnchors()"), apply.index("timelineEntries = shown"))
        self.assertLess(apply.index("refreshHeaderHeight()"), apply.index("restoreSyncViewport(anchors"))
        self.assertLess(apply.index("updateChrome()"), apply.index("restoreSyncViewport(anchors"))
        self.assertIn("cell.retryRecoveredNormalPhotos", apply)


    def test_pending_settle_rechecks_long_tracking_and_batch_and_resumes_on_real_page_entry(self):
        entry = read("BearyTimelineEntry.swift")
        gate = read("BearyEntrySyncStore.swift").split("struct TimelineSyncRefreshGate", 1)[1].split("struct TimelineSyncOccurrence", 1)[0]
        vc = read("BearyTimelineViewController.swift")
        header = read("BearyTimelineHeader.swift")
        consume = entry.split("func consumePendingSyncRefreshIfNeeded()", 1)[1].split("private func schedulePendingSyncRefreshIdleCheck", 1)[0]
        probe = entry.split("private func schedulePendingSyncRefreshIdleCheck()", 1)[1].split("func refreshTimelineFromLocalAfterSync", 1)[0]
        self.assertIn("schedulePendingSyncRefreshIdleCheck()", consume)
        self.assertIn("self.consumePendingSyncRefreshIfNeeded()", probe)
        self.assertIn("syncRefreshCanRun", probe)
        self.assertIn("fireIdleRetry(retry.token)", probe)
        self.assertIn("pending, active == nil, idleRetry == nil", gate)
        self.assertIn("min(delay * 2, 2)", gate)
        self.assertIn("cancelIdleRetry()", gate.split("mutating func retire()", 1)[1])
        self.assertIn("func setSyncRefreshPageVisible", entry)
        setter = entry.split("func setSyncRefreshPageVisible", 1)[1].split("func consumePending", 1)[0]
        self.assertIn("cancelIdleRetry()", setter)
        self.assertIn("consumePendingSyncRefreshIfNeeded()", setter)
        self.assertIn("setSyncRefreshPageVisible(true)", vc.split("func pageDidEnter()", 1)[1].split("\n    }", 1)[0])
        self.assertIn("setSyncRefreshPageVisible(false)", vc.split("func pageDidLeave()", 1)[1].split("\n    }", 1)[0])
        self.assertIn("consumePendingSyncRefreshIfNeeded()", vc.split("func viewDidAppear(", 1)[1].split("\n    }", 1)[0])
        self.assertIn("cancelIdleRetry()", vc.split("func viewWillDisappear(", 1)[1].split("\n    }", 1)[0])
        self.assertIn("consumePendingSyncRefreshIfNeeded()", header.split("func handleWelcomeBackSceneActivation", 1)[1].split("\n    }", 1)[0])
        self.assertIn(".foregroundActive", entry.split("private var syncRefreshCanRun", 1)[1].split("private var syncRefreshBlocksLayout", 1)[0])

    def test_real_split_column_visibility_independent_of_appearance_and_edge_preview(self):
        entry = read("BearyTimelineEntry.swift")
        vc = read("BearyTimelineViewController.swift")
        chrome = read("SceneDelegate.swift")
        pages = read("BearyChromePages.swift")
        self.assertIn("syncRefreshPageVisible && !syncRefreshAppearanceSuspended", entry)
        setter = entry.split("func setSyncRefreshPageVisible", 1)[1].split("func consumePending", 1)[0]
        self.assertIn("guard syncRefreshPageVisible != visible else { return }", setter)
        self.assertNotIn("syncRefreshAppearanceSuspended =", setter)
        columns = chrome.split("func applyPageColumns(wantDesktop: Bool, wantSplit: Bool)", 1)[1].split("func registerSplitChromeConstraints", 1)[0]
        self.assertIn("let timelineColumnVisible = currentPage == .timeline", columns)
        self.assertIn("|| (wantSplit && (currentPage == .search || currentPage == .me))", columns)
        self.assertIn("timelineVC?.setSyncRefreshPageVisible(timelineColumnVisible)", columns)
        self.assertLess(columns.index("timelineVC?.view.isHidden = !wantSplit"), columns.index("timelineVC?.setSyncRefreshPageVisible"))
        self.assertNotIn("setSyncRefreshPageVisible", pages)
        leave = vc.split("func pageDidLeave()", 1)[1].split("\n    }", 1)[0]
        for effect in ("responsePicker.leave()", "lockMenu.leave()", "christmasSnowOverlay?.dismiss()"):
            self.assertIn(effect, leave)
        self.assertNotIn("festivalFallOverlay", vc)
        self.assertIn("syncRefreshAppearanceSuspended = true", vc.split("func viewWillDisappear(", 1)[1].split("\n    }", 1)[0])
        self.assertIn("syncRefreshAppearanceSuspended = false", vc.split("func viewDidAppear(", 1)[1].split("\n    }", 1)[0])

    def test_absolute_top_stays_top_and_accepted_equal_snapshot_invalidates_old_cache_handoff(self):
        entry = read("BearyTimelineEntry.swift")
        restore = entry.split("private func restoreSyncViewport(", 1)[1].split("/// 同步后本地全量落表", 1)[0]
        apply = entry.split("func applySyncedLocalTimeline(", 1)[1]
        self.assertIn("let wasAtTop = offset.y <= -tableView.adjustedContentInset.top + 0.5", apply)
        self.assertIn("wasAtTop ? [] : captureSyncViewportAnchors()", apply)
        self.assertIn("var target = wasAtTop ? minimum", restore)
        self.assertIn("for anchor in wasAtTop ? [] : anchors", restore)
        self.assertIn("restoreSyncViewport(anchors, fallback: offset, wasAtTop: wasAtTop)", apply)
        self.assertEqual(apply.count("timelineCacheLoad &+= 1"), 1)
        self.assertLess(apply.index("timelineCacheLoad &+= 1"), apply.index("if unchanged"))
        self.assertLess(apply.index("if unchanged"), apply.index("tableView.reloadData()"))

if __name__ == "__main__":
    unittest.main()
