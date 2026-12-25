#!/usr/bin/env python3
from pathlib import Path
r = Path(__file__).resolve().parents[1] / "ios/App/App"
batch = (r/"BearyBatchOperations.swift").read_text()
select = (r/"BearyBatchSelect.swift").read_text()
finish = batch.split("private static func finish(", 1)[1].split("// MARK:", 1)[0]
assert finish.index("guard exit.isCurrent") < finish.index("exit.restore(") < finish.index("reload()")
assert finish.count("guard exit.isCurrent") == 2
assert finish.count("guard exit.permitsUndoPresentation") == 3
assert "owner == BearyBookmarkStore.currentOwner()" in batch
owner_gate = batch.split("func requireCurrentOwner()", 1)[1].split("func setActive", 1)[0]
assert "guard active else { return false }" in owner_gate
assert owner_gate.index("guard owner ==") < owner_gate.index("onInvalidOwner()") < owner_gate.index("return false", owner_gate.index("onInvalidOwner()"))
exit_gate = batch.split("var isCurrent: Bool", 1)[1].split("var permitsUndoPresentation", 1)[0]
assert exit_gate.index("presentation.generation == generation") < exit_gate.index("presentation.exit === self") < exit_gate.index("presentation.requireCurrentOwner()")
assert "presentation.onInvalidOwner = { [weak controller] in\n            controller?.deactivate()" in batch
assert "let complete: (Bool) -> Void = { [weak exit] success in\n            guard exit?.retirePresentation() == true else { return }" in batch
retire = batch.split("func retirePresentation()", 1)[1].split("var permitsUndoPresentation", 1)[0]
assert retire.index("guard isCurrent") < retire.index("restore(animated: false)") < retire.index("presentation.exit = nil")
assert "presentation.exit?.restore(animated: false)\n        presentation.exit = exit" in batch
assert "dimLease(on: view) === lease" in batch
assert "item.lease.owner == self.owner" in batch
assert "objc_setAssociatedObject(view, &rowDimLeaseKey, nil" in batch
for fname, count in {"BearyTimelineCell.swift": 2, "BearyDiaryCardCell.swift": 1,
                     "BearyDiaryCardCellConfigure.swift": 2, "BearyArchivedViewController.swift": 1,
                     "BearyFavoritesViewController.swift": 1, "BearySearchViewControllerRender.swift": 1}.items():
    assert (r / fname).read_text().count("BearyBatchOperations.invalidateRowPresentation(") == count
for name in ["confirmDelete", "confirmDeleteVerified", "deleteEntries", "pickBook", "assign",
             "addTags", "applyTagChange", "confirmVault", "setArchived", "setBookmarked", "pin"]:
    chunk = batch.split("private static func " + name + "(", 1)[1]
    assert "guard exit.isCurrent else { return }" in chunk.split("{\n", 1)[1].splitlines()[0]
assert "BearyDiaryVaultGate.requestAccess { granted in\n                                             guard exit.isCurrent" in batch
assert "exit?.restore(animated: false)" in batch
deactivate = select.split("func deactivate()", 1)[1].split("// MARK: - 覆盖层", 1)[0]
assert deactivate.index("config.onActiveChanged?(false)") < deactivate.index("restoreRowInteractionGate()")
assert deactivate.count("config.onActiveChanged?(false)") == 1
assert "guard self?.ownsGlobalSelection == true, self?.selectionGeneration == executionSelection" in select
assert "let enabled = !selected.isEmpty && !isExecuting" in select
assert select.count("selectionGeneration = UUID()") == 3
overlay = select.split("private func buildOverlay(",1)[1].split("@objc private func cancelTapped",1)[0]
assert "selectionGeneration" not in overlay and "updateChrome()" in overlay
assert "static var isAnyActive: Bool { activeSelector?.ownsGlobalSelection == true }" in select
activate = select.split("func activate(preselecting", 1)[1].split("func deactivate()", 1)[0]
assert activate.index("previous.deactivate(replacing: true)") < activate.index("Self.activeSelector = self") < activate.index("BearyAccessibilityActivate.interceptor =")
assert "self.selectionGeneration == activation" in activate and "self.ownsGlobalSelection" in activate
assert "let releasesGlobal = Self.activeSelector === self && Self.activeActivation == activation" in deactivate
assert deactivate.index("if releasesGlobal {") < deactivate.index("BearyAccessibilityActivate.interceptor = nil")
assert "removeRowShift(animated: !replacing)" in deactivate and "if !replacing, BearyMotion.animated(true)" in deactivate
assert "if releasesGlobal, !replacing, Self.activeSelector == nil" in deactivate
assert "BearyBatchSelectController.activeSelector == nil, BearyBatchSelectController.activeActivation == activation" in select.split("deinit {", 1)[1].split("///", 1)[0]
assert "private func toggle(_ entryId: String) {\n        guard ownsGlobalSelection" in select
assert "onActiveChanged: { active in presentation.setActive(active) }" in batch
# Synthetic decision matrix mirrors the actual guard order above; UIKit
# transitions and cells require the native host, not a Python simulation.
def disposition(active, same_generation, same_exit, same_owner):
    if not active or not same_generation or not same_exit:
        return "ignore"
    return "accept" if same_owner else "retire-current-selection"
assert disposition(True, True, True, False) == "retire-current-selection"  # same-id new epoch
assert disposition(True, False, False, False) == "ignore"  # new selection
assert disposition(True, True, False, False) == "ignore"  # older action in same selection
assert disposition(False, True, True, False) == "ignore"  # already deactivated
assert disposition(True, True, True, True) == "accept"
# Cross-controller owner model: B replaces A; an old deactivation or
# teardown token from A cannot release B, including same-selector ABA.
active_slot = ("A", 1)
old = active_slot
active_slot = None  # A synchronously retires before B acquires.
active_slot = ("B", 2)
def release(slot, token):
    return None if slot == token else slot
assert release(active_slot, old) == ("B", 2)
assert release(("A", 3), old) == ("A", 3)
assert release(active_slot, ("B", 2)) is None
print("batch selection presentation lifetime source contract and synthetic decision matrix passed")
