from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    return (app / (name + ".swift")).read_text("utf8")

assert "var sharedDate: TimelineInkNumber { paper.date }" in source("BearyToday")
assert "label === date ? BearyColors.onBrand : BearyColors.ink" in source("TodayPaper")
flight = source("BearyChromePages").split("static func paper(", 1)[1].split("return flight", 1)[0]
assert "flight.backgroundColor = BearyColors.orange" in flight
assert "ink.textColor = BearyColors.onBrand" in flight

# The album reader bypasses this bar; the non-album screenshot path still uses it.
bar = source("BearyAnnualReportViewController").split("private func updateTopBar()", 1)[1].split("    }\n    }", 1)[0]
assert "let foreground = isNight ? AnnualReportPalette.nightPaper : AnnualReportPalette.ink" in bar
assert "topBarTitle.textColor = foreground" in bar
assert "topBarCloseButton.tintColor = foreground" in bar
assert "fill.backgroundColor = isNight ? AnnualReportPalette.nightPaper : AnnualReportPalette.orange" in bar
assert "entry.tags?.prefix(3).compactMap { $0.diaryTagDisplayTitle }" in source("BearyReviewMomentView")
