#!/usr/bin/env python3
"""AX action wiring and synthetic decision checks, no real attachment or UIKit host."""
import json
from pathlib import Path
r = Path(__file__).resolve().parents[1] / "ios/App/App"
text = (r / "BearyComposerText.swift").read_text()
model = (r / "BearyDraftModels.swift").read_text()
catalog = json.loads((r / "Localizable.xcstrings").read_text())["strings"]
labels = text.split("func refreshAttachmentAccessibilityLabels()", 1)[1].split("@objc func didTapImageItem", 1)[0]
assert "element.reorderBinding = UUID()" in labels and "element.reorderBinding == binding" in labels
assert "element.accessibilityCustomActions = directions.map" in labels
assert "$0.target(from: index, count: order.count) != nil" in labels
assert "(item.container.accessibilityElements?.first as? BearyComposerImageAccessibilityElement) === element" in labels
assert "scope: scope, expectedOrder: order" in labels
gate = text.split("private func canUseAccessibleImageReorder(", 1)[1].split("private func moveImageForAccessibility(", 1)[0]
assert "currentUserId: session.currentUser?.id, confirmedLocalGuest: session.isConfirmedLocalGuest" in gate
assert "identityResolved: session.identityResolved, authUnknown: session.authUnknown" in gate
assert "cloudSessionExpired: session.cloudSessionExpired, localAccountId: SessionManager.localAccountId" in gate
assert "guard let owner = BearyImageReorderAdmission.accessibleOwner" in gate
admission = model.split("static func accessibleOwner(", 1)[1].split("enum BearyImageReorderDirection", 1)[0]
assert "guard !authUnknown, !cloudSessionExpired" in admission
assert "if confirmedLocalGuest" in admission
assert "currentUserId == nil ? localAccountId : nil" in admission
assert "guard identityResolved, let currentUserId, currentUserId > 0" in admission
observer = (r / "BearyComposerViewController.swift").read_text().split("func handleEditOriginAccountChanged()", 1)[1].split("func refreshEditOriginFreeze()", 1)[0]
assert "if isEditMode { refreshEditOriginFreeze() }" in observer
assert "refreshAttachmentAccessibilityLabels()" in observer
assert "canMutateImageReorder && draggingImageItem == nil && imageReorderTransaction == nil" in gate
assert "scope.ownerAccountId == owner && scope.currentAccountId == owner" in gate
assert "scope == currentImageReorderScope()" in gate
ax = text.split("private func moveImageForAccessibility(", 1)[1].split("private func commitImageReorder(", 1)[0]
assert "expectedOrder == imageItems.map" in ax and "imageItems.contains(where: { $0 === item })" in ax
assert "presentedViewController == nil" in ax and "viewIfLoaded?.window != nil" in ax
assert "transaction.moveAdjacent" in ax and "commitImageReorder(transaction, ended: true)" in ax
assert "UIAccessibility.post(notification: .layoutChanged, argument: element)" in ax
assert "scheduleDraftSave()" not in ax and "imageItems =" not in ax
commit = text.split("private func commitImageReorder(", 1)[1].split("/// Cancel never writes imageItems", 1)[0]
assert "transaction?.committedOrder(current: identities, scope: currentImageReorderScope()" in commit
assert "Set(installed) == Set(containers)" in commit and "imageItems = reordered" in commit
assert commit.count("scheduleDraftSave()") == 1
assert commit.index("imageItems = reordered") < commit.index("refreshAttachmentAccessibilityLabels()") < commit.index("scheduleDraftSave()")
for key in ["composer.image.move_earlier_accessibility", "composer.image.move_later_accessibility"]:
    assert all(catalog[key]["localizations"][lang]["stringUnit"]["value"] for lang in ["zh-Hans", "en"])
assert "func moveAdjacent" in model and "return move(id, to: target)" in model
def move(order, item, delta, *, binding=True, owner=True, scope=True, dragging=False):
    if not (binding and owner and scope) or dragging or item not in order:
        return None
    i = order.index(item)
    j = i + delta
    if j < 0 or j >= len(order):
        return None
    result = list(order)
    result.insert(j, result.pop(i))
    return result
assert move(["a", "b", "c"], "b", -1) == ["b", "a", "c"]
assert move(["a", "b", "c"], "a", -1) is None
assert move(["a", "b", "c"], "c", 1) is None
for flags in [{"binding": False}, {"owner": False}, {"scope": False}, {"dragging": True}]:
    assert move(["a", "b", "c"], "b", 1, **flags) is None
# Confirmed owner synthetic cases mirror the pure Swift gate; XCTest
# executes the actual method once a native host is available.
def authorized_owner(user, guest, resolved, unknown=False, expired=False):
    if unknown or expired:
        return None
    if guest:
        return -1 if user is None else None
    return user if resolved and user is not None and user > 0 else None
assert authorized_owner(None, False, False) is None
assert authorized_owner(None, False, True) is None
assert authorized_owner(None, True, False) == -1
assert authorized_owner(None, True, False, unknown=True) is None
assert authorized_owner(101, False, False) is None
assert authorized_owner(101, False, True, expired=True) is None
assert authorized_owner(101, False, True, unknown=True) is None
assert authorized_owner(101, False, True) == 101
print("accessible adjacent reorder and original transaction source contract passed")
