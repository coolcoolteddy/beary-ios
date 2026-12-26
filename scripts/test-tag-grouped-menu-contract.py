#!/usr/bin/env python3
"""Tag diary menu contracts. Uses only repository text and synthetic indices."""
from pathlib import Path
import re
import unittest

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'

def read(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf8')

wire = read('TagEntriesViewController').split('cell.onMoreRequested = {',1)[1].split('cell.onEmoteChanged',1)[0]
menu = read('DiaryMoreMenu')
sheet = read('ConfirmSheet')


class TagMenu(unittest.TestCase):
    def test_grouped_presenter(self):
        self.assertIn('BearyDiaryMoreMenu.groupedActions(for: entry, in: self,', wire)
        self.assertNotIn('.flatMap', wire)
        self.assertIn('guard let self = self else { return }', wire)
        self.assertIn('guard presentedViewController == nil else { return }', wire)
        self.assertEqual(wire.count('BearyConfirmSheet.'), 1)
        self.assertIn('BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)', wire)
        for page in ('TimelineSections','DiaryBookEntriesViewController','DetailViewControllerActions'):
            self.assertIn('BearyDiaryMoreMenu.groupedActions', read(page))
            self.assertIn('BearyConfirmSheet.showGrouped', read(page))

    def test_handlers_and_guards(self):
        for route in ['handlePinToggle(entry: entry)', 'onEditEntry?(entry)', 'showSnapshot: true',
                      'presentSnapshotList(entry: entry)', 'presentVaultSheet(entry: entry)',
                      'isLocked: entry.isFaceLocked', 'handleLockToggle(entry)',
                      'BearyShareImageOptionsViewController.show(from: self, entry: entry)',
                      'onDeleteEntry?(entry)']:
            self.assertEqual(wire.count(route), 1)
        self.assertIn('BearyBookmarkStore.menuAction', menu)
        self.assertIn('style: .destructive, handler: onDelete', menu)
        self.assertIn('return [editGroup, stateGroup, exportGroup, privacyGroup, deleteGroup]', menu)
        self.assertEqual(re.findall(r'(\w+Group)\.append\(', menu),
                         ['editGroup','stateGroup','stateGroup','exportGroup','exportGroup','privacyGroup','privacyGroup','deleteGroup'])

    def test_shared_dispatch_and_cancel(self):
        for s in ['sheetGroups.flatMap { $0 }', 'for group in sheetGroups', 'row.tag = flatIndex',
                  'flatIndex += 1', 'let action = orderedActions[index]', 'guard !resolved else { return }',
                  'guard index >= 0 && index < orderedActions.count else { return }',
                  'if isBeingDismissed', 'resolveDismissWithoutAction()', 'action.handler?()']:
            self.assertIn(s, sheet)
        groups = [['edit'], ['pin','bookmark'], ['image','snapshot'], ['vault','lock'], ['delete']]
        order = sum(groups, [])
        for events in [['cancel',7], [8,-1,'cancel']] + [[i,7,'cancel'] for i in range(8)]:
            dispatched = []
            for event in events:
                if event == 'cancel':
                    break
                if 0 <= event < len(order):
                    dispatched.append(order[event])
                    break
            self.assertEqual(dispatched, [] if events[0] in ('cancel',8) else [order[events[0]]])


if __name__ == '__main__':
    unittest.main()
