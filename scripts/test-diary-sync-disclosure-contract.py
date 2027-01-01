"""Offline source check: sync scope is visible before opt-in, without conflating transcription."""
import json
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


class SyncDisclosure(unittest.TestCase):
    def test_explain_before_either_switch(self):
        text = (APP / "BearySyncSettingsViewController.swift").read_text(encoding="utf-8")
        section = text.split("private func renderContent(conflictCount:", 1)[1]
        for key in ('"settings.sync.footnote"', '"settings.sync.device_only_footnote"'):
            self.assertEqual(section.count(key), 1)
            self.assertLess(section.index(key), section.index("contentStack.addArrangedSubview(footnote)"))
        for target in ("let (iCloudRow,", "contentStack.addArrangedSubview(lanSection.sectionView)"):
            self.assertLess(section.index("contentStack.addArrangedSubview(footnote)"), section.index(target))

    def test_scope_and_exclusions_in_both_languages(self):
        catalog = json.loads((APP / "Localizable.xcstrings").read_text(encoding="utf-8"))["strings"]
        for lang, requirements, exclusions, invalid in (
            ("zh-Hans", ("评论", "批注", "录音", "云端转文字", "另行同意"),
             ("不会同步", "不包含", "普通导出", "备份"), "请先导出备份"),
            ("en", ("comments", "annotations", "recordings", "transcription", "separate consent"),
             ("excluded from sync", "ordinary exports", "backups"), "export a backup before"),
        ):
            with self.subTest(language=lang):
                def copy(key):
                    return catalog["settings.sync." + key]["localizations"][lang]["stringUnit"]["value"]
                for word in requirements:
                    self.assertIn(word, copy("footnote"))
                local = copy("device_only_footnote")
                for word in exclusions:
                    self.assertIn(word, local)
                self.assertNotIn(invalid, local.lower())


if __name__ == "__main__":
    unittest.main()
