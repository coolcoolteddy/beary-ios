#!/usr/bin/env python3
from pathlib import Path
r = Path(__file__).resolve().parents[1]/"ios/App/App"
read=lambda n:(r/n).read_text()
index=read("BearyMineSearchIndex.swift")
model=read("BearySearchSnippet.swift")
vc=read("BearySearchViewController.swift")
helper=vc.split("func cancelOwnedSearchIndexLease()",1)[1].split("func currentSearchPresentationOwner()",1)[0]
assert "searchPresentationIntent.pending?.indexGeneration" in helper
assert "?? searchPaginationIntent.indexLease" in helper
assert "compareAndCancel(expectedGeneration: generation)" in helper
assert "currentSearchGeneration()" not in helper
cas=model.split("func compareAndCancel(expectedGeneration: Int)",1)[1].split("func current()",1)[0]
assert cas.index("lock.lock()") < cas.index("guard generation == expectedGeneration") < cas.index("generation += 1")
assert "defer { lock.unlock() }" in cas
assert "indexGeneration.compareAndCancel(expectedGeneration: expectedGeneration)" in index
assert index.count("cancelSearches()") == 2 # private definition and purge only
for f, start, reset in [
    ("BearySearchViewController.swift","override func viewWillDisappear", "searchPaginationIntent.leave()"),
    ("BearySearchViewControllerPageLife.swift","func pageDidLeave()", "searchPaginationIntent.leave()"),
    ("BearySearchViewControllerRows.swift","func handleUserChanged()", "searchPresentationIntent.reset()"),
    ("BearySearchViewControllerSearchBox.swift","func searchFieldChanged()", "searchPresentationIntent.reset()"),
]:
    s=read(f)
    assert "BearyMineSearchIndex.shared.cancelSearches()" not in s
    body=s.split(start,1)[1]
    assert body.index("cancelOwnedSearchIndexLease()") < body.index(reset)
# Exact stale compare cannot revoke a new active lease, whether it happens before or after begin.
for cancel_first in (True, False):
    generation=1
    old=generation
    def cancel(expected):
        global generation
        if generation == expected: generation+=1
    if cancel_first: cancel(old)
    generation+=1; fresh=generation
    if not cancel_first: cancel(old)
    assert generation==fresh
    cancel(old)
    assert generation==fresh
print("search exact conditional cancellation source and synthetic contracts passed")
