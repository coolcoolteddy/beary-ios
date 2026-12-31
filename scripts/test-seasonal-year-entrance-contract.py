#!/usr/bin/env python3
"""Source wiring and independent synthetic seasonal oracle; not UIKit execution."""
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo

app = Path(__file__).resolve().parents[1] / "ios/App/App"
logic = (app / "BearyAnnualReportFillLogic.swift").read_text()
shared = (app / "BearyProfilePersonalModules.swift").read_text()
live = (app / "BearyProfileViewControllerRandom.swift").read_text()
snapshot = (app / "BearyProfileViewControllerSnapshot.swift").read_text()
tap = (app / "BearyProfileViewControllerThisDay.swift").read_text().split("// MARK: 批 D", 1)[0]
modules = (app / "BearyProfileViewControllerModules.swift").read_text()
assert "month == 12 || month == 1" in logic
assert "month == 12 ? currentYear : currentYear - 1" in logic
assert "guard isOwn, let calendar" in logic and "guard count > 0" in logic
assert "reviewCalendar(entries: countable)" in shared
assert "yearEntries(entries: countable, year: year, calendar: calendar).count" in shared
assert "entry.diaryCalendar.component(.year, from: date) == year" in shared
assert "entry.isCountable" in shared
# Historical season model stays available for pure unit tests, but all production
# and developer routes have been retired. Ordinary Review ownership checks remain.
assert "yearReviewEntrance(countable: visible" not in live
assert "opening.readingAnnual" not in tap and "openYearReview" not in tap
assert "BearyYearReviewFancyViewController(" not in tap
assert "yearCard" not in modules and "renderYear(" not in modules
assert "renderYearFromSnapshot" not in snapshot
assert "yearReviewLocalOwner == owner" in live
assert "modulesServerCorpus.isEmpty || yearReviewServerOwner == owner" in live
assert "isConfirmedLocalGuest" in live
assert "yearReviewLocalOwner = bookmarkSourceOwner.accountId == profileId" in modules
assert "requestOwner == BearyBookmarkStore.currentOwner()" in modules
assert "sourceOwner: requestOwner, yearOwnerProofValid: ownerProofValid" in modules
helpers = (app / "BearyProfileViewControllerHelpers.swift").read_text()
vc = (app / "BearyProfileViewController.swift").read_text()
stats = (app / "BearyProfileViewControllerStats.swift").read_text()
assert "yearReviewPageActive = true" in vc.split("override func viewWillAppear", 1)[1]
assert "yearReviewLocalOwner = nil" in stats and "yearReviewServerOwner = nil" in stats
for source in (live, snapshot, helpers, vc, stats):
    assert "refreshYearEntranceForCurrentDate" not in source
    assert "yearReviewBoundaryTimer" not in source
    assert "cancelYearReviewBoundary" not in source
chrome = (app / "BearyChromePages.swift").read_text()
legacy = chrome.split("case .yearreview, .annualreport:", 1)[1].split("case .map:", 1)[0]
assert "showPage(.me)" in legacy and "present(" not in legacy
dev = (app / "BearyDeveloperModeViewController.swift").read_text()
assert "triggerYearReview" not in dev and "annual_report_force" not in dev
assert "static let annualReportForcePreview = false" in (app / "BearyDevPreviewState.swift").read_text()

def entrance(instant, zone, counts, own=True):
    if not own or zone is None:
        return None
    local = datetime.fromisoformat(instant).astimezone(ZoneInfo(zone))
    if local.month not in (1, 12):
        return None
    year = local.year - (local.month == 1)
    count = counts.get(year, 0)
    return (year, count) if count > 0 else None

counts = {2025: 4, 2026: 2, 2027: 9}
east, west = "Asia/Tokyo", "America/Los_Angeles"
for instant, zone, expected in [
    ("2026-11-30T14:59:59+00:00", east, None),
    ("2026-11-30T15:00:00+00:00", east, (2026, 2)),
    ("2026-11-30T15:00:00+00:00", west, None),
    ("2026-12-31T15:00:00+00:00", east, (2026, 2)),
    ("2026-12-31T15:00:00+00:00", west, (2026, 2)),
    ("2027-01-31T14:59:59+00:00", east, (2026, 2)),
    ("2027-01-31T15:00:00+00:00", east, None),
    ("2027-01-31T15:00:00+00:00", west, (2026, 2)),
    ("2026-03-08T10:00:00+00:00", west, None),
]:
    assert entrance(instant, zone, counts) == expected
assert entrance("2026-12-31T15:00:00+00:00", east, {2027: 9}) is None
assert entrance("2026-12-31T15:00:00+00:00", None, counts) is None
assert entrance("2026-12-31T15:00:00+00:00", east, counts, False) is None
# The seasonal oracle only checks the historical pure implementation; it must
# never install a live entry point now that the report is retired.
print("Retired annual route guards; normal Review authority and historical pure seasonal fixtures passed")
