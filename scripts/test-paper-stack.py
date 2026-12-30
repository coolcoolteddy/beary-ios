"""Source contracts and synthetic ordering model only. Never opens a diary store."""
from pathlib import Path
from random import Random
import json

root = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (root / ("Beary" + name + ".swift")).read_text(encoding="utf8")

batch = read("BatchSelect")
for fragment in ("isContentExposable && !isDeviceOnly", "table.panGestureRecognizer.require(toFail: pan)",
                 "UIAccessibility.isVoiceOverRunning", "UIAccessibility.isReduceMotionEnabled",
                 "paperSourcePath", "table?.cellForRow(at: path) === cell", "savedPaperInset",
                 "if isExecuting {", "retiringPapers = true", "pan.state == .ended && !isExecuting",
                 "order.publish(ids, selected.ids)", "selected.retain(Set(config.allIds()))"):
    assert fragment in batch, fragment
for host in ("Today", "TimelineViewController"):
    code = read(host)
    for name in ("installPapers", "leavePapers", "canJoinPaperSelection", "standardActions()", "paperSourcePath"):
        assert name in code, (name, host)
assert "paper.count" in json.loads((root/"Localizable.xcstrings").read_text(encoding="utf8"))["strings"]
assert "paper.edge" in read("TimelineCell")
assert "testPaperStackBothPages" in (root.parent/"BearyScreenshotTests/BearyScreenshotTests.swift").read_text(encoding="utf8")
rng = Random(3132)
for n in (3, 8, 32):
    ids = list(range(n + 1))
    chosen = ids[:-1]
    folded = True
    for step in range(9600):
        source = [0] + ids[:]
        rng.shuffle(source)
        key = n if step == 0 else rng.choice(ids)
        if key in chosen:
            chosen.remove(key)
        else:
            chosen.append(key)
        if step and rng.randrange(5) == 0:
            folded = not folded
        if step and rng.randrange(7) == 0:
            source = [x for x in source if x != key]
            chosen = [x for x in chosen if x in source]
        first, rest = {}, []
        for i, x in enumerate(source):
            if x in chosen:
                first.setdefault(x, i)
            else:
                rest.append(i)
        faces = chosen[-1:] if folded else chosen
        slots = [first[x] for x in faces] + rest
        assert len(slots) == len(set(slots)) <= len(source)
        assert [source[i] for i in slots] == faces + [x for x in source if x not in chosen]
        if not step:
            assert len(chosen) == n + 1 and len(slots) == 1
print("Paper host source contracts and 28800 synthetic transitions passed (no UIKit)")

today = read("Today")
assert today.index("return shell") < today.index("let source = batchSelect?.paperSourcePath(indexPath)")
for token in ("responsePicker.leave()", "lockMenu.leave()", "self.shells.isEmpty",
              "cell.lockBlurView.bindingGeneration == binding", "self.settlePin(complete: source.complete)",
              "cell.onQuoteEntry", "cell.onResponseTapped", "presentTimelineImageViewer"):
    assert token in today
for token in ("paperPan?.isEnabled = enabled", "order.finishTurn(", "return self.expandPaper(id)",
              "guard pan.state == .ended, permitsPaperMotion", "pair.destination"):
    assert token in batch
assert batch.count("guard permitsPaperMotion else") >= 3
print("Today shell, action binding, motion interruption and AX source checks passed")
