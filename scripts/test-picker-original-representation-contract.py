#!/usr/bin/env python3
"""Every PHPicker entry point is classified: originals stay original.

PHPickerConfiguration defaults to .automatic, which lets the system hand
back a transcoded representation (JPEG instead of HEIC, HDR gain map
dropped). Anything that feeds the diary media pipeline as an "original"
must pin preferredAssetRepresentationMode = .current before the picker is
built. Entries that always crop/re-encode downstream are exempt, with the
reason recorded here. A new picker site fails this check until it is
classified in one of the two tables below.
"""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App"

# Diary media pipeline (original bytes are kept): .current is required.
REQUIRED_CURRENT = {
    "ios/App/App/BearyStickers.swift": "local sticker subject input",
    "ios/App/App/BearyComposerCrop.swift":
        "diary image/live-photo/video picker, bytes stored as .orig",
    "ios/App/App/BearyComposerMedia.swift":
        "diary video retry picker, replacement kept as original",
    "ios/App/App/BearyPlantOnboardingViewController.swift":
        "onboarding diary photo, preparePickedPhoto keeps original/HDR bytes",
    "ios/App/App/BearyFeedbackViewController.swift":
        "feedback attachments, original representation already pinned",
}

# Always cropped and/or re-encoded downstream, never kept as an original,
# so a transcoded hand-off loses nothing the pipeline would have kept.
EXEMPT = {
    "ios/App/App/BearyDetailViewControllerComments.swift":
        "comment image is re-encoded to long-edge 1600 JPEG before storing",
    "ios/App/App/BearyDiaryBookEditViewController.swift":
        "book cover is cropped 1:1 and resized to 512px JPEG",
    "ios/App/App/BearyEditProfileViewControllerActions.swift":
        "profile avatar is cropped 1:1 before upload",
    "ios/App/App/BearyPeople.swift":
        "person avatar is re-encoded via BearyPickedPortrait.jpeg",
}

CONFIG = re.compile(r"\b(?:var|let)\s+(\w+)\s*=\s*PHPickerConfiguration\s*\(")


def picker_sites():
    """Yield (relative path, variable name, source after the config line)."""
    for path in sorted(APP.rglob("*.swift")):
        source = path.read_text(encoding="utf-8")
        for match in CONFIG.finditer(source):
            yield path.relative_to(ROOT).as_posix(), match.group(1), source[match.end():]


class PickerOriginalRepresentationTests(unittest.TestCase):
    def test_every_picker_site_is_classified(self):
        found = {}
        for rel, _var, _rest in picker_sites():
            found[rel] = found.get(rel, 0) + 1
        expected = {rel: 1 for rel in {**REQUIRED_CURRENT, **EXEMPT}}
        self.assertEqual(
            found, expected,
            "unclassified or moved PHPickerConfiguration site; classify it in "
            "REQUIRED_CURRENT (diary originals) or EXEMPT (crop/re-encode) "
            "in scripts/test-picker-original-representation-contract.py")

    def test_diary_pickers_pin_current_representation(self):
        for rel, var, rest in picker_sites():
            if rel not in REQUIRED_CURRENT:
                continue
            built = rest.split(f"PHPickerViewController(configuration: {var})", 1)
            self.assertEqual(len(built), 2, f"{rel}: picker not built from {var}")
            self.assertIn(
                f"{var}.preferredAssetRepresentationMode = .current", built[0],
                f"{rel}: {REQUIRED_CURRENT[rel]}; .automatic may transcode "
                "and drop HDR before the original bytes are stored")


if __name__ == "__main__":
    unittest.main()
