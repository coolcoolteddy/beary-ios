"""Synthetic entry wiring + filesystem/authority model. No microphone, AVFoundation or user files."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
import uuid

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
MEDIA = (APP / "BearyComposerMedia.swift").read_text(encoding="utf8")
VOICE = (APP / "BearyVoiceDiary.swift").read_text(encoding="utf8")


def ordered(source, *steps):
    offset = 0
    for step in steps:
        offset = source.index(step, offset) + len(step)


def stamp(path):
    st = path.lstat()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns


class NewCapturePlayback(unittest.TestCase):
    def test_sheet_record_stop_preview_and_play(self):
        ordered(MEDIA, "func didTapVoice()", "captureVoice(.microphone)", "sheet.onStart",
                "startVoiceRecording(capture)", "sheet.onStop", "stopVoiceRecording()",
                "func startVoiceRecording(", "currentDraftId == nil", "recorder.bindNewDraft(capture)",
                "recorder.onFinish", "self.voiceRecorder === recorder", "self.handleVoiceRecordFinish",
                "recorder.start(accountId: capture.origin.accountId)", "voiceRecorder?.stop()",
                "func handleVoiceRecordFinish(", "voiceRecorder?.draftPlayback",
                "!requiresProof || playback != nil", "createVoiceItem(", "newDraftPlayback: playback",
                "pendingVoiceItem = item", "sheet.showRecorded(playerView: item.playerView",
                "func createVoiceItem(", "if let newDraftPlayback", "playerView.configureNewDraft(")
        ordered(VOICE, "beginRecordingFile(accountId: accountId", "recorder.record()",
                "startedFile = (recordURL", "recorder.stop()", "startedFile.url == recordURL",
                "file.inode == UInt64(startedFile.inode)", "draftPlayback = proof", "queueFinish(.success",
                "func didTapStart()", "onStart?()", "onStop?()", "playButton.addTarget(self, action: #selector(didTapPlay)",
                "func didTapPlay()", "attemptPlayback()", "guard source.current(), mayAccessSource?() != false",
                "return startPlayback(source, proof: nil)", "AVAudioPlayer(contentsOf: source.url)",
                "source.current(), proof?.current() != false, mayAccessSource?() != false", "selectedPlayer.play()")

    def test_no_general_grant(self):
        self.assertEqual(MEDIA.count("newDraftPlayback: playback"), 1)
        self.assertEqual(VOICE.count("DraftPlayback(authority:"), 1)
        ordered(VOICE, "static func confirmedOwner(", "BearyDraftStore.currentAccountId == id ? id : nil",
                "session.isConfirmedLocalGuest", "if let draft {", "return savedEntry == nil",
                "draft.identity == identity && draft.current()", "Self.confirmedOwner(",
                "func configure(fileURL:", "guard let owner = PlaybackSource.confirmedOwner(",
                "savedEntry: savedEntry, draft: nil", "func configureNewDraft(", "proof.url == fileURL",
                "savedEntry: nil, draft: proof", "source.current(verifyGuestCredential: false",
                "self.bindingGeneration == generation", "source.draft == nil || self.mayAccessSource?() == true")
        for check in ("origin.kind == .newDraft", "origin.action == .microphone", "origin.unresolved == nil",
                      "!origin.deviceOnly", "owner > 0", "owner == capture.document.session.accountId",
                      "manager.identityResolved", "!manager.authUnknown", "!manager.cloudSessionExpired",
                      "manager.currentAuthEpoch == auth", "manager.currentSessionGeneration == session",
                      "currentClearEpoch == clear", "== bucketPurge", "== purge", "== revision",
                      "acceptsLocalMutation(capture.document.ticket)", "== capture.document.ownerGeneration",
                      "draft.authority.workerCurrent()", "draft.authority.editorCurrent()", "finalFile.st_nlink == 1"):
            self.assertIn(check, VOICE)
        for check in ("!self.isEditMode", "!BearyAppLockManager.shared.isLocked", "self.voiceSuccessToken == token",
                      "self.acceptsVoiceDocument(capture.document)", "self.pendingVoiceItem?.playerView === playerView",
                      "self.voiceItem?.playerView === playerView", "revokeNewDraftPlayback()", "saved.isFaceLocked"):
            self.assertIn(check, MEDIA)

    def test_handoff_and_revocation(self):
        ordered(MEDIA, "func voiceSheetWillDismiss()", "let item = pendingVoiceItem",
                "acceptsVoiceDocument(capture.document)", "pendingVoiceItem = nil",
                "setVoiceItem(item)", "self.draftDocumentIdentity.matches(documentGeneration)",
                "self.voiceItem === item", "insertArrangedSubview(item.playerView",
                "window === self.viewIfLoaded?.window", "self.pendingVoiceItem?.playerView === playerView",
                "self.voiceItem?.playerView === playerView", "if voiceItem !== item",
                "revokeNewDraftPlayback()", "voiceItem = item")
        ordered(VOICE, "final class BearyVoicePlayerView", "self.attachmentGeneration == attachment",
                "if self.playbackSource?.draft != nil { self.stopPlayback() }",
                "name == UIApplication.willResignActiveNotification", "self.stopPlayback()",
                "UIScene.willDeactivateNotification", "self.stopPlayback()",
                "func revokeNewDraftPlayback()", "if playbackSource?.draft != nil { clear() }",
                "func clear()", "bindingGeneration &+= 1", "playbackSource = nil",
                "func attemptPlayback()", "guard source.current(), mayAccessSource?() != false",
                "!draft.authority.editorCurrent() || self.mayAccessSource?() != true", "self.clear()")

    def test_worker_checks_individually_revoke(self):
        # Interpret only the exact Swift conjunction. Missing, extra, or
        # inverted conditions must fail even if their text appears elsewhere.
        body = VOICE.split("fileprivate func workerCurrent() -> Bool {", 1)[1]
        terms = body.split("return ", 1)[1].split("}", 1)[0].strip().split("&&")
        terms = [term.strip() for term in terms]
        expected = {
            "manager.currentUser?.id == owner": (21, 21),
            "manager.identityResolved": (True, True),
            "!manager.authUnknown": (False, False),
            "!manager.cloudSessionExpired": (False, False),
            "manager.mcpSessionRevision == revision": ("session-A", "session-A"),
            "BearyPeoplePublicationFence.shared.rowOwnerGeneration == capture.document.ownerGeneration": (1, 1),
            "manager.currentAuthEpoch == auth": (2, 2),
            "manager.currentSessionGeneration == session": (3, 3),
            "BearyCloudKitCheckpointStore.currentClearEpoch == clear": (4, 4),
            "BearyEntrySync.shared.purgeGeneration(forAccountId: owner) == purge": (5, 5),
            "BearyEntrySync.shared.purgeGeneration(forAccountId: SessionManager.localAccountId) == bucketPurge": (6, 6),
            "BearyLocalClearDurableState.acceptsLocalMutation(capture.document.ticket)": (True, True),
        }
        self.assertCountEqual(terms, expected.keys())

        def current(changed=None):
            for term in terms:
                live, bound = expected[term]
                if term == changed:
                    live = not live if isinstance(live, bool) else "different"
                if live != bound:
                    return False
            return True

        self.assertTrue(current())
        for term in terms:
            with self.subTest(term=term):
                self.assertFalse(current(term))

    def test_synthetic_identity_and_bytes(self):
        with TemporaryDirectory() as root:
            recording = str(uuid.uuid4()).upper()
            path = Path(root, recording + ".m4a")
            path.write_bytes(b"synthetic")
            start = stamp(path)[:2]
            with path.open("ab") as output:
                output.write(b"-final")
            final = stamp(path)

            def admits(candidate):
                return (candidate == path and candidate.exists() and not candidate.is_symlink()
                        and start == stamp(candidate)[:2] and final == stamp(candidate))

            self.assertTrue(admits(path))
            other = Path(root, str(uuid.uuid4()) + ".m4a")
            other.write_bytes(path.read_bytes())
            self.assertFalse(admits(other))
            path.write_bytes(b"changed")
            self.assertFalse(admits(path))
            other.replace(path)
            self.assertFalse(admits(path))
            path.unlink()
            self.assertFalse(admits(path))


if __name__ == "__main__":
    unittest.main()
