#!/usr/bin/env python3
"""Source/layout contract only; UIKit device touch/morph acceptance remains native."""
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
controller = (app / "BearyDetailViewController.swift").read_text()
comments = (app / "BearyDetailViewControllerComments.swift").read_text()
design = (app / "BearyNativeDesign.swift").read_text()

builder = comments.split("func buildCommentReplyBar()", 1)[1].split(
    "@objc func commentGlassAccessibilityChanged()", 1
)[0]
refresh = comments.split("@objc func commentGlassAccessibilityChanged()", 1)[1].split(
    "// MARK: - 评论草稿", 1
)[0]
factory = design.split("enum BearyGlass {", 1)[1].split("static var neutralTint", 1)[0]

# Official interactive material, scoped hosting rather than changing background glass globally.
assert "interactive: !UIAccessibility.isReduceMotionEnabled" in controller
assert "fallbackFill: .secondarySystemFill" in controller
assert "effect.isInteractive = interactive" in factory
assert "view.isUserInteractionEnabled = false" in factory
assert "UIBlurEffect(style: .systemMaterial)" in factory
assert "UIAccessibility.isReduceTransparencyEnabled" in factory
assert "commentCapsuleBackgroundView.isUserInteractionEnabled = true" in builder
assert "let capsuleContentView = commentCapsuleBackgroundView.contentView" in builder
for child in (
    "commentImagePreviewContainer",
    "commentInputTextView",
    "commentSendButton",
    "commentImageButton",
):
    assert f"capsuleContentView.addSubview({child})" in builder
    assert f"commentReplyBar.addSubview({child})" not in builder
assert builder.index("capsuleContentView.addSubview(commentInputTextView)") < builder.index(
    "capsuleContentView.addSubview(commentImageButton)"
)
# The thumbnail's remove badge has an intentionally overflowing 44pt hit target;
# its parent stays the reply bar, not the clipped preview or glass content.
assert "commentReplyBar.addSubview(commentImageRemoveButton)" in builder
assert "capsuleContentView.addSubview(commentImageRemoveButton)" not in builder
print("official interactive glass / real content hosting contract passed")

# Real UITextView, existing geometry, native selection and keyboard, no imitation.
assert "let commentInputTextView = UITextView()" in controller
for snippet in (
    "commentInputTextView.delegate = self",
    "bodyLabel.delegate = self",
    "commentInputTextView.isScrollEnabled = true",
    "commentInputTextView.clipsToBounds = true",
    "commentInputTextView.returnKeyType = .default",
    "commentInputHeightConstraint = commentInputTextView.heightAnchor.constraint(equalToConstant: Self.commentInputSingleLineHeight)",
    "view.safeAreaLayoutGuide.bottomAnchor",
    "BearyDesktop.columnWidth",
    "commentSendButton.widthAnchor.constraint(equalToConstant: 24)",
    "commentImageButton.widthAnchor.constraint(equalToConstant: 24)",
    "commentSendButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -10)",
    "commentImageButton.bottomAnchor.constraint(equalTo: commentInputTextView.bottomAnchor, constant: -10)",
    "commentImageButton.addTarget(self, action: #selector(commentImageTapped), for: .touchUpInside)",
    "commentSendButton.addTarget(self, action: #selector(commentSendTapped), for: .touchUpInside)",
    ".capsule(maximumRadius: Double(Self.commentInputSingleLineHeight / 2))",
):
    assert snippet in builder, snippet
assert "static let commentInputSingleLineHeight: CGFloat = 44" in controller
assert all(token not in builder for token in (
    ".bearyAddPressFeedback()", "addGestureRecognizer(", "CGAffineTransform(", ".transform =",
))
assert "class BearyHit44Button: UIButton" in design
assert "static let minSize: CGFloat = 44" in design
# Nominal layout model: the 24pt icons sit 12pt inward and 10pt above
# the input bottom; 44pt expanded regions remain inside the new content host.
for width in (240, 329, 536, 600):
    for height in (44, 72, 160, 240):
        hit = 44
        for x in (12, width - 12 - 24):
            y = height - 10 - 24
            dx = (hit - 24) / 2
            assert 0 <= x - dx <= x + 24 + dx <= width
            assert 0 <= y - dx <= y + 24 + dx <= height
print("unchanged input/buttons/geometry and no manual press scaling contract passed")

# Reduced motion/transparency changes use the existing fallback recipe, not
# a replacement UITextView that loses text, selection or first responder.
for name in ("reduceMotionStatusDidChangeNotification", "reduceTransparencyStatusDidChangeNotification"):
    assert f"name: UIAccessibility.{name}" in controller
    assert controller.count(f"name: UIAccessibility.{name}") == 2
assert "interactive: !UIAccessibility.isReduceMotionEnabled" in refresh
assert "fallbackFill: .secondarySystemFill" in refresh
for property in ("effect", "backgroundColor", "contentView.backgroundColor", "clipsToBounds"):
    assert f"commentCapsuleBackgroundView.{property} = appearance.{property}" in refresh
assert all(token not in refresh for token in (
    "addSubview(", "removeFromSuperview(", "commentInputTextView.", "resignFirstResponder", "becomeFirstResponder",
))
print("same live input host through accessibility setting updates contract passed")
