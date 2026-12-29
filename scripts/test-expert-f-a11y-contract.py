#!/usr/bin/env python3
"""Expert F a11y contract: batch entry gate, form-field labels, rich-text traits."""
from pathlib import Path
import re
r = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name): return (r / name).read_text()

# 06-1: custom actions are modality-independent. No unsupported Voice
# Control running-state API, idle repeating timer, or private detection.
batch = read("BearyBatchSelect.swift")
assert "isVoiceControlRunning" not in batch
assert "accessibilityTimer" not in batch
assert "Timer.scheduledTimer" not in batch
assert "func installAccessibilityEntry(on row: UIView, entryID: String?)" in batch
entry = batch.split("func installAccessibilityEntry", 1)[1].split("func scheduleAccessibilityEntryRefresh", 1)[0]
assert "guard !isActive, let entryID, !entryID.isEmpty" in entry
assert "BearyBatchRowBinding.bind(row, entryID: entryID, owner: self)" in entry
assert "active.visibleBindings.contains(where: { $0.row === row })" in entry
refresh = batch.split("func scheduleAccessibilityEntryRefresh", 1)[1].split("private func refreshAccessibilityEntry", 1)[0]
assert "guard !isActive, !pendingAccessibilityRefresh" in refresh
assert "DispatchQueue.main.async" in refresh
assert "pendingAccessibilityRefresh = false" in refresh
assert "self.refreshAccessibilityEntry()" in refresh
deactivate = batch.split("private func deactivate(replacing:", 1)[1].split("private func", 1)[0]
assert deactivate.index("visibleBindings.removeAll()") < deactivate.index("refreshAccessibilityEntry()")
assert "UIAccessibilityCustomAction" in read("BearyBatchRowBinding.swift")
binding = read("BearyBatchRowBinding.swift")
invalidate = binding.split("static func invalidate", 1)[1].split("private func detach", 1)[0]
assert "row is UITableViewCell" in invalidate
assert "owner?.scheduleAccessibilityEntryRefresh()" in invalidate
assert "binding.detach(restore: true)" in invalidate
# Shared implementation must close over each actual Xcode target, not
# require a concrete App-only selector in the hostless unit-test build.
project = (r.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
target_section = project.split("/* Begin PBXNativeTarget section */", 1)[1].split("/* End PBXNativeTarget section */", 1)[0]
sources_section = project.split("/* Begin PBXSourcesBuildPhase section */", 1)[1].split("/* End PBXSourcesBuildPhase section */", 1)[0]
def target_sources(name):
    block = re.search(r"\w+ /\* " + name + r" \*/ = \{(.*?)\n\t\t\};", target_section, re.S).group(1)
    phase = re.search(r"(\w+) /\* Sources \*/", block).group(1)
    source_block = re.search(phase + r" /\* Sources \*/ = \{(.*?)\n\t\t\};", sources_section, re.S).group(1)
    return set(re.findall(r"/\* (.*?\.swift) in Sources \*/", source_block))
app_sources = target_sources("App")
core_sources = target_sources("BearyCoreTests")
assert "BearyBatchRowBinding.swift" in app_sources & core_sources
assert "BearyBatchSelect.swift" in app_sources - core_sources
assert "BearyCoreTests.swift" in core_sources
assert "BearyBatchSelectController" not in binding
assert "protocol BearyBatchRowInvalidationOwner: AnyObject" in binding
assert "binding.owner as? BearyBatchRowInvalidationOwner" in invalidate
assert invalidate.index("binding.detach(restore: true)") < invalidate.index("owner?.scheduleAccessibilityEntryRefresh()")
assert "UIGestureRecognizerDelegate, BearyBatchRowInvalidationOwner" in batch
assert "testTableInvalidationNotifiesWeakOwnerAfterDetach" in (r.parent / "BearyCoreTests/BearyCoreTests.swift").read_text(encoding="utf-8")

assert "old.entryID == entryID, old.owner === owner" in binding
assert "element.accessibilityCustomActions = (element.accessibilityCustomActions ?? []) + [custom]" in binding
assert "self.owns(action, on: element)" in binding
assert "self.config.visibleRows().contains(where: { $0.0 == id && $0.2 === row })" in batch
assert "self.config.allIds().contains(id)" in batch
assert "guard self.ownsGlobalSelection else { return false }" in batch
assert "self.activate(preselecting: id)" in batch
# Every currently registered batch host supplies lifecycle events.
hosts = {path.name for path in r.glob("*.swift")
         if "controller.installEntryGesture()" in path.read_text(encoding="utf-8")}
assert hosts == {
    "BearyTimelineViewController.swift", "BearyDiaryBookEntriesViewController.swift",
    "BearyTagEntriesViewController.swift", "BearyFavoritesViewController.swift",
    "BearyArchivedViewController.swift", "BearySearchViewController.swift",
    "BearyTrashBatchSelect.swift",
}
# All three table hosts use willDisplay; their exact physical displayed ID
# is used rather than manufacturing an ID from a stale index path.
for name in ("BearyTimelineTableView.swift", "BearyDiaryBookEntriesViewController.swift",
             "BearyTagEntriesViewController.swift"):
    will_display = read(name).split("func tableView(_ tableView: UITableView, willDisplay cell:", 1)[1]
    assert "installAccessibilityEntry(on: cell" in will_display[:500]
for name, hooks in {
    "BearyTimelineTableView.swift": ["installAccessibilityEntry(on: cell, entryID:", "displayedEntryId"],
    "BearyDiaryBookEntriesViewController.swift": ["installAccessibilityEntry(on: cell, entryID:", "currentEntry?.id"],
    "BearyTagEntriesViewController.swift": ["installAccessibilityEntry(on: cell, entryID:", "hierarchySourceIsCurrent"],
    "BearyFavoritesViewController.swift": ["installAccessibilityEntry(on: reused, entryID:", "installAccessibilityEntry(on: rowView, entryID:"],
    "BearyArchivedViewController.swift": ["installAccessibilityEntry(on: reused, entryID:", "installAccessibilityEntry(on: rowView, entryID:"],
    "BearySearchViewControllerRows.swift": ["installAccessibilityEntry(on: row, entryID:"],
    "BearySearchViewControllerRender.swift": ["installAccessibilityEntry(on: row, entryID:"],
    "BearyTrashViewControllerRender.swift": ["installAccessibilityEntry(on: existing, entryID:", "installAccessibilityEntry(on: rowView, entryID:"],
}.items():
    for hook in hooks:
        assert hook in read(name), (name, hook)
assert read("BearyTrashViewControllerRender.swift").count("installAccessibilityEntry(on: rowView, entryID:") == 2
# Selection display-link remains only for the active mode; idle row
# configuration/reuse and one-shot refresh do not add another tick source.
assert "let link = CADisplayLink" in batch
assert "refreshLink?.invalidate()" in deactivate
print("batch AX lifecycle covers all seven hosts without idle polling")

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
