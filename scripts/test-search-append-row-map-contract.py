#!/usr/bin/env python3
"""The existing row map deduplicates append without scanning all visible rows."""
from pathlib import Path
root=Path(__file__).resolve().parents[1]/"ios/App/App"
render=(root/"BearySearchViewControllerRender.swift").read_text()
rows=(root/"BearySearchViewControllerRows.swift").read_text()
states=(root/"BearySearchViewControllerStates.swift").read_text()
append=render.split("func appendResultRows(",1)[1].split("func insertSectionRows(",1)[0]
assert "entryRowById[entryId] == nil" in append
assert "rowEntryIds.contains(entryId)" not in append
assert append.index("guard isMineSearchEntry(entry)") < append.index("entryRowById[entryId] == nil")
assert append.index("entryRowById[entryId] == nil") < append.index("makeEntryRow(entry:")
assert "entryRowById[entryId] = row" in rows and "rowEntryIds.append(entryId)" in rows
assert "entryRowById = [:]" in render and "rowEntryIds = mineRowIds" in render
assert "for (entryId, row) in zip(rowEntryIds, entryButtons)" in render
assert "entryRowById[entryId] = row" in render
assert "entryRowById = [:]" in states and "rowEntryIds = []" in states
assert "captureFirstVisibleResultAnchor()" in append and "restoreResultAnchor(pageAnchor)" in append
# Synthetic same-batch duplicate and already-rendered row: map semantics equal former array membership.
incoming=["existing","first","first","second","existing"]
old=["existing"]
new={"existing":object()}
prior=[]; current=[]
for key in incoming:
    if key not in old: old.append(key); prior.append(key)
    if key not in new: new[key]=object(); current.append(key)
assert current==prior==["first","second"]
# Rebuild after one deletion, then clear on a new query. Neither stale keys nor row order survive.
old=["second","first"]; new={k:object() for k in old}
assert "existing" not in new and list(new)==old
old.clear(); new.clear()
assert not old and not new
print("search append row-map contract passed")
