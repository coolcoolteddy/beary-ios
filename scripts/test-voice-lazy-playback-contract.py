#!/usr/bin/env python3
"""Synthetic source/identity tests; no real diary, sound playback or network."""
from pathlib import Path
import os
import tempfile
import unittest
import wave

ROOT = Path(__file__).resolve().parents[1] / "ios/App/App"
SRC = (ROOT / "BearyVoiceDiary.swift").read_text()

def identity(path):
    st = path.stat()
    return st.st_dev, st.st_ino, st.st_size, st.st_mtime_ns, st.st_ctime_ns

class LazyModel:
    def __init__(self):
        self.decoded = self.prepared = 0
        self.bound = None
        self.playing = False
        self.position = 0
        self.player = False
    def configure(self, ticket):
        self.bound = ticket
        self.player = self.playing = False
        self.position = 0
    def tap(self, current):
        if self.bound != current:
            self.playing = False
            return False
        if self.playing:
            self.playing = False
            return True
        if not self.player:
            self.decoded += 1
            self.prepared += 1
            self.player = True
        self.playing = True
        return True

class Tests(unittest.TestCase):
    def test_no_eager_player_and_single_lazy_prepare(self):
        m = LazyModel()
        m.configure("synthetic-A")
        m.configure("synthetic-B")
        self.assertEqual((m.decoded, m.prepared), (0, 0))
        self.assertFalse(m.tap("synthetic-A"))
        self.assertTrue(m.tap("synthetic-B"))
        m.position = 3
        self.assertTrue(m.tap("synthetic-B"))
        self.assertTrue(m.tap("synthetic-B"))
        self.assertEqual((m.decoded, m.prepared, m.position), (1, 1, 3))
        m.configure("synthetic-C")
        self.assertFalse(m.tap("synthetic-B"))
        self.assertEqual(m.position, 0)

    def test_silent_fixture_same_size_replacement_changes_identity(self):
        with tempfile.TemporaryDirectory() as d:
            a, b = Path(d) / "a.wav", Path(d) / "b.wav"
            for path, byte in ((a, b"\0"), (b, b"\1")):
                with wave.open(str(path), "wb") as out:
                    out.setnchannels(1); out.setsampwidth(1); out.setframerate(8000)
                    out.writeframes(byte * 8000)
            with wave.open(str(a)) as w:
                self.assertEqual(w.getnframes() / w.getframerate(), 1)
            old = identity(a)
            os.replace(b, a)
            self.assertEqual(old[2], identity(a)[2])
            self.assertNotEqual(old, identity(a))

    def test_actual_metadata_and_access_guards(self):
        metadata = SRC.split("static func playbackMetadata(of", 1)[1].split("/// 引用 sidecar", 1)[0]
        self.assertNotIn("AVAudioPlayer(contentsOf", metadata)
        self.assertIn("AVAudioFile(forReading", metadata)
        self.assertIn("cached.identity == before", metadata)
        self.assertIn("VideoFileFingerprint.read(url) == before", metadata)
        view = SRC.split("final class BearyVoicePlayerView", 1)[1]
        config = view.split("func configure(fileURL:", 1)[1].split("/// 停播并回到开头", 1)[0]
        self.assertNotIn("AVAudioPlayer(contentsOf", config)
        self.assertNotIn("prepareToPlay()", config)
        tap = view.split("private func attemptPlayback()", 1)[1].split("private func setPlaying", 1)[0]
        self.assertIn("AVAudioPlayer(contentsOf: source.url)", tap)
        self.assertIn("(!needsPreparation || selectedPlayer.prepareToPlay())", tap)
        self.assertIn("source.current(), mayAccessSource?() != false", tap)
        self.assertIn("self.player === player", view)
        self.assertIn("observePlaybackScope()", tap)
        self.assertIn("restoreAmbientSession()", tap)
        self.assertIn("stopObservingPlaybackScope()", view)
        self.assertIn("requestPlaybackMetadata(of: fileURL)", config)
        self.assertIn('?? "--:--"', config)
        self.assertNotIn("playbackMetadata(of:", config)
        self.assertIn("guard let owner = PlaybackSource.confirmedOwner(verifyGuestCredential: false)", config)
        detail = (ROOT / "BearyDetailViewControllerMedia.swift").read_text()
        self.assertNotIn("onDurationResolved", detail)
        self.assertIn("BearyVoiceStore.duration(of: url)", detail)
        self.assertNotIn("transcriptRowView.configure", view)
        self.assertIn("hasUnresolvedLocalClear", view)
        self.assertIn("hasUnresolvedLocalClear", detail)
        self.assertIn("pendingPlayback == operation", tap)
        self.assertIn("strictReceiptEntries", view)
        self.assertIn("strictPeopleBlockedIds", view)
        self.assertIn("strictPeopleTrashIds", view)
        self.assertIn("BearyDiaryAttachmentStore.fileHash(at: url) == hash", view)
        self.assertIn("ownerAccountId: accountId", (ROOT / "BearyComposerMedia.swift").read_text())

if __name__ == "__main__":
    unittest.main()
