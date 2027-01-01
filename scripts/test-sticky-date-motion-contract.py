"""Offline motion/source contract for approved date handoff. No app/device/CI."""
import math
import unittest
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]/"ios/App/App"
header=(ROOT/"BearyTimelineHeader.swift").read_text()
cell=(ROOT/"BearyTimelineCell.swift").read_text()
batch=(ROOT/"BearyBatchSelect.swift").read_text()

def ease(x):
    t=min(1,max(0,x))
    return t*t*(3-2*t)
def handoff(top, meta):
    return ease((top-meta+47)/54)
def first(top,meta):
    return ease((top-meta+10)/30)
def source(top,meta,previous):
    return 1-ease((top-meta+(47 if previous else 26))/32)
def pair(top,meta):
    p=handoff(top,meta)
    return (math.sqrt(1-p),-19*p,math.sqrt(p),19*(1-p))

class StickyMotion(unittest.TestCase):
    def test_approved_tracks_never_blank_and_reversible(self):
        meta=100
        self.assertEqual(pair(meta-47,meta),(1,0,0,19))
        self.assertEqual(pair(meta+7,meta),(0,-19,1,0))
        for top in range(meta-47,meta+8):
            old,old_y,new,new_y=pair(top,meta)
            self.assertGreaterEqual(max(old,new),math.sqrt(.5)-1e-12)
            self.assertLessEqual(abs(old_y),19)
            self.assertLessEqual(abs(new_y),19)
            self.assertEqual(pair(top,meta),pair(top,meta))
        points=list(range(meta-47,meta+8))
        self.assertEqual([pair(x,meta) for x in points],[pair(x,meta) for x in reversed(points)][::-1])
    def test_first_source_to_overlay_and_terminal_retreat(self):
        meta=120
        self.assertEqual(first(meta-10,meta),0)
        self.assertEqual(first(meta+20,meta),1)
        for top in range(meta-26,meta+21):
            self.assertGreater(max(source(top,meta,False),first(top,meta)),0)
        self.assertEqual(source(meta-15,meta,True),0)
        end=300;height=34
        self.assertEqual(ease((end-height-end+height)/height),0)
        self.assertEqual(ease((end-end+height)/height),1)
    def test_virtual_previous_retirement_matches_first_curve(self):
        meta=100
        # At +7 the handoff is complete, but the first-appearance curve has
        # not finished; changing branches there would dim an already-pinned date.
        self.assertEqual(handoff(meta+7,meta),1)
        self.assertLess(first(meta+7,meta),1)
        self.assertEqual(first(meta+20,meta),handoff(meta+20,meta))
        self.assertIn("top < meta + 20",header)
        self.assertNotIn("top - rect.maxY <= 80",header)
    def test_native_wiring_scope_and_no_independent_timer(self):
        code=header.split("func updateStickyHeader()",1)[1].split("func scrollViewDidScroll",1)[0]
        motion=header.split("private enum BearyStickyDateMotion",1)[1].split("private struct BearyStickyDateRun",1)[0]
        self.assertIn("top - meta + 47) / 54",motion)
        self.assertIn("top - meta + 10) / 30",motion)
        self.assertIn("sqrt(max(0, enter * (1 - exit)))",code)
        self.assertIn("19 * (1 - enter - exit)",code)
        self.assertNotIn("DispatchQueue",code)
        self.assertNotIn("UIView.animate",code)
        self.assertIn("UIAccessibility.isReduceMotionEnabled",code)
        self.assertIn("stickyIncomingHeaderView",code)
        self.assertIn("stickyHeaderContainer.clipsToBounds = true",header)
        self.assertIn("stickyHeaderContainer.isUserInteractionEnabled = false",header)
        self.assertIn("BearyChromeMetrics.topHeaderHeight",header)
        self.assertIn("stickyDateBarBottom(in: view)",header)
        self.assertIn("paperSourcePath(display)",header)
        self.assertIn("cell.displayedEntryId == id",header)
        self.assertIn("!isDayPanelSection",header)
        self.assertIn("!isPinnedSection",header)
        self.assertIn("setStickyDateSourceOpacity(1)",cell.split("override func prepareForReuse()",1)[1])
        self.assertIn("dateRow.dateHeader",cell.split("func setStickyDateSourceOpacity",1)[1].split("// 插入",1)[0])
        self.assertIn("topBar.convert(topBar.bounds, to: view).maxY",batch)
if __name__=="__main__": unittest.main()
