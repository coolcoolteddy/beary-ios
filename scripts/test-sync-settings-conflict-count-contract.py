#!/usr/bin/env python3
"""Synthetic projection and actual source wiring, without diary content."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / 'ios/App/App'
source = (app / 'BearySyncSettingsViewController.swift').read_text()
visibility = (app / 'BearyConflictSnapshotsViewController.swift').read_text()
direct = source.split('private func renderSyncStateDirect()', 1)[1].split('private func render()', 1)[0]
animated = source.split('private func render()', 1)[1].split('private func renderContent(', 1)[0]
body = source.split('private func renderContent(', 1)[1].split('@objc private func wifiOnlyChanged', 1)[0]
signature = source.split('private func syncPageSignature(', 1)[1].split('private func renderSyncStateDirect()', 1)[0]


class Projection:
    def __init__(self):
        self.reads = self.renders = 0
        self.last = self.shown = None

    def refresh(self, visible, enabled=True, deleting=False, force=False):
        self.reads += 1
        receipt = (len(visible), enabled, deleting)
        if not force and self.last == receipt:
            return
        self.last = receipt
        self.shown = len(visible)
        self.renders += 1


class TestConflictCount(unittest.TestCase):
    def test_changed_and_unchanged_refresh_read_once(self):
        p = Projection()
        p.refresh(['a'])
        p.refresh(['a'])
        self.assertEqual((p.reads, p.renders, p.shown), (2, 1, 1))
        p.refresh(['a', 'b'])
        self.assertEqual((p.reads, p.renders, p.shown), (3, 2, 2))
        p.refresh(['a', 'b'], enabled=False)
        self.assertEqual((p.reads, p.renders), (4, 3))

    def test_never_keep_count_across_privacy_or_account_refresh(self):
        p = Projection()
        p.refresh(['fictional'])
        p.refresh([])  # newly hidden, or empty current account
        self.assertEqual(p.shown, 0)
        p.refresh([], force=True)
        self.assertEqual((p.reads, p.renders, p.shown), (3, 3, 0))

    def test_actual_source_reads_in_one_helper_only(self):
        self.assertEqual(source.count('BearyConflictSnapshotsViewController.visibleConflicts('), 1)
        self.assertIn('accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId', source)
        for path in (direct, animated):
            self.assertEqual(path.count('currentVisibleConflictCount()'), 1)
            self.assertLess(path.index('currentVisibleConflictCount()'), path.index('syncPageSignature(conflictCount: conflictCount)'))
            self.assertLess(path.index('syncPageSignature(conflictCount: conflictCount)'), path.index('renderContent(conflictCount: conflictCount)'))
        self.assertNotIn('visibleConflicts(', body + signature)
        self.assertIn('String(conflictCount)', signature)
        self.assertIn('if conflictCount > 0', body)
        self.assertIn('guard signature != lastRenderedSignature else { return }', direct)
        self.assertIn('BearyMotion.crossfade(contentStack)', animated)

    def test_preserve_existing_privacy_filter(self):
        self.assertIn('return entry.isContentVisible', visibility)
        self.assertIn('return !archiveUnreadable', visibility)


if __name__ == '__main__':
    unittest.main()
