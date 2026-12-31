"""Source/catalog audit for actual report copy; no diary data read."""
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
SOURCE = (APP / "BearyAnnualReportViewController.swift").read_text() + (APP / "BearyAnnualReportData.swift").read_text("utf-8") + (APP / "BearyAnnualReportRenderingViews.swift").read_text("utf-8")
STRINGS = json.loads((APP / "Localizable.xcstrings").read_text())["strings"]


def text(key, language):
    return STRINGS["annual_report." + key]["localizations"][language]["stringUnit"]["value"]


class AnnualReportCopy(unittest.TestCase):
    def test_weekday_prefix_and_band_formula(self):
        self.assertEqual(text("weekday_note_prefix", "en"), "On %@, you wrote ")
        self.assertIn('NSLocalizedString("annual_report.weekday_note_prefix", comment: ""), bestName)', SOURCE)
        self.assertIn("let bestName = tiedWeekdayNames(data.weekdayCounts, peak: true)", SOURCE)
        self.assertIn("averageDaysPerEntry = total > 0 ? Double(elapsedDays) / Double(total) : 0", SOURCE)
        self.assertIn('NSLocalizedString("annual_report.band_sub", comment: "") as NSString, data.total, data.averageDaysPerEntry)', SOURCE)
        self.assertEqual(text("band_sub", "en"), "Entries: %d · one every %.1f days on average")

    def test_mood_sub_means_first_mood_not_raw_marker(self):
        for language in ("en", "zh-Hans"):
            self.assertNotIn("[mood:]", text("moods_sub", language))
        self.assertIn('BearyText.firstMoodKey(in: entry.content ?? "")', SOURCE)
        self.assertIn("for entry in yearEntries where !entry.isFaceLocked", SOURCE)
        self.assertIn('noteLabel(NSLocalizedString("annual_report.moods_sub", comment: ""))', SOURCE)

    def test_replay_and_monthly_count_slots(self):
        self.assertEqual(text("replay", "zh-Hans"), "再看一遍")
        self.assertRegex(SOURCE, r"func replayTapped\(\)\s*\{\s*goToPage\(0\)")
        self.assertIn("action: #selector(replayTapped)", SOURCE)
        for suffix, fields, args in (
            ("monthly_note", ["%d", "%d", "%d", "%d"], "bestMonth, peak, leastMonths[0], leastCount"),
            ("monthly_note_most_only", ["%d", "%d"], "bestMonth, peak"),
            ("monthly_note_multi", ["%d", "%d", "%@", "%d"], "bestMonth, peak, joined, leastCount"),
        ):
            for language in ("en", "zh-Hans"):
                self.assertEqual(re.findall(r"%[d@]", text(suffix, language)), fields)
            self.assertIn(f'NSLocalizedString("annual_report.{suffix}", comment: ""), {args})', SOURCE)

    def test_wordprint_and_plural_are_not_empty_or_character_count(self):
        self.assertIn("Counting words", text("words_loading", "en"))
        self.assertIn('if wordprint == nil {\n            let placeholder = noteLabel(NSLocalizedString("annual_report.words_loading", comment: ""))', SOURCE)
        self.assertIn("BearyProfilePersonalLogic.wordprintAsync", SOURCE)
        for key in ("cities_top_unit", "cover_sub_prefix", "longest_note1", "longest_note2", "monthly_sub",
                    "trivia_exclaim", "trivia_gap", "trivia_most_day", "weekday_sub"):
            plural = STRINGS["annual_report." + key]["localizations"]["en"]["variations"]["plural"]
            self.assertEqual(set(plural), {"one", "other"})
            for unit in plural.values():
                self.assertTrue(unit["stringUnit"]["value"].strip())


if __name__ == "__main__":
    unittest.main()
