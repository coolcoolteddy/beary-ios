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
assert "yearReviewEntrance(countable: visible" in live
assert "yearReviewEntrance(countable: countable" in tap
assert "renderedYearEntrance == entrance" in tap
assert "renderedYearEntranceOwner == owner" in tap
assert "guard yearReviewPageActive, isViewLoaded, !view.isHidden" in tap
assert "modulesCorpusComplete, !modulesCorpusPartial, !modulesLoadFailed" in tap
assert "opening.readingAnnual" in tap and "ticket.proof?.annualRows" in tap
assert "year: entrance.year" in tap and "availableYears.first" not in tap
cold = snapshot.split("func renderYearFromSnapshot()", 1)[1].split("func refreshYearEntranceForCurrentDate", 1)[0]
assert "applyYearEntrance(nil, owner: nil, animated: false)" in cold
assert "cancelYearReviewBoundary()" in cold
assert "snap.yearCounts" not in cold
assert "yearReviewLocalOwner == owner" in live
assert "modulesServerCorpus.isEmpty || yearReviewServerOwner == owner" in live
assert "isConfirmedLocalGuest" in live
assert "owner.flatMap" in live
assert "yearReviewLocalOwner = bookmarkSourceOwner.accountId == profileId" in modules
assert "requestOwner == BearyBookmarkStore.currentOwner()" in modules
assert "sourceOwner: requestOwner, yearOwnerProofValid: ownerProofValid" in modules
assert "nextEntranceBoundary" in live
assert "repeats: false" in live and "yearReviewBoundaryTimer === timer" in live
assert "cancelYearReviewBoundary()" in live
helpers = (app / "BearyProfileViewControllerHelpers.swift").read_text()
vc = (app / "BearyProfileViewController.swift").read_text()
stats = (app / "BearyProfileViewControllerStats.swift").read_text()
assert "refreshYearEntranceForCurrentDate()" in helpers.split("func pageDidReturn()", 1)[1].split("func pageDidLeave()", 1)[0]
assert "cancelYearReviewBoundary()" in helpers.split("func pageDidLeave()", 1)[1]
assert "yearReviewPageActive = true" in vc.split("override func viewWillAppear", 1)[1]
assert "cancelYearReviewBoundary()" in vc.split("override func viewDidDisappear", 1)[1]
assert "yearReviewLocalOwner = nil" in stats and "yearReviewServerOwner = nil" in stats
assert "refreshYearEntranceForCurrentDate()" in snapshot.split("func checkBeijingDayRollover()", 1)[1]
assert "self?.openYearReview() ?? false" in modules
assert "applyYearEntrance(entrance, owner: owner, animated: animated)" in live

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
# A cold numeric count is not a live actionable source; exact count and epoch
# both matter even when year or account number has not changed (ABA).
def can_open(rendered, live, rendered_owner, current_owner, page_active=True):
    return (page_active and live is not None and live == rendered
            and rendered_owner is not None and rendered_owner == current_owner)
owner_a = (42, 1, 5)
owner_b = (42, 2, 7)
assert not can_open((2026, 2), None, owner_a, owner_a)
assert not can_open((2026, 2), (2026, 3), owner_a, owner_a)
assert not can_open((2026, 2), (2026, 2), owner_a, owner_b)
assert not can_open((2026, 2), (2026, 2), owner_a, owner_a, False)
assert can_open((2026, 2), (2026, 2), owner_a, owner_a)
# Actual page-return at the first instant of Tokyo December: LA still Nov30,
# no device day notification needed; a recomputed entrance becomes available.
assert entrance("2026-11-30T14:59:59+00:00", east, counts) is None
assert entrance("2026-11-30T15:00:00+00:00", east, counts) == (2026, 2)
print("annual entrance source wiring, seasonal/calendar and stale ownership fixtures passed")
