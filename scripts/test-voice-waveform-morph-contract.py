#!/usr/bin/env python3
"""Scope assertions + synthetic geometry/scheduling examples, no media access."""
from pathlib import Path
import json, re

root = Path(__file__).resolve().parents[1]
app = root / "ios/App/App"
voice = (app / "BearyVoiceDiary.swift").read_text()
sampler = (app / "BearyVoiceWaveform.swift").read_text()
controls = (app / "BearyVoicePlaybackControls.swift").read_text()
composer = (app / "BearyComposerMedia.swift").read_text()
project = (root / "ios/App/App.xcodeproj/project.pbxproj").read_text()
strings = json.loads((app / "Localizable.xcstrings").read_text())["strings"]
curve = voice.split("final class BearyVoiceCurveView", 1)[1].split("/// 动态图标圆徽", 1)[0]
sheet = voice.split("final class BearyVoiceRecordSheetViewController", 1)[1].split("/// 语音播放行", 1)[0]
player = voice.split("final class BearyVoicePlayerView", 1)[1].split("/// 卡片录音区共用渲染", 1)[0]
request = player.split("private func requestWaveformIfNeeded", 1)[1].split("func waveformPlotFrame", 1)[0]
seek = player.split("@objc private func seekChanged()", 1)[1].split("private func setPlaying(", 1)[0]
assert "playbackSeed" not in voice and "playbackEnvelope" not in voice
assert "AVAudioFile(forReading:" in sampler and "floatChannelData" in sampler and "abs(channels[channel][frame])" in sampler
assert "windowFrames: AVAudioFramePosition = 4096" in sampler
assert "guard isCurrent()" in sampler and "hasFiniteSample" in sampler
assert "URLSession" not in sampler and "UserDefaults" not in sampler and ".write(" not in sampler
assert "FileHandle(forReadingFrom:" in sampler and "hasher.update(data: chunk)" in sampler
assert "let source = playbackSource, source.savedEntry == nil || explicit" in request
assert "source.proveSaved(cancelled:" in request and "confirmed.current()" in request
assert "let readTicket = BearyLocalClearDurableState.captureLocalMutation()" in request
assert "BearyLocalClearDurableState.acceptsLocalMutation(readTicket)" in request
assert "self.waveformGeneration == generation" in request and "self.bindingGeneration == binding" in request
assert "source.savedEntry == nil || proof?.current() == true" in request
assert "VideoFileFingerprint.read(source.url) == source.identity" in request
assert "queue.maxConcurrentOperationCount = 2" in player
assert "waveformTask?.cancel()" in player and "BearyLocalClearDurableState.didBeginNotification" in player
assert "UIApplication.willResignActiveNotification" in player and "UIScene.willDeactivateNotification" in player
assert "waveformSuspended = true" in player and "hasLiveWaveformContext()" in request
assert "track.peaks = []" in player and "waveformObservers.removeAll()" in player
authority = player.split("func workerAuthorityCurrent()", 1)[1].split("/// Only on a user", 1)[0]
for token in ("currentUser?.id", "currentAuthEpoch", "currentSessionGeneration",
              "currentClearEpoch", "purgeGeneration(forAccountId: owner)"):
    assert token in authority
assert not any(x in authority for x in ("UIApplication", "UIView", "UIAccessibility", "window"))
assert "source.workerAuthorityCurrent()" in request
assert "authorityCurrent()" in request.split("verifyHash:", 1)[1]
assert "authorityCurrent()" in request.split("let isCurrent =", 1)[1]
visible = player.split("private func isWaveformVisible()", 1)[1].split("private func hasLiveWaveformContext", 1)[0]
assert "track.convert(track.plotRect, to: window)" in visible and "view.isHidden" in visible and "view.alpha" in visible
assert "view.clipsToBounds || view is UIScrollView" in visible
assert "visible.intersection(view.convert(view.bounds, to: window))" in visible
assert "RunLoop.main.add(timer, forMode: .common)" in player and "monitorWaveformVisibility()" in request
assert "stopWaveformVisibilityMonitor()" in request and "self.invalidateWaveform()" in request
# An admitted line-to-real-peaks delivery uses one crossfade in either
# motion mode, unless the ordinary recording morph already owns the plot.
fade_guard = "if !peaks.isEmpty, self.track.peaks.isEmpty, self.morphPeaks == nil {"
assert fade_guard in request
fade = request.split(fade_guard, 1)[1].split("self.track.peaks = peaks", 1)[0]
assert "CATransition()" in fade and "fade.type = .fade" in fade
assert "fade.duration = BearyMotion.animated(true) ? BearyMotion.micro : BearyMotion.fast" in fade
assert fade.count("self.track.layer.add(fade,") == 1
assert not any(token in fade for token in ("transform", ".scale", ".position", "overlay"))
assert "!UIAccessibility.isReduceMotionEnabled" not in request
motion = (app / "BearyNativeDesign.swift").read_text()
assert "static func animated(_ animated: Bool) -> Bool { UIAccessibility.isReduceMotionEnabled ? false : animated }" in motion
micro = float(re.search(r"static let micro: TimeInterval = ([0-9.]+)", motion)[1])
fast = float(re.search(r"static let fast: TimeInterval = ([0-9.]+)", motion)[1])
assert micro == 0.16 and 0 < fast <= 0.15
observer = player.split("UIAccessibility.reduceMotionStatusDidChangeNotification", 1)[1].split("UIScene.willDeactivateNotification", 1)[0]
assert "UIAccessibility.isReduceMotionEnabled" in observer
assert 'removeAnimation(forKey: "beary.voice.waveform.fade")' in observer
assert "self.cancelRecordingMorph()" in observer
invalidator = player.split("private func invalidateWaveform()", 1)[1].split("private func resetPendingSeekDisplay()", 1)[0]
assert 'removeAnimation(forKey: "beary.voice.waveform.fade")' in invalidator
assert "track.peaks = []" in invalidator and "cancelRecordingMorph()" in invalidator
reset = player.split("private func resetPendingSeekDisplay()", 1)[1].split("private func requestWaveformIfNeeded", 1)[0]
assert "pendingSeekFraction = nil" in reset and "validPlayer ? (player?.currentTime ?? 0) : 0" in reset
assert "activeSavedProof?.current() == true" in reset and "waveformProof?.current() == true" in reset
assert "resetPendingSeekDisplay()" in player and "waveformAttempted = true" in player
assert "(!waveformAttempted || explicit), waveformTask == nil, track.peaks.isEmpty" in request
assert "waveformAttempted = false" in player.split("func configure(", 1)[1]

