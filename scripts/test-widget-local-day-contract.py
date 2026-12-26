#!/usr/bin/env python3
"""Synthetic civil dates and source contracts for the three review widget families."""
import shutil
import subprocess
from datetime import date, datetime, timezone
from pathlib import Path
from zoneinfo import ZoneInfo

widget = Path(__file__).resolve().parents[1] / "ios/App/BearyWidget"
source = (widget / "BearyWidget.swift").read_text(encoding="utf-8")
writer = (widget / "BearyWidgetSnapshotWriter.swift").read_text(encoding="utf-8")
view = source.split("struct BearyWidgetEntryView:", 1)[1].split("struct HeatDots:", 1)[0]

shanghai = ZoneInfo("Asia/Shanghai")
la = ZoneInfo("America/Los_Angeles")
instant = datetime(2026, 12, 26, 0, 30, tzinfo=shanghai)
key = instant.date().isoformat()
west = instant.astimezone(la)
assert west.isoformat() == "2026-12-25T08:30:00-08:00"


def forward_days(day_key, entry):
    try:
        snapshot = date.fromisoformat(day_key)
    except ValueError:
        return None
    if snapshot.isoformat() != day_key or snapshot > entry.date():
        return None
    return (entry.date() - snapshot).days


assert (west.date() - date.fromisoformat(key)).days == -1
assert forward_days(key, west) is None
assert forward_days(key, instant) == 0
assert forward_days(west.date().isoformat(), instant) == 1
for bad in ("", "garbage", "2026-02-29", "2026-12-6", "20261226", key + " "):
    assert forward_days(bad, instant) is None
for month, day, hours in ((3, 8, 23), (11, 1, 25)):
    start = datetime(2026, month, day, tzinfo=la)
    end = start.replace(day=day + 1)
    assert (end.astimezone(timezone.utc) - start.astimezone(timezone.utc)).total_seconds() == hours * 3600
    assert forward_days(start.date().isoformat(), end) == 1

assert "max(diff, 0)" not in view, "Shanghai to LA: -1 must not authorize today's content"

# The view must decide once, after AppLock, and use the same result for AX and taps.
body = view.split("var body: some View", 1)[1].split("private var appLockedView", 1)[0]
assert body.index("isAppLockRedacted(at: entry.date)") < body.index("appLockedView") < body.index("forwardDays(")
assert "from: $0.dayKey, to: entry.date" in body
assert "smallView(staleDays: days)" in body
for large in ("false", "true"):
    assert f"reviewView(large: {large}, staleDays: days)" in body
locked = view.split("private var appLockedView", 1)[1].split("private func smallView", 1)[0]
assert '.widgetURL(URL(string: "beary://timeline"))' in locked
assert '.accessibilityLabel(NSLocalizedString("app_lock.locked"' in locked

projection = view.split("private static func forwardDays", 1)[1].split("var body:", 1)[0]
assert "Calendar(identifier: .gregorian)" in projection and "calendar.timeZone = timeZone" in projection
assert "parser.string(from: date) == dayKey" in projection
assert "parser.string(from: snapshotDate) == dayKey" in projection
assert "calendar.dateComponents([.day], from: snapshotDay, to: entryDay).day" in projection
assert "days > 0 else { return nil }" in projection

small = view.split("private func smallView", 1)[1].split("private func reviewView", 1)[0]
assert "let snapshot = staleDays == nil ? nil : entry.snapshot" in small
assert small.count("entry.snapshot") == 1
assert 'rolledHeatmap(snapshot?.heatmap ?? "", staleDays: roll)' in small
assert "todayRing: staleDays == 0" in small
assert "let week = snapshot.map" in small and "let footer = snapshot.map" in small
assert ".accessibilityLabel([title, week, footer].compactMap" in small
assert "staleDays > 0" in small and "widget.as_of.format" in small
assert 'URL(string: "beary://timeline")' in small

review = view.split("private func reviewView", 1)[1].split("private func mediumContent", 1)[0]
assert "if let snapshot = entry.snapshot, snapshot.isPlus, staleDays == 0" in review
assert "largeContent(snapshot: snapshot)" in review and "mediumContent(snapshot: snapshot)" in review
assert "entry.snapshot == nil || (staleDays != nil && entry.snapshot?.isPlus == false)" in review
assert 'offerPlus ? "beary://plus" : "beary://timeline"' in review
assert 'offerPlus ? "widget.locked.action" : "widget.excerpt.hidden.hint"' in review
assert '.accessibilityLabel("\\(title), \\(hint)")' in view
assert "entryURL(id: snapshot.memory?.entryId)" in view
assert "entryURL(id: snapshot.history?.entryId ?? snapshot.memory?.entryId)" in view
assert "guard snapshot.showExcerpts, !redactionReasons.contains(.privacy)" in view
for row in ("memoryRow", "historyRow"):
    hidden = writer.split(f"func {row}(", 1)[1].split("guard showExcerpts else {", 1)[1].split("}", 1)[0]
    for field in ("entryId: nil", "title: nil", "excerpt: nil", "hasImages: false", "thumbnailFileName: nil"):
        assert field in hidden, (row, field)
print("Widget local-day fixtures and three-family source contracts passed")

# Exercise the actual Foundation functions too when a Swift interpreter is available.
if shutil.which("swift"):
    formatter = view.split("private static func dayKeyFormatter", 1)[1].split("\n    }", 1)[0]
    probe = "import Foundation\nenum Probe {\n    static func forwardDays" + projection
    probe += "    private static func dayKeyFormatter" + formatter + "\n    }\n}\n"
    for local, day_key in ((west, key), (instant, key), (instant, "2026-12-25"),
                           (instant, "2026-02-29"), (instant, "2026-1-2"), (instant, ""),
                           (datetime(2026, 3, 9, tzinfo=la), "2026-03-08"),
                           (datetime(2026, 11, 2, tzinfo=la), "2026-11-01")):
        expected = forward_days(day_key, local)
        probe += (f'precondition(Probe.forwardDays(from: "{day_key}", '
                  f'to: Date(timeIntervalSince1970: {local.timestamp()}), '
                  f'timeZone: TimeZone(identifier: "{local.tzinfo.key}")!) '
                  f'== {"nil" if expected is None else expected})\n')
    subprocess.run(["swift", "-"], input=probe, text=True, check=True)
    print("Swift Foundation local-day checks passed")
else:
    print("Swift Foundation checks skipped (no Swift interpreter)")
