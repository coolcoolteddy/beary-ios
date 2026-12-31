#!/usr/bin/env python3
"""Offline source contracts + independent synthetic model. No SDK/App execution."""
import itertools
import plistlib
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"


def read(name):
    return (APP / name).read_text(encoding="utf-8")


CORE = read("BearyAgeAssurance.swift")
ADAPTER = read("BearyDeclaredAgeAdapter.swift")
SCENE = read("SceneDelegate.swift")
HOST = SCENE.split("// The single main-app connection", 1)[1].split("// =====", 1)[0]
CLEAR = read("BearySettingsViewControllerDelete.swift")
TESTS = read("../BearyCoreTests/BearyAgeAssuranceTests.swift")
PBX = read("../App.xcodeproj/project.pbxproj")
STEPS = ("eligible", "required", "request")


def ordered(case, source, *markers):
    for marker in markers:
        case.assertIn(marker, source)
        source = source.partition(marker)[2]


class Contracts(unittest.TestCase):
    def test_no_activation_or_signing(self):
        self.assertNotIn("BEARY_DAR_", PBX)
        for file in (APP.parent).rglob("*.xcconfig"):
            self.assertNotIn("BEARY_DAR_", file.read_text(encoding="utf-8"))
        for file in APP.parent.rglob("*.entitlements"):
            self.assertNotIn("com.apple.developer.declared-age-range", plistlib.loads(file.read_bytes()))
        settings = [block for block in PBX.split("isa = XCBuildConfiguration;")
                    if "CODE_SIGN_ENTITLEMENTS = App/App.entitlements;" in block]
        self.assertEqual(len(settings), 2)
        for block in settings:
            self.assertIn("IPHONEOS_DEPLOYMENT_TARGET = 17.0;", block)
        guard = "#if os(iOS) && !targetEnvironment(macCatalyst) && canImport(DeclaredAgeRange) && BEARY_DAR_SDK_CHECK"
        self.assertEqual(ADAPTER.count(guard), 2)
        ordered(self, ADAPTER, guard, "import DeclaredAgeRange", "@available(iOS 26.4, *)",
                "enum BearyAgeServiceFactory", guard,
                "#if BEARY_DAR_PROVISIONED && BEARY_DAR_REVIEWED && !DEBUG && !targetEnvironment(simulator)",
                "if #available(iOS 27.3, *) { return BearyDeclaredAgeAdapter() }", "#endif", "#endif", "return nil")
        self.assertEqual(ADAPTER.count("return BearyDeclaredAgeAdapter()"), 1)
        ordered(self, HOST, "static let ageCoordinator", "guard let service = BearyAgeServiceFactory.make() else { return nil }",
                "return BearyAgeCoordinator(service: service, scope: SceneDelegate.ageScope)",
                "guard let coordinator = Self.ageCoordinator else { return }", "observeSceneNotification")

    def test_sources_only_app_and_hostless_core_tests(self):
        phases = re.findall(r"([A-F0-9]{24}) /\* Sources \*/ = \{\s*isa = PBXSourcesBuildPhase;(.*?)\n\t\t\};", PBX, re.S)
        targets = {}
        for ident, body in phases:
            names = re.findall(r"/\* (Beary(?:AgeAssurance(?:Tests)?|DeclaredAgeAdapter)\.swift) in Sources \*/", body)
            if names:
                targets[ident] = sorted(names)
        self.assertEqual(targets, {
            "504EC3001FED79650016851F": ["BearyAgeAssurance.swift", "BearyDeclaredAgeAdapter.swift"],
            "086862ECCB8678A68C4B37AB": ["BearyAgeAssurance.swift", "BearyAgeAssuranceTests.swift"],
        })
        for number in range(1, 8):
            ref = "B27DACA6" + str(number).zfill(16)
            self.assertEqual(PBX.count(ref), (4, 3, 3, 2, 2, 2, 2)[number - 1])
        self.assertNotIn("TEST_HOST =", PBX)
        self.assertNotIn("BUNDLE_LOADER =", PBX)
        self.assertNotIn("import DeclaredAgeRange", CORE + TESTS)
        self.assertNotIn("AgeRangeService.", CORE + TESTS)
        self.assertIn("class Probe: BearyAgeService", TESTS)
        self.assertGreaterEqual(len(re.findall(r"\bfunc test\w+\(", TESTS)), 18)

    def test_native_order_and_exact_response(self):
        ordered(self, ADAPTER, "AgeRangeService.shared.isEligibleForAgeFeatures",
                "AgeRangeService.shared.requiredRegulatoryFeatures", "features.contains(.declaredAgeRangeRequired)",
                "requestAgeRange(ageGates: 13, 16, 18, in: presenter)", "case .sharing(let range):",
                "BearyAgeBand(lower: range.lowerBound, upper: range.upperBound)",
                "case .declinedSharing:", "return .unknown", "@unknown default:", "return .unknown")
        self.assertEqual(ADAPTER.count("requestAgeRange("), 1)
        self.assertNotRegex(ADAPTER, r"\b(?:ageRangeDeclaration|parentalControls|activeParentalControls|ageAssuranceMethod|isConfirmed)\b")

    def test_stable_wait_and_one_opportunity(self):
        ordered(self, CORE, "guard phase == .idle else { return nil }", "guard ticket.scope == launchScope else",
                "retire()", "work?.cancel()", "Task { @MainActor", "private func run(",
                "guard !Task.isCancelled, phase != .retired", "live == ticket",
                "ObjectIdentifier(current) == ticket.presenter", "for step in 0..<8",
                "let ready = presenter() != nil", "await pause(ready ? 0 : step)", "if ready, presenter() != nil",
                "guard stable else { return }", "phase = .checking",
                "guard try await service.eligible(), presenter() != nil else { return }",
                "guard try await service.required(), let owner = presenter() else { return }",
                "phase = .requesting", "try await service.request(in: owner)",
                "guard answer != .unknown", "for _ in 0..<2", "guard presenter(requireSettled: false) === owner",
                "await pause(0)", "guard presenter() === owner else { return }", "band = answer", "catch")
        self.assertEqual(CORE.count("await service."), 3)
        self.assertNotIn("phase = .idle", CORE)
        ordered(self, CORE, "func retire()", "phase = .retired", "band = .unknown", "work?.cancel()", "work = nil")

    def test_owned_host_and_observation_lifetime(self):
        for token in ("ageRoutesDrained", "let activation = ageActivation", "let connection = sceneConnection",
                      "isCurrentSceneObservation(sceneObservationGeneration)", "observedScene === scene",
                      "scene.delegate === self", "self.window === window", "window.windowScene === scene",
                      "window.rootViewController === chrome", "chrome.viewIfLoaded?.window === window",
                      "[weak self, weak scene, weak window, weak chrome]", "currentAuthEpoch", "currentSessionGeneration",
                      "ObjectIdentifier(scene)", "ObjectIdentifier(window)", "ObjectIdentifier(chrome)"):
            self.assertIn(token, HOST)
        self.assertNotIn("connectedScenes", HOST)
        self.assertNotIn("keyWindow", HOST)
        ordered(self, SCENE, "private func removeSceneObservers()", "endAgeForeground(observedScene)",
                "sceneConnection = nil", "private func beginSceneObservation", "removeSceneObservers()",
                "sceneConnection = connection", "func sceneDidDisconnect", "removeSceneObservers()",
                "let observationGeneration = beginSceneObservation(scene)", "observeAgeHost(generation: observationGeneration)")
        ordered(self, SCENE, "func sceneDidBecomeActive", "let activation = ageActivation",
                "self.consumeQuickWriteRequest()", "self.consumeCaptureRequest()",
                "self.ageActivation == activation", "self.ageRoutesDrained = true", "self.considerAgePresentation()",
                "func sceneWillResignActive", "endAgeForeground(scene)", "func sceneDidEnterBackground", "endAgeForeground(scene)")

    def test_no_stacking_or_keyboard_interference(self):
        for token in ("scene.activationState == .foregroundActive", "applicationState == .active", "window.isKeyWindow",
                      "!window.isHidden", "isLocked", "isColdLocked", "launchVeilView", "launchVeilRevealing",
                      "launchVeilDeferredAfterUnlock", "languageRefreshPending", "pendingTodayComposer", "weekFlight", "hasPendingFetch",
                      "isPresentationPending", "pendingDeepLinkRoutes", "pendingOpenedFileURLs", "pendingUnresolvedHandoff",
                      "pendingCaptureAction", "autoLoginPromptPending", "settingsPresentInFlight", "timelineDrawerNeedsClose",
                      "splitDetailVC", "isComposerPresented()", "currentPage == .search", "iCloudGateSheetShowing",
                      "ageKeyboardVisible", "keyboardLayoutGuide", "hasInput(view)", "state.validHost", "settled: state.ready", "!BearyAgeUI.settled(chrome)",
                      "isLocalDataClearRunning", "hasUnresolvedLocalClear"):
            self.assertIn(token, HOST)
        for token in ("isFirstResponder", "UITextInput", "isBeingPresented", "isBeingDismissed",
                      "transitionCoordinator == nil", "presentedViewController == nil", "children.allSatisfy"):
            self.assertIn(token, CORE)
        ordered(self, SCENE, "onEveryUnlock", "self.drainCaptureQueue()", "self.considerAgePresentation()")
        lock = read("BearyAppLockScene.swift")
        ordered(self, lock, "private weak var departingOverlay", "func canPresentAgeSheet", "scene.isActive",
                "scene.window === window", "ownsConnection?() == true", "!effects.enabled || canContinue",
                "departingOverlay?.superview == nil", "hasInstalledShield(on: window)", "accessibilityViewIsModal",
                "private func unlock(", "departingOverlay = overlay", "lockOverlay = nil", "everyUnlock?()")
        self.assertIn("!BearyAppLockManager.shared.canPresentAgeSheet(on: window)", HOST)
        self.assertNotIn("BearyImportOnboarding", HOST)
        ordered(self, read("BearyChromeLaunchVeil.swift"), "func removeLaunchVeil()", "window.rootViewController === self",
                "checkOnLaunch", "considerAgePresentation()")
        ordered(self, SCENE, "languageRefreshPending = false", "Self.ageCoordinator?.leaveForeground()",
                "window.rootViewController = BearyChromeViewController()")

    def test_identity_and_clear_are_terminal(self):
        for name in ("BearyAPI.authEpochDidChange", "Notification.Name.CKAccountChanged",
                     "BearyLocalClearDurableState.didBeginNotification", ".bearyLocalDataDidClear"):
            ordered(self, HOST, name, "observeSceneNotification(name, generation: generation) { _ in coordinator.retire() }")
        ordered(self, read("BearyAPICore.swift"), "func bumpAuthEpoch()", "_authEpoch += 1", "post(name: Self.authEpochDidChange)")
        self.assertEqual(CLEAR.count("SceneDelegate.ageCoordinator?.retire()"), 3)
        ordered(self, CLEAR, "func confirmDeleteAccount(", "SceneDelegate.ageCoordinator?.retire()", "requestAccountDelete(")
        ordered(self, CLEAR, "func prepareLocalClearIntent()", "guard !BearyClearLocalDataState.isRunning",
                "SceneDelegate.ageCoordinator?.retire()", "requestGeneration += 1", "func cancelLocalClearIntent(",
                "guard isCurrentLocalClearIntent(intent)", "SceneDelegate.ageCoordinator?.retire()", "requestGeneration += 1",
                "post(name: .bearyLocalDataDidClear", "post(name: BearyLocalClearDurableState.didBeginNotification)")
        for controller in (SCENE, read("BearySyncSettingsViewController.swift")):
            self.assertIn("BearySettingsViewController.prepareLocalClearIntent()", controller)
            self.assertIn("BearySettingsViewController.cancelLocalClearIntent(", controller)

    def test_no_privacy_sink_or_diary_dependency(self):
        combined = re.sub(r"//.*", "", HOST + CORE + ADAPTER)
        self.assertNotRegex(combined, r"(?i)\b(?:\w*(?:log(?!in)|logger|analytics|telemetry|revenuecat|birthday|birthdate|diary|backup|keychain|password|geolocation|latitude|longitude|identifierforvendor|appleid|deviceid|accountid|accessToken|userdefaults|mcp|storekit)\w*|print|dump|ip|dob|URLSession|FileManager|Codable|Encodable|Decodable|currentUser|CLLocationManager|UIPasteboard|CKContainer|SQLite|NSUbiquitousKeyValueStore|SecItem\w+)\b")
        self.assertNotRegex(combined, r"\.present\(|\.dismiss\(|\.post\(|\.write\(|\.set\(|\.requestAuthorization\(")
        self.assertNotIn("ageCoordinator?.band", SCENE)
        self.assertNotIn("coordinator.band", HOST)
        self.assertEqual(re.findall(r"SessionManager.shared\.(\w+)", HOST), ["currentAuthEpoch", "currentSessionGeneration"])
        self.assertEqual(re.findall(r"BearyAPI\.(\w+)", HOST), ["authEpochDidChange"])


