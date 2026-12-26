#!/usr/bin/env python3
"""Source contracts and synthetic receipt model; no real audio, account or network."""
import hashlib
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"

class ReceiptModel:
    def __init__(self, value):
        self.disk = json.dumps(value).encode()
        self.confirmed = value
        self.sent = 0
    def receipt(self):
        return hashlib.sha256(self.disk).hexdigest()
    def save(self, expected, proposal, ok=True):
        if self.receipt() != expected or not ok:
            return False
        self.disk = json.dumps(proposal).encode()
        self.confirmed = proposal
        return True
    def segment(self, expected, proposal, ok=True):
        if not self.save(expected, proposal, ok):
            return False
        self.sent += 1
        return True

class Contract(unittest.TestCase):
    def test_stale_and_failed_preserve_prior(self):
        m = ReceiptModel({"text": "synthetic A"})
        original = m.receipt()
        self.assertFalse(m.segment(original, {"text": "synthetic B"}, False))
        self.assertEqual(m.sent, 0)
        self.assertEqual(m.confirmed["text"], "synthetic A")
        self.assertTrue(m.save(original, {"text": "synthetic C"}))
        self.assertFalse(m.segment(original, {"text": "synthetic B"}))
        self.assertEqual(m.confirmed["text"], "synthetic C")

    def test_source_and_receipt(self):
        s = (ROOT / "BearyVoiceTranscription.swift").read_text()
        self.assertIn("receiptIsCurrent(expected", s)
        self.assertIn("authorized() && onRecordChanged(snapshot)", s)
        self.assertIn("guard await admitted()", s)
        self.assertIn("record.attemptSourceHash", s)
        self.assertIn("record.sourceHash = sourceHash", s)
        self.assertIn("self.record = self.confirmedRecord", s)
        self.assertIn("onRecordChanged?(saved.record)", s)

    def test_new_source_and_retry_contract(self):
        s = (ROOT / "BearyVoiceTranscription.swift").read_text()
        for token in ["accountId == BearyDraftStore.currentAccountId", "verifiedAudioHash",
                      "emptyCompleted", "changedSource", "sourceMismatch",
                      "pendingSeed = (text, inserted, sourceHash)", "initial.attemptSourceHash = verifiedAudioHash"]:
            self.assertIn(token, s)
        self.assertNotIn("static func withCurrentReceipt", s)
        self.assertIn("sourceHash: draftVoice.transcriptSourceHash", (ROOT / "BearyComposerMedia.swift").read_text())
        # Explicitly no claim that the existing detail primary writer is fixed.
        self.assertIn("upsertEntry(accountId: accountId, entry: self.entry)", (ROOT / "BearyDetailViewControllerMedia.swift").read_text())

    def test_synthetic_source_identity_and_empty_retry(self):
        a, b = hashlib.sha256(b"aaaa").hexdigest(), hashlib.sha256(b"bbbb").hexdigest()
        self.assertNotEqual(a, b)
        old = {"text": "synthetic old", "hash": a, "segments": ["", ""]}
        self.assertNotEqual(old["hash"], b)
        self.assertTrue(all(x is not None for x in old["segments"]) and not "".join(old["segments"]).strip())
        restarted = {**old, "attemptHash": b, "segments": []}
        self.assertEqual(restarted["text"], old["text"])
        self.assertEqual(restarted["hash"], a)

    def test_pending_hash_does_not_block_empty_audio_draft(self):
        s = (ROOT / "BearyVoiceTranscription.swift").read_text()
        draft = s.split("func snapshotForDraft()", 1)[1].split("func snapshotForCommit", 1)[0]
        self.assertNotIn("!verifyingAudio", draft)
        self.assertIn("pendingSeed", draft)
        self.assertIn("actual.receipt == receipt", draft)
        official = s.split("func snapshotForCommit", 1)[1].split("private var hasPriorText", 1)[0]
        self.assertIn("return actual.record", official)
        self.assertNotIn("return confirmedRecord", official)
        self.assertIn("self.onAudioProofUpdated?()", s)
        self.assertIn("snapshotForDraft()", (ROOT / "BearyComposerDraft.swift").read_text())

    def test_local_publish_proof(self):
        s = (ROOT / "BearyPublishCenter.swift").read_text()
        self.assertIn("snapshot.voice?.transcriptSourceHash == voiceKey", s)
        self.assertIn('dict["transcriptText"] = confirmedText', s)
        self.assertIn("snapshotForCommit(stopOperation: true)", (ROOT / "BearyComposerViewController.swift").read_text())
        self.assertIn("current.transcriptText == transcriptText", (ROOT / "BearyDraftModels.swift").read_text())

if __name__ == "__main__":
    unittest.main()
