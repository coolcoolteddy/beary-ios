#!/usr/bin/env python3
"""Source wiring and synthetic transfer-menu intent/lifecycle (no UIKit or real export)."""
from pathlib import Path
import json
import re
import unittest

root = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (root / "BearySettingsViewControllerLayout.swift").read_text()
catalog = json.loads((root / "Localizable.xcstrings").read_text())["strings"]
entry = source.split("private func showImportExportChoices(", 1)[1].split("@objc func openExportFormats()", 1)[0]
formats = source.split("private func showExportFormats(", 1)[1].split("@objc func openStorageSettingsPage()", 1)[0]
gate = source.split("private func canPresentTransferMenu(", 1)[1].split("private func transferMenuAction", 1)[0]
handler = source.split("private func transferMenuAction(", 1)[1].split("@objc func openImportExportPage()", 1)[0]
picker = source.split("@objc func openImportPickerFromSearch()", 1)[1].split("private func showExportFormats(", 1)[0]
confirm = (root / "BearyConfirmSheet.swift").read_text()
confirm_tap = confirm.split("@objc private func actionTapped(", 1)[1].split("override func viewDidDisappear", 1)[0]
export = (root / "BearySettingsViewControllerExport.swift").read_text()
imp = (root / "BearySettingsViewControllerImport.swift").read_text()
index = source.split("private var settingsSearchEntries", 1)[1].split("func refreshSettingsSearchAvailability", 1)[0]

def titles(section):
    return re.findall(r'BearyConfirmSheet.Action\(title: NSLocalizedString\("([^"]+)"', section)

assert titles(entry) == ["settings.import.confirm", "settings.import_export.export"]
assert titles(formats) == ["settings.backup.title", "settings.markdown_export.title",
                           "pdf.r62.title", "settings.json_export.title", "topbar.back"]
assert 'message: nil' in entry
assert "message: nil" in formats and "settings.markdown_export.scope_note" not in formats
pdf_action = formats.split('title: NSLocalizedString("pdf.r62.title"', 1)[1].split("}),", 1)[0]
assert 'subtitle: NSLocalizedString("pdf.r62.ordinary"' in pdf_action
assert set(catalog["pdf.r62.ordinary"]["localizations"]) == {"en", "zh-Hans"}
assert entry.count("transferMenuAction(scope)") == 2
assert formats.count("transferMenuAction(scope)") == 5
assert "BearyPDFStudio.present(from: host" in formats
assert "$0.importDiaryButtonTapped()" in entry and "$0.showExportFormats(scope: scope)" in entry
assert "$0.backupButtonTapped()" in formats and "$0.exportMarkdownButtonTapped()" in formats
assert "$0.exportButtonTapped()" in formats and "$0.showImportExportChoices(scope: scope)" in formats
assert "style: .cancel" in formats
assert "scope == .current" in gate
for field in ("currentUser?.id", "currentAuthEpoch", "currentSessionGeneration"):
    assert field in source
for flag in ("isExporting", "isMarkdownExporting", "isBackingUp", "isDiaryImporting"):
    assert f"!{flag}" in gate
assert "menuView.window != nil" in gate and "applicationState == .active" in gate
assert "current.presentedViewController == nil" in gate
assert "!current.isBeingDismissed" in gate and "!current.isMovingFromParent" in gate
assert "[weak self]" in handler and handler.index("self.canPresentTransferMenu(scope)") < handler.index("operation(self)")
assert "canPresentTransferMenu(.current)" in picker and "importDiaryButtonTapped()" in picker
assert "guard !resolved" in confirm_tap and confirm_tap.index("dismiss(animated:") < confirm_tap.index("action.handler?()")
assert "onDismissWithoutAction" not in entry and "onDismissWithoutAction" not in formats
assert 'titleKey: "settings.import_export.export"' in index and "#selector(openExportFormats)" in index
assert 'titleKey: "settings.import.title"' in index and "#selector(openImportPickerFromSearch)" in index
for format_key in ("settings.backup.title", "settings.markdown_export.title", "pdf.r62.title", "settings.json_export.title"):
    assert f'titleKey: "{format_key}"' not in index
    assert f'"{format_key}"' in index
