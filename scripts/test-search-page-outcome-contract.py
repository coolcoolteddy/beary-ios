#!/usr/bin/env python3
"""Real SQLite error/empty distinction and synthetic page ownership/source/retry fixtures."""
from pathlib import Path
import sqlite3
import unittest

app=Path(__file__).resolve().parents[1]/'ios/App/App'
index=(app/'BearyMineSearchIndex.swift').read_text()
first=(app/'BearySearchViewControllerSearch.swift').read_text().split('func runSearch(query:',1)[1].split('func resetBoxSearchIcon',1)[0]
page=(app/'BearySearchViewControllerSearchBox.swift').read_text().split('func loadMore(',1)[1].split('func textFieldShouldReturn',1)[0]
stamp=index.split('struct PageSourceStamp:',1)[1].split('struct SearchPage',1)[0]
query=index.split('private func searchMineLocked(',1)[1].split('// MARK: - 索引维护',1)[0]

class Model:
    def __init__(self):
        self.rows=['a','b']; self.offset=2; self.more=True
        self.source=('owner',1,2,3); self.live=self.source
        self.failed=False; self.loading=False
    def admit(self,retry=False):
        if self.source!=self.live:
            self.rows=[];self.offset=0;self.more=False
            return False
        return self.more and not self.loading and (self.failed if retry else not self.failed)
    def finish(self,outcome,rows=(),source=None):
        self.loading=False
        if self.live!=self.source or outcome=='available' and source!=self.source:
            self.rows=[];self.offset=0;self.more=False
        elif outcome=='unavailable':
            self.failed=True
        else:
            self.rows+=list(rows);self.offset+=len(rows)
            self.more=len(rows)==2;self.failed=False

class SearchOutcome(unittest.TestCase):
    def test_unavailable_is_not_empty_or_exhaustion(self):
        m=Model();self.assertTrue(m.admit())
        m.finish('unavailable')
        self.assertEqual((m.rows,m.offset,m.more),(['a','b'],2,True))
        self.assertFalse(m.admit());self.assertTrue(m.admit(retry=True))
        m.finish('available',['c','d'],m.source)
        self.assertEqual((m.rows,m.offset,m.more,m.failed),(['a','b','c','d'],4,True,False))
        m.finish('available',[],m.source)
        self.assertEqual((m.offset,m.more),(4,False))

    def test_old_source_or_owner_does_not_append_or_retain(self):
        m=Model();m.live=('owner',2,2,3)
        m.finish('unavailable')
        self.assertEqual(m.rows,[])
        m=Model();m.finish('available',['c'],('owner',2,2,3))
        self.assertEqual(m.rows,[])
        m=Model();m.live=('other',1,2,3)
        self.assertFalse(m.admit())
        self.assertEqual(m.rows,[])

    def test_real_sqlite_error_not_empty(self):
        db=sqlite3.connect(':memory:')
        db.execute("CREATE VIRTUAL TABLE mine_fts USING fts5(entry_id UNINDEXED, body,tokenize='trigram')")
        db.execute("INSERT INTO mine_fts VALUES('a','fictional hello')")
        self.assertEqual(db.execute("SELECT entry_id FROM mine_fts WHERE mine_fts MATCH 'missing'").fetchall(),[])
        db.execute('DROP TABLE mine_fts')
        with self.assertRaises(sqlite3.DatabaseError):
            db.execute("SELECT entry_id FROM mine_fts WHERE mine_fts MATCH 'missing'").fetchall()
        db.close()

    def test_actual_page_query_failures_and_source(self):
        self.assertIn('enum Outcome: Equatable { case available, awaitingIndex, unavailable }',index)
        self.assertIn('guard result.outcome != .unavailable, source.isCurrentOnIndexQueue()',index)
        self.assertIn('if cursorReceipt?.key.searchGeneration == generation { cursorReceipt = nil }',index)
        presentation=stamp.split('func isCurrentForPresentation()',1)[1].split('func isCurrentOnIndexQueue()',1)[0]
        self.assertNotIn('archiveRevision',presentation)
        self.assertIn('BearyPeoplePublicationFence.shared.current() == publication',presentation)
        self.assertIn('BearyTrashSyncStore.currentWriteSequence()',presentation)
        self.assertIn('BearyTombstoneStore.currentPeopleExposureRevision()',presentation)
        self.assertIn('guard !results.isEmpty || !partialArchive else { return .unavailable }',query)
        self.assertIn('guard !scanPartial, source.isCurrentOnIndexQueue() else { return .unavailable }',query)
        self.assertIn('zeroHitHealQuery == trimmed && zeroHitHealSource == source',query)
        self.assertIn('return onCatchUp == nil ? .unavailable : .awaitingIndex(source: source)',query)
        self.assertNotIn('return ([], false)',query)
        self.assertIn('if step != SQLITE_DONE',query)
        self.assertIn('guard let loaded = loaded else',query)
        self.assertIn('guard Set(pageIds).isSubset(of: Set(pageById.keys))',query)
        self.assertIn('return restartWithoutCursor(allowZeroHeal: false)',query)

    def test_actual_ui_gates_precede_advancement(self):
        self.assertLess(first.index('mineResult.isAvailableForPresentation'),first.index('searchPaginationIntent.commitFirst(ticket)'))
        self.assertIn('self.retainedMineSearchSource?.isCurrentForPresentation() == true',first)
        self.assertIn('self.showFailedStateKeepingResults()',first)
        self.assertIn('self.showFailedState()',first)
        self.assertLess(page.index('guard pageResult.isAvailableForPresentation'),page.index('self.searchMineLocalOffset += page.count'))
        self.assertLess(page.index('guard pageSource == retainedSource'),page.index('self.searchMineLocalOffset += page.count'))
        self.assertIn('guard retryFailedOnly ? (loadMoreFailed && searchFooterRetryIsLoadMore) : !loadMoreFailed',page)
        self.assertIn('self.searchFooterRetryIsLoadMore = true',page)
        self.assertIn('pendingCatchUp = CatchUpTicket',index)
        self.assertIn('let pending = self.pendingCatchUp',index)

