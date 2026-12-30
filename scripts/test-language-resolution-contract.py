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
print("language resolution contract passed")
