#!/usr/bin/env python3
"""Source wiring + synthetic async mutation interleavings. No real index/data."""
from pathlib import Path
import unittest
import threading

SRC=(Path(__file__).resolve().parents[1]/'ios/App/App/BearySpotlightIndex.swift').read_text()

def part(a,b): return SRC.split(a,1)[1].split(b,1)[0]

class Sim:
    """Deterministic model of one OS mutation with independently queued proof."""
    def __init__(self):
        self.gen=0; self.enabled=False; self.may=True; self.withdraw=True
        self.mutation=None; self.proof=None; self.due=False; self.failures=0
        self.retry=False; self.published=None; self.log=[]; self.unresolved=False
    def invalidate(self, enabled):
        self.gen+=1; self.enabled=enabled; self.due=False; self.failures=0; self.retry=False
        if self.may: self.withdraw=True
        self.drive()
    def ready(self): self.due=True; self.drive()
    def drive(self):
        if self.mutation: return
        if self.withdraw:
            if not self.retry and self.failures<3:
                self.mutation=('delete',self.gen); self.log.append('delete')
            return
        if self.enabled and self.due and self.proof is None:
            self.proof=self.gen; self.due=False; self.log.append('proof')
    def proved(self, valid=True):
        g=self.proof; self.proof=None
        if g!=self.gen or self.withdraw or self.mutation or not self.enabled: self.drive(); return
        if not valid or self.unresolved: return
        self.may=True; self.mutation=('index',g); self.log.append('index')
    def complete(self, success=True, source=True):
        action,g=self.mutation; self.mutation=None
        if action=='delete':
            if success:
                self.may=False; self.withdraw=False; self.failures=0; self.published=None; self.drive()
            else:
                self.may=True; self.withdraw=True; self.failures+=1; self.retry=self.failures<3
            return
        if success and g==self.gen and source and self.enabled:
            self.published=g; return
        self.withdraw=True
        if g==self.gen and source and self.enabled: self.due=False
        self.drive()
    def retry_due(self): self.retry=False; self.drive()

