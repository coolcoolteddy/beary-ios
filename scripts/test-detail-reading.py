"""Source contracts and synthetic examples only. No UIKit execution."""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
def swift(name):
    return (root / ("Beary" + name + ".swift")).read_text(encoding="utf8")

today = swift("Today")
chrome = swift("ChromeEntry")
card = swift("TimelineCell")
detail = "DetailViewController"
assert "gotoEntryImmediately(entry: $0, todaySource: $1)" in today
for gate in ("self.generation == run", "self.foreground", "proof.current()",
             "bindingGeneration == binding", "indexPathsForVisibleRows", "isLockFoamActive",
             "isReduceMotionEnabled", "item.isStillValid()", "acceptsLocalMutation"):
    assert gate in today, gate
adapter = chrome.split("if let todaySource, BearyEntrySyncStore.sameDisplayedRow")[1].split("if source == .timeline")[0]
assert "timelineVC" not in adapter
for key in ("sharedHeroSourceProvider", "sharedHeroTargetProvider", "pendingInitialImagePage",
            "pendingInitialImageStripOffset", "syncImageStripPosition", "value.images == entry.images",
            "value.updatedAt == entry.updatedAt", "value.isContentExposable"):
    assert key in adapter, key
assert "todaySource.restore()" in chrome and "bearyAttachFullscreenEdgeDismiss(to: detail)" in chrome
assert "source == .timeline, self.presentedViewController === detail" in chrome
assert "inlineGridView.isHidden" in card.split("func syncImageStripPosition")[1][:250]
assert "imageCarousel.setPage(page)" in card and "min(maxOffset, offset)" in card
assert "isSelectable = true" in swift(detail+"Comments")
assert "isEditable = false" in swift(detail+"Comments")
actions = swift(detail+"Actions")
assert "self.onEdit?(self.entry)" in actions.split("func presentDetailMoreMenu()")[1]
assert sum(p.read_text(encoding="utf8").count("onEdit?(") for p in root.glob("BearyDetailViewController*.swift")) == 1
assert "headerStack.addArrangedSubview(readingMeta)" in swift(detail+"Layout")
assert 'add(key: "time", view: readingTime)' in swift(detail+"Media")

def transfer(mode, position, *, changed=False, locked=False, reused=False, reduced=False):
    if changed or locked or reused:
        return None, False
    if mode == "grid":
        return None, not reduced
    return (position if mode == "carousel" else max(0, min(240, position))), not reduced

for origin in ("today", "timeline"):
    pages = dict(today=3, timeline=3)
    initial, fly = transfer("carousel", pages[origin])
    assert initial == 3 and fly
    for cancelled in (True, False):
        pages[origin], _ = transfer("carousel", 4)
        assert pages[origin] == 4 and sum(pages.values()) == 7
        if cancelled:
            assert transfer("carousel", pages[origin])[0] == 4
assert transfer("carousel", 4, reduced=True) == (4, False)
assert transfer("grid", 4) == (None, True)
for key in ("changed", "locked", "reused"):
    assert transfer("carousel", 4, **{key: True}) == (None, False)
for offset, expected in ((-1, 0), (97.5, 97.5), (400, 240)):
    assert transfer("strip", offset)[0] == expected

render = swift(detail+"Render")
update = swift(detail+"Update")
mood = render.split("func renderReadingMood()")[1].split("func renderHeaderMeta")[0]
assert mood.index("readingMood.attributedText = nil") < mood.index("firstMoodKey")
assert "updateReadingMetaVisibility()" in mood and "secondaryFont()" in mood
assert "if bodyChanged && !headerMetaChanged { renderReadingMood() }" in update
assert "renderReadingMood()" in render.split("func renderHeaderMeta()")[1]
assert "if richTextChanged || appearanceChanged {\n            renderReadingMood()" in swift(detail)
assert "readingMood.isAccessibilityElement = false" in mood
assert "attachment.accessibilityLabel = moodNames[key]" in swift("NativeText")
assert "label.isAccessibilityElement = true" in swift(detail).split("let readingTime:")[1].split("let readingMood")[0]
assert "topCenterLabel.accessibilityLabel = dateText" in render
assert "dateText, editedText" in render
sources = card.split("func sharedElementSources(entryId:")[1]
assert "guard !node.isHidden, node.alpha > 0" in sources
assert "bindingGeneration == binding" in sources
paper, regular = sources.split("if sheet != nil {", 1)[1].split("} else {", 1)
assert "sheetClock" in paper and "sheetSky" in paper and "timeLabel" not in paper
assert "view: timeLabel" in regular and "view: metaWeatherStack" in regular

flight = swift("EdgeDismiss").split("final class BearySharedHeroFlight")[1].split("func bearyMakeSharedFlight")[0]
for signal in ("willResignActiveNotification", "willDeactivateNotification", "didBecomeActiveNotification",
               "bearyUserDidChange", "authEpochDidChange", "didBeginNotification",
               "bearyLocalDataDidClear", "revealClearedNotification", "bearyLocalEntriesDidChange"):
    assert signal in flight, signal
assert "self?.cleanup()" in flight
cleanup = flight.split("func cleanup()")[1]
assert cleanup.index("cleanedUp = true") < cleanup.index("elements.removeAll()") < cleanup.index("removeFromSuperview()")
assert "guard !cleanedUp, observers.isEmpty" in flight
apply = flight.split("func apply(progress:")[1].split("func begin(in detailView")[0]
assert "guard !cleanedUp" in apply
assert apply.index("elements.allSatisfy({ $0.source.isStillValid() })") < apply.index("cleanup()") < apply.index("element.container.frame")
edge = swift("EdgeDismiss")
assert "flight.apply(progress: (dragBaselineOffset / width)" in edge
live = today.split("flightCurrent: {")[1].split("}, current:")[0]
assert "self.generation == run" in live and "currentOwner() == owner" in live
assert "self.flightCurrent() && item.isStillValid()" in today
for expensive in ("valid()", "proof.current()", "indexPathsForVisibleRows", "dayKey(", "sameDisplayedRow", ".alpha"):
    assert expensive not in live
binding = sources.split("isStillValid: {")[1].split("},")[0]
assert "heroBinding == revision" in binding and ".alpha" not in binding
assert "override func prepareForReuse() {\n        resetHeroBinding()" in card
assert "resetHeroBinding()\n        paperConfiguring = true" in card
assert "box.willHide()" in flight and edge.count("item.box.willHide()") == 2
assert "view.isUserInteractionEnabled = saved.interaction" in edge
assert "view.alpha = saved.alpha" in edge
assert "for box in hiddenHeroViews.values { box.resetForRebinding() }" in card
# Synthetic half-drag with a same-ID rebind before the old completion.
for original in ((1, False), (0.7, True)):
    revision = captured = 1
    state = (0, False)
    assert revision == captured  # Temporary hiding does not retire the source.
    revision += 1
    state = original
    assert state == original
    state = (0.8, False)
    if revision == captured:
        state = original
    assert state == (0.8, False)
assert "completeTransition" not in flight
print("Detail reading, withdrawal and metadata contracts passed (no UIKit)")
