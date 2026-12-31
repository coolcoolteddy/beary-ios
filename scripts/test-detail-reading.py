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
print("Detail reading source checks and synthetic examples passed (no UIKit)")
