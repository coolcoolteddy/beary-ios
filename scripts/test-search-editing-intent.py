#!/usr/bin/env python3
"""Production search callbacks + intent/Timer with synthetic UIKit and FTS-I/O stubs.

The search admission prefix is real Swift; the background search body, UI
rendering and UserDefaults are replaced with counters. No account/data/files.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

app = Path(__file__).resolve().parents[1] / "ios/App/App"
def src(name):
    return (app / f"{name}.swift").read_text()

def method(file, name):
    text = src(file)
    start = text.index("func " + name + "(")
    return text[start:text.index("\n    }", start) + 6]

box = src("BearySearchViewControllerSearchBox")
build = src("BearySearchViewControllerBuild")
assert "changeAction: #selector(searchFieldChanged)" in build and "delegate: self" in build
field = method("BearySearchViewControllerSearchBox", "searchFieldChanged")
ret = method("BearySearchViewControllerSearchBox", "textFieldShouldReturn")
clear = method("BearySearchViewControllerSearchBox", "clearTapped")
run = method("BearySearchViewControllerSearch", "runSearch")
lease = method("BearySearchViewController", "cancelOwnedSearchIndexLease")
assert field.index("cancelOwnedSearchIndexLease()") < field.index("searchPresentationIntent.reset()") < field.index("markedTextRange")
assert field.index("markedTextRange") < field.index("guard !query.isEmpty") < field.index("searchPresentationIntent.begin")
assert "resetDiscardedSearchDisplay()" in field and "backTapped()" not in field
assert ret.index("markedTextRange") < ret.index("recordRecentSearch")
assert "if query.isEmpty" in ret and "searchFieldChanged()" in ret
assert run.index("guard !trimmed.isEmpty") < run.index("BearyMineSearchIndex.shared.beginSearch()")
assert "cancelOwnedSearchIndexLease()" in run and "resetDiscardedSearchDisplay()" in run
assert "?? awaitingMineIndexGeneration" in lease
assert "compareAndCancel(expectedGeneration: generation)" in lease and "currentSearchGeneration()" not in lease
assert clear.index("view.endEditing(true)") < clear.index("cancelOwnedSearchIndexLease()") < clear.index("backTapped()") < clear.index("searchField.text =")
print("Search input admission/wiring source checks passed")
swiftc = os.getenv("SWIFTC") or shutil.which("swiftc")
if not swiftc:
    print("SKIP: Swift compiler unavailable; production callbacks not executed.")
    raise SystemExit(0)

# Execute the real pre-FTS body, including the generation allocation and
# first-page intent when it actually reaches a nonempty request.
prefix = run[:run.index("        if showingResults {")] + """
        requests.append(trimmed)
        _ = ticket
        _ = bookmarkSourceOwner
    }"""

source = "\n".join(src(f"Beary{name}") for name in ("InlineToken", "SearchSnippet", "Debouncer"))
source += r"""
extension String { var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) } }
final class UITextField {
    var text: String?
    var markedTextRange: Int?
    var resigned = false
    func resignFirstResponder() { resigned = true }
}
final class Screen {
    var isHidden = false
    var window: Int? = 1
    func endEditing(_ force: Bool) {}
}
enum UIView { static func performWithoutAnimation(_ action: () -> Void) { action() } }
enum BearyBookmarkStore { static func currentOwner() -> Int { -1 } }
final class BearyMineSearchIndex {
    static let shared = BearyMineSearchIndex()
    let generation = BearySearchIndexGeneration()
    var begins = 0, cancels = 0
    func beginSearch() -> Int { begins += 1; return generation.advance() }
    func compareAndCancel(expectedGeneration: Int) {
        if generation.compareAndCancel(expectedGeneration: expectedGeneration) { cancels += 1 }
    }
}
final class Page {
    typealias Owner = BearySearchPresentationIntent.Owner
    let view = Screen()
    var viewIfLoaded: Screen? { view }
    let searchField = UITextField()
    let searchDebouncer = BearyDebouncer(interval: 0.25)
    var searchPresentationIntent = BearySearchPresentationIntent()
    var searchPaginationIntent = BearySearchPaginationIntent()
    var stateEmptyDecorPageActive = true, isLoadingMore = false, searchFieldFocusedOnce = false
    var searchSeq = 0, resets = 0, exits = 0
    var history = [String](), requests = [String]()
    var owner = Owner(accountId: -1, sessionGeneration: 1, authEpoch: 0)
    var retainedSearchDisplayOwner: Owner?
    var retainedMineSearchSource: Int?
    var mineSourceRefreshLease: Int?, awaitingMineIndexSequence: Int?, awaitingMineIndexGeneration: Int?
    var mineIndexCatchUpCompletion: Int?, searchBookmarkDataOwner: Int?, lastRenderedData: Int?
    var lastRenderedQuery: String?, lastResultQuery: String?
    var lastResultRowKeys: [String] = []
    var lastQuery = ""
    var needsMineSourceRefresh = false, partialArchiveNotice = false
    var savedResultsOffsetY: Double?
    var showingResults = false
    var loadMoreFailed = false, searchFooterRetryIsLoadMore = false, searchMineLocalHasMore = false, searchMineLocalOnly = false
    var searchLocalMineEntries: [String] = [], searchMineLocalOffset = 0
    var ftsMineEntryIds = Set<String>()
    var showingSearchSnapshot = false, searchSnapshotSavedAt: Int?
    func currentSearchPresentationOwner() -> Owner { owner }
    func updateClearButtonVisibility() {}
    func updateSearchFooter() {}
    func resetBoxSearchIcon() {}
    func removeLocalOnlyBanner() {}
    func removeResultStatusBanner() {}
    func removeSnapshotStaleBanner() {}
    func discardInvalidMineSearchSource() -> Bool { false }
    func clearResultRows() { lastResultRowKeys = [] }
    func showInitialState() {
        resets += 1
        showingResults = false
        retainedSearchDisplayOwner = nil
        retainedMineSearchSource = nil
        clearResultRows()
    }
    func recordRecentSearch(_ term: String) { if !term.trimmed.isEmpty { history.append(term.trimmed) } }
    func backTapped() { exits += 1; stateEmptyDecorPageActive = false }
    func seedAccepted(_ query: String) {
        searchField.text = query
        lastQuery = query
        lastRenderedQuery = query
        lastResultQuery = query
        lastRenderedData = 1
        savedResultsOffsetY = 17
        retainedSearchDisplayOwner = owner
        retainedMineSearchSource = 1
        searchBookmarkDataOwner = -1
        showingResults = true
        lastResultRowKeys = ["fixture"]
        let generation = BearyMineSearchIndex.shared.beginSearch()
        let accepted = searchPresentationIntent.begin(owner: owner, query: query, sequence: searchSeq, indexGeneration: generation)
        precondition(searchPresentationIntent.finish(accepted, owner: owner, sequence: searchSeq, indexGeneration: generation) == .accepted)
        searchPaginationIntent.commitFirst(accepted)
    }
    func assertCleared() {
        precondition(!showingResults && lastRenderedData == nil && lastRenderedQuery == nil && lastResultQuery == nil)
        precondition(lastQuery.isEmpty && lastResultRowKeys.isEmpty && savedResultsOffsetY == nil)
        precondition(retainedSearchDisplayOwner == nil && retainedMineSearchSource == nil && searchBookmarkDataOwner == nil)
        precondition(searchPresentationIntent.pending == nil && searchPaginationIntent.indexLease == nil)
        precondition(awaitingMineIndexGeneration == nil)
    }
"""
source += "\n".join([field, ret, clear, prefix, lease,
    method("BearySearchViewControllerNavigation", "discardOwnedSearchPresentation"),
    method("BearySearchViewControllerNavigation", "resetDiscardedSearchDisplay"),
    method("BearySearchViewControllerNavigation", "clearRetainedSearchDisplayIfOwnerChanged"),
    method("BearySearchViewControllerStates", "resetSearchPagination")])
source += r"""
}
let ix = BearyMineSearchIndex.shared
func settle(_ seconds: TimeInterval = 0.32) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

