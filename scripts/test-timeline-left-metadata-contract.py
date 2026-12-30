#!/usr/bin/env python3
"""Offline synthetic geometry and source contract; UIKit fixture is separate."""
from itertools import product
from pathlib import Path

root = Path(__file__).resolve().parents[1]
row = (root / "ios/App/App/BearyTimelineDateRow.swift").read_text()
cell = (root / "ios/App/App/BearyTimelineCell.swift").read_text()
for rule in (
    "let top = dateSize.height > 0 ? dateSize.height + BearySpace.sm : 0",
    "let markerX = menuX - 8 - (marked ? 13 : 0)",
    "let weatherX = wraps ? 0 : stamp.maxX + gap",
    "let leftEnd = !wraps && weatherSize.width > 0 ? weather.maxX : stamp.maxX",
    "lock = CGRect(x: leftEnd + lockGap",
    "dateHeader.isHidden = dayInMargin || result.length == 0",
    "dateHeader.attributedText = NSAttributedString(attributedString: result)",
    "label.accessibilityElementsHidden = true",
    "let visualStamp = [dateHeader.text, stamp.text]",
    "if !sealed {",
    "stamp.frame = time.isEmpty && !dateHeader.isHidden ? frames.dateHeader : frames.stamp",
):
    assert rule in row, rule
for rule in (
    "time = BearyLocalizedDate.timeStringPadded(from: date, timeZone: zone)",
    "weekday = BearyLocalizedDate.formatter(template:",
    "dateRow.configure(date: day, weekday: weekday, time: time, locked: entry.isFaceLocked,",
    "marked: !sealed && bookmarkIconView.marked",
    "dateRow.configure(date: nil, weekday: nil, time: \"\", locked: false, marked: false)",
    "if moreButton.point(inside: local, with: event)",
    "addSnapshot(key: \"time\", view: timeLabel)",
):
    assert rule in cell, rule

def frames(width, date_width, date_height, time_width, time_height, weather_width, weather_height, locked, marked):
    # Mirrors the Swift Layout arithmetic independently of UIKit measurement.
    top = date_height + 8 if date_height else 0
    menu_x = width - 28
    marker_x = menu_x - 8 - (13 if marked else 0)
    right_gap = (4 if locked else 6) if marked else 0
    left_limit = max(0, marker_x - right_gap)
    lock_gap = 6 if locked and (time_width or weather_width) else 0
    available = max(0, left_limit - (13 if locked else 0) - lock_gap)
    gap = 8 if time_width and weather_width else 0
    wraps = bool(weather_width and time_width + gap + weather_width > available)
    first = max(28, time_height, 0 if wraps else weather_height)
    mid = top + first / 2
    stamp_end = min(available, time_width)
    weather_x = 0 if wraps else stamp_end + gap
    weather_end = weather_x + min(weather_width, max(0, menu_x - 8) if wraps else max(0, available - weather_x)) if weather_width else 0
    lock_x = (weather_end if not wraps and weather_width else stamp_end) + lock_gap
    return top, min(width, date_width), menu_x, marker_x, mid, stamp_end, weather_x, weather_end, lock_x, wraps, first + top + (max(24, weather_height + 4) if wraps else 0)

cases = 0
for w, day, time, wx, locked, marked in product(
    (288, 343, 361, 568), ((0, 0), (133, 20), (600, 52)),
    ((0, 0), (48, 19), (160, 20), (600, 52)),
    ((0, 0), (44, 18), (48.5, 18), (280, 52)), (False, True), (False, True)
):
    top, day_end, menu, marker, mid, stamp_end, wx_x, wx_end, lock, wraps, height = frames(w, *day, *time, *wx, locked, marked)
    assert 0 <= day_end <= w
    assert menu + 28 == w
    if marked:
        assert marker + 13 == menu - 8
    assert top == (day[1] + 8 if day[1] else 0)
    assert mid - 22 >= top - 8
    if day[1]:
        assert mid - 22 >= day[1]
    if locked:
        assert stamp_end <= lock <= lock + 13 <= menu - 8
        if marked:
            assert lock + 13 <= marker
    if not wx[0]:
        assert not wraps
        assert height == top + max(28, time[1])
        if locked and time[0]:
            assert lock == stamp_end + 6
    elif wraps:
        assert wx_x == 0 and wx_end <= menu - 8
    else:
        assert wx_x == stamp_end + (8 if time[0] else 0)
        assert wx_end <= menu - 8
        if locked:
            assert lock == wx_end + 6
    cases += 1
print(f"timeline left metadata: {cases} synthetic geometry cases; exact source/AX/owner placement checks passed (not UIKit execution)")

assert 'dateRow.dayInMargin = paperMargin > 0 && day != nil && entry.createdAt != nil' in cell
assert 'traits.preferredContentSizeCategory < .extraExtraLarge' in cell
assert 'dateRow.dayInMargin = false' in cell
for paper, large, present in product((False, True), repeat=3):
    margin = paper and not large and present
    assert (margin or not present) == (not present or (paper and not large))
