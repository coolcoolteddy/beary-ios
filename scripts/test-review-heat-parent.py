"""Exercise both real profile hide routes before the optimistic delete touches disk.
Use the source action order for the synthetic schedules. No SDK or user store is required.
"""
from itertools import permutations
from pathlib import Path
import re

app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("Beary" + name + ".swift")).read_text("utf8")

def method(s, name):
    return s.split("func " + name + "(", 1)[1].split("\n    }", 1)[0]

def ordered(s, *parts):
    for part in parts:
        assert part in s, part
        s = s.split(part, 1)[1]

chrome = read("ChromePages")
apply = read("ProfileViewControllerApply")
modules = read("ProfileViewControllerModules")
heat = read("HeatmapView")
admission = read("ReviewTransit").split("struct BearyReviewHeatAdmission", 1)[1].split("\n}", 1)[0]
retire = "heatmapView.retirePaperHeatmap()"
hide = "BearyMotion.setHidden(true, on: card)"

def routes(chrome, apply, modules, heat):
    ordered(chrome, "let removal = OptimisticDeleteRemoval(", "self.profileVC?.removeDeletedEntry(entryId: entryId)",
            "self.finishLocalDelete(", "private func finishLocalDelete(", "runDiaryDiskWrite(",
            "writeDeleteTombstone(", "guard ok else", "self.restoreEntryAfterDeleteFailed(")
    ordered(method(apply, "removeDeletedEntry"), "modulesCorpus.removeAll { $0.id == entryId }",
            "modulesServerCorpus.removeAll", "modulesLocalCorpus.removeAll", "guard isViewLoaded", "renderModules()")
    ordered(method(apply, "restoreDeletedEntry"), "modulesCorpus.insert(entry", "renderModules()")
    assert "heatmapView.setEmbeddedInCard()" in modules
    assert "isPaperEmbedded = true" in method(heat, "setEmbeddedInCard")
    ordered(method(heat, "retirePaperHeatmap"), "guard isPaperEmbedded", "configureGeneration += 1",
            "admission.retire()", "pendingRead = nil", "reviewRead = nil", "modelRead = nil",
            "concealExpiredModel()", "isHidden = true")
    ordered(method(heat, "beginConfigure"), "pendingRead = reviewRead", "configureGeneration += 1",
            "admission.begin(generation: configureGeneration, visible: visible)")
    ordered(method(heat, "applyPreparedModel"), "accepts(resultGeneration: generation, currentGeneration: configureGeneration)",
            "pendingRead.isCurrent", "admission.mayShow(", "reviewRead === pendingRead", "!model.allMonths.isEmpty",
            "modelRead = pendingRead", "guard modelRead?.isCurrent", "accessibilityElementsHidden = false",
            "isUserInteractionEnabled = true", "isHidden = false")
    ordered(method(read("ProfileViewControllerStats"), "renderHeatmap"), "heatmapView.bindReviewRead(photoSource)",
            "heatmapView.configure(entries: visible)")
    ordered(method(heat, "bindReviewRead"), "reviewReadOrigin === source", "source.isCurrent",
            "reviewRead?.isCurrent == true", "clearMoodTrail()", "reviewReadOrigin = source",
            "reviewRead = source?.ticketOnly")
    assert "requested = nil" in admission and "requested == generation && current && nonempty" in admission
    assert "resultGeneration == currentGeneration" in method(read("HeatmapGridModel"), "accepts")
    body = method(modules, "renderModules")
    partial, loading = body.split("guard modulesCorpusComplete else {", 1)
    branch = partial.split("if modulesLoadFailed || modulesCorpusPartial {", 1)[1].split("if modulesCorpus.isEmpty {", 1)[1]
    cached, empty = branch.split("if !showingCachedStats {", 1)
    assert retire not in cached and hide not in cached
    assert "renderHeatmap(visible: countable)" in empty and "renderHeatmap(visible: countable)" in loading
    return (empty.split("}\n            } else {", 1)[0], loading.split("updateModulesRetryRow()", 1)[0])

def actions(branch):
    # Preserve order, including the pre-fix route which performed hide alone.
    assert "for card in [heatmapView, statsCard, thisDayCard, randomCard] {" in branch
    return re.findall(re.escape(retire) + "|" + re.escape(hide), branch)

def schedule(branch, events, visible):
    ticket = object()  # one owner, session, publication, trash and tombstone snapshot throughout
    generation = requested = 1
    pending = ticket
    shown = True
    for action in actions(branch):
        if action == retire:
            generation += 1
            requested = pending = None
        if action == hide:
            shown = False
    assert not shown
    restored = None
    should_show = False
    for event in events:
        if event == "restore":
            generation += 1
            restored = generation
            requested = restored if visible else None
            pending = ticket
        elif event == "hideAgain":
            generation += 1
            requested = pending = None
            shown = should_show = False
        else:
            result = restored if event == "fresh" else 1
            nonempty = event != "fresh" or visible
            if result == generation and pending is ticket and requested == result and nonempty:
                shown = True
            if event == "fresh" and visible and events.index("restore") > (
                    events.index("hideAgain") if "hideAgain" in events[:events.index("fresh")] else -1):
                should_show = True
        assert shown == should_show, (events, event, actions(branch))

inputs = [chrome, apply, modules, heat]
branches = routes(*inputs)
runs = 0
for branch in branches:
    assert actions(branch) == [retire, hide]
    schedule(branch, ("late",), True)
    runs += 1
    for events in permutations(("late", "restore", "fresh", "lateAgain", "hideAgain")):
        if events.index("fresh") < events.index("restore"):
            continue
        for visible in (True, False):
            schedule(branch, events, visible)
            runs += 1

# Remove each real call separately. Each old route must reproduce resurrection without a disk change.
for index, branch in enumerate(branches):
    mutant = modules.replace(branch, branch.replace(retire, ""), 1)
    changed = routes(chrome, apply, mutant, heat)[index]
    assert actions(changed) == [hide]
    try:
        schedule(changed, ("late",), True)
    except AssertionError as failure:
        assert failure.args[0][1] == "late"
        continue
    raise AssertionError("late model unexpectedly blocked in pre-fix branch")

mutants = [
    (0, "self.profileVC?.removeDeletedEntry(", "skip("), (0, "self.finishLocalDelete(", "skip("),
    (1, "modulesCorpus.removeAll", "skip"), (1, "renderModules()", "skip()"),
    (2, "if !showingCachedStats {", "if true {"), (2, "heatmapView.setEmbeddedInCard()", "skip()"),
    (3, "configureGeneration += 1", "skip()"), (3, "admission.retire()", "skip()"),
    (3, "pendingRead = nil", "skip()"), (3, "guard modelRead?.isCurrent", "guard true"),
    (3, "reviewRead === pendingRead", "true"), (3, "admission.mayShow(", "skip("),
]
for index, before, after in mutants:
    changed = list(inputs)
    assert before in changed[index]
    changed[index] = changed[index].replace(before, after)
    try:
        routes(*changed)
    except (AssertionError, IndexError, ValueError):
        continue
    raise AssertionError("surviving mutation: " + before)
print(f"Parent withdrawal: {runs} synthetic same-ticket schedules, 2 pre-fix traces reproduced, "
      f"{len(mutants)} additional Swift route mutations rejected.")
