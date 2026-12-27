#!/usr/bin/env python3
"""User-approved 16pt continuous corners for settings row-group cards only."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"

def source(name):
    return (APP / (name + ".swift")).read_text(encoding="utf8")

def block(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]

class SettingsGroupedCorners(unittest.TestCase):
    def test_semantic_factory_does_not_change_single_cards(self):
        tokens = source("BearyColors")
        self.assertIn("static let single: CGFloat = 12", tokens)
        self.assertIn("static let groupedCard: CGFloat = 16", tokens)
        ui = source("BearySettingsUI")
        self.assertIn("static func makeGroupedCardView()", ui)
        card = block(ui, "static func makeCardView(cornerRadius: CGFloat = BearyCorners.single)", "static func makeGroupedCardView()")
        for contract in ("card.backgroundColor = BearyColors.surface1", "card.layer.borderWidth = 0", "card.layer.cornerRadius = cornerRadius", "card.clipsToBounds = true"):
            self.assertIn(contract, card)
        self.assertNotIn("cornerCurve", card)
        grouped = block(ui, "static func makeGroupedCardView()", "static func makeGroupCard(")
        self.assertIn("makeCardView(cornerRadius: BearyCorners.groupedCard)", grouped)
        self.assertIn("card.layer.cornerCurve = .continuous", grouped)

    def test_group_and_disclosure_share_factory_and_preserve_rows(self):
        ui = source("BearySettingsUI")
        group = block(ui, "static func makeGroupCard(", "static func appendGroupRows(")
        self.assertIn("let card = makeGroupedCardView()", group)
        self.assertIn("appendGroupRows(to: stack, rows: rows, repinCoverButtons: repinCoverButtons)", group)
        layout = source("BearySettingsViewControllerLayout")
        disclosure = block(layout, "func makeDisclosureCard(", "func setDisclosureExpanded(")
        self.assertIn("let card = BearySettingsUI.makeGroupedCardView()", disclosure)
        for contract in ("appendGroupRows(to: bodyStack, rows: rows, repinCoverButtons: true)", "headerButton.accessibilityLabel = title", "headerButton.leadingAnchor.constraint(equalTo: headerWrap.leadingAnchor)", "headerButton.trailingAnchor.constraint(equalTo: headerWrap.trailingAnchor)"):
            self.assertIn(contract, disclosure)
        self.assertIn("wrap.layer.cornerRadius = BearyCorners.single", layout)

    def test_same_semantic_manual_cards_and_standalone_exclusions(self):
        storage = source("BearySettingsSubpages2")
        self.assertIn("let topCard = BearySettingsUI.makeGroupedCardView()", storage)
        self.assertIn("clearButton.layer.cornerRadius = BearyCorners.single", storage)
        self.assertIn("let quoteBlock = BearySettingsUI.makeGroupedCardView()", source("BearyMCPSettingsViewController"))
        self.assertIn("private let sampleCard = BearySettingsUI.makeCardView()", source("BearyDiaryImportPreviewViewController"))
        self.assertIn("let card = BearySettingsUI.makeCardView()", source("BearyPlusBenefitsViewController"))
        self.assertIn("private let cardView = BearySettingsUI.makeCardView()", source("BearyDiaryVaultSheetViewController"))
        self.assertIn("cardView.layer.cornerRadius = BearyCorners.groupedCard", source("BearyDiaryVaultSheetViewController"))
        self.assertEqual(source("BearyFeedbackViewController").count("BearySettingsUI.makeCardView()"), 4)

if __name__ == "__main__":
    unittest.main()
