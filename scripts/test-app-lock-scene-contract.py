#!/usr/bin/env python3
"""Source wiring only. No simulator, authentication, user files or app launch."""
from pathlib import Path
import plistlib
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App"
APP = ROOT / "App"
def read(path):
    return path.read_text(encoding="utf-8")

delegate = read(APP / "SceneDelegate.swift")
ui = read(APP / "BearyAppLock.swift")
session = read(APP / "SessionManager.swift")
scene = read(APP / "BearyAppLockScene.swift")
manager = scene.split("final class BearyAppLockManager", 1)[1]


def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]


class LockSceneContract(unittest.TestCase):
    def test_connection_before_visibility_and_restore_after_root_change(self):
        manifest = plistlib.loads((APP / "Info.plist").read_bytes())["UIApplicationSceneManifest"]
        self.assertFalse(manifest["UIApplicationSupportsMultipleScenes"])
        connect = delegate.index("shared.connect(connection, to: newWindow)")
        self.assertLess(connect, delegate.index("window?.makeKeyAndVisible()"))
        self.assertIn("self.observedScene === newWindow.windowScene", delegate)
        self.assertEqual(delegate.count("shared.restoreCover(on:"), 2)
        self.assertIn("shared.disconnect(connection)", delegate)
        self.assertIn("guard connection == id", scene)
        for method in ("activate", "enterForeground", "noteEnteredBackground", "resign"):
            body = delegate.split("shared." + method + "(on: window)", 1)[0]
            self.assertIn("isCurrentSceneObservation(", body.rsplit("func scene", 1)[1])

    def test_warm_transfer_is_continuous_and_does_not_promote_to_cold(self):
        install = between(manager, "private func installLockIfNeeded", "func retireStaleAuthentication")
        self.assertIn("existing != nil || effects.enabled", install)
        self.assertIn("if existing == nil { isColdLocked = isColdStart }", install)
        self.assertIn("scene.cover(existing, on: window)", install)
        self.assertIn("lockOverlay = overlay", install)
        self.assertEqual(manager.count("lockOverlay = nil"), 1)
        self.assertIn("let callback = isColdLocked ? onUnlocked : nil", manager)
        self.assertIn("if lockOverlay != nil { return 0 }", manager)
        cover = between(scene, "func cover(", "func resign(")
        self.assertIn("existing.superview === window", cover)
        self.assertIn("window.bringSubviewToFront(existing)", cover)
        self.assertIn("window.addSubview(overlay)", cover)
        self.assertNotIn("removeFromSuperview", cover)
        self.assertIn("if existing == nil { needsPrompt = true }", cover)

    def test_real_background_and_grace_before_local_shield_removal(self):
        self.assertIn("case fifteenMinutes = 900", ui)
        self.assertIn("case immediate = 0", ui)
        self.assertIn("ContinuousClock().now", manager)
        self.assertIn("backgroundedAt = now()", manager)
        fg = between(manager, "func enterForeground(", "func restoreCover(")
        self.assertIn("scene.enterForeground(on: window) {", fg)
        transaction = scene.split("func enterForeground(", 1)[1]
        self.assertLess(transaction.index("resolveLock()"), transaction.index("removeFromSuperview()"))
        self.assertIn("self.window === window, connection == id", transaction)
        self.assertIn("elapsed >= .seconds(effects.graceSeconds)", manager)
        self.assertIn("installLockIfNeeded(on: window, isColdStart: false)", fg)
        gate = between(ui, "func installShield(", "private final class BearyAppLockUI")
        for condition in ("isMaskEnabled", "BearyPlusGate.canUsePlusFeature", "shield(on: window"):
            self.assertIn(condition, gate)

    def test_only_current_attempt_can_finish(self):
        self.assertIn("session.currentSessionGeneration", ui)
        self.assertIn("self.attemptOwner == self.owner()", scene)
        self.assertIn("context === attempt, attemptOverlay === overlay", scene)
        self.assertIn("old?.invalidate()", scene)
        self.assertIn("guard sender === lockUnlockButton", ui)
        auth = between(manager, "private func evaluateForUnlock", "private func unlock(")
        self.assertEqual(auth.count("ownsConnection?() == true"), 2)
        self.assertEqual(auth.count("effects.isActive("), 2)
        self.assertIn("window.windowScene?.activationState == .foregroundActive", ui)
        self.assertIn("attempt.evaluatePolicy(.deviceOwnerAuthentication", ui)
        self.assertIn("self.scene.receive(attempt, on: overlay)", auth)
        self.assertIn("self.lockOverlay === overlay", auth)
        self.assertEqual(manager.count("evaluateForUnlock(automatic: true)"), 1)

    def test_local_authority_is_independent_of_cloud_401_and_network(self):
        owner = between(ui, "var owner:", "func isActive")
        self.assertIn("session.handoffLocalOwner()", owner)
        self.assertIn("session.currentSessionGeneration", owner)
        local = between(session, "func handoffLocalOwner(", "private func expireCloudSession")
        for proof in ("isConfirmedLocalGuest", "confirmedMeCredential?.matches", "restoredLocalProfileBinding?.token"):
            self.assertIn(proof, local)
        for cloud in ("authEpoch", "currentAuthEpoch", "authUnknown", "cloudSessionExpired", "identityResolved"):
            self.assertNotIn(cloud, local + owner + scene)
        expiry = between(session, "private func expireCloudSession", "private var usesMeScreenshotSeed")
        self.assertIn("cloudSessionExpired = true", expiry)
        self.assertIn("api.bumpAuthEpoch()", expiry)
        offline = between(session, "case .network:", "case .unauthorized:")
        self.assertIn("currentUserLock.withLock {", offline)
        update = between(offline, "currentUserLock.withLock {", "self.notifyNetworkUnstable")
        self.assertIn("_authUnknown = true", update)
        self.assertIn("get { currentUserLock.withLock { _authUnknown } }", session)
        nil_result = between(session, "where user == nil && previousUserId != nil:", "case .success(let user):")
        self.assertIn("self.expireCloudSession(", nil_result)
        for invalidation in ("sessionGeneration", "currentUser =", "confirmedMeCredential =",
                             "restoredLocalProfileBinding =", "signOutLocally("):
            self.assertNotIn(invalidation, expiry + offline + nil_result)

    def test_local_mutations_cancel_the_matching_attempt_even_before_delivery(self):
        credential = between(session, "private func observeMeCredential", "func hasCurrentConfirmedMeCredential")
        self.assertIn("guard meCredentialObservation.update(token)", credential)
        self.assertIn("sessionGeneration &+= 1", credential)
        changed = between(session, "if user?.id != previousUserId {", "} else {")
        self.assertIn("self.sessionGeneration += 1", changed)
        self.assertIn("sessionGeneration += 1", between(session, "func signOutLocally()", "currentUser = nil"))
        setter = between(session, "_sessionGeneration = newValue", "var currentSessionGeneration:")
        self.assertIn("DispatchQueue.main.async { BearyAppLockManager.shared.retireStaleAuthentication() }", setter)
        self.assertIn("attemptOwner != owner() { cancelAttempt() }", scene)
        for func in ("activate()", "begin(on", "receive("):
            self.assertIn("retireStaleAuthentication()", scene.split("func " + func, 1)[1].split("}", 1)[0])

    def test_reconnect_is_not_cold_and_cannot_reset_the_true_background_clock(self):
        connect = between(manager, "func connect(", "private var canContinue")
        self.assertIn("let cold = !hasConnected", connect)
        self.assertLess(connect.index("if isLocked"), connect.index("else if cold || !canContinue || expired"))
        self.assertIn("isColdStart: cold", connect)
        self.assertNotIn("isColdStart: true", manager)
        self.assertNotIn("backgroundedAt =", connect)
        self.assertIn("unlockedOwner.id != nil", manager)
        self.assertIn("unlockedOwner == effects.owner", manager)
        self.assertIn("let authority = scene.attemptOwner", manager)
        self.assertIn("unlockedOwner = authority", manager.split("private func unlock(", 1)[1])
        self.assertIn("expired || (returning && !canContinue)", manager)
        self.assertIn("let returning = checkingReconnect || backgroundedAt != nil", manager)
        self.assertIn("guard effects.enabled, !isLocked, backgroundedAt == nil", manager)
        self.assertIn("BearyAppLockManager(effects: BearyAppLockUI())", ui)
        tests = read(ROOT / "BearyCoreTests/BearyAppLockSceneTests.swift")
        self.assertIn("BearyAppLockManager(effects: fx", tests)
        self.assertIn("final class BearyAppLockManagerTests", tests)

    def test_cover_inputs_are_synthetic_and_test_target_is_hostless(self):
        lock = between(ui, "private func makeLockOverlay", "return overlay")
        shield = ui.split("static func configureShield", 1)[1]
        for template in (lock, shield):
            self.assertIn("BearyAssets.logoHorizontal", template)
            self.assertIn("BearyColors.bg", template)
            for forbidden in ("snapshotView", "drawHierarchy", "render(in:", "SessionManager",
                              "BearyDiary", "BearyEntry", "UIImage(data:", "contentsOfFile:"):
                self.assertNotIn(forbidden, template + scene)
        self.assertIn("overlay.accessibilityViewIsModal = true", lock)
        self.assertIn("shield.accessibilityViewIsModal = true", scene)
        tests = read(ROOT / "BearyCoreTests/BearyAppLockSceneTests.swift")
        for forbidden in ("evaluatePolicy(", "SessionManager", "UserDefaults", "UIApplication.shared"):
            self.assertNotIn(forbidden, tests)
        project = read(ROOT / "App.xcodeproj/project.pbxproj")
        phases = project.split("isa = PBXSourcesBuildPhase;")[1:]
        sources = [phase.split(");", 1)[0] for phase in phases]
        app = next(s for s in sources if "BearyAppLock.swift in Sources" in s)
        core = next(s for s in sources if "BearyCoreTests.swift in Sources" in s)
        for phase in (app, core):
            self.assertEqual(phase.count("BearyAppLockScene.swift in Sources"), 1)
        self.assertNotIn("BearyAppLockSceneTests.swift in Sources", app)
        self.assertEqual(core.count("BearyAppLockSceneTests.swift in Sources"), 1)


if __name__ == "__main__":
    unittest.main()
