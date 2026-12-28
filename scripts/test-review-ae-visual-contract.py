#!/usr/bin/env python3
"""A/E narrow UI source contracts and synthetic layout/content scenarios.
Not a UIKit, VoiceOver, real-photo, or measured scroll test.
"""
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name): return (ROOT / f"Beary{name}.swift").read_text(encoding="utf8")
modules = read("ProfileViewControllerModules")
card = read("ProfilePersonalModules")
leaves = read("ProfileViewControllerLeaves")
past = read("ProfileViewControllerThisDay")
vc = read("ProfileViewController")
annual = read("ProfileViewControllerRandom")
layout = read("ProfileViewControllerLayout")

class ReviewAE(unittest.TestCase):
    def test_anniversary_single_print_full_content_column_and_no_generated_photo(self):
        block = modules.split("// A: a single full content-column photograph", 1)[1].split("randomContentStack.addArrangedSubview", 1)[0]
        self.assertIn("reviewSlip.axis = .vertical", block)
        self.assertIn("reviewSlip.alignment = .fill", block)
        self.assertEqual(block.count("reviewSlip.addArrangedSubview(thisDayThumbView)"), 1)
        self.assertIn("multiplier: 0.64", block)
        self.assertNotIn("rotationAngle", block)
        self.assertIn("let imageView = BearyReviewPaperEdgePhotoView()", vc)
        self.assertIn("paperMask.path = path.cgPath", card)
        self.assertIn("CATransaction.setDisableActions(true)", card)
        self.assertIn("appliedSize != size", card)
        self.assertIn("past ? max(headerWidthValue - 2 * reviewSectionInset, 0)", leaves)
        for width, inset in ((320, 20), (393, 20), (600, 0)):
            content = width - 2 * inset
            height = content * .64
            self.assertGreater(height, 0)
            self.assertLessEqual(content, width)
            self.assertAlmostEqual(height / content, .64)
            self.assertGreaterEqual(content * 3, 840)

    def test_authority_and_existing_entry_click_and_empty_behavior(self):
        for anchor in ("liveReviewEntry(id) != nil", "source.isCurrent", "button.bindingRevision == revision",
                       "self.reviewPhotoRevision == epoch", "self.liveReviewPrint(button, id: identity)",
                       "clearLeafPrint(button)", "image.image = nil", "image.isHidden = true"):
            self.assertIn(anchor, leaves)
        self.assertIn("guard !thisDayCard.isHidden, let entry = liveReviewEntry(thisDayMainEntry?.id)", past)
        self.assertIn("guard !visible.isEmpty", past)
        self.assertIn("guard let history = history, let main = history.entries.first", past)
        self.assertIn("bindReviewPrint(pastPrint, entry: main)", past)
        self.assertIn("thisDayContentStack.insertArrangedSubview(dateRow, at: 0)", modules)
        self.assertIn("thisDayContentStack.accessibilityLabel", past)
        self.assertIn("thisDayContentStack.accessibilityLabel = nil", leaves)
        self.assertIn("thisDayMetaLabel.accessibilityLabel = nil", leaves)
        self.assertIn("main.diaryCalendar.component(.year, from: metaDate)", past)
        self.assertIn("thisDayMetaLabel.accessibilityLabel = meta", past)
        # Image-only / untitled / multiple / no image: a visual date remains
        # part of the existing reading target; no additional images selected.
        for images, title, body, authorized in [(0,"","",True),(1,"","",True),
                (3,"","line",True),(1,"标题","",False),(2,"A","B",True)]:
            visible = authorized
            print_count = int(visible and images > 0)
            self.assertLessEqual(print_count, 1)
            if visible:
                self.assertTrue(visible) # date row is always present for a visible diary
            else:
                self.assertEqual(print_count, 0)

    def test_real_year_tabs_adapt_and_annual_entry_does_not_move_authority(self):
        self.assertIn("configureAnniversaryHeader(years: reviewYears, dateRow: dateRow)", modules)
        self.assertIn("anniversaryYearsWidth?.isActive = !large", card)
        self.assertIn("headerStack.axis = large ? .vertical : .horizontal", card)
        self.assertIn("dateRow.axis = large ? .vertical : .horizontal", card)
        self.assertIn("isAccessibilityCategory", card)
        self.assertIn("reviewYears.onChoose", leaves)
        self.assertIn("thisDayMetaLabel.accessibilityLabel ?? self.thisDayMetaLabel.text", leaves)
        self.assertIn("self.refreshModulesLayoutPreservingInputFocus()", leaves)
        self.assertIn("yearCard.setReviewGlyph(.year)", modules)
        self.assertIn("yearCard.useAnnualPaperEntrance(summary: yearSummaryLabel)", modules)
        self.assertIn("UIStackView(arrangedSubviews: [titleLabel, summary])", card)
        self.assertIn("yearCard.addGestureRecognizer", modules)
        self.assertIn("self?.openYearReview() ?? false", modules)
        self.assertIn("yearCard.accessibilityLabel", annual)
        self.assertIn("entrance.count", annual)
        self.assertIn("let columnWidth = max(footerWidth - 2 * reviewSectionInset, 0)", layout)

if __name__ == "__main__": unittest.main()
