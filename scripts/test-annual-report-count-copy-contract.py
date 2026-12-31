#!/usr/bin/env python3
"""Verify actual annual-report localization catalog and count source connections.
Synthetic display sequence only; this is not UIKit runtime execution.
"""
from pathlib import Path
import json
import re

root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"
logic = (app / "BearyAnnualReportFillLogic.swift").read_text()
annual = (app / "BearyAnnualReportViewController.swift").read_text() + (app / "BearyAnnualReportData.swift").read_text("utf-8") + (app / "BearyAnnualReportRenderingViews.swift").read_text("utf-8")
fancy = (app / "BearyYearReviewFancyViewController.swift").read_text()
catalog = json.loads((app / "Localizable.xcstrings").read_text())["strings"]
scope = logic.split("enum AnnualReportCountCopy", 1)[1]
cases = dict(re.findall(r'case (\w+) = "([^"]+)"', scope.split("enum PairKey", 1)[0]))
pairs = dict(re.findall(r'case (\w+) = "([^"]+)"', scope.split("enum PairKey", 1)[1]))
assert len(cases) == 45 and len(pairs) == 5
assert 'count == 1 ? rawValue + ".one" : rawValue' in logic

def placeholders(text):
    return re.findall(r'%(?:\d+\$)?(?:\.\d+)?(?:ld|d|@|f|%)', text)

def localized(key, locale, count):
    chosen = cases[key] + (".one" if count == 1 else "")
    return catalog[chosen]["localizations"][locale]["stringUnit"]["value"]

units = {
    "days": ("day", "days"),
    "entries": ("entry", "entries"),
    "fancyChars": ("character", "characters"),
    "fancyPhotos": ("photo", "photos"),
    "chars": ("character", "characters"),
    "pages": ("page", "pages"),
    "photos": ("photo", "photos"),
}
for key, (one, other) in units.items():
    # Normal, initial zero, animating through one, final/reduced-motion/interrupt value.
    assert [localized(key, "en", n) for n in (0, 1, 2, 10, 1, 0)] == [other, one, other, other, one, other]
for key in cases:
    for count in (0, 1, 2, 1001):
        assert localized(key, "zh-Hans", count) == localized(key, "zh-Hans", 0)
    assert placeholders(localized(key, "en", 1)) == placeholders(localized(key, "en", 2))
    assert re.search(r'\.' + key + r'\b', annual + fancy), key
    if key != "days":  # only fixed 1-decimal average uses other explicitly
        assert '"' + cases[key] + '"' not in annual + fancy, key
def pair_value(key, first, second, locale):
    suffix = {(True, True): ".one_both", (True, False): ".one_first",
              (False, True): ".one_second", (False, False): ""}[(first == 1, second == 1)]
    return catalog[pairs[key] + suffix]["localizations"][locale]["stringUnit"]["value"]

for key in pairs:
    fields = placeholders(pair_value(key, 0, 0, "en"))
    for first in (0, 1, 2, 1001):
        for second in (0, 1, 2, 1001):
            assert placeholders(pair_value(key, first, second, "en")) == fields
            assert pair_value(key, first, second, "zh-Hans") == pair_value(key, 0, 0, "zh-Hans")
    assert re.search(r'\.' + key + r'\b', annual + fancy), key
    assert '"' + pairs[key] + '"' not in annual + fancy
assert pair_value("bookMath", 1, 2, "en") == "%@ character ÷ 400 per page · Pages ≈ %ld"
assert pair_value("bookMath", 2, 1, "en") == "%@ characters ÷ 400 per page · Page ≈ %ld"
assert pair_value("bookMath", 1, 1, "en") == "%@ character ÷ 400 per page · Page ≈ %ld"
assert pair_value("topMonth", 1, 2, "en") == "%1$d entry · %2$d%% · %3$d writing days · %4$@ per writing day"
assert pair_value("topMonth", 2, 1, "en") == "%1$d entries · %2$d%% · %3$d writing day · %4$@ per writing day"
assert pair_value("topMonth", 1, 1, "en") == "%1$d entry · %2$d%% · %3$d writing day · %4$@ per writing day"
assert localized("exclaimPast", "en", 1) % (2025, 1) == "In 2025 you used 1 exclamation mark"
assert localized("mostDayPast", "en", 1) % (1, 2025) == "Entry that day: 1, the most in 2025"
for key in ("nightPast", "nightCurrent", "fancyNightPast", "fancyNightCurrent"):
    assert "late night" in localized(key, "en", 1) and "late nights" not in localized(key, "en", 1)
    assert "late nights" in localized(key, "en", 0) and "late nights" in localized(key, "en", 2)