class WithdrawalCatchUp(unittest.TestCase):
    def test_visible_source_withdrawn_without_new_search(self):
        display={'rows':['fake diary'],'offset':1,'anchor':123,'query':'unchanged','source':(7,1)}
        live=(7,2)
        if display['source']!=live:
            display.update(rows=[],offset=0,anchor=None,source=None)
        self.assertEqual(display,{'rows':[],'offset':0,'anchor':None,'query':'unchanged','source':None})

    def test_catchup_completion_before_or_after_waiting_consumed_once(self):
        for order in (('completion','waiting'),('waiting','completion')):
            waiting=False; completion=None; retries=0
            for event in order+('drain','drain'):
                if event=='waiting': waiting=True
                if event=='completion': completion=(1,True,'source')
                if waiting and completion:
                    waiting=False; receipt=completion; completion=None
                    if receipt==(1,True,'source'): retries+=1
            self.assertEqual(retries,1)
        def can_retry(owner,query,seq,generation,source,active):
            return (owner,query,seq,generation,source,active)==('owner','word',1,2,'source',True)
        self.assertTrue(can_retry('owner','word',1,2,'source',True))
        for values in [('other','word',1,2,'source',True),('owner','new',1,2,'source',True),
                       ('owner','word',2,2,'source',True),('owner','word',1,3,'source',True),
                       ('owner','word',1,2,'old',True),('owner','word',1,2,'source',False)]:
            self.assertFalse(can_retry(*values))

    def test_production_privacy_subscription_and_owned_catchup(self):
        vc=(app/'BearySearchViewController.swift').read_text()
        search=(app/'BearySearchViewControllerSearch.swift').read_text()
        nav=(app/'BearySearchViewControllerNavigation.swift').read_text()
        rows=(app/'BearySearchViewControllerRows.swift').read_text()
        life=(app/'BearySearchViewControllerPageLife.swift').read_text()
        self.assertIn('#selector(handleMinePrivacySourceChanged), name: .bearyPeoplePrivacySourcesDidChange',vc)
        withdraw=search.split('func discardInvalidMineSearchSource()',1)[1].split('@objc func handleMinePrivacySourceChanged()',1)[0]
        for token in ('resetSearchPagination()','lastRenderedData = nil','savedResultsOffsetY = nil','showLoadingState()'):
            self.assertIn(token,withdraw)
        self.assertNotIn('lastQuery =',withdraw)
        self.assertNotIn('searchField.text =',withdraw)
        self.assertIn('_ = discardInvalidMineSearchSource()',first)
        self.assertIn('_ = discardInvalidMineSearchSource()',nav)
        self.assertIn('_ = discardInvalidMineSearchSource()',life)
        self.assertIn('retainedMineSearchSource?.isCurrentForPresentation() == true',rows)
        self.assertIn('if discardInvalidMineSearchSource()',rows)
        self.assertIn('allowNewOwner || mineSourceRefreshLease == BearyMineSearchIndex.shared.currentSearchGeneration()',search)
        retry=search.split('func finishMineIndexCatchUpIfNeeded()',1)[1].split('func resetBoxSearchIcon',1)[0]
        for token in ('completion.owner == currentSearchPresentationOwner()','completion.indexGeneration',
                      'completion.source?.isCurrentForPresentation() == true','runSearch(query: lastQuery, allowIndexCatchUp: false)'):
            self.assertIn(token,retry)
        self.assertLess(retry.index('awaitingMineIndexSequence = nil'),retry.index('runSearch(query: lastQuery'))
        self.assertIn('DispatchQueue.main.async { completion(receipt != nil, receipt) }',index)

if __name__=='__main__':unittest.main()
