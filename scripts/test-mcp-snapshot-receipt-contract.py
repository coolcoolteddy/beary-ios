#!/usr/bin/env python3
"""Synthetic MCP snapshot permission/restore gates, no network or diary files."""
from pathlib import Path
import unittest

ROOT=Path(__file__).resolve().parents[1]/'ios/App/App'
MCP=(ROOT/'BearyMCPInboxSync.swift').read_text()
CACHE=(ROOT/'BearySnapshot.swift').read_text()
STORE=(ROOT/'BearyEntrySyncStore.swift').read_text()

class Fixture:
    def __init__(self):
        self.scope=1; self.privacy=1; self.visible=True; self.entry_version=10; self.body='current';self.cache='snapshot';self.snapshot_version=1;self.backups=[];self.writes=0
    def capture(self): return (self.scope,self.privacy,self.entry_version,self.snapshot_version)
    def current(self,p):return self.visible and p==self.capture()
    def list(self,p): return self.cache if self.current(p) else None
    def restore(self,p,*,backup_ok=True,commit_ok=True):
        if not self.current(p) or not backup_ok:return None
        self.backups.append(self.body)
        if not commit_ok:return None
        self.body=self.cache;self.writes+=1;self.entry_version+=1;return self.body

class Contract(unittest.TestCase):
    def test_late_privacy_scope_and_snapshot_change(self):
        for change in ('scope','privacy','entry_version','snapshot_version'):
            f=Fixture();p=f.capture();setattr(f,change,getattr(f,change)+1)
            self.assertIsNone(f.list(p));self.assertIsNone(f.restore(p));self.assertEqual(f.writes,0);self.assertEqual(f.backups,[])
        f=Fixture();p=f.capture();f.visible=False
        self.assertIsNone(f.list(p));self.assertIsNone(f.restore(p));self.assertEqual(f.body,'current')

    def test_backup_and_primary_failure(self):
        f=Fixture();p=f.capture();self.assertIsNone(f.restore(p,backup_ok=False));self.assertEqual(f.backups,[]);self.assertEqual(f.body,'current')
        self.assertIsNone(f.restore(p,commit_ok=False));self.assertEqual(f.backups,['current']);self.assertEqual(f.body,'current')
        self.assertEqual(f.restore(p),'snapshot');self.assertEqual(f.writes,1)
        self.assertIsNone(f.restore(p));self.assertEqual(f.writes,1)

    def test_actual_strict_cache_and_receipt(self):
        decoder=CACHE.split('static func verifiedMCPRecord(',1)[1].split('private static func readMCPSnapshotLocked',1)[0]
        for token in ['safeEntryId(entryId) == entryId','isNewerThanSupported','record.snapshots.allSatisfy({ $0.entryId == entryId })','pruned(record.snapshots','record.pendingClear == true']:
            self.assertIn(token,decoder)
        physical=CACHE.split('private static func readMCPSnapshotLocked(',1)[1].split('/// MCP\'s existing background',1)[0]
        for token in ['attributes[.type] as? FileAttributeType == .typeRegular','NSFileReadNoSuchFileError','generation(for: accountId) == expectedGeneration','BearyCrypto.sha256Hex(data)']:
            self.assertIn(token,physical)
        receipt=CACHE.split('static func withCurrentMCPRead<T>',1)[1].split('/// 写缓存',1)[0]
        self.assertIn('ioQueue.sync',receipt);self.assertIn('current.receipt == receipt',receipt)

    def test_actual_restore_queue_and_proof(self):
        restore=MCP.split('private static func restoreSnapshot(',1)[1].split('/// MCP date',1)[0]
        self.assertLess(restore.index('runDiaryDiskWriteSync'),restore.index('exactEntryBaseline(current, original)'))
        self.assertLess(restore.index('withCurrentMCPRead(captured.receipt'),restore.index('saveVerifiedConflictSnapshot'))
        self.assertLess(restore.index('saveVerifiedConflictSnapshot'),restore.index('BearyEntrySyncStore.upsertEntry'))
        self.assertIn('exactEntryBaseline(beforeWrite, current)',restore)
        self.assertIn('saved.updatedAt == updated.updatedAt',restore)
        self.assertIn('BearyEntrySyncStore.contentFingerprint(saved)',restore)
        self.assertNotIn('?? updated',restore)
        self.assertNotIn('localUpsert',restore)
        self.assertIn('unconfirmed_fields',restore)
        backup=STORE.split('static func saveVerifiedConflictSnapshot(',1)[1].split('private static func saveConflictSnapshotLocked',1)[0]
        self.assertIn('queue.sync',backup)
        self.assertEqual(backup.count('strictConflictSnapshots(at: url, entryId: entryId)'),2)
        self.assertIn('decodeArrayForCompleteExport',backup)
        self.assertIn('after.contains { $0.entryId == entryId && $0.content == content && $0.title == title }',backup)

    def test_conflict_writer_keeps_synchronous_nonescaping_gate(self):
        # Optional closure parameters are escaping in Swift. Use a concrete
        # nonescaping gate and a true default for the established legacy writer.
        verified=STORE.split('static func saveVerifiedConflictSnapshot(',1)[1].split('private static func strictConflictSnapshots(',1)[0]
        locked=STORE.split('private static func saveConflictSnapshotLocked(',1)[1].split('/// 读某篇的冲突快照',1)[0]
        legacy=STORE.split('static func saveConflictSnapshot(',1)[1].split('static func saveVerifiedConflictSnapshot(',1)[0]
        self.assertIn('mayCommit: () -> Bool)',verified)
        self.assertIn('queue.sync',verified)
        self.assertIn('mayCommit: mayCommit)',verified)
        self.assertIn('mayCommit: () -> Bool = { true }',locked)
        self.assertNotIn('@escaping',locked)
        self.assertNotIn('queue.async',locked)
        self.assertIn('queue.sync { saveConflictSnapshotLocked(accountId:',legacy)
        self.assertNotIn('mayCommit:',legacy)
        self.assertEqual(locked.count('guard mayCommit() else { return false }'),2)
        self.assertLess(locked.index('guard mayCommit()'),locked.index('snapshots.contains'))
        self.assertLess(locked.rindex('guard mayCommit()'),locked.index('data.writeAtomically'))
        self.assertIn('mayCommit() else { return false }',verified)

    def test_restore_reack_requires_exact_local_digest_not_timestamp(self):
        import hashlib,json
        row={'id':'fixture','version':7,'date':3,'pinned':False,'content':'first'}
        def digest(value):return hashlib.sha256(json.dumps(value,sort_keys=True).encode()).hexdigest()
        receipt={'digest':digest(row),'owner':'session-A'}
        def acknowledge(value,owner,proof):
            return proof is not None and proof['owner']==owner and proof['digest']==digest(value)
        self.assertTrue(acknowledge(row,'session-A',receipt))
        for delta in [{'content':'different same time'},{'date':4},{'pinned':True}]:
            self.assertFalse(acknowledge(dict(row,**delta),'session-A',receipt))
        self.assertFalse(acknowledge(row,'session-B',receipt))
        self.assertFalse(acknowledge(row,'session-A',None))
        proof=MCP.split('private static func matchingRestoreReceipt(',1)[1].split('static func snapshotEntryNoLongerVisible',1)[0]
        for token in ['row_digest','entry_id','admission','version','account','auth','session','clear','purge']:
            self.assertIn(token,proof)
        reply=MCP.split('static func verifiedSnapshotReply(',1)[1].split('private static func restoreSnapshot',1)[0]
        self.assertIn('matchingRestoreReceipt(previous?[restoreReceiptKey]',reply)
        self.assertIn('restoreEntryId: id, restoreDigest: digest',reply)
        final=MCP.split('struct SnapshotCommandProof',1)[1].split('private static let restoreReceiptKey',1)[0]
        self.assertIn('exactEntryDigest(actual) == digest',final)
        post=MCP.split('private func post(command:',1)[1].split('// MARK: - executed',1)[0]
        self.assertLess(post.index('result.removeValue(forKey: "_local_restore_receipt")'),post.index('mcpCommandResult'))
        self.assertIn('restoreReceiptKey: receipt',MCP)

    def test_captured_scope_and_final_post_proof(self):
        execution=MCP.split('private func execute(_ commands:',1)[1].split('private func post(command:',1)[0]
        for start,end in [('if let stored = Self.executedResult','self.post(command: command, result: stored'),
                          ('guard let self = self else { return }','BearyMCPCommandExecutor.execute(commandId:'),
                          ('Self.recordExecuted','self.post(command: command, result: result')]:
            self.assertIn('guard favoriteScope.isCurrent()',execution.split(start,1)[1].split(end,1)[0])
        self.assertNotIn('!isProtected || favoriteScope.isCurrent()',execution)
        proof=MCP.split('struct SnapshotCommandProof',1)[1].split('static func snapshotEntryNoLongerVisible',1)[0]
        self.assertIn('privacy.isCurrent(), scope.isCurrent()',proof)
        self.assertIn('withCurrentMCPRead(receipt',proof)
        self.assertIn('Array($0.prefix(selected.count)) == selected',proof)
        post=MCP.split('private func post(command:',1)[1].split('// MARK: - executed',1)[0]
        self.assertEqual(post.count('if BearyMCPCommandExecutor.isSnapshotCommand(type: command.type)'),2)
        self.assertLess(post.index('verifiedSnapshotReply'),post.index('mcpCommandResult'))
        self.assertLess(post.index('snapshotProof?.isCurrent'),post.index('mcpCommandResult'))
        self.assertIn('snapshotEntryNoLongerVisible',post)
        self.assertIn('sanitizedForStorage(result)',post)
        self.assertNotIn('restoreSnapshot(payload:',post)
        self.assertNotIn('loadSnapshots(entryId:',MCP)

if __name__=='__main__':unittest.main()
