import Foundation
import CoreGraphics
import AVFoundation
import CryptoKit

/// Local-only bounded PCM display sampling. No cache, persistence, network or
/// write admission. Caller supplies the current file/owner proof and cancellation.
enum BearyVoiceWaveform {
    static let binCount = 42
    private static let windowFrames: AVAudioFramePosition = 4096

    static func hashFile(_ url: URL, isCurrent: () -> Bool) -> String? {
        guard url.isFileURL, isCurrent(), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hasher = SHA256()
        do {
            while isCurrent() {
                guard let chunk = try file.read(upToCount: 128 * 1024), !chunk.isEmpty else {
                    guard isCurrent() else { return nil }
                    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
                }
                hasher.update(data: chunk)
            }
        } catch { return nil }
        return nil
    }

    static func samplePCM(_ url: URL, isCurrent: () -> Bool = { true }) -> [CGFloat] {
        guard url.isFileURL, isCurrent(),
              let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false),
              file.length > 0, file.processingFormat.channelCount > 0,
              file.processingFormat.channelCount <= 8,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: AVAudioFrameCount(windowFrames)) else { return [] }
        let length = file.length
        let bins = Int(min(AVAudioFramePosition(binCount), length))
        var peaks = [CGFloat](repeating: 0, count: bins)
        do {
            // Three bounded windows per bin; genuine sampled PCM amplitudes
            // rather than an invented envelope or a full unbounded decode.
            for bin in 0..<bins {
                guard isCurrent() else { return [] }
                let ordinary = length / AVAudioFramePosition(bins)
                let extra = length % AVAudioFramePosition(bins)
                let i = AVAudioFramePosition(bin)
                // Integer partitioning avoids casting an untrusted huge
                // duration from Float64 back to frame-position integer.
                let start = ordinary * i + min(i, extra)
                let end = ordinary * (i + 1) + min(i + 1, extra)
                let span = end - start
                let size = min(span, windowFrames)
                guard size > 0 else { return [] }
                let positions = span <= size ? [start] : [start, start + (span - size) / 2, end - size]
                var hasFiniteSample = false
                for position in positions {
                    guard isCurrent() else { return [] }
                    file.framePosition = position
                    buffer.frameLength = 0
                    try file.read(into: buffer, frameCount: AVAudioFrameCount(size))
                    guard isCurrent(), buffer.frameLength > 0,
                          let channels = buffer.floatChannelData else { return [] }
                    for channel in 0..<Int(file.processingFormat.channelCount) {
                        for frame in 0..<Int(buffer.frameLength) {
                            let sample = abs(channels[channel][frame])
                            if sample.isFinite {
                                hasFiniteSample = true
                                peaks[bin] = max(peaks[bin], CGFloat(min(1, sample)))
                            }
                        }
                    }
                }
                guard hasFiniteSample else { return [] }
            }
        } catch { return [] }
        guard isCurrent() else { return [] }
        return displayedPeaks(peaks)
    }

    /// Align short actual recordings to the presentation grid without
    /// inventing a different amplitude: nearest real sample only.
    static func displayedPeaks(_ peaks: [CGFloat]) -> [CGFloat] {
        guard !peaks.isEmpty else { return [] }
        return (0..<binCount).map { bin in
            let value = peaks[min(peaks.count - 1, bin * peaks.count / binCount)]
            return value.isFinite ? min(1, max(0, value)) : 0
        }
    }
}

/// The first and last shapes share the same segment order. Actual last
/// recording vertices become the corresponding actual sampled PCM bars.
enum BearyVoiceMorphGeometry {
    struct Segment: Equatable {
        let points: [CGPoint]
        let width: CGFloat
    }

    private static let subdivisions = 4

    static func source(normalized points: [CGPoint], in rect: CGRect) -> [Segment] {
        guard points.count > 1, !rect.isEmpty else { return [] }
        let count = points.count - 1
        return (0..<BearyVoiceWaveform.binCount).map { bin in
            let vertices = (0...subdivisions).map { sub -> CGPoint in
                let t = (CGFloat(bin) + CGFloat(sub) / CGFloat(subdivisions)) / CGFloat(BearyVoiceWaveform.binCount)
                let index = t * CGFloat(count)
                let low = min(count - 1, Int(index))
                let weight = index - CGFloat(low)
                let a = points[low], b = points[low + 1]
                return CGPoint(x: rect.minX + (a.x + (b.x - a.x) * weight) * rect.width,
                               y: rect.minY + (a.y + (b.y - a.y) * weight) * rect.height)
            }
            return Segment(points: vertices, width: 2.5)
        }
    }

    static func destination(peaks: [CGFloat], in rect: CGRect) -> [Segment] {
        guard !peaks.isEmpty, !rect.isEmpty else { return [] }
        let peaks = BearyVoiceWaveform.displayedPeaks(peaks)
        let stride = rect.width / CGFloat(peaks.count)
        let width = min(4, stride * 0.62)
        return peaks.enumerated().map { bin, sample in
            let height = max(2, sample * max(2, rect.height - 6))
            let x = rect.minX + (CGFloat(bin) + 0.5) * stride
            let stroke = min(width, height)
            let half = (max(width, height) - stroke) / 2
            let vertices = (0...subdivisions).map { sub -> CGPoint in
                let delta = (CGFloat(sub) / CGFloat(subdivisions) * 2 - 1) * half
                return height >= width ? CGPoint(x: x, y: rect.midY + delta) : CGPoint(x: x + delta, y: rect.midY)
            }
            return Segment(points: vertices, width: stroke)
        }
    }

    static func interpolate(_ start: [Segment], _ end: [Segment], fraction: CGFloat) -> [Segment] {
        guard start.count == end.count else { return end }
        let t = min(1, max(0, fraction))
        return zip(start, end).map { a, b in
            let points = zip(a.points, b.points).map { p, q in
                CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t)
            }
            return Segment(points: points, width: a.width + (b.width - a.width) * t)
        }
    }
}
