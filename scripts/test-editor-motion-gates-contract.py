"""Static regression contracts for app-owned feedback and motion entry points."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (APP / (name + ".swift")).read_text(encoding="utf-8")


class MotionGates(unittest.TestCase):
    def test_haptics_switch_to_editor(self):
        self.assertIn("BearyHaptics.setEnabled(sender.isOn)", source("BearySettingsViewControllerGeneral"))
        helper = source("BearyNativeHelpers")
        for action in ("selection", "stickerImpact"):
            body = helper.split("static func " + action + "(", 1)[1].split("\n    }", 1)[0]
            self.assertIn("guard isEnabled else { return }", body)
        stickers = source("BearyStickers")
        toolbar = source("BearyToolbarOrganizer")
        self.assertNotIn("FeedbackGenerator", stickers + toolbar)
        self.assertEqual(toolbar.count("BearyHaptics.selection()"), 2)
        self.assertIn("BearyHaptics.selection()", stickers)
        self.assertIn("stickerImpact(style: .soft, intensity: 0.45)", stickers)
        self.assertIn("stickerImpact(style: .light, intensity: 0.35)", stickers)

    def test_parallax_stops_and_can_resume(self):
        self.assertIn("paper.setSceneVisible(", source("BearyToday"))
        self.assertIn("picture.visible = visible", source("TodayPaper"))
        self.assertIn("configure(theme: theme, parallax: true)", source("BearyDiaryBookCoverView"))
        for name, owners in (("BearyFestivalWallpaperView", 1), ("BearyProfileCoverView", 2),
                             ("QuietLandscape", 1)):
            with self.subTest(name=name):
                code = source(name)
                self.assertEqual(code.count("BearyMotion.persistentAnimationGateNotifications"), owners)
                start = code.index("motion.startDeviceMotionUpdates")
                policy = code[:start].rsplit("private func refresh()", 1)[1]
                self.assertIn("BearyMotion.allowsPersistentAnimation", policy)
                if owners == 2:
                    activity = code.split("private func refreshActivity()", 1)[1].split("\n    }", 1)[0]
                    self.assertIn("BearyMotion.allowsPersistentAnimation", activity)
                if name == "QuietLandscape":
                    self.assertIn("motion.stopDeviceMotionUpdates()", policy)
                    self.assertIn("recenter()", policy)
                else:
                    self.assertIn("stop()", policy)
                    self.assertIn("motion.stopDeviceMotionUpdates()", code)
                self.assertIn("link?.invalidate()", code)

if __name__ == "__main__":
    unittest.main()
