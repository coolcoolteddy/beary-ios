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
ROWS = re.findall(r'\("(winkfold-crayon-\d\d)", "([a-f0-9]{64})", "(avatar.crayon.\d\d)"\)', WINK)


class CrayonPortraits(unittest.TestCase):
    def test_exact_static_png_identity(self):
        self.assertEqual(len(ROWS), 20)
        self.assertEqual(len({digest for _, digest, _ in ROWS}), 20)
        self.assertEqual({p.stem for p in ASSETS.glob('*.dataset')}, {row[0] for row in ROWS})
        for index, (name, digest, key) in enumerate(ROWS, 1):
            self.assertEqual(name, f'winkfold-crayon-{index:02}')
            self.assertEqual(key, f'avatar.crayon.{index:02}')
            folder = ASSETS / (name + '.dataset')
            data, = json.loads((folder / 'Contents.json').read_bytes())['data']
            self.assertEqual(data['idiom'], 'universal')
            self.assertEqual(data['filename'], f'{name}.png')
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

    def test_personal_profile_uses_only_approved_portraits(self):
        picker = WINK.split('static var pickerGroups', 1)[1].split('static func pickerTitle', 1)[0]
        self.assertIn('[(BearyCrayonPortraits.pack, BearyCrayonPortraits.names)]', picker)
        self.assertNotIn('groups +', picker)
        self.assertIn('BearyProfileAssetsStore.deviceId', WINK)
        self.assertIn('selectedName(accountId: accountId) ?? defaultName(accountId: accountId)', WINK)
        self.assertIn('BearyCrayonPortraits.data(name)', WINK)
        self.assertIn('BearyCrayonPortraits.name(forHash: BearyCrypto.sha256Hex(data))', WINK)
        cell = WINK.split('cellForItemAt indexPath:', 1)[1].split('didHighlightItemAt', 1)[0]
        self.assertIn('scaleAspectFit', cell)
        self.assertNotIn('Animated', cell)
        self.assertIn('pickerData(name, image: image)', WINK)

    def test_commit_and_today_guards(self):
        settings = source('BearySettingsViewControllerActions')
        for token in ['replaceLocalAvatar(data, expected: record', 'currentAuthEpoch == epoch',
                      'acceptsLocalMutation(ticket)', 'pickerData(asset, image: image)',
                      'asset != initialAsset', 'BearyCrayonPortraits.names.contains(asset)', 'offset + item']:
            self.assertIn(token, settings)
        today = source('BearyToday')
        refresh = today.split('private func refreshPortrait()', 1)[1].split('private func receive', 1)[0]
        for token in ['selected, foreground', '!manager.isLocked', 'session.handoffLocalOwner()',
                      'acceptsLocalMutation(ticket)', 'session.currentSessionGeneration == owner.generation',
                      'session.currentAuthEpoch == epoch', 'presentationName(accountId: account)']:
            self.assertIn(token, refresh)
        self.assertNotIn('avatarData(', refresh)
        self.assertNotIn('URL(', refresh)
        self.assertIn('name == BearyProfileAssetsStore.changedName', today)
        self.assertIn('retirePortrait()', today.split('private func withdraw', 1)[1].split('private func refresh()', 1)[0])

    def test_retire_and_face_id_reactivation_are_independent_of_row_refresh(self):
        today = source('BearyToday')
        observers = today.split('override func viewDidLoad()', 1)[1].split('override func viewDidLayoutSubviews', 1)[0]
        for event in ('privateReadsRetired', 'privateReadsActivated'):
            self.assertIn('BearyAppLockManager.' + event, observers)
        self.assertIn('object: BearyAppLockManager.shared', observers)
        receive = today.split('private func receive(', 1)[1]
        retired = receive.split('if name == BearyAppLockManager.privateReadsRetired {', 1)[1].split('}', 1)[0]
        self.assertIn('retirePortrait()', retired)
        self.assertNotIn('async', retired)
        activated = receive.split('if name == BearyAppLockManager.privateReadsActivated {', 1)[1].split('}', 1)[0]
        self.assertIn('refreshPortrait()', activated)
        clear = today.split('private func retirePortrait()', 1)[1].split('}', 1)[0]
        self.assertIn('portraitRevision &+= 1', clear)
        self.assertIn('paper.showPortrait(nil)', clear)
        self.assertIn('onWindowChange?()', source('TodayPaper'))
        refresh = today.split('private func refreshPortrait()', 1)[1].split('private func receive', 1)[0]
        start, callback = refresh.split('BearyCrayonPortraits.load(', 1)
        admission = 'manager.capturePrivateRead(on: window, owner: owner)'
        self.assertLess(start.index(admission), start.index('presentationName('))
        self.assertIn('BearyAppLockOwner(id: account, generation: session.currentSessionGeneration)', start)
        for guard in [admission, 'permit.isCurrent', 'self.paper.window === window',
                      'self.portraitRevision == revision', 'session.handoffLocalOwner() == account',
                      'session.currentAuthEpoch == epoch', 'session.currentSessionGeneration == owner.generation',
                      'acceptsLocalMutation(ticket)', 'presentationName(accountId: account) == asset']:
            self.assertLess(callback.index(guard), callback.index('self.paper.showPortrait(asset'))

    def test_bounded_worker_and_reuse(self):
        grid = source('BearySettingsViewControllerActions').split('private func displayPack', 1)[1].split('func install', 1)[0]
        self.assertNotIn('pickerImage(', grid)
        self.assertLess(grid.index('button.thumbnail.image = nil'), grid.index('BearyCrayonPortraits.load('))
        for guard in ['packRevision == binding', 'assets[item] == asset', 'choices[item] === button', 'self.valid?() == true']:
            self.assertLess(grid.index(guard), grid.index('button.thumbnail.image = image'))
        self.assertIn('portrait.superview === cell.contentView', WINK)
        load = WINK.split('static func load(', 1)[1].split('static func image(', 1)[0]
        self.assertIn('cache.object(forKey:', load)
        self.assertIn('pending[key]?.append', load)
        self.assertLess(load.index('worker.async'), load.index('thumbnail(name, pixels: pixels)'))
        self.assertLess(load.index('thumbnail(name, pixels: pixels)'), load.index('DispatchQueue.main.async'))
        self.assertIn('kCGImageSourceShouldCacheImmediately: true', WINK)
        self.assertIn('kCGImageSourceThumbnailMaxPixelSize: pixels', WINK)
        self.assertIn('result.totalCostLimit', WINK)

    def test_delayed_results_after_aba_and_out_of_order_completion(self):
        # Replay late completions using the checks actually present at the
        # callback site. In particular, the window and account can stay equal
        # across an entire revoke / Face ID / activate cycle.
        from itertools import permutations
        callback = source('BearyToday').split('BearyCrayonPortraits.load(', 1)[1].split(
            'self.paper.showPortrait(asset', 1)[0]
        checks = {
            'revision': 'self.portraitRevision == revision', 'window': 'self.paper.window === window',
            'permit': 'permit.isCurrent', 'owner': 'session.handoffLocalOwner() == account',
            'generation': 'session.currentSessionGeneration == owner.generation',
            'epoch': 'session.currentAuthEpoch == epoch', 'ticket': 'acceptsLocalMutation(ticket)',
            'asset': 'presentationName(accountId: account) == asset',
        }
        active = [key for key, expression in checks.items() if expression in callback]
        old = dict(revision=1, window='W', permit=1, owner=-1, generation=3, epoch=4, ticket=8, asset='01')

        def accepts(request, current):
            return all(request[key] == current[key] for key in active)

        for field in checks:
            self.assertFalse(accepts(old, {**old, field: None}), field)
        # One request before revocation, one for a different selection, and
        # one after restoring the initial selection under a new permit.
        requests = [old, dict(old, revision=3, permit=2, asset='02'), dict(old, revision=4, permit=2)]
        for order in permutations(range(3)):
            commits = [i for i in order if accepts(requests[i], requests[-1])]
            self.assertEqual(commits, [2])


if __name__ == '__main__':
    unittest.main()