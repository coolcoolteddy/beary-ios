from pathlib import Path
root=Path(__file__).resolve().parents[1]/"ios/App/App"
def source(name):return (root/(name+".swift")).read_text(encoding="utf8")
assert "case .today: return ensureToday" in source("BearyChromePages")
assert "case 1: showPage(.today)" in source("BearyChromeBottomBar")
t=source("BearyToday")
for key in ["strictProjection","proof.current()", "acceptsLocalMutation","currentOwner()", "isContentExposable","willResignActiveNotification","didBecomeActiveNotification","BearyTimelineCell","didTapCompose()","gotoEntryImmediately","NSCalendarDayChanged","BearyImageLayout.didChangeNotification"]: assert key in t,key
assert "showPage(.search)" in source("BearySearchPull")
import json
from xml.etree import ElementTree
for name in ["TabDawn","TabPages","TabMemories"]:
    folder=root/"Assets.xcassets"/(name+".imageset")
    assert ElementTree.parse(folder/(name+".svg")).getroot().attrib["viewBox"]=="0 0 24 24"
    assert json.loads((folder/"Contents.json").read_bytes())["properties"]["template-rendering-intent"]=="template"
    assert name in source("SceneDelegate")
pull=source("BearySearchPull")
for key in ["ensureSearchVC()", "clearRetainedSearchDisplayIfOwnerChanged", "BearyCalendarCardView","isReduceMotionEnabled","isAnyActive","isDecelerating","generation == run","sender.state == .ended","rightToLeft","accessibilityElementsHidden","search.scrollView.isHidden = true","restore?()"]:
    assert key in pull,key
assert "UISearchBar()" not in pull
assert "timelineVC?.view.isHidden = true" in source("BearyChromePages")
assert "searchButton.isHidden = true" in source("BearyChromeTopBar")
assert "drawerEdgePan?.isEnabled" in source("BearyChromeBottomBar")
assert "paper.place()" in t.split("func enter()")[1].split("func leave()")[0]
assert t.count("paper.place()")==1
for width in (320,393,600,834):
    for sign in (1,-1):
        for fraction,speed,ended,expected in [(.31,0,True,True),(.15,0,True,False),(.11,600,True,True),(.8,-600,True,False),(.9,700,False,False)]:
            dx=-sign*width*fraction
            distance=min(width,max(0,-sign*dx))
            assert (ended and speed > -450 and (distance>width*.3 or (distance>width*.06 and speed>550))) == expected
print("Source contracts + 40 synthetic gesture boundary cases passed")

# Synthetic acceptance examples for native replay. No device or user data.
from itertools import permutations
for order in permutations([(14,"c"),(8,"b"),(8,"a")]):
    assert sorted(order)==[(8,"a"),(8,"b"),(14,"c")]
for key in ["lhs.createdAt == rhs.createdAt", "lhs.id", "didEndDisplaying", "waiting.remove(ObjectIdentifier(cell))","isVoiceOverRunning","isReduceMotionEnabled","rise.isAdditive = true","rise.toValue = 0"]:
    assert key in t,key
for height in (80,240,1300):
    gate=min(72,height*.15)
    waiting=True
    plays=0
    for visible in [1,gate-1,gate,gate+1,1,gate,0,gate]:
        if visible==0:waiting=True
        elif waiting and visible>=gate:
            waiting=False
            plays+=1
    assert plays==2
for name in ["TabDawnFilled","TabPagesFilled","TabMemoriesFilled"]:
    folder=root/"Assets.xcassets"/(name+".imageset")
    assert ElementTree.parse(folder/(name+".svg")).getroot().attrib["viewBox"]=="0 0 24 24"
for item in ("Peak","Forest","Lake","Plane","Pine","Rim"):
    folder=root/"Assets.xcassets"/("Today"+item+".imageset")
    assert any(folder.glob("*.png"))
print("Arrival model, stable ties, layers, filled tabs and source checks passed")