class SpotlightWithdrawal(unittest.TestCase):
    def test_actual_sources_and_no_private_data(self):
        proof=part('private static func makeProof','/// One OS mutation')
        for evidence in ('strictPeopleProjectionEntries','strictPeopleTrashIds','strictPeopleBlockedIds',
                         'Set(rows.compactMap(\\.id)).count == rows.count','trash.union(tombstones)',
                         'entry.isSpotlightIndexable','belongsToOwner(entry, owner: source.owner)','currentSource() == source','currentGeneration() == requested'):
            self.assertIn(evidence,proof)
        self.assertNotIn('loadReadableEntries',proof)
        owner_policy=part('private static func belongsToOwner','/// One OS mutation')
        self.assertIn('entry.isMine != false, let author = entry.authorId',owner_policy)
        self.assertIn('author == owner.accountId',owner_policy)
        self.assertNotIn('return entry.isMine == true',owner_policy)
        actual=part('private static func makeItem','private static func dateString')
        self.assertNotIn('entry.content',actual); self.assertNotIn('entry.images',actual)
        self.assertNotIn('entry.tags',actual); self.assertNotIn('entry.location',actual)
        owner=part('private static func readOwner','private static func makeProof')
        for evidence in ('hasCurrentConfirmedMeCredential(accountId: id','isConfirmedLocalGuest','currentAuthEpoch',
                         'currentSessionGeneration','currentClearEpoch','purgeGeneration','currentWriteSequence',
                         'currentPeopleExposureRevision','BearyPeoplePublicationFence.shared.current()',
                         'hasUnresolvedLocalClear'):
            self.assertIn(evidence,owner)
    def test_actual_async_withdrawal_and_receipts(self):
        launch=(Path(__file__).resolve().parents[1]/'ios/App/App/AppDelegate.swift').read_text()
        self.assertIn('BearySpotlightIndex.install()',launch)
        self.assertIn('BearySpotlightIndex.refreshIfNeeded()',launch)
        self.assertNotIn('DispatchSemaphore',SRC)
        self.assertNotIn('wait(timeout:',SRC)
        install=part('static func install()','/// Opt-in unchanged')
        for e in ('bearyUserDidChange','bearyLocalDataDidClear','bearyPeoplePrivacySourcesDidChange','bearyLocalEntriesDidChange'):
            self.assertIn(e,install)
        invalidate=part('private static func invalidateAndRefresh','private static func readOwner')
        self.assertLess(invalidate.index('requestedGeneration &+= 1'),invalidate.index('queue.async'))
        self.assertLess(invalidate.index('if mayContainItems'),invalidate.index('queue.asyncAfter'))
        self.assertTrue(invalidate.rstrip().endswith('}\n    }'))
        drive=part('private static func drive()','private static func withdraw()')
        self.assertLess(drive.index('if needsWithdrawal'),drive.index('proofQueue.async'))
        self.assertIn('guard currentGeneration() == requested, !mutationInFlight',drive)
        withdraw=part('private static func withdraw()','private static func publish(')
        self.assertIn('withdrawalFailures < 3',withdraw)
        self.assertLess(withdraw.index('"withdrawal-pending"'),withdraw.index('deleteSearchableItems'))
        self.assertLess(withdraw.index('if error == nil'),withdraw.index('removeObject'))
        pub=part('private static func publish(','/// 只写标题与日期')
        self.assertIn('currentSource() == source, currentGeneration() == requested',pub)
        self.assertLess(pub.index('"publication-pending"'),pub.index('indexSearchableItems'))
        self.assertIn('if error == nil && current',pub)
        self.assertIn('needsWithdrawal = true',pub)
        claim=part('private static func submitIfCurrent','private static func publish(')
        self.assertIn('hasUnresolvedLocalClear',claim)
        self.assertIn('dispatchPrecondition(condition: .onQueue(.main))',claim)
        self.assertLess(claim.index('readOwner() == source.owner'),claim.index('stateLock.lock()'))
        self.assertLess(claim.index('stateLock.lock()'),claim.index('guard requestedGeneration == requested'))
        self.assertIn('session.currentAuthEpoch == source.owner.authEpoch',claim)
        self.assertIn('session.currentSessionGeneration == source.owner.sessionGeneration',claim)
        self.assertIn('performIfPeopleExposureCurrent(source.tombstoneRevision)',claim)
        self.assertIn('performIfCurrent(source.publication)',claim)
        self.assertIn('DispatchQueue.main.async',pub)
        self.assertIn('submitIfCurrent(source: source, requested: requested)',pub)
        self.assertIn('index.indexSearchableItems(batch)',pub)
        self.assertIn('offset + maxSubmissionItems',pub)
        self.assertIn('publish(items, source: source, requested: requested, offset: end)',pub)
        store=(Path(__file__).resolve().parents[1]/'ios/App/App/BearyEntrySyncStore.swift').read_text()
        fence=store.split('func performIfCurrent(',1)[1].split('func begin()',1)[0]
        self.assertIn('lock.withLock',fence)
        self.assertLess(fence.index('writers == 0, generation == expected'),fence.index('submission()'))
        transport=(Path(__file__).resolve().parents[1]/'ios/App/App/BearySyncTransport.swift').read_text()
        tomb=transport.split('static func performIfPeopleExposureCurrent(',1)[1].split('private static func notePeopleExposureChange',1)[0]
        self.assertIn('guard lock.try()',tomb)
        self.assertLess(tomb.index('currentPeopleExposureRevision() == expected'),tomb.index('submission()'))
        self.assertLess(invalidate.index('stateLock.lock()'),invalidate.index('BearySpotlightIndexing.setEnabled(setting)'))
        clear=(Path(__file__).resolve().parents[1]/'ios/App/App/BearySettingsViewControllerDelete.swift').read_text()
        clear_entry=clear.split('static func performClearLocalDataShared',1)[1].split('private static func clearSingleBucketLocalData',1)[0]
        self.assertLess(clear_entry.index('BearyLocalClearDurableState.markUnresolved()'),clear_entry.index('BearyBroadcast.post(name: BearyLocalClearDurableState.didBeginNotification)'))
        self.assertLess(clear_entry.index('BearyBroadcast.post(name: BearyLocalClearDurableState.didBeginNotification)'),clear_entry.index('BearySpotlightIndex.refreshIfNeeded()'))
        self.assertLess(clear_entry.index('DispatchQueue.global'),clear_entry.index('BearyLocalClearDurableState.drainAdmittedLocalMutations()'))
        self.assertLess(clear_entry.index('BearyLocalClearDurableState.drainAdmittedLocalMutations()'),clear_entry.index('clearSingleBucketLocalData()'))
        durable=(Path(__file__).resolve().parents[1]/'ios/App/App/BearyDraftStore.swift').read_text().split('enum BearyLocalClearDurableState',1)[1].split('// =====',1)[0]
        self.assertIn('static let inflightKey = "beary_clear_local_data_inflight"',durable)
        self.assertIn('UserDefaults.standard.bool(forKey: inflightKey)',durable)
        begin=durable.split('static func markUnresolved()',1)[1].split('static func markCompleted()',1)[0]
        self.assertIn('UserDefaults.standard.set(true, forKey: inflightKey)',begin)
        self.assertLess(begin.index('localMutationGeneration &+= 1'),begin.index('UserDefaults.standard.set(true'))
        finish=durable.split('static func markCompleted()',1)[1].split('static func markFailed()',1)[0]
        self.assertIn('UserDefaults.standard.removeObject(forKey: inflightKey)',finish)
        self.assertIn('BearyLocalClearDurableState.markCompleted()',clear_entry)
        self.assertIn('BearyLocalClearDurableState.markFailed()',clear_entry)
        self.assertLess(clear_entry.index('BearySpotlightIndex.refreshIfNeeded()'),clear_entry.index('DispatchQueue.global'))
        self.assertIn('if failures == 0',clear_entry)
    def test_index_inflight_revoked_never_overtakes_withdrawal(self):
        s=Sim(); s.invalidate(True); s.complete(); s.ready(); s.proved()
        self.assertEqual(s.mutation[0],'index')
        s.invalidate(False); self.assertEqual(s.mutation[0],'index')
        s.complete(); self.assertEqual(s.mutation[0],'delete')
        s.complete(); self.assertIsNone(s.published); self.assertEqual(s.log,['delete','proof','index','delete'])
    def test_stale_proof_clears_currently_old_domain_without_wait(self):
        s=Sim(); s.invalidate(True); s.complete(); s.ready()
        s.invalidate(False); s.proved(); self.assertIsNone(s.mutation)
        self.assertEqual(s.log,['delete','proof']); self.assertFalse(s.may)
        # A previously successful index is actively withdrawn, before debounce.
        s.invalidate(True); s.ready(); s.proved(); s.complete()
        s.invalidate(True); self.assertEqual(s.mutation[0],'delete'); self.assertFalse(s.due)
        s.complete(); s.ready(); s.proved(valid=False); self.assertIsNone(s.published)
    def test_failed_delete_bounds_retries_no_index_then_recover(self):
        s=Sim(); s.invalidate(True); s.ready()
        for i in range(3):
            s.complete(False)
            if i<2: s.retry_due()
        self.assertEqual(s.log,['delete']*3); self.assertTrue(s.withdraw); self.assertIsNone(s.proof)
        s.invalidate(True); self.assertEqual(s.mutation[0],'delete'); s.complete(); s.ready(); s.proved(); s.complete()
        self.assertEqual(s.published,s.gen)
    def test_failed_or_source_stale_os_index_withdraws(self):
        for success,source in [(False,True),(True,False)]:
            s=Sim(); s.invalidate(True); s.complete(); s.ready(); s.proved(); s.complete(success,source)
            self.assertEqual(s.mutation[0],'delete'); s.complete(); self.assertIsNone(s.published)
            self.assertEqual(s.log,['delete','proof','index','delete'])

    def test_unresolved_clear_never_rebuilds_residuals(self):
        s=Sim(); s.invalidate(True); s.complete(); s.ready(); s.proved(); s.complete()
        s.unresolved=True; s.invalidate(True); self.assertEqual(s.mutation[0],'delete')
        s.complete(); s.ready(); s.proved(); self.assertIsNone(s.published)
        s.invalidate(True); s.ready(); s.proved(); self.assertIsNone(s.mutation)
        s.unresolved=False; s.invalidate(True); s.ready(); s.proved(); s.complete()
        self.assertEqual(s.published,s.gen)

    def test_claim_revocation_before_main_submission_and_tombstone_busy(self):
        # Model the actual nonblocking shared admission: a tombstone writer
        # holding the persistence lock must never make a main claim wait.
        lock=threading.Lock(); writer_entered=threading.Event(); release=threading.Event()
        def writer():
            with lock:
                writer_entered.set(); release.wait(2)
        t=threading.Thread(target=writer);t.start();self.assertTrue(writer_entered.wait(1))
        try:
            self.assertFalse(lock.acquire(blocking=False))
        finally:
            release.set();t.join(2)
        self.assertFalse(t.is_alive())
        s=Sim();s.invalidate(True);s.complete();s.ready();s.invalidate(False)
        s.proved();self.assertNotIn('index',s.log)

if __name__=='__main__': unittest.main()
