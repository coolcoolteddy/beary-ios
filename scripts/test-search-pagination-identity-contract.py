"""Static dispatch check; state/ABA fixtures are in the existing CoreTests target."""
from pathlib import Path
root = Path(__file__).resolve().parents[1] / "ios/App/App"
search = (root / "BearySearchViewControllerSearch.swift").read_text()
box = (root / "BearySearchViewControllerSearchBox.swift").read_text()
index = (root / "BearyMineSearchIndex.swift").read_text()
vc = (root / "BearySearchViewController.swift").read_text()
life = (root / "BearySearchViewControllerPageLife.swift").read_text()
states = (root / "BearySearchViewControllerStates.swift").read_text()
assert search.index("searchPresentationIntent.finish(ticket") < search.index("searchPaginationIntent.commitFirst(ticket)")
page = box.split("func loadMore(", 1)[1].split("func textFieldShouldReturn", 1)[0]
assert page.index("result.owner == owner") < page.index("searchPaginationIntent.begin(") < page.index("searchMine(")
assert "authEpoch: ticket.result.owner.authEpoch" in page
assert page.index("searchPaginationIntent.finish(ticket") < page.index("var merged = self.lastRenderedData") < page.index("self.searchMineLocalOffset += page.count")
assert "let fresh = newLocalEntries.filter" in page
assert "seenMineEntryIds.formUnion(merged.mine?" in page
assert "authEpoch == BearyAPI.shared.authEpoch" in index
assert "searchPaginationIntent.leave()" in vc and "searchPaginationIntent.leave()" in life
assert "resumeSearchPaginationIfNeeded()" in vc and "resumeSearchPaginationIfNeeded()" in life
assert "searchPaginationIntent.reset()" in states
print("search pagination identity contract passed")
