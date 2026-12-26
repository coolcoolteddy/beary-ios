#!/usr/bin/env python3
"""Synthetic timing model plus source and catalog checks. No CloudKit or user data."""
import json
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
page = (APP / "BearySyncSettingsViewController.swift").read_text(encoding="utf-8")
cloud = (APP / "BearyCloudKitSync.swift").read_text(encoding="utf-8")
probe = cloud.split("static func probeAccountAvailability", 1)[1].split("// MARK:", 1)[0]
projection = page.split("private var iCloudFootnoteKey:", 1)[1].split("@objc private func syncStateChanged", 1)[0]
catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]


def key(kind):
    return f"settings.sync.icloud_{kind}_footnote"


class Page:
    """A synthetic callback captures one request and its identity at issue time."""
    enabled = online = True
    lan = False
    owner, session, auth, cloud, token = 1, 2, 3, 4, "A"

    def refresh(self):
        request = self.current = object()
        scope = (self.owner, self.session, self.auth, self.cloud, self.token)
        self.shown = None if self.enabled else "off"
        if self.enabled and not self.online:
            self.shown = "network"
        if self.enabled and self.online and self.token is None:
            self.shown = "unknown"

        def finish(status, error=None):
            if (request is not self.current or not self.enabled or not self.online
                    or scope != (self.owner, self.session, self.auth, self.cloud, self.token)):
                return
            self.current = None
            case = error or status
            match = re.search(r"case [^:\n]*\." + case + r"\b[^:\n]*: return (.*)", projection)
            value = match[1] if match else '"' + key("unknown") + '"'
            self.shown = None if value == "nil" else value.strip('"')[len("settings.sync.icloud_"):-len("_footnote")]
        return finish


class CloudFootnote(unittest.TestCase):
    def test_status_and_error_for_both_lan_preferences(self):
        for lan in (True, False):
            p = Page()
            p.lan = lan
            for status, expected in [("available", None), ("noAccount", "no_account"),
                                     ("restricted", "restricted"), ("temporarilyUnavailable", "unavailable"),
                                     ("couldNotDetermine", "unknown"), ("future", "unknown")]:
                finish = p.refresh()
                self.assertIsNone(p.shown)
                finish(status)
                self.assertEqual(p.shown, expected)
            for error, expected in [("networkFailure", "network"), ("networkUnavailable", "network"),
                                    ("accountTemporarilyUnavailable", "unavailable"),
                                    ("permissionFailure", "restricted"), ("operationCancelled", "unknown"),
                                    ("other", "unknown")]:
                p.refresh()("noAccount", error)
                self.assertEqual(p.shown, expected)
            old = p.refresh()
            p.enabled = False
            p.refresh()
            old("restricted")
            self.assertEqual((p.shown, p.lan), ("off", lan))
            p.enabled = True
            p.token = None
            p.refresh()
            self.assertEqual(p.shown, "unknown")

    def test_identity_changes_including_same_owner_relogin(self):
        for field, new in [("owner", 9), ("session", 5), ("auth", 6), ("cloud", 7), ("token", "B")]:
            p = Page()
            old = p.refresh()
            setattr(p, field, new)
            old("noAccount")
            self.assertIsNone(p.shown, field)

    def test_reuse_cancel_duplicate_and_offline(self):
        p = Page()
        old = p.refresh()
        p.current = None
        old("restricted")
        self.assertIsNone(p.shown)
        late = p.refresh()
        latest = p.refresh()
        latest("restricted")
        late("noAccount")
        latest("available")
        self.assertEqual(p.shown, "restricted")
        delayed = p.refresh()
        p.online = False
        p.refresh()
        delayed("noAccount")
        self.assertEqual(p.shown, "network")
        p.online = True
        p.refresh()("available")
        delayed("restricted")
        self.assertIsNone(p.shown)

    def test_wiring(self):
        self.assertLess(probe.index("completion(.couldNotDetermine, nil)"), probe.index("CKContainer("))
        self.assertIn("token.isEqual(FileManager.default.ubiquityIdentityToken)", probe)
        self.assertIn("error == nil ? status : .couldNotDetermine", probe)
        self.assertIn("(error as? CKError)?.code", probe)
        self.assertIn('@unknown default: return "' + key("unknown") + '"', projection)
        for guard in ("self.accountProbe === probe", "probe.status == nil", "probe.isCurrent",
                      "BearyCloudKitSync.isEnabled", "BearyReachability.shared.isOnline"):
            self.assertIn(guard, page.split("BearyCloudKitSync.probeAccountAvailability")[1].split("probe.status = status")[0])
        for check in ("owner == manager.currentUser?.id", "session == manager.currentSessionGeneration",
                      "auth == manager.currentAuthEpoch", "cloud == BearySyncRouter.iCloudEpoch",
                      ".CKAccountChanged", ".NSUbiquityIdentityDidChange", ".bearyReachabilityDidChange",
                      ".bearyUserDidChange", "if let iCloudFootnoteKey {", "lanSection.sectionView"):
            self.assertIn(check, page)
        self.assertIn("accountProbe = nil", page.split("override func viewWillDisappear")[1].split("lanSection.pageWillDisappear")[0])
        self.assertNotIn("LAN", projection)
        self.assertIn("isOn: BearyLANSyncEnabled.isEnabled", (APP / "BearyLANSyncViewController.swift").read_text(encoding="utf-8"))

    def test_bilingual_copy(self):
        for kind in ("off", "unknown", "network", "no_account", "restricted", "unavailable"):
            for lang in ("en", "zh-Hans"):
                unit = catalog[key(kind)]["localizations"][lang]["stringUnit"]
                self.assertEqual(unit["state"], "translated")
                text = unit["value"]
                self.assertIn("iCloud", text)
                self.assertNotRegex(text, r"局域网|LAN|不会同步|暂停同步|nothing will sync|automatically")
                self.assertEqual(bool(re.search(r"登录|sign(?:ed)? in", text, re.I)), kind == "no_account")
                self.assertEqual(bool(re.search(r"关闭|is off", text)), kind == "off")


if __name__ == "__main__":
    unittest.main()
