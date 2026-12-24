#!/usr/bin/env python3
"""Pin source wiring for the adaptive text-height fix; UIKit regression probe runs on Mac."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parent.parent / "ios/App/App"

class AdaptiveSheetRowsContract(unittest.TestCase):
    def test_quote_height_and_corner_follow_current_font(self):
        source = (APP / "BearyComposerPickers.swift").read_text()
        self.assertIn("searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.inlineRowHeight)", source)
        self.assertNotIn("searchField.heightAnchor.constraint(equalToConstant: 44)", source)
        self.assertIn("lineHeights: [font.lineHeight]", source)
        self.assertIn("searchHeightConstraint.constant = height", source)
        self.assertIn("searchField.layer.cornerRadius = searchField.bounds.height / 2", source)
        self.assertIn("searchField.attributedPlaceholder = updated", source)
        self.assertIn("refreshSearchCapsuleGeometry()", source)

    def test_snapshot_row_and_sheet_share_actual_metric(self):
        source = (APP / "BearySnapshotListViewController.swift").read_text()
        apply = source.split("private func applyRowMetrics()", 1)[1].split("}", 1)[0]
        self.assertIn("tableView.rowHeight = height", apply)
        self.assertIn("tableView.estimatedRowHeight = height", apply)
        trait = source.split("override func traitCollectionDidChange", 1)[1].split("func updatePreferredContentSize", 1)[0]
        self.assertLess(trait.index("applyRowMetrics()"), trait.index("tableView.reloadData()"))
        self.assertLess(trait.index("tableView.reloadData()"), trait.index("updateTableHeight()"))
        self.assertIn("tableView.rectForRow(at: anchor)", trait)
        self.assertIn("CGFloat(min(snapshots.count, Self.maxVisibleRows)) * tableView.rowHeight", source)
        self.assertIn("maxVisibleRows = 6", source)
        self.assertIn("BearySheetSizing.adaptiveRowHeight(", source)

if __name__ == "__main__":
    unittest.main()
