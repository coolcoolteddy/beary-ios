#!/usr/bin/env python3
"""Pin the two actual photo chapters, original art and both handoff paths."""
from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("Beary" + name + ".swift")).read_text("utf8")
def check(s, *items):
    for item in items:
        assert item in s, item
book = read("YearReviewFancyViewController")
report = read("AnnualReportViewController")
check(book, "BearyPlusGate", "availableYearValues", "report.reviewSource = reviewSource", "sourceCurrent",
      "wordprintRequest == request", "BearyReviewInkDate", "annual: true", "for rowIndex in 0..<2",
      "for columnIndex in 0..<6", "entryCardTapped", "onReportRetire", "onRetire")
check(report, "CreativeYearView(year: data.year)", "let star = StarView()", "bearWrap", "BearyPlusGate",
      "stopAllEmotes", "for row in 0..<3", "data.monthlyPhotos[month]", "data.totalPhotos")
assert report.count("BearyReviewHandoff.deliver(") == 2
for s in (report, book):
    assert "BearyReviewLetterView" not in s
    check(s, "photoCell(", "bearyFeedLoadImage(", "bearyFeedPerformRetry(", "photo_month_empty_accessibility",
          "photo.entry.isContentExposable", "BearyReviewPresentation.clearOwnedContent")
guard = read("ReviewPresentation")
check(guard, "ticket.proof?.annualRows", "BearyProfilePhotoSource.invalidations", "willResignActiveNotification",
      "ticket.isCurrent", "parent.presentedViewController === root", "obscure()", "cover.accessibilityViewIsModal",
      "onReportRetire?()", "onRetire?()", "bearySetImage(url: nil)", "removeFromSuperview()")
entry = read("ProfileViewControllerThisDay")
assert "func openYearReview" not in entry and "readingAnnual(" not in entry
assert "BearyYearReviewFancyViewController(" not in entry
check(entry, "liveReviewEntry(thisDayMainEntry?.id)")
chrome = read("ChromePages")
legacy = chrome.split("case .yearreview, .annualreport:", 1)[1].split("case .map:", 1)[0]
assert "showPage(.me)" in legacy and "present(" not in legacy
assert "BearyYearReviewFancyViewController(" not in read("DeveloperModeViewController")
check(read("ProfilePhotoItem"), "strictPeopleProjectionEntries(", "strictPeopleTrashIds(", "strictPeopleBlockedIds(",
      "annualProjection(primary: primary, excluded: blocked.union(trash))", "var metadata = Entry()")
check(read("Wordprint"), "BearyDesktop.columnWidth", "monthCount == maxMonthCount")
print("Annual routes retired; dormant annual rendering retains old privacy and share safeguards.")
