#!/usr/bin/env python3
"""Synthetic directory-name cases and read-only wiring; no actual recording."""
from pathlib import Path
import unittest
import re

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
SOURCE = (APP / "BearyVoiceDiary.swift").read_text(encoding="utf8")
WORKER = (APP / "BearyRecordingRecovery.swift").read_text(encoding="utf8")
RECOVER = WORKER.split("func recoverReferences(before", 1)[1]
SUFFIX = ".recording.json"


def candidate_ids(names):
    return [name[:-len(SUFFIX)] for name in names
            if name.endswith(SUFFIX) and re.fullmatch(
                r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", name[:-len(SUFFIX)])]


class EmptyVoiceRecoveryContract(unittest.TestCase):
    def test_admission_before_archive_and_draft_reads(self):
        guard = RECOVER.index("guard !voiceIds.isEmpty else { return }")
        self.assertLess(RECOVER.index("names.compactMap"), guard)
        self.assertLess(guard, RECOVER.index("readDrafts()"))
        self.assertLess(guard, RECOVER.index("readEntries(Set(voiceIds))"))
        self.assertLess(guard, RECOVER.index("for voiceId in voiceIds"))
        self.assertEqual(RECOVER.count("contentsOfDirectory"), 1)

    def test_no_processable_sidecars(self):
        for names in ([], ["present.m4a", "present.mp3", "unrelated.json"],
                      [".recording.json", "unfinished.recording.json.tmp"]):
            self.assertEqual(candidate_ids(names), [])

    def test_same_order_and_nonempty_stems(self):
        a = "00000000-0000-0000-0000-000000000001"
        b = "00000000-0000-0000-0000-000000000002"
        names = [a + ".m4a", b + SUFFIX, SUFFIX, a + SUFFIX, "invalid" + SUFFIX, a + SUFFIX + ".tmp"]
        self.assertEqual(candidate_ids(names), [b, a])
        self.assertIn("name.hasSuffix(suffix)", RECOVER)
        self.assertIn("String(name.dropLast(suffix.count))", RECOVER)
        self.assertIn("return UUID(uuidString: voiceId) == nil ? nil : voiceId", RECOVER)

    def test_actual_launch_and_fail_closed_receipts(self):
        self.assertIn("worker.recoverReferences(before: launch)", SOURCE)
        self.assertIn("worker.recoverLegacy()", SOURCE)
        self.assertIn("strictDeletionSettlementDrafts(forAccount: -1, requireOwnedFile: true)", WORKER)
        self.assertIn("completeExportEntries(accountId: -1)", WORKER)
        self.assertLess(RECOVER.index("try? checkpoints()"), RECOVER.index("guard saveReference("))
        self.assertIn("guard drafts.count + hits.count == 1", RECOVER)
        self.assertIn("case .entry, .onboarding: return", RECOVER)
        self.assertIn("deviceOnly: true", WORKER)
        self.assertNotIn("deleteVoiceId", RECOVER)
        self.assertNotIn("removeItem(at: audio)", RECOVER)
        self.assertLess(RECOVER.index("Self.confirmed(draft, in: after)"), RECOVER.index("receipt.install(nil, at: url)"))

    def test_live_owner_and_fenced_commits(self):
        scene = (APP / "SceneDelegate.swift").read_text(encoding="utf8")
        startup = (APP / "BearyChromeLaunchVeil.swift").read_text(encoding="utf8")
        self.assertIn("BearyVoiceRecovery.resumeForLocalOwner()", startup)
        self.assertEqual(scene.count("BearyVoiceRecovery.resumeForLocalOwner()"), 2)
        self.assertIn("worker.owner = owner", SOURCE)
        self.assertIn("BearyRecordingRecovery.Marker.reserve(", SOURCE)
        self.assertIn("BearyRecordingRecovery.Marker.importAudio(", SOURCE)
        self.assertIn("begin(voiceId: id, createdAtMs: Date.nowMs", WORKER)
        self.assertIn("let launch = Date.nowMs", SOURCE)
        self.assertNotIn("captureLocalMutation()", SOURCE.split("static func resumeForLocalOwner()", 1)[1])
        self.assertIn("session.identityResolved", SOURCE)
        self.assertIn("origin.authorized(by: owner, version: marker.version)", RECOVER)
        self.assertNotIn("origin.accountId == -1", RECOVER)
        self.assertLess(RECOVER.index("duration(audio)"), RECOVER.index("let fresh = readEntries"))
        self.assertLess(RECOVER.index("fresh.map(EntryVersion.init) == versions"),
                        RECOVER.index("withLocalMutation(ticket)"))
        fence = (APP / "BearyEntrySyncStore.swift").read_text(encoding="utf8")
        commit = fence.split("func installVoiceRecovery(", 1)[1].split("// Same lock", 1)[0]
        for token in ("lock.withLock", "writers == 0", "generation == claim.publication",
                      "ownerGeneration == claim.owner", "retirement == claim.retirement"):
            self.assertLess(commit.index(token), commit.index("Darwin.rename"))
        self.assertIn("receipt.install(staged, at: url, pending:", WORKER)
        self.assertIn("receipt.install(nil, at: url)", RECOVER)

    def test_reset_and_initial_open_bind_the_real_editor_not_the_shared_bucket(self):
        controller = (APP / "BearyComposerViewController.swift").read_text(encoding="utf8")
        draft = (APP / "BearyComposerDraft.swift").read_text(encoding="utf8")
        media = (APP / "BearyComposerMedia.swift").read_text(encoding="utf8")
        opened = controller.split("composerOriginAccountId = currentAccountIdForPublish()", 1)[1]
        self.assertLess(opened.index("voiceDocument = .init(draftDocumentIdentity"), opened.index("setupEditContent()"))
        self.assertIn("replaceDraftDocument(with: nil, accountId: nil", draft.split("func resetEditorToBlank", 1)[1])
        self.assertIn("replaceDraftDocument(with: draft, accountId: currentAccountIdForPublish())", draft)
        replacing = draft.split("private func replaceDraftDocument(", 1)[1]
        order = ["beginDraftDocumentReplacement()", "let replacementOwner = BearyBookmarkStore.currentOwner()",
                 "metadataFreshDocumentOwner = draft == nil ? replacementOwner : nil",
                 "voiceDocument = .init(draftDocumentIdentity, session: replacementOwner, ticket: editDocumentClearTicket)",
                 "composerOriginAccountId = accountId"]
        offsets = [replacing.index(s) for s in order]
        self.assertEqual(offsets, sorted(offsets))
        capture = media.split("private func captureVoice(", 1)[1].split("func startVoiceRecording(", 1)[0]
        self.assertIn("accountId: composerOriginAccountId, fresh: metadataFreshDocumentOwner", capture)
        self.assertNotIn("BearyDraftStore.currentAccountId", capture)
        self.assertIn("guard entry == nil, fresh == session", WORKER)
        self.assertIn("Origin.composer(action, accountId: owner.id", WORKER)

    def test_permission_file_picker_and_card_only_consume_the_captured_scope(self):
        media = (APP / "BearyComposerMedia.swift").read_text(encoding="utf8")
        mic = media.split("@objc func didTapVoice()", 1)[1].split("private func acceptsVoiceDocument", 1)[0]
        self.assertLess(mic.index("captureVoice(.microphone)"), mic.index("sheet.onStart"))
        self.assertEqual(mic.count("startVoiceRecording(capture)"), 2)
        self.assertIn("BearyVoiceRecorder(clearTicket: capture.document.ticket)", media)
        self.assertIn("recorder.acceptsCapture =", media)
        cancel = SOURCE.split("// Cancel retires the permission", 1)[1].split("private func stopObservingClear", 1)[0]
        self.assertLess(cancel.index("let canDiscard = acceptsCapture?() != false"), cancel.index("activeRecorder.stop()"))
        self.assertLess(cancel.index("if canDiscard, let voiceId"), cancel.index("BearyVoiceStore.deleteVoiceId"))
        draft = (APP / "BearyComposerDraft.swift").read_text(encoding="utf8")
        replacing = draft.split("private func beginDraftDocumentReplacement()", 1)[1]
        self.assertLess(replacing.index("draftDocumentIdentity.replace()"), replacing.index("cancelVoiceRecording()"))
        permission = SOURCE.split("private func beginRecording(generation:", 1)[1]
        self.assertLess(permission.index("acceptsCapture?()"), permission.index("beginRecordingAdmitted("))
        self.assertIn("let item = pendingVoiceItem, let capture, acceptsVoiceDocument(capture.document)", media)
        picker = media.split("@objc func didTapAddFile()", 1)[1]
        self.assertLess(picker.index("captureVoice(.imported)"), picker.index("present(picker,"))
        callback = media.split("func documentPicker(_ controller:", 1)[1].split("func documentPickerWasCancelled", 1)[0]
        self.assertIn("let capture = takeVoiceImport(controller)", callback)
        self.assertIn("voiceImport?.picker == ObjectIdentifier(controller)", callback)
        self.assertIn("handleImportedVoiceFile(url: url, capture: capture)", callback)
        imported = media.split("func handleImportedVoiceFile(", 1)[1].split("func createVoiceItem(", 1)[0]
        self.assertIn("let accountId = capture.origin.accountId", imported)
        self.assertGreaterEqual(imported.count("acceptsVoiceDocument(capture.document)"), 2)
        for method in (callback, imported):
            self.assertNotIn("captureVoice(", method)
            self.assertNotIn("BearyVoiceRecovery.localOwner()", method)

    def test_unknown_session_can_capture_but_cannot_claim(self):
        chrome = (APP / "BearyChromeEntry.swift").read_text(encoding="utf8")
        pending = chrome.split("func resumePendingComposerAfterMe()", 1)[1].split("SessionManager.shared.authUnknown", 1)[1]
        self.assertIn("presentComposer(captureAction: captureAction, todayOrigin: todayOrigin)",
                      pending[:400].split("} else", 1)[0])
        self.assertIn("identityResolved: session.identityResolved, authUnknown: session.authUnknown", SOURCE)
        self.assertIn("expired: session.cloudSessionExpired", SOURCE)
        self.assertIn("guard identityResolved, !authUnknown, !expired", WORKER)
        action = WORKER.split("func capture(_ action:", 1)[1].split("struct Capture", 1)[0]
        self.assertLess(action.index("acceptsLocalMutation(ticket)"), action.index("unknown.unresolved = true"))
        self.assertIn("return Capture(document: self, origin: unknown)", action)
        self.assertIn("guard unresolved == nil", WORKER)
        self.assertIn("source.localOwner != nil, source.unresolved == nil", WORKER)

    def test_unpublished_proof_is_issued_only_at_capture_and_revoked_before_publication(self):
        store = (APP / "BearyDraftStoreCRUD.swift").read_text(encoding="utf8")
        publish = (APP / "BearyPublishCenter.swift").read_text(encoding="utf8")
        self.assertLess(SOURCE.index("guard recorder.record()"), SOURCE.index("Marker.bindUnpublishedAudio(recordURL)"))
        self.assertLess(WORKER.index("moveItem(at: staged, to: file.url)"), WORKER.index("bindUnpublishedAudio(file.url)"))
        self.assertNotIn("bindUnpublishedAudio(", RECOVER)
        self.assertIn("marker.version == 4, marker.captureId != nil", WORKER)
        self.assertIn("file.st_birthtimespec", WORKER)
        self.assertIn("expected == proof", WORKER)
        self.assertIn("options: .withoutOverwriting", WORKER)
        self.assertIn("BearyDraftStore.commitLocalPublicationIntent(", publish)
        local = store.split("static func commitLocalPublicationIntent(", 2)[2]
        sequence = ["writeLock.lock()", "publicationFingerprint == fingerprint", "Marker.claimPublication(",
                    "all[index].committedReceipt = receipt", "guard save(all)", "return writePrimary()"]
        offsets = [local.index(s) for s in sequence]
        self.assertEqual(offsets, sorted(offsets))
        remote = store.split("static func recordCommittedEntry(", 1)[1]
        self.assertLess(remote.index("Marker.claimPublication("), remote.index("all[index].committedReceipt = receipt"))
        order = ["BearyDraftStore.recordCommittedEntry(", "BearyVoiceStore.copyForCommit(", "BearyDraftStore.delete(",
                 "BearyVoiceStore.deleteCommittedDraftSourceIfUnreferenced("]
        positions = [publish.index(x, publish.index(order[0])) for x in order]
        self.assertEqual(positions, sorted(positions))
        self.assertIn("Marker.copyForCommit(source: source, target: target)", SOURCE)
        adoption = WORKER.split("static func copyForCommit(", 1)[1]
        self.assertLess(adoption.index("withdraw(id,"), adoption.index("copyItem(at: source"))
        self.assertIn("guard canRestore, marker.isUnpublished(audio)", RECOVER)
        self.assertIn("unchanged() && Stamp.read(url) == markerStamp && marker.isUnpublished(audio)", RECOVER)

    def test_draft_adoption_fenced_before_local_commit_and_sync_notification(self):
        crud = (APP / "BearyDraftStoreCRUD.swift").read_text(encoding="utf8")
        store = (APP / "BearyDraftStore.swift").read_text(encoding="utf8")
        save = crud.split("static func save(_ draft: BearyDraft, forAccount", 1)[1].split("return ok", 1)[0]
        steps = ["save(draft, files: .live(accountId))", "writeLock.lock()", "files.load()",
                 "all.filter { $0.draftId == draft.draftId } + [draft]",
                 "saveAll(kept, files: files, affected: affected)", "if ok { files.localSave("]
        self.assertEqual([save.index(x) for x in steps], sorted(save.index(x) for x in steps))
        self.assertNotIn("_ = BearyRecordingRecovery.Marker.withdraw", save)
        install = store.split("static func saveAll(_ drafts: [BearyDraft], files:", 1)[1].split("// MARK:", 1)[0]
        steps = ["writeLock.lock()", "try data.writeAtomically(to: tmp)", "guard files.retire(transitions)",
                 "try FileManager.replaceItemOrMove", "files.committed()"]
        self.assertEqual([install.index(x) for x in steps], sorted(install.index(x) for x in steps))
        self.assertIn("Marker.withdraw($0, in: voiceDirectory, unlink: unlinkProof)", store)
        self.assertIn("Set(rows.compactMap { $0.voice?.voiceId })", store)

    def test_remote_tombstone_and_replacement_fence_the_outgoing_row(self):
        crud = (APP / "BearyDraftStoreCRUD.swift").read_text(encoding="utf8")
        sync = (APP / "BearyDraftSync.swift").read_text(encoding="utf8")
        path = sync.split("for tombstone in tombstones {", 1)[1]
        steps = ["!local.deviceOnly", "deletedIds.append(tombstone.draftId)", "BearyDraftStore.writeLock.lock()",
                 "guard owner.isCurrent()", "BearyDraftStore.applySyncedDrafts(upserts: outcome.upserts, deletedIds: deletedIds,"]
        self.assertEqual([path.index(x) for x in steps], sorted(path.index(x) for x in steps))
        apply = crud.split("static func applySyncedDrafts(", 1)[1].split("static func clear()", 1)[0]
        self.assertEqual(apply.count("files.version() == expectedVersion"), 2)
        steps = ["files: .live(accountId)", "writeLock.lock()", "let all = files.load()",
                 "let changed = deletedSet.union(upserts.map(\\.draftId))",
                 "all.filter { changed.contains($0.draftId) } + upserts", "if kept.isEmpty",
                 "files.retire(affected)", "removeItem(at: url)", "saveAll(kept, files: files, affected: affected)"]
        self.assertEqual([apply.index(x) for x in steps], sorted(apply.index(x) for x in steps))

    def test_unlink_failure_requires_exact_local_receipt_and_absence_before_reclaim(self):
        claim = WORKER.split("func isUnpublished(", 1)[1].split("static func unlinkProof", 1)[0]
        self.assertIn("Self.absent(Self.retiredURL(captureId, in: directory))", claim)
        self.assertIn("Darwin.lstat($0, &info) != 0 && errno == ENOENT", WORKER)
        release = WORKER.split("static func withdraw(", 1)[1].split("static func claimPublication", 1)[0]
        steps = ["if unlink(url) || absent(url)", "proof.marker.voiceId.lowercased() == id.lowercased()",
                 "let capture = proof.marker.captureId", "retiredURL(capture", "options: .withoutOverwriting",
                 "localReferenceData(retired)) == receipt", "Stamp.read(url) == stamp"]
        self.assertEqual([release.index(x) for x in steps], sorted(release.index(x) for x in steps))
        self.assertNotIn("removeItem", release)
        self.assertNotIn("hashFile", release)

    def test_backup_bulk_replacement_and_clear_use_original_storage_scope(self):
        backup = (APP / "BearyBackup.swift").read_text(encoding="utf8")
        store = (APP / "BearyDraftStore.swift").read_text(encoding="utf8")
        clear = (APP / "BearySettingsViewControllerDelete.swift").read_text(encoding="utf8")
        # B014 now captures the complete source, then sends the exact merged rows
        # through the same saveAll retirement authority under the original ticket.
        restore = backup.split("func restoreDrafts()", 1)[1].split("\n        restoreDrafts()", 1)[0]
        steps = ["let source = try? DraftRestoreSource.read(accountId: accountId)",
                 "draftsById = source.rows",
                 "BearyLocalClearDurableState.withLocalMutation(draftTicket)",
                 "BearyDraftStore.performAdmittedAsyncMutation(ticket: draftTicket)",
                 "guard isCurrent(), source.isCurrent(), isCurrent()",
                 "restoreDraftFiles(", "let merged = Array(draftsById.values)",
                 "guard isCurrent(), source.isCurrent(), isCurrent(),",
                 "BearyDraftStore.saveAll(merged, forAccount: accountId, restore:",
                 "source.isCurrent()", "index.installRestore(isCurrent: isCurrent)",
                 "DraftRestoreSource.receipt(rows) == expected", "index.finishRestore(commit: true)",
                 "let verified = try? DraftRestoreSource.read(accountId: accountId)",
                 "DraftRestoreSource.receipt(Array(verified.rows.values)) == expected",
                 "guard saved == true", "draftsSaved = true"]
        # The second source check must follow the old media-first step, not be
        # satisfied by the earlier guard (same prefix).
        cursor = 0
        for step in steps:
            cursor = restore.index(step, cursor) + len(step)
        self.assertNotIn("loadAll(forAccount:", restore)
        self.assertIn("return saveAll(drafts, files: .live(accountId))", store)
        self.assertIn("affected ?? files.existingRows().map({ $0 + drafts })", store)
        self.assertIn("decodeArrayForCompleteExport(", store.split("func existingRows()", 1)[1].split("catch", 1)[0])
        self.assertIn("if backup != nil, saveAll(good, files: .live(accountId), affected: good)", store)
        self.assertIn("BearyLocalClearDurableState.drainAdmittedLocalMutations()", clear)
        self.assertIn("BearyDraftStore.clearExplicitLocalBucketDraftFiles()", clear)
        self.assertIn('"beary_voice_-1"', clear)
        self.assertIn('filePrefixes.contains(where: { name.hasPrefix($0) })', clear)
        self.assertIn('directory.lastPathComponent + ".retired-" + capture.uuidString', WORKER)
        self.assertIn("!BearyLocalClearDurableState.hasUnresolved", WORKER)

    def test_trash_snapshots_are_complete_and_revalidated_before_claim(self):
        store = (APP / "BearyEntrySyncStore.swift").read_text(encoding="utf8")
        trash = store.split("static func strictVoiceTrashItems(", 1)[1].split("return rows", 1)[0]
        self.assertLess(trash.index("trashFileLock.lock()"), trash.index("completeExportItems(accountId:"))
        self.assertEqual(trash.count("currentWriteSequence() == expectedSequence"), 2)
        self.assertIn("let snapshot = row.entrySnapshot, snapshot.id == row.id", WORKER)
        self.assertIn("possibleAdoption(fresh + trash", RECOVER)
        self.assertIn("BearyVoiceWaveform.hashFile(adopted", WORKER)
        self.assertIn("entry.voiceKey?.lowercased() == hash", WORKER)
        self.assertLess(RECOVER.index("duration(audio)"), RECOVER.index("let trash = deletedEntries()"))
        self.assertLess(RECOVER.index("trash.map(EntryVersion.init) == deletedVersions"),
                        RECOVER.index("withLocalMutation(ticket)"))

    def test_action_capture_and_outbound_order(self):
        composer = (APP / "BearyComposerMedia.swift").read_text(encoding="utf8")
        self.assertLess(composer.index("recorder.recoveryOrigin = capture.origin"),
                        composer.index("recorder.start(accountId: capture.origin.accountId)"))
        self.assertIn("entry?.isDeviceOnly == true || deviceOnly", WORKER)
        self.assertIn("origin: capture.origin, clearTicket: clearTicket", composer)
        sync = (APP / "BearyDraftSync.swift").read_text(encoding="utf8").split("static func outboundRecords", 1)[1]
        self.assertLess(sync.index("!draft.deviceOnly"), sync.index("materialize(draft, accountId)"))
        self.assertIn("Self.outboundRecords(drafts", sync)


if __name__ == "__main__":
    unittest.main()
