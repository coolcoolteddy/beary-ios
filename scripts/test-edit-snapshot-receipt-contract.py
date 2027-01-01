#!/usr/bin/env python3
"""Synthetic sequence/failure model plus production call-site contracts."""
from pathlib import Path

root = Path(__file__).resolve().parents[1] / "ios/App/App"
snapshot = (root / "BearySnapshot.swift").read_text()
editor = (root / "BearyComposerPublish.swift").read_text()
mcp = (root / "BearyMCPInboxSync.swift").read_text()
writer = snapshot.split("private static func recordLocalSnapshotLocked", 1)[1].split("/// 导出用同步读全部快照记录", 1)[0]
assert "withLocalMutation(editClearTicket)" in writer
assert "capturedGeneration == generation(for: accountId) && authorized()" in writer
assert "BearyStoreSchema.mayWrite(to: url)" in writer
assert "NSFileNoSuchFileError" in writer and "NSFileReadNoSuchFileError" in writer
assert "record.pendingClear != true || ($0.id ?? 0) < 0" in writer
assert writer.index("try data.writeAtomically(to: url)") < writer.index("didWrite?()") < writer.index("actual == data")
assert "verified.snapshots.contains(snapshot)" in writer
commit = editor.split("private func commitEditSave(", 1)[1].split("// MARK: - 编辑媒体组装", 1)[0]
plain = mcp.split("private static func commitPlainUpdate(", 1)[1].split("/// Compare the complete decoded row", 1)[0]
favorite = mcp.split("private static func commitFavoriteUpdate(", 1)[1].split("private static func commitFavorite(", 1)[0]
for text, first_write in [(commit, "BearyCommitCompletion.run(primary:"), (plain, "BearyEntrySyncStore.upsertEntry"), (favorite, "BearyEntrySyncStore.upsertEntry")]:
    assert text.index("recordLocalSnapshotVerified(") < text.index(first_write)
    assert "recordLocalSnapshot(" not in text
assert "authorized: { attemptIsCurrent() && source.current() }" in commit
assert "didWrite: scope.didWrite" in plain and "didWrite: scope.didWrite" in favorite

# Synthetic failure model: a missing/failed/retired receipt cannot overwrite
# the primary; a backed-up old text is harmless if primary publication fails.
def simulate(*, backup_written, readback_matches, scope_current, primary_succeeds):
    old, history = "prior fixture", []
    if backup_written:
        history.append(old)
    if not (backup_written and readback_matches and scope_current):
        return old, history, False
    if not primary_succeeds:
        return old, history, False
    return "new fixture", history, True

assert simulate(backup_written=False, readback_matches=False, scope_current=True, primary_succeeds=True) == ("prior fixture", [], False)
assert simulate(backup_written=True, readback_matches=False, scope_current=True, primary_succeeds=True) == ("prior fixture", ["prior fixture"], False)
assert simulate(backup_written=True, readback_matches=True, scope_current=False, primary_succeeds=True) == ("prior fixture", ["prior fixture"], False)
assert simulate(backup_written=True, readback_matches=True, scope_current=True, primary_succeeds=False) == ("prior fixture", ["prior fixture"], False)
assert simulate(backup_written=True, readback_matches=True, scope_current=True, primary_succeeds=True) == ("new fixture", ["prior fixture"], True)
print("edit snapshot receipt contract passed")
