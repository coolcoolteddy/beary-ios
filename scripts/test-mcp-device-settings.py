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
        self.assertLess(create.index("verifiedStatus("), create.index("reveal(client)"))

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
        self.assertIn("membership(allowBeta: useBeta, matching: token)", refresh)
        self.assertIn("verifiedStatus(token, proof: proof)", refresh)
        self.assertGreaterEqual(refresh.count("previous > Date()"), 3)
        self.assertGreaterEqual(refresh.count("try check(run)"), 3)
        self.assertLess(refresh.index("verifiedStatus("), refresh.index("try installExpiry("))
        self.assertIn("min(try deadline(reply), proof.expires)", DEVICE)
        install = DEVICE.split("private func installExpiry(", 1)[1].split("private func refresh(", 1)[0]
        self.assertLess(install.index("expiration?.cancel()"), install.index("expiresAt = end"))
        self.assertIn("generation == run && !Task.isCancelled", install)
        self.assertIn("if remaining <= 0 { fail(Failure.denied, run); return }", install)

    def test_exact_membership_selection(self):
        member = DEVICE.split("private func membership(", 1)[1].split("private func verifiedStatus(", 1)[0]
        self.assertLess(member.index("if allowBeta"), member.index("currentEntitlements"))
        self.assertNotIn("originalPurchaseDate", DEVICE)
        self.assertIn("if let expectedToken, !matches(proof, token: expectedToken) { continue }", member)
        self.assertIn("previous.expires > proof.expires", member)
        self.assertIn("previous.purchase <= proof.purchase", member)
        self.assertIn("selected.expires > Date()", member)
        self.assertIn('purchase: source + "sub:"', member)
        self.assertIn('purchase: source + "life:"', member)
        self.assertIn("verification.jwsRepresentation", member)
        # Synthetic model, independent of StoreKit and without real identifiers.
        def choose(items, binding=None):
            valid = [(kind, end, ident) for kind, end, ident, active in items
                     if active and end > 0 and (binding is None or ident == binding)]
            return sorted(valid, key=lambda x:(-x[1], x[2]))[0][2] if valid else None
        lifetime = ("life", 99999, "life-a", True)
        sub = ("sub", 30, "sub-b", True)
        for items in ([lifetime, sub], [sub, lifetime]):
            self.assertEqual(choose(items), "life-a")
            self.assertEqual(choose(items, "sub-b"), "sub-b")
            self.assertEqual(choose(items, "life-a"), "life-a")
            self.assertIsNone(choose(items, "other"))
        self.assertIsNone(choose([lifetime, ("sub", 30, "sub-b", False)], "sub-b"))
        self.assertIsNone(choose([lifetime, ("sub", -1, "sub-b", True)], "sub-b"))

    def test_beta_binding_requires_server_confirmation(self):
        status = DEVICE.split("private func verifiedStatus(", 1)[1].split("func restore()", 1)[0]
        self.assertIn('beta ? ["appTransactionJWS": proof.jws] : [:]', status)
        self.assertIn('reply["bindingVerified"]', status)
        self.assertIn('CFGetTypeID(value) == CFBooleanGetTypeID()', status)
        self.assertIn("value.boolValue else { throw Failure.denied }", status)
        self.assertEqual(DEVICE.count("try await verifiedStatus("), 3)
        self.assertIn("matching: reveal == nil ? token : nil", DEVICE)
        self.assertIn('purchase: ""', DEVICE)
        self.assertNotIn("originalPurchaseDate", DEVICE)

    def test_legacy_upgrade_is_revoke_only(self):
        self.assertIn('"beary.mcp.device.installation.v2"', DEVICE)
        self.assertIn('"beary.mcp.device.purchase.v2"', DEVICE)
        self.assertIn('"beary.mcp.device.installation.v1"', DEVICE)
        self.assertIn('"beary.mcp.device.purchase.v1"', DEVICE)
        load = DEVICE.split("private func reload()", 1)[1].split("private func binding(", 1)[0]
        self.assertIn("if !hasLegacy", load)
        self.assertIn("isV2Digest(purchase)", load)
        self.assertIn("needsRebind = scope == nil", load)
        self.assertIn('needsRebind ? "rebind" : "paused"', load)
        self.assertNotIn("defaults.set(", load)
        self.assertIn("var canResume: Bool { scope != nil", DEVICE)
        self.assertIn('device.state == "rebind" ? "rebind"', SHEET)
        revoke = DEVICE.split("func revoke()", 1)[1].split("func resume(", 1)[0]
        self.assertLess(revoke.index("send(.revoke"), revoke.index("removeObject(forKey: retiredMarker)"))
        # Synthesize installation metadata, not real credentials.
        def state(has_key, old, install_match, beta, purchase):
            if not has_key:
                return "idle"
            is_v2 = isinstance(purchase, str) and purchase.startswith("v2:") and len(purchase) == 67 and all(c in "0123456789abcdef" for c in purchase[3:])
            eligible = not old and install_match and (purchase is None if beta else is_v2)
            return "paused" if eligible else "rebind"
        good = "v2:" + "ab" * 32
        self.assertEqual(state(True, True, False, False, "a"*64), "rebind")
        self.assertEqual(state(True, True, True, True, None), "rebind")
        self.assertEqual(state(True, False, False, False, good), "rebind")
        self.assertEqual(state(True, False, True, False, "v2:malformed"), "rebind")
        self.assertEqual(state(True, False, True, False, None), "rebind")
        self.assertEqual(state(True, False, True, True, good), "rebind")
        self.assertEqual(state(True, False, True, False, good), "paused")
        self.assertEqual(state(True, False, True, True, None), "paused")
        self.assertEqual(state(False, True, False, True, None), "idle")

    def test_registration_and_languages(self):
        project = (APP.parent / "App.xcodeproj/project.pbxproj").read_text(encoding="utf-8")
        for name in ["BearyMCPDeviceCommands", "BearyMCPDeviceConnection"]:
            self.assertEqual(project.count(name + ".swift in Sources"), 2)
        catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        self.assertIn(r'NSLocalizedString("settings.mcp_device.\(id)", comment: "")', SHEET)
        names = set("""again authorize beta cancelled checking denied device failed found idle
            membership once online pair pairing paused plus read read_confirm restore restoring
            resume retired rebind revoke revoked revoking storage unknown until verify verify_beta
            write write_confirm""".split())
        prefix = "settings.mcp_device."
        self.assertEqual({key[len(prefix):] for key in catalog if key.startswith(prefix)}, names)
        for key in names:
            item = catalog["settings.mcp_device." + key]["localizations"]
            for language in ("en", "zh-Hans"):
                self.assertTrue(item[language]["stringUnit"]["value"].strip())

if __name__ == "__main__":
    unittest.main()
