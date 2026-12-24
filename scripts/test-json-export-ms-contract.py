#!/usr/bin/env python3
"""Typed milliseconds source contract for JSON export, no user data."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"

class JSONExportMillisecondsContract(unittest.TestCase):
    def test_known_diary_milliseconds_are_not_reinterpreted_as_seconds(self):
        helper = (ROOT / "BearySettingsAccountText.swift").read_text()
        account = helper.split("static func isoString(ms:", 1)[1].split("/// 网页 loadSessions", 1)[0]
        self.assertIn("BearyFormatters.diaryISO8601String(milliseconds: ms)", account)
        self.assertNotIn("1000000000000", account)
        shared = (ROOT / "BearyJSON.swift").read_text()
        format_body = shared.split("static func diaryISO8601String(milliseconds:", 1)[1].split("/// 千分位整数", 1)[0]
        self.assertIn("Date(millisecondsSince1970: value)", format_body)
        self.assertNotIn("* 1000", format_body)
        export = (ROOT / "BearySettingsViewControllerExport.swift").read_text()
        for name in ("entry.archivedAt", "entry.faceLockedAt", "entry.pinnedAt", "quote.createdAt",
                     "entry.updatedAt", "entry.publishedAt", "entry.createdAt", "entry.publishAt", "entry.editDeadline"):
            self.assertIn("BearyAccountText.isoString(ms: " + name + ")", export)

if __name__ == "__main__":
    unittest.main()
