"""Check real Swift restore wiring. This does not run Foundation or XCTest."""
from pathlib import Path
import unittest

app = Path(__file__).resolve().parents[1] / "ios/App/App"
backup = (app / "BearyBackup.swift").read_text(encoding="utf8")
store = (app / "BearyDraftStore.swift").read_text(encoding="utf8")
section = backup.split("// 草稿：按 draftId", 1)[1].split("// 回收站：并集", 1)[0]
source = backup.partition("private struct DraftRestoreSource {")[2].partition("private static func restoreDraftFiles(")[0]


class DraftRestore(unittest.TestCase):
    def ordered(self, code, *tokens):
        offset = 0
        for token in tokens:
            pos = code.find(token, offset)
            self.assertGreaterEqual(pos, 0, token)
            offset = pos + len(token)

    def test_owned_raw_source_or_failure(self):
        self.assertNotIn("BearyDraftStore.loadAll(", section)
        self.assertIn("beary_draft_v3_-1.json", store)
        self.ordered(section, "guard !payload.drafts.isEmpty", "try? DraftRestoreSource.read(",
                     "report.failed +=", "return", "draftsById = source.rows", "for var draft in payload.drafts")
        self.ordered(source, "writeLock.lock()", "fileURL(for: accountId, createDirectory: false)",
                     "if stamp == .absent", "drafts = []", "Data(contentsOf: url)",
                     "decode(Header.self", "decodeArrayForCompleteExport(", "rows[draft.draftId] == nil",
                     "guard source.isCurrent()", "return source")
        for token in ("schema_version", "unsupportedVersion", "BearyStoreSchema.currentVersion",
                      "draft.draftId.nonBlank", "legacyGlobalFileURL()", "legacyV2FileURL()",
                      "BearyDraftStore.v1Key", '".tmp"', '".bad-"', '".corrupt-"',
                      "BearyCrypto.sha256Hex(data) == digest", "stamp(url) == stamp",
                      "currentCommittedVersion() == version"):
            self.assertIn(token, source)
        self.assertNotIn("?? []", source)

    def test_admission_media_then_metadata(self):
        start = backup.split("static func restore(", 1)[1]
        self.ordered(start, "captureLocalMutation()", "restoreQueue.async", "draftTicket: draftTicket")
        self.assertEqual(section.count("restoreDraftFiles("), 1)
        self.assertEqual(section.count("BearyDraftStore.saveAll("), 1)
        self.ordered(section, "withLocalMutation(draftTicket)", "performAdmittedAsyncMutation(ticket: draftTicket)",
                     "source.isCurrent()", "isCurrent()", "restoreDraftFiles(",
                     "source.isCurrent()", "isCurrent()", "BearyDraftStore.saveAll(")
        self.assertIn("acceptsLocalMutation(draftTicket)", section)
        self.assertNotIn("prepareDraftFiles(", backup)
        self.assertNotIn("moveItem(", section)

    def test_count_only_verified_unique_winners(self):
        self.ordered(section, "local.updatedAt >= draft.updatedAt", "draft.quoteReferenceOnly",
                     "winningDraftIds.insert(draft.draftId)", "guard !winningDraftIds.isEmpty",
                     r"merged.map(\.quoteReferenceOnly)", "BearyDraftStore.saveAll(",
                     "verified = try? DraftRestoreSource.read(", "receipt(Array(verified.rows.values)) == expected",
                     "guard saved == true", "report.failed +=", "return", "draftsSaved = true",
                     "report.drafts += winningDraftIds.count")
        self.assertEqual(section.count("report.drafts"), 1)
        self.assertNotIn("report.missingMedia", section)
        self.assertIn("encoder.outputFormatting = [.sortedKeys]", source)

    def test_original_sidecar_and_media_paths(self):
        sidecars = backup.partition("if let sidecars = payload.transcriptSidecars, shouldContinue()")[2]
        self.ordered(sidecars, "if draftsSaved", "for draftId in winningDraftIds",
                     "BearyTranscriptStore.load(", "BearyTranscriptStore.saveRestored(")
        self.assertNotIn("BearyTranscriptStore.receiptIsCurrent(", sidecars)
        self.assertNotIn("draftReceiptVersion", backup)
        files = backup.partition("private static func restoreDraftFiles(")[2]
        self.ordered(files, "winningDraftIds", "BearyEditorPreparedFile.prepareRestore(",
                     "sourceCurrent(), file.isUnchanged()", "report.missingMedia += 1")
        self.assertNotIn("removeItem(at: dest)", files)
        self.ordered(section, "journal.media = files", "BearyDraftStore.saveAll(",
                     "journal.begin(index, current: { source.isCurrent() && isCurrent() })",
                     "files.allSatisfy({ $0.restoreIntact })", "index.installRestore(")


if __name__ == "__main__":
    unittest.main()
