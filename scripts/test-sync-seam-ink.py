"""Synthetic witnesses and live-source contracts. No stores, CloudKit or UIKit runtime."""
import json
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'


def source(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf8')


chrome = source('ChromeTopBar')
host, view = chrome.split('final class BearySyncSeamView: UIView', 1)
render = host.split('func refreshSyncSeam(', 1)[1].split('private func cancelSyncSeamDelay', 1)[0]
terminal = render.split('case .synced:', 1)[1].split('case .failed:', 1)[0]


class SeamInk(unittest.TestCase):
    def test_no_live_success_sink(self):
        for forbidden in ('finishInkAnimation(', 'kind: .synced', 'settings.sync.synced',
                          'BearySyncState.synced.displayText', 'observedRound', 'confirmedEmptyRevision'):
            self.assertNotIn(forbidden, host)
        self.assertIn('guard kind != .synced else { return }', host)
        self.assertNotIn('BearyHaptics.', render)
        for forbidden in ('uploadFraction', 'asyncAfter', 'showSyncSeam(seam, kind: .syncing',
                          'syncSeamLingerWork', 'UIAccessibility.post', 'BearySyncOutbox'):
            self.assertNotIn(forbidden, terminal)
        for required in ('syncSeamShownSyncing = false', 'syncSeamManualPullHapticPending = false',
                         'seam.setSyncProgress(0)', 'hideSyncSeam(seam)', 'kind: .pending',
                         'showSyncSeamOffline(seam)', 'kind: .stale'):
            self.assertIn(required, terminal)
        self.assertIn('kind: .failed', render)
        syncing = render.split('case .synced:')[0]
        self.assertIn('work?.uploadFraction ?? 0', syncing)
        self.assertIn('sync.displaySyncWorkProgress?.seamProgress', syncing)
        self.assertIn('work?.processedCount', syncing)
        visible = source('SyncProgress').split('var seamProgress: Self', 1)[1].split('return visible', 1)[0]
        self.assertIn('visible.downloadedIds = downloadedIds', visible)
        self.assertNotIn('upload', visible)

    def test_mixed_delete_and_duplicate_can_vanish_even_after_readback(self):
        outbox = source('SyncOutbox')
        for code in ('else { return [] }', 'decoded.badRawItems', 'seen.insert($0.entryId).inserted',
                     'items.removeAll { $0.op == op && entryIds.contains($0.entryId) }',
                     '_ = saveLocked(accountId: accountId, items: items)'):
            self.assertIn(code, outbox)
        valid = dict(entryId='a', op='save', attempts=0, nextRetryAtMs=0, updatedAtMs=1)
        for extra in (dict(entryId='b', op='delete', attempts='bad'),
                      dict(valid, op='delete'), dict(valid, entryId='', op='delete')):
            with self.subTest(extra=extra):
                data = json.dumps([valid, extra])
                seen = {}
                for row in json.loads(data):
                    if row['entryId'] and isinstance(row['attempts'], int):
                        seen.setdefault(row['entryId'], row)
                remaining = [r for r in seen.values() if (r['entryId'], r['op']) != ('a', 'save')]
                self.assertEqual(json.loads(json.dumps(remaining)), [])
                self.assertEqual(json.loads(data)[1]['op'], 'delete')
        self.assertNotIn('BearySyncOutbox.clear', chrome)
        self.assertNotIn('BearySyncOutbox.save', chrome)

    def test_refetch_and_day_read_failures(self):
        store = source('EntrySyncStore')
        refetch = store.split('func loadPendingPublishRefetch(', 1)[1].split('func savePendingPublishRefetch', 1)[0]
        for marker in ('else { return [] }', 'decoded.badRawItems', 'return decoded.items'):
            self.assertIn(marker, refetch)
        self.assertIn('guard let entries = loadDay(accountId: accountId, dayKey: dayKey) else { continue }', store)
        self.assertIn('BearyPeoplePublicationFence.shared.retirePreparedRow()', source('EntrySyncRefetch'))
        self.assertNotIn('pendingRefetch', terminal)
        self.assertNotIn('BearyEntrySyncStore', terminal)

    def test_same_name_old_callback_new_task_or_account_aba(self):
        cloud = source('CloudKitSync')
        for marker in ('$0.registerUpload(ids: pendingIds)', '$0.completeUpload(ids: confirmedIds)',
                       'sent.deletedRecordIDs.map { $0.recordName }'):
            self.assertIn(marker, cloud)
        self.assertIn('uploadCompletedIds.formUnion(ids.intersection(uploadRegisteredIds))', source('SyncProgress'))
        active = (7, 12, 4, 'a', 3)  # account, epoch, task, name, version
        for old in ((7, 12, 4, 'a', 1), (7, 10, 1, 'a', 3), (7, 12, 3, 'a', 3)):
            self.assertNotEqual(old, active)
            self.assertEqual((old[0], old[3]), (active[0], active[3]))
        self.assertNotIn('displaySyncWorkProgress', terminal)
        self.assertNotIn('uploadCompletedIds', host)

    def test_three_pulls_lost_callbacks_and_detach(self):
        begin = host.split('func beginPullSyncSeam(', 1)[1].split('func finishPullSyncSeam(', 1)[0]
        self.assertIn('invalidateSyncSeamCallbacks()', begin)
        self.assertIn('syncSeamGeneration &+= 1', host)
        self.assertIn('syncSeamGeneration == generation', host)
        self.assertIn('self.syncSeamView === seam', host)
        self.assertNotIn('syncSeamSyncingVisibleSince = Date()', host)
        self.assertIn('guard window == nil else { return }', view)
        self.assertIn('contentScrollDelta < bounds.height', view)
        self.assertIn('if self.kind == .synced && kind != .synced { cancelFold() }', view)
        self.assertNotIn('DispatchQueue', terminal)

    def test_renderer_and_motion(self):
        self.assertIn('static let inkFold: TimeInterval = 0.22', host)
        self.assertIn('fold.duration = BearySyncSeamTiming.inkFold', view)
        self.assertIn('retract.duration = fold.duration', view)
        self.assertIn('foldInk = UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled', view)
        self.assertIn('if done { foldInk = false }', view)
        self.assertIn('UIAccessibility.reduceMotionStatusDidChangeNotification', view)
        self.assertIn('fits ? Self.checkPath', view)
        self.assertEqual(view.count('CAShapeLayer()'), 4)
        for fn in ('leftPath', 'checkPath'):
            shape = view.split('private static func ' + fn, 1)[1].split('    }', 1)[0]
            self.assertEqual(shape.count('p.addCurve('), 2)


if __name__ == '__main__':
    unittest.main()
