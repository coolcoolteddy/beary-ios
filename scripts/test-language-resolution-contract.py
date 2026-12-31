#!/usr/bin/env python3
"""App/widget share explicit catalog selection; no user data or system settings."""

from pathlib import Path
import json
import re

root = Path(__file__).resolve().parents[1]
ios = root / "ios/App"
app = ios / "App"
widget = (ios / "BearyWidget/BearyWidget.swift").read_text()
resolver = (app / "BearyLanguageResolver.swift").read_text()
settings = (app / "BearySettingsPreferences.swift").read_text()
native = (app / "BearyNativeText.swift").read_text()
snapshot = (app / "BearySnapshot.swift").read_text()
project = (ios / "App.xcodeproj/project.pbxproj").read_text()

assert resolver.count("enum BearyLanguageResolver") == 1
assert "enum BearyLanguageResolver" not in snapshot
assert 'preferredLanguages.first ?? "en"' in resolver
assert 'languageCode == "zh" ? "zh-Hans" : "en"' in resolver
assert 'modeRawValue == "zh-Hans" ? "CN" : (regionCode ?? "US")' in resolver
assert 'private static let key = BearyLanguageResolver.defaultsKey' in settings
assert (
    "static func setMode(_ newMode: Mode) -> Bool { "
    "setMode(newMode, phone: .standard, "
    "widget: UserDefaults(suiteName: BearyLanguageResolver.appGroupID), "
    "reload: { WidgetCenter.shared.reloadAllTimelines() }, didChange:"
) in " ".join(settings.split())
assert (
    "if let widget, widget.string(forKey: key) != requested.rawValue { "
    "widget.set(requested.rawValue, forKey: key) "
    "if widget.string(forKey: key) == requested.rawValue { reload() } }"
) in " ".join(resolver.split())
assert 'BearyLanguageResolver.selection(defaults: UserDefaults(suiteName: BearyLanguageResolver.appGroupID))' in widget
assert 'BearyLanguageResolver.mainCatalogs.localizedString(' in settings and 'BearyLanguageResolver.mainCatalogs.localizedString(' in widget
assert 'selection: BearyLanguageResolver.currentSelection' in settings
assert 'selection: BearyWidgetLanguage.selection' in widget
assert 'forcedBundle' not in settings and 'forcedBundle' not in widget
assert 'BearyLanguageResolver.currentSelection.locale' in native
assert 'let selection = BearyLanguageResolver.currentSelection' in snapshot
assert 'formatter.locale = selection.locale' in snapshot
assert 'formatter.locale = BearyWidgetLanguage.selection.locale' in widget
assert 'selection.isChinese ? lookup(chinese) : (lookup(english) ?? lookup(chinese))' in resolver
assert 'base = bundle("Base")' in resolver and 'localized ?? lookup(base)' in resolver
assert 'if let value, !value.isEmpty { return value }' in resolver and "return key" in resolver
for override in (settings.split("final class BearyLanguageBundle:", 1)[1].split("///", 1)[0],
                 widget.split("final class BearyWidgetLanguageBundle:", 1)[1].split("@main", 1)[0]):
    assert 'forKey: key, value: value, table: tableName, selection:' in override
    assert "super.localizedString(" not in override
assert '-> String {' in resolver.split("func localizedString(forKey", 1)[1]
assert 'value == Self.missing ? nil : value' in resolver
assert 'Bundle(url: url)' in resolver
assert 'developmentRegion = en;' in project
# Every catalog-facing target compiles the same source; no duplicate resolver.
refs = re.findall(r"([A-F0-9]{24}) /\* BearyLanguageResolver.swift in Sources \*/ = \{isa = PBXBuildFile;", project)
assert len(refs) == 3 and len(set(refs)) == 3
for old in ("8D076783692943B4C147766E", "12E9D695520A4F23B4C205E9", "8CCE204C7F7743212BFB833A"):
    match = re.search(r"([A-F0-9]{24}) /\* BearyLanguageResolver.swift in Sources \*/,\n\s*" + old, project)
    assert match and match.group(1) in refs
