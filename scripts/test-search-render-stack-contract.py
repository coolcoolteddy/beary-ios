#!/usr/bin/env python3
"""Synthetic search stack contract. With Swift, run production render methods on a counting stack."""
from difflib import SequenceMatcher
from pathlib import Path
from shutil import which
from subprocess import run
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1] / "ios/App/App"


def source(name):
    return (root / f"BearySearchViewController{name}.swift").read_text(encoding="utf8")


def method(file, name):
    text = source(file)
    start = text.index("    func " + name + "(")
    return text[start:text.index("\n    }", start) + 6]


render = method("Render", "renderResults")
sync = method("Render", "syncResultRowsReuse")
assert render.index("captureFirstVisibleResultAnchor()") < render.index("syncResultRowsReuse(mineEntries:")
assert render.index("updateSnapshotStaleBanner()") < render.index("restoreResultAnchor(reuseAnchor)")
assert "guard allowEmptyState else { return }" in render
assert "errorStateWrap.isHidden = true" in render and "resultsStack.isHidden = false" in render
assert "current.elementsEqual(target, by: { $0 === $1 })" in sync
assert "targetIDs.difference(from: current.map(ObjectIdentifier.init))" in sync
assert "if !keep.contains(identity) { view.removeFromSuperview() }" in sync
assert "resultsStack.addArrangedSubview" not in sync
assert sync.index("invalidateRowPresentation(row)") < sync.index("current.elementsEqual")
assert sync.index("entryRowById[entryId] = row") < sync.index("pruneDetachedEntryGIFRows()")
for reset in (source("Rows").split("func handleUserChanged()", 1)[1],
              method("Navigation", "clearRetainedSearchDisplayIfOwnerChanged")):
    assert "clearResultRows()" in reset and "lastResultQuery = nil" in reset
assert "stopAllEntryGIFs()" in method("PageLife", "pageDidLeave")
assert "discardInvalidMineSearchSource()" in method("PageLife", "pageDidReturn")
assert "showLoadingState()" in method("Search", "discardInvalidMineSearchSource")


assert render.count("updateResultStatusBanner()") == 1
assert render.index("updateResultStatusBanner()") < render.index("updateSnapshotStaleBanner()") < render.index("restoreResultAnchor(reuseAnchor)")
assert method("States", "showFailedStateKeepingResults").count("updateResultStatusBanner()") == 1
# Keep the original stale/current/local/partial precedence and one status row.
status = method("States", "resultStatusText")
assert status.index("rendered != lastQuery") < status.index("if searchMineLocalOnly") < status.index("if partialArchiveNotice")
assert "insertArrangedSubview(wrap, at: 0)" in method("States", "updateResultStatusBanner")
assert "adjustContentOffsetForBannerHeightDelta" in method("States", "updateResultStatusBanner")

# Independent operation model. Counts are arranged removes, inserts and superview detaches.
def check(old, target, expected):
    changes = SequenceMatcher(None, old, target, autojunk=False).get_opcodes()
    removed = [i for op, a, b, _, _ in changes if op != "equal" for i in range(a, b)]
    added = [i for op, _, _, a, b in changes if op != "equal" for i in range(a, b)]
    detached = [old[i] for i in removed if old[i] not in target]
    # Replay all arranged operations independently of permanent detachment.
    stack = old.copy()
    for i in reversed(removed):
        stack.pop(i)
    for i in added:
        stack.insert(i, target[i])
    assert stack == target and set(detached) == set(old) - set(target)
    assert (len(removed), len(added), len(detached)) == expected


views = [object() for _ in range(101)]
check(views, views, (0, 0, 0))
check(views, views[:4] + [views[5], views[4]] + views[6:], (1, 1, 0))
check(views, views[:8] + [object()] + views[8:], (0, 1, 0))
check(views, views[:8] + views[9:], (1, 0, 1))
check(views, views[:8] + [object()] + views[9:], (1, 1, 1))
check(views, [], (101, 0, 101))
print("Search source + independent model passed (100 unchanged rows + header: 0 mutations)")

