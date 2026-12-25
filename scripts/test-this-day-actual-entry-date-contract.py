#!/usr/bin/env python3
"""Static route and synthetic civil-day fixtures; no actual user data or UIKit runtime."""
import calendar
from datetime import date, datetime
from pathlib import Path
import unittest
from zoneinfo import ZoneInfo

app = Path(__file__).resolve().parents[1] / "ios/App/App"
s = (app / "BearyProfileViewControllerThisDay.swift").read_text()
logic = (app / "BearyProfilePersonalModules.swift").read_text()
route = s.split("func renderThisDayWithEntries(", 1)[1].split("func thisDayYearRowLabel", 1)[0]
group = logic.split("static func thisDayHistoryByYear(", 1)[1].split("// MARK: - 记忆回访", 1)[0]

# Selection, visibility, grouping and ordering stay inherited; only date projection changes.
assert "thisDayHistoryByYear(entries: visible, today: effectiveToday, calendar: calendar)" in route
assert "let history = grouped.first" in route
assert "let history = history, let main = history.entries.first," in route
assert "let createdAt = main.createdAt else" in route
assert "thisDayMainEntry = nil" in route and "BearyMotion.setHidden(true, on: thisDayCard)" in route
assert "thisDayMainEntry = main" in route
assert "let metaDate = Date(millisecondsSince1970: createdAt)" in route
assert "let meta = BearyLocalizedDate.yearMonthDayString(from: metaDate, timeZone: main.diaryCalendar.timeZone)" in route
assert "thisDayMetaLabel.text = meta" in route
assert "[meta, thisDayTitle, body.string]" in route
assert "dateFromComponents(year: history.year, month: month, day: day" not in route
assert "guard entry.isContentVisible else { continue }" in group
assert "entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)" in group
assert "leapDayFallback" in group
assert "return byYear.keys.sorted(by: >)" in group

def local_day(ms, timezone):
    try:
        tz = ZoneInfo(timezone or "Asia/Shanghai")
    except (KeyError, ValueError):
        tz = ZoneInfo("Asia/Shanghai")
    return datetime.fromtimestamp(ms / 1000, tz).date()

def ms(utc_iso):
    return int(datetime.fromisoformat(utc_iso).timestamp() * 1000)

def match_and_pick(entries, today):
    hits = []
    for item in entries:
        _, stamp, timezone, visible = item
        if stamp is None or not visible:
            continue
        day = local_day(stamp, timezone)
        leap = (today.month, today.day) == (2, 28) and not calendar.isleap(today.year) and (day.month, day.day) == (2, 29)
        if day.year < today.year and ((day.month, day.day) == (today.month, today.day) or leap):
            hits.append((day.year, stamp, item))
    if not hits:
        return None
    chosen = max(hits, key=lambda t: (t[0], t[1]))[2]
    return chosen[0], local_day(chosen[1], chosen[2])

class TestHistoryCivilDate(unittest.TestCase):
    def test_non_leap_fallback_displays_real_leap_day(self):
        fixtures = [
            ("regular", ms("2024-02-28T12:00:00+00:00"), "Asia/Shanghai", True),
            ("leap", ms("2024-02-29T16:00:00+00:00"), "America/New_York", True),
            ("newer-locked", ms("2025-02-28T12:00:00+00:00"), "Asia/Shanghai", False),
        ]
        self.assertEqual(match_and_pick(fixtures, date(2025, 2, 28)), ("leap", date(2024, 2, 29)))

    def test_entry_zone_not_viewer_zone(self):
        # One instant, two different civil dates: Beijing is March 1; Hawaii is Feb 29.
        e = ("pacific", ms("2024-03-01T05:00:00+00:00"), "Pacific/Honolulu", True)
        self.assertEqual(local_day(e[1], "Asia/Shanghai"), date(2024, 3, 1))
        self.assertEqual(match_and_pick([e], date(2025, 2, 28)), ("pacific", date(2024, 2, 29)))

    def test_regular_and_legacy_zone_do_not_change_selection(self):
        regular = ("regular", ms("2023-12-24T16:15:00+00:00"), None, True)
        self.assertEqual(match_and_pick([regular], date(2025, 12, 25)), ("regular", date(2023, 12, 25)))
        invalid_zone = ("invalid-zone", regular[1], "Not/AZone", True)
        self.assertEqual(match_and_pick([invalid_zone], date(2025, 12, 25)), ("invalid-zone", date(2023, 12, 25)))

    def test_leap_year_feb28_does_not_take_feb29_and_no_date_no_card(self):
        leap = ("leap", ms("2024-02-29T15:00:00+00:00"), "Asia/Shanghai", True)
        self.assertIsNone(match_and_pick([leap], date(2028, 2, 28)))
        self.assertEqual(match_and_pick([leap], date(2028, 2, 29)), ("leap", date(2024, 2, 29)))
        self.assertIsNone(match_and_pick([("missing", None, None, True)], date(2025, 2, 28)))

if __name__ == "__main__":
    unittest.main()
