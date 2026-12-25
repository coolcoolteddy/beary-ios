#!/usr/bin/env python3
"""Source ownership contract + synthetic scale lifecycle (no UIKit runtime)."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "ios/App/App/BearyProfilePhotoCell.swift").read_text()


def section(start, end):
    return SOURCE.split(start, 1)[1].split(end, 1)[0]


class MotionOwnerModel:
    def __init__(self):
        self.generation = 0
        self.key = None
        self.highlighted = False
        self.press = 1.0
        self.reveal = 1.0

    def highlight(self, active):
        self.highlighted = active
        self.press = .95 if active else 1.0

    def configure(self, key):
        self.generation += 1
        self.key = key
        self.press = .95 if self.highlighted else 1.0
        self.reveal = 1.0
        return key, self.generation

    def reveal_start(self, ticket):
        if (self.key, self.generation) == ticket:
            self.reveal = 1.04

    def reveal_finish(self, ticket):
        if (self.key, self.generation) == ticket:
            self.reveal = 1.0

    def reuse(self):
        self.key = None
        self.highlighted = False
        self.press = self.reveal = 1.0


class Contract(unittest.TestCase):
    def test_hierarchy_geometry_touch_and_live_overlay(self):
        self.assertIn("contentView.addSubview(pressFeedbackView)", SOURCE)
        self.assertIn("pressFeedbackView.addSubview(photoImageView)", SOURCE)
        self.assertIn("var livePhotoOverlayHost: UIView { photoImageView }", SOURCE)
        wrapper = section("private let pressFeedbackView", "private let photoImageView")
        self.assertIn("isUserInteractionEnabled = false", wrapper)
        self.assertIn("isAccessibilityElement = false", wrapper)
        for side in ("top", "leading", "trailing", "bottom"):
            self.assertIn(f"pressFeedbackView.{side}Anchor.constraint(equalTo: contentView.{side}Anchor)", SOURCE)
            self.assertIn(f"photoImageView.{side}Anchor.constraint(equalTo: pressFeedbackView.{side}Anchor)", SOURCE)

    def test_transform_ownership_and_existing_parameters(self):
        press = section("private func updatePressFeedback", "override func prepareForReuse")
        reveal = section("let startedAt = Date()", "func retryLoading")
        self.assertIn("CGAffineTransform(scaleX: 0.95, y: 0.95)", press)
        self.assertIn("BearyMotion.micro", press)
        self.assertIn(".beginFromCurrentState", press)
        self.assertIn("BearyMotion.animated(animated)", press)
        self.assertIn("pressFeedbackView.transform = target", press)
        self.assertNotIn("photoImageView.transform", press)
        self.assertNotIn("pressFeedbackView", reveal)
        self.assertIn("CGAffineTransform(scaleX: 1.04, y: 1.04)", reveal)
        self.assertIn("BearyMotion.normal", reveal)
        self.assertIn(">= 0.15", reveal)
        self.assertEqual(reveal.count("requestGeneration == strongSelf.loadGeneration"), 2)

    def test_reuse_and_reconfigure_own_both_layers(self):
        reuse = section("override func prepareForReuse", "private func updateAccessibility")
        configure = section("func configure(", "let startedAt = Date()")
        for owner in ("pressFeedbackView", "photoImageView"):
            self.assertIn(f"{owner}.layer.removeAllAnimations()", reuse)
            self.assertIn(f"{owner}.transform = .identity", reuse)
        self.assertIn("loadingKey = nil", reuse)
        self.assertIn("updatePressFeedback(animated: false)", configure)
        self.assertIn("photoImageView.layer.removeAllAnimations()", configure)
        self.assertIn("loadGeneration += 1", configure)

    def test_hold_during_arrival_and_release_during_reveal(self):
        model = MotionOwnerModel()
        ticket = model.configure("syntheticA")
        model.highlight(True)
        model.reveal_start(ticket)
        self.assertEqual((model.press, model.reveal), (.95, 1.04))
        model.reveal_finish(ticket)
        self.assertEqual((model.press, model.reveal), (.95, 1.0))
        model.reveal_start(ticket)
        model.highlight(False)
        self.assertEqual((model.press, model.reveal), (1.0, 1.04))
        model.reveal_finish(ticket)
        self.assertEqual((model.press, model.reveal), (1.0, 1.0))

    def test_reconfigure_same_key_and_late_callback(self):
        model = MotionOwnerModel()
        old = model.configure("syntheticA")
        model.highlight(True)
        current = model.configure("syntheticA")
        model.reveal_start(old)
        self.assertEqual((model.press, model.reveal), (.95, 1.0))
        model.reveal_start(current)
        model.reuse()
        model.reveal_finish(current)
        self.assertEqual((model.press, model.reveal), (1.0, 1.0))


if __name__ == "__main__":
    unittest.main()
