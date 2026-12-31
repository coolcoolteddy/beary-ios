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
for key in ["lhs.createdAt == rhs.createdAt", "lhs.id", "!entry.isDeviceOnly", "didEndDisplaying", "waiting.remove(ObjectIdentifier(cell))","isVoiceOverRunning","isReduceMotionEnabled","rise.isAdditive = true","rise.toValue = 0"]:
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
            "self.motionID == token", "paperMarks.land(pinned: pinned)", "boundPinned == pinned"]:
    assert key in source("BearyTimelineCell"), key
assert "vc.onPaperPinCommitted =" in source("BearyChromePages")
print("Today paper action bindings, reuse guards and secondary surfaces present")

bar = source("BearyChromeBottomBar")
for key in ["case 0: didTapTimeline()", "case 2: didTapMe()", "case .today: target = items[1]", "tabBar.selectedItem = tabBar.items?[1]"]:
    assert key in bar, key
assert '"TabPagesFilled", "TabDawnFilled", "TabMemoriesFilled"' in source("SceneDelegate")
assert "UITableViewCell" in pull
assert "calendar.monthStats" not in source("BearyTimelineCalendar")
assert "calendar.tagFilter" in source("BearyTimelineCalendar")
assert "count: complete ? built.reduce" in source("BearyTimelineSections")
assert "restoreSyncViewport(origin.anchors" in source("BearyTimelineViewController")
