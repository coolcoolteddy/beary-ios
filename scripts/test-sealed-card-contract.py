#!/usr/bin/env python3
"""Structural checks for the sealed UIKit rows. No user data or Apple SDK needed."""
import hashlib
import json
import struct
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'


def source(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf8')


class SealedRows(unittest.TestCase):
    def test_no_derived_preview(self):
        for name in ('DiaryLock', 'NativeImageLoading', 'DiaryCardCell', 'DiaryCardCellConfigure',
                     'DiaryCardCellFold', 'DiaryCardCellHelpers', 'TimelineCell'):
            for old in ('lockedPreview', 'bubbleBodyFractions', 'blankLines(', 'lockedPhotoKeys', 'photoKey:'):
                self.assertNotIn(old, source(name))

    def test_allowlisted_binding(self):
        body = source('SealRows').split('var cardCallbackBinding:', 1)[1].split('return binding', 1)[0]
        self.assertIn('var binding = Entry()', body)
        self.assertEqual({line.strip().split(' = ')[0] for line in body.splitlines() if 'binding.' in line},
                         {'binding.' + field for field in ('id', 'createdAt', 'tzName', 'faceLocked',
                                                          'faceLockedAt', 'isMine', 'authorId')})
        for name in ('DiaryBookEntriesViewController', 'TagEntriesViewController', 'TimelineTableView'):
            self.assertIn('.cardCallbackBinding', source(name))
            self.assertIn('$0.faceLockedAt == binding.faceLockedAt', source(name))

    def test_shared_slot_and_cleanup(self):
        for name, count in [('DiaryCardCellConfigure', 2), ('TimelineCell', 1)]:
            code = source(name)
            self.assertEqual(code.count('configureSealedCard(entry.cardCallbackBinding, hasMedia: entry.hasSealedMediaSlot'), count)
            self.assertEqual(code.count('configureSealedCard(entry'), count)
            body = code.split('private func configureSealedCard', 1)[1].split('lockBlurView.onMedia', 1)[0]
            for token in ('label.attributedText = nil', 'label.accessibilityLabel = nil', 'videoPlayerView.clear()',
                          'voicePlayerView.clear()', 'inlineGridView.configure(imageKeys: [])',
                          'carouselDotsView.configure(count: 0', 'applyLockAppearance(entry: entry)'):
                self.assertIn(token, body)
            for token in ('entry.title', 'entry.content', 'entry.images', 'entry.emotes', 'entry.location', 'entry.tags'):
                self.assertNotIn(token, body)
            self.assertIn('lockBlurView.bind(entry, sealedMedia: hasMedia)', body)
            self.assertIn('currentEntry = entry', body)
            self.assertNotIn('snapshotView(', body)
        self.assertIn('cell.discardPhoto()', source('InlineImageGridView'))
        self.assertIn('loadingKey = nil', source('ProfilePhotoCell').split('func discardPhoto()', 1)[1])

    def test_geometry_before_measurement(self):
        for name, method in [('TimelineTableView', 'estimatedTimelineRowHeight'), ('DiaryCardCell', 'estimatedCardHeight')]:
            estimate = source(name).split('func ' + method, 1)[1].split('\n    }', 1)[0]
            if name == 'TimelineTableView':
                self.assertLess(estimate.index('let sealed = BearyDiaryLock.isLockedUnrevealed(entry: entry)'), estimate.index('if sealed {'))
                boundary = 'return ceil(insets + date.height + BearySpace.sm + slot)'
                before = estimate.split(boundary, 1)[0]
                self.assertIn('if sealed {', before)
                self.assertIn('let slot = entry.hasSealedMediaSlot', before)
                self.assertIn('BearySealArtwork.mediaFrame(width: width).maxY : BearySealArtwork.textHeight', before)
                for read in ('Geometry(entry)', 'entry.content', 'entry.title', 'entry.images', 'entry.imgDims', 'entry.weather'):
                    self.assertNotIn(read, before)
            else:
                boundary = 'return BearyDiaryLock.maskedHeight'
                self.assertLess(estimate.index('if BearyDiaryLock.isLockedUnrevealed'), estimate.index(boundary))
            self.assertLess(estimate.index(boundary), estimate.index('entry.content'))
        self.assertIn('var hasSealedMediaSlot: Bool { images?.isEmpty == false }', source('SealRows'))

    def test_dissolve_needs_commit(self):
        lock = source('DiaryLock')
        bind = lock.split('func bind(_ entry: Entry,', 1)[1].split('override func layoutSubviews', 1)[0]
        self.assertNotIn('BearyRevealedExcerpt', lock)
        self.assertLess(bind.index('guard locked else'), bind.index('slot.reveal('))
        self.assertIn('committing && visible && BearyDiaryLock.isRevealed(entry: entry)', bind)
        for name, count in [('DiaryCardCellConfigure', 2), ('TimelineCell', 1)]:
            code = source(name)
            # Today clears its reusable clock and sky first. No content may be installed here.
            prelude = ('            sheetClock?.text = nil\n'
                       '            sheetSky?.image = nil\n'
                       '            sheetSky?.accessibilityLabel = nil\n') if name == 'TimelineCell' else ''
            self.assertEqual(code.count('if BearyDiaryLock.isLockedUnrevealed(entry: entry) {\n' +
                                        prelude + '            configureSealedCard'), count)
            self.assertEqual(code.count('lockBlurView.bind(entry.cardCallbackBinding, host:'), count)
            self.assertIn('guardLockAccessThen', code)
        for token in ('self.generation == token', 'self.visible && self.lockedState == true',
                      'callback?(false)', 'self.stopWatchingScroll()', 'slot.clear()', 'bindingGeneration &+= 1'):
            self.assertIn(token, lock)
        self.assertNotIn('evaluatePolicy', lock.split('final class BearyDiaryLockBlurView', 1)[1])

    def test_bounded_compositor(self):
        art = source('SealArtwork')
        for token in ('CADisplayLink', 'Timer(', 'Entry', 'BearyImageLoader', 'CIImage', 'URLSession'):
            self.assertNotIn(token, art)
        for token in ('(0..<3)', 'maximum: 30', 'CABasicAnimation(keyPath: "opacity")',
                      'reduced ? [layer]', 'transition == ticket', 'transient?.removeFromSuperview()'):
            self.assertIn(token, art)

    def test_approved_breath_is_single_bounded_visual(self):
        art = source('SealArtwork')
        self.assertEqual(art.count('repeatCount'), 1)
        self.assertEqual(art.count('breathe.repeatCount = .infinity'), 1)
        for token in ('let plane = ink[2].layer', 'baseline * 0.97', 'baseline * 1.03',
                      'breathe.duration = 14', 'maximum: 15', 'group.duration = 0.18',
                      'touchInk.opacity = 0', 'touchInk.removeAnimation(forKey: Self.touchKey)'):
            self.assertIn(token, art)
        self.assertIn('guard enabled != breathing else { return }', art)
        self.assertIn('func reset() {\n        stopAmbient()', art)
        self.assertIn('func beginDissolve(reduced: Bool) {\n        stopAmbient()', art)

    def test_renderer_uses_caller_gate_not_app_only_dependency(self):
        art = source('SealArtwork')
        lock = source('DiaryLock')
        self.assertNotIn('BearyMotion', art)
        self.assertIn('func acknowledgeTouch(allowed: Bool)', art)
        self.assertIn('guard allowed, bounds.width > 0 else { return }', art)
        self.assertIn('slot.artwork.acknowledgeTouch(allowed: BearyMotion.allowsPersistentAnimation)', lock)
        project = (APP.parent / 'App.xcodeproj/project.pbxproj').read_text(encoding='utf8')
        core_sources = project.split('086862ECCB8678A68C4B37AB /* Sources */ = {', 1)[1].split('runOnlyForDeploymentPostprocessing', 1)[0]
        self.assertIn('BearySealArtwork.swift in Sources', core_sources)
        self.assertIn('BearySealArtworkTests.swift in Sources', core_sources)
        self.assertNotIn('BearyNativeDesign.swift in Sources', core_sources)

    def test_shared_motion_lifecycle_not_authority(self):
        lock = source('DiaryLock')
        coordinator = lock.split('final class BearySealedMotion:', 1)[1].split('extension Entry', 1)[0]
        self.assertEqual(coordinator.count('Timer(timeInterval:'), 1)
        for token in ('weakObjects()', 'keyOptions: .weakMemory', 'timer?.invalidate()',
                      'guard allowed, timer == nil', 'views.allObjects.isEmpty',
                      'UIApplication.willResignActiveNotification', 'inactive = true',
                      'UIApplication.didEnterBackgroundNotification', 'BearyMotion.allowsPersistentAnimation',
                      'queue: .main',
                      '!table.isTracking, !table.isDragging, !table.isDecelerating',
                      'now - previous >= settle', 'CACurrentMediaTime() - $0.time >= settle',
                      'view.updateSealedMotion(allowed: false)'):
            self.assertIn(token, coordinator)
        for token in ('lockedState == true, !committing, dissolveCompletion == nil',
                      'visible, visibleRow != nil', 'activationState == .foregroundActive',
                      'BearySealedMotion.shared.remove(self)'):
            self.assertIn(token, lock)
        for name in ('TimelineHeader', 'DiaryBookEntriesViewController', 'TagEntriesViewController'):
            self.assertIn('BearySealedMotion.shared.scrolled(tableView)', source(name))
        self.assertIn('(sourceView ?? tappedFoam)?.acknowledgeSealedTouch()\n        requestAccessIfLocked', lock)
        for token in ('markRevealed', 'requestAccessIfLocked', 'Entry', 'SessionManager', 'LocalClear'):
            self.assertNotIn(token, coordinator)

    def test_one_ordered_batch_and_current_source(self):
        rows = source('SealRows')
        steps = ['table.cellForRow(at:', 'table.beginUpdates()', 'changes()', 'table.endUpdates()',
                 'table.layoutIfNeeded()', '!table.isTracking', 'restore(path, offset)']
        order = [rows.index(step) for step in steps]
        self.assertEqual(order, sorted(order))
        for step in steps:
            self.assertEqual(rows.count(step), 1)
        lock = source('DiaryLock')
        self.assertIn('BearySealRows.batch(in: table, at: path', lock)
        self.assertEqual(lock.count('table.reconfigureRows(at: paths)'), 1)
        for context in ('session == SessionManager.shared.currentSessionGeneration',
                        'auth == SessionManager.shared.currentAuthEpoch', 'lockedState != locked || contextChanged'):
            self.assertIn(context, lock)
        for name in ('TimelineTableView', 'TagEntriesViewController', 'DiaryBookEntriesViewController'):
            self.assertIn('withTappedFoam(cell?.lockBlurView)', source(name))
        for name in ('DiaryCardCellConfigure', 'TimelineCell'):
            cleared = source(name).split('func lockRevealCleared()', 1)[1].split('\\n    }', 1)[0]
            self.assertLess(cleared.index('configure('), cleared.index('scheduleRelockLayout(for: self)'))
        filtering = source('TimelineViewController').split('func transitionFilterContent', 1)[1]
        self.assertLess(filtering.index('footerProjectionEntry?.isFaceLocked'), filtering.index('tableView.snapshotView'))
        self.assertIn('imageSlotRetryButtons[index].retryOnSuccess = nil', source('DiaryCardCellConfigure'))

    def test_template_bytes(self):
        for file, digest in TEMPLATE_HASHES.items():
            path = APP / 'Assets.xcassets' / file
            raw = path.read_bytes()
            self.assertEqual(hashlib.sha256(raw).hexdigest(), digest)
            self.assertEqual(struct.unpack('>II', raw[16:24]), (720, 540) if 'frost' in file else (1080, 204))
            catalog = json.loads((path.parent / 'Contents.json').read_text(encoding='utf8'))
            self.assertIn(path.name, [item['filename'] for item in catalog['images']])


# Only independent, reviewed synthetic templates belong here.
TEMPLATE_HASHES = {
    "seal_frost.imageset/seal_frost-dark.png": "c44e5ca4b57197a98999a1577c1a26fe5fe7e3306820cf16f6a3653b78761c63",
    "seal_frost.imageset/seal_frost.png": "ecc87dbe4584233f51a6b616945490219cf29cac0f4187dcc636931c8a4fccae",
    "seal_ink_0.imageset/seal_ink_0.png": "ccbe54fb31e695a0b07570e43d2e6f3b80c5d3f1fa60a78f06e9b4e572588bd1",
    "seal_ink_1.imageset/seal_ink_1.png": "726ecdfc06a4d797b6f802c0d78c72a4dfa9e6137ea6bb8f13016f91d1879c6a",
    "seal_ink_2.imageset/seal_ink_2.png": "067c655962617e59e6360b38beccc97de0332d18577c6f205afb8bddec10e872"
}

if __name__ == '__main__':
    unittest.main()
