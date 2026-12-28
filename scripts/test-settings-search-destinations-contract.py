#!/usr/bin/env python3
"""Current settings destination availability and existing row routing; no real account or system action."""
from pathlib import Path
import re
root=Path(__file__).resolve().parents[1]/"ios/App/App"
layout=(root/"BearySettingsViewControllerLayout.swift").read_text()
feedback=(root/"BearySettingsViewControllerFeedback.swift").read_text()
account=(root/"BearySettingsViewControllerAccount.swift").read_text()
settings=(root/"BearySettingsViewController.swift").read_text()
general=(root/"BearySettingsViewControllerGeneral.swift").read_text()
sync=(root/"BearySyncSettingsViewController.swift").read_text()
diag=(root/"BearyDiagnosticsViewController.swift").read_text()
subpages=(root/"BearySettingsSubpages.swift").read_text()
subpages2=(root/"BearySettingsSubpages2.swift").read_text()
index=layout.split("private var settingsSearchEntries",1)[1].split("func refreshSettingsSearchAvailability",1)[0]
rows={re.search(r'titleKey: "([^"]+)"',line).group(1):line for line in index.splitlines() if ".init(titleKey:" in line}
assert "settings.sync_prefs.log_title" not in rows
assert "#selector(openSyncSettingsPage)" in rows["settings.sync_prefs.wifi_only"]
assert 'title: NSLocalizedString("settings.sync_prefs.wifi_only"' in sync
assert "#selector(openDiagnosticsPage)" in rows["settings.diagnostics.record_title"]
assert 'title: NSLocalizedString("settings.diagnostics.record_title"' in diag
assert "scrollTarget: shareBearyRowWrapper, revealHelpMore: true" in rows["settings.share_beary.title"]
assert "action: nil" in rows["settings.share_beary.title"]
assert "shareBearyRowWrapper = moreDisclosure.bodyWrappers[shareIndex]" in feedback
assert "moreRows.firstIndex(where: { $0 === shareRow })" in feedback
assert "availability: .alternateIcons" in rows["settings.app_icon.title"]
assert "if UIApplication.shared.supportsAlternateIcons" in general
assert 'UIApplication.shared.supportsAlternateIcons ? ["settings.app_icon.title"] : []' in rows["settings.restore_defaults.title"]
for name in ("settings.security.mcp_title","settings.privacy.transcript_title","settings.devices.title","settings.security.passkey_title","editprofile.title","settings.account.delete_account"):
    assert re.search(r"scrollTarget: (?:nil|accountSecurityWrap), availability: \.account\),$", rows[name])
    assert not re.search(r"#selector\([^)]*,\s*availability:", rows[name])
assert "case .account: return SessionManager.shared.currentUser?.id != nil" in index
assert "case .alternateIcons: return UIApplication.shared.supportsAlternateIcons" in index
assert "case .appLockEnabled: return BearyAppLockSettings.isEnabled" in index
assert "availability: .appLockEnabled" in rows["settings.applock.grace_title"]
assert "if BearyAppLockSettings.isEnabled {" in subpages2
for name,source,action in [("settings.import_export.export",layout,"openExportFormats"),("settings.privacy.spotlight_title",subpages2,"openPrivacySettingsPage"),("settings.editor.first_line_indent",subpages,"openEditorSettingsPage"),("settings.editor.smart_calc",subpages,"openEditorSettingsPage")]:
    assert f'NSLocalizedString("{name}"' in source and f"#selector({action})" in rows[name]
for old_format in ("settings.backup.title","settings.markdown_export.title","settings.json_export.title"):
    assert old_format not in rows and f'"{old_format}"' in rows["settings.import_export.export"]
