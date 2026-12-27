#!/usr/bin/env python3
"""Exact approved icon maps and synthetic picker geometry; no UIKit or AV execution."""
import hashlib
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
CATALOG = ROOT / "Assets.xcassets"

APPROVED_PNGS = {'icon_language_precise.imageset/icon-18.png': 'b27c5f4f7730cd3fdde37733ce51cd7e8686eb58d9910f91fb0878d4a341aa2d', 'icon_language_precise.imageset/icon-36.png': 'ce88a0a86e7287fc6a2d17334bdbae70fbaf29d2d1db65f9e93cc10e6fba2a34', 'icon_language_precise.imageset/icon-54.png': 'c0edcfeceaef52c6f675534bff69e06e7ea885a1c148687a748471e6d391861e', 'icon_image_quality.imageset/icon-18.png': 'e14e520c0010c8be78e93a4c9792461b2b6de24765080d04c97de1a0656f8d74', 'icon_image_quality.imageset/icon-36.png': 'd4897c793b32976fce60a1c01aad5bc2d62d523accde298d85f61cdf568e6543', 'icon_image_quality.imageset/icon-54.png': '01cb112677842786ac683396313286cdedd3bf657c4ce48b83ee2b463109a4f8', 'icon_import_audio_video.imageset/icon-24.png': '6ae0e5caba62d21061384a67763dba2aed84d4a560f1e89908cc9eb61049cffa', 'icon_import_audio_video.imageset/icon-48.png': '9aeb711280307362be0f2486cfb37763fe01f6149dc1d060a9b22c5eb335a84f', 'icon_import_audio_video.imageset/icon-72.png': 'b4e557f9a46d15de006630b81556c7a7f171d5eaf87de81912774e00c7c4ed9d', 'icon_song_preview_play.imageset/icon-12.png': 'b153c26114a316926549848bd50212f14c430540347771c012a210df0cc2ba8b', 'icon_song_preview_play.imageset/icon-24.png': '01824729f0e6580b950f5ca4ae468e295cdb96284b136b7f1087017ad8ae332f', 'icon_song_preview_play.imageset/icon-36.png': 'c95f5f84dbb1af00d039d551f4ff753e76528cc640d6e75f0fb56bd175c3eb94', 'icon_song_preview_pause.imageset/icon-12.png': '136f85bdb07d06c4a519e0fae32074437581392b055e32034dce5ade0cf1fd33', 'icon_song_preview_pause.imageset/icon-24.png': '3c5fbe170625a55a1f935c7ba45a65c119645aaed752d0daf0ffbf894949aff4', 'icon_song_preview_pause.imageset/icon-36.png': 'd8faad974ea71c80bb8b14076a9961309d88c0f15ca4ddc8d5cc6de34dab6904'}

