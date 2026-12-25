#!/usr/bin/env python3
"""Source wiring and synthetic preview/commit contract; no UIKit runtime claim."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
text = (root / "BearyComposerText.swift").read_text()
model = (root / "BearyDraftModels.swift").read_text()
controller = (root / "BearyComposerViewController.swift").read_text()
draft = (root / "BearyComposerDraft.swift").read_text()
publish = (root / "BearyComposerPublish.swift").read_text()
handler = text.split("@objc func didLongPressImageItem", 1)[1].split("func openCropEditorForImageItem",1)[0]
changed = handler.split("case .changed:", 1)[1].split("case .ended:",1)[0]
assert "transaction.move(ObjectIdentifier(item), to: target)" in changed
assert "imageItems =" not in changed and "scheduleDraftSave()" not in changed
assert "imageReorderTransaction = transaction" in changed
assert "gesture.state == .cancelled || gesture.state == .failed" in handler
assert "finishImageReorder(ended: true)" in handler
finish = text.split("private func finishImageReorder",1)[1].split("/// 图片长按拖动排序",1)[0]
commit = text.split("private func commitImageReorder(", 1)[1].split("/// Cancel never writes imageItems", 1)[0]
assert "commitImageReorder(transaction, ended: validEnd)" in finish
assert text.count("imageItems = reordered") == 1 and "imageItems = reordered" in commit
assert commit.count("scheduleDraftSave()") == 1 and "scheduleDraftSave()" not in finish
assert "canMutateImageReorder" in commit and "transaction?.committedOrder" in commit
assert "imageScrollView.isScrollEnabled = imageDragScrollWasEnabled" in finish
assert "imageReorderTransaction = nil" in finish
assert "imageItems.enumerated()" in finish and "current.container" in finish
assert "guard ended, matches(current: current, scope: scope), preview != original" in model
for method in ["insertImageItem", "removeImageItem", "deleteImageItemWithUndo"]:
    assert "cancelImageReorderPreview()" in text.split("func "+method,1)[1].split("\n",3)[1]
assert "cancelImageReorderPreview()" in text.split("@objc func didTapUndoRemovedImage()",1)[1].split("func restartUploadForRestoredItem",1)[0]
assert "cancelImageReorderPreview()" in draft.split("func removeAllImageViews()",1)[1].split("\n",3)[1]
assert "cancelImageReorderPreview()" in draft.split("func flushDraftBeforeBackground()",1)[1].split("\n",3)[1]
assert "cancelImageReorderPreview()" in publish.split("func didTapPublish()",1)[1].split("\n",3)[1]
close = publish.split("func didTapCancel()",1)[1].split("func performCloseSave",1)[0]
assert close.index("if presentedViewController != nil { return false }") < close.index("cancelImageReorderPreview()")
assert close.index("cancelImageReorderPreview()") < close.index("commitMarkedText()") < close.index("isClosing = true") < close.index("guard isEditDirtyVsOriginal()")
assert close.index("cancelImageReorderPreview()") < close.index("BearyConfirmSheet.show")
admission = text.split("private var canMutateImageReorder",1)[1].split("func cancelImageReorderPreview",1)[0]
assert all(field in admission for field in ("isClosing: isClosing", "isPublishing: isPublishing", "isDraftExitSaving: isDraftExitSaving", "editOriginFrozen: editOriginFrozen", "originMismatch: isPublishOriginMismatch()"))
assert "let validEnd = ended && canMutateImageReorder" in finish
assert "canMutateImageReorder" in handler.split("case .began:",1)[1].split("case .changed:",1)[0]
assert "canMutateImageReorder else" in changed
assert "!isClosing && !isPublishing && !isDraftExitSaving && !editOriginFrozen && !originMismatch" in model
assert "cancelImageReorderPreview()" in controller.split("override func viewWillDisappear",1)[1].split("\n",4)[2]
# Model-level synthetic transitions. Canonical is immutable during preview.
canonical = ("a", "b", "c")
preview = list(canonical)
preview.insert(2, preview.pop(0))
def commit(current, current_scope, ended):
    return tuple(preview) if ended and current == canonical and current_scope == (1,101,101,5) and tuple(preview) != canonical else None
assert canonical == ("a", "b", "c")
assert commit(canonical, (1,101,101,5), False) is None
assert commit(canonical, (1,101,101,5), True) == ("b", "c", "a")
assert commit(("a", "c"), (1,101,101,5), True) is None
assert commit(canonical, (2,101,101,5), True) is None
assert commit(canonical, (1,101,202,6), True) is None
print("image reorder preview/commit source and synthetic contract passed")
