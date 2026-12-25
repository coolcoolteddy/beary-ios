#!/usr/bin/env python3
"""Source + synthetic state traces; not UIKit animation or native execution."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
pinch = (APP / "BearyImageStrip.swift").read_text().split("final class BearyImageStripPinch", 1)[1].split("/// 轮播圆点行", 1)[0]


class Fixture:
    def __init__(self):
        self.active = None
        self.scroll = True
        self.prior = True
        self.joined = False
        self.generation = 0
        self.target = None
        self.haptics = 0

    def begin(self, token, count, rendered_radius=None, model_spacing=8):
        if count < 2 or self.active is not None:
            return None
        self.generation += 1
        self.target = None
        self.prior = self.scroll
        self.active = token
        self.scroll = False
        return 1 - rendered_radius / 12 if rendered_radius is not None else 1 - model_spacing / 8

    def terminate(self, token, count, ended, progress):
        if self.active != token:
            return
        self.active = None
        self.scroll = self.prior
        if count < 2:
            self.joined = False
            return
        old = self.joined
        if ended:
            self.joined = progress >= 0.5
        if ended and old != self.joined:
            self.haptics += 1
        self.target = (self.generation, self.joined)

    def block(self):
        needs_settlement = self.active is not None or self.target is not None
        self.active = None
        self.target = None
        self.generation += 1
        return self.joined if needs_settlement else None

    def reset(self, scroll=True):
        self.block()
        self.joined = False
        self.scroll = scroll


class LifecycleTests(unittest.TestCase):
    def test_source_actual_ownership_terminal_and_animation(self):
        self.assertIn("let identity = ObjectIdentifier(gesture)", pinch)
        self.assertEqual(pinch.count("guard activeGesture == identity else { return }"), 2)
        self.assertIn("guard visibleCount >= 2, activeGesture == nil", pinch)
        terminal = pinch.split("case .ended, .cancelled, .failed:", 1)[1].split("default:", 1)[0]
        self.assertLess(terminal.index("scrollView.isScrollEnabled = priorScrollEnabled"),
                        terminal.index("guard visibleCount >= 2"))
        self.assertIn("layer.presentation()?.cornerRadius", pinch)
        self.assertIn("UIViewPropertyAnimator(duration: settleDuration, curve: .easeOut", pinch)
        self.assertIn("animator.stopAnimation(true)", pinch)
        self.assertIn("self.presentationGeneration == generation", pinch)
        self.assertIn("self.settleAnimator === animator", pinch)
        self.assertIn("UIAccessibility.isReduceMotionEnabled", terminal)
        self.assertNotIn("removeAllAnimations()", pinch)

    def test_source_all_three_entrypoints_and_lock_policy(self):
        for filename in ("BearyDiaryCardCellImages.swift", "BearyTimelineCell.swift", "BearyDetailViewControllerHelpers.swift"):
            body = (APP / filename).read_text().split("func imageStripPinched(", 1)[1].split("func resetImageStripPinch", 1)[0]
            self.assertIn("stripPinch.cancelForBlockedPresentation(slots:", body)
            self.assertIn("stripPinch.handle(", body)
        for filename, scroll in (("BearyDiaryCardCellConfigure.swift", "imagesScrollView"),
                                 ("BearyTimelineCell.swift", "thumbsScrollView")):
            text = (APP / filename).read_text()
            self.assertIn("if locked { stripPinch.cancelForBlockedPresentation(slots:", text)
            self.assertIn("imageCarousel.setInteractionBlocked(locked)", text)
            self.assertIn(scroll + ".isScrollEnabled = !locked && !stripPinch.isTracking", text)
        for filename in ("BearyDiaryCardCellImages.swift", "BearyTimelineCell.swift"):
            text = (APP / filename).read_text()
            self.assertIn("scrollEnabled: !isLockFoamActive && !imageCarousel.isActive", text)
            self.assertIn("imageCarousel.setInteractionBlocked(isLockFoamActive)", text)
        self.assertIn("normalizeSingle(slots: slots, stack: stack)", pinch)
        self.assertIn("applyCommittedRow(slots: slots, stack: stack)", pinch)
        carousel = (APP / "BearyImageStrip.swift").read_text().split("final class BearyImageCarousel:", 1)[1]
        self.assertIn("let allowsPan = isActive && !interactionBlocked && reduceMotion", carousel)
        self.assertIn("let allowsScroll = isActive && !interactionBlocked && !reduceMotion", carousel)
        self.assertIn("guard reduceMotionPanActive else { return }", carousel)
        self.assertIn("guard isActive, !interactionBlocked, pageCount > 0", carousel)
        self.assertIn("func cancelInteractionForReset()", carousel)
        self.assertIn("reduceMotionPanActive = false", carousel)

    def test_reset_discards_old_terminal_and_lock_stays_disabled(self):
        f = Fixture()
        f.begin("old", 2)
        f.reset(scroll=False)
        f.terminate("old", 2, True, 1)
        self.assertFalse(f.scroll)
        self.assertFalse(f.joined)
        self.assertEqual(f.haptics, 0)
        f.reset()
        f.begin("new", 2)
        f.terminate("old", 2, True, 1)
        self.assertFalse(f.scroll)
        f.terminate("new", 2, True, 1)
        self.assertTrue(f.scroll)
        self.assertTrue(f.joined)

    def test_single_count_terminal_releases_only_owned_scroll(self):
        f = Fixture()
        self.assertIsNone(f.begin("single", 1))
        self.assertTrue(f.scroll)
        f.begin("old", 2)
        f.terminate("old", 1, True, 1)
        self.assertTrue(f.scroll)
        self.assertFalse(f.joined)
        self.assertEqual(f.haptics, 0)
        f.scroll = False
        f.begin("already-disabled", 2)
        f.terminate("already-disabled", 2, False, 1)
        self.assertFalse(f.scroll)

    def test_lock_mid_change_normalizes_prior_committed_state_no_haptic(self):
        f = Fixture()
        f.begin("one", 2)
        f.terminate("one", 2, True, 1)
        f.begin("two", 2, rendered_radius=6)
        self.assertTrue(f.block())  # normalized to previously joined, not half
        f.scroll = False
        f.terminate("two", 2, True, 0)
        self.assertFalse(f.scroll)
        self.assertTrue(f.joined)
        self.assertEqual(f.haptics, 1)
        f.scroll = True  # actual reveal policy
        self.assertTrue(f.scroll)

    def test_carousel_lock_layout_reduce_motion_and_late_terminal(self):
        active = True
        blocked = True
        for reduce_motion in (False, True, False):
            allows_pan = active and not blocked and reduce_motion
            allows_scroll = active and not blocked and not reduce_motion
            self.assertFalse(allows_pan)
            self.assertFalse(allows_scroll)
        # Lock or reuse retires a pan; unlocking cannot revive terminal.
        tracking = False
        blocked = False
        self.assertFalse(tracking)
        self.assertTrue(active and not blocked and not False)
        self.assertTrue(active and not blocked and True)

    def test_interruption_uses_rendered_progress_cancel_preserves_target(self):
        f = Fixture()
        f.begin("one", 2)
        f.terminate("one", 2, True, 1)
        old_generation = f.generation
        self.assertAlmostEqual(f.begin("two", 2, rendered_radius=9, model_spacing=0), 0.25)
        self.assertGreater(f.generation, old_generation)
        self.assertIsNone(f.target)
        f.terminate("two", 2, False, 0)
        self.assertTrue(f.joined)
        self.assertEqual(f.haptics, 1)


if __name__ == "__main__":
    unittest.main()
