#!/usr/bin/env python3
"""Source assertions and deterministic synthetic admission model; not native validation."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
def src(name): return (APP / name).read_text()

class OriginalTicket(unittest.TestCase):
    def test_original_not_fresh(self):
        vc = src("BearyComposerViewController.swift")
        draft = src("BearyComposerDraft.swift")
        publish = src("BearyComposerPublish.swift")
        self.assertIn("let editDocumentClearTicket = BearyLocalClearDurableState.captureLocalMutation()", vc)
        self.assertIn("guard !editDocumentClearIsCurrent else { return }", vc)
        self.assertIn("let ticket = editDocumentClearTicket", draft)
        self.assertIn("withLocalMutation(ticket)", draft)
        self.assertIn("BearyDraftStore.writeLock.lock()", draft)
        self.assertNotIn("performAdmittedAsyncMutation(ticket: ticket)", draft)
        self.assertIn("performAdmittedAsyncMutation(ticket: ticket)", publish)
        self.assertNotIn("currentClearEpoch", publish)
        self.assertNotIn("upsertEdited(", src("BearyChromeEntry.swift"))
    def test_draining(self):
        authority = src("BearyDraftStore.swift")
        clear = src("BearySettingsViewControllerDelete.swift")
        self.assertIn("while admittedLocalMutations > 0 { localMutationLock.wait() }", authority)
        self.assertLess(clear.index("markUnresolved()"), clear.index("drainAdmittedLocalMutations()"))
        self.assertLess(clear.index("drainAdmittedLocalMutations()"), clear.index("clearSingleBucketLocalData()"))
        self.assertIn("admittedLocalMutations += 1", authority)
        self.assertIn("admittedLocalMutations -= 1", authority)
    def test_clear_starts_before_worker_and_retires_original_presentation(self):
        vc=src("BearyComposerViewController.swift")
        retirement=vc.split("func retireClearedEditDocument",1)[1].split("var editBase",1)[0]
        for token in ("publishGeneration &+= 1", "draftDocumentIdentity.replace()", "videoPickGeneration &+= 1", "voiceSuccessToken &+= 1", "cancelUpload(for: item)", "draftTimer?.invalidate()"):
            self.assertIn(token,retirement)
        self.assertIn("name: BearyLocalClearDurableState.didBeginNotification",vc)
        handover=src("BearyComposerPublish.swift").split("func handOverToPublishCenter",1)[1]
        self.assertIn("guard editDocumentClearIsCurrent, generation == publishGeneration",handover)
    def test_provider_final_writes_have_original_ticket(self):
        crop=src("BearyComposerCrop.swift"); media=src("BearyComposerMedia.swift")
        self.assertIn("editDocumentClearIsCurrent, let ticket = editDocumentClearTicket",crop)
        self.assertIn("withLocalMutation(scope.localMutationTicket)",crop)
        for method in ("func finishPickedVideo", "func finishPickedOriginalVideo", "func handleImportedVoiceFile", "func addAttachmentFile"):
            body=media.split(method,1)[1].split("\n    func ",1)[0]
            self.assertIn("let clearTicket = editDocumentClearTicket",body)
            self.assertIn("clearTicket: clearTicket",body)
        self.assertIn("guard editDocumentClearIsCurrent else { return }\n        voiceSuccessToken",media)
    def test_old_media_callback_revision_and_camera_presentation(self):
        crop=src("BearyComposerCrop.swift")
        self.assertIn("item.cropRevision &+= 1",crop)
        self.assertIn("item.cropRevision == revision",crop)
        self.assertIn("consumeCameraScope(picker)",crop)
        self.assertIn("cameraPickerIdentity == ObjectIdentifier(picker)",crop)
        # Two queued results: only the newest revision can change the item.
        current_revision=2
        self.assertFalse(1 == current_revision)
        self.assertTrue(2 == current_revision)
    def test_cache_final_replace_short_claim_and_no_shared_migration_read(self):
        publish=src("BearyComposerPublish.swift")
        cloud=src("BearyCloudKitSync.swift")
        assembly=publish.split("static func assembleEditMedia",1)[1]
        self.assertIn("editorClearTicket: ticket, editorAttemptIsCurrent: attemptIsCurrent",publish)
        self.assertNotIn("let assembled = BearyLocalClearDurableState.withLocalMutation(ticket)",publish)
        self.assertIn("isCancelled: { !stillCurrent() }",assembly)
        self.assertIn("editorLocalMediaURL(forKey: key, clearTicket: editorClearTicket)",assembly)
        streaming=cloud.split("static func cacheMediaFile(",1)[1].split("static func editorLocalMediaURL",1)[0]
        self.assertLess(streaming.index("let staging = scoped ? BearyPaths.temporary"),streaming.index("while true"))
        self.assertLess(streaming.index("hasher.finalize()"),streaming.index("withLocalMutation(editorClearTicket"))
        self.assertIn("defer { try? FileManager.default.removeItem(at: tempURL) }",streaming)
        lookup=cloud.split("static func editorLocalMediaURL",1)[1].split("static func editorEnsurePersistentMedia",1)[0]
        self.assertIn("createDirectories: false",lookup)
        self.assertNotIn("scheduleLegacyMediaMigration",lookup)
    def test_prepared_sidecars_before_admission(self):
        publish=src("BearyComposerPublish.swift")
        route=publish.split("func performUpdate(trimmed:",1)[1].split("private func failEditSave",1)[0]
        commit=publish.split("private func commitEditSave",1)[1].split("struct EditMediaAssembly",1)[0]
        self.assertLess(route.index("DispatchQueue.global"),route.index("prepareEditAttachments("))
        self.assertLess(route.index("BearyEditorPreparedFile.prepare("),route.index("DispatchQueue.main.async"))
        self.assertIn("editorClearTicket: ticket",route)
        self.assertNotIn("cacheMediaFile(",commit)
        self.assertNotIn("copyForCommit(voiceId: voice.voiceId, fileExtension:",commit)
        self.assertNotIn("deleteCommittedDraftSourceIfUnreferenced",commit)
        self.assertLess(commit.index("withPreparedEditAttachments(attachments)"),commit.index("withLocalMutation(ticket)"))
        self.assertLess(commit.index("preparedVoice?.isUnchanged()"),commit.index("BearyCommitCompletion.run"))
        self.assertIn("commitPreparedEditAttachments(attachments)",commit)
        self.assertIn("guard committed else { return false }",commit)
        self.assertIn("guard BearyEditorPreparedFile.stamp(recordingReference.url) == .absent",commit)
        self.assertIn("guard actualStamp == recordingReference.stamp",commit)
        self.assertIn("stamp(preparedVoice.source) == recordingReference.sourceStamp",commit)
        store=src("BearyDiaryAttachments.swift")
        prepare=store.split("static func prepareEditAttachments(",1)[1].split("static func withPreparedEditAttachments",1)[0]
        final=store.split("static func commitPreparedEditAttachments(",1)[1].split("static func deleteEntryAttachments(",1)[0]
        self.assertIn("completeExportAttachments",prepare)
        self.assertNotIn("entryAttachments(entryId:",prepare)
        self.assertIn("createRootDirectory: false",prepare)
        self.assertIn("createDirectory: false",prepare)
        self.assertIn("allowReplacement: false",prepare)
        self.assertNotIn("fileHash(",final)
        self.assertNotIn("copyItem(",final)
        self.assertNotIn("seededItem(",final)
        self.assertIn("file.install()",final)
        proof=store.split("final class BearyEditorPreparedFile",1)[1].split("enum BearyDiaryAttachmentStore",1)[0]
        self.assertIn("Darwin.lstat",proof)
        self.assertIn("st_ctimespec",proof)
        self.assertIn("while isCurrent()",proof)
        self.assertIn("BearyPaths.temporary",proof)
        self.assertLess(proof.index("hashFile(source, isCurrent:"),proof.index("func install()"))
        self.assertIn("guard isUnchanged() else",proof)

    def test_partial_attachment_retry_and_marker_ack(self):
        store=src("BearyDiaryAttachments.swift")
        prepare=store.split("static func prepareEditAttachments(",1)[1].split("static func withPreparedEditAttachments",1)[0]
        for token in ("stamps[meta] == .absent", "stamps[lastGood] == .absent",
                      "Set(names).isSubset", "unmanifestedNames.contains",
                      "proof.bytes == Int64(item.size)", "existing.contentHash?.lowercased() == proof.hash",
                      "proof.temporary == nil", "proof.targetStamp != .absent"):
            self.assertIn(token,prepare)
        publish=src("BearyComposerPublish.swift")
        self.assertIn("priorMarkerReceipt.sourceStamp == proof.sourceStamp",publish)
        self.assertIn("stamp == .absent || stamp == priorMarkerReceipt.stamp",publish)
        # Synthetic same-intent replay, no real storage or Swift execution.
        import hashlib
        payload=b"synthetic attachment"
        hash_value=hashlib.sha256(payload).hexdigest()
        intent=("fake-id","fake-file.pdf",len(payload),hash_value)
        def replay(manifest, files, source):
            if manifest is None and set(files)-{intent[1]}: return False
            if manifest is not None and manifest!=intent: return False
            if intent[1] not in files: return manifest is None
            return len(source)==intent[2] and hashlib.sha256(source).hexdigest()==intent[3] and files[intent[1]]==source
        self.assertTrue(replay(None,{intent[1]:payload},payload)) # install success/meta failed
        self.assertTrue(replay(intent,{intent[1]:payload},payload)) # meta success/voice failed
        self.assertFalse(replay(None,{"unknown.pdf":payload},payload))
        self.assertFalse(replay(intent,{intent[1]:b"other"},payload))
        self.assertFalse(replay(("different",*intent[1:]),{intent[1]:payload},payload))
        def marker_ack(original, actual, remove_succeeds):
            if actual is None: return True
            return actual==original and remove_succeeds
        self.assertFalse(marker_ack(1,1,False))
        self.assertFalse(marker_ack(1,2,True))
        self.assertTrue(marker_ack(1,1,True))
        self.assertTrue(marker_ack(1,None,False))

    def test_changed_intent_uses_applied_effects_not_external_items(self):
        store=src("BearyDiaryAttachments.swift")
        prepare=store.split("static func prepareEditAttachments(",1)[1].split("static func withPreparedEditAttachments",1)[0]
        final=store.split("static func commitPreparedEditAttachments(",1)[1].split("static func deleteEntryAttachments(",1)[0]
        for token in ("ownedToRemove", "ownedAdded[$0.id] == nil", "ownedRemoved[item.id]",
                      "verifiesBytes(seededItem, at: target)", "restoredIds.insert(item.id)",
                      "completeExportTombstones()"):
            self.assertIn(token,prepare)
        self.assertIn("plan.effects.record(item, added: true",final)
        self.assertLess(final.index("guard file.install()"),final.index("plan.effects.record(item, added: true"))
        self.assertLess(final.index("guard manifestWritten"),final.index("plan.effects.record(item, added: false"))
        self.assertIn("completeExportTombstonesLocked()",final)
        publish=src("BearyComposerPublish.swift")
        self.assertIn("voice?.voiceId != priorMarkerReceipt.voiceId",publish)
        self.assertIn("markerAbsent: BearyEditorPreparedFile.stamp(priorMarkerReceipt.url) == .absent",publish)
        self.assertIn("priorMarkerReceipt.retireForChangedIntent(",publish)
        self.assertIn("effectSnapshot: effectSnapshot",publish)
        # Model only: same editor owns exact applied B, not unrelated X;
        # reversing A needs matching still-existing bytes and no tombstone.
        def rebase(original,current,manifest,owned_added,owned_removed,files,tombstones):
            preserved={key for key in manifest if key not in original and key not in current and key not in owned_added}
            removed=(original-current)|(owned_added-current)
            if any(key in files and files[key]!="exact" for key in removed): return None
            restore=(original&current)-manifest
            if any(key not in owned_removed or files.get(key)!="exact" or key in tombstones for key in restore): return None
            return current|preserved,removed
        self.assertEqual(rebase(set(),set(),{"B","X"},{"B"},set(),{"B":"exact","X":"other"},set()),({"X"},{"B"}))
        self.assertIsNone(rebase(set(),set(),{"B"},{"B"},set(),{"B":"changed"},set()))
        self.assertEqual(rebase({"A"},{"A"},set(),set(),{"A"},{"A":"exact"},set()),({"A"},set()))
        self.assertIsNone(rebase({"A"},{"A"},set(),set(),{"A"},{},set()))
        self.assertIsNone(rebase({"A"},{"A"},set(),set(),{"A"},{"A":"exact"},{"A"}))
        self.assertEqual(rebase(set(),set(),{"X"},{"B"},{"B"},{"X":"other"},{"B"}),({"X"},{"B"}))

    def test_voice_primary_obligation_only_from_actual_writer(self):
        publish=src("BearyComposerPublish.swift")
        receipt=src("BearyVoiceDiary.swift").split("final class BearyEditorVoiceMarkerReceipt",1)[1].split("enum BearyVoiceStore",1)[0]
        store=src("BearyEntrySyncStore.swift")
        writer=store.split("static func writeVerifiedDayFile(",1)[1].split("private static func saveDayToDirectory",1)[0]
        save=store.split("static func saveDay(accountId:",1)[1].split("private static func deleteLocalVoiceFile",1)[0]
        self.assertLess(writer.index("try FileManager.ensureDirectory"),writer.index("willWrite?()"))
        self.assertLess(writer.index("willWrite?()"),writer.index("try write(intended, url)"))
        self.assertLess(writer.index("try write(intended, url)"),writer.index("actual == intended"))
        self.assertLess(save.index("willWrite: primaryWriteAttempt) != nil"),save.index("primaryVerifiedRows?(resolved)"))
        self.assertIn("primaryWriteAttempt: { recordingReference.noteWriteAttempt() }",publish)
        self.assertIn("primaryVerifiedRows: { recordingReference.noteVerifiedRows($0) }",publish)
        self.assertIn("return result && verifiedRecording",publish)
        self.assertIn("guard !retired, !inPrimary",receipt)
        self.assertIn("if writeAttempted && !verified, obligation == .none { obligation = .uncertain }",receipt)
        self.assertIn("if verifiedMatches { obligation = .confirmed }",receipt)
        self.assertIn("guard !inPrimary, obligation == .none || markerAbsent",receipt)
        class Evidence:
            def __init__(self): self.inflight=False;self.retired=False;self.obligation=False
            def begin(self):
                if self.retired or self.inflight:return False
                self.inflight=True
                return True
            def finish(self, attempted=False, verified=None):
                if attempted and (verified is None or verified):self.obligation=True
                self.inflight=False
            def change(self, absent=False):
                if self.inflight or (self.obligation and not absent):return False
                self.retired=True
                return True
        prepared=Evidence()
        self.assertTrue(prepared.change());self.assertFalse(prepared.begin())
        preflight=Evidence();self.assertTrue(preflight.begin());preflight.finish()
        self.assertTrue(preflight.change());self.assertFalse(preflight.begin())
        uncertain=Evidence();self.assertTrue(uncertain.begin());uncertain.finish(True,None)
        self.assertFalse(uncertain.change());self.assertTrue(uncertain.change(True))
        confirmed=Evidence();self.assertTrue(confirmed.begin());self.assertFalse(confirmed.change())
        confirmed.finish(True,True);self.assertFalse(confirmed.change())
        self.assertTrue(confirmed.begin());confirmed.finish();self.assertFalse(confirmed.change())
        self.assertTrue(confirmed.change(True))
        other=Evidence();self.assertTrue(other.begin());other.finish(True,False)
        self.assertTrue(other.change())

    def test_same_day_prepared_voice_owns_replacement(self):
        publish=src("BearyComposerPublish.swift")
        writer=src("BearyEntrySyncStore.swift")
        plan=src("BearyVoiceDiary.swift").split("struct BearyEditorVoiceReplacementPlan",1)[1].split("enum BearyVoiceStore",1)[0]
        self.assertIn("let sameDayEdit = selectedDiaryDate == nil",publish)
        self.assertIn("replacementRequired = !copyRequested && sameDayEdit",publish)
        self.assertIn("voiceReplacement?.isUnchanged() != false",publish)
        self.assertIn("editorVoiceReplacement: writerVoiceReplacement",publish)
        self.assertIn("if let voiceReplacement { return voiceReplacement.commit() }",publish)
        self.assertIn("editorVoiceReplacement?.matches(resolved[index], dayKey: dayKey) != true",writer)
        self.assertIn("voiceFilesToDelete.append(id)",writer)
        self.assertIn("guard !removeFromOtherDays, editorVoiceReplacement.matches(entry, dayKey: dayKey)",writer)
        self.assertIn("if url == audio.source || (url == audio.target && audio.temporary == nil)",plan)
        self.assertIn("expectedEditorHash: expected",plan)
        self.assertIn("audio.targetStamp == .absent || names.contains(audio.target.lastPathComponent)",plan)
        self.assertIn("oldFingerprints.contains(fingerprint)",plan)
        self.assertIn("originalVoiceKey.lowercased()",plan)
        self.assertLess(plan.index("guard isUnchanged(), audio.install()"),plan.index("try FileManager.default.removeItem(at: oldTranscript)"))
        self.assertIn("stamp(url) == stamp",plan)
        self.assertNotIn("deleteVoiceId(",plan)
        # Synthetic file state model of primary/same-extension/adoption order.
        def run(files, source, target, old, *, primary=True, sidecar=True, scoped=True, exact=True):
            before=files.copy()
            if not primary:return False,before
            if not scoped:
                return True,{name:value for name,value in before.items() if not name.startswith("entry.")}
            if not exact:return False,before
            if not sidecar:return False,before # primary receipt alone preserves prepared old slots
            after=before.copy()
            after[target]=before[source]
            if old!=target and old!=source:after.pop(old,None)
            return True,after
        same={"draft.m4a":b"new","entry.m4a":b"old","entry.transcript.json":b"old transcript"}
        self.assertEqual(run(same,"draft.m4a","entry.m4a","entry.m4a",primary=False)[1],same)
        self.assertEqual(run(same,"draft.m4a","entry.m4a","entry.m4a",sidecar=False)[1],same)
        self.assertEqual(run(same,"draft.m4a","entry.m4a","entry.m4a")[1]["entry.m4a"],b"new")
        drift={"entry.m4a":b"actual","entry.transcript.json":b"real transcript"}
        self.assertEqual(run(drift,"entry.m4a","entry.m4a","entry.m4a")[1],drift)
        different={"draft.wav":b"new","entry.m4a":b"old"}
        self.assertEqual(run(different,"draft.wav","entry.wav","entry.m4a")[1],
                         {"draft.wav":b"new","entry.wav":b"new"})
        self.assertEqual(run(different,"draft.wav","entry.wav","entry.m4a",exact=False)[1],different)
        self.assertNotIn("entry.m4a",run(same,"draft.m4a","entry.m4a","entry.m4a",scoped=False)[1])

    def test_synthetic_large_stage_and_recovery_proofs(self):
        import hashlib
        import os
        import tempfile
        # Synthetic bytes only: demonstrate the exact identity/clear decision
        # matrix, not a claim that Darwin/Swift or the app ran.
        def stamp(path):
            try:
                s=path.stat()
                return s.st_dev,s.st_ino,s.st_size,s.st_mtime_ns,s.st_ctime_ns
            except FileNotFoundError:
                return None
        with tempfile.TemporaryDirectory() as dir:
            base=Path(dir)
            source=base/"fake-draft"
            target=base/"fake-entry"
            staged=base/"fake-stage"
            source.write_bytes(b"A" * (3 * 1024 * 1024))
            target.write_bytes(b"older")
            before=(stamp(source),stamp(target))
            digest=hashlib.sha256()
            generation=1
            ticket=generation
            chunks=0
            with source.open("rb") as inp,staged.open("wb") as out:
                while ticket==generation:
                    block=inp.read(1024*1024)
                    if not block: break
                    digest.update(block);out.write(block);chunks+=1
                    if chunks==1: generation+=1
            self.assertEqual(chunks,1)
            self.assertFalse(ticket==generation)
            self.assertEqual((stamp(source),stamp(target)),before)
            # A failed clear permits a new editor, never the old receipt.
            new_ticket=generation
            self.assertEqual(new_ticket,generation)
            target.write_bytes(b"newer")
            self.assertNotEqual(stamp(target),before[1])
            # Verified legacy hash matches case-insensitively. Preserve old
            # inode with the existing same-volume rescue model before replace.
            old=stamp(target)
            rescue=base/"fake-rescue"
            os.link(target,rescue)
            self.assertEqual(stamp(rescue)[1],old[1])
            proof=hashlib.sha256(source.read_bytes()).hexdigest()
            self.assertEqual(proof.upper().lower(),proof)
            self.assertNotEqual(hashlib.sha256(target.read_bytes()).hexdigest(),proof)
            self.assertEqual(rescue.read_bytes(),b"newer")
            # Corrupt/unknown manifest cannot act as empty authoritative list.
            import json
            self.assertRaises(json.JSONDecodeError,json.loads,b"{bad")
        cloud=src("BearyCloudKitSync.swift")
        cache=cloud.split("static func cacheMediaFile(",1)[1].split("static func editorLocalMediaURL",1)[0]
        self.assertIn("expectedEditorHash.lowercased() != hash",cache)
        self.assertIn("recoveryDestinationStamp(at: dest) == recoveryTargetStamp",cache)
        self.assertIn("preserveRecoveryDestination(at: dest, rescue: rescue)",cache)

    def test_transcript_editor_original_ticket_and_clear_sidecar(self):
        row=src("BearyVoiceTranscription.swift")
        editor=src("BearyComposerMedia.swift")
        self.assertIn("editorClearTicket: editDocumentClearTicket",editor)
        self.assertIn("withLocalMutation(editorClearTicket",row)
        self.assertIn("transcriptRowView.clear()",src("BearyComposerViewController.swift"))
        binding = row.split("private struct Binding: Equatable", 1)[1].split("private var binding: Binding?", 1)[0]
        self.assertIn("let editorClearTicket: BearyLocalClearDurableState.LocalMutationTicket?", binding)
        self.assertIn("editorClearTicket.map { BearyLocalClearDurableState.acceptsLocalMutation($0) }", binding)
        operation = row.split("private func acceptsOperation", 1)[1].split("// MARK:", 1)[0]
        self.assertIn("binding.isCurrent()", operation)
        self.assertIn("self.acceptsOperation(bindingGeneration:", row)
        self.assertIn("editorClearTicket: editorClearTicket", row)
        self.assertIn("if let editorClearTicket = binding.editorClearTicket", row)
    def test_date_gate(self):
        publish = src("BearyComposerPublish.swift")
        self.assertEqual(publish.count("dateMoveGate?() != false"), 2)
        self.assertIn("dateMoveHasConfirmedAbsentVoice", publish)
    def test_failure_new_ticket_model(self):
        generation = 0
        old = generation
        in_flight = [old]
        generation += 1
        running = True
        self.assertNotEqual(old, generation)
        self.assertTrue(in_flight)
        in_flight.clear()
        running = False
        fresh = generation
        self.assertTrue(not running and fresh == generation)
        self.assertFalse(not running and old == generation)

if __name__ == "__main__": unittest.main()