assert "#selector(openImportPickerFromSearch)" in rows["settings.import.title"]
assert "if let accountId = SessionManager.shared.currentUser?.id" in subpages2
assert "isLoggedIn ? [deviceRow, lockRow] : [lockRow]" in subpages2
assert "guard isLoggedIn else { return }" in subpages2
assert "setSettingsWrapHidden(mcpRowWrapper, !hasLiveAccount)" in account
assert "setSettingsWrapHidden(deleteAccountRowWrapper, !hasLiveAccount)" in account
assert "refreshSettingsSearchAvailability()" in account and "refreshSettingsSearchAvailability()" in settings
select=layout.split("private func selectSettingsSearchEntry",1)[1].split("private func scrollToSettingsGroup",1)[0]
assert "settingsSearchEntries.first(where: { $0.titleKey == titleKey })" in select
assert select.index("guard settingsSearchAccountId == SessionManager.shared.currentUser?.id,") < select.index("guard let entry")
assert "settingsSearchAuthEpoch == SessionManager.shared.currentAuthEpoch else {" in select
assert "let user = SessionManager.shared.currentUser\n" in account and "meUser" not in account
assert "let hasLiveAccount = user?.id != nil" in account
assert "setSettingsWrapHidden(accountActionWrap, !hasLiveAccount)" in account
assert "if hasLiveAccount, let handle = user?.handle" in account
assert "BearyAccountVault.maskedEmail(email)" in account
assert "content.accessibilityElementsHidden = true" in account
assert "let value = [text.name, text.email]" in account
assert "accessibilityLabel: edit, accessibilityValue: value" in account
assert "guard SessionManager.shared.currentUser?.id != nil else { return }" in layout.split("func openMCPSettingsPage",1)[1].split("@objc func",1)[0]
assert select.index("setDisclosureExpanded(disclosure, true, animated: false)") < select.index("scrollToSettingsGroup(target)")
assert "shareBearyTapped" not in select
assert "selectSettingsSearchEntry(titleKey: settingsSearchMatchedTitleKeys[sender.tag])" in layout
assert "sender.isDescendant(of: settingsSearchResultsStack)" in layout
assert "selectSettingsSearchEntry(titleKey: titleKey)" in layout
recent=layout.split("func refreshSettingsSearchRecent()",1)[1]
assert "settingsSearchRecentButton = nil" in recent
assert "#selector(settingsSearchRecentTapped(_:))" in recent
assert "settingsSearchRecentButton = button" in recent
assert "sender === settingsSearchRecentButton" in recent
assert "sender.isDescendant(of: settingsSearchRecentStack)" in recent
assert "guard !settingsSearchRecentStack.isHidden," in recent
search=layout.split("func settingsSearchChanged()",1)[1].split("func settingsSearchResultTapped",1)[0]
assert "settingsSearchRecentStack.isHidden = true\n        settingsSearchRecentTitleKey = nil\n        settingsSearchRecentButton = nil" in search
# Synthetic guest/login/device capability: current index is the authority, not a captured prior row.
account_rows={k for k,line in rows.items() if re.search(r"scrollTarget: (?:nil|accountSecurityWrap), availability: \.account\),$",line)}
icon_rows={k for k,line in rows.items() if "availability: .alternateIcons" in line}
lock_rows={k for k,line in rows.items() if "availability: .appLockEnabled" in line}
def available(logged_in,icons,lock=True):
    out=set(rows)
    if not logged_in: out-=account_rows
    if not icons: out-=icon_rows
    if not lock: out-=lock_rows
    return out
assert len(available(True,True)-available(False,True))==6
assert available(True,True)-available(True,False)=={"settings.app_icon.title"}
assert available(True,True)-available(True,True,False)=={"settings.applock.grace_title"}
assert "settings.security.mcp_title" not in available(False,False)
assert "settings.share_beary.title" in available(False,False)
# Delayed identity notification and same-account reauthentication cannot use a previous result.
def can_select(snapshot, live, key):
    return snapshot == live and key in available(live[0] is not None, True)
assert not can_select((1,10),(2,11),"settings.devices.title")
assert not can_select((1,10),(1,11),"settings.security.mcp_title")
assert not can_select((1,10),(None,11),"settings.security.mcp_title")
assert can_select((2,11),(2,11),"settings.devices.title")
# Row instance must match, even across reconstruction with a new current key.
def can_select_recent(sender, current, hidden, descendant, title):
    return not hidden and sender is current and descendant and title is not None
old_button,new_button=object(),object()
assert not can_select_recent(old_button,new_button,False,True,"new.key")
assert not can_select_recent(new_button,new_button,True,True,"new.key")
assert not can_select_recent(new_button,new_button,False,False,"new.key")
assert not can_select_recent(new_button,None,False,True,None)
assert can_select_recent(new_button,new_button,False,True,"new.key")
print("settings search current destination contract passed")
