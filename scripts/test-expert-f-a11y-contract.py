#!/usr/bin/env python3
"""Expert F a11y contract: batch entry gate, form-field labels, rich-text traits."""
from pathlib import Path
r = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name): return (r / name).read_text()

# 06-1: timer gate covers all custom-action consumers, not VoiceOver only.
batch = read("BearyBatchSelect.swift")
timer = batch.split("accessibilityTimer = Timer.scheduledTimer", 1)[1].split("}", 1)[0]
for flag in ["isVoiceOverRunning", "isSwitchControlRunning", "isVoiceControlRunning"]:
    assert f"UIAccessibility.{flag}" in timer, flag
assert "guard UIAccessibility.isVoiceOverRunning else" not in batch

# 06-2: factory must set accessibilityLabel (explicit label, else placeholder).
form = read("BearyFormField.swift")
assert "accessibilityLabel: String? = nil" in form
assert "field.accessibilityLabel = [accessibilityLabel, placeholder]" in form
callers = {
    "BearyEditProfileViewController.swift": ["editprofile.name_label", "editprofile.signature_label"],
    "BearyTagPickerViewController.swift": ["tag.new", "accessibilityLabel: childCaption.text"],
    "BearyInputSheet.swift": ["accessibilityLabel: sheetTitle"],
    "BearyWishWallFormView.swift": ["wishwall.wish_label"],
    "BearyLocationPickerSheet.swift": ["location_picker.search_placeholder"],
    "BearyEmailLoginViewController.swift": ["login.email.email_placeholder",
                                            "login.email.code_placeholder", "login.password.label"],
    "BearyLANSyncViewController.swift": ["settings.lan_sync.enter_code_title"],
    "BearyDiaryBookEditViewController.swift": ["books.name_placeholder"],
}
for name, keys in callers.items():
    text = read(name)
    # Every configure call in the file passes a label (MCP surface excluded:
    # it is covered by in-flight PRs and inherits the placeholder fallback).
    for seg in text.split("BearyFormField.configure(")[1:]:
        assert "accessibilityLabel:" in seg[:700], name
    for key in keys:
        assert key in text, (name, key)
feedback = read("BearyFeedbackViewController.swift")
assert 'textView.accessibilityLabel = NSLocalizedString("feedback.description_label"' in feedback
assert "placeholderLabel.isAccessibilityElement = false" in feedback

# 06-3: shared helper exists and every rich-text surface uses it.
dynamic = read("BearyDynamicType.swift")
helper = dynamic.split("static func richTextTraitsChanged", 1)[1].split("fixedContainerMaxPointSize", 1)[0]
assert "preferredContentSizeCategory" in helper and "legibilityWeight" in helper
assert "guard let previous else { return false }" in helper
surfaces = {
    "BearyDiaryCardCell.swift": "richTextTraitsChanged",
    "BearyDetailViewController.swift": "rebuildRichTextPreservingScroll()",
    "BearyTimelineCell.swift": "rebuildTitleBodyRichText(entry: entry)",
    "BearySearchViewControllerRows.swift": "onRichTextTraitsChanged?()",
    "BearyFavoritesViewController.swift": "renderList(animatedRows: false)",
}
for name, needle in surfaces.items():
    text = read(name)
    assert "BearyDynamicType.richTextTraitsChanged" in text, name
    assert needle in text, (name, needle)
# Detail/favorites preserve scroll by ratio; annotation + favorites
# signatures include legibility so bold-text toggles actually rebuild.
assert "contentOffset.y / oldHeight" in read("BearyDetailViewControllerRender.swift")
assert "contentOffset.y / oldHeight" in read("BearyFavoritesViewController.swift")
assert "legibility: traitCollection.legibilityWeight.rawValue" in \
    read("BearyDetailViewControllerComments.swift")
assert "lhs.legibility == rhs.legibility" in read("BearyProfileAssetsSync.swift")
assert "String(traitCollection.legibilityWeight.rawValue)" in \
    read("BearyFavoritesViewController.swift")
# Timeline rebuild must not resurrect sealed (locked-unrevealed) content.
timeline = read("BearyTimelineCell.swift")
trait = timeline.split("override func traitCollectionDidChange", 1)[1].split("hoverChanged", 1)[0]
assert "!BearyDiaryLock.isLockedUnrevealed(entry: entry)" in trait
print("expert F a11y contract passed")
