import XCTest
import AVFoundation
import CoreGraphics

final class BearyVoiceWaveformTests: XCTestCase {
    private func fixture(_ url: URL, amplitude: Float) throws {
        // Synthetic non-musical constant sample and silence only. No user
        // recording, music, network, microphone access or delayed file write.
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
        let frames: AVAudioFrameCount = 4200
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try XCTUnwrap(buffer.floatChannelData)[0]
        for i in 0..<Int(frames) { channel[i] = i < Int(frames / 2) ? 0 : amplitude }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
    }

    func testSamplesFollowActualSilenceAndSignal() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(url, amplitude: 0.75)
        let samples = BearyVoiceWaveform.samplePCM(url)
        XCTAssertEqual(samples.count, BearyVoiceWaveform.binCount)
        XCTAssertTrue(samples.prefix(10).allSatisfy { $0 < 0.01 })
        XCTAssertTrue(samples.suffix(10).allSatisfy { abs($0 - 0.75) < 0.01 })
        let hash = BearyVoiceWaveform.hashFile(url, isCurrent: { true })
        XCTAssertEqual(hash?.count, 64)
    }

    func testSilentRecordingDoesNotInventPeaks() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        try fixture(url, amplitude: 0)
        let samples = BearyVoiceWaveform.samplePCM(url)
        XCTAssertEqual(samples.count, BearyVoiceWaveform.binCount)
        XCTAssertTrue(samples.allSatisfy { $0 == 0 })
    }

    func testMissingOrCancelledReadProducesNoWaveform() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(BearyVoiceWaveform.samplePCM(url).isEmpty)
        XCTAssertNil(BearyVoiceWaveform.hashFile(url, isCurrent: { true }))
        try fixture(url, amplitude: 0.5)
        var checks = 0
        XCTAssertTrue(BearyVoiceWaveform.samplePCM(url) {
            checks += 1
            return checks < 3
        }.isEmpty)
        XCTAssertNil(BearyVoiceWaveform.hashFile(url, isCurrent: { false }))
    }

    func testMorphStartsAtActualCurveAndEndsAtMeasuredBarsWithoutFlattening() throws {
        let points = [CGPoint(x: 0, y: 0.5), CGPoint(x: 0.5, y: 0.2), CGPoint(x: 1, y: 0.5)]
        let sourceFrame = CGRect(x: 10, y: 20, width: 250, height: 60)
        let targetFrame = CGRect(x: 60, y: 30, width: 190, height: 24)
        let peaks = (0..<BearyVoiceWaveform.binCount).map { $0.isMultiple(of: 2) ? CGFloat(0.8) : 0.1 }
        let start = BearyVoiceMorphGeometry.source(normalized: points, in: sourceFrame)
        let end = BearyVoiceMorphGeometry.destination(peaks: peaks, in: targetFrame)
        XCTAssertEqual(start.count, BearyVoiceWaveform.binCount)
        XCTAssertEqual(start.count, end.count)
        XCTAssertEqual(try XCTUnwrap(start.first?.points.first), CGPoint(x: 10, y: 50))
        XCTAssertEqual(try XCTUnwrap(start.last?.points.last), CGPoint(x: 260, y: 50))
        XCTAssertEqual(BearyVoiceMorphGeometry.interpolate(start, end, fraction: 0), start)
        XCTAssertEqual(BearyVoiceMorphGeometry.interpolate(start, end, fraction: 1), end)
        let halfway = BearyVoiceMorphGeometry.interpolate(start, end, fraction: 0.5)
        XCTAssertNotEqual(halfway, start)
        XCTAssertNotEqual(halfway, end)
        XCTAssertTrue(halfway.contains { segment in
            guard let a = segment.points.first, let b = segment.points.last else { return false }
            return abs(a.y - b.y) > 0.1
        })
        XCTAssertTrue(BearyVoiceMorphGeometry.destination(peaks: [], in: targetFrame).isEmpty)
    }
}
