"""Fictional fixtures and source contracts. No app data or UIKit runtime required."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'


def source(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf-8')


class RevealContracts(unittest.TestCase):
    def test_presentation_has_one_owner(self):
        for name in ('ChromeEntry', 'TimelineCell', 'DiaryCardCellConfigure', 'TimelineTableView'):
            with self.subTest(name=name):
                text = source(name)
                self.assertIn('BearyDiaryLock.openAfterVerification', text)
                self.assertNotIn('dissolveFoamIfVisible', text)
        self.assertIn('evaluatePolicy(.deviceOwnerAuthentication', source('AppLock'))

    def test_local_bucket_is_not_reveal_identity(self):
        code = source('DiaryLock')
        gate = code.split('private static func revealKey(entry: Entry)')[1].split('// A controller')[0]
        self.assertIn('currentAccountId = SessionManager.localAccountId', source('DraftStoreMigration'))
        self.assertNotIn('BearyDraftStore.currentAccountId == account', gate)
        for token in ('Thread.isMainThread', 'uid > 0', 'manager.isConfirmedLocalGuest',
                      'manager.handoffLocalOwner() == account', 'manager.currentSessionToken() == token',
                      'BearyDraftStore.currentAccountId == SessionManager.localAccountId',
                      'credential: credential', 'ownerGeneration: ownerGeneration',
                      'manager.currentSessionGeneration == session', 'manager.currentAuthEpoch == auth',
                      'rowOwnerGeneration == ownerGeneration', 'purgeGeneration(forAccountId: account)',
                      'currentClearEpoch', 'backgroundGeneration'):
            self.assertIn(token, gate)
        keys = code.split('private struct RevealKey: Hashable')[1].split('private static let revealLock')[0]
        self.assertIn('let credential: String?', keys)
        self.assertIn('let ownerGeneration: UInt64', keys)

        # Independent fake device identity model: a valid positive UID and
        # confirmed guest share a -1 physical bucket, but never a reveal key.
        def capture(uid=None, guest=False, token=None, bound=None, bucket=-1,
                    session=1, auth=3, generation=7, clear=2, purge=4,
                    background=0, lock=10, entry='A'):
            account = uid if uid is not None and uid > 0 else (-1 if guest else None)
            if account is None or bucket != -1 or (token is not None and bound != account):
                return None
            return (entry, lock, account, token, generation, session, auth, clear, purge, background)
        signed = dict(uid=42, token='fictional-credential', bound=42)
        key = capture(**signed)
        self.assertIsNotNone(key)
        self.assertIsNotNone(capture(uid=42))  # local offline restored profile
        self.assertIsNotNone(capture(guest=True))
        self.assertNotEqual(key, capture(guest=True))
        self.assertIsNone(capture())  # identity unknown, not a confirmed guest
        self.assertIsNone(capture(uid=42, token='replacement', bound=99))
        self.assertIsNone(capture(uid=42, token='replacement', bound=None))
        self.assertIsNone(capture(**signed, bucket=42))
        for changes in ({'uid': 99, 'bound': 99}, {'token': 'replacement'},
                        {'session': 2}, {'auth': 4}, {'generation': 8},
                        {'clear': 3}, {'purge': 5}, {'background': 1},
                        {'lock': 11}, {'entry': 'B'}):
            self.assertNotEqual(key, capture(**(signed | changes)))

    def test_auth_is_not_visual_commit(self):
        code = source('DiaryLock').split('static func openAfterVerification')[-1].split('// MARK: - 泡沫')[0]
        for token in ('pendingOpen', 'revealOnSuccess: false', 'revealKey(entry: entry) == key',
                      'applicationState == .active', 'faceLockedAt', 'playDissolve'):
            self.assertIn(token, code, token)
        self.assertLess(code.index('playDissolve'), code.index('markRevealed(key: key)'))
        self.assertLess(code.index('markRevealed(key: key)'), code.index('commitReveal'))

    def test_reuse_and_background_are_not_success(self):
        code = source('DiaryLock')
        self.assertNotIn('flushDissolveCompletions()', code)
        self.assertIn('cancelDissolve()', code.split('func resetForReuse()')[-1])
        reset = code.split('backgroundGeneration &+= 1')[1].split('///')[0]
        self.assertIn('cancelPendingOpen()', reset)
        cancel = code.split('func cancelPendingOpen(')[1].split('\n    }')[0]
        self.assertLess(cancel.index('pendingOpen = nil'), cancel.index('abortReveal()'))
        self.assertIn('request.resume = nil', cancel)
        self.assertIn('cancelPendingOpen(from: self)', code.split('override func didMoveToWindow()')[1])
        self.assertIn('cancelPendingOpen()', source('ChromePages'))
        self.assertIn('UIAccessibility.isReduceMotionEnabled', code.split('func playDissolve')[1])

    def test_lock_only_does_not_reload_snapshot(self):
        body = source('TimelineSections').split('func applyLockChanged')[1].split('\n    }')[0]
        for token in ('applySectionDiff', 'reloadData', 'reloadRows'):
            self.assertNotIn(token, body, token)
        self.assertIn('reconfigure', body)
        anchor = source('DiaryLock').split('enum BearyLockRowUpdate')[-1] + source('SealRows')
        for token in ('adjustedContentInset', 'clampedOffsetY', 'isDragging', 'isDecelerating', 'indexPath(for:'):
            self.assertIn(token, anchor, token)

    def test_no_raw_prefetch_or_locked_fold(self):
        for name in ('TimelineTableView', 'NativeImagePrefetch'):
            self.assertIn('!entry.isFaceLocked', source(name), name)
        fold = source('DiaryCardCellFold').split('func measuredFoldOverflow')[1]
        self.assertLess(fold.index('isLockFoamActive'), fold.index('attributedBody('))

    def test_media_callbacks_and_binding(self):
        code = source('DiaryLock')
        self.assertIn('latest.faceLockedAt == key.lockRevision', code)
        self.assertIn('hadLocalCopy || latest != nil', code)
        self.assertIn('view?.bindingGeneration == binding', code)
        self.assertIn('if !sameEntry || self.revision != revision', code)
        gate = code.split('static func openAfterVerification')[1]
        self.assertLess(gate.index('if isRevealed'), gate.index('guard pendingOpen == nil'))
        for name in ('TimelineCell', 'DiaryCardCellImages'):
            retry = source(name).split('func renderVideo(entry: Entry)')[1].split('\n    }')[0]
            for token in ('refreshVideoURLs', 'self.lockBlurView.bindingGeneration == binding',
                          'self.currentEntry?.faceLockedAt == refreshed.faceLockedAt', '!self.isLockFoamActive'):
                self.assertIn(token, retry)
            self.assertNotIn('self.configure(', retry)
        refresh = code.split('func refreshVideoURLs')[1].split('\n    }')[0]
        for token in ('fetched.videoKey == entry.videoKey', 'fetched.faceLockedAt == entry.faceLockedAt',
                      'acceptsLocalMutation(ticket)', 'revealKey(entry: entry) == key'):
            self.assertIn(token, refresh)
        for name in ('TimelineCell', 'DiaryCardCellHelpers'):
            callback = source(name).split('displayLine(for: entry)')[1].split('guard let resolved')[0]
            self.assertIn('!self.isLockFoamActive', callback)

    def test_same_id_in_pinned_and_day_panel(self):
        rows = [['fiction-A'], ['fiction-B', 'fiction-A']]
        paths = [(s, r) for s, group in enumerate(rows) for r, entry in enumerate(group)
                 if entry == 'fiction-A']
        self.assertEqual(paths, [(0, 0), (1, 1)])
        body = source('TimelineSections').split('func applyLockChanged')[1].split('\n    }')[0]
        self.assertIn('tableIndexPath(forEntryRow: row, section: section)', body)
        self.assertIn('elementsEqual', body)
        self.assertEqual(body.count('BearyLockRowUpdate.reconfigure('), 1)

    def test_quote_remeasurement_and_offscreen_anchor(self):
        row = source('DiaryLock').split('enum BearyLockRowUpdate')[1]
        self.assertIn('table.rectForRow(at: path).minY', row)
        self.assertEqual(row.count('preservingPosition(table, at: path)'), 2)
        for name in ('TimelineCell', 'DiaryCardCellQuote'):
            self.assertIn('BearyLockRowUpdate.remeasure(tableView, cell: self)', source(name))
        self.assertIn('BearySyncRouter.allowsBearyServerSync(accountId: key.accountId)', source('DiaryLock'))

    def test_fixture_ordering(self):
        # Independent model of the desired event traces. No UIKit or LAContext.
        def run(events, reduce_motion=False, card=False):
            phase, active, results = 'auth', False, []
            for event in events.split():
                if phase == 'done':
                    continue
                if event in ('cancel', 'fail', 'reuse', 'background', 'account', 'relock', 'clear', 'route', 'session', 'offscreen'):
                    phase = 'done'
                    continue
                if event == 'active':
                    active = True
                elif event == 'inactive':
                    active = False
                elif event == 'grant' and phase == 'auth':
                    phase = 'ready'
                elif event == 'finish' and phase == 'playing':
                    phase = 'commit'
                if active and phase == 'ready':
                    phase = 'commit' if reduce_motion else 'playing'
                if active and phase == 'commit':
                    results.extend(['reveal', 'layout'])
                    if not card:
                        results.append('open')
                    phase = 'done'
            return results
        once = ['reveal', 'layout', 'open']
        for events in ('grant active active finish finish', 'active grant grant finish',
                       'active grant inactive finish active'):
            self.assertEqual(run(events), once)
            self.assertEqual(run(events, card=True), ['reveal', 'layout'])
        self.assertEqual(run('grant active', True), once)
        self.assertEqual(run('grant active', True, card=True), ['reveal', 'layout'])
        for interrupt in ('cancel', 'fail', 'reuse', 'background', 'account', 'relock', 'clear', 'route', 'session', 'offscreen'):
            for prefix in ('', 'grant ', 'active grant ', 'active grant inactive finish '):
                self.assertEqual(run(prefix + interrupt + ' active grant finish active'), [])
                self.assertEqual(run(prefix + interrupt + ' active grant finish active', card=True), [])
        self.assertEqual(run('grant finish'), [])

    def test_only_a_fresh_card_tap_navigates_after_reveal(self):
        gate = source('DiaryLock').split('static func openAfterVerification')[1].split('// MARK:')[0]
        self.assertIn('if isRevealed(entry: entry) { action(); return }', gate)
        self.assertLess(gate.index('let revealOnly = sourceView != nil || tappedFoam != nil'),
                        gate.index('requestAccessIfLocked('))
        commit = gate.split('func commit(')[1]
        self.assertLess(commit.index('commitReveal('), commit.index('guard !revealOnly else { return }'))
        self.assertLess(commit.index('guard !revealOnly else { return }'), commit.index('action()'))
        for name in ('Today', 'TimelineTableView', 'DiaryBookEntriesViewController', 'TagEntriesViewController'):
            row = source(name).split('didSelectRowAt indexPath: IndexPath)')[1].split('\n    }')[0]
            self.assertIn('BearyDiaryLock.withTappedFoam(', row)
        row = source('TimelineTableView').split('didSelectRowAt indexPath: IndexPath)')[1]
        self.assertLess(row.index('if BearyDiaryLock.isLockedUnrevealed'), row.index('navigationThrottle.tryFire'))

    def test_no_locked_original_for_preview_or_estimate(self):
        for name, method in (('TimelineTableView', 'estimatedTimelineRowHeight'),
                             ('DiaryCardCell', 'estimatedCardHeight')):
            body = source(name).split('func ' + method)[1].split('\n    }')[0]
            boundary = ('return ceil(insets + date.height + BearySpace.sm + slot)'
                        if name == 'TimelineTableView' else 'return BearyDiaryLock.maskedHeight')
            self.assertLess(body.index('isLockedUnrevealed'), body.index(boundary))
            self.assertLess(body.index(boundary), body.index('entry.content'))
            if name == 'TimelineTableView':
                self.assertLess(body.index('if sealed {'), body.index(boundary))
                self.assertLess(body.index(boundary), body.index('Geometry(entry)'))
        lock = source('DiaryLock')
        self.assertNotIn('lockedPreview(', lock)
        estimate = lock.split('func maskedHeight')[1].split('\n    }')[0]
        for token in ('attributedBody', 'boundingRect', 'imgDims', 'estimatedTextHeight'):
            self.assertNotIn(token, estimate)
        for token in ('entry.content', 'entry.title', 'entry.imgDims', 'entry.images', 'bubbleBodyFractions'):
            self.assertNotIn(token, estimate)
        images = source('DiaryCardCellImages').split('func renderImages(')[1]
        timeline = source('TimelineCell').split('func configure(entry: Entry')[1]
        for block, barrier, read in ((images, 'guard !isLockFoamActive else { return }', 'BearyOwnMediaStore.register'),
                                     (timeline, 'configureSealedCard(entry.cardCallbackBinding, hasMedia: entry.hasSealedMediaSlot)', 'let imageKeys =')):
            self.assertLess(block.index(barrier), block.index(read))
            self.assertLess(block.index(barrier), block.index('bearyStripWidth('))

    def test_commit_checks_route_and_clear_after_disk_read(self):
        code = source('DiaryLock').split('static func openAfterVerification')[1].split('// MARK:')[0]
        for token in ('presenter === chrome.topmostViewController()', 'chrome.currentPage == page',
                      'acceptsLocalMutation(ticket)', 'bindingGeneration == binding', 'view?.visibleRow',
                      'hasUncommittedUpdates', 'pendingOpen === request'):
            self.assertIn(token, code)
        commit = code.split('func commit(')[1]
        self.assertLess(commit.index('let latest = storedLockEntry'), commit.rindex('guard valid()'))
        self.assertLess(commit.rindex('guard valid()'), commit.index('markRevealed'))
        self.assertEqual(commit.count('action()'), 1)
        self.assertIn('BearyLocalClearDurableState.didBeginNotification', source('DiaryLock'))

    def test_duplicate_occurrence_tracks_section_not_first_id(self):
        # Synthetic masked top positions, with the pinned copy growing by 96.
        rows = [('pinned', 'A', 20), ('day', 'A', 212)]
        tapped = rows[1][:2]
        offset = rows[1][2] - 125
        after = [('pinned', 'A', 20), ('new', 'B', 198), ('day', 'A', 360)]
        target = next(top for day, name, top in after if (day, name) == tapped) - offset
        self.assertEqual(target, 273)
        self.assertEqual(after[2][2] - target, offset)
        lock = source('DiaryLock')
        self.assertIn('Dictionary(grouping: rows', lock)
        self.assertIn('BearySealRows.anchor(in: table, paths: paths, preferred: preferred)', lock)
        self.assertIn('preferred.flatMap', source('SealRows'))
        self.assertIn('withTappedFoam(cell?.lockBlurView)', source('TimelineTableView'))
        self.assertIn('group.dayKey == occurrence', source('TimelineDayPanel'))
        self.assertIn('!BearyLockRowUpdate.isReconfiguring', source('DiaryCardCell'))

    def test_fixture_viewport(self):
        # A self-sizing reflow may move both the row and UIKit's estimated offset.
        for top, offset, after, height, expected in [(410, 375, 455, 1700, 420),
                                                     (50, 90, 50, 540, -18),
                                                     (810, 780, 810, 1200, 624)]:
            target = after - (top - offset)
            self.assertEqual(max(-18, min(target, height - 600 + 24)), expected)


if __name__ == '__main__':
    unittest.main()