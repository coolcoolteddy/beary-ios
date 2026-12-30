"""Keep the real settings destinations reachable after retiring the search index."""
import re
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(file):
    return (app / (file + ".swift")).read_text(encoding="utf8")

layout = read("BearySettingsViewControllerLayout")
settings = "\n".join(p.read_text(encoding="utf8") for p in app.glob("BearySettingsViewController*.swift"))
chrome = read("BearyChromeLoginGate").split("private func presentSettingsNow", 1)[1].split("func presentSyncSettings", 1)[0]
assert "settingssearch" not in settings.lower()
assert ".pageSheet" in chrome and "[.large()]" in chrome and "vc.view.frame =" not in chrome
assert re.findall(r"contentStack\.addArrangedSubview\((\w+Wrap)\)", layout) == [
    "plusWrap", "storageDataWrap", "personalizeWrap", "accountSecurityWrap",
    "dataFeedbackWrap", "generalNotifyWrap", "accountActionWrap", "versionFooterWrap"]
for route in ["openEditorSettingsPage", "openStorageSettingsPage", "openSyncSettingsPage",
              "openPrivacySettingsPage", "openSecuritySettingsPage", "openMCPSettingsPage",
              "openImportExportPage", "editLocalProfile", "editProfileTapped"]:
    assert "#selector(" + route + ")" in settings and "func " + route + "(" in settings, route
for guard in ["currentSessionGeneration == generation", "currentAuthEpoch == epoch",
              "BearyLocalDisplayName.value == original", "acceptsLocalMutation(ticket)",
              "name.markedTextRange == nil", "revision == token", "keyboardLayoutGuide.topAnchor"]:
    assert guard in settings, guard
assert "current.avatar == expected" in read("BearyProfileAssetsSync")
print("Settings sheet, group order, routes and edit guards OK")

for token in ["grid.bounds.height", "context.maximumDetentValue", "sheet.animateChanges",
              "sheet.invalidateDetents()", "sheet.detents = [.large()]", "updateProfileHeight()"]:
    assert token in settings, token
print("Adaptive identity sheet wiring OK")

header = read("BearySettingsViewControllerActions").split("func refreshIdentity()", 1)[1].split("func beginEditingProfile()", 1)[0]
assert "displayName" not in header and "accountCardText(user:" in header
assert "edit.accessibilityValue = name.text" in header
assert "name.text = local ? BearyLocalDisplayName.value : accountName" in header
account = read("BearySettingsViewControllerAccount")
assert "let text = Self.accountCardText(user: user)" in account
assert "user.settingsDisplayName" in account and "BearyAccountVault.maskedEmail" in account
print("Settings header and accessibility use the same account projection")
