#!/usr/bin/env python3
"""Annual report four source connections with timezone-only synthetic fixtures.
No UIKit execution is claimed; actual annual-report pages need native fixtures.
"""
from datetime import datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

root = Path(__file__).resolve().parents[1] / "ios/App/App"
annual = (root / "BearyAnnualReportViewController.swift").read_text() + (root / "BearyAnnualReportData.swift").read_text("utf-8")
shared = (root / "BearyProfilePersonalModules.swift").read_text()
projection = shared.split("static func entryDayStart", 1)[1].split("// MARK:", 1)[0]
assert "entry.diaryCalendar.dateComponents" in projection
assert "calendar.date(from: DateComponents(year: year, month: month, day: day))" in projection
assert "entryDayStart(entry, calendar: calendar)" in annual.split("// 写作天数／最长连续",1)[1].split("writtenDays = days",1)[0]
assert "entryDayStart(entry, calendar: calendar)" in annual.split("// 深夜（",1)[1].split("if let latest = latest",1)[0]
weather = annual.split("// v6 冷知识 4",1)[1].split("// v6 冷知识 5",1)[0]
assert "entryDayStart(entry, calendar: calendar)" in weather
assert "for entry in yearEntries where !entry.isFaceLocked" in weather
assert "if createdAt < current.createdAt" in weather
longest = annual.split("// v6 冷知识 5",1)[1].split("// 标签：",1)[0]
assert "Set(dated.compactMap" in longest and "entryDayStart($0.entry, calendar: calendar)" in longest
assert "}).sorted()" in longest
assert "datedDays[index - 1], to: datedDays[index]" in longest
assert "let dated = yearEntries.filter { !$0.isFaceLocked }" in annual
edges = annual.split("// 小数据：首末篇间隔",1)[1].split("let peek",1)[0]
assert "entryDayStart(first.entry, calendar: calendar)" in edges
assert "entryDayStart(last.entry, calendar: calendar)" in edges
assert "interval >= 1" in edges
assert "startOfDay(for:" not in longest + weather + edges

# Synthetic local civil-date model: one projection shared by all four exits.
def entry(iso, zone):
    local = datetime.fromisoformat(iso).replace(tzinfo=ZoneInfo(zone))
    return (local.astimezone(timezone.utc), zone)
def day(record):
    stamp, zone = record
    return stamp.astimezone(ZoneInfo(zone)).date()
def old_day(record, review_zone):
    return record[0].astimezone(ZoneInfo(review_zone)).date()
def gap(records):
    days = sorted(set(map(day, records)))
    return max(((b-a).days for a,b in zip(days,days[1:])), default=0)

# Both recorded Jan 1: old review timezone could make them different dates.
tokyo = entry("2025-01-01T23:00:00", "Asia/Tokyo")
la = entry("2025-01-01T23:00:00", "America/Los_Angeles")
assert day(tokyo) == day(la)
assert old_day(tokyo, "Asia/Tokyo") != old_day(la, "Asia/Tokyo")
assert gap([tokyo, la]) == 0
# Two late-night records on the same named day must count one day too.
tokyo_night = entry("2025-01-01T01:00:00", "Asia/Tokyo")
la_night = entry("2025-01-01T03:00:00", "America/Los_Angeles")
assert len({day(tokyo_night), day(la_night)}) == 1
assert len({old_day(tokyo_night,"America/Los_Angeles"), old_day(la_night,"America/Los_Angeles")}) == 2
# Midnight/daylight-saving difference is civil-day distance, not elapsed seconds.
before = entry("2025-03-09T00:00:00", "America/Los_Angeles")
after = entry("2025-03-10T00:00:00", "America/Los_Angeles")
assert (after[0]-before[0]).total_seconds() == 23*3600
assert (day(after)-day(before)).days == 1
# International date line can make chronological timestamps go backwards
# through named diary dates: sorting distinct named days gives the actual gap.
east = entry("2025-01-03T00:30:00", "Pacific/Kiritimati")
west = entry("2025-01-02T23:00:00", "Pacific/Honolulu")
next_day = entry("2025-01-04T10:00:00", "Pacific/Kiritimati")
assert east[0] < west[0] < next_day[0]
assert day(west) < day(east) < day(next_day)
assert gap([east,west,next_day]) == 1
assert (day(west)-day(east)).days < 1  # same pre-existing hide policy for inverted first/last dates
print("annual report date projection source contract and synthetic civil-day fixtures passed")
