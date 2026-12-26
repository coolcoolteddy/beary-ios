#!/usr/bin/env python3
"""The write receipt must never be sourced from a tolerant display read."""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
source = (ROOT / "BearyEntrySyncStore.swift").read_text()
save = source.split("static func saveDay(accountId:", 1)[1].split("private static func deleteLocalVoiceFile", 1)[0]
receipt = source.split("static func writeVerifiedDayFile", 1)[1].split("private static func saveDayToDirectory", 1)[0]
stage = source.split("static func verifyStagedDayReceipts", 1)[1].split("static func recoverIfNeeded", 1)[0]
full = source.split("static func commitFullSync", 1)[1].split("static func isContentHashMediaKey", 1)[0]

assert "actual == intended" in receipt
assert "primaryDayBytes(at: url)" in receipt
assert "decodeArrayForCompleteExport" in receipt
assert "roundTripped" not in save
assert save.index("willWrite: primaryWriteAttempt) != nil") < save.index("deleteLocalVoiceFile")
assert "Set(names) == Set(receipts.keys.map" in stage
assert "url.standardizedFileURL.path == receipt.path" in stage
assert "SHA256.hash(data: actual)" in stage
assert full.index("verifyStagedDayReceipts(directory: staging, receipts: receipts)") < full.index("removeItem(at: backup)")
assert "verifyDayFile" not in full
assert receipt.index("try FileManager.ensureDirectory") < receipt.index("willWrite?()") < receipt.index("try write(intended, url)")
assert save.index("willWrite: primaryWriteAttempt) != nil") < save.index("primaryVerifiedRows?(resolved)")
print("entry day write receipt source contract passed")
