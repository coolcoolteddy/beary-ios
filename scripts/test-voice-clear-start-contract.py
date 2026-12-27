#!/usr/bin/env python3
"""Source and deterministic synthetic lifecycle checks; no real media or deletion."""
from pathlib import Path
import unittest

APP = Path(__file__).resolve().parents[1] / "ios/App/App"
AUTH = (APP / "BearyDraftStore.swift").read_text().split("enum BearyLocalClearDurableState", 1)[1].split("// =====", 1)[0]
CLEAR = (APP / "BearySettingsViewControllerDelete.swift").read_text().split("static func performClearLocalDataShared", 1)[1].split("private static func clearSingleBucketLocalData", 1)[0]
VOICE = (APP / "BearyVoiceDiary.swift").read_text()
REC = VOICE.split("final class BearyVoiceRecorder: NSObject", 1)[1].split("/// 一条线", 1)[0]
PLAYER = VOICE.split("final class BearyVoicePlayerView", 1)[1]

class Contract(unittest.TestCase):
    def test_one_existing_marker_and_synchronous_start_before_worker(self):
        self.assertEqual(AUTH.count('"beary_clear_local_data_inflight"'), 1)
        self.assertEqual(AUTH.count('"bearyLocalClearDidBegin"'), 1)
        self.assertIn("if !Thread.isMainThread", CLEAR)
        self.assertLess(CLEAR.index("if !Thread.isMainThread"), CLEAR.index("guard isCurrentLocalClearIntent"))
        ordered = ("markUnresolved()", "BearyBroadcast.post(name: BearyLocalClearDurableState.didBeginNotification)",
                   "DispatchQueue.global", "drainAdmittedLocalMutations()", "clearSingleBucketLocalData()")
        offsets = [CLEAR.index(x) for x in ordered]
        self.assertEqual(offsets, sorted(offsets))
        self.assertEqual(sum(f.read_text().count('BearyBroadcast.post(name: BearyLocalClearDurableState.didBeginNotification)')
                             for f in APP.glob('*.swift')), 1)

    def test_finite_claim_retires_then_drains_without_lock_over_work(self):
        claim = AUTH.split("static func withLocalMutation<", 1)[1].split("static func drainAdmittedLocalMutations", 1)[0]
        self.assertIn("!localClearRunning, ticket.generation == localMutationGeneration", claim)
        self.assertIn("admittedLocalMutations += 1", claim)
        self.assertLess(claim.index("admittedLocalMutations += 1"), claim.index("localMutationLock.unlock()", claim.index("admittedLocalMutations += 1")))
        self.assertLess(claim.index("localMutationLock.unlock()", claim.index("admittedLocalMutations += 1")), claim.index("defer {"))
        self.assertIn("admittedLocalMutations -= 1", claim)
        self.assertIn("localMutationLock.broadcast()", claim)
        self.assertIn("return work()", claim)
        drain = AUTH.split("static func drainAdmittedLocalMutations", 1)[1].split("static func markUnresolved", 1)[0]
        self.assertIn("while admittedLocalMutations > 0 { localMutationLock.wait() }", drain)
        failed = AUTH.split("static func markFailed", 1)[1]
        self.assertIn("localClearRunning = false", failed)
        self.assertNotIn("removeObject", failed)

    def test_actual_permission_startup_finish_and_cancel_use_original_ticket(self):
        self.assertEqual(REC.count("captureLocalMutation()"), 1)
        self.assertIn("private let localClearTicket", REC)
        start = REC.split("func start(accountId:", 1)[1].split("private func beginRecording(generation:", 1)[0]
        self.assertLess(start.index("acceptsLocalMutation(localClearTicket)"), start.index("didBeginNotification"))
        self.assertLess(start.index("didBeginNotification"), start.index("requestRecordPermission"))
        self.assertIn("object: nil, queue: nil", start)
        self.assertIn("self.recordingGeneration == generation, !self.finished", start)
        self.assertIn("acceptsLocalMutation(self.localClearTicket)", start)
        self.assertIn("self.beginRecording(generation: generation)", start)
        begin = REC.split("private func beginRecording(generation:", 1)[1].split("private func beginRecordingAdmitted", 1)[0]
        self.assertLess(begin.index("withLocalMutation(localClearTicket)"), begin.index("beginRecordingAdmitted(generation: generation)"))
        self.assertEqual(REC.count("beginRecordingAdmitted(generation: generation)"), 1)
        self.assertEqual(REC.count("withLocalMutation(localClearTicket)"), 3)
        stop = REC.split("func stop()", 1)[1].split("private func stopAdmitted", 1)[0]
        self.assertLess(stop.index("withLocalMutation(localClearTicket)"), stop.index("stopAdmitted(generation: generation)"))
        cancel = REC.split("func cancel()", 1)[1].split("private func stopObservingClear", 1)[0]
        self.assertLess(cancel.index("recordingGeneration &+= 1"), cancel.index("activeRecorder.stop()"))
        self.assertLess(cancel.index("withLocalMutation(localClearTicket)"), cancel.index("BearyVoiceStore.deleteVoiceId"))
        finish = REC.split("private func queueFinish", 1)[1].split("private func finishFailed", 1)[0]
        self.assertIn("self.recordingGeneration == generation", finish)
        self.assertLess(finish.index("acceptsLocalMutation(self.localClearTicket)"), finish.index("self.onFinish?"))
        self.assertIn("admitted ? result : .failure(.saveFailed)", finish)
        self.assertEqual(REC.count("onFinish?("), 1)

    def test_clear_retirement_stops_native_recorder_without_deleting_media(self):
        retire = REC.split("private func retireForClear()", 1)[1].split("private func queueFinish", 1)[0]
        self.assertLess(retire.index("recordingGeneration &+= 1"), retire.index("activeRecorder.stop()"))
        self.assertLess(retire.index("recorder = nil"), retire.index("activeRecorder.stop()"))
        self.assertLess(retire.index("stopRecorderObservers()"), retire.index("activeRecorder.stop()"))
        self.assertNotIn("deleteVoiceId", retire)
        self.assertNotIn("removeItem", retire)
        self.assertIn("queueFinish(.failure(.saveFailed)", retire)
        meter = REC.split("fileprivate func meterTick", 1)[1].split("func stop()", 1)[0]
        self.assertLess(meter.index("acceptsLocalMutation(localClearTicket)"), meter.index("recorder.updateMeters()"))
        active = PLAYER.split("private func observePlaybackScope", 1)[1].split("private func stopObservingPlaybackScope", 1)[0]
        self.assertIn("BearyLocalClearDurableState.didBeginNotification", active)
        self.assertIn("name == BearyLocalClearDurableState.didBeginNotification", active)
        self.assertIn("self.stopPlayback()", active)
        self.assertIn("self.playbackSource = nil", active)

    def test_synthetic_permission_stop_and_failed_clear_do_not_refresh_old_intent(self):
        epoch, running, unresolved = 0, False, False
        capture = lambda: None if running else epoch
        accepted = lambda t: t is not None and not running and t == epoch
        old_permission = old_recording = old_queued_finish = capture()
        pending_generation = 1
        epoch += 1
        running = unresolved = True
        pending_generation += 1  # retirement precedes native stop
        self.assertFalse(accepted(old_permission))
        self.assertFalse(accepted(old_recording))
        self.assertFalse(accepted(old_queued_finish) and pending_generation == 1)
        self.assertIsNone(capture())
        running = False  # failed clear keeps durable marker
        fresh = capture()
        self.assertTrue(unresolved)
        self.assertTrue(accepted(fresh))
        self.assertFalse(accepted(old_queued_finish))
        epoch += 1
        self.assertFalse(accepted(fresh))

if __name__ == '__main__':
    unittest.main()
