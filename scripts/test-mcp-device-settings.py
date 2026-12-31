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

    def test_registration_and_languages(self):
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        for name in ["BearyMCPDeviceCommands", "BearyMCPDeviceConnection"]:
            self.assertEqual(project.count(name + ".swift in Sources"), 2)
        catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        for key in ("read", "write", "read_confirm", "write_confirm", "restore", "verify_beta",
                    "denied", "failed", "unknown", "once", "authorize", "revoke", "online"):
            item = catalog["settings.mcp_device." + key]["localizations"]
            for language in ("en", "zh-Hans"):
                self.assertTrue(item[language]["stringUnit"]["value"].strip())

if __name__ == "__main__":
    unittest.main()