harness = r"""
import Foundation
class UIView {
    var isHidden = false
    weak var superview: Stack?
    func removeFromSuperview() { superview = nil }
}
final class UIButton: UIView { var invalidations = 0 }
final class Stack: UIView {
    var arrangedSubviews: [UIView] = []
    var edits = 0
    func removeArrangedSubview(_ view: UIView) {
        arrangedSubviews.remove(at: arrangedSubviews.firstIndex { $0 === view }!)
        edits += 1
    }
    func insertArrangedSubview(_ view: UIView, at i: Int) {
        precondition(!arrangedSubviews.contains { $0 === view })
        arrangedSubviews.insert(view, at: i)
        view.superview = self
        edits += 1
    }
    func addArrangedSubview(_ v: UIView) { insertArrangedSubview(v, at: arrangedSubviews.count) }
}
struct Entry { let id: String?; var signature = "original"; var isPublic = false }
struct SearchResult { let mine: [Entry]? }
struct SearchResultAnchor {}
enum BearyDevPreviewState { enum Mode { case none, forced }; static let forcedSearch = Mode.none }
enum BearyBatchOperations { static func invalidateRowPresentation(_ row: UIButton) { row.invalidations += 1 } }
enum BearyIconMotion { static func stopSpin(on: UIView, key: String) {} }
class Overlay { var cleared = false; func clear() { cleared = true } }
struct Holder { let row: UIButton?; let body = Overlay(), title = Overlay() }
final class BatchSelection {
    func installAccessibilityEntry(on row: UIButton, entryID: String) { precondition(!entryID.isEmpty) }
}
final class Search {
    let batchSelect: BatchSelection? = BatchSelection()
    var statusUpdates = 0
    var lastRenderedData: SearchResult?, lastRenderedQuery: String?, lastResultQuery: String?
    var showingResults = false
    let stateWrap = UIView(), errorStateWrap = UIView(), recentWrap = UIView(), stateRingView = UIView()
    let resultsStack = Stack(), ftsMineEntryIds = Set<String>()
    var mineSectionHeader: UIView?, resultStatusBanner: UIView?, lastGIFVisibleRefreshOffsetY: Double?
    var entryButtons: [UIButton] = [], rowEntryIds: [String] = []
    var entryRowById: [String: UIButton] = [:], entryRowContentSignatures: [String: String] = [:]
    var entryGIFRows: [Holder] = []
    func makeEntryRow(entry: Entry, query: String) -> UIButton? {
        guard let id = entry.id else { return nil }
        let row = UIButton()
        entryButtons.append(row)
        rowEntryIds.append(id)
        entryRowById[id] = row
        entryRowContentSignatures[id] = entry.signature
        entryGIFRows.append(Holder(row: row))
        return row
    }
    func entryRowContentSignature(entry: Entry) -> String { entry.signature }
    func makeSectionHeader(title: String) -> UIView { UIView() }
    func animateResultRows(query: String) { lastResultQuery = query }
    func captureFirstVisibleResultAnchor() -> SearchResultAnchor? { SearchResultAnchor() }
    func restoreResultAnchor(_ anchor: SearchResultAnchor?) {}
    func setSearchFooter(failed: Bool) {}
    func applyDevForcedSearch() {}
    func showNoneState(query: String) { clearResultRows() }
    func setNoneStateCentered(_ flag: Bool) {}
    func stopEmptyDecorAnimation() {}
    func bindSearchThumbnails(_ entries: [Entry]) {}
    func updateResultStatusBanner() { statusUpdates += 1 }
    func updateSnapshotStaleBanner() {}
    func refreshVisibleEntryGIFs() {}
    func updateSearchFooter() {}
""" + "\n".join([render, sync, method("States", "clearResultRows"),
                  method("States", "isMineSearchEntry"), method("Scroll", "pruneDetachedEntryGIFRows")]) + r"""
}
let vc = Search()
let stack = vc.resultsStack
func show(_ entries: [Entry], edits: Int, query: String = "a") {
    stack.edits = 0
    vc.statusUpdates = 0
    vc.renderResults(data: SearchResult(mine: entries), query: query)
    precondition(stack.edits == edits)
    var seen = Set<String>()
    let ids = entries.compactMap { $0.id }.filter { seen.insert($0).inserted }
    precondition(vc.statusUpdates == (entries.isEmpty ? 0 : 1))
    precondition(ids == vc.rowEntryIds && ids.count == vc.entryRowById.count)
    precondition(ids.count == vc.entryButtons.count && ids.count == vc.entryGIFRows.count)
    precondition(stack.arrangedSubviews.count == (ids.isEmpty ? 0 : ids.count + 1))
    precondition(stack.arrangedSubviews.first === vc.mineSectionHeader)
    for (i, id) in ids.enumerated() {
        let row = vc.entryButtons[i]
        precondition(row === vc.entryRowById[id] && row === stack.arrangedSubviews[i + 1])
        precondition(row.superview === stack)
    }
}
var batch = (0..<100).map { Entry(id: String($0)) }
show(batch, edits: 101)
let original = vc.entryButtons
show(batch + [batch[0]], edits: 0)
precondition(original.allSatisfy { $0.invalidations == 1 })
batch.swapAt(4, 5)
show(batch, edits: 2)
batch.insert(Entry(id: "new"), at: 3)
show(batch, edits: 1)
let retired = vc.entryGIFRows.last!
batch.remove(at: 3)
show(batch, edits: 1)
precondition(retired.row?.superview == nil && retired.body.cleared && retired.title.cleared)
batch[0].signature = "changed"
show(batch, edits: 2)
precondition(original[0].superview == nil && vc.entryButtons[0] !== original[0])
let before = vc.entryButtons
show(batch, edits: 202, query: "b")
precondition(before.allSatisfy { $0.superview == nil })
show([Entry(id: nil)], edits: 101, query: "b")
show(batch, edits: 101, query: "b")
show([], edits: 101, query: "b")
print("Swift renderResults counting stack passed")
"""
if which("swift"):
    with TemporaryDirectory() as tmp:
        script = Path(tmp) / "main.swift"
        script.write_text(harness, encoding="utf8")
        run(["swift", str(script)], check=True)
else:
    print("SKIP Swift counting stack (swift unavailable)")
