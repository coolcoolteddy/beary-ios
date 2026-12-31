"""Offline source contracts. Never calls the network, StoreKit or Keychain."""
from pathlib import Path
import json
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
def source(name):
    return (APP / (name + ".swift")).read_text(encoding="utf-8")

SHEET = source("BearyMCPSettingsViewController")
DEVICE = source("BearyMCPDeviceConnection")

class DeviceSettings(unittest.TestCase):
    def test_open_from_settings(self):
        layout = source("BearySettingsViewControllerLayout")
        self.assertIn("#selector(openMCPSettingsPage)", layout)
        opener = layout.split("func openMCPSettingsPage()", 1)[1].split("\n    }")[0]
        self.assertIn("BearySystemSheet.present(BearyMCPSettingsViewController()", opener)
        self.assertNotIn("currentUser", opener)
        self.assertNotIn("mcpRowWrapper", source("BearySettingsViewControllerAccount"))
        self.assertLess(SHEET.index("if deviceMode { render(); return }"), SHEET.index("refreshKeys()"))
        self.assertIn("if deviceMode { renderDevice(); return }", SHEET)
        self.assertIn("BearyAPI.shared.mcpKeyList", SHEET)
        self.assertIn("BearyIllustration.mcpFirstConnection", SHEET)

    def test_explicit_actions(self):
        self.assertIn("private var deviceWrite = false", SHEET)
        self.assertIn('UIAlertAction(title: deviceText("authorize")', SHEET)
        self.assertEqual(SHEET.count("device.pair("), 1)
        self.assertIn("confirmDevice(allowBeta: false)", SHEET)
        self.assertIn("confirmDevice(allowBeta: true)", SHEET)
        self.assertIn("func deviceRestore()", SHEET)
        self.assertEqual(DEVICE.count("AppStore.sync()"), 1)
        self.assertNotIn(".purchase(", DEVICE)
        self.assertIn("BearyPlusGate.presentPlusPage", SHEET)
        self.assertIn("StoreKit.Transaction.currentEntitlements", DEVICE)
        self.assertIn("case .verified(let tx)", DEVICE)
        self.assertIn("tx.revocationDate == nil", DEVICE)
        self.assertIn("!tx.isUpgraded", DEVICE)
        self.assertIn("if allowBeta {", DEVICE)
        self.assertIn("try await AppTransaction.shared", DEVICE)

    def test_secret_boundaries(self):
        self.assertIn('generate("bd1_")', DEVICE)
        self.assertIn('generate("bk1_")', DEVICE)
        self.assertIn("SecRandomCopyBytes(kSecRandomDefault, 32", DEVICE)
        self.assertIn("kSecAttrAccessibleWhenUnlockedThisDeviceOnly", DEVICE)
        self.assertIn("MCPDeviceVault.insert(management)", DEVICE)
        self.assertNotIn("MCPDeviceVault.insert(client)", DEVICE)
        self.assertIn('"keyHash": MCPDeviceVault.digest(client)', DEVICE)
        self.assertNotIn("print(", DEVICE)
        self.assertIn("config.httpCookieStorage = nil", DEVICE)
        self.assertIn("completionHandler(nil)", DEVICE)
        self.assertIn("BearyClipboard.copySecretExpiring(freshKey)", SHEET)
        self.assertIn("UIScreen.capturedDidChangeNotification", SHEET)
        self.assertIn("UIApplication.willResignActiveNotification", SHEET)
        create = DEVICE.split("private func create(", 1)[1].split("private func deadline", 1)[0]
        self.assertLess(create.index("send(.status"), create.index("reveal(client)"))

    def test_retirement_and_dispatch(self):
        for gate in ["capturePrivateRead", "permit?.isCurrent", "generation == run",
                     "isConfirmedLocalGuest", "didBeginNotification", "privateReadsRetired",
                     "StoreKit.Transaction.updates", "end > Date()", "activeOwner == BearyBookmarkStore.currentOwner()"]:
            self.assertIn(gate, DEVICE)
        revoke = DEVICE.split("func revoke()", 1)[1].split("func resume(", 1)[0]
        self.assertLess(revoke.index("invalidate()"), revoke.index("send(.revoke"))
        self.assertLess(revoke.index("send(.revoke"), revoke.index("MCPDeviceVault.remove()"))
        self.assertNotIn("membership(", revoke)
        self.assertIn('type == "create_diary_entry" && permission == "write"', DEVICE)
        self.assertIn("BearyMCPDeviceCommands.execute(", DEVICE)
        self.assertIn("MCPDeviceTransport.shared.start(.result", DEVICE)

    def test_rolling_server_expiry(self):
        poll = DEVICE.split("private func poll(", 1)[1].split("private func execute(", 1)[0]
        self.assertLess(poll.index("limit.timeIntervalSinceNow <= 60"), poll.index("send(.claim"))
        self.assertIn("limit = try await refresh(", poll)
        self.assertIn("let end = min(leaseExpiry, refreshed)", poll)
        refresh = DEVICE.split("private func refresh(", 1)[1].split("private func fail(", 1)[0]
        self.assertIn("matches(proof, token: token)", refresh)
        self.assertIn("membership(allowBeta: useBeta)", refresh)
        self.assertIn("send(.status, token)", refresh)
        self.assertGreaterEqual(refresh.count("previous > Date()"), 3)
        self.assertGreaterEqual(refresh.count("try check(run)"), 3)
        self.assertLess(refresh.index("send(.status"), refresh.index("try installExpiry("))
        self.assertIn("min(try deadline(reply), proof.expires)", DEVICE)
        install = DEVICE.split("private func installExpiry(", 1)[1].split("private func refresh(", 1)[0]
        self.assertLess(install.index("expiration?.cancel()"), install.index("expiresAt = end"))
        self.assertIn("generation == run && !Task.isCancelled", install)
        self.assertIn("if remaining <= 0 { fail(Failure.denied, run); return }", install)

    def test_registration_and_languages(self):
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        for name in ["BearyMCPDeviceCommands", "BearyMCPDeviceConnection"]:
            self.assertEqual(project.count(name + ".swift in Sources"), 2)
        catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        self.assertIn(r'NSLocalizedString("settings.mcp_device.\(id)", comment: "")', SHEET)
        names = set("""again authorize beta cancelled checking denied device failed found idle
            membership once online pair pairing paused plus read read_confirm restore restoring
            resume retired revoke revoked revoking storage unknown until verify verify_beta
            write write_confirm""".split())
        prefix = "settings.mcp_device."
        self.assertEqual({key[len(prefix):] for key in catalog if key.startswith(prefix)}, names)
        for key in names:
            item = catalog["settings.mcp_device." + key]["localizations"]
            for language in ("en", "zh-Hans"):
                self.assertTrue(item[language]["stringUnit"]["value"].strip())

if __name__ == "__main__":
    unittest.main()
