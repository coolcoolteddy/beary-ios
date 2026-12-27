#!/usr/bin/env python3
"""The hostless XCTest target tests the capacity and binding. Check their actual UI wiring here."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"


def composer(part):
    return (APP / f"BearyComposer{part}.swift").read_text(encoding="utf-8")


CROP, TEXT, MEDIA = map(composer, ("Crop", "Text", "Media"))
OPEN = CROP.split("func didTapAddImage()", 1)[1].split("func didTapCamera()", 1)[0]
PICK = CROP.split("func picker(_ picker: PHPickerViewController", 1)[1].split("func startUpload(", 1)[0]


class AlbumPickerTests(unittest.TestCase):
    def ordered(self, source, *needles):
        for needle in needles:
            self.assertIn(needle, source)
            source = source.split(needle, 1)[1]

    def test_toolbar_shortcut_and_camera_fallback_use_same_guarded_picker(self):
        self.assertIn("#selector(didTapAddImage)", composer("Toolbar"))
        self.assertIn('case "photo": didTapAddImage()', MEDIA)
        self.assertIn("self?.didTapAddImage()", CROP.split("func presentCameraDeniedSheet()", 1)[1])
        self.ordered(OPEN, "presentedViewController == nil", "!isPublishOriginMismatch()",
                     "currentVideoPickerPresentation(includeLocalPreviewScope: true)",
                     "guard presentation.localPreviewScope != nil", "let capacity = albumPickerCapacity",
                     "guard let selection = capacity.selection", "timeline.toast.max_images", "return",
                     "config.selectionLimit = selection.limit", "config.selection = .ordered",
                     "PHPickerViewController(configuration: config)", "picker.delegate = self",
                     "bind(controller: ObjectIdentifier(picker), scope: presentation, albumCapacity: capacity)",
                     "present(picker,")
        self.assertEqual(OPEN.count("config.selectionLimit"), 1)
        self.assertIn("case .videos: config.filter = .videos", OPEN)
        self.assertIn("case .photos: config.filter = .any(of: [.images, .livePhotos])", OPEN)
        self.assertIn("case .mixed: config.filter = .any(of: [.images, .livePhotos, .videos])", OPEN)

    def test_no_truncation_or_inline_count_and_placeholders_count_immediately(self):
        self.assertIn("static let maxImages = 9", composer("ViewController"))
        self.assertIn("imageCount: imageItems.count, maxImages: Self.maxImages, hasVideo: videoItem != nil", TEXT)
        restore = composer("Draft").split("var seenImageKeys =", 1)[1].split("insertImageItem(item)", 1)[0]
        self.ordered(restore, "for key in entry.images ?? []", "BearyGIF.isInlineImageKey", "seenImageKeys.insert")
        self.assertNotIn("maxImages", restore)
        self.assertNotIn("prefix(", restore)
        insert = TEXT.split("func insertImageItem(", 1)[1].split("imageItems.append(item)", 1)
        self.assertEqual(len(insert), 2)
        self.assertNotIn("albumPickerCapacity", insert[0])

    def test_cancel_single_use_scope_and_replacement_precede_mixed_routing(self):
        self.ordered(PICK, "guard !results.isEmpty", "cancelVideoPicker(picker)", "return",
                     "videoPickerBinding.albumCapacity(for: ObjectIdentifier(picker))",
                     "consumeVideoPicker(picker)", "pickerPreviewScope == currentPickerPreviewScope()",
                     "if presentation.replacementItem != nil", "handleVideoPickerResult(", "return",
                     "guard var budget = initialCapacity", "for result in results")
        consume = MEDIA.split("func consumeVideoPicker(", 1)[1].split("func cancelVideoPicker(", 1)[0]
        self.ordered(consume, "editDocumentClearIsCurrent", "take(controller: ObjectIdentifier(controller))",
                     "!isPublishing", "!isPublishOriginMismatch()", "currentVideoPickerPresentation(",
                     "== presentation", "return presentation")

    def test_excess_photos_do_not_hide_a_later_video_or_load_a_provider(self):
        loop = PICK.split("for result in results", 1)[1]
        self.ordered(loop, "let isLivePhoto = provider.canLoadObject(ofClass: PHLivePhoto.self)",
                     "UTType.movie.identifier) && !isLivePhoto", "!budget.takeVideo(current: albumPickerCapacity)",
                     "if !didWarnVideoOnlyOne", "handleVideoPickerResult(", "continue",
                     "guard isLivePhoto || provider.canLoadObject(ofClass: UIImage.self) else { continue }",
                     "!budget.takeImage(current: albumPickerCapacity)", "if !didWarnImageLimit", "continue",
                     "if isLivePhoto {", "insertImageItem(item)", "provider.loadObject(ofClass: PHLivePhoto.self)",
                     "insertImageItem(item)", "provider.loadObject(ofClass: UIImage.self)")
        self.assertEqual(loop.count("handleVideoPickerResult("), 1)
        self.assertEqual(loop.count("insertImageItem(item)"), 2)
        self.assertNotIn("break", "\n".join(line.split("//", 1)[0] for line in loop.split("if isLivePhoto {")[0].splitlines()))


if __name__ == "__main__":
    unittest.main()
