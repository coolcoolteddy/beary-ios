#!/usr/bin/env python3
"""VoiceOver contract: token-free merged labels, card image elements,
and the comment delete custom action hosted on the always-visible
content label (quote / createdAt<=0 rows hide the time label)."""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"

# 18-1: every merged-label assembly sanitizes title/body before joining.
for name in [
    "BearyTimelineCell.swift",
    "BearyDiaryCardCellConfigure.swift",
    "BearySearchViewControllerRows.swift",
    "BearyArchivedViewController.swift",
    "BearyFavoritesViewController.swift",
    "BearyComposerQuote.swift",
    "BearyProfileViewControllerRandom.swift",
    "BearySnapshotListViewController.swift",
    "BearyConflictSnapshotsViewController.swift",
]:
    s = (app / name).read_text()
    assert "BearyText.accessibilityPlainText" in s, name

native = (app / "BearyNativeText.swift").read_text()
assert "static func accessibilityPlainText" in native
assert "moodNames[$0]" in native

# 18-2: card image slots are button elements with total-count labels,
# failure suffix/retry hint, and activation sharing the tap path.
card_images = (app / "BearyDiaryCardCellImages.swift").read_text()
assert "final class BearyDiaryCardImageSlotView" in card_images
assert "slot.isAccessibilityElement = true" in card_images
assert "slot.accessibilityTraits = .button" in card_images
assert 'diary.image.accessibility_label_total' in card_images
assert 'diary.image.accessibility_hint_view' in card_images
assert 'diary.image.accessibility_failed_suffix' in card_images
assert 'diary.image.accessibility_hint_retry' in card_images
assert "self.activateImage(at: slot.tag, sourceView: slot)" in card_images

interact = (app / "BearyDiaryCardCellInteract.swift").read_text()
assert "func activateImage(at tappedIndex: Int, sourceView: UIView?)" in interact
assert "guardLockAccessThen" in interact

detail_layout = (app / "BearyDetailViewControllerLayout.swift").read_text()
assert 'diary.image.accessibility_label_total' in detail_layout
detail_media = (app / "BearyDetailViewControllerMedia.swift").read_text()
assert "updateAccessibility(index: imageIndex, total: keys.count)" in detail_media

# 18-3: delete custom action lives on the always-visible content label,
# never on the time label that quote / createdAt<=0 rows hide.
comments = (app / "BearyDetailViewControllerComments.swift").read_text()
row = comments.split("func makeCommentRow", 1)[1].split("func commentRowLongPressed", 1)[0]
assert "timeLabel.isHidden = item.quote != nil || item.createdAt <= 0" in row
assert "contentLabel.isAccessibilityElement = true" in row
assert "contentLabel.accessibilityCustomActions = [" in row
assert "timeLabel.accessibilityCustomActions" not in row
assert "row.commentContentLabel = contentLabel" in row

print("voiceover token/image/comment-action source contract passed")
