"""Offline source checks and Gregorian column oracle. UIKit is exercised separately."""
from calendar import Calendar
from datetime import timedelta
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def read(name):
    return (APP / (name + ".swift")).read_text(encoding="utf8")


class WeekStart(unittest.TestCase):
    def test_settings_and_invalidation(self):
        settings = read("BearySettingsViewControllerGeneral")
        self.assertIn("[0, 2, 3, 4, 5, 6, 7, 1]", settings)
        self.assertIn("illustration: .calendar", settings)
        self.assertIn("weekStartButton?.accessibilityValue", settings)
        self.assertIn("applyWeekChoice(0)", settings)
        delegate = read("AppDelegate")
        for trigger in ("currentLocaleDidChangeNotification", "didBecomeActiveNotification", "weekChoiceChanged"):
            self.assertIn(trigger, delegate)
        self.assertIn("guard current != firstWeekday", delegate)
        for name in ("BearyTimelineViewController", "BearyYearReviewFancyViewController",
                     "../BearyWidget/BearyWidgetSnapshotWriter"):
            self.assertIn("BearyBeijingDay.weekStartChanged", read(name))
        handler = read("BearyTimelineCalendarLoad").split("func weekStartChanged()", 1)[1].split("func renderCalendar()", 1)[0]
        for call in ("refreshWeekdayOrder()", "renderCalendar()", "refreshHeaderHeight()"):
            self.assertIn(call, handler)
        for state in ("calendarAnchor", "calendarDisplayedMonth", "selectedDayKey"):
            self.assertNotIn(state + " =", handler)

    def test_shared_date_and_primary_store_authority(self):
        models = read("BearyAPIModels")
        self.assertIn("var isCountable: Bool { !isArchived && !isPlaceholder && !isSample }", models)
        self.assertIn("var isSyncable: Bool { !isDeviceOnly }", models)
        store = read("BearyEntrySyncStore")
        marker = store.split("static func strictLocalCompletionMarker(", 1)[1].split("static func loadStrictLocalCompletionMarker(", 1)[0]
        self.assertIn("marker.accountId == localBucketAccountId", marker)
        self.assertIn("!BearyStoreSchema.isNewerThanSupported(data)", marker)
        marker_load = store.split("static func loadStrictLocalCompletionMarker(", 1)[1].split("///", 1)[0]
        self.assertIn("completionMarkerURL(accountId: accountId)", marker_load)
        self.assertIn("strictLocalCompletionMarker(from: bytes)", marker_load)
        self.assertIn("legacyAccountDir(accountId: localBucketAccountId)", store)
        self.assertIn("accountId: localBucketAccountId", store.split("static func writeCompletion(", 1)[1].split("///", 1)[0])
        self.assertIn("(0..<7)", read("BearyBeijingDay"))
        self.assertIn("BearyBeijingDay.localizedFormatter(", read("BearyNativeText"))

    def test_month_and_week_columns(self):
        self.assertIn("(weekday - firstWeekday + 7) % 7", read("BearyBeijingDay"))
        self.assertIn("(firstWeekday - BearyBeijingDay.localeFirstWeekday + 7) % 7",
                      read("BearyTimelineCalendarLoad"))
        for first in range(1, 8):
            oracle = Calendar((first + 5) % 7)
            for year in range(2022, 2030):
                for month in range(1, 13):
                    for row in oracle.monthdatescalendar(year, month):
                        for anchor in row:
                            weekday = anchor.isoweekday() % 7 + 1
                            start = anchor - timedelta(days=(weekday - first + 7) % 7)
                            self.assertEqual(start, row[0])
                            self.assertEqual(anchor, row[(weekday - first + 7) % 7])


if __name__ == "__main__":
    unittest.main()
