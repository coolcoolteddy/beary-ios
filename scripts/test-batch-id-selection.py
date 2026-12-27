"""Source checks and an independent small-state model, not a UIKit run."""
from itertools import product
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"


def code(name):
    return (root / ("Beary" + name + ".swift")).read_text("utf8")


controller = code("BatchSelect")
assert "orderedSelection" not in controller
assert "private var selected = BearyBatchSelection()" in controller
assert "guard !previous.isExecuting" in controller
assert "if self.selectionGeneration == activation { self.sourceDidChange()" in controller
assert "selected.retain(Set(config.allIds()))" in controller
assert "config.allowsSelectAll, !isExecuting" in controller
assert "selected.toggleAll(config.allIds())" in controller
assert "selected.covers(available)" in controller
assert "let ids = selected.ids" in controller
assert "selected.count == before" in controller
assert "guard picked.count == ids.count" in code("BatchOperations")
assert "Set(items.map { $0.id }) == requested" in code("TrashBatchSelect")
for host in ["Timeline", "Search", "TagEntries", "DiaryBookEntries", "Favorites", "Archived", "Trash"]:
    assert "scheduleSourceChange()" in code(host + "ViewController")
assert "allowsSelectAll: false" in code("SearchViewController")
assert "private var ranks: [String: Int]" in code("BatchSelection")

# Pinned/date duplicates, replacement at identical count, empty IDs, reorders.
cases = 0
for old, new in product(product(["", "a", "b", "c"], repeat=3), repeat=2):
    selected = dict.fromkeys(filter(bool, old))
    available = set(new) - {""}
    kept = [key for key in selected if key in available]
    result = [] if available == set(kept) else list(dict.fromkeys(filter(bool, new)))
    assert kept == sorted(set(old) & available, key=old.index)
    assert result == ([] if available.issubset(set(old)) else sorted(available, key=new.index))
    assert len(result) == len(set(result))
    cases += 1
print(f"7 host source checks, {cases} synthetic ID transitions passed")