class IconBatch2Contract(unittest.TestCase):
    def src(self, name):
        return (ROOT / name).read_text(encoding="utf8")

    def test_exact_assets(self):
        for path, expected in APPROVED_PNGS.items():
            with self.subTest(path=path):
                file = CATALOG / path
                self.assertEqual(hashlib.sha256(file.read_bytes()).hexdigest(), expected)
                images = json.loads((file.parent / "Contents.json").read_text(encoding="utf8"))["images"]
                self.assertEqual({item["scale"] for item in images}, {"1x", "2x", "3x"})
                self.assertTrue(all(item["template-rendering-intent"] == "template" for item in images))

    def test_scoped_icon_routes(self):
        general = self.src("BearySettingsViewControllerGeneral.swift")
        self.assertIn('detailLabel: languageDetail, iconName: "icon_language_precise"', general)
        self.assertIn('detailLabel: qualityDetail, iconName: "icon_image_quality"', general)
        photos = self.src("BearyProfilePhotosViewControllerUI.swift")
        self.assertEqual(photos.count('iconName: "icon_photos"'), 2)
        self.assertIn('actionIconName: "icon_refresh"', photos)
        self.assertEqual(self.src("BearyWishWallViewController.swift").count('iconName: "icon_sparkles"'), 2)
        self.assertIn('iconName: "icon_user", kind: .login', self.src("BearyTimelineSections.swift"))
        self.assertIn('iconName: "icon_file_text"', self.src("BearyTemplatePickerSheet.swift"))

    def test_recognition_is_only_pending(self):
        source = self.src("BearySettingsViewControllerImport.swift")
        fill = source.split('private func fillText()', 1)[1].split('private func buildLayout()', 1)[0]
        row = source.split('private func makeChecklistRow', 1)[1].split('private func cancelTapped()', 1)[0]
        self.assertIn('case .recognizing:', fill)
        self.assertIn('case .analyzing:', fill)
        self.assertIn('("icon_import_audio_video", "settings.import.recognizing_item_media")', source)
        self.assertIn('let pending = UIImageView(image: BearyIconImages.image(named: "icon_clock", pointSize: 24))', row)
        self.assertIn('pending.isAccessibilityElement = false', row)
        self.assertNotIn('icon_check_circle', row)

    def test_transport_truth_and_existing_actions(self):
        source = self.src("BearySong.swift")
        projection = source.split('private func refreshPlaybackAction()', 1)[1].split('extension UIImageView', 1)[0]
        for clause in ['case .play: icon = "icon_song_preview_play"', 'case .pause: icon = "icon_song_preview_pause"', 'case .openExternal: icon = "icon_external_link"', 'case .unavailable: icon = "icon_play"']:
            self.assertIn(clause, projection)
        self.assertIn('isEnabled = action != .unavailable', projection)
        self.assertIn('if showsTransportIcon', projection)
        self.assertIn('setImage(nil, for: .normal)', projection)
        self.assertIn('case .openExternal:', source)
        self.assertIn('UIApplication.shared.open(url)', source)
        self.assertIn('guard state.finish(request) else { return }', source)
        self.assertIn('showsTransportIcon: false)', self.src("BearyTimelineCell.swift"))

    def test_picker_cover_only_hit_region(self):
        source = self.src("BearySong.swift")
        self.assertIn('guard showsTransportIcon, isEnabled, let artwork = pickerArtworkHitView', source)
        self.assertIn('artwork.superview === superview', source)
        self.assertIn('return super.point(inside: point, with: event) || artwork.bounds.contains(convert(point, to: artwork))', source)
        self.assertIn('super.accessibilityFrame.union(UIAccessibility.convertToScreenCoordinates(artwork.bounds, in: artwork))', source)
        self.assertEqual(source.count('playButton.pickerArtworkHitView = artworkView'), 1)
        self.assertIn('artworkView.widthAnchor.constraint(equalToConstant: 48)', source)
        self.assertIn('artworkView.heightAnchor.constraint(equalToConstant: 48)', source)
        self.assertIn('playButton.widthAnchor.constraint(equalToConstant: 20)', source)
        self.assertIn('playButton.heightAnchor.constraint(equalToConstant: 20)', source)
        self.assertIn('onPick?(songs[indexPath.row])', source)
        # Synthetic geometry only: 48-point cover plus the original 20-point
        # badge that overhangs trailing/bottom by xs=4. Do not capture text.
        self.assertIn('playButton.trailingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: BearySpace.xs)', source)
        self.assertIn('playButton.bottomAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: BearySpace.xs)', source)
        self.assertIn('titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: BearySpace.md)', source)
        def hit(x, y):
            cover = 0 <= x < 48 and 0 <= y < 48
            badge = 32 <= x < 52 and 32 <= y < 52
            return cover or badge
        for x, y in [(0, 0), (47, 47), (1, 47), (47, 1), (24, 24), (49, 39), (39, 49), (51, 51)]:
            self.assertTrue(hit(x, y))
        for x, y in [(48, 24), (60, 24), (-1, 24), (24, 48), (52, 45), (45, 52), (60, 39)]:
            self.assertFalse(hit(x, y))

if __name__ == "__main__":
    unittest.main()
