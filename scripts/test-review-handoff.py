"""Exercise scheduling with synthetic identities. UIKit behaviour is covered separately by XCTest."""
from itertools import permutations, product
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("Beary" + name + ".swift")).read_text("utf8")

text = read("HeatmapView")
def method(sig):
    return text.split(sig, 1)[1].split("\n    }", 1)[0]
retire = method("func retirePaperHeatmap()")
notify = method("private func hideExpiredRead()")
deny = method("private func concealExpiredModel()")
start = method("private func beginConfigure(visible: Bool)")
finish = method("private func applyPreparedModel(")
reverse = method("private func finish(day:")
assert "guard isPaperEmbedded, modelRead?.isCurrent != true" in notify
assert "isHidden = true" in notify and "admission.retire()" not in notify
assert "concealExpiredModel()" in notify and "concealExpiredModel()" in start
assert "pendingRead = reviewRead" in start and "modelRead?.isCurrent != true" in start
assert "admission.begin(generation: configureGeneration, visible: visible)" in start
assert "admission.retire()" in retire and "configureGeneration += 1" in retire
assert "clearMoodTrail()" in deny and "retirePaperHeatmap()" in finish
ordered = ["accepts(resultGeneration:", "pendingRead.isCurrent", "admission.mayShow(",
           "reviewRead === pendingRead", "!model.allMonths.isEmpty", "modelRead = pendingRead",
           "applyScopeState()", "guard modelRead?.isCurrent == true", "\n            isHidden = false"]
positions = [finish.index(s) for s in ordered]
assert positions == sorted(positions)
for field, state in [("canvas.isHidden","true"), ("summaryLabel.isHidden","true"),
                     ("accessibilityElementsHidden","true"), ("isUserInteractionEnabled","false")]:
    shown = "true" if state == "false" else "false"
    assert f"{field} = {state}" in deny
    assert finish.index(f"{field} = {shown}") > finish.index("modelRead = pendingRead")
assert "source.window === view.window" in reverse and "BearyReviewHeatAdmission.reverse(" in reverse
assert "motion: BearyMotion.animated(true)" in reverse and "read?.current != false" in reverse

# Notification delivery may straddle configure. It must never invalidate an independent newer request.
# A second request on the same owner has an independent generation, including when it is empty.
def sweep(fault=""):
    covered = set()
    count = 0
    for events in permutations(("start", "notify", "old", "ready", "cut", "repeat")):
        if events.index("ready") < events.index("start") or events.index("cut") < events.index("start"):
            continue
        for action, requested, nonempty in product(("noop", "revoke", "retire", "newer"),
                                                   (False, True), (False, True)):
            current, attached, generation = 2, 1, 1
            desired = 1
            section = content = True
            started = False
            for event in events:
                if event == "start":
                    started = True
                    generation = 2
                    desired = generation if requested else None
                    if attached != current or not requested:
                        content = False
                        section = requested
                elif event == "cut":
                    if action == "revoke":
                        current = None
                        section = content = False
                    elif action in ("retire", "newer"):
                        generation = 3
                        desired = 3 if action == "newer" else None
                        section = content = False
                elif event in ("notify", "repeat"):
                    if attached != current:
                        content = section = False
                else:
                    result = 1 if event == "old" else 2
                    if result == generation or fault == "generation":
                        if result != current or result != desired or not nonempty:
                            section = content = False
                        else:
                            attached = result
                            content = True
                            if fault != "outer":
                                section = True
                if started:
                    assert not content or (section and attached == current == desired == generation and nonempty)
                if event == "ready":
                    expect = requested and nonempty and (action == "noop" or events.index("cut") > events.index("ready"))
                    assert (content and section) == expect
                    if expect:
                        covered.add(events.index("start") < events.index("notify") < events.index("ready"))
                if event == "old" and started and events.index("ready") < events.index("old"):
                    if requested and nonempty and action == "noop":
                        assert content and section
            assert (content and section) == (action == "noop" and requested and nonempty)
            count += 1
    assert covered == {False, True}
    return count

cases = sweep()
for fault in ("outer", "generation"):
    try:
        sweep(fault)
    except AssertionError:
        continue
    raise AssertionError("surviving regression " + fault)
print(cases, "synthetic handoff schedules, 2 rejected mutants, source/AX/reverse checks passed")
