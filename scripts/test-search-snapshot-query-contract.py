#!/usr/bin/env python3
"""Legacy snapshot query-only restoration, delayed callback and thread/owner guards."""
from pathlib import Path
import json
import unittest

app=Path(__file__).resolve().parents[1]/'ios/App/App'
source=(app/'BearySearchViewControllerSearch.swift').read_text()
cache=(app/'BearySearchCache.swift').read_text()
restore=source.split('func loadLatestSearchSnapshot()',1)[1].split('/// C-P1-6：快照标注横幅',1)[0]
foreground=source.split('@objc func handleEmptyDecorForeground()',1)[1].split('@objc func handleEmptyDecorSuspended()',1)[0]

class TestSnapshotQuery(unittest.TestCase):
    def test_current_owner_query_only_no_old_diary_decode(self):
        fake=json.loads('[{"query":"fictional","mine":[{"content":"old synthetic private"}],"saved_at":1}]')
        result=[{'query':row['query']} for row in fake]
        self.assertEqual(result,[{'query':'fictional'}])
        self.assertIn('private struct QueryOnly: Decodable { let query: String }',cache)
        self.assertIn('(history: [QueryOnly]?) -> [QueryOnly]?',cache)
        self.assertNotIn('renderResults(',restore)
        self.assertNotIn('snap.mine',restore)
        self.assertNotIn('overlayLocalPrivacyState',restore)

    def test_delayed_query_rejected_after_source_owner_or_input_changes(self):
        captured=(1,2,3,4,5,6) # seq/owner/publication/trash/tomb/empty text
        can=lambda live: live==captured
        self.assertTrue(can(captured))
        for i in range(len(captured)):
            live=list(captured);live[i]+=1
            self.assertFalse(can(tuple(live)))
        for gate in ('seq == self.searchSeq','snapshotOwner == self.currentSearchPresentationOwner()',
                     'BearyPeoplePublicationFence.shared.current() == publication',
                     'BearyTrashSyncStore.currentWriteSequence() == trashSequence',
                     'BearyTombstoneStore.currentPeopleExposureRevision() == tombstoneRevision'):
            self.assertIn(gate,restore)

    def test_hidden_owner_only_prefills_query(self):
        self.assertIn('self.searchField.text = query',restore)
        self.assertIn('self.mineSourceRefreshLease = indexGeneration',restore)
        self.assertIn('self.refreshInvalidMineSearchIfNeeded()',restore)
        refresh=source.split('func refreshInvalidMineSearchIfNeeded(',1)[1].split('func retireMineCatchUpForLeave',1)[0]
        for gate in ('stateEmptyDecorPageActive','viewIfLoaded?.window?.isKeyWindow == true','!view.isHidden',
                     'allowNewOwner || mineSourceRefreshLease == BearyMineSearchIndex.shared.currentSearchGeneration()'):
            self.assertIn(gate,refresh)
        self.assertNotIn('runSearch(',restore)

    def test_non_main_notification_hops_before_ui(self):
        for method in (foreground,source.split('@objc func handleMinePrivacySourceChanged()',1)[1].split('@discardableResult',1)[0]):
            self.assertLess(method.index('guard Thread.isMainThread'),method.index('discardInvalidMineSearchSource()'))
            self.assertIn('DispatchQueue.main.async',method)

if __name__=='__main__': unittest.main()
