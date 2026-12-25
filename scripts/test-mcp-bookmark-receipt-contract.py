#!/usr/bin/env python3
"""Source wiring and synthetic command/receipt cases, no MCP traffic or diary data."""
from pathlib import Path
import unittest

ROOT=Path(__file__).resolve().parents[1]/'ios/App/App'
MCP=(ROOT/'BearyMCPInboxSync.swift').read_text()
STORE=(ROOT/'BearySyncTransport.swift').read_text()

class Fixture:
    def __init__(self):
        self.live={}; self.removed={}; self.scope=1; self.visible=True; self.known=True; self.writes=0
    def state(self,id,scope):
        if not self.visible or not self.known or scope!=self.scope or (id in self.live and id in self.removed): return None
        return id in self.live
    def command(self,id,desired,scope,*,fail=False,replay=False):
        before=self.state(id,scope)
        if before is None:return None
        if replay:return before if before==desired else None
        if fail:return None
        if before!=desired:
            self.writes+=1
            if desired:self.live[id]=self.writes; self.removed.pop(id,None)
            else:self.live.pop(id,None); self.removed[id]=self.writes
        actual=self.state(id,scope)
        return actual if actual==desired else None

class Contract(unittest.TestCase):
    def test_actual_write_and_strict_receipt(self):
        f=Fixture(); self.assertIsNone(f.command('a',True,1,fail=True)); self.assertEqual(f.writes,0)
        self.assertTrue(f.command('a',True,1)); self.assertTrue(f.command('a',True,1)); self.assertEqual(f.writes,1)
        self.assertFalse(f.command('a',False,1)); self.assertFalse(f.command('a',False,1)); self.assertEqual(f.writes,2)
        write=MCP.split('private static func commitFavorite(',1)[1].split('private static func delete(',1)[0]
        self.assertIn('BearyBookmarkSyncStore.setBookmarked',write)
        self.assertIn('admission: scope.admission',write)
        self.assertIn('case .failed:',write)
        self.assertIn('verifiedFavoriteReply',write)
        self.assertNotIn('favoriteOverride',MCP)
        self.assertNotIn('BearyBookmarkStore.toggle',MCP)
        self.assertIn('confirmedBookmarkState',MCP)
        self.assertIn('confirmedFavorite: actual',MCP)
        self.assertNotIn('savedDict["favorite"]',MCP)

    def test_unknown_or_conflicting_table_never_false_success(self):
        f=Fixture(); f.known=False
        self.assertIsNone(f.command('a',False,1)); self.assertEqual(f.writes,0)
        f.known=True; f.live['a']=1; f.removed['a']=2
        self.assertIsNone(f.command('a',True,1,replay=True)); self.assertEqual(f.writes,0)
        proof=STORE.split('static func confirmedBookmarkState(',1)[1].split('static func toggle(',1)[0]
        self.assertIn('strictTable(forKey: key(accountId: accountId))',proof)
        self.assertIn('strictTable(forKey: removedKey(accountId: accountId))',proof)
        self.assertIn('live[entryId] == nil || removed[entryId] == nil',proof)

    def test_scope_and_protection_before_write_and_response(self):
        f=Fixture(); self.assertTrue(f.command('a',True,1)); f.scope=2
        self.assertIsNone(f.command('a',False,1)); self.assertIsNone(f.command('a',True,1,replay=True))
        f.visible=False; self.assertIsNone(f.command('a',True,2,replay=True)); self.assertEqual(f.writes,1)
        src=MCP.split('struct FavoriteCommandScope',1)[1].split('static func isFavoriteUpdate',1)[0]
        for token in ['BearyBookmarkStore.currentOwner() == owner','currentClearEpoch == clearEpoch','purgeGeneration(forAccountId: accountId) == purgeGeneration','!SessionManager.shared.authUnknown','remoteAdmissionIsCurrent(admission)']:
            self.assertIn(token,src)
        self.assertLess(MCP.index('let favoriteScope = BearyMCPCommandExecutor.FavoriteCommandScope'),MCP.index('BearyAPI.shared.mcpCommandsClaim'))
        proof=MCP.split('private static func favoriteEntry(',1)[1].split('static func verifiedFavoriteReply(',1)[0]
        for token in ['strictReceiptEntries','rows.count == 1','BearyMCPEntryVisibility.isVisible','strictPeopleTrashIds','strictPeopleBlockedIds','privacy.isCurrent()','scope.isCurrent()']:
            self.assertIn(token,proof)
        writer=STORE.split('private static func mutate(entryId:',1)[1].split('private static func mutateLocked(',1)[0]
        self.assertLess(writer.index('admission == clearGeneration'),writer.index('mutateLocked'))

    def test_cached_ack_never_reexecutes_or_returns_stale_bit(self):
        f=Fixture(); self.assertTrue(f.command('a',True,1)); self.assertTrue(f.command('a',True,1,replay=True))
        self.assertFalse(f.command('a',False,1)); self.assertIsNone(f.command('a',True,1,replay=True)); self.assertEqual(f.writes,2)
        post=MCP.split('private func post(command:',1)[1].split('// MARK: - executed',1)[0]
        self.assertIn('verifiedFavoriteReply',post)
        self.assertIn('sanitizedForStorage(result)',post)
        self.assertNotIn('setBookmarked',post)
        self.assertLess(post.index('verifiedFavoriteReply'),post.index('mcpCommandResult'))
        self.assertIn('favoriteScope.isCurrent(), Self.hasActiveKey',post)

    def test_favorite_only_does_not_rewrite_primary(self):
        update=MCP.split('private static func update(payload:',1)[1].split('private static func commitFavorite',1)[0]
        self.assertLess(update.index('commitFavoriteUpdate(favorite'),update.index('updated.updatedAt = Date.nowMs'))
        self.assertIn('if requestedFavorite != nil',update)
        self.assertIn('strictEntry',update)
        mixed=MCP.split('private static func commitFavoriteUpdate(',1)[1].split('private static func commitFavorite(',1)[0]
        self.assertLess(mixed.index('!hasPrimaryPatch, bookTarget == nil'),mixed.index('runDiaryDiskWriteSync'))
        self.assertLess(mixed.index('runDiaryDiskWriteSync'),mixed.index('exactEntryBaseline(current, original)'))
        self.assertLess(mixed.index('exactEntryBaseline(current, original)'),mixed.index('upsertEntry'))
        self.assertIn('removeFromOtherDays: dateMoved',mixed)
        self.assertNotIn('removeEntry(',mixed)
        self.assertNotIn('localUpsert',mixed)
        for t in ['committed_fields','unconfirmed_fields','committedFields.append("entry")','committedFields.append("book")','saved.assignmentUpdatedAt[id] != nil','scope: scope, expectedEntry: expected']:
            self.assertIn(t,mixed)
        self.assertIn('favoriteProof?.isCurrent()',MCP)

    def test_mixed_steps_fail_closed_and_report_partial(self):
        def mixed(baseline_current,entry_ok,book_ok,bookmark_ok):
            committed=[]
            if not baseline_current:return False,committed,[]
            if not entry_ok:return False,committed,['entry']
            committed.append('entry')
            if not book_ok:return False,committed,['book']
            committed.append('book')
            if not bookmark_ok:return False,committed,['bookmark']
            return True,committed,[]
        self.assertEqual(mixed(False,True,True,True),(False,[],[]))
        self.assertEqual(mixed(True,False,True,True),(False,[],['entry']))
        self.assertEqual(mixed(True,True,False,True),(False,['entry'],['book']))
        self.assertEqual(mixed(True,True,True,False),(False,['entry','book'],['bookmark']))
        self.assertEqual(mixed(True,True,True,True),(True,['entry','book'],[]))

if __name__=='__main__':unittest.main()