// Deleting with ordinary keyboard input stays here, clears synchronously,
// and neither starts a new generation nor routes out.
let page = Page()
page.seedAccepted("old")
page.searchField.text = "later"
page.searchFieldChanged()
let stale = page.searchPresentationIntent.pending!
let begins = ix.begins
page.searchField.text = "\u{00A0}\t"
page.searchFieldChanged()
page.assertCleared()
precondition(page.exits == 0 && !page.searchField.resigned && ix.begins == begins)
precondition(page.searchPresentationIntent.finish(stale, owner: stale.owner, sequence: page.searchSeq) == .obsolete)
settle()
precondition(page.requests.isEmpty && ix.begins == begins)

// Empty Return without editingChanged cannot leave stale results or lease.
let emptyReturn = Page()
emptyReturn.seedAccepted("old")
emptyReturn.searchField.text = ""
let before = ix.begins
precondition(emptyReturn.textFieldShouldReturn(emptyReturn.searchField))
emptyReturn.assertCleared()
precondition(emptyReturn.searchField.resigned && emptyReturn.exits == 0 && ix.begins == before)

// A late retry or another runSearch(empty) caller is not a new FTS request.
let retry = Page()
retry.seedAccepted("old")
let beforeRetry = ix.begins
retry.runSearch(query: "   ")
retry.assertCleared()
precondition(ix.begins == beforeRetry && retry.requests.isEmpty)

