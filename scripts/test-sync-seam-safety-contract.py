#!/usr/bin/env python3
"""Source contracts and synthetic delayed-callback lease cases; no real data/transport."""
from dataclasses import dataclass, replace
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (ROOT / 'BearyChromeTopBar.swift').read_text()
kick = (ROOT / 'BearyEntrySyncKick.swift').read_text()
runner = (ROOT / 'BearyEntrySyncHelpers.swift').read_text()
timeline = (ROOT / 'BearyTimelineEntry.swift').read_text()
def part(text, start, end): return text.split(start, 1)[1].split(end, 1)[0]

@dataclass(frozen=True)
class Context:
    account: int = 1
    auth_epoch: int = 1
    road: str = 'lan'
    route_epoch: int = 1
    cloud: bool = True
    lan: bool = True
    network_blocked: bool = False
    state: str = 'syncing'

    def current(self, expected, generation, expected_generation):
        return generation == expected_generation and (self.cloud or self.lan) and self.account is not None and self == expected

class Safety(unittest.TestCase):
    def test_no_renderer_manual_confirmation(self):
        renderer = part(source, 'func refreshSyncSeam(', 'private func cancelSyncSeamDelay')
        self.assertNotIn('syncNow(', renderer)
        self.assertNotIn('kickAll(', renderer)
        self.assertNotIn('markFirstSyncConfirmed', renderer)
        # No tap/retry callback may call the general first-sync-confirming API:
        # the failed snapshot has no exact route/epoch/peer proof.
        self.assertNotIn('.syncNow(', source)
        self.assertNotIn('onRetryTap', source)
        self.assertNotIn('retryTapped', source)
        self.assertIn('markFirstSyncConfirmed(peerDeviceId:', part(kick, 'func syncNow(', 'func attachManualBackgroundTask('))

    def test_failure_guidance_is_not_an_implicit_route_confirmation(self):
        # All of these route/peer scenarios are deliberately handled by the
        # same production fail-closed branch. None may get a fake retry button.
        # The deliberate pull remains a separate event that can start manual sync.
        failure = part(source, 'case .failed:\n            cancelSyncSeamDelay()', 'case .usingLocal:')
        interactivity = part(source, 'func updateSyncSeamInteractivity()', '/// 同步态广播')
        for scenario in (
            'iCloud failed, different unconfirmed LAN peer connected',
            'LAN failed, original peer disconnected',
            'LAN failed, different peer connected and confirmed',
            'LAN and iCloud mixed failures, latest road differs',
            'iCloud failed, same current route but no original epoch proof',
        ):
            with self.subTest(scenario=scenario):
                self.assertIn('settings.data_status.sync_failed', failure)
                self.assertIn('settings.sync_seam.pull', failure)
                self.assertIn('kind: .failed', failure)
                self.assertNotIn('syncNow(', failure)
                self.assertIn('seam.isUserInteractionEnabled = false', interactivity)
                self.assertNotIn('.button', interactivity)
                self.assertNotIn('accessibilityActivate()', source)
        manual = part(timeline, 'func beginCustomPullRefresh()', 'func endCustomPullRefresh()')
        self.assertIn('beginPullSyncSeam(willSync: willSync)', manual)
        self.assertIn('if willSync { BearyEntrySync.shared.syncNow() }', manual)
        self.assertLess(manual.index('BearyEntrySync.shared.syncNow()'), manual.index('if throttled'))
        self.assertIn('extraLegRoadKinds[key] = nil', runner)

    def test_local_and_throttled_completion_not_success(self):
        begin = part(source, 'func beginPullSyncSeam(', 'func finishPullSyncSeam(')
        finish = part(source, 'func finishPullSyncSeam(', '/// 离线横幅')
        self.assertNotIn('kind: .synced', begin + finish)
        self.assertNotIn('kind: .syncing', begin)
        self.assertNotIn('BearyHaptics.selection', finish)
        self.assertIn('guard willSync, !syncSeamOffline', begin)
        self.assertIn('if !syncSeamShownSyncing { syncSeamManualPullHapticPending = false }', finish)
        self.assertIn('beginPullSyncSeam(willSync: willSync)', timeline)
        self.assertLess(timeline.index('BearyEntrySync.shared.syncNow()'), timeline.index('if throttled {\n            endCustomPullRefresh()'))

    def test_recent_list_read_does_not_consume_a_manual_sync(self):
        manual = part(timeline, 'func beginCustomPullRefresh()', 'func endCustomPullRefresh()')
        self.assertIn('if isCustomPullRefreshing || timelineState == .loading', manual)
        self.assertIn('BearyEntrySync.shared.displaySyncState == .syncing', manual)
        self.assertIn('lastTimelineFirstPageSuccessAt, interval: 5', manual)
        self.assertEqual(manual.count('BearyEntrySync.shared.syncNow()'), 1)
        # The parent returns before dispatch; this exact causal ordering
        # must reverse independently of identity or presentation assertions.
        self.assertLess(manual.index('BearyEntrySync.shared.syncNow()'), manual.index('if throttled'))
        self.assertIn('let willSync = BearyEntrySync.shared.displayAccountId != nil', manual)
        self.assertIn('if willSync { BearyEntrySync.shared.syncNow() }', manual)
        self.assertLess(manual.index('if throttled'), manual.index('reloadTimeline(keepSelectedDay: true)'))
        self.assertIn('if throttled {\n            endCustomPullRefresh()\n            return', manual)
        # Synthetic gesture policy, not a transport receipt: manual admission
        # is independent of first-page freshness, actual running legs stay
        # deduplicated, and an unresolved identity never starts a sync.
        def gesture(*, recent_page=False, has_rows=True, state='usingLocal',
                    busy=False, loading=False, account=42):
            if busy or loading or state == 'syncing':
                return (0, 0)
            return (int(account is not None), int(not (recent_page and has_rows)))
        for state in ('usingLocal', 'failed', 'synced'):
            self.assertEqual(gesture(recent_page=True, state=state), (1, 0))
            self.assertEqual(gesture(recent_page=False, state=state), (1, 1))
        self.assertEqual(gesture(recent_page=True, has_rows=False), (1, 1))
        self.assertEqual(gesture(recent_page=True, account=-1), (1, 0))
        self.assertEqual(gesture(recent_page=True, account=None), (0, 0))
        self.assertEqual(gesture(account=None), (0, 1))
        for state in ('usingLocal', 'failed', 'synced'):
            self.assertEqual(gesture(state=state, busy=True), (0, 0))
            self.assertEqual(gesture(state=state, loading=True), (0, 0))
        self.assertEqual(gesture(state='syncing'), (0, 0))

    def test_scope_current_snapshot_before_notification(self):
        self.assertIn('sync.publishedSyncStates[$0]', source)
        self.assertLess(runner.index('self.publishedSyncStates[accountId] = state'),runner.index('name: .bearySyncStateDidPublish'))
        context = part(source, 'private func currentSyncSeamContext()', 'private func invalidateSyncSeamCallbacks()')
        for needle in ('authEpoch:', 'routeEpoch:', 'iCloudEnabled:', 'lanEnabled:', 'networkBlocked:', 'syncSeamContext == context', 'syncSeamGeneration == generation'):
            self.assertIn(needle, context)
        self.assertGreaterEqual(source.count('self.syncSeamCallbackIsCurrent(generation)'), 6)
        self.assertIn('self.syncSeamPendingRequest == request', source)
        self.assertIn('syncSeamView?.cancelTextMorph()', source)

    def test_synthetic_stale_callback_leases(self):
        old = Context()
        self.assertTrue(old.current(old, 1, 1))
        for change in ({'account':2}, {'account':None}, {'auth_epoch':2}, {'road':'iCloud'}, {'route_epoch':2}, {'cloud':False}, {'lan':False}, {'cloud':False,'lan':False}, {'network_blocked':True}, {'state':'synced'}):
            self.assertFalse(replace(old, **change).current(old, 1, 1), change)
        # Returning to same phase after a new round must still reject old work.
        self.assertFalse(old.current(old, 2, 1))
        self.assertFalse(Context(cloud=False,lan=False).current(Context(cloud=False,lan=False),1,1))

if __name__ == '__main__': unittest.main()
