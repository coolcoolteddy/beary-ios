#!/usr/bin/env python3
"""Source contracts and pure cases; no diary, audio playback or live UIKit."""
from pathlib import Path
import unittest

root = Path(__file__).resolve().parents[1] / 'ios/App/App'
spin = (root / 'BearyIconMotion.swift').read_text()
draft = (root / 'BearyDraftBoxViewControllerActions.swift').read_text()
trash = (root / 'BearyTrashViewControllerRestore.swift').read_text()
trash_batch = (root / 'BearyTrashBatchSelect.swift').read_text()
def between(source, start, end):
    return source.split(start, 1)[1].split(end, 1)[0]

class MotionGuard(unittest.TestCase):
    def test_spinner_gate_and_owner(self):
        start = between(spin, 'static func startSpin(', 'static func stopSpin(')
        self.assertLess(start.index('guard BearyMotion.allowsPersistentAnimation'), start.index('view.layer.add(spin'))
        self.assertLess(start.index('view.layer.add(spin'), start.index('registerSpin(view:'))
        gate = between(spin, 'private static func registerSpin(', '/// 拒绝摇头')
        self.assertIn('weak var view:', spin)
        self.assertIn('persistentAnimationGateNotifications.map', gate)
        self.assertIn('guard !BearyMotion.allowsPersistentAnimation', gate)
        self.assertIn('spinRegistrations.removeAll()', gate)
        self.assertNotIn('startSpin(', gate)

    def test_draft_feedback_follows_write_and_pending_undo(self):
        finish = between(draft, 'private func finishDelete(', 'private func collapseDeletedCardAndRemove(')
        self.assertLess(finish.index('deleteAsyncReporting'), finish.index('guard strongSelf.pendingUndos.contains'))
        self.assertLess(finish.index('if !ok'), finish.index('play(.deleteSwoosh)'))
        for token in ('!strongSelf.isDismissing', 'viewIfLoaded?.window != nil',
                      'currentUser?.id == feedbackAccountId', 'currentAuthEpoch == feedbackAuthEpoch'):
            self.assertLess(finish.index(token), finish.index('play(.deleteSwoosh)'))
        self.assertEqual(finish.count('play(.deleteSwoosh)'), 1)

    def test_synthetic_gate(self):
        def can_feedback(ok, pending, visible, origin, current):
            return ok and pending and visible and origin == current
        for case in [(False,True,True,(1,1),(1,1)), (True,False,True,(1,1),(1,1)),
                     (True,True,False,(1,1),(1,1)), (True,True,True,(1,1),(2,1)),
                     (True,True,True,(1,1),(1,2))]:
            self.assertFalse(can_feedback(*case))
        self.assertTrue(can_feedback(True,True,True,(1,1),(1,1)))

    def test_trash_feedback_follows_durable_success(self):
        restore = between(trash, 'func restoreDeviceOnlyLocally(', 'func reinsertRestoredRow(')
        self.assertLess(restore.index('guard ok else'), restore.index('BearyHaptics.selection()'))
        self.assertEqual(restore.count('BearyHaptics.selection()'), 1)
        self.assertNotIn('deleteSwoosh', restore)

        fake_restore = between(trash, 'func restoreTapped(', 'func restoreDeviceOnlyLocally(')
        self.assertIn('dev-fake-trash', fake_restore)
        self.assertNotIn('BearyHaptics.selection()', fake_restore)

        purge = between(trash, 'let finishPurge:', '彻底删除统一本地先行')
        self.assertLess(purge.index('isStaleTrashRequest'), purge.index('play(.deleteSwoosh)'))
        success = between(purge, 'case .success:', 'case .failure')
        failure = between(purge, 'case .failure', '}\n                }\n            }')
        self.assertIn('play(.deleteSwoosh)', success)
        self.assertIn('BearyHaptics.press()', success)
        self.assertNotIn('deleteSwoosh', failure)
        self.assertNotIn('BearyHaptics.press()', failure)

        fake_purge = between(trash, 'func purgeTapped(', 'BearyConfirmSheet.show')
        self.assertIn('dev-fake-trash', fake_purge)
        self.assertNotIn('deleteSwoosh', fake_purge)

        empty = between(trash, 'func executeEmptyAll(', 'func removeRow(')
        self.assertLess(empty.index('writePurge'), empty.index('play(.deleteSwoosh)'))
        self.assertLess(empty.index('if failedCount > 0'), empty.index('play(.deleteSwoosh)'))
        self.assertIn('if succeeded.isEmpty == false', empty)
        self.assertEqual(empty.count('play(.deleteSwoosh)'), 1)

        batch_restore = between(trash_batch, 'private func batchRestore(', 'private func batchPurge(')
        self.assertLess(batch_restore.index('if ok'), batch_restore.index('BearyHaptics.selection()'))
        self.assertEqual(batch_restore.count('BearyHaptics.selection()'), 1)
        self.assertNotIn('deleteSwoosh', batch_restore)

        batch_purge = between(trash_batch, 'private func batchPurge(', 'private func runTrashSequential(')
        self.assertLess(batch_purge.index('if ok'), batch_purge.index('play(.deleteSwoosh)'))
        self.assertEqual(batch_purge.count('play(.deleteSwoosh)'), 1)
        self.assertIn('BearyHaptics.press()', batch_purge)

        item_restore = between(trash_batch, 'private func restoreTrashItem(', 'private func deleteRestoredItem(')
        item_purge = between(trash_batch, 'private func purgeTrashItem(', '\n}')
        self.assertNotIn('Haptics', item_restore)
        self.assertNotIn('deleteSwoosh', item_purge)

    def test_synthetic_trash_batch_feedback(self):
        def can_batch_feedback(ok, has_real_item):
            return ok and has_real_item
        self.assertFalse(can_batch_feedback(False, True))
        self.assertFalse(can_batch_feedback(True, False))
        self.assertTrue(can_batch_feedback(True, True))

if __name__ == '__main__':
    unittest.main()
