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

/// A connection has one byte authority. Session totals exclude the
/// pre-adoption hello; sampling retains its original connection-wide
/// baseline. Terminal freezes that session and prohibits late adoption.
struct BearyLANByteLedger {
    struct Totals: Equatable {
        let sent: Int64
        let received: Int64
    }

    struct SessionResult {
        let totals: Totals
        let elapsed: TimeInterval
    }

    private var sent: Int64 = 0
    private var received: Int64 = 0
    private var lastSample = Totals(sent: 0, received: 0)
    private var session: (start: Date, baseline: Totals)?
    private var terminal = false

    mutating func noteSent(_ count: Int) {
        guard !terminal else { return }
        sent += Int64(count)
    }

    mutating func noteReceived(_ count: Int) {
        guard !terminal else { return }
        received += Int64(count)
    }

    mutating func begin(at now: Date) -> Bool {
        guard !terminal, session == nil else { return false }
        session = (now, Totals(sent: sent, received: received))
        return true
    }

    mutating func sample() -> Totals? {
        guard !terminal else { return nil }
        let delta = Totals(sent: sent - lastSample.sent, received: received - lastSample.received)
        lastSample = Totals(sent: sent, received: received)
        return delta
    }

    mutating func finish(at now: Date) -> SessionResult? {
        guard !terminal else { return nil }
        terminal = true
        guard let session else { return nil }
        self.session = nil
        return SessionResult(totals: Totals(sent: sent - session.baseline.sent,
                                           received: received - session.baseline.received),
                             elapsed: now.timeIntervalSince(session.start))
    }
}

final class BearyLANMetrics {
    private let lock = NSLock()
    private var ledger = BearyLANByteLedger()
    private var sessionPeerID: String?

    func noteSessionStarted(direction: String, peerID: String, peerName: String?, interfaceDescription: String?) {
        lock.lock()
        guard ledger.begin(at: Date()) else {
            lock.unlock()
            return
        }
        sessionPeerID = peerID
        lock.unlock()
        BearyLog.debug(tag: "LANSync", message: "session started direction=\(direction) peer=\(peerID) interface=\(interfaceDescription ?? "-")")
    }

    func noteSessionEnded(reason: String) {
        lock.lock()
        guard let result = ledger.finish(at: Date()) else {
            lock.unlock()
            return
        }
        let peer = sessionPeerID
        sessionPeerID = nil
        lock.unlock()
        let total = result.totals.sent + result.totals.received
        let totalMB = Double(total) / 1_000_000
        let avgMBps = result.elapsed > 0 ? totalMB / result.elapsed : 0
        BearyLog.debug(tag: "LANSync", message: "session ended peer=\(peer ?? "-") reason=\(reason) bytes=\(total) avgMBps=\(String(format: "%.2f", avgMBps))")
    }

    func noteBytesSent(_ count: Int) {
        lock.lock()
        ledger.noteSent(count)
        lock.unlock()
    }

    func noteBytesReceived(_ count: Int) {
        lock.lock()
        ledger.noteReceived(count)
        lock.unlock()
    }

    func takeThroughputSample() -> BearyLANByteLedger.Totals? {
        lock.lock()
        defer { lock.unlock() }
        return ledger.sample()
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
