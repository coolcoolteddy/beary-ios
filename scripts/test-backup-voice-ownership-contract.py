#!/usr/bin/env python3
"""Backup voice source wiring and synthetic receipt policy (no user data)."""
import hashlib
import os
import re
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'ios/App/App'
BACKUP = (APP / 'BearyBackup.swift').read_text()
PACKAGE = (APP / 'BearyBackupPackage.swift').read_text()
STORE = (APP / 'BearyEntrySyncStore.swift').read_text()
TOMBSTONE = (APP / 'BearySyncTransport.swift').read_text()
VOICE = (APP / 'BearyVoiceDiary.swift').read_text()


def owner_decision(owners, live, trash, bucket, incoming, current, allowed=True):
    # Mirror only the shared pure Swift policy for Linux contract exercises.
    if owners != 1 or live + trash > 1 or not allowed:
        return 'unavailable'
    if (bucket == 'trash' and live) or (bucket == 'diary' and trash):
        return 'unavailable'
    if not live + trash:
        return 'candidate'
    if not incoming or not current or incoming < 0 or current < 0:
        return 'unavailable'
    return 'keepCurrent' if current > incoming else 'candidate'


def synthetic_stage(source, expected, physical, local_owner, cache, fail=False):
    """Synthetic immutable-key install and mutable stem conflict receipt."""
    actual = hashlib.sha256(source).hexdigest()
    if expected is not None and actual != expected:
        return False
    if physical.exists() and (not local_owner or physical.read_bytes() != source):
        return False
    if fail:
        return False
    target = cache / actual
    target.write_bytes(source)
    return target.read_bytes() == source


