#!/usr/bin/env python3
"""Source wiring plus synthetic width cases. UIKit constraint solving runs on Mac."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parent.parent / "ios/App/App"

class BookColumnContract(unittest.TestCase):
    def test_shared_breakpoint_and_compatible_anchors(self):
        book = (APP / "BearyDiaryBookEntriesViewController.swift").read_text()
        common = (APP / "BearyNativeCommon.swift").read_text()
        body = book.split("override func viewDidLoad()", 1)[1].split("private func installBatchSelect()", 1)[0]
        self.assertIn("tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor)", body)
        self.assertIn("tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor)", body)
        self.assertNotIn("tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor)", body)
        self.assertNotIn("tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor)", body)
        self.assertIn("colWidth.priority = UILayoutPriority(999)", body)
        self.assertIn("lessThanOrEqualToConstant: BearyDesktop.columnWidth", body)
        self.assertIn("colCap.isActive = BearyDesktop.isWide(view.bounds.width)", body)
        self.assertIn("headerView.widthAnchor.constraint(equalTo: tableView.widthAnchor)", body)
        self.assertIn("headerView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor)", body)
        self.assertIn("colCapConstraint?.isActive = wantColCap", book)
        self.assertIn("width >= 821", common)
        self.assertIn("columnWidth: CGFloat = 600", common)

    def test_synthetic_resize_geometry(self):
        def width(pane, pad):
            return min(pane, 600) if pad and pane >= 821 else pane
        for pane, pad, expected in [(320, False, 320), (844, False, 844), (600, True, 600),
                                    (820, True, 820), (821, True, 600), (1024, True, 600),
                                    (820, True, 820)]:
            self.assertEqual(width(pane, pad), expected)
            x = (pane - expected) / 2
            self.assertGreaterEqual(x, 0)
            self.assertLessEqual(x + expected, pane)

if __name__ == "__main__":
    unittest.main()
