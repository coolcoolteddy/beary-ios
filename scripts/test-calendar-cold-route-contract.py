#!/usr/bin/env python3
"""Source contract plus synthetic route/read/receipt counts; no diary files or network."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (app / 'BearyTimelineCalendarLoad.swift').read_text()
router = (app / 'BearySyncRouting.swift').read_text()
road = (app / 'BearyEntrySyncRoad.swift').read_text()
cold = source.split('func fetchCalendarMonth(key:', 1)[1].split('private func fetchCalendarMonthFromServer(', 1)[0]
local = source.split('func fetchLocalCalendarMonth(key:', 1)[1].split('func fetchGuestCalendarMonth(', 1)[0]
guest = source.split('func fetchGuestCalendarMonth(key:', 1)[1].split('func calendarMonthArrived(', 1)[0]


def simulate(route, complete, current_route=None, uid_current=True, cached=False, force=False, guest=False):
    if cached and not force:
        return dict(stats=1, probe=0, server=False, cleanup=False, retry=False)
    if guest:
        return dict(stats=1, probe=0, server=False, cleanup=True, retry=False)
    probe = int(route == 'cloud')
    needs = bool(probe and not complete)
    server = uid_current and needs and (current_route or route) == 'cloud'
    return dict(stats=1, probe=probe, server=server, cleanup=not server, retry=not uid_current)


class ColdMonth(unittest.TestCase):
    def test_current_routes_do_not_probe_archive(self):
        for route in ('local', 'iCloud', 'lan'):
            for complete in (True, False):
                result = simulate(route, complete)
                self.assertEqual(result, dict(stats=1, probe=0, server=False, cleanup=True, retry=False))

    def test_legacy_cloud_probe_and_recheck(self):
        self.assertEqual(simulate('cloud', False)['probe'], 1)
        self.assertTrue(simulate('cloud', False)['server'])
        self.assertFalse(simulate('cloud', True)['server'])
        self.assertFalse(simulate('cloud', False, current_route='local')['server'])
        stale = simulate('cloud', False, uid_current=False)
        self.assertTrue(stale['cleanup'] and stale['retry'])
        self.assertFalse(stale['server'])

    def test_guest_and_cache_paths_preserved(self):
        self.assertEqual(simulate('cloud', False, guest=True)['probe'], 0)
        self.assertEqual(simulate('cloud', False, cached=True)['probe'], 0)
        self.assertEqual(simulate('cloud', False, cached=True, force=True)['probe'], 1)

    def test_real_source_and_unmodified_local_stats(self):
        self.assertIn('kind == .cloud', router)
        self.assertIn('roadKindByAccount[accountId] ?? .local', road)
        self.assertLess(cold.index('fetchLocalCalendarMonth(key: key)', cold.index('fetchGuestCalendarMonth')), cold.index('needsServerRefresh: Bool'))
        self.assertEqual(cold.count('BearyEntrySyncStore.loadAllEntries('), 1)
        self.assertLess(cold.index('if let gateUid, BearySyncRouter.allowsBearyServerSync(accountId: gateUid)'), cold.index('BearyEntrySyncStore.loadAllEntries('))
        self.assertIn('needsServerRefresh = false', cold)
        self.assertIn('guard needsServerRefresh,', cold)
        self.assertEqual(cold.count('BearySyncRouter.allowsBearyServerSync(accountId: gateUid)'), 2)
        self.assertIn('self?.calendarFetching.remove(key)', cold)
        self.assertIn('self?.fetchCalendarMonth(key: key, force: true)', cold)
        self.assertIn('self.calendarFetching.remove(key)', cold)
        self.assertIn('!calendarLocalMerging.contains(key)', local)
        self.assertIn('let isComplete = completeEntries != nil', local)
        for body in (local, guest):
            self.assertIn('BearyEntrySyncStore.loadAllEntries', body)
            self.assertIn('BearyEntrySyncStore.loadReadableEntries', body)
            self.assertIn('!entry.isArchived', body)
            self.assertIn('tzName: entry.tzName', body)
            self.assertIn('strongSelf.calendarMonthArrived(key: key)', body)
        self.assertIn('guard !unchanged else { return }', local)


if __name__ == '__main__':
    unittest.main()
