#!/usr/bin/env python3
"""Read-only wiring tests: no diary, account, network, or media store."""
from pathlib import Path
import unittest
ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
EXPORT = (ROOT / "BearyMarkdownExport.swift").read_text()
PACKAGE = (ROOT / "BearyBackupPackage.swift").read_text()
CACHE = (ROOT / "BearyCloudKitSync.swift").read_text()


class MarkdownVoiceExportContract(unittest.TestCase):
    def test_preview_and_build_share_reference_resolver(self):
        self.assertEqual(EXPORT.count("exportVoiceSources("), 3)
        resolver = EXPORT.split("private static func exportVoiceSources(", 1)[1].split("private final class Builder", 1)[0]
        self.assertIn("entry.voiceKey.flatMap", resolver)
        self.assertIn("BearyCloudKitSync.localMediaCandidates(forKey: hash, createDirectories: false)", resolver)
        self.assertIn("supported.contains(ext)", resolver)
        self.assertNotIn("localMediaFileURL(", resolver)
        self.assertNotIn("audioURL(forEntryId:", resolver)
        self.assertIn("BearyBackupPackage.exactLegacyVoiceCandidate(", resolver)
        self.assertIn("basename == stem, supported.contains(ext)", PACKAGE)
        self.assertIn("matching.count == 1", PACKAGE)
        self.assertIn("guard supported.contains(ext) else { return nil }", PACKAGE)
        self.assertLess(resolver.index("!supported.contains(declared)"), resolver.index("readOnlyDirectory(forAccount:"))
        read_only = CACHE.split("if !createDirectories {", 1)[1].split("var urls =", 1)[0]
        self.assertNotIn("ensureDirectory", read_only)
        self.assertNotIn("mediaCacheDirectory()", read_only)
        self.assertNotIn("audioURL(for: entry", resolver)
        cache = CACHE.split("static func localMediaCandidates(", 1)[1].split("/// Read-only", 1)[0]
        self.assertIn("legacyMediaCacheDirectory()", cache)
        self.assertIn("mediaRescueDirectory()", cache)
        self.assertNotIn("scheduleLegacyMediaMigration", cache)

    def test_metadata_not_orphan_authorizes_and_missing_id_reports(self):
        resolver = EXPORT.split("private static func exportVoiceSources(", 1)[1].split("private final class Builder", 1)[0]
        self.assertLess(resolver.index("guard expectsExportVoice(entry)"), resolver.index("readOnlyDirectory(forAccount:"))
        self.assertIn("if entry.voiceKey?.isEmpty == false, hash == nil { return ([], nil, true) }", resolver)
        builder = EXPORT.split("let audioDir = stagingDir.appendingPathComponent", 1)[1]
        self.assertLess(builder.index("if BearyMarkdownExport.expectsExportVoice(entry) { missingAttachments += 1 }"),
                        builder.index("let voice = BearyMarkdownExport.exportVoiceSources("))
        self.assertIn("BearyVoiceStore.sanitizedId(String(entryId.prefix(8)))", builder)

    def test_builder_only_indexes_verified_staged_bytes(self):
        builder = EXPORT.split("let voice = BearyMarkdownExport.exportVoiceSources(", 1)[1]
        self.assertLess(builder.index("guard BearyBackupPackage.stageExportMedia("),
                        builder.index('voiceRefByEntryId[entryId] = "audio/" + name'))
        self.assertIn("if !included { missingAttachments += 1 }", builder)
        staging = PACKAGE.split("static func stageExportMedia(", 1)[1].split("/// 校验解压", 1)[0]
        self.assertLess(staging.index("let original = sha256(fileURL: source)"),
                        staging.index("try copy(source, destination)"))
        self.assertLess(staging.index("try copy(source, destination)"), staging.index("verifiedExportMediaSize(at: destination"))
        self.assertIn("expectedHash: original.hex) == originalSize", staging)
        self.assertNotIn("removeItem(at: source)", staging)
        self.assertIn("measured.hex == expectedHash.lowercased()", PACKAGE)


if __name__ == '__main__':
    unittest.main()
