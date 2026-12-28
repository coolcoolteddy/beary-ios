#!/usr/bin/env python3
"""Source contract for real Review footer entrypoints; no UIKit timing claims."""
from pathlib import Path
import re
import subprocess
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = "ios/App/App"
REF = None
if len(sys.argv) > 2 and sys.argv[1] == "--source-ref":
    REF = sys.argv[2]
    del sys.argv[1:3]


def read(name):
    relative = f"{APP}/BearyProfileViewController{name}.swift"
    if REF:
        return subprocess.check_output(["git", "-C", str(ROOT), "show", f"{REF}:{relative}"], text=True)
    return (ROOT / relative).read_text(encoding="utf8")


def section(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class FooterSinglePass(unittest.TestCase):
    def test_real_alias_and_width_guard_are_unchanged(self):
        helpers = read("Helpers")
        alias = section(helpers, "func layoutHeaderForced(widthValue: CGFloat) {", "\n    }")
        self.assertEqual(alias.strip(), "refreshFooter()")
        footer = section(read("Layout"), "func refreshFooter()", "func buildModulesPage()")
        self.assertIn("guard isViewLoaded, viewerUserIdValue != nil", footer)
        self.assertIn("headerWidthValue > 0 ? headerWidthValue : moduleScrollView.bounds.width", footer)
        self.assertIn("guard footerWidth > 0 else { return }", footer)
        self.assertEqual(footer.count("layoutModuleLayer(photosView:"), 1)
        # The independent random-shuffle trigger remains in its old location.
        self.assertIn("if headerWidthValue > 0 { layoutHeaderForced(widthValue: headerWidthValue) }", read("Random"))

    def test_three_module_branches_layout_once(self):
        render = section(read("Modules"), "func renderModules()", "func refreshMapEntry()")
        failure = section(render, "if modulesLoadFailed || modulesCorpusPartial", "BearyMotion.setHidden(true, on: modulesRetryRow)")
        initial = section(render, "guard modulesCorpusComplete else", "showingCachedStats = false")
        complete = render.split("showingCachedStats = false")[-1]
        for branch in (failure, initial, complete):
            self.assertEqual(branch.count("refreshFooter()"), 1)
            self.assertNotIn("layoutHeaderForced(", branch)
            self.assertIn("modulesHeightConstraint.isActive", branch)
        self.assertIn("updatePhotoSurfaces()", render)
        self.assertIn("refreshReviewWeek()", render)
        self.assertIn("playModulesEntranceIfNeeded()", complete)

    def test_async_stats_and_cached_snapshot_layout_once(self):
        stats = section(read("Stats"), "func syncModulesContainerVisibilityAfterAsyncStats()", "func renderHeatmap(")
        visible = section(stats, "if anyVisible, modulesContainer.isHidden", "} else if !anyVisible")
        self.assertEqual(visible.count("refreshFooter()"), 1)
        self.assertNotIn("layoutHeaderForced(", visible)
        self.assertLess(visible.index("refreshFooter()"), visible.index("fadeInViewIfAppearing"))
        snap = read("Snapshot")
        cached = section(snap, "func applyStatsSnapshot(", "func renderHeatmapFromSnapshot")
        self.assertEqual(cached.count("refreshFooter()"), 1)
        self.assertNotIn("layoutHeaderForced(", cached)
        self.assertLess(cached.index("refreshFooter()"), cached.index("fadeInViewIfAppearing"))
        boundary = section(snap, "func refreshYearEntranceForCurrentDate(", "func renderThisDayFromSnapshot")
        self.assertEqual(boundary.count("refreshFooter()"), 1)
        self.assertNotIn("layoutHeaderForced(", boundary)
        self.assertIn("syncModulesContainerVisibilityAfterAsyncStats()", boundary)

    def test_focus_preservation_precedes_the_only_layout(self):
        helpers = read("Helpers")
        entry = section(helpers, "func refreshModulesLayoutPreservingInputFocus() {", "\n    }")
        self.assertEqual(entry.strip(), "refreshFooterPreservingInputFocus()")
        protected = section(helpers, "func refreshFooterPreservingInputFocus()", "editingTextView.selectedRange")
        order = ["firstResponderTextView(in: modulesContainer)", "editingTextView?.selectedRange",
                 "refreshFooter()", "editingTextView.window != nil", "editingTextView.becomeFirstResponder()"]
        offsets = [protected.index(token) for token in order]
        self.assertEqual(offsets, sorted(offsets))
        self.assertEqual(protected.count("refreshFooter()"), 1)

    def test_authority_checks_still_execute_for_retained_people(self):
        layout = read("Layout")
        ordered = ["let peopleExposure = BearyPeopleStore.currentExposure()",
                   "let people = BearyPeopleStore.displayedPeople(in: peopleExposure)",
                   "if cachedPeopleModuleSignature == peopleSignature",
                   "peopleStamp?.isCurrentForPresentation() == true"]
        indices = [layout.index(token) for token in ordered]
        self.assertEqual(indices, sorted(indices))


if __name__ == "__main__":
    unittest.main()
