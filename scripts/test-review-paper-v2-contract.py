#!/usr/bin/env python3
"""Source contracts for approved V2. Native layout/touch/AX requires simulator or device."""
from pathlib import Path
import unittest
ROOT=Path(__file__).resolve().parents[1]/"ios/App/App"
def read(name):return (ROOT/name).read_text()
def section(src,start,end): return src.split(start,1)[1].split(end,1)[0]

class PaperV2(unittest.TestCase):
    def test_single_canvas_with_spacing(self):
        card=section(read("BearyProfilePersonalModules.swift"),"final class BearyProfilePersonalModulesCard","static func statValueLabel")
        self.assertIn("backgroundColor = .clear",card)
        self.assertIn("contentStack.spacing = BearySpace.md".replace("contentStack","stack"),card)
        self.assertNotIn("BearyDividerView",card)
        self.assertIn("stackValue.spacing = BearySpace.xxxl",read("BearyProfileViewController.swift"))
        layout=read("BearyProfileViewControllerLayout.swift")
        self.assertIn("let columnWidth = max(footerWidth - 2 * reviewSectionInset, 0)",layout)
        self.assertIn("mapEntryRow.frame = CGRect(x: columnX",layout)
        self.assertIn("totalHeight + BearySpace.xxxl",layout)

    def test_stats_localized_numeric_hierarchy(self):
        source=read("BearyProfileViewControllerStats.swift")
        self.assertIn("reviewMetricFont(primary: primary)",source)
        self.assertIn("styleReviewMetrics()",source)
        self.assertIn("NSRange(range, in: text)",source)
        self.assertIn("isAccessibilityCategory",read("BearyProfileViewControllerModules.swift"))

    def test_annual_entry_only(self):
        for fn in ("BearyProfileViewController.swift","BearyProfileViewControllerModules.swift","BearyProfileViewControllerRandom.swift"):
            self.assertNotIn("yearPhotoViews",read(fn))
        route=section(read("BearyProfileViewControllerRandom.swift"),"func renderYear(visible:","\n}")
        self.assertIn("yearSummaryLabel.text",route)
        self.assertNotIn("bearySetImage",route)
        self.assertIn("yearCard.addGestureRecognizer",read("BearyProfileViewControllerModules.swift"))

    def test_memory_actions_and_only_exact_duplicate(self):
        modules=read("BearyProfileViewControllerModules.swift")
        self.assertIn("randomCard.setHeaderAction(randomShuffleButton)",modules)
        self.assertIn("randomShuffleButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)",modules)
        self.assertIn("randomShuffleButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998()",modules)
        random=read("BearyProfileViewControllerRandom.swift")
        self.assertIn('(entry.content ?? "").trimmed == randomTitle',random)
        self.assertIn("randomBodyGIFOverlay.clear()",random)
        self.assertIn("duplicateBody ? \"\" : body.string",random)

    def test_unmodified_photo_grid(self):
        photos=read("BearyProfileViewControllerPhotos.swift")
        self.assertIn("for rowIndex in 0..<2",photos)
        self.assertIn("for colIndex in 0..<3",photos)
        self.assertIn("photosWallButtonTapped",photos)

    def test_month_matrix_date_and_hit_mapping(self):
        heat=read("BearyHeatmapView.swift")
        self.assertIn("isPaperEmbedded && scope == .month ? 12 : 8",heat)
        self.assertIn("if isPaperEmbedded && scope == .month && monthsList.count == 1 { return 0 }",heat)
        self.assertIn("day = row * columnsPerRow + column + 1",heat)
        self.assertIn("let row = (day - 1) / columnsPerRow",heat)
        for columns in (8,12):
            for elapsed in range(1,32):
                rows=max(1,min(4,(elapsed+columns-1)//columns))
                self.assertGreaterEqual(rows*columns,elapsed)
                for day in range(1,elapsed+1):
                    r,c=divmod(day-1,columns)
                    self.assertLess(r,rows)
                    self.assertEqual(r*columns+c+1,day)

if __name__=="__main__":unittest.main()
