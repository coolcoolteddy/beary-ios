"""Source contracts only. Real gesture and table measurements live in the offline UIKit probe."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (APP / ("Beary" + name + ".swift")).read_text(encoding="utf-8")

entry = read("TimelineEntry").split("func scrollToTop()", 1)[0]
header = read("TimelineHeader")
chrome = read("ChromeTopBar")

class SeamGeometry(unittest.TestCase):
    def test_layout_and_publications_share_one_idle_writer(self):
        self.assertNotIn("tableView.contentInset.top +=", entry)
        self.assertNotIn("layoutIfNeeded()", entry)
        self.assertNotIn("UIView.animate(", entry)
        self.assertEqual(entry.count("tableView.contentInset = "), 1)
        writer = entry.index("tableView.contentInset = ")
        for busy in ("isTracking", "isDragging", "isDecelerating", "hasUncommittedUpdates",
                     "syncSeamPullActive", "releasing"):
            self.assertIn(busy, entry[:writer])
        self.assertIn("syncSeamWantsVisible", entry[:writer])
        self.assertIn("syncSeamCurrentHeight", entry[:writer])

    def test_reentry_and_tracker(self):
        scroll = header.split("func scrollViewDidScroll(", 1)[1].split("func scrollViewDidEndDragging", 1)[0]
        self.assertLess(scroll.index("seamGeometry.applying"), scroll.index("updateCustomPullIndicator()"))
        self.assertLess(scroll.index("seamGeometry.applying"), scroll.index("chromeScrollTracker.update"))
        self.assertIn("chromeScrollTracker.rebase", entry)
        self.assertIn("max(offset.y, -top)", entry)
        self.assertIn("UIView.performWithoutAnimation", entry)

    def test_deferred_geometry_never_replays_a_captured_command(self):
        retry = entry.split("let work = DispatchWorkItem", 1)[1].split("seamGeometry.retry = work", 1)[0]
        self.assertIn("[weak self]", retry)
        self.assertIn("self.syncSeamVisibilityChanged()", retry)
        self.assertNotIn("contentOffset", retry)
        self.assertIn("seamGeometry.retry?.cancel()", entry)
        self.assertIn("seamGeometry.suspend()", read("TimelineViewController"))
        settle = read("TimelineEntry").split("func consumePendingSyncRefreshIfNeeded()", 1)[1]
        self.assertLess(settle.index("seamGeometry.pending"), settle.index("guard timelineSyncRefresh.pending"))

    def test_banner_and_clipping_share_applied_height(self):
        slot = chrome.split("private var syncSeamSlotHeight", 1)[1].split("func updateSyncSeamInteractivity", 1)[0]
        self.assertIn("timelineVC.seamGeometry.height", slot)
        self.assertIn("slot.height = height", slot)
        self.assertIn("syncSeamPullActive ? 0 : max(0, height - syncSeamSlotHeight)", slot)
        self.assertNotIn("setSyncSeamSlotVisible", chrome)
        self.assertNotIn("setSyncSeamReserved", chrome)

    def test_release_and_interrupt(self):
        end = header.split("func scrollViewDidEndDragging", 1)[1].split("func scrollViewDidEndDecelerating", 1)[0]
        self.assertLess(end.index("releasing = true"), end.index("beginCustomPullRefresh()"))
        self.assertIn("pullDisarmProgress", end)
        self.assertIn("link === seamGeometry.link", entry)
        self.assertIn("UIAccessibility.isReduceMotionEnabled", entry)
        self.assertIn("syncSeamPullActive", chrome.split("func updateSyncSeamScroll", 1)[1].split("func updateSyncSeamInteractivity", 1)[0])
        self.assertIn("static let syncedLinger: TimeInterval = 0.6", chrome)

if __name__ == "__main__":
    unittest.main()
