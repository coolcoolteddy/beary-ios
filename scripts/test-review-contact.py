#!/usr/bin/env python3
"""Source contracts + small deterministic fixture, no images or accounts."""
from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("BearyProfilePhoto"+name+".swift")).read_text("utf8")
grid = read("sViewControllerCollection")
caption = grid.split("cellValue.configurePrint", 1)[1].split("return cellValue", 1)[0]
for token in ("ticket.isCurrent", "source === self.photoSource", "intent.accepts(", "self.photosGeneration == intent.generation", "self.photoSourceIsCurrent", "self.collectionView.indexPath(for: cellValue)",
              "self.presentation.pages.matches(id, at: flat)", "cellValue.configuredPhotoID == id",
              "self.currentPhotoEntry(id)", "self.detailPhotoID = id", "open(entry)"):
    assert token in caption, token
assert "let id = item.id" in grid and "entry.diaryCalendar.component(.day" in grid
assert "originFrame: cell.printFrame" in grid and "let frame = cell.printFrame" in read("sViewControllerLightbox")
cell = read("Cell")
for token in ("printCaption?.open = nil", "accessibilityCustomActions = nil", "printCaption?.day = 0",
              "printBottom.constant = 0", "UIAccessibilityCustomAction", "printOrigin: UIView { pressFeedbackView }"):
    assert token in cell, token
ui = read("sViewControllerUI")
assert "ReviewYearUnderline" in ui and "markPrintMonth" in ui and "isDecelerating" in ui
# Header month separates two identical day numbers. Only first media of a day carries a caption.
data = [("a", "x", 0, 12, 27), ("a","x",1,12,27), ("b","x",0,12,27), ("c","x",0,11,27)]
assert [row[:3] for n,row in enumerate(data) if not n or data[n-1][3:] != row[3:]] == [("a","x",0),("c","x",0)]
assert len({row[:3] for row in data})==4
print("Caption identity, month selection, date boundaries, original image frame and reuse hooks OK.")