for terminal in ("backupButtonTapped", "exportMarkdownButtonTapped", "exportButtonTapped"):
    assert f"#selector({terminal})" not in index

# These remain the existing export/verification/import code paths, never the menu.
assert "BearyAppLockSettings.evaluate" in export
assert "presentMarkdownPhotoChoice" in export
assert "beginJSONExport()" in export
assert "BearyDiaryImportCoordinator.startFromSettings(self)" in imp
assert "UIDocumentPickerViewController(forOpeningContentTypes:" in imp
assert "guard active == nil else { return }" in imp
assert catalog["settings.import_export.export"]["localizations"]["zh-Hans"]["stringUnit"]["value"] == "导出"
assert catalog["settings.import_export.export"]["localizations"]["en"]["stringUnit"]["value"] == "Export"
for key in titles(entry) + titles(formats) + ["settings.import.subtitle", "settings.markdown_export.scope_note"]:
    assert key in catalog

# Pure model of the new presentation guards + inherited dismiss-then-action contract.
class Menu:
    def __init__(self):
        self.identity = (None, 0, 0)
        self.active = True
        self.visible = True
        self.host_free = True
        self.busy = set()
        self.stage = None
        self.pin = None
        self.started = []

    def can(self, pin):
        return pin == self.identity and self.active and self.visible and self.host_free and not self.busy and self.stage is None

    def open(self, stage):
        pin = self.identity
        if self.can(pin):
            self.stage, self.pin = stage, pin

    def select(self, choice):
        if self.stage is None:
            return
        stage, pin = self.stage, self.pin
        self.stage = None  # old sheet dismissed, resolved consumes exactly once
        if not self.can(pin):
            return
        if stage == "entry" and choice == "export":
            self.stage, self.pin = "formats", pin
        elif stage == "formats" and choice == "back":
            self.stage, self.pin = "entry", pin
        elif (stage, choice) == ("entry", "import") or stage == "formats" and choice in {"backup", "markdown", "pdf", "json"}:
            self.started.append(choice)
            self.busy.add(choice)

    def close(self):
        self.stage = None

class TestMenu(unittest.TestCase):
    def test_two_levels_back_close_and_direct_format_search(self):
        menu = Menu()
        menu.open("entry"); menu.select("export")
        self.assertEqual(menu.stage, "formats")
        menu.select("back")
        self.assertEqual(menu.stage, "entry")
        menu.close()
        self.assertEqual(menu.started, [])
        menu.open("formats")  # searching Markdown/JSON/backup lands here, does not export
        self.assertEqual(menu.started, [])
        menu.select("markdown")
        self.assertEqual(menu.started, ["markdown"])

    def test_three_formats_and_import_dispatch_once(self):
        for choice in ("backup", "markdown", "pdf", "json", "import"):
            menu = Menu()
            menu.open("entry")
            if choice != "import": menu.select("export")
            menu.select(choice); menu.select(choice); menu.open("entry")
            self.assertEqual(menu.started, [choice])
            self.assertIsNone(menu.stage)

    def test_old_sheet_intent_rejected_on_account_or_same_account_epoch_or_generation(self):
        for live in ((2, 3, 4), (1, 3, 4), (1, 2, 5)):
            menu = Menu()
            menu.identity = (1, 2, 4)
            menu.open("entry"); menu.select("export")
            menu.identity = live
            menu.select("json")
            self.assertEqual(menu.started, [])
            self.assertIsNone(menu.stage)

    def test_departure_inactive_other_modal_and_busy(self):
        for field in ("active", "visible", "host_free"):
            menu = Menu()
            menu.open("entry")
            setattr(menu, field, False)
            menu.select("export")
            self.assertIsNone(menu.stage)
            self.assertEqual(menu.started, [])
        for busy in ("backup", "markdown", "json", "import"):
            menu = Menu(); menu.busy.add(busy)
            menu.open("entry"); menu.open("formats")
            self.assertIsNone(menu.stage)
            self.assertEqual(menu.started, [])

if __name__ == "__main__":
    unittest.main()
