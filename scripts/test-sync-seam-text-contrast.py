"""Offline checks for steady sync status text on the timeline's own background."""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SEAM = (APP / "BearyChromeTopBar.swift").read_text(encoding="utf-8").split(
    "final class BearySyncSeamView: UIView {", 1)[1].split("\n}", 1)[0]
PALETTE = (APP / "BearyColors.swift").read_text(encoding="utf-8")


def token(name):
    return PALETTE.split(f"static var {name}: UIColor {{", 1)[1].split("} }", 1)[0]


def rgb_values(name):
    def channel(value):
        n, _, d = value.partition("/")
        return float(n) / float(d or 1)

    return [tuple(map(channel, triplet)) for triplet in re.findall(
        r"UIColor\(red: ([\d./]+), green: ([\d./]+), blue: ([\d./]+), alpha: 1\)", token(name))]


def luminance(rgb):
    def linear(c):
        return c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4
    return sum(w * linear(c) for w, c in zip((0.2126, 0.7152, 0.0722), rgb))


def contrast(a, b):
    lo, hi = sorted((luminance(a), luminance(b)))
    return (hi + 0.05) / (lo + 0.05)


class SeamTextContrast(unittest.TestCase):
    def test_attributed_text_and_decorations_are_separate(self):
        self.assertIn("let textColor = kind == .failed ? BearyColors.destructiveText : BearyColors.gray", SEAM)
        self.assertRegex(SEAM, r"string: text,\s+attributes: \[\.foregroundColor: textColor,")
        self.assertRegex(SEAM, r'string: "● ",\s+attributes: \[\.foregroundColor: Self.dotColor,')
        self.assertIn("var dotColor: UIColor { BearyColors.seamDot }", SEAM)
        self.assertIn("var failColor: UIColor { BearyColors.seamFail }", SEAM)
        self.assertIn("kind == .failed ? Self.failColor : Self.baseColor", SEAM)

    def test_palette_on_timeline_background(self):
        timeline = (APP / "BearyTimelineViewController.swift").read_text(encoding="utf-8")
        self.assertIn("tv.backgroundColor = BearyColors.bg", timeline)
        self.assertIn("view.backgroundColor = BearyColors.bg", timeline)
        self.assertIn("BearyColors.bg.resolvedColor(with: traitCollection)", SEAM)
        self.assertIn("backdrop.isHidden = textOnly", SEAM)
        self.assertIn("t.accessibilityContrast == .high", token("gray"))
        self.assertIn("t.accessibilityContrast == .high, t.userInterfaceStyle != .dark", token("destructiveText"))
        self.assertIn(": .white", token("bg"))
        gray = [float(v) for v in re.findall(r"UIColor\(white: ([\d.]+), alpha: 1\)", token("gray"))]
        self.assertEqual(len(gray), 4)  # high dark/light, then standard dark/light
        high_light, dark_red, light_red = rgb_values("destructiveText")
        dark_bg, = rgb_values("bg")
        for dark, bg in [(False, (1., 1., 1.)), (True, dark_bg)]:
            for high in (False, True):
                secondary = (gray[(0 if high else 2) + (0 if dark else 1)],) * 3
                error = dark_red if dark else (high_light if high else light_red)
                for role, color in [("status", secondary), ("failed", error)]:
                    with self.subTest(dark=dark, high=high, role=role):
                        self.assertGreaterEqual(contrast(color, bg), 4.5)


if __name__ == "__main__":
    unittest.main()
