#!/usr/bin/env python3
"""Exact approved batch-three assets and narrow semantic routes; no UIKit execution."""
import hashlib
import json
from pathlib import Path
import struct
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
CATALOG = ROOT / "Assets.xcassets"
APPROVED = {'icon_vault_move_out_21.imageset/icon-21.png': '69a630f8bb042fa9f5333e8217578bc923b33466c4e2530ba8a514197c4c319a', 'icon_vault_move_out_21.imageset/icon-42.png': '4f4cb33a88eb8d3dcb9404008e3f5ce02c4a60471350f706f5ff954fe6ba0744', 'icon_vault_move_out_21.imageset/icon-63.png': '7ea9c86dd4c1fd6c12069a2db649569c119ffb9715c75879b24ce019028350b8', 'icon_vault_move_out_24.imageset/icon-24.png': 'e946392f54934e5061d5b2344e15741d4d90682827db52208561978c6fc86897', 'icon_vault_move_out_24.imageset/icon-48.png': '11783e6d648b7ec66d5eb7cb5d41e69ed6c53249ec10bcf29ad53a493a443c54', 'icon_vault_move_out_24.imageset/icon-72.png': '92b309956d9d73289fc87b079a8d035d8dd61c1df8d7c332941dba6693e976e3', 'icon_save_as_image.imageset/icon-24.png': '95621f2c1d79a2c255e3affcae0568b26a39b43706d449c2a0d5472a5930c690', 'icon_save_as_image.imageset/icon-48.png': 'b1921ebe16e115fa01a5a99fc9c17a9461901bdabffbfce64ba685fdcaa12123', 'icon_save_as_image.imageset/icon-72.png': '0343e1e74191b9efc080e7a1ef3aa37ec1c6ebecd20148a6367596273b2c3c5a', 'icon_voice_transcribe.imageset/icon-22.png': 'c38b40863fb61bd3ab81583d6cc4ce5ed5d6e3dacbb3122827090d1a188cffed', 'icon_voice_transcribe.imageset/icon-44.png': '4a217dd9971999896573ebedbcb04f9fcde65c764a7d97d0d5ed82193b3e94ac', 'icon_voice_transcribe.imageset/icon-66.png': 'b6062c377c557f514094ba26f1dca0d49948a0d01d0a12e550a25b2b74fc4a55'}

