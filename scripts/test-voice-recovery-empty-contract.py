#!/usr/bin/env python3
"""Synthetic directory-name cases and read-only wiring; no actual recording."""
from pathlib import Path
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / "ios/App/App/BearyVoiceDiary.swift").read_text()
RECOVER = SOURCE.split("private static func recoverAccount(accountId:", 1)[1].split(
    "private static func makeRecoveryDraft(", 1
)[0]
SUFFIX = ".recording.json"


def candidate_ids(names):
    return [name[:-len(SUFFIX)] for name in names
            if name.endswith(SUFFIX) and len(name) > len(SUFFIX)]


class EmptyVoiceRecoveryContract(unittest.TestCase):
    def test_admission_before_archive_and_draft_reads(self):
        guard = RECOVER.index("guard !voiceIds.isEmpty else { return }")
        self.assertLess(RECOVER.index("names.compactMap"), guard)
        self.assertLess(guard, RECOVER.index("BearyDraftStore.loadAll"))
        self.assertLess(guard, RECOVER.index("BearyEntrySyncStore.loadReadableEntries"))
        self.assertLess(guard, RECOVER.index("for voiceId in voiceIds"))
        self.assertEqual(RECOVER.count("contentsOfDirectory"), 1)

    def test_no_processable_sidecars(self):
        for names in ([], ["present.m4a", "present.mp3", "unrelated.json"],
                      [".recording.json", "unfinished.recording.json.tmp"]):
            self.assertEqual(candidate_ids(names), [])

    def test_same_order_and_nonempty_stems(self):
        names = ["a.m4a", "b.recording.json", ".recording.json", "a.recording.json",
                 "missing.recording.json", "other.recording.json.tmp"]
        self.assertEqual(candidate_ids(names), ["b", "a", "missing"])
        self.assertIn("name.hasSuffix(suffix)", RECOVER)
        self.assertIn("String(name.dropLast(suffix.count))", RECOVER)
        self.assertIn("return voiceId.isEmpty ? nil : voiceId", RECOVER)

    def test_existing_recovery_and_failure_paths_are_retained(self):
        self.assertIn("if referenced.contains(voiceId)", RECOVER)
        self.assertIn("let audioName = names.first", RECOVER)
        self.assertIn("BearyVoiceStore.deleteVoiceId(voiceId, accountId: accountId)", RECOVER)
        self.assertIn("publishedVoiceKeys.contains(", RECOVER)
        self.assertIn("if makeRecoveryDraft(", RECOVER)


if __name__ == "__main__":
    unittest.main()
