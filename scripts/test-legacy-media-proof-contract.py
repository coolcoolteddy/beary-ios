#!/usr/bin/env python3
"""Static wiring and synthetic migration model, not native filesystem verification."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
ENTRY = (ROOT / "BearyEntrySyncStore.swift").read_text()
ATTACHMENT = (ROOT / "BearyDiaryAttachments.swift").read_text()
DRAFT = (ROOT / "BearyDraftStoreMigration.swift").read_text()


def phase(source, target, step, write_ok=True):
    """Absent=None; directory maps model subtree; target not mutated on conflict."""
    if target is not None:
        return (source == target, target)
    if source is None or step == "receipt":
        return (False, target)
    if step == "prepare":
        return (True, target)
    return (write_ok, source if write_ok else target)


class LegacyMediaProofContract(unittest.TestCase):
    def test_identical_and_conflict(self):
        self.assertEqual(phase(b"old", b"old", "receipt"), (True, b"old"))
        self.assertEqual(phase(b"old", b"NEW", "publish"), (False, b"NEW"))
        self.assertEqual(phase(b"old", b"NEW", "prepare"), (False, b"NEW"))

    def test_partial_directory_and_failed_write(self):
        source = {"a": b"one", "b": b"two"}
        partial = {"a": b"one"}
        self.assertEqual(phase(source, partial, "publish"), (False, partial))
        self.assertEqual(phase(source, None, "publish", False), (False, None))
        self.assertEqual(phase(source, None, "prepare"), (True, None))
        self.assertEqual(phase(source, None, "receipt"), (False, None))
        self.assertEqual(phase(source, None, "publish"), (True, source))

    def test_actual_exclusive_stage_and_no_destination_delete(self):
        helper = ENTRY.split("enum BearyLegacyMediaProof {", 1)[1].split("/// In-process exposure", 1)[0]
        self.assertIn("renamex_np(src, dst, UInt32(RENAME_EXCL))", helper)
        self.assertIn("try fm.copyItem(at: source, to: item)", helper)
        self.assertLess(helper.index("guard prove(source, item"), helper.index("if !publishExclusive(item"))
        self.assertIn("return prove(source, target, kind: kind)", helper)
        self.assertIn("defer { try? fm.removeItem(at: stage) }", helper)
        self.assertNotIn("removeItem(at: target)", helper)
        self.assertNotIn("removeItem(at: source)", helper)

    def test_actual_kind_and_bounded_comparison(self):
        helper = ENTRY.split("enum BearyLegacyMediaProof {", 1)[1].split("/// In-process exposure", 1)[0]
        for token in ("case .found(.typeDirectory)", "case .found(.typeRegular)",
                      "Set(names) == Set(other)", "guard lhs == rhs",
                      "read(upToCount: 256 * 1024)", "unchanged(sourceBefore"):
            self.assertIn(token, helper)

    def test_actual_four_paths_and_initial_evidence(self):
        merge = ENTRY.split("static func mergeLegacyBucket(from sourceAccountId:", 1)[1].split("private static func mergeLegacyVoiceSidecars", 1)[0]
        self.assertLess(merge.index("phase: .prepare"), merge.index("saveDay("))
        self.assertIn("legacyMediaEvidence(from: sourceAccountId) == mediaEvidence", merge)
        self.assertIn("phase: .publish", merge)
        self.assertIn("phase: .receipt", merge)
        self.assertIn("draftImagesOk", merge)
        self.assertIn("outcome.legacyMediaEvidence = mediaEvidence", merge)
        for source in (ATTACHMENT, DRAFT):
            self.assertIn("BearyLegacyMediaProof.transferChildren", source)
        self.assertIn("BearyLegacyMediaProof.transferPrefixedFiles", ENTRY)

    def test_actual_retirement_gate(self):
        migrate = ENTRY.split("static func migrateLegacyBucketsToSingleBucket()", 1)[1].split("private static func saveSingleBucketReport", 1)[0]
        run = ENTRY.split("private static func runPreparedLegacyImport", 1)[1].split("/// Former backup names", 1)[0]
        self.assertIn("BearyLegacyRetirement.prepare(", migrate)
        self.assertLess(run.index("BearyLegacyRetirement.beginImport("), run.index("let result = mergeLegacyBucket"))
        self.assertLess(run.index("phase: .receipt"), run.index("BearyLegacyRetirement.admitVerifiedImport"))
        self.assertIn("legacyMediaEvidence(from: sourceId) == evidence", run)
        self.assertIn("BearyLegacyRetirement.finish(base: base, plan: admitted", run)
        self.assertIn("failed.append(sourceId)", migrate)


if __name__ == "__main__":
    unittest.main()
