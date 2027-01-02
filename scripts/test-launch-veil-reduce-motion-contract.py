#!/usr/bin/env python3
"""Launch veil source contracts and synthetic event orders. No UIKit or user data."""
from itertools import permutations
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SRC = (APP / "BearyChromeLaunchVeil.swift").read_text(encoding="utf-8")
SCENE = (APP / "SceneDelegate.swift").read_text(encoding="utf-8")


class Source(unittest.TestCase):
    def test_motion_is_scoped_to_active_veil(self):
        self.assertIn("veil.motionObserver = NotificationCenter.default.addObserver(", SRC)
        handler = SRC.split("veil.motionObserver =", 1)[1].split("self.removeLaunchVeil()", 1)[0]
        for token in ("UIAccessibility.reduceMotionStatusDidChangeNotification", "queue: .main",
                      "weak self, weak veil", "self.launchVeilView === veil",
                      "self.launchVeilPlayed || self.launchVeilRevealing",
                      "!BearyAppLockManager.shared.isColdLocked", "UIAccessibility.isReduceMotionEnabled"):
            self.assertIn(token, handler)
        self.assertIn("removeObserver(motionObserver)", SRC)
        self.assertNotIn("startDeferredLaunchVeil()", handler)

    def test_playback_and_first_appearance(self):
        run = SRC.split("func runLaunchVeilIfNeeded()", 1)[1].split("@objc func handleLaunchVeilTap", 1)[0]
        self.assertLess(run.index("launchVeilDeferredAfterUnlock = true"), run.index("launchVeilPlayed = true"))
        self.assertLess(run.index("if UIAccessibility.isReduceMotionEnabled"), run.index("animationView.play("))
        self.assertIn("!launchVeilPlayed, !launchVeilRevealing", run)
        self.assertIn("self.launchVeilSloganView === placeholder", SRC)
        self.assertIn("launchVeilPlayTimeout = hold", run)
        self.assertIn(".now() + 0.6, execute: hold", run)
        self.assertIn("animationView.animationSpeed = 5", run)
        self.assertLess(run.index("launchVeilPlayTimeout = timeout"), run.index("animationView.play("))
        self.assertIn("chrome?.startDeferredLaunchVeil()", SCENE)
        appear = SCENE.split("override func viewDidAppear(_ animated: Bool)", 1)[1].split("// 搜索打开卡修：首屏后空闲预热搜索页", 1)[0]
        self.assertLess(appear.index("runLaunchVeilIfNeeded()"), appear.index("considerAgePresentation()"))
        self.assertEqual(appear.count("considerAgePresentation()"), 1)

    def test_callbacks_cannot_adopt_a_replacement(self):
        fallback = SRC.split("let lastResort =", 1)[1].split("launchVeilLastResort =", 1)[0]
        self.assertIn("self.launchVeilView === veil", fallback)
        self.assertIn("!BearyAppLockManager.shared.isColdLocked", fallback)
        for marker in ("let hold = DispatchWorkItem", "let timeout = DispatchWorkItem", "animationView.play("):
            callback = SRC.split(marker, 1)[1].split("\n        }", 1)[0]
            self.assertIn("self?.revealHomeWithLaunchVeil(veil: veil)", callback)
            self.assertIn("weak veil", callback.splitlines()[0])
            self.assertNotIn("self.launchVeilView", callback)
        self.assertIn("let veil = sender.view, !BearyAppLockManager.shared.isColdLocked", SRC)
        design = (APP / "BearyNativeDesign.swift").read_text(encoding="utf-8")
        self.assertIn("static let screen: TimeInterval = 0.38", design)

    def test_completion_ownership_and_cancellation_order(self):
        reveal, remove = SRC.split("func revealHomeWithLaunchVeil", 1)[1].split("func removeLaunchVeil()", 1)
        self.assertIn("guard launchVeilView === veil, !launchVeilRevealing", reveal)
        self.assertIn("withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut]", reveal)
        self.assertIn("self.launchVeilView === veil, self.launchVeilRevealing", reveal)
        self.assertIn("guard let veil = launchVeilView else { return }", remove)
        for op in ("removeObserver(observer)", "launchVeilPlayTimeout?.cancel()", "launchVeilLastResort?.cancel()",
                   "veil.layer.removeAllAnimations()", "veil.removeFromSuperview()", "animation?.stop()"):
            self.assertLess(remove.index("launchVeilView = nil"), remove.index(op))
            self.assertLess(remove.index(op), remove.index("considerAgePresentation()"))
        self.assertIn("window.rootViewController === self", remove)
        self.assertNotIn("BearyImportOnboarding", remove)
        self.assertLess(remove.index("window.rootViewController === self"), remove.index("considerAgePresentation()"))
        self.assertEqual(remove.count("considerAgePresentation()"), 1)
        self.assertNotIn("checkOnLaunch(from: self)", remove)