catalog = json.loads((app / "Localizable.xcstrings").read_text())
languages = {language for value in catalog["strings"].values()
             for language in value.get("localizations", {})}
# Six legacy account deletion keys still have extra locales. We deliberately
# leave every translation intact; explicit selection only exposes supported
# app language catalogs and checks the normal en/Hans values are complete.
assert {"en", "zh-Hans"} <= languages
assert all({"en", "zh-Hans"} <= set(value.get("localizations", {}))
           for value in catalog["strings"].values())
# B001: language selection (manual or remote) is not a document close.
scene = (app / "SceneDelegate.swift").read_text(encoding="utf-8")
chrome = (app / "BearyChromeEntry.swift").read_text(encoding="utf-8")
composer = (app / "BearyComposerViewController.swift").read_text(encoding="utf-8")
observer = scene.split("observeSceneNotification(BearyAppLanguage.didChangeNotification", 1)[1].split("//", 1)[0]
assert "owner.languageRefreshPending = true" in observer and "owner.applyPendingLanguageRefresh()" in observer
assert "flushDraftBeforeLanguageChange" not in observer and "rootViewController =" not in observer
apply = scene.split("private func applyPendingLanguageRefresh()", 1)[1].split("func sceneDidDisconnect", 1)[0]
for guard in ("isCurrentSceneObservation(sceneObservationGeneration)", "observedScene?.activationState == .foregroundActive",
              "chrome.splitComposerVC == nil", "chrome.presentedComposer() == nil", "languageRefreshPending = false"):
    assert apply.index(guard) < apply.index("window.rootViewController = BearyChromeViewController()")
assert "var current: UIViewController? = self" in chrome.split("func presentedComposer()", 1)[1].split("return nil", 1)[0]
assert "composerClosedForLanguageRefresh()" in chrome.split("func closeSplitComposer()", 1)[1].split("///", 1)[0]
assert "SceneDelegate.composerClosedForLanguageRefresh()" in composer.split("func performDismiss", 1)[1].split("///", 1)[0]
assert "SceneDelegate.composerClosedForLanguageRefresh()" in composer.split("override func viewDidDisappear", 1)[1].split("///", 1)[0]
assert "applyPendingLanguageRefresh()" in scene.split("func sceneDidBecomeActive", 1)[1].split("if let window", 1)[0]

# Deterministic model of the observed root guard. A failed save or a covered
# editor leaves its presence intact; a language notification cannot close it.
for path in ("modal", "split", "parked", "covered"):
    for outcome in ("failure", "saved", "published", "explicit-discard"):
        editor, active, pending, current, replacements = True, True, False, True, 0
        def apply():
            return bool(pending and current and active and not editor)
        pending = True                         # manual or remote change
        assert not apply(), (path, outcome)
        pending = True                         # coalesce repeated change
        assert not apply()
        active = False                         # background notifications
        assert not apply()
        active = True
        assert not apply()
        if outcome == "failure":
            assert editor and pending and not apply()
        else:
            editor = False                    # normal successful/explicit exit
            assert apply()
            pending = False; replacements += 1
            assert not apply() and replacements == 1
        current = False                       # old scene callback never applies
        assert not apply()
print("B001 deferred language refresh source/model: 16 sequences passed")

# A presenter-owned dismissal bypasses the editor's override. Only the
# UIKit dismissal completion guarantees the presented chain has detached.
publish = (app / "BearyComposerPublish.swift").read_text(encoding="utf-8")
direct = publish.split("if let presenter = self.presentingViewController {", 1)[1].split("} else {", 1)[0]
assert re.search(r"presenter\.dismiss\(animated: BearyMotion\.animated\(true\)\)\s*\{\s*SceneDelegate\.composerClosedForLanguageRefresh\(\)", direct)
for next_editor in (False, True):
    pending, active, presented, replacements = True, True, True, 0
    def retry():
        return int(pending and active and not presented)
    assert retry() == 0       # early viewDidDisappear may not have detached
    presented = next_editor   # actual dismissal completion, or newer editor
    replacements += retry()
    assert replacements == (0 if next_editor else 1)
print("B001 presenter completion source/model: 2 sequences passed")

print("language resolution contract passed")
