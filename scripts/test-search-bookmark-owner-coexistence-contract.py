#!/usr/bin/env python3
"""Conflict integration contract, including synthetic independent owner tickets."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]/"ios/App/App"
read=lambda n:(r/n).read_text()
first=read("BearySearchViewControllerSearch.swift").split("func runSearch(query:",1)[1].split("func resetBoxSearchIcon",1)[0]
page=read("BearySearchViewControllerSearchBox.swift").split("func loadMore(",1)[1].split("func textFieldShouldReturn",1)[0]
nav=read("BearySearchViewControllerNavigation.swift").split("func discardOwnedSearchPresentation",1)[1].split("func resumeInterruptedSearchIfNeeded",1)[0]
rows=read("BearySearchViewControllerRows.swift")
assert first.index("let bookmarkSourceOwner = BearyBookmarkStore.currentOwner()") < first.index("searchMine(query:")
assert first.index("searchPresentationIntent.finish(ticket") < first.index("searchPaginationIntent.commitFirst(ticket)") < first.index("self.searchBookmarkDataOwner = bookmarkSourceOwner == BearyBookmarkStore.currentOwner()") < first.index("self.renderResults(data:") < first.index("self.bindFreshSearchBookmarkMarkers(entries: mineResult.entries)")
# Empty admission must clear bookmark proof before showing the initial page;
# it now shares the reset helper instead of clearing a single field inline.
empty=first.split("guard !trimmed.isEmpty else {",1)[1].split("\n        }",1)[0]
assert first.index("guard !trimmed.isEmpty") < first.index("BearyMineSearchIndex.shared.beginSearch()")
assert empty.index("searchSeq += 1") < empty.index("searchPresentationIntent.reset()") < empty.index("resetDiscardedSearchDisplay()") < empty.index("return")
reset=nav.split("func resetDiscardedSearchDisplay()",1)[1].split("func clearRetainedSearchDisplayIfOwnerChanged",1)[0]
assert reset.index("searchBookmarkDataOwner = nil") < reset.index("lastRenderedData = nil") < reset.index("showInitialState()")
initial=read("BearySearchViewControllerSearch.swift").split("func showInitialState()",1)[1].split("\n    }",1)[0]
assert "showState(title: nil" in initial
state=read("BearySearchViewControllerSearch.swift").split("func showState(",1)[1].split("\n    }",1)[0]
assert state.index("showingResults = false") < state.index("clearResultRows()")
assert first.index("case .discarded:") < first.index("self.discardOwnedSearchPresentation") < first.index("case .obsolete:") < first.index("self.searchBookmarkDataOwner = bookmarkSourceOwner")
assert "return" in first.split("case .obsolete:",1)[1].split("self.resetBoxSearchIcon()",1)[0]
assert nav.index("searchSeq == sequence, searchPresentationIntent.pending == nil") < nav.index("searchBookmarkDataOwner = nil") < nav.index("clearResultRows()")
account=rows.split("func handleUserChanged()",1)[1]
assert account.index("searchBookmarkDataOwner = nil") < account.index("searchPresentationIntent.reset()") < account.index("clearResultRows()")
assert page.index("searchPaginationIntent.begin(") < page.index("let bookmarkPageOwner = BearyBookmarkStore.currentOwner()") < page.index("searchMine(query: ticket.result.query")
assert page.index("searchPaginationIntent.finish(ticket") < page.index("var merged = self.lastRenderedData") < page.index("self.searchBookmarkDataOwner != bookmarkPageOwner") < page.index("self.searchMineLocalOffset += page.count") < page.index("self.appendResultRows(data:")
assert "bookmarkPageOwner != BearyBookmarkStore.currentOwner()" in page
assert "projection.owner == searchBookmarkDataOwner" in rows and "projection.owner == BearyBookmarkStore.currentOwner()" in rows
# Model repeated-account identity and independent bookmark source generations.
a=(1,1,1); b=(2,2,2); aba=(1,3,3); marker_a=(1,1,1,10); marker_aba=(1,3,3,12)
def delivered(ticket_owner,current_owner,active,latest):
    return active and latest and ticket_owner==current_owner
def marker_for_first(ticket_owner,current_owner,active,latest,source,live_marker):
    if not delivered(ticket_owner,current_owner,active,latest): return "no_write"
    return source if source==live_marker else None
def marker_for_page(ticket_owner,current_owner,active,latest,accepted_source,page_source,live_marker):
    if not delivered(ticket_owner,current_owner,active,latest): return "no_write"
    return accepted_source if accepted_source==page_source==live_marker else None
assert marker_for_first(a,a,True,True,marker_a,marker_a)==marker_a
assert marker_for_first(a,b,True,True,marker_a,marker_aba)=="no_write"
assert marker_for_first(a,aba,True,True,marker_a,marker_aba)=="no_write"
assert marker_for_first(a,a,True,False,marker_a,marker_a)=="no_write" # newer query
assert marker_for_page(a,a,False,True,marker_a,marker_a,marker_a)=="no_write" # left page
assert marker_for_page(a,a,True,False,marker_a,marker_a,marker_a)=="no_write" # interrupted ticket
assert marker_for_page(a,a,True,True,marker_a,marker_a,marker_a)==marker_a # same-owner return/new ticket
assert marker_for_page(a,aba,True,True,marker_a,marker_a,marker_aba)=="no_write" # ABA
assert marker_for_page(aba,aba,True,True,marker_a,marker_aba,marker_aba) is None # old corpus proof
assert marker_for_first(aba,aba,True,True,marker_aba,marker_aba)==marker_aba # fresh corpus
assert marker_for_page(a,a,True,True,marker_a,marker_a,(1,1,1,11)) is None # independent marker generation changed
print("search and bookmark owner coexistence source and synthetic ABA/leave/return contracts passed")