animator = annual.split("final class CountUpAnimator", 1)[1].split("func bobAnimation", 1)[0]
assert animator.count("setDisplayedValue(target)") == 2
assert "setDisplayedValue(0)" in animator and "setDisplayedValue(Int((Double(target) * eased).rounded()))" in animator
assert "lastUnitWasSingular != singular" in animator
assert "unitLabel?.accessibilityLabel = AnnualReportCountCopy.text(key, count: target)" in animator
for target, key in (
    ("data.writtenDays.count", "days"), ("data.totalChars", "chars"),
    ("data.longestStreak", "days"), ("data.totalPhotos", "photos"),
    ("longest.chars", "chars"), ("count", "entries"),
):
    assert f"target: {target}, unitLabel: countUnit, unitKey: .{key}" in annual
for target, key in (
    ("data.totalChars", "chars"), ("data.total", "entries"), ("data.pages", "pages"),
    ("sentence.chars", "chars"), ("gap", "days"),
    ("data.exclamationCount", "exclaimPast"), ("most.count", "mostDayPast"),
    ("lateNight.lateDays", "nightPast"), ("lateNight.lateDays", "nightCurrent"),
):
    assert f"AnnualReportCountCopy.text(.{key}, count: {target})" in annual
for target, key in (
    ("peakCount", "entries"), ("data.total", "entries"), ("data.writtenDays.count", "days"),
    ("data.longestStreak", "days"), ("data.totalChars", "fancyChars"), ("data.totalPhotos", "fancyPhotos"),
    ("lateNight.lateDays", "fancyNightPast"), ("lateNight.lateDays", "fancyNightCurrent"),
):
    assert f"AnnualReportCountCopy.text(.{key}, count: {target})" in fancy
# Fixed fractional precision remains unchanged; 1.0 is the English other category.
assert "minimumFractionDigits = 1" in (app / "BearyJSON.swift").read_text()
assert 'number: oneDecimalString(data.averageDaysPerEntry), unit: NSLocalizedString("year_review.fancy.unit_days"' in fancy
for key in units:
    name = cases[key]
    assert f'NSLocalizedString("{name}"' not in annual
    if key != "days":
        assert f'NSLocalizedString("{name}"' not in fancy
# Complete current reachable count-copy routes, including VoiceOver chart labels
# and the two independent counts in multi-value templates. Exact arguments matter.
for target, key in (
    ("data.total", "fancyCover"), ("mostDay.count", "fancyMostDay"),
    ("data.shortestChars", "fancyShortest"), ("longest.chars", "fancyLongest"),
    ("tag.count", "fancyWordDocs"), ("topCity.count", "fancyWordDocs"),
):
    assert f"AnnualReportCountCopy.text(.{key}, count: {target})" in fancy
for target, key in (
    ("peak", "lineChart"), ("peak", "lineChartTied"), ("peakCount", "hourChart"),
    ("peakCount", "hourChartTied"), ("peakCount", "hoursTied"),
    ("data.nightEntryCount", "hoursMid"), ("data.afterNineCount", "hoursSuffix"),
    ("longest.chars", "wordsLongest"), ("perDay", "wordsPerDay"),
    ("run.busiestCount", "streakBusy"), ("data.afterNineCount", "nightMain"),
    ("data.nightEntryCount", "nightSub"), ("peak.count", "nightPeak"),
    ("peak", "monthlyTiedOnly"), ("workCount", "weekdayWork"),
    ("weekendCount", "weekdayWeekend"), ("first.count", "moodMore"),
    ("first.count", "moodSingle"), ("second.count", "moodSecond"),
):
    assert f"AnnualReportCountCopy.text(.{key}, count: {target})" in annual
for predicate, first, second, count in (
    ("daysTied", "daysSuffixTied", "daysSuffix", "bestCount"),
    ("barsTied", "barsSuffixTied", "barsSuffix", "bestCount"),
    ("weekdayTied", "weekdayBestTied", "weekdayBest", "bestCount"),
    ("peakIndices.count > 1", "barChartTied", "barChart", "peak"),
):
    assert f"AnnualReportCountCopy.text({predicate} ? .{first} : .{second}, count: {count})" in annual
for key, first, second in (
    ("bookMath", "data.totalChars", "data.pages"), ("topMonth", "item.element", "writtenDays"),
    ("firstHalf", "firstHalf", "firstHalfWrittenDays"), ("secondHalf", "secondHalf", "secondHalfWrittenDays"),
    ("firstLast", "interval", "data.total"),
):
    assert f"AnnualReportCountCopy.text(.{key}, first: {first}, second: {second})" in annual
# Existing code paths that are not a singular count: only reached with >= 2/
# >3, generic headings with a colon, or fixed-decimal quantities.
assert "data.longestStreak >= 2, let run = longestRun()" in annual
assert "else if leastCount == peak || leastMonths.isEmpty" in annual
assert "else if emptyMonths.count <= 3" in fancy
assert "first.count >= second.count * 2, second.count > 0" in annual
for key in ("annual_report.moods_note1_more", "annual_report.moods_note1_single",
            "annual_report.moods_note1_times", "annual_report.moods_note2"):
    assert "time(s)" not in catalog[key]["localizations"]["en"]["stringUnit"]["value"]
print("annual report count copy: 45 single and 5 independent-pair templates, complete scoped source/caption/chart bindings, synthetic 0/1/n passed")