class BackupVoiceOwnershipContract(unittest.TestCase):
    def test_shared_policy_real_source_wiring(self):
        self.assertIn('BearyBackupPackage.voiceOwnerDecision(', BACKUP)
        self.assertIn('packageOwnerCount == 1, liveCount + trashCount <= 1', PACKAGE)
        self.assertIn('case .diary: if trashCount != 0', PACKAGE)
        self.assertIn('case .trash: if liveCount != 0', PACKAGE)
        self.assertIn('localVersion > incomingVersion', PACKAGE)
        self.assertIn('local?.voiceKey == hash', BACKUP)
        self.assertIn('else if let old = local?.voiceKey?.nonBlank, old != hash', BACKUP)

    def test_source_claim_and_playback_path(self):
        body = BACKUP.split('private static func prepareBackupVoice(', 1)[1].split('/// 返回报告', 1)[0]
        self.assertIn('refs.count <= 1', body)
        self.assertIn('sources.mediaRefs[originalKey]', body)
        self.assertIn('digest != originalKey.lowercased()', body)
        self.assertIn('digest != mapped', body)
        self.assertIn('localFiles.count <= 1', body)
        self.assertIn('fileHash(at: file) == hash', body)
        self.assertIn('installMediaFile(from: source, expectedHash: hash)', body)
        self.assertIn('ensurePersistentMedia(forKey: hash)', body)
        self.assertNotIn('removeItem(', body)
        self.assertNotIn('copyItem(', body)
        self.assertNotIn('voiceFallbackOwners', BACKUP)
        self.assertNotIn('restoredVoiceIds', BACKUP)
        resolver = VOICE.split('static func audioURL(for entry:',1)[1].split('/// 时长文案',1)[0]
        self.assertLess(resolver.index('audioURL(forEntryId:'), resolver.index('entry.voiceKey'))
        self.assertIn('localMediaFileURL(forKey: voiceKey)', resolver)
        self.assertIn('linkItem(at: staged, to: dest)', resolver)
        self.assertNotIn('copyItemReplacing', resolver)
        self.assertIn('fileHash(at: staged) == voiceKey', resolver)
        self.assertIn('verifyMediaFile(at: $0, expectedHash: voiceKey)', BACKUP)

    def test_current_primary_and_tombstone_contract(self):
        read = STORE.split('static func strictBackupVoiceOwners(',1)[1].split('/// People exposure',1)[0]
        self.assertIn('strictReceiptEntries(in: dir', read)
        self.assertIn('stagedMatches.isEmpty', read)
        self.assertIn('absent.contains($0)', read)
        self.assertIn('!recoveryMatches.contains', read)
        self.assertIn('matching: nil', read)
        self.assertIn('sanitizedFileStem(replacingWith: "-").precomposedStringWithCanonicalMapping.lowercased()', read)
        self.assertIn('localVoiceStems:', BACKUP)
        self.assertIn('sources.stemOwners[stem]', BACKUP)
        self.assertIn('BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch', BACKUP)
        self.assertIn('SessionManager.shared.currentAuthEpoch == authEpoch', BACKUP)
        guard = TOMBSTONE.split('static func strictBackupVoiceTombstones(',1)[1].split('static func records(',1)[0]
        self.assertIn('backup == primary', guard)
        self.assertIn('.corrupt-', guard)
        self.assertNotIn('loadStrict(', guard)
        self.assertIn('case (_, .some(.purge))', BACKUP)
        self.assertIn('BearyPeoplePublicationFence.shared.current() == publication', BACKUP)
        self.assertIn('unchangedSince: trashBaseline', BACKUP)
        write = STORE.split('static func saveAll(accountId: Int, items: [TrashItem], unchangedSince',1)[1].split('let existing',1)[0]
        self.assertLess(write.index('trashFileLock.lock()'), write.index('baseline != currentWriteSequence()'))
        self.assertLess(write.index('baseline != currentWriteSequence()'), write.index('noteTrashWrite()'))

    def test_actual_record_receipt_before_followup(self):
        sync = BACKUP.split('private static func restoreSync(',1)[1]
        live = sync.split('let saved = BearyEntrySync.shared.runDiaryDiskWriteSync(',1)[1].split('existingById[id] = mapped',1)[0]
        self.assertLess(live.index('prepareBackupVoice('), live.index('upsertEntry('))
        self.assertLess(live.index('upsertEntry('), live.index('actual.first?.voiceKey == hash'))
        self.assertLess(live.index('actual.first?.voiceKey == hash'), live.index('restoredEntryIds.insert(id)'))
        trash = sync.split('var preparedTrashVoices',1)[1].split('// 转录 sidecar',1)[0]
        self.assertIn('matches.first?.entrySnapshot?.voiceKey == voice.hash', trash)
        self.assertIn('restoredTrashIds.remove(id)', trash)
        self.assertIn('report.missingMedia += scopedTrashWrites.count', trash)

    def test_synthetic_old_trash_after_restore(self):
        self.assertEqual(owner_decision(1,1,0,'trash',10,30), 'unavailable')
        self.assertEqual(owner_decision(1,0,1,'diary',30,10), 'unavailable')
        self.assertEqual(owner_decision(2,0,0,'trash',30,None), 'unavailable')
        self.assertEqual(owner_decision(1,2,0,'diary',30,10), 'unavailable')
        self.assertEqual(owner_decision(1,0,0,'diary',30,None,False), 'unavailable')
        self.assertEqual(owner_decision(1,1,0,'diary',10,30), 'keepCurrent')
        self.assertEqual(owner_decision(1,1,0,'diary',None,30), 'unavailable')
        self.assertEqual(owner_decision(1,0,0,'trash',30,None), 'candidate')

    def test_synthetic_preserve_re_recording_on_conflict_and_failure(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            cache = root / 'cache'; cache.mkdir()
            mutable = root / 'synthetic-entry.m4a'
            mutable.write_bytes(b'fresh-recording')
            self.assertFalse(synthetic_stage(b'old-recording',None,mutable,True,cache))
            self.assertEqual(mutable.read_bytes(),b'fresh-recording')
            self.assertFalse(synthetic_stage(b'fresh-recording',None,mutable,True,cache,True))
            self.assertEqual(mutable.read_bytes(),b'fresh-recording')
            self.assertEqual(list(cache.iterdir()),[])
            self.assertTrue(synthetic_stage(b'fresh-recording',None,mutable,True,cache))
            self.assertEqual(mutable.read_bytes(),b'fresh-recording')

    def test_scope_includes_recording_without_payload_voice_fields(self):
        # Current local voice markers can only broaden rejection, not serve
        # as proof. The source owner decision still rejects cross-domain.
        def stem(id): return re.sub(r'[^A-Za-z0-9_-]', '-', id).lower()
        local_voice_ids = {'local-entry'}
        payload_voice_ids = set()
        payload_owner_ids = {'LOCAL-entry', 'local-entry', 'other'}
        protected_stems = {stem(x) for x in local_voice_ids}
        scoped = payload_voice_ids | {x for x in payload_owner_ids if stem(x) in protected_stems}
        self.assertEqual(scoped, {'LOCAL-entry', 'local-entry'})
        aliases = {x for x in payload_owner_ids if stem(x) == stem('local-entry')}
        self.assertNotEqual(aliases, {'local-entry'})
        self.assertEqual(stem('local/entry'), stem('local-entry'))
        self.assertEqual(owner_decision(1,1,0,'trash',10,30), 'unavailable')

    def test_source_scope_fences_clear_and_aliases(self):
        self.assertIn('currentSessionGeneration == sessionGeneration', BACKUP)
        self.assertIn('purgeGeneration(forAccountId: accountId) == purgeGeneration', BACKUP)
        self.assertIn('currentClearEpoch == clearEpoch', BACKUP)
        self.assertIn('scopeIsCurrent() { report.cancelled = true }', BACKUP)
        self.assertIn('sources.stemOwners[stem] == Set([entryId])', BACKUP)
        self.assertIn('ids.formUnion(alias)', BACKUP)
        self.assertIn('trash.contains(where: { $0.id != entryId', BACKUP)
        self.assertIn('localStems.contains(stem)', BACKUP)
        self.assertIn('!live.contains(where: hasVoice)', BACKUP)
        self.assertIn('!trashed.compactMap(\\.entrySnapshot).contains(where: hasVoice)', BACKUP)
        self.assertIn('voiceSources.ownerCounts[$0.entryId] == nil', BACKUP)
        self.assertIn('let existing = BearyDiaryBookStore.localEntries(accountId: accountId)', BACKUP)
        self.assertLess(BACKUP.index('for ref in payload.media {'), BACKUP.index('let existing = BearyDiaryBookStore.localEntries(accountId: accountId)'))
        self.assertIn('for entry in existing {', BACKUP)
        self.assertIn('let vaultIds = Set(existing.filter', BACKUP)
        self.assertIn('== ext else { return .unavailable }', BACKUP)
        self.assertIn('guard ids.contains(id) else { return nil }', STORE)

    def test_synthetic_no_clobber_link_race(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory); stage=root/'staged'; dest=root/'voice.m4a'
            stage.write_bytes(b'old-backup')
            dest.write_bytes(b'new-recording')
            with self.assertRaises(FileExistsError): os.link(stage, dest)
            self.assertEqual(dest.read_bytes(), b'new-recording')
            fresh=root/'new-voice.m4a'; os.link(stage, fresh)
            stage.unlink()
            self.assertEqual(fresh.read_bytes(), b'old-backup')

    def test_synthetic_new_legacy_and_modern_source_receipts(self):
        with tempfile.TemporaryDirectory() as directory:
            root=Path(directory);cache=root/'cache';cache.mkdir();physical=root/'new.m4a'
            blob=b'new-backup-recording'; digest=hashlib.sha256(blob).hexdigest()
            self.assertFalse(synthetic_stage(blob,'0'*64,physical,False,cache))
            self.assertFalse(physical.exists())
            self.assertTrue(synthetic_stage(blob,None,physical,False,cache))
            self.assertEqual((cache/digest).read_bytes(),blob)
            self.assertFalse(physical.exists())
            self.assertTrue(synthetic_stage(blob,digest,physical,False,cache))
            physical.write_bytes(b'new-concurrent-owner')
            self.assertFalse(synthetic_stage(blob,digest,physical,True,cache))
            self.assertEqual(physical.read_bytes(),b'new-concurrent-owner')


if __name__ == '__main__':
    unittest.main()
