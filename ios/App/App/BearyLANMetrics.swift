import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：指标（spike-1 instrumentation）（自 BearyLANSync.swift 纯搬移，零行为变化）

// MARK: - Metrics (spike-1 instrumentation, log-only)
//
// One structured BearyLog line per session event. No new analytics infra, no
// diary content, no codes, no keys -- only counts, offsets, interface names
// and throughput samples, so a real-device AWDL run can be scored from the
// log afterwards.

final class BearyLANMetrics {
    private let lock = NSLock()
    private var sessionStart: Date?
    private var sessionPeerID: String?
    private var sessionInterface: String?
    private var bytesSent: Int64 = 0
    private var bytesReceived: Int64 = 0

    func noteSessionStarted(direction: String, peerID: String, peerName: String?, interfaceDescription: String?) {
        lock.lock()
        sessionStart = Date()
        sessionPeerID = peerID
        sessionInterface = interfaceDescription
        bytesSent = 0
        bytesReceived = 0
        lock.unlock()
        BearyLog.debug(tag: "LANSync", message: "session started direction=\(direction) peer=\(peerID) interface=\(interfaceDescription ?? "-")")
    }

    func noteSessionEnded(reason: String) {
        lock.lock()
        let elapsed = sessionStart.map { Date().timeIntervalSince($0) } ?? 0
        let sent = bytesSent
        let received = bytesReceived
        let peer = sessionPeerID
        sessionStart = nil
        lock.unlock()
        let totalMB = Double(sent + received) / 1_000_000
        let avgMBps = elapsed > 0 ? totalMB / elapsed : 0
        BearyLog.debug(tag: "LANSync", message: "session ended peer=\(peer ?? "-") reason=\(reason) bytes=\(sent + received) avgMBps=\(String(format: "%.2f", avgMBps))")
    }

    func noteBytesSent(_ count: Int) {
        lock.lock()
        bytesSent += Int64(count)
        lock.unlock()
    }

    func noteBytesReceived(_ count: Int) {
        lock.lock()
        bytesReceived += Int64(count)
        lock.unlock()
    }

    /// Per-second throughput sample (spike-1): called by the connection's
    /// 1s sampler with the bytes moved since the last sample.
    func noteThroughputSample(sentBytes: Int64, receivedBytes: Int64) {
        let sentMBps = Double(sentBytes) / 1_000_000
        let receivedMBps = Double(receivedBytes) / 1_000_000
        BearyLog.debug(tag: "LANSync", message: "throughput sentMBps=\(String(format: "%.2f", sentMBps)) receivedMBps=\(String(format: "%.2f", receivedMBps))")
    }

    func noteChunk(uploadId: String, offset: Int, bytes: Int, hashOK: Bool) {
        BearyLog.debug(tag: "LANSync", message: "chunk upload=\(uploadId) offset=\(offset) bytes=\(bytes) hashOK=\(hashOK)")
    }

    func noteResume(uploadId: String, fromOffset: Int, toOffset: Int) {
        BearyLog.debug(tag: "LANSync", message: "resume upload=\(uploadId) fromOffset=\(fromOffset) toOffset=\(toOffset)")
    }

    func noteRetry(partNumber: Int, attempt: Int) {
        BearyLog.debug(tag: "LANSync", message: "part retry part=\(partNumber) attempt=\(attempt)")
    }

    func noteBackgroundTaskStarted() {
        BearyLog.debug(tag: "LANSync", message: "background task started")
    }

    func noteBackgroundTaskExpired() {
        BearyLog.debug(tag: "LANSync", message: "background task expired")
    }

    func noteBackgroundTaskEnded() {
        BearyLog.debug(tag: "LANSync", message: "background task ended")
    }
}
