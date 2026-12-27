"""Static wiring checks and independent synthetic callback schedules."""
from itertools import product
from pathlib import Path

app = Path(__file__).resolve().parents[1] / "ios/App/App"


def code(name):
    return (app / ("Beary" + name + ".swift")).read_text("utf8")


binding = code("BatchRowBinding")
controller = code("BatchSelect")
ops = code("BatchOperations")
assert "checkViews[" not in controller and ".tag = 0" not in controller
assert "Set<BearyBatchRowBinding>()" in controller
assert "hasher.combine(ObjectIdentifier(binding))" in controller
assert "self.config.visibleRows().contains(where: { $0.0 == id && $0.2 === row })" in controller
assert "binding?.finishFade(ticket)" in controller
assert "if fade == ticket { removeCheck() }" in binding
assert "old.entryID == entryID, old.owner === owner" in binding
assert "actions.object(forKey: element)?.custom === custom" in binding
assert "if restore, old.selecting, owns(old.custom, on: element)" in binding
assert "BearyBatchRowBinding.invalidate(view)" in ops
assert "BearyBatchOperations.invalidateRowPresentation(rowView)" not in ops
for file, count in [("TimelineCell", 2), ("DiaryCardCell", 1), ("DiaryCardCellConfigure", 2)]:
    assert code(file).count("BearyBatchOperations.invalidateRowPresentation(self)") == count
assert "BearyBatchOperations.releaseDimLease(old, on: rowView)" in ops
assert "contentOffset =" not in controller

# Two physical rows start out showing one ID. Only the originating fade
# may remove its own check, even if another fade starts on a reused row.
cases = 0
for events in product("frabs", repeat=5):
    generation = ticket = 0
    bound = "A"
    check = True
    pending = None
    old = []
    sibling = ("A", True)
    for e in events:
        if e == "f" and check and pending is None:
            ticket += 1
            pending = generation, ticket
            old.append(pending)
        if e in "ab":
            generation += 1
            bound, check, pending = e.upper(), False, None
        if e == "r":
            check, pending = True, None
        if e == "s" and old:
            callback = old.pop(0)
            before = generation, bound, check, pending
            if callback == pending:
                assert callback[0] == generation
                check, pending = False, None
            else:
                assert before == (generation, bound, check, pending)
        assert sibling == ("A", True)
        assert pending is None or pending[0] == generation
    cases += 1
print(f"Row + AX + dim source checks, {cases} synthetic reuse/fade sequences passed")
