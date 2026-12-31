"""Offline checks for bundled portraits. No user profile or network access."""
from pathlib import Path
import hashlib
import json
import re
import struct
import unittest

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'
ASSETS = APP / 'Assets.xcassets/CrayonPortraits'


def source(name):
    return (APP / (name + '.swift')).read_text(encoding='utf8')


WINK = source('BearyWinkfoldAvatars')
ROWS = re.findall(r'\("(beary-crayon-\d\d)", "([a-f0-9]{64})", "(avatar.crayon.\d\d)"\)', WINK)


class CrayonPortraits(unittest.TestCase):
    def test_exact_static_png_identity(self):
        self.assertEqual(len(ROWS), 20)
        self.assertEqual(len({digest for _, digest, _ in ROWS}), 20)
        self.assertEqual({p.stem for p in ASSETS.glob('*.dataset')}, {row[0] for row in ROWS})
        for index, (name, digest, key) in enumerate(ROWS, 1):
            self.assertEqual(name, f'beary-crayon-{index:02}')
            self.assertEqual(key, f'avatar.crayon.{index:02}')
            folder = ASSETS / (name + '.dataset')
            data, = json.loads((folder / 'Contents.json').read_bytes())['data']
            self.assertEqual(data['idiom'], 'universal')
            self.assertEqual(data['filename'], f'{index:02}-RM.png')
            png = (folder / data['filename']).read_bytes()
            self.assertEqual(hashlib.sha256(png).hexdigest(), digest)
            self.assertEqual(png[:8], b'\x89PNG\r\n\x1a\n')
            self.assertEqual(struct.unpack('>IIBB', png[16:26]), (512, 512, 8, 6))
            self.assertNotIn(b'acTL', png)

    def test_accessible_names(self):
        catalog = json.loads((APP / 'Localizable.xcstrings').read_bytes())['strings']
        for locale in ['zh-Hans', 'zh-Hant', 'en', 'ja', 'ko']:
            labels = set()
            for key in ['avatar.crayon.title'] + [r[2] for r in ROWS]:
                unit = catalog[key]['localizations'][locale]['stringUnit']
                self.assertEqual(unit['state'], 'translated')
                self.assertTrue(unit['value'].strip())
                labels.add(unit['value'])
            self.assertEqual(len(labels), 21)

    def test_opt_in_only(self):
        seed = WINK.split('func defaultAssetName', 1)[1].split('func defaultImage', 1)[0]
        self.assertIn('let names = groups.flatMap', seed)
        self.assertNotIn('pickerGroups', seed)
        self.assertIn('{ [allGroups[0]] }', WINK)
        self.assertIn('groups + [(BearyCrayonPortraits.pack, BearyCrayonPortraits.names)]', WINK)
        self.assertIn('BearyCrayonPortraits.data(name) : image.pngData()', WINK)
        self.assertIn('BearyCrayonPortraits.name(forHash: BearyCrypto.sha256Hex(data))', WINK)
        cell = WINK.split('cellForItemAt indexPath:', 1)[1].split('didHighlightItemAt', 1)[0]
        static = cell.split('if group.title == BearyCrayonPortraits.pack')[1].split('} else')[0]
        self.assertIn('scaleAspectFit', static)
        self.assertNotIn('Animated', static)
        self.assertIn('pickerData(name, image: image)', WINK)

    def test_commit_and_today_guards(self):
        settings = source('BearySettingsViewControllerActions')
        for token in ['replaceLocalAvatar(data, expected: record', 'currentAuthEpoch == epoch',
                      'acceptsLocalMutation(ticket)', 'pickerData(asset, image: image)',
                      'asset != initialAsset', 'packControl.onSelect', 'offset + item']:
            self.assertIn(token, settings)
        today = source('BearyToday')
        refresh = today.split('private func refreshPortrait()', 1)[1].split('private func receive', 1)[0]
        for token in ['selected, foreground', '!BearyAppLockManager.shared.isLocked',
                      'isConfirmedLocalGuest', 'acceptsLocalMutation(ticket)',
                      'owner == BearyAvatarLocal.accountId', 'selectedName(accountId: owner)']:
            self.assertIn(token, refresh)
        self.assertNotIn('avatarData(', refresh)
        self.assertNotIn('URL(', refresh)
        self.assertIn('name == BearyProfileAssetsStore.changedName', today)
        self.assertIn('paper.showPortrait(nil)', today.split('private func withdraw', 1)[1].split('private func refresh()', 1)[0])


if __name__ == '__main__':
    unittest.main()