class Veil:
    """Small model. Even cancelled callbacks may arrive, in any order."""
    def __init__(self, locked=False):
        self.owner = object()
        self.phase = "ready"
        self.locked = locked
        self.reduced = False
        self.finishes = self.fades = 0

    def send(self, event, owner):
        if owner is not self.owner or self.owner is None:
            return
        if event in ("on", "off"):
            self.reduced = event == "on"
            if not self.reduced or self.locked or self.phase in ("ready", "deferred"):
                return
        elif event == "unlock":
            self.locked = False
            if self.phase != "deferred":
                return
        elif self.locked:
            if event == "appear":
                self.phase = "deferred"
            return
        elif event == "appear" and self.phase != "ready":
            return
        elif event == "completion" and self.phase != "fade":
            return
        elif event == "watchdog" and self.phase != "ready":
            return
        if event in ("appear", "unlock") and not self.reduced:
            self.phase = "playing"
            return
        if event in ("tap", "hold", "lottie", "timeout") and not self.reduced:
            if self.phase != "fade":
                self.fades += 1
                self.phase = "fade"
            return
        self.owner = None
        self.finishes += 1


class Interleavings(unittest.TestCase):
    def test_mid_fade_and_late_callbacks(self):
        for start in ("tap", "hold", "lottie", "timeout"):
            for tail in permutations(("completion", "off", "timeout", "on", "lottie")):
                v = Veil()
                owner = v.owner
                for event in ("appear", start, "off", "appear", "tap"):
                    v.send(event, owner)
                self.assertEqual((v.fades, v.finishes), (1, 0))
                v.send("on", owner)
                self.assertEqual(v.finishes, 1)
                for event in tail:
                    v.send(event, owner)
                self.assertEqual((v.fades, v.finishes), (1, 1))

    def test_lock_owns_start_and_latest_setting_wins(self):
        for last in ("on", "off"):
            v = Veil(locked=True)
            owner = v.owner
            for event in ("on", "appear", "tap", "watchdog", "off", "appear", "on", last):
                v.send(event, owner)
            self.assertTrue(v.locked)
            self.assertEqual((v.phase, v.finishes), ("deferred", 0))
            v.send("unlock", owner)
            v.send("unlock", owner)
            self.assertEqual(v.finishes, int(last == "on"))
            v.send("on", owner)
            self.assertEqual((v.fades, v.finishes), (0, 1))

    def test_rapid_reappearance_and_normal_completion_first(self):
        v = Veil()
        owner = v.owner
        for event in ("appear", "appear", "lottie", "appear", "timeout", "off", "completion",
                      "on", "off", "appear", "completion"):
            v.send(event, owner)
        self.assertEqual((v.fades, v.finishes), (1, 1))

    def test_early_tap_and_replacement(self):
        v = Veil()
        old = v.owner
        for event in ("on", "off", "tap", "appear", "watchdog", "completion"):
            v.send(event, old)
        self.assertEqual((v.fades, v.finishes), (1, 1))
        v = Veil()
        v.send("appear", v.owner)
        for event in ("on", "hold", "lottie", "timeout", "completion", "watchdog"):
            v.send(event, old)
        self.assertEqual((v.phase, v.fades, v.finishes), ("playing", 0, 0))


if __name__ == "__main__":
    unittest.main()