class IconBatch3Contract(unittest.TestCase):
    def src(self, name):
        return (ROOT / name).read_text(encoding="utf8")

    def test_exact_approved_templates(self):
        for name, expected in APPROVED.items():
            with self.subTest(name=name):
                file = CATALOG / name
                data = file.read_bytes()
                self.assertEqual(hashlib.sha256(data).hexdigest(), expected)
                size = int(file.stem.split("-")[-1])
                self.assertEqual(struct.unpack(">II", data[16:24]), (size, size))
                contents = json.loads((file.parent / "Contents.json").read_text(encoding="utf8"))
                images = contents["images"]
                self.assertEqual({item["scale"] for item in images}, {"1x", "2x", "3x"})
                self.assertTrue(all(item["template-rendering-intent"] == "template" for item in images))
                self.assertIn(file.name, {item["filename"] for item in images})

    def test_vault_move_out_only(self):
        more = self.src("BearyDiaryMoreMenu.swift")
        self.assertIn('entry.isArchived ? "vault.move_out" : "diary.archive"', more)
        self.assertIn('handler: onVaultSheet, iconName: entry.isArchived ? "icon_vault_move_out_24" : "icon_archive"', more)
        archived = self.src("BearyArchivedViewController.swift")
        self.assertIn('image(named: "icon_vault_move_out_21", pointSize: 21)', archived)
        self.assertIn('key: "unvault"', archived)
        self.assertIn('title: NSLocalizedString("batch.unvault", comment: ""),\n                                      iconName: "icon_vault_move_out_24"', archived)
        self.assertIn('iconName: "icon_archive", actionTitle: nil', archived)
        self.assertIn('unarchiveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)', archived)
        self.assertIn('unarchiveButton.addTarget(self, action: #selector(unarchiveTapped(_:))', archived)
        batch = self.src("BearyBatchOperations.swift")
        self.assertIn('key: "vault", title: NSLocalizedString("batch.vault", comment: ""),\n                             iconName: "icon_archive"', batch)
        self.assertIn('archived: true, host: host', batch)

    def test_save_image_not_add_media(self):
        # Selected 01 imageB, 24 pt. Pin each scale to the approved PNG, not just its name.
        key = "ink_form_composer_add_image"
        folder = CATALOG / (key + ".imageset")
        contents = json.loads((folder / "Contents.json").read_text(encoding="utf8"))
        self.assertEqual(contents["properties"]["template-rendering-intent"], "template")
        expected = {
            "1x": ("ink_imageB.png", "5de68cdda74efc54409bdf13b560d0e2395890e8d69abe63a06dc7fd9226e43c"),
            "2x": ("ink_imageB@2x.png", "001c45b82679da505b061fd9c55421d7114ec1f41d8e52d51a37820fc7665036"),
            "3x": ("ink_imageB@3x.png", "40a174a7cf7b9ff5defaf6e967e89d2ebce9b6ff584d2a048b2e861aca90cdbc"),
        }
        self.assertCountEqual(contents["images"], [
            {"idiom": "universal", "scale": scale, "filename": filename}
            for scale, (filename, _) in expected.items()
        ])
        for scale, (filename, digest) in expected.items():
            data = (folder / filename).read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), digest, scale)

        toolbar = self.src("BearyComposerToolbar.swift")
        row = toolbar.split("func buildToolbarRow() {", 1)[1].split("\n    }", 1)[0]
        lines = [line.strip() for line in row.splitlines()]
        for button, icon, label, selector in [
            ("imageToolButton", key, "timeline.composer.add_image", "didTapAddImage"),
            ("fileToolButton", "icon_attachment", "attachment.add", "didTapAddFile"),
            ("voiceToolButton", "icon_mic", "composer.voice.add", "didTapVoice"),
        ]:
            prefix = f"configureToolButton(button: {button},"
            call = (f'{prefix} icon: BearyIconImages.image(named: "{icon}", pointSize: 24), '
                    f'label: NSLocalizedString("{label}", comment: ""), action: #selector({selector}))')
            self.assertEqual([line for line in lines if line.startswith(prefix)], [call])
        uses = {}
        for path in ROOT.parent.rglob("*.swift"):
            count = path.read_bytes().count(key.encode())
            if count:
                uses[path] = count
        self.assertEqual(uses, {ROOT / "BearyComposerToolbar.swift": 1})
        self.assertNotIn('"icon_save_as_image"', toolbar)

        # Saving uses the system share sheet. Adding media and files uses separate pickers.
        for name, action, picker in [
            ("BearyComposerCrop.swift", "didTapAddImage", "PHPickerViewController(configuration: config)"),
            ("BearyComposerMedia.swift", "didTapAddFile", "UIDocumentPickerViewController(forOpeningContentTypes:"),
        ]:
            method = f"@objc func {action}() {{"
            source = self.src(name)
            self.assertIn(method, source)
            self.assertIn("let picker = " + picker, source.split(method, 1)[1].split("\n    }", 1)[0])

        more = self.src("BearyDiaryMoreMenu.swift")
        self.assertIn('if let onSaveAsImage = config.onSaveAsImage {\n'
                      '            exportGroup.append(BearyConfirmSheet.Action(title: NSLocalizedString('
                      '"diary.save_image", comment: ""), style: .default, handler: onSaveAsImage, '
                      'iconName: "icon_save_as_image"))', more)
        for name in ("BearyDetailViewControllerActions.swift", "BearyDiaryBookEntriesViewController.swift",
                     "BearyTagEntriesViewController.swift", "BearyTimelineSections.swift"):
            source = self.src(name)
            self.assertIn("onSaveAsImage:", source)
            callback = source.split("onSaveAsImage:", 1)[1].split("},", 1)[0]
            show = "BearyShareImageOptionsViewController.show(from: self, entry: entry)"
            if name == "BearyDetailViewControllerActions.swift":
                self.assertIn("self.presentShareImageOptions()", callback)
                self.assertIn("func presentShareImageOptions() {\n        " + show, source)
            else:
                self.assertIn(show, callback)
        share = self.src("BearyShareImage.swift")
        self.assertIn("let source = BearyShareImageActivitySource(image: image, scope: scope, entry: verified)", share)
        self.assertIn("UIActivityViewController(activityItems: [source], applicationActivities: nil)", share)
        comments = self.src("BearyDetailViewControllerComments.swift")
        self.assertIn('commentImageButton.setImage(BearyFeedIconCache.image(named: "icon_image", pointSize: 24), '
                      'for: .normal)', comments)
        self.assertIn('commentImageButton.addTarget(self, action: #selector(commentImageTapped), '
                      'for: .touchUpInside)', comments)
        self.assertIn('Spec(id: "image", icon: "icon_image", order: 2)', self.src("BearyPlusBenefitsProjection.swift"))
        self.assertIn('let failIcon = UIImageView(image: BearyIconImages.image(named: "icon_image", pointSize: 20))',
                      self.src("BearyComposerText.swift"))
        for name in ("BearyComposerMedia.swift", "BearyDetailViewControllerLayout.swift"):
            self.assertIn('let icon = UIImageView(image: BearyIconImages.image(named: "icon_attachment", pointSize: 20))',
                          self.src(name))

    def test_file_text_reuse_and_transcription_only(self):
        imp = self.src("BearySettingsViewControllerImport.swift")
        self.assertIn('("icon_file_text", "settings.import.recognizing_item_title_body")', imp)
        self.assertIn('("icon_image", "settings.import.recognizing_item_photos")', imp)
        self.assertIn('("icon_import_audio_video", "settings.import.recognizing_item_media")', imp)
        self.assertIn('Spec(id: "transcribe", icon: "icon_voice_transcribe", order: 13)', self.src("BearyPlusBenefitsProjection.swift"))
        self.assertIn('Spec(id: "diary_books", icon: "icon_diary", order: 10)', self.src("BearyPlusBenefitsProjection.swift"))
        self.assertIn('"icon_mic"', self.src("BearyComposerToolbar.swift"))

if __name__ == "__main__":
    unittest.main()
