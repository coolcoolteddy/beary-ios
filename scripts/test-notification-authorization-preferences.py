#!/usr/bin/env python3
"""Authorization/preference source contracts; no real notifications or settings."""
import itertools
import pathlib
import re
import unittest

APP = pathlib.Path(__file__).resolve().parents[1] / "ios/App/App"
N = (APP / "BearyLocalNotifications.swift").read_text()
S = (APP / "BearySettingsSync.swift").read_text()
G = (APP / "BearySettingsViewControllerGeneral.swift").read_text()
U = (APP / "BearySettingsSubpages2.swift").read_text()

def defaults_from_source():
    body = N.split("var defaultEnabled: Bool", 1)[1].split("var title: String", 1)[0]
    defaults = {}
    for kinds, value in re.findall(r"case ([.\w, ]+): return (true|false)", body):
        for kind in kinds.split(","):
            defaults[kind.strip().lstrip(".")] = value == "true"
    return defaults

class AuthorizationPreferences(unittest.TestCase):
    def test_current_product_defaults_only_one_authority(self):
        self.assertEqual(defaults_from_source(),
                         {"dailyReminder": True, "pastDay": False, "trashExpiry": True})
        body = N.split("func isEnabled(_ kind:", 1)[1].split("func setEnabled", 1)[0]
        self.assertIn("object(forKey: kind.defaultsKey) == nil", body)
        self.assertIn("return kind.defaultEnabled", body)
        self.assertIn("return UserDefaults.standard.bool(forKey: kind.defaultsKey)", body)
        self.assertNotIn("defaultEntries()", S)
        settings = S.split("private static func bucketValues(", 1)[1].split("return values", 1)[0]
        for kind in defaults_from_source():
            self.assertIn("BearyLocalNotifications.shared.isEnabled(." + kind + ")", settings)
        self.assertIn("setEnabled(kind.defaultEnabled, for: kind)", G)

    def test_permission_and_first_entry_card_never_write_kind_preferences(self):
        permission = N.split("func requestAuthorizationIfNeeded(", 1)[1].split("func fetchAuthorizationStatus", 1)[0]
        refresh = N.split("func refreshAll(force:", 1)[1].split("private var didPurgeLegacyPastSelf", 1)[0]
        for part in (permission, refresh):
            self.assertNotIn("setEnabled(", part)
            self.assertNotIn("noteLocalChange", part)
            self.assertNotIn("kind.defaultsKey", part)
        self.assertNotIn("runLegacyDefaultMigrationIfNeeded", N)
        self.assertNotIn("legacyDefaultMigrated", N)
        self.assertIn("requestAuthorizationIfNeeded", permission)
        self.assertIn("Self.isAuthorized(settings)", refresh)
        self.assertIn("Kind.allCases.map { ($0, self.isEnabled($0)) }", refresh)

    def test_user_choice_and_old_pause_are_still_explicit(self):
        self.assertIn("UserDefaults.standard.set(enabled, forKey: kind.defaultsKey)", N)
        self.assertIn("noteLocalChange(key: kind.defaultsKey)", N)
        self.assertIn("setEnabled(sender.isOn, for: kind)", U)
        setter = N.split("func setEnabled(_ enabled:", 1)[1].split("private static let dailyReminderPausedKey", 1)[0]
        self.assertLess(setter.index("preferenceLock.lock()"), setter.index("removeObject(forKey: Self.dailyReminderPausedKey)"))
        self.assertLess(setter.index("removeObject(forKey: Self.dailyReminderPausedKey)"), setter.index("set(enabled, forKey: kind.defaultsKey)"))
        self.assertLess(setter.index("set(enabled, forKey: kind.defaultsKey)"), setter.index("preferenceLock.unlock()"))
        self.assertLess(setter.index("preferenceLock.unlock()"), setter.index("refreshAll(force: true)"))
        getter = N.split("func isEnabled(_ kind:", 1)[1].split("func setEnabled", 1)[0]
        self.assertIn("preferenceLock.lock()", getter)
        self.assertIn("defer { preferenceLock.unlock() }", getter)
        pause = N.split("func migratePausedDailyReminderIfNeeded()", 1)[1].split("// MARK: - 权限", 1)[0]
        self.assertIn("guard UserDefaults.standard.bool(forKey: Self.dailyReminderPausedKey)", pause)
        self.assertIn("set(false, forKey: Kind.dailyReminder.defaultsKey)", pause)

    def test_unset_and_explicit_choice_matrix(self):
        # The production projection is an explicit stored value or the
        # source-derived default. Authorization only gates scheduling.
        defaults = defaults_from_source()
        for authorization, first_card, stored in itertools.product(
                ("denied", "notDetermined", "authorized", "provisional"),
                ("notShown", "confirmed", "dismissedTwice"),
                itertools.product((None, False, True), repeat=3)):
            choices = dict(zip(defaults, stored))
            projection = {kind: default if choices[kind] is None else choices[kind]
                          for kind, default in defaults.items()}
            desired = projection if authorization in ("authorized", "provisional") else {}
            self.assertEqual(projection["pastDay"], False if choices["pastDay"] is None else choices["pastDay"])
            if authorization in ("denied", "notDetermined"):
                self.assertEqual(desired, {})
            self.assertIn("enabled[.pastDay] == true", N)
            self.assertIn("enabled[.dailyReminder] == true", N)
            self.assertIn("enabled[.trashExpiry] == true", N)
        self.assertIn("let disabledKinds = Kind.allCases.filter { enabled[$0] != true }", N)

if __name__ == "__main__":
    unittest.main()
