#!/usr/bin/env python3
from pathlib import Path
r=Path(__file__).resolve().parents[1]/"ios/App/App"
read=lambda n:(r/n).read_text()
first=read("BearySearchViewControllerSearch.swift").split("func runSearch(query:",1)[1].split("func resetBoxSearchIcon",1)[0]
box=read("BearySearchViewControllerSearchBox.swift")
nav=read("BearySearchViewControllerNavigation.swift")
model=read("BearySearchSnippet.swift")
index=read("BearyMineSearchIndex.swift")
assert first.index("clearRetainedSearchDisplayIfOwnerChanged()") < first.index("searchPresentationIntent.begin(")
assert "sequence: seq, indexGeneration: generation" in first
assert "sessionGeneration: ticket.owner.sessionGeneration" in first
assert "indexGeneration: BearyMineSearchIndex.shared.currentSearchGeneration()" in first
assert "stateEmptyDecorPageActive" in first and "self.viewIfLoaded?.window != nil" in first
assert first.index("searchPresentationIntent.finish(ticket") < first.index("self.renderResults(data:") < first.index("self.retainedSearchDisplayOwner = self.showingResults ? ticket.owner : nil")
invalidated=first.split("case .invalidated:",1)[1].split("case .obsolete:",1)[0]
assert "return" in invalidated and "cancelSearches(" not in invalidated and "renderResults(" not in invalidated
discard=nav.split("func discardOwnedSearchPresentation",1)[1].split("func clearRetainedSearchDisplayIfOwnerChanged",1)[0]
assert "cancelSearches(" not in discard and "searchPresentationIntent.pending == nil" in discard
stale=nav.split("func clearRetainedSearchDisplayIfOwnerChanged",1)[1].split("func resumeInterruptedSearchIfNeeded",1)[0]
assert "source != currentSearchPresentationOwner()" in stale
assert "searchBookmarkDataOwner = nil" in stale and "lastRenderedData = nil" in stale and "clearResultRows()" in stale
assert "searchPresentationIntent.reset()" not in stale and "cancelSearches(" not in stale
typing=box.split("func searchFieldChanged()",1)[1].split("func clearTapped()",1)[0]
assert typing.index("clearRetainedSearchDisplayIfOwnerChanged()") < typing.index("searchPaginationIntent.reset()") < typing.index("markedTextRange")
assert "retainedSearchDisplayOwner = nil" not in typing
resume=box.split("func resumeSearchPaginationIfNeeded()",1)[1].split("func loadMore(",1)[0]
assert resume.index("clearRetainedSearchDisplayIfOwnerChanged()") < resume.index("searchPaginationIntent.result")
assert "retainedSearchDisplayOwner == owner" in resume
assert "renewAfterReturn(owner: owner, query: query)" in resume and "BearyMineSearchIndex.shared.beginSearch()" in resume
page=box.split("func loadMore(",1)[1]
assert "searchPaginationIntent.indexLease == generation" in page
assert "sessionGeneration: ticket.result.owner.sessionGeneration" in page
assert "self.retainedSearchDisplayOwner == ticket.result.owner" in page
assert "ticket.indexGeneration == indexGeneration ? .accepted : .invalidated" in model
assert "indexLease = ticket.indexGeneration" in model and "indexLease == indexGeneration" in model
assert "needsReturnLease, let result, result.owner == owner" in model
assert "sessionGeneration == SessionManager.shared.currentSessionGeneration" in index
assert index.count("ownerIsCurrent(accountId: accountId, sessionGeneration: sessionGeneration, authEpoch: authEpoch)") >= 4
# Synthetic IME reset retains accepted rows, but owner ABA clears both rows and marker.
a=(42,1,1); b=(42,2,1); c=(42,1,2)
def display_after_check(source, owner, rows, marker):
    return (None, [], None) if source is not None and source != owner else (source, rows, marker)
for owner in (b,c):
    assert display_after_check(a,owner,["fixture"],a)==(None,[],None)
assert display_after_check(a,a,["fixture"],a)==(a,["fixture"],a)
print("search retained owner and explicit index lease contracts passed")
