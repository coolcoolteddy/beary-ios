from pathlib import Path
app=Path(__file__).resolve().parents[1]/"ios/App/App"
view=(app/"BearyHeatmapView.swift").read_text(encoding="utf-8")
grid=(app/"BearyHeatmapGridModel.swift").read_text(encoding="utf-8")
entry=(app/"BearyProfileViewControllerApply.swift").read_text(encoding="utf-8")
# Debug simulator fixtures must use the actual persisted Entry schema.
models=(app/"BearyAPIModels.swift").read_text(encoding="utf-8")
modules=(app/"BearyProfileViewControllerModules.swift").read_text(encoding="utf-8")
seed=(app/"BearyScreenshotSeed.swift").read_text(encoding="utf-8")
assert "var faceLocked: Int?" in models and "var archived: Int?" in models
assert "var isFaceLocked: Bool { faceLocked == 1 }" in models
assert "var isArchived: Bool { archived == 1 }" in models
assert "row.faceLocked = 1" in modules and "row.faceLocked = true" not in modules
assert "entry.faceLocked = locked ? 1 : 0" in seed
assert "entry.archived = archived ? 1 : 0" in seed
def body(s,name):
    return s.split("func "+name+"(",1)[1].split("\n    }",1)[0]
def ordered(s,*parts):
    for part in parts:
        assert part in s,part
        s=s.split(part,1)[1]
def check(v,g,e):
    apply=body(v,"applyPreparedModel")
    # Current generation/proof/admission must precede exact model identity,
    # then the preservation return before the old unconditional retirement.
    ordered(apply,"currentGeneration: configureGeneration","pendingRead.isCurrent",
        "admission.mayShow(","reviewRead === pendingRead","modelRead === pendingRead",
        "preserveActiveMoodTrace(model, timeZone: timeZone) {", "return",
        "modelRead = pendingRead","invalidateBitmapCache()")
    same=body(v,"preserveActiveMoodTrace")
    for x in ("moodGeometry != nil","!canvas.isHidden","moodCanvasSize == canvas.bounds.size",
              "configuredTimeZone == timeZone","monthFormatter.locale == Self.appLocale()","preparedModel == model"):
        assert x in same,x
    ordered(body(v,"bindReviewRead"),"reviewReadOrigin === source","source.isCurrent",
        "reviewRead?.isCurrent == true","clearMoodTrail()","reviewRead = source?.ticketOnly")
    # Current scope rather than all historic moods; valid writing cells only.
    assert "hasTraceableMood(inYear: scope == .year)" in body(v,"traceMoodMayBegin")
    assert "pan.state == .began || pan.state == .changed" in body(v,"traceMoodMayBegin")
    assert "scroll.isDragging || scroll.isDecelerating" in body(v,"traceMoodMayBegin")
    assert "fullscreenMoodReadIsCurrent = { [weak self] in self?.canRead == true }" in v
    assert "if isFullscreen, let fullscreenMoodReadIsCurrent { return fullscreenMoodReadIsCurrent() }" in body(v,"hasCurrentMoodRead")
    assert "inYear ? yearGrid : monthGrid" in body(g,"hasTraceableMood")
    assert "$0.count > 0 && !$0.future && $0.emote != nil" in body(g,"hasTraceableMood")
    assert "shouldRecognizeSimultaneouslyWith" in v
    assert "gestureRecognizer === moodLongPress && otherGestureRecognizer === pan" in v
    ordered(body(v,"traceMood"),"guard hasCurrentMoodRead()","guard traceMoodMayBegin()",
        "moodGeometry = geo","lockMoodScroll()","unlockMoodScroll()")
    assert "reviewRead === modelRead && modelRead?.isCurrent == true" in body(v,"hasCurrentMoodRead")
    ordered(body(v,"lockMoodScroll"),"scroll.isScrollEnabled","scroll.panGestureRecognizer.isEnabled",
        "moodLockedPan = pan","pan.isEnabled = false")
    ordered(body(v,"unlockMoodScroll"),"let pan = moodLockedPan","moodLockedPan = nil","pan?.isEnabled = true")
    ordered(body(v,"clearMoodTrail"),"unlockMoodScroll()","moodGeometry = nil","removeFromSuperview()")
    ordered(body(v,"invalidateMoodTraceForCorpusMutation"),"clearMoodTrail()","reviewRead = nil",
        "pendingRead = nil","configureGeneration += 1","modelWork.cancel()","admission.retire()")
    for name in ("applyEditedEntry","removeDeletedEntry"):
        ordered(body(e,name),"heatmapView.invalidateMoodTraceForCorpusMutation()","renderModules()")
    assert "guard !presentingFullscreen, hasCurrentMoodRead(), activeFullscreen == nil" in body(v,"presentFullscreen")
    # The durable stamp can still be valid during optimistic mutation. The
    # actual mounted full-screen copy must be retired via separate authority.
    ordered(body(v,"invalidateMoodTraceForCorpusMutation"),"retireMoodPresentation()","clearMoodTrail()")
    ordered(body(v,"retireMoodPresentation"),"moodPresentationRevision &+= 1",
        "activeFullscreen?.retireFromSource()")
    ordered(body(v,"presentFullscreen"),"moodPresentationRevision &+= 1",
        "BearyHeatmapFullscreenViewController(source: self)","activeFullscreen = full","vc.present(full")
    assert "private weak var activeFullscreen" in v
    assert "if activeFullscreen === controller { activeFullscreen = nil }" in body(v,"releaseFullscreen")
    ordered(body(v,"retireFromSource"),"withdrawPresentation()","dismiss(animated: false)")
    ordered(body(v,"withdrawPresentation"),"sourceRetired = true","table.isHidden = true",
        "table.isUserInteractionEnabled = false","table.accessibilityElementsHidden = true",
        "copy?.clearMoodTrailForPresentationRetirement()","table.tableHeaderView = nil","copy?.removeFromSuperview()")
    assert "guard !sourceRetired, let source, source.isCurrentMoodPresentation(openingRevision) else { return false }" in v
    assert "return read?.current ?? (source.modelRead == nil)" in v
    assert "source.isCurrentMoodPresentation(revision)" in body(v,"finish")
    assert "source?.releaseFullscreen(self)" in body(v,"viewDidDisappear")
    assert "tap.require(toFail: moodLongPress)" in v and "cardTap.require(toFail: moodLongPress)" in v
    assert "moodLockedScrollView" not in v and "scroll.panGestureRecognizer.state == .possible" not in v
