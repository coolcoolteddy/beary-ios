#!/usr/bin/env python3
"""Source wiring and synthetic navigation/intent checks, no app or user data."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]/'ios/App/App'
read=lambda f:(r/f).read_text()
box=read('BearySearchViewControllerSearchBox.swift')
nav=read('BearySearchViewControllerNavigation.swift')
vc=read('BearySearchViewController.swift')
chrome=read('BearyChromePages.swift')
life=read('BearySearchViewControllerPageLife.swift')
clear=box.split('func clearTapped()',1)[1].split('func retryTapped()',1)[0]
for first,second in zip(('view.endEditing(true)','searchDebouncer.cancel()','cancelOwnedSearchIndexLease()','searchPresentationIntent.reset()','searchPaginationIntent.reset()','searchFieldFocusedOnce = true','backTapped()','searchField.text = ""'),('searchDebouncer.cancel()','cancelOwnedSearchIndexLease()','searchPresentationIntent.reset()','searchPaginationIntent.reset()','searchFieldFocusedOnce = true','backTapped()','searchField.text = ""','resetDiscardedSearchDisplay()')):
    assert clear.index(first)<clear.index(second),(first,second)
assert 'runSearch(' not in clear and 'beginSearch(' not in clear and 'becomeFirstResponder()' not in clear
assert 'retainedSearchDisplayOwner = nil' in nav and 'searchBookmarkDataOwner = nil' in nav
reset=nav.split('func resetDiscardedSearchDisplay()',1)[1].split('func clearRetainedSearchDisplayIfOwnerChanged()',1)[0]
for token in ('resetSearchPagination()','lastRenderedData = nil','lastRenderedQuery = nil','lastResultQuery = nil','lastQuery = ""','savedResultsOffsetY = nil','showInitialState()'):
    assert token in reset,token
assert 'clearResultRows()' not in reset
assert 'func backTapped() {\n        onBack?()' in nav
assert 'vc.onBack = { [weak self] in self?.showPage(.timeline) }' in chrome
# Search bypasses the tab crossfade on entry and exit.
immediate=chrome.split('|| page == .search || previousPage == .search {',1)[1].split('} else if let old = outgoingView',1)[0]
assert 'outgoingView?.isHidden = true' in immediate and 'incomingView.alpha = 1' in immediate
assert 'stopCoverMotionForLeavingPage(previousPage)' in immediate
assert 'if !searchFieldFocusedOnce' in life and '!self.searchFieldFocusedOnce' in life
assert 'compareAndCancel(expectedGeneration: generation)' in vc
field=box.split('func searchFieldChanged()',1)[1].split('func clearTapped()',1)[0]
assert 'guard stateEmptyDecorPageActive, !view.isHidden' in field
assert 'backTapped()' not in field and 'onBack?' not in field
assert 'runSearch(query: ticket.query)' in field
# Model keeps ordinary back/keyboard deletion separate from explicit erase.
class State:
    def __init__(self, query, pending=True):self.page='search';self.query=query;self.pending=pending;self.interrupted=False;self.seq=1;self.index=4;self.owned=4;self.focus=True;self.rows=['fixture'];self.anchor=17
    def back(self):self.page='timeline';self.focus=False;self.interrupted=self.pending;self.pending=False;self.seq+=1
    def typed(self,query):self.query=query;self.seq+=1
    def clear(self):
        if self.page!='search' or not self.query.strip():return
        self.focus=False;self.seq+=1
        if self.index==self.owned:self.index+=1
        self.pending=False;self.interrupted=False;self.owned=None
        self.back();self.query='';self.rows=[];self.anchor=None
    def callback(self,seq):return self.page=='search' and seq==self.seq and self.pending
for pending in (True,False):
    s=State('fixture',pending);seq=s.seq;s.index=5 # another scene owns fresh lease
    s.clear();assert s.page=='timeline' and s.query=='' and not s.focus and not s.pending and not s.interrupted and s.anchor is None and s.index==5
    s.clear();assert s.index==5 # no duplicate global cancellation
    s.page='search';assert not s.callback(seq) and s.rows==[]
    t=State('fixture',pending);t.typed('');assert t.page=='search'
    u=State('fixture',pending);u.back();assert u.query=='fixture' and u.rows==['fixture'] and u.interrupted==pending
print('explicit search clear navigation source and synthetic contract passed')
