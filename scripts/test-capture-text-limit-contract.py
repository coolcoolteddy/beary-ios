#!/usr/bin/env python3
"""Read-only source contract; no live extension or user capture."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App"
QUEUE = (ROOT / "App/BearyCaptureQueue.swift").read_text()
INTENT = (ROOT / "App/BearyCaptureIntents.swift").read_text()
SHARE = (ROOT / "BearyShareExtension/ShareViewController.swift").read_text()


class CaptureLimitContract(unittest.TestCase):
    def test_over_limit_returns_nil_before_write(self):
        entry = QUEUE.split("static func enqueueText(", 1)[1].split("static func enqueueURL(", 1)[0]
        self.assertLess(entry.index("text.count <= maxTextCount"), entry.index("let item ="))
        self.assertNotIn("prefix(maxTextCount)", entry)

    def test_callers_preserve_existing_failure_and_no_success(self):
        intent = INTENT.split("struct BearyCaptureTextIntent", 1)[1].split("struct BearyCaptureVoiceIntent", 1)[0]
        self.assertLess(intent.index('LocalizedStringResource("capture.intent.failed")'),
                        intent.index("BearyCaptureRequest.mark(.prefill)"))
        share = SHARE.split("@objc private func saveTapped()", 1)[1]
        self.assertIn('saved = BearyCaptureQueue.enqueueText(text, source: "share") != nil', share)
        self.assertIn("if saved {", share)
        self.assertIn('showStatus(NSLocalizedString("capture.share.failed"', share)


if __name__ == '__main__':
    unittest.main()