check(view,grid,entry)
# Mutation-based checks catch bypasses of the actual production route, not
# a substitute fake recognizer. Native gesture timing still requires iOS.
inputs=[view,grid,entry]
mutants=[
    (0,"modelRead === pendingRead", "true"),
    (0,"preparedModel == model","true"),
    (0,"reviewReadOrigin === source","true"),
    (0,"reviewRead === modelRead && modelRead?.isCurrent == true","true"),
    (0,"guard hasCurrentMoodRead() else { clearMoodTrail(); return }","guard true else { return }"),
    (0,"scroll.panGestureRecognizer.isEnabled else { return }","true else { return }"),
    (0,"pan.isEnabled = false","pass"),
    (0,"unlockMoodScroll()","pass"),
    (1,"inYear ? yearGrid : monthGrid","yearGrid"),
    (1,"!$0.future","true"),
    (2,"heatmapView.invalidateMoodTraceForCorpusMutation()","pass"),
    (0,"retireMoodPresentation()\n        clearMoodTrail()","clearMoodTrail()"),
    (0,"activeFullscreen?.retireFromSource()","pass"),
    (0,"source.isCurrentMoodPresentation(openingRevision)","true"),
    (0,"source.isCurrentMoodPresentation(revision)","true"),
    (0,"copy?.clearMoodTrailForPresentationRetirement()","pass"),
]
for index,old,new in mutants:
    assert old in inputs[index],old
    changed=inputs.copy(); changed[index]=changed[index].replace(old,new,1)
    try:
        check(*changed)
    except (AssertionError,IndexError):
        continue
    raise AssertionError("surviving source mutation: "+old)
print(f"Heatmap actual Swift routing: {len(mutants)} mutations rejected; native gesture timing NOT exercised.")