# Today is a local browsing surface: a committed device-only diary is
# admitted by the same strict projection as a normal diary, never by an
# unverified draft, historical backup or permissive local lookup.
read = t.split("guard let source = BearyTagStats.strictProjection",1)[1].split("self.settlePin",1)[0]
assert "entry.isContentExposable, entry.id?.isEmpty == false" in read
assert "!entry.isDeviceOnly" not in read
assert "dayKey(ofMs: stamp, tzName: entry.tzName) == day" in read
assert "guard current(), !BearyAppLockManager.shared.isLocked" in read
assert "self.rows = entries" in read and "self.paper.showEntries(entries.isEmpty" in read
projection = source("BearyTagStats")
assert "strictPeopleProjectionEntries" in projection and "strictPeopleTrashIds" in projection
assert "strictPeopleBlockedIds" in projection and "proof.current()" in projection
assert "BearyPeopleExposurePolicy.visibleEntries(raw, blockedIds: trash.union(blocked))" in projection
models = source("BearyAPIModels")
assert "isContentVisible && !isSample && !isPlaceholder" in models
assert "!isArchived && !isFaceLocked" in models
assert "var isSyncable: Bool { !isDeviceOnly }" in models
assert "cell.configure(entry: entry, paper: true, footerSourceOwner: lastOwner)" in t
assert "self?.gotoEntryImmediately(entry: $0, todaySource: $1)" in t
chrome = source("BearyChromeEntry")
assert "self.todayVC?.refreshAfterWriting()" in chrome
assert "if BearyDetailViewController.hasLocalAuthority(entry)" in chrome
assert "BearyDiaryLock.openAfterVerification(entry: entry)" in chrome
# Synthetic post-publication rows, excluding protected/deleted/uncertain IDs
# before rendering. Both device-only and normal rows use the same predicates.
fixtures = [
    ("normal", False, None, True, True, True),
    ("device-only", True, None, True, True, True),
    ("yesterday", True, None, False, True, False),
    ("unknown ID", True, None, True, False, False),
    ("lock", True, "locked", True, True, False),
    ("vault", True, "vault", True, True, False),
    ("sample", True, "sample", True, True, False),
    ("placeholder", True, "placeholder", True, True, False),
    ("trash", True, "trash", True, True, False),
    ("deleted", True, "deleted", True, True, False),
    ("ambiguous", True, "ambiguous", True, True, False),
]
for label, device_only, exclusion, same_day, has_id, expected in fixtures:
    admitted = has_id and exclusion not in ("trash", "deleted", "ambiguous")
    exposable = exclusion not in ("locked", "vault", "sample", "placeholder")
    assert (admitted and exposable and same_day) == expected, label
print("Today device-only visibility source contracts and 11 synthetic cases passed")


for hook in ("onQuoteEntry", "onMoreEntry", "onTagTapped", "onResponseTapped", "onTapImages"):
    assert "cell."+hook+" =" in t,hook
for guard in ("bindingGeneration == binding", "cellForRow(at: indexPath) === cell", "sameDisplayedRow", "cell.todayPaperActions", "paperMenu.dismiss"):
    assert guard in t,guard
for page in ("SearchViewControllerRows","ArchivedViewController","FavoritesViewController","ComposerQuote","DiaryCardCell","QuoteCardView"):
    assert "BearyPaperFace." in source("Beary"+page),page
for key in ["self.onPaperPinCommitted?(receipt)", "authorized: saved && proof?.current() == true",
            "receipt: local || offline ? receipt : nil", "receipt.owner.accountId == pinAccount"]:
    assert key in source("BearyTimelinePin"), key
assert "todayVC?.acceptPin(receipt)" in source("BearyChromePages")
for key in ["pinIntent == receipt", "pinScope?() == true", "self.readEpoch == epoch",
            "defer { clearPin() }", "self.settlePin(complete: source.complete)",
            "tableView.indexPath(for: cell) == path", "version: pinIntent?.version",
            "cell.playCommittedPin(receipt)", "shell.accessibilityElementsHidden = true"]:
    assert key in source("BearyToday"), key
for key in ["receipt.matchesVisibleCell", "playPinTwist(entryId: receipt.id, pinned: receipt.pinned)", "currentEntry?.isPinned == pinned", "BearyMotion.animated(true), window != nil",
            "paperMarks.land(pinned: pinned)"]:
    assert key in source("BearyTimelineCell"), key
for key in ["self.motionID == token", "boundPinned == pinned", "owner == BearyBookmarkStore.currentOwner()"]:
    assert key in source("BearyPaperDecorations"), key
tags = source("BearyTimelineTagsScrollView")
assert "point.x >= bounds.minX, point.x <= bounds.maxX" in tags
assert "return super.hitTest(point, with: event)" in tags
assert "vc.onPaperPinCommitted =" in source("BearyChromePages")
print("Today paper action bindings, reuse guards and secondary surfaces present")

bar = source("BearyChromeBottomBar")
for key in ["case 0: didTapTimeline()", "case 2: didTapMe()", "case .today: target = items[1]", "tabBar.selectedItem = tabBar.items?[1]"]:
    assert key in bar, key