// A cleared awaiting catch-up retires only the actual lease.
let catchup = Page()
let own = ix.beginSearch()
catchup.awaitingMineIndexGeneration = own
catchup.awaitingMineIndexSequence = catchup.searchSeq
catchup.searchField.text = ""
catchup.searchFieldChanged()
precondition(ix.generation.current() == own + 1)
catchup.assertCleared()
let sceneA = Page()
let a = ix.beginSearch()
sceneA.awaitingMineIndexGeneration = a
sceneA.awaitingMineIndexSequence = sceneA.searchSeq
let sceneB = Page()
let b = ix.beginSearch()
_ = sceneB.searchPresentationIntent.begin(owner: sceneB.owner, query: "new", sequence: sceneB.searchSeq, indexGeneration: b)
sceneA.searchField.text = ""
sceneA.searchFieldChanged()
precondition(ix.generation.current() == b && sceneB.searchPresentationIntent.pending?.indexGeneration == b)

// Pinyin intermediate Return does not record, start search or resign.
let ime = Page()
ime.searchField.text = "bei"
ime.searchField.markedTextRange = 1
ime.searchFieldChanged()
let beforeIME = ix.begins
precondition(!ime.textFieldShouldReturn(ime.searchField))
settle()
precondition(ime.history.isEmpty && ime.requests.isEmpty && !ime.searchField.resigned && ix.begins == beforeIME)
ime.searchField.markedTextRange = nil
ime.searchField.text = " 北 "
ime.searchFieldChanged()
precondition(ime.textFieldShouldReturn(ime.searchField))
precondition(ime.history == ["北"] && ime.requests == ["北"] && ime.searchField.resigned)
settle()
precondition(ime.requests.count == 1)

// Explicit clear still exits and settles the textbox; late hidden Return
// is denied. A new scene's lease is not cancelled by the old one.
let replacement = ix.beginSearch()
ime.clearTapped()
precondition(ime.exits == 1 && ime.searchField.text == "" && ix.generation.current() == replacement)
ime.assertCleared()
ime.view.isHidden = true
ime.searchField.text = "late"
ime.searchFieldChanged()
precondition(!ime.textFieldShouldReturn(ime.searchField))
precondition(ime.history == ["北"] && ime.requests == ["北"])

// Ordinary committed typing still debounces and returns only the latest.
let next = Page()
next.searchField.text = "first"
next.searchFieldChanged()
next.searchField.text = "最新"
next.searchFieldChanged()
precondition(next.requests.isEmpty)
settle()
precondition(next.requests == ["最新"])
print("Production callback/FTS admission/Timer/conditional-cancel tests passed (UIKit + search I/O stubs)")
"""
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "main.swift"
    exe = Path(tmp) / "search-editing-intent"
    path.write_text(source)
    subprocess.run([swiftc, "-swift-version", "5", "-O", "-module-cache-path",
                    str(Path(tmp) / "modules"), str(path), "-o", str(exe)],
                   check=True, timeout=75)
    subprocess.run([str(exe)], check=True, timeout=15)
