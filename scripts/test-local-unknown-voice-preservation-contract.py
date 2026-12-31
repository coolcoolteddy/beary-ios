"""Narrow local recording refill source contract; no media/network calls."""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "ios/App/App"
PUB = (APP / "BearyComposerPublish.swift").read_text()
STORE = (APP / "BearyEntrySyncStore.swift").read_text()


class Contract(unittest.TestCase):
    def test_old_checkpoint_removal_not_replayed(self):
        block = PUB.split("if checkpoint.needsUnknownVoiceRefill {", 1)[1].split("} else if let voice = checkpoint.voice {", 1)[0]
        self.assertIn("editVoiceRemoved = false", block)
        self.assertIn("editVoiceRefillUnknown = true", block)
        self.assertIn("setVoiceItem(nil)", block)
        self.assertIn("checkpoint.stagedVoiceAfterUnknownRefill", block)
        self.assertIn("restoreVoiceItem(from: voice", block)
        self.assertNotIn("fillVoiceItemFromEntry", block)
        self.assertNotIn("editVoiceRemoved = true", block)

    def test_unknown_scope_suppresses_later_refill_and_staged_cancel(self):
        draft = (APP / "BearyComposerDraft.swift").read_text()
        self.assertIn("if !editVoiceRemoved, !editVoiceRefillUnknown, voiceItem == nil", draft)
        media = (APP / "BearyComposerMedia.swift").read_text()
        fill = media.split("func fillVoiceItemFromEntry", 1)[1].split("func finishCommittedVoiceEdit", 1)[0]
        self.assertLess(fill.index("guard !editVoiceRefillUnknown"), fill.index("BearyVoiceStore.audioURL"))
        removal = media.split("func removeVoiceItem()", 1)[1].split("func undoRemovedVoice()", 1)[0]
        self.assertIn("if isEditMode, !editVoiceRefillUnknown", removal)
        self.assertNotIn("deleteVoice", removal)

    def test_recovery_marker_is_local_optional_and_staged_id_is_distinct(self):
        checkpoint = (APP / "BearyDraftStore.swift").read_text()
        self.assertIn("var voiceRefillUnknown: Bool? = nil", checkpoint)
        self.assertIn("voiceRemoved || voiceRefillUnknown == true", checkpoint)
        self.assertIn("UUID(uuidString: voice.voiceId) != nil", checkpoint)
        self.assertIn('voice.voiceId.lowercased() != entryId.sanitizedFileStem', checkpoint)
        self.assertIn("voiceRefillUnknown: editVoiceRefillUnknown ? true : nil", PUB)

    def test_only_unknown_item_uses_new_writer(self):
        self.assertIn("let preserveUnknownVoice = voice == nil && !removeVoice && !dateMoved", PUB)
        self.assertIn("if preserveUnknownVoice {", PUB)
        self.assertIn("commitLocalVoicePreservation(", PUB)
        self.assertIn("} else if editVoiceRemoved || (selectedDiaryDate != nil && !copyRequested) {\n            updated.voiceKey = nil", PUB)
        self.assertIn("guard removeVoice else { return true }\n                        BearyVoiceStore.deleteVoice", PUB)

    def test_unknown_keeps_current_primary_without_legacy_deletion(self):
        block = STORE.split("if let localVoicePreservation, resolved[index].id", 1)[1].split("voiceFilesToDelete.append", 1)[0]
        self.assertIn("localVoicePreservation.applying", block)
        self.assertIn("continue", block)
        self.assertIn("primaryVoiceRows(accountId: accountId", STORE)
        self.assertIn("preservation.matches(rows[0])", STORE)
        self.assertIn("return rows[0]", STORE)
        self.assertNotIn("contentFingerprint", STORE.split("static func commitLocalVoicePreservation", 1)[1].split("/// 发布/编辑 upsert", 1)[0])

    def test_same_day_only_and_legacy_date_path(self):
        helper = STORE.split("static func commitLocalVoicePreservation", 1)[1].split("/// 发布/编辑 upsert", 1)[0]
        self.assertIn("primaryVoiceRows(accountId: accountId", helper)
        self.assertNotIn("strictReceiptEntries", helper)
        self.assertNotIn("removeFromOtherDays", helper)
        self.assertIn("guard !removeFromOtherDays, dayKey == localVoicePreservation.sourceDay", STORE)
        self.assertNotIn("otherDayKey == localVoicePreservation.sourceDay", STORE)
        self.assertIn("return BearyEntrySyncStore.upsertEntry(accountId: bucketAccountId, entry: merged, removeFromOtherDays: dateMoved, admitsEdit: admitsEdit)", PUB)
        self.assertIn("let merged = BearyEntrySyncStore.mergeEditProposal", PUB)
        self.assertIn("proposal: merged", PUB)

    def test_result_actual_not_stale_proposal(self):
        self.assertIn("savedEntry = actual", PUB)
        self.assertIn("self.editingEntry = committedEntry", PUB)
        self.assertIn("self.onUpdated?(committedEntry)", PUB)

    def test_existing_remote_and_native_cases(self):
        source = (ROOT / "ios/App/BearyCoreTests/BearyEntrySyncStoreTests.swift").read_text()
        original = source.split("func testVoiceRemovalPropagatesAndDeletesLocalVoiceFile()", 1)[1].split("\n    func ", 1)[0]
        self.assertIn("incoming.updatedAt = 1735689600000 + 60000", original)
        self.assertIn("XCTAssertFalse(FileManager.default.fileExists(atPath: voiceFile.path))", original)
        for name in ("CurrentPrimaryAndBytes", "LegacyAndOrdinaryEmptyMetadata",
                     "UnrelatedExistingMediaOverlay", "RejectsUnreadablePrimaryWithoutFallbackWrite",
                     "KeepsExistingDateMoveBehavior",
                     "LegacyRemovalRecoveryDoesNotTreatOldOriginalAsStagedRecording",
                     "UnknownVoiceRefillCheckpointRoundTripKeepsStagedIdentityAndUncertainty"):
            self.assertIn(name, source)


if __name__ == "__main__":
    unittest.main()