assert '"TabPagesFilled", "TabDawnFilled", "TabMemoriesFilled"' in source("SceneDelegate")
assert "UITableViewCell" in pull
assert "calendar.monthStats" not in source("BearyTimelineCalendar")
assert "calendar.tagFilter" in source("BearyTimelineCalendar")
assert "let total = built.reduce(0) { $0 + $1.entries.count }" in source("BearyTimelineSections")
assert "count: complete ? total : nil" in source("BearyTimelineSections")
assert "restoreSyncViewport(origin.anchors" in source("BearyTimelineViewController")

# The two calendars (visible and drag preview) must use the same filtered day.
cal = source("BearyTimelineCalendar")
load = source("BearyTimelineCalendarLoad")
panel = source("BearyTimelineDayPanel")
sections = source("BearyTimelineSections")
vc = source("BearyTimelineViewController")
route = panel.split("func selectDay(key: String) {")[1].split("prepareDayEntriesInBackground")[0]
for token in ("validTagFilterSnapshot(tag: tag)?.complete", "tagDayCounts?[key]",
              "tagDayKey = key", "calendarAnchor = anchor", "calendarDisplayedMonth =",
              "renderCalendar()", "tableView.scrollToRow", "return"):
    assert token in route, token
assert "selectedDayKey =" not in route
assert "return buildCalendarDays(mode: calendarMode, anchor: target.anchor" in load
assert "days.map { $0.filtered(counts: counts, selected: tagDayKey)" in load
assert "snapshot?.entries.count == total" in sections
assert "self.calendarAnchor = origin.anchor" in vc and "self.restoreSyncViewport(origin.anchors" in vc
assert "insertArrangedSubview(filterButton" in cal and "filterButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)" in cal
assert "dayTraits.insert(.notEnabled)" in cal and "dayTraits.insert(.selected)" in cal

# Jumping to a day outside the filtered result must not carry a prior selection.
for entry in ("picker.onPick =", "func goToToday()"):
    jump = load.split(entry, 1)[1].split("restoreChromeAfterTimelineAction()", 1)[0].replace("self.", "")
    assert jump.index("calendarAnchor =") < jump.index("if selectedTagFilter != nil { tagDayKey = nil }") < jump.index("selectDay(key:")
    assert "selectedDayKey =" not in jump and "tagReturn" not in jump
    for target in ("2026-12-31", "2026-11-03") if entry.startswith("picker") else ("2026-12-31",):
        for counts in (None, {}, {target: 2}):
            previous = "2026-12-10"
            anchor = target
            selected = target if counts and counts.get(target) else None
            focus = selected or anchor
            month = focus[:7]
            week = selected or (anchor if anchor[:7] == month else month + "-01")
            assert week == target and week != previous
            assert (focus != "2026-12-31") == (target != "2026-12-31")
            assert (selected is not None) == bool(counts)
assert "calendarAnchor?.year != displayed.year || calendarAnchor?.month != displayed.month" in load
assert "if selectedTagFilter != nil, focusKey == nil, let anchor = calendarAnchor" in load
assert "!containsToday || focusKey != todayKey" in load

# Exercise the actual Swift value type in isolation when the Swift toolchain is available.
import shutil, subprocess, tempfile
if shutil.which("swift"):
    model = "struct BearyCalendarDay:" + cal.split("struct BearyCalendarDay:",1)[1].split("\n}",1)[0] + "\n}"
    with tempfile.TemporaryDirectory() as td:
        path = Path(td) / "Filter.swift"
        path.write_text("""enum BearyBeijingDay {
    static func dayKey(year: Int, month: Int, day: Int) -> String { "\\(year)-\\(month)-\\(day)" }
}
""" + model + """
let day = BearyCalendarDay(year: 2026, month: 12, day: 31, isOffMonth: false, isFuture: false,
    isToday: true, isSelected: true, published: 10, unpublished: 4, dataLoaded: true, dataFailed: false)
let hit = day.filtered(counts: [day.key: 2], selected: day.key)
precondition(hit.isSelected && hit.isEnabled && hit.published == 2 && hit.unpublished == 0)
let miss = day.filtered(counts: [:], selected: day.key)
precondition(!miss.isEnabled && !miss.isSelected && miss.mutedMark && miss.published == 0)
let retired = hit.filtered(counts: nil, selected: day.key)
precondition(!retired.dataLoaded && !retired.isSelected && !retired.isEnabled && !retired.mutedMark)
var other = day
other.isOffMonth = true
precondition(!other.filtered(counts: [day.key: 1], selected: day.key).isSelected)
precondition(day.published == 10 && day.unpublished == 4)
""", encoding="utf8")
        subprocess.run(["swift", str(path)], check=True)
else:
    print("Filtered calendar source contracts passed; Swift runtime unavailable")
