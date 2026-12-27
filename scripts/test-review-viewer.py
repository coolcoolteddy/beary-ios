#!/usr/bin/env python3
"""Read the scoped hooks and the native viewer reuse contracts. No UI launched."""
from pathlib import Path
app = Path(__file__).resolve().parents[1] / "ios/App/App"
def read(name):
    return (app / ("Beary"+name+".swift")).read_text("utf8")
viewer = "EntryImageViewerViewController"
c = read("ReviewPhotoChrome")
for token in ("viewer.profileID(", "viewer.reviewPhotoRead?(id)", "row.id == id.entryId", "row.isContentExposable",
              "viewer.profileIsCurrent", "viewer.navigate(direction:", "viewer.dismissScrimView.backgroundColor = BearyReviewPaper.page",
              "name.text = nil", "date.text = nil", "link.heightAnchor.constraint(equalToConstant: 44)"):
    assert token in c, token
assert "BearyReviewViewerPolicy.clearOverlay(region)" in c and "region.backgroundColor = BearyReviewPaper" not in c
assert "viewer.loadingSpinner.setBright(false)" in c and read(viewer+"Load").count("BearyReviewViewerPolicy.bright(") == 2
assert "case .more:" in c and "viewer.hasMorePages || viewer.isRequestingMorePages" in c
assert "row.content" not in c and "BearyImageLoader" not in c
assert "reviewPhotoRead != nil && profilePages != nil && hasViewEntry" in read(viewer)
assert "reviewPhotoChrome?.clear()" in read(viewer+"Pages")
assert "reviewPhotoChrome?.update()" in read(viewer+"UI")
assert "views += paper.views" in read(viewer+"Dismiss")
assert "reviewPhotoChrome?.owns(point)" in read(viewer+"Gestures")
for surface,proof in [("ProfilePhotosViewControllerLightbox","return self.currentPhotoEntry(id)"),
                      ("ProfileViewControllerPhotos","self.photoSource?.proof?.entry(projection.items[index].entry)")]:
    code = read(surface).split("viewer.reviewPhotoRead = ",1)[1].split("viewer.dismissOriginKeyProvider",1)[0]
    assert "source.isCurrent" in code and proof in code
print("Original native viewer, scoped read and revocation, chrome gesture hooks OK.")
