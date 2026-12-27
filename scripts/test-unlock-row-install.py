"""Source contracts for permanent single-entry unlock. Native races run in BearyArchiveRowInstallTests."""
import unittest
from pathlib import Path

APP = Path(__file__).resolve().parents[1] / 'ios/App/App'
def read(name):
    return (APP / ('Beary' + name + '.swift')).read_text(encoding='utf-8')

LOCK = read('DiaryLock')
MENU = LOCK.split('final class LockMenu {')[1].split('private final class UnlockRequest')[0]
REQUEST = LOCK.split('private final class UnlockRequest {')[1].split('// Main-thread capture.')[0]
STORE = read('EntrySyncStore')

class SingleUnlock(unittest.TestCase):
    def ordered(self, body, *tokens):
        offset = 0
        for token in tokens:
            index = body.find(token, offset)
            self.assertGreaterEqual(index, 0, token)
            offset = index + len(token)

    def test_all_callers_and_retirement(self):
        sources = {f.stem: f.read_text(encoding='utf-8') for f in APP.glob('*.swift')}
        routes = ('DetailViewControllerActions', 'TimelineSections', 'DiaryBookEntriesViewController',
                  'TagEntriesViewController')
        self.assertEqual({k for k, v in sources.items() if 'onLockToggle: {' in v},
                         {'Beary' + name for name in routes})
        for name in routes:
            self.ordered(read(name), 'lockMenu.handler(for:', 'window != nil',
                         'sameDisplayedRow(', 'onLockToggle: { handleLockToggle(')
        for name in ('DetailViewController','TimelineViewController',*routes[2:]):
            self.assertIn('lockMenu.leave()', read(name))
        for name in ('TimelineTableView',*routes[2:]):
            self.ordered(read(name), 'weak lockMenu', 'lockMenu === lockMenu')
        for name in ('TimelineViewController', *routes[2:]):
            self.assertIn('lockMenu.revalidate', read(name))
        self.assertIn('!contains(pending.original) { leave() }', MENU)
        self.assertNotIn('setLocked(', LOCK)
        self.assertEqual(sum(v.count('.commitUnlock(') for v in sources.values()), 1)
        self.ordered(LOCK, 'private static func lock(entry:', 'guard !entry.isFaceLocked', 'seedLocalCopyIfAbsent')

    def test_original_grant_only(self):
        self.ordered(MENU, 'currentOwner()', 'captureLocalMutation()', 'UnlockRequest(original)',
                     'self.owner == BearyBookmarkStore.currentOwner()', 'self.pending === request',
                     'self.clear == request.owner.clear', 'request.submit(')
        self.ordered(REQUEST, 'MutationIdentity()', 'RowSnapshot.capture()', 'revealInstances[key]',
                     'retirePreparedRow()', 'live = false', 'owner.active', 'live && revealInstances[key] == instance',
                     '!submitted', 'submitted = true', 'source.current()', 'evaluateOutcome(',
                     'guard active, isCurrent(original)', 'guard outcome == .granted', 'guard source.current()',
                     'runDiaryDiskWriteResult', 'withLocalMutation(owner.clear)', 'commitUnlock(',
                     'source: source, authorized: { self.active }', 'guard self.active', 'isCurrent(self.original)',
                     'self.source.current(at: receipt.publication)', 'finishLockChange(',
                     'self.owner.active', 'self.source.current(at: receipt.publication)', 'completion(receipt.entry)')
        self.assertNotIn('saveDay(', REQUEST)
        self.assertNotIn('seedLocalCopyIfAbsent', REQUEST)
        self.ordered(LOCK, 'private static func markRevealed', 'retirePreparedRow()', 'revealInstances[key] = UUID()',
                     'private static func invalidateReveals', 'retirePreparedRow()', 'backgroundGeneration &+=')

    def test_strict_install_and_readback(self):
        self.ordered(STORE, 'static func commitUnlock(', 'admittedDirectory(', 'installChange(.unlock',
                     'strictPeopleBlockedIds', 'strictPeopleTrashIds', 'case .unlock:', '["face_locked"] = 0',
                     'removeValue(forKey: "face_locked_at")', 'private static func installChange(',
                     'strictReceiptEntries(', 'primaryDayBytes(', 'mayWrite(', 'sameModels([displayed], [original])',
                     'guard original.isFaceLocked, rows[index].isFaceLocked', 'revision + 1',
                     'primaryDayBytes(at: primary) == bytes', 'fence.beforeRowCheck', 'guard authorized()',
                     'performIfPeopleExposureCurrent', 'fence.installRow(', 'didInstall()', 'actual == intended',
                     'sameModels(readback, rows)', 'fence.current() == installed', 'return RowReceipt(')
        self.ordered(STORE, 'func installRow(', 'writers == 0', 'generation == publication',
                     'retirement == checked', 'Darwin.rename(')
        self.ordered(read('TimelineSections'), 'func applyLockChanged(', 'sameDisplayedRow(',
                     'if updated.isFaceLocked {', 'cacheDayEntries(', '} else {', 'dayCacheVersions[')

    def test_tap_bound_before_menu(self):
        proof = STORE.split('struct LockCardProof {')[1].split('static func sameDisplayedRow')[0]
        self.assertNotIn('let original:', proof)
        self.ordered(proof, '.sortedKeys', 'encoder.encode(entry)', 'SHA256.hash', 'original.isFaceLocked',
                     'BearyBeijingDay.dayKey(', 'Self.digest(original)', 'Self.digest(binding)',
                     'generation == current', 'index == row', 'rows.indices.contains(index)',
                     'event == sealed || event == version', 'rows[index]', '== day', 'Self.digest(candidate) == version')
        for cell in ('TimelineCell', 'DiaryCardCell'):
            self.ordered(read(cell), 'lockBlurView.trackMenuPress(on:', '#selector(moreTapped)')
        self.ordered(LOCK, '#selector(beginMenuPress), for: .touchDown', '.touchCancel, .touchUpOutside',
                     'pressedMenuGeneration = menuGeneration', 'func consumeMenuPress()', 'pressedMenuGeneration == menuGeneration')
        self.ordered(LOCK, 'func bind(_ entry:', 'menuGeneration &+= 1', 'func resetForReuse()', 'menuGeneration &+= 1')
        self.ordered(MENU, 'table.indexPath(for: cell) == path', 'table.cellForRow(at: path) === cell',
                     'refreshAfterRejectedTap', 'table.reloadData()')
        for name in ('TimelineTableView','DiaryBookEntriesViewController','TagEntriesViewController'):
            code = read(name)
            timeline = name == 'TimelineTableView'
            start = 'cell.onMoreEntry =' if timeline else 'cell.onMoreRequested ='
            end = 'self.presentTimelineMoreMenu(' if timeline else 'let handleLockToggle ='
            self.ordered(code, 'LockCardProof(', 'cell.lockBlurView.menuGeneration', start, 'weak cell', 'consumeMenuPress()',
                         'callback.isFaceLocked', 'BearyDiaryLock.LockMenu.currentCard(', 'proof?.resolve(',
                         'generation: cell.lockBlurView.menuGeneration, callback: callback)',
                         'refreshAfterRejectedTap', 'return', end)
            block = code.split(start, 1)[1].split(end, 1)[0]
            for wrong in ('.first', 'sourceForCard(', 'resolve()', 'configured.', 'sections['):
                self.assertNotIn(wrong, block)
            if timeline:
                self.ordered(block,'dayKey == sectionDay','entryRow(forTableRow:', 'current[indexPath.section].entries')
            else:
                self.ordered(code, 'cell.configure(with: entry)', 'wireCell(cell, entry: entry, at: indexPath)')
                self.assertIn('self.entries, at: indexPath.row', block)

if __name__ == '__main__':
    unittest.main()
