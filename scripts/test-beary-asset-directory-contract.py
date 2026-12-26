"""Run the real asset checker against synthetic Swift sources and catalogs."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

CHECKER = Path(__file__).with_name("check-beary-assets.py")
DIRECTORY = 'let dir = root.appendingPathComponent("beary-people-avatars", isDirectory: true)'
NAME = "beary-people-avatars"


class DirectoryLiteralContract(unittest.TestCase):
    def check(self, swift, *, target_asset=None):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "Swift"
            catalog = root / "Assets.xcassets"
            source.mkdir()
            catalog.mkdir()
            (source / "BearyComposerViewController.swift").write_text(
                'let weatherOrder: [String] = ["sun"]\n', encoding="utf-8")
            (source / "BearyEmotePickerSheet.swift").write_text(
                'static let all: [String] = ["moon"]\n', encoding="utf-8")
            (source / "Fixture.swift").write_text(swift, encoding="utf-8")

            def make_asset(name, complete=True):
                item = catalog / (name + ".imageset")
                item.mkdir()
                (item / "Contents.json").write_text(json.dumps({"images": [{"filename": "fixture.png"}]}))
                if complete:
                    # Test-only marker; the checker validates file existence.
                    (item / "fixture.png").write_bytes(b"synthetic fixture")

            for name in ("emote_moon", "emote_moon_dark", "icon_wx_sun"):
                make_asset(name)
            if target_asset is not None:
                make_asset(NAME, complete=target_asset)
            return subprocess.run([sys.executable, str(CHECKER), "--swift-dir", str(source),
                                   "--xcassets", str(catalog)], capture_output=True, text=True)

    def test_explicit_directory_needs_no_image(self):
        for source in (DIRECTORY, 'let dir = root.appendingPathComponent(\n  "beary-people-avatars",\n  isDirectory: true\n)'):
            with self.subTest(source=source):
                result = self.check(source)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertNotIn("MISSING", result.stdout)

    def test_same_name_used_as_image_still_requires_actual_asset(self):
        for use in (f'UIImage(named: "{NAME}")', f'BearyIconImages.image(named: "{NAME}")',
                    f'let imageName = "{NAME}"\nUIImage(named: imageName)'):
            with self.subTest(use=use):
                result = self.check(DIRECTORY + "\n" + use)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(f"- {NAME}  (literal in Fixture.swift)", result.stdout)
                self.assertIn("MISSING asset sets", result.stdout)

    def test_only_explicit_true_directory_flag_is_excluded(self):
        for flag in ("false", "isFolder"):
            result = self.check(f'root.appendingPathComponent("{NAME}", isDirectory: {flag})')
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn(f"- {NAME}", result.stdout)
        result = self.check(f'root.appendingPathComponent("{NAME}")')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)

    def test_non_beary_asset_patterns_remain_checked(self):
        result = self.check('root.appendingPathComponent("icon_absent", isDirectory: true)')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("- icon_absent", result.stdout)

    def test_present_image_and_broken_image_are_not_conflated(self):
        source = DIRECTORY + f'\nUIImage(named: "{NAME}")'
        valid = self.check(source, target_asset=True)
        self.assertEqual(valid.returncode, 0, valid.stdout + valid.stderr)
        broken = self.check(source, target_asset=False)
        self.assertEqual(broken.returncode, 1, broken.stdout + broken.stderr)
        self.assertIn("BROKEN asset sets", broken.stdout)
        self.assertIn(f"- {NAME}", broken.stdout)


if __name__ == "__main__":
    unittest.main()
