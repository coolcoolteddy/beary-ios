#!/usr/bin/env python3
"""Pure synthetic clock cases and source contracts. Never opens or plays audio."""
from pathlib import Path
import unittest

source = (Path(__file__).resolve().parents[1] / "ios/App/App/BearySoundPlayer.swift").read_text()
EXEMPT = {"publishSuccess", "deleteSwoosh", "loginChime"}


class Gate:
    def __init__(self):
        self.nav = self.life = self.until = 0
        self.active = self.enabled = True
        self.last = {}

    def suppress(self, now, duration=.6):
        self.until = max(self.until, now + duration)
        self.nav += 1

    def resign(self):
        self.active = False
        self.life += 1

    def resume(self):
        self.active = True

    def switch(self, enabled):
        if self.enabled != enabled:
            self.life += 1
        self.enabled = enabled

    def navigation(self, sound, now, nav=None):
        return sound in EXEMPT or (now >= self.until and (nav is None or nav == self.nav))

    def admit(self, sound, now):
        if not self.active or not self.enabled or not self.navigation(sound, now):
            return None
        if now - self.last.get(sound, -1) < .1:
            return None
        self.last[sound] = now
        return now, self.nav, self.life

    def current(self, sound, now, request):
        tap, nav, life = request
        return (self.active and self.enabled and life == self.life and now - tap < .5
                and self.last[sound] == tap and self.navigation(sound, now, nav))


class TestSoundPlayback(unittest.TestCase):
    def test_navigation_starts_during_cold_cache(self):
        g = Gate()
        old = g.admit("fabPop", 1)
        g.suppress(1.01, .1)
        self.assertFalse(g.current("fabPop", 1.02, old))
        self.assertFalse(g.current("fabPop", 1.12, old))  # window expired, receipt old
        self.assertIsNone(g.admit("fabPop", 1.05))
        new = g.admit("fabPop", 1.12)
        self.assertTrue(g.current("fabPop", 1.13, new))

    def test_success_exemption_preserved(self):
        for sound in EXEMPT:
            g = Gate()
            old = g.admit(sound, 1)
            g.suppress(1.01)
            self.assertTrue(g.current(sound, 1.02, old))
            new = g.admit(sound, 1.2)
            self.assertTrue(g.current(sound, 1.21, new))
            self.assertFalse(g.current(sound, 1.22, old))

    def test_switch_off_on_and_background_roundtrip(self):
        g = Gate()
        old = g.admit("publishSuccess", 1)
        g.switch(False)
        self.assertFalse(g.current("publishSuccess", 1.01, old))
        g.switch(True)
        self.assertFalse(g.current("publishSuccess", 1.02, old))
        new = g.admit("publishSuccess", 1.2)
        g.resign()
        self.assertFalse(g.current("publishSuccess", 1.22, new))
        g.resume()
        self.assertFalse(g.current("publishSuccess", 1.23, new))
        fresh = g.admit("publishSuccess", 1.4)
        self.assertTrue(g.current("publishSuccess", 1.41, fresh))
        g.switch(True)
        self.assertTrue(g.current("publishSuccess", 1.42, fresh))

    def test_throttle_latest_and_expiration(self):
        g = Gate()
        old = g.admit("fabPop", 1)
        self.assertIsNone(g.admit("fabPop", 1.05))
        self.assertTrue(g.current("fabPop", 1.09, old))
        new = g.admit("fabPop", 1.2)
        self.assertFalse(g.current("fabPop", 1.21, old))
        self.assertTrue(g.current("fabPop", 1.69, new))
        self.assertFalse(g.current("fabPop", 1.71, new))

    def test_actual_source_paths_share_gate(self):
        self.assertEqual(source.count("player.play()"), 1)
        self.assertEqual(source.count("startPlaying("), 3)
        self.assertIn("startPlaying(pooled, for: sound, request: request)", source)
        self.assertIn("startPlaying(player, for: sound, request: request)", source)
        start = source.split("private static func startPlaying(", 1)[1].split("private static func scheduleMissedSoundBuild(", 1)[0]
        self.assertLess(start.index("isCurrentPlayback(request"), start.index("player.play()"))
        missed = source.split("private static func scheduleMissedSoundBuild(", 1)[1].split("private static func ensureAudioSession(", 1)[0]
        self.assertLess(missed.index("isCurrentPlayback(request"), missed.index("ensureAudioSession()"))
        self.assertIn("returnPlayerToPool(player, for: sound)", missed)
        gate = source.split("private static func isCurrentPlayback(", 1)[1].split("static func play(", 1)[0]
        for token in ("isEnabled", "applicationState == .active", "foregroundAllowsPlayback",
                      "playbackGeneration == request.playbackGeneration", "now - request.tappedAt < 0.5",
                      "lastPlayAt[sound] == request.tappedAt", "allowsNavigationSound"):
            self.assertIn(token, gate)
        self.assertIn("navigationGeneration &+= 1", source)
        self.assertIn("request?.navigationGeneration == navigationGeneration", source)
        self.assertIn("case .publishSuccess, .deleteSwoosh, .loginChime:", source)
        self.assertIn("UIApplication.willResignActiveNotification", source)
        self.assertIn("UIApplication.didBecomeActiveNotification", source)
        self.assertIn("foregroundAllowsPlayback = false", source)
        self.assertIn("if isEnabled != enabled", source)


if __name__ == "__main__":
    unittest.main()