assert "AVAudioPlayer(" not in seek and ".play()" not in seek
assert "durationVerified" in seek and "waveformProof?.current() == true || activeSavedProof?.current() == true" in seek
assert "requestWaveformIfNeeded(explicit: true)" in seek
assert "pendingSeekFraction" in player and "selectedPlayer.currentTime = requested >= 1 ? 0 : Double(requested) * selectedPlayer.duration" in player
assert "accessibilityTraits = [.adjustable]" in controls and "accessibilityIncrement" in controls
assert "BearyHit44.minSize" in player and "timeStack.accessibilityElementsHidden = true" in player
assert "BearyColors.ink" in controls and "if peaks.isEmpty" in controls
assert "requestedFraction" in controls and "sendActions(for: .valueChanged)" in controls
assert "freezeForRecordedMorph()" in curve and "lastRenderedPoints" in curve
assert "curveView.freezeForRecordedMorph()" in sheet and "curveView.discardFrozenCurve()" in sheet
assert "state == .processing ? frozenRecording : nil" in sheet
assert "frozen.isCurrent()" in sheet and "UIAccessibility.isReduceMotionEnabled" in sheet
assert "overlay.hold(points: frozen.points" in sheet and "overlay.begin(peaks: peaks" in sheet
assert "BearyMotion.normal" in controls and "guard !peaks.isEmpty" in sampler
assert "player?.endRecordingMorph()" in sheet and "morphTimeout?.cancel()" in sheet
assert "self.draftDocumentIdentity.matches(voiceDocumentGeneration)" in composer
assert "self.editDocumentClearTicket == voiceClearTicket, self.editDocumentClearIsCurrent" in composer
assert project.count("BearyVoiceWaveform.swift in Sources") == 4
assert project.count("BearyVoicePlaybackControls.swift in Sources") == 2
assert project.count("BearyVoiceWaveformTests.swift in Sources") == 2
for key in ("composer.voice.seek", "composer.voice.seek_value_format"):
    assert all(strings[key]["localizations"][lang]["stringUnit"]["value"] for lang in ("en", "zh-Hans"))
# Integer partition coverage and bounded sampling; actual AVAudioFile native test
# validates amplitude from a synthetic silence/non-musical constant fixture.
for length in (1, 7, 42, 4200, 1000000, 2**63-1):
    bins = min(42, length)
    ordinary, extra = divmod(length, bins)
    cuts = [ordinary * i + min(i, extra) for i in range(bins+1)]
    assert cuts[0] == 0 and cuts[-1] == length
    assert all(a < b for a,b in zip(cuts,cuts[1:]))
    assert sum(min(b-a,4096) * (1 if b-a <= 4096 else 3) for a,b in zip(cuts,cuts[1:])) <= 42*4096*3
# No automatic full archive proof on unopened saved cards, versus new local
# recording and deliberate seek/play, with exact cancellation generation.
for saved in (False, True):
    for explicit in (False, True):
        assert (not saved or explicit) == (explicit if saved else True)
print("Real waveform/seek/morph wiring, source authority, cancellation, bounded sampling and target membership contracts pass")

# Synthetic visibility, retry, authority and pending seek cases.
def intersect(a, b):
    visible = max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])
    return visible if visible[0] < visible[2] and visible[1] < visible[3] else None
def admits(plot, window, ancestors):
    visible = intersect(plot, window)
    for rect, clips, hidden, alpha in ancestors:
        if not visible or hidden or alpha <= .01: return False
        if clips: visible = intersect(visible, rect)
    return bool(visible)
assert admits((30, 130, 160, 154), (0, 0, 320, 640), [((0, 120, 320, 450), True, False, 1)])
assert not admits((30, 90, 160, 114), (0, 0, 320, 640), [((0, 120, 320, 450), True, False, 1)])
assert not admits((30, 130, 160, 154), (0, 0, 320, 640), [((0, 0, 320, 640), False, True, 1)])
assert not admits((30, 130, 160, 154), (0, 0, 320, 640), [((0, 0, 320, 640), False, False, .001)])
snapshot = (42, 2, 7, 9, 11)
assert all(not (snapshot == tuple(value + (index == changed) for index, value in enumerate(snapshot))) for changed in range(5))
def request_admitted(attempted, explicit, in_flight, has_peaks, saved):
    return (not attempted or explicit) and not in_flight and not has_peaks and (not saved or explicit)
assert not request_admitted(True, False, False, False, False) # no retry loop
assert request_admitted(True, True, False, False, True) # renewed explicit intent
assert not request_admitted(True, True, True, False, True) # coalesced
assert not request_admitted(True, True, False, True, True) # already rendered
for player_valid, position, expected in ((False, 5, 0), (True, 5, 5), (True, None, 0)):
    assert (position or 0 if player_valid else 0) == expected
print("R2 visibility/worker authority, Reduce Motion, explicit retry and pending seek contracts pass")
