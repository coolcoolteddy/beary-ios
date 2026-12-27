"""Review canvas regression gates. No application data is accessed."""
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def read(page):
    return (APP / ("Beary" + page + ".swift")).read_text("utf-8")


class ContinuousPaper(unittest.TestCase):
    def test_item_has_all_scroll_states_without_global_styling(self):
        paper = read("ReviewPaper")
        for key in ("standard", "scrollEdge", "compact", "compactScrollEdge"):
            self.assertIn(f"item.{key}Appearance = bar", paper)
        for expected in ("bar.backgroundEffect = nil", "bar.backgroundColor = page",
                         "bar.shadowColor = .clear", "controller.view.backgroundColor = page",
                         "if #available(iOS 26.0, *)", "topEdgeEffect.isHidden = true"):
            self.assertIn(expected, paper)
        for forbidden in ("UINavigationBar.appearance(", "UIBlurEffect(", ".withAlphaComponent("):
            self.assertNotIn(forbidden, paper)

    def test_reader_and_full_bleed_views_keep_own_canvas(self):
        review = read("ProfileViewController")
        self.assertIn("BearyReviewPaper.apply(to: self)", review)
        self.assertIn("scroll.backgroundColor = BearyReviewPaper.page", review)
        self.assertIn("BearyReviewPaper.keepTopClear(scroll)", review)
        people = read("People")
        self.assertEqual(people.count("BearyReviewPaper.apply(to: self)"), 2)
        self.assertEqual(people.count("BearyReviewPaper.keepTopClear(tableView)"), 2)
        self.assertIn("topBar.backgroundColor = view.backgroundColor", read("YearReviewFancyViewController"))
        self.assertIn("topBar.backgroundColor = .clear", read("AnnualReportViewController"))
        for page in ("HeatmapView", "ProfilePhotosViewController", "DiaryMapViewController", "Wordprint"):
            self.assertIn("view.backgroundColor = BearyReviewPaper.page", read(page))
        self.assertIn("bar.backgroundColor = BearyReviewPaper.page", read("ProfilePhotosViewController"))
        maps = read("DiaryMapViewController")
        self.assertIn("mapTopBar.backgroundColor = BearyReviewPaper.page", maps)
        self.assertIn("mapView.topAnchor.constraint(equalTo: mapTopBar.bottomAnchor)", maps)

    def test_local_assets_and_single_column(self):
        for name in ("icon_clock", "icon_diary", "icon_mail", "icon_calendar", "icon_photos", "icon_location"):
            self.assertTrue(any((APP / "Assets.xcassets").rglob(name + ".imageset")), name)
        self.assertIn("abs(moduleContentView.frame.width - headerWidthValue)", read("ProfileViewController"))
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text("utf-8")
        self.assertEqual(sum("/* BearyReviewPaper.swift " in line for line in project.splitlines()), 4)


if __name__ == "__main__":
    unittest.main()
