#!/usr/bin/env python3
"""Offline contract checks; no simulator, network or CI."""
import importlib.util
from pathlib import Path
import subprocess
import sys
import unittest

SCRIPT = Path(__file__).with_name("beary-visual-preview.py")
spec = importlib.util.spec_from_file_location("selector", SCRIPT)
selector = importlib.util.module_from_spec(spec)
spec.loader.exec_module(selector)

def paths(*names):
    return ["ios/App/App/" + name + ".swift" for name in names]

class SelectionTests(unittest.TestCase):
    def test_existing_static_cases_and_deduplication(self):
        selected = selector.select(paths("BearyTimelineCell", "BearyTimelineTableView",
            "BearySettingsViewController", "BearySettingsEditor", "BearyDetailViewController"))
        self.assertEqual(set(selected), {"test01Timeline", "test13Settings", "test61SettingsEditor", "test05Detail"})

    def test_no_extra_auto_tests_or_incorrect_review_claim(self):
        change = paths("BearyReviewMomentView", "BearyProfileViewControllerLayout",
            "BearyProfileViewControllerModules", "BearyHeatmapView", "BearyReviewWeek",
            "BearyPaperDecorations", "BearyBatchSelect", "BearyChromePages", "TodayPaper", "BearyToday")
        self.assertEqual(selector.select(change), {})
        self.assertEqual(set(selector.required_evidence(change)), {"review", "paper", "three-pages", "detail"})
        report = selector.evidence_report(change, selector.select(change))
        self.assertIn("Selected screenshot methods: none", report)
        self.assertIn("另需原生证据", report)
        self.assertIn("test07Profile is skipped", report)

    def test_setting_and_detail_static_shots_do_not_claim_transitions(self):
        change = paths("BearySettingsViewControllerLayout", "BearyDetailViewControllerRender")
        self.assertEqual(set(selector.select(change)), {"test13Settings", "test05Detail"})
        self.assertEqual(set(selector.required_evidence(change)), {"settings-detail", "detail"})

    def test_scenery_budget_stays_specific(self):
        change = paths("BearyQuietLandscape", "BearyQuietLandscapeViews", "BearyToday")
        self.assertEqual(selector.select(change), {"testTodayLocalScenery":"Today"})
        self.assertEqual(selector.select(paths("BearyToday")), {})

    def test_unrelated_paths_do_not_select(self):
        paths = ["ios/App/BearyCoreTests/BearyTodayTests.swift", "docs/BearyReviewPaper.swift", "README.md"]
        self.assertFalse(selector.select(paths))
        self.assertFalse(selector.required_evidence(paths))

    def test_pure_art_and_numbers_need_real_evidence(self):
        for name in ["Assets.xcassets/TabDawn.imageset/Contents.json",
                     "Assets.xcassets/TodayNote.imageset/TodayNote.png",
                     "QuietMotion/Cover.json", "Fonts/Ink.otf"]:
            self.assertIn("art", selector.required_evidence(["ios/App/App/" + name]))
        self.assertIn("ink", selector.required_evidence(paths("BearyInkNumerals")))
        self.assertIn("ink", selector.required_evidence(paths("BearyAnnualPaper")))

    def test_one_frame_per_host_ordered_and_deduped(self):
        self.assertEqual(selector.page_plan(paths("BearyChromePages", "BearyToday", "BearyReviewWeek")),
                         ["diary", "review", "today"])
        self.assertEqual(selector.page_plan(paths("BearyBatchSelect", "BearyTimelineCell")),
                         ["diary", "today"])
        self.assertEqual(selector.page_plan(paths("BearyComposerQuote", "BearySettingsEditor")),
                         ["composer", "editor"])
        self.assertEqual(selector.page_plan(paths("BearySyncTransport", "BearyYearReview")), [])
        self.assertEqual(selector.page_plan(["docs/BearyToday.swift", "ios/App/BearyCoreTests/BearyTimeline.swift"]), [])

    def test_static_targets_are_enumerated(self):
        for name in selector.ROUTES.values():
            self.assertIn(name, selector.PAGES)
        self.assertEqual(selector.PAGES["today"], ("timeline", "-BearyPileToday"))

    def test_report_entry_point(self):
        result = subprocess.run([sys.executable, "-B", str(SCRIPT), "report"],
            input="ios/App/App/BearyHeatmapView.swift\n", text=True, check=True, capture_output=True)
        self.assertIn("review: Review main layout", result.stdout)
        self.assertIn("Selected screenshot methods: none", result.stdout)

if __name__ == "__main__":
    unittest.main()