class Matrix(unittest.TestCase):
    def test_extract_real_mapping_and_cross_product(self):
        def end(value):
            return None if value == "nil" else int(value.rstrip("?"))
        rules = re.findall(r"case \((nil|\d+\?), (nil|\d+\?)\): self = \.(\w+)", CORE)
        actual = {(end(a), end(b)): name for a, b, name in rules}
        expected = {(None, 12): "under13", (13, 15): "from13To15", (16, 17): "from16To17", (18, None): "atLeast18"}
        self.assertEqual(len(rules), 4)
        self.assertEqual(actual, expected)
        self.assertIn("default: self = .unknown", CORE)
        for pair in itertools.product([None, *range(-1, 101)], repeat=2):
            self.assertEqual(actual.get(pair, "unknown"), expected.get(pair, "unknown"))

    def test_seven_gate_truth_table(self):
        host = re.search(r"var validHost: Bool \{\s*([^}]+)\}", CORE).group(1).strip().split(" && ")
        ready = re.search(r"var ready: Bool \{\s*([^}]+)\}", CORE).group(1).strip().split(" && ")
        self.assertEqual(ready, ["validHost", "!transitioning"])
        conditions = host + ready[1:]
        names = ("foreground", "locked", "launching", "occupied", "editing", "clearing", "transitioning")
        self.assertEqual(conditions, [names[0]] + ["!" + key for key in names[1:]])
        for bits in itertools.product((False, True), repeat=7):
            state = dict(zip(names, bits))
            valid = all(state[c.lstrip("!")] != c.startswith("!") for c in host)
            self.assertEqual(valid, bits[:6] == (True, False, False, False, False, False))
            observed = all(state[c.lstrip("!")] != c.startswith("!") for c in conditions)
            self.assertEqual(observed, bits == (True, False, False, False, False, False, False))

    def test_release_settings_fail_closed(self):
        import runpy
        verify = runpy.run_path(str(ROOT / "tools/age-assurance/release.py"))["verify"]
        settings = dict(TARGET_NAME="App", CONFIGURATION="Release", PLATFORM_NAME="iphoneos",
                        CODE_SIGNING_ALLOWED="NO", CODE_SIGNING_REQUIRED="NO", EXECUTABLE_PATH="App.app/App",
                        TARGET_BUILD_DIR=str(ROOT))
        def check(**changes):
            return verify([dict(target="App", buildSettings=dict(settings, **changes))], ROOT, False)
        self.assertEqual(check(), ROOT / "App.app/App")
        for key, value in [("CODE_SIGNING_ALLOWED", "YES"), ("CODE_SIGNING_REQUIRED", "YES"),
                           ("CONFIGURATION", "Debug"), ("PLATFORM_NAME", "iphonesimulator"),
                           ("TARGET_NAME", "Other"), ("TARGET_BUILD_DIR", str(ROOT.parent)),
                           ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "DEBUG"),
                           ("OTHER_SWIFT_FLAGS", "-D BEARY_DAR_SDK_CHECK")]:
            with self.assertRaises(ValueError):
                check(**{key: value})

    def test_synthetic_protocol_traces(self):
        # Model the contract independently of UIKit. Link to the coordinator
        # through the stage order, ticket fields and source checks above.
        calls = re.findall(r"try await service\.(\w+)\(", CORE)
        self.assertEqual(tuple(calls), STEPS)
        def simulate(fail=None, change=None, decision="shared", repetitions=32):
            events, band = [], "unknown"
            fields = dict.fromkeys(("authEpoch", "sessionGeneration", "activation", "connection",
                                    "scene", "window", "presenter"), 0)
            snapshot = fields.copy()
            spent = False
            for _ in range(repetitions):
                if spent:
                    break
                spent = True
                for step in calls:
                    events.append(step)
                    if change and step == change[0]:
                        fields[change[1]] += 2
                    if fields != snapshot or step == fail:
                        break
                    if step == "request" and decision == "shared":
                        band = "known"
            return events, band
        for index, step in enumerate(STEPS):
            expected = (calls[:index + 1], "unknown")
            self.assertEqual(simulate(fail=step), expected)
            for field in ("authEpoch", "sessionGeneration", "activation", "connection", "scene", "window", "presenter"):
                self.assertIn("let " + field + ":", CORE)
                self.assertEqual(simulate(change=(step, field)), expected)
        for answer in ("decline", "unknown", "unsupported"):
            self.assertEqual(simulate(decision=answer), (calls, "unknown"))
        self.assertEqual(simulate(), (calls, "known"))


if __name__ == "__main__":
    unittest.main()
