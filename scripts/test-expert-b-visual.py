from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    return (app / (name + ".swift")).read_text("utf8")

assert "var sharedDate: TimelineInkNumber { paper.date }" in source("BearyToday")
paper = source("TodayPaper")
assert "date.textColor = BearyColors.onBrand" in paper
assert "date.backgroundColor = BearyColors.orange" in paper

# Final three-tab preview: the number and the dot have independent targets.
chrome = source("BearyChromePages")
flight = chrome.split("final class WeekInkFlight:", 1)[1].split("extension BearyChromeViewController", 1)[0]
route = chrome.split("func showPage(", 1)[1].split("func pageView(", 1)[0]
for a, b in [("timeline", "today"), ("today", "me"), ("timeline", "me")]:
    assert f"(.{a}, .{b})" in route and f"(.{b}, .{a})" in route
assert "flight.reveal(" in route and "UIAccessibility.isReduceMotionEnabled" in route
assert "snapshotView(" not in flight and "UIPanGestureRecognizer(" not in flight
assert "BearyColors.orange.withAlphaComponent(1 - emote)" in flight and "BearyColors.onBrand" in flight
assert "rail.nodeCenter(index)" in flight and "digitTarget = Pose(center: rail.convert(point" in flight
assert "0.72) / 0.28" in flight and "0.28, 0.68, 0.22, 1" in flight
assert "current.resolve(id, in: proof)" in flight and "rows.current()" in flight
assert "prior?.digits[key]" in flight and "prior.drop" in flight
assert "ring?.alpha = 1" in flight and "ring?.alpha = 0" in flight
assert "maskIn" in flight and "old?.layer.mask = nil" in flight and "new?.layer.mask = nil" in flight
rail = source("BearyReviewWeek")
assert rail.index("if flight?.slot == i") < rail.index("BearyReviewInk.drop(")
assert "movingSlots.contains(i)" in rail and "where i == selected" in rail
calendar = source("BearyTimelineCalendar").split("var sharedWeekDay:", 1)[1].split("var sharedWeekRing", 1)[0]
assert "day.published" not in calendar and "day.dataLoaded" not in calendar
assert "day.isSelected" in calendar and "button.selectedInkAnchor" in calendar
assert "festival?.alpha = emote" in flight and "primary.glyph.alpha = 1 - emote" in flight

# The album reader bypasses this bar; the non-album screenshot path still uses it.
bar = source("BearyAnnualReportViewController").split("private func updateTopBar()", 1)[1].split("    }\n    }", 1)[0]
assert "let foreground = isNight ? AnnualReportPalette.nightPaper : AnnualReportPalette.ink" in bar
assert "topBarTitle.textColor = foreground" in bar
assert "topBarCloseButton.tintColor = foreground" in bar
assert "fill.backgroundColor = isNight ? AnnualReportPalette.nightPaper : AnnualReportPalette.orange" in bar
assert "entry.tags?.prefix(3).compactMap { $0.diaryTagDisplayTitle }" in source("BearyReviewMomentView")
