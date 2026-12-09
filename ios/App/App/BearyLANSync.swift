import CryptoKit
import Foundation
import Network
import Security
import UIKit

// ===== LAN sync piece 1: LAN transport =====
//
// Bonjour + Network.framework (NWListener / NWBrowser / NWConnection), the
// Apple-recommended route per TN3213. MultipeerConnectivity is deprecated;
// Wi-Fi Aware is a v2 candidate (see spikes).
//
// Shape:
//   * Both devices advertise and browse _beary-sync._tcp (TXT: random peer
//     ID, protocol version, device name -- never account or diary content).
//   * includePeerToPeer is on for listener, browser AND connection, so two
//     devices connect over AWDL even with no router or on client-isolated
//     public Wi-Fi.
//   * Every connection is TLS 1.2 + PSK. The listener registers one PSK per
//     paired device (identity = peer device ID); the connecting side tries
//     its stored PSKs in turn -- NWBrowser does not surface TXT records, so
//     peer identity is confirmed in the hello exchange after the handshake,
//     not before it.
//   * Messages are length-prefixed JSON frames; media rides the same
//     connection as chunked raw-byte frames (init -> part -> complete,
//     per-part offset + sha256, resume by offset -- copied from the landed
//     video-diary multipart protocol, BearyVideoDiary.swift).
//   * Either side can initiate requests over one connection; the listener
//     side answers from its local store through BearyLANPeerServing, so a
//     peer acts as a server for its own diary data.
//   * Foreground-only by design (iOS gives background sockets no home):
//     suspendForBackground finishes the in-flight request via
//     beginBackgroundTask (~30s) then pauses; the next foreground resumes
//     by offset.
//
// This file is transport + pairing-core only. It does not touch
// BearyEntrySync / BearyPublishCenter / Settings / Info.plist; the routing
// piece (later) picks this transport when a paired peer is connected and
// falls back to cloud otherwise.
//
// Known follow-up for the routing piece (not solved here): entries published
// over LAN get a "lan-<uuid>" id from the peer. The cloud has not assigned a
// canonical id yet, so the routing piece must reconcile LAN-published
// entries with the cloud on the next cloud sync instead of treating the
// LAN id as permanent.

// MARK: - Constants

enum BearyLANConstants {
    /// Bonjour service type for sync discovery.
    static let serviceType = "_beary-sync._tcp"
    /// Wire protocol version (bumped when the frame/message shape changes).
    static let protocolVersion = 1
    /// TXT record keys (advertised only; never account or content).
    static let txtPeerID = "peer-id"
    static let txtDeviceName = "device-name"
    static let txtProtocolVersion = "proto"

    /// Serial queue for all listener / browser / connection work.
    static let queueLabel = "com.teddyhn.beary.lan-sync"

    /// Media part size: 5 MiB, same as BearyVideoDiary.originalPartBytes.
    static let mediaPartBytes = 5 * 1024 * 1024
    /// Per-part send attempts on network errors only (same as video).
    static let maxPartAttempts = 3
    /// Per-part ack timeout (same as BearyVideoDiary.partTimeout).
    static let partTimeoutSeconds: TimeInterval = 300
    /// Control-request timeout (fetch / publish / init / complete).
    static let requestTimeoutSeconds: TimeInterval = 30
    /// Connection-establishment timeout per PSK attempt.
    static let connectTimeoutSeconds: TimeInterval = 10
    /// Largest single frame accepted (a 5 MiB part plus header, with headroom).
    static let maxFrameBytes = 16 * 1024 * 1024
    /// Background grace: finish in-flight work, then pause (under the ~30s
    /// beginBackgroundTask budget).
    static let backgroundGraceSeconds: TimeInterval = 25
    /// Throughput sampling cadence (spike-1 instrumentation).
    static let throughputSampleSeconds: TimeInterval = 1
}

// MARK: - Frames (length-prefixed, incremental decoder)
//
// Wire format (all integers big-endian):
//   [UInt32 totalLength][UInt8 kind][payload]
//   kind 0 (JSON):  payload is a JSON document (a BearyLANMessage).
//   kind 1 (media): [UInt32 headerLength][header JSON][raw media bytes]
//   totalLength covers everything after itself.
// The decoder is incremental: feed it whatever the socket delivered and it
// returns every complete frame, keeping a partial tail for next time.

enum BearyLANFrame {
    case json(Data)
    case mediaPart(header: Data, bytes: Data)
}

enum BearyLANFrameKind: UInt8 {
    case json = 0
    case mediaPart = 1
}

enum BearyLANFrameCodec {

    static func encode(_ frame: BearyLANFrame) -> Data {
        var out = Data()
        switch frame {
        case .json(let json):
            var total = UInt32(json.count + 1).bigEndian
            out.append(Data(bytes: &total, count: MemoryLayout<UInt32>.size))
            out.append(BearyLANFrameKind.json.rawValue)
            out.append(json)
        case .mediaPart(let header, let bytes):
            let totalLength = 1 + MemoryLayout<UInt32>.size + header.count + bytes.count
            var total = UInt32(totalLength).bigEndian
            var headerLength = UInt32(header.count).bigEndian
            out.append(Data(bytes: &total, count: MemoryLayout<UInt32>.size))
            out.append(BearyLANFrameKind.mediaPart.rawValue)
            out.append(Data(bytes: &headerLength, count: MemoryLayout<UInt32>.size))
            out.append(header)
            out.append(bytes)
        }
        return out
    }
}

struct BearyLANFrameDecoder {
    private var buffer = Data()
    /// Set when a frame claims a length past the cap (peer misbehaving or
    /// out of sync); the caller should drop the connection.
    private(set) var isCorrupt = false

    mutating func append(_ data: Data) -> [BearyLANFrame] {
        buffer.append(data)
        var frames: [BearyLANFrame] = []
        while !isCorrupt {
            guard buffer.count >= MemoryLayout<UInt32>.size else { break }
            let totalLength = Int(buffer.prefix(MemoryLayout<UInt32>.size).withUnsafeBytes {
                $0.load(as: UInt32.self).bigEndian
            })
            guard totalLength >= 1, totalLength <= BearyLANConstants.maxFrameBytes else {
                isCorrupt = true
                buffer.removeAll()
                break
            }
            let frameTotal = MemoryLayout<UInt32>.size + totalLength
            guard buffer.count >= frameTotal else { break }
            let body = buffer.subdata(in: MemoryLayout<UInt32>.size..<frameTotal)
            buffer.removeSubrange(0..<frameTotal)
            guard let kindByte = body.first,
                  let kind = BearyLANFrameKind(rawValue: kindByte) else {
                isCorrupt = true
                break
            }
            switch kind {
            case .json:
                frames.append(.json(Data(body.dropFirst())))
            case .mediaPart:
                let headerStart = 1
                guard body.count >= headerStart + MemoryLayout<UInt32>.size else {
                    isCorrupt = true
                    break
                }
                let headerLength = Int(body.subdata(in: headerStart..<(headerStart + MemoryLayout<UInt32>.size)).withUnsafeBytes {
                    $0.load(as: UInt32.self).bigEndian
                })
                let headerEnd = headerStart + MemoryLayout<UInt32>.size + headerLength
                guard headerLength >= 0, body.count >= headerEnd else {
                    isCorrupt = true
                    break
                }
                let header = Data(body[(headerStart + MemoryLayout<UInt32>.size)..<headerEnd])
                let bytes = Data(body[headerEnd...])
                frames.append(.mediaPart(header: header, bytes: bytes))
            }
        }
        return frames
    }
}

// MARK: - Messages (JSON envelope over a frame)

/// One control message. Payload is a plain JSON dictionary (keys are the
/// same snake_case names the cloud API uses, so the server side can reuse
/// the Entry/TrashPage decoding verbatim).
struct BearyLANMessage {
    enum Kind {
        static let request = "request"
        static let response = "response"
        static let hello = "hello"
        static let pairHello = "pair-hello"
        static let pairKey = "pair-key"
        static let pairError = "pair-error"
    }

    /// Request/response correlation. Media-part acks reuse
    /// "<uploadId>:<partNumber>" as the id.
    var id: String
    var kind: String
    /// Operation for requests ("fetchEntries", "publishEntry", "media-init",
    /// ...); for responses, the ack kind ("media-part-ack").
    var op: String?
    var payload: [String: Any]?
    /// Error code on failed responses ("not-found", "unknown-upload",
    /// "unknown-op", "mismatch", "failed").
    var errorCode: String?

    init(id: String, kind: String, op: String? = nil, payload: [String: Any]? = nil, errorCode: String? = nil) {
        self.id = id
        self.kind = kind
        self.op = op
        self.payload = payload
        self.errorCode = errorCode
    }

    func encode() -> Data? {
        var dict: [String: Any] = ["id": id, "kind": kind]
        if let op { dict["op"] = op }
        if let payload { dict["payload"] = payload }
        if let errorCode { dict["error"] = errorCode }
        return try? JSONSerialization.data(withJSONObject: dict)
    }

    static func decode(_ data: Data) -> BearyLANMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let id = dict["id"] as? String,
              let kind = dict["kind"] as? String else {
            return nil
        }
        return BearyLANMessage(
            id: id, kind: kind,
            op: dict["op"] as? String,
            payload: dict["payload"] as? [String: Any],
            errorCode: dict["error"] as? String
        )
    }

    /// Decodes the payload through the cloud decoder (snake_case), so a peer
    /// returning Entry/TrashPage JSON is read exactly like a cloud response.
    func decodePayload<T: Decodable>(_ type: T.Type) -> T? {
        guard let payload else { return nil }
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }
}

/// Header of one media-part frame (JSON) + the raw bytes that follow it.
struct BearyLANMediaPartHeader {
    var uploadId: String
    /// Part numbers start at 1 (video-diary convention).
    var partNumber: Int
    var offset: Int
    var length: Int
    /// SHA-256 hex of the part bytes (the "etag" of the video protocol).
    var sha256: String

    var dictionary: [String: Any] {
        [
            "uploadId": uploadId,
            "partNumber": partNumber,
            "offset": offset,
            "length": length,
            "sha256": sha256,
        ]
    }

    static func decode(_ dict: [String: Any]) -> BearyLANMediaPartHeader? {
        guard let uploadId = dict["uploadId"] as? String,
              let partNumber = dict["partNumber"] as? Int,
              let offset = dict["offset"] as? Int,
              let length = dict["length"] as? Int,
              let sha256 = dict["sha256"] as? String else {
            return nil
        }
        return BearyLANMediaPartHeader(
            uploadId: uploadId, partNumber: partNumber,
            offset: offset, length: length, sha256: sha256
        )
    }
}

// MARK: - Interface classification (spike-1 instrumentation)

/// Which link a session runs on. AWDL has no dedicated NWInterface type; it
/// shows up as .other on an interface named "awdl0", so the name decides.
enum BearyLANInterfaceKind: String {
    case wifi
    case awdl
    case loopback
    case other
}

enum BearyLANInterface {
    static func kind(name: String, type: NWInterface.InterfaceType) -> BearyLANInterfaceKind {
        if name.hasPrefix("awdl") { return .awdl }
        if type == .wifi { return .wifi }
        if type == .loopback { return .loopback }
        return .other
    }

    /// Human-readable interface summary for a connection ("awdl0 (awdl)",
    /// "en0 (wifi)"), or nil when the path reports none.
    static func description(for connection: NWConnection) -> String? {
        guard let path = connection.currentPath else { return nil }
        return path.availableInterfaces.map { interface in
            "\(interface.name) (\(kind(name: interface.name, type: interface.type).rawValue))"
        }.joined(separator: ", ")
    }
}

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

// MARK: - Connection (one NWConnection, framed, request/response)

/// One framed connection. Either side may send requests; responses are
/// matched by id; media-part frames arrive through onMediaPart and are
/// acked with a response message (op "media-part-ack", id
/// "<uploadId>:<partNumber>").
final class BearyLANConnection {

    let nwConnection: NWConnection
    let isServer: Bool

    /// Incoming non-response messages (requests on the server side, hello /
    /// pairing messages on either side).
    var onMessage: ((BearyLANMessage) -> Void)?
    /// Incoming media-part frames (server side only in practice).
    var onMediaPart: ((BearyLANMediaPartHeader, Data) -> Void)?
    /// Fires once the TLS handshake is done and the socket is usable.
    var onReady: (() -> Void)?
    /// Fires on .failed / .cancelled (pending requests fail with .cancelled).
    var onFailed: (() -> Void)?

    /// Bytes moved, for the 1s throughput sampler.
    var onThroughputSample: ((Int64, Int64) -> Void)?

    private let queue = BearyLANSync.queue
    private var decoder = BearyLANFrameDecoder()
    private var pendingRequests: [String: (completion: (Result<BearyLANMessage, APIError>) -> Void, timeout: DispatchWorkItem)] = [:]
    private var pendingPartAcks: [String: (completion: (Result<String, APIError>) -> Void, timeout: DispatchWorkItem)] = [:]
    private let lock = NSLock()
    private var closed = false
    private var readyFired = false
    private var failedFired = false
    private var sampler: DispatchSourceTimer?
    private var lastSampleSent: Int64 = 0
    private var lastSampleReceived: Int64 = 0
    private var bytesSent: Int64 = 0
    private var bytesReceived: Int64 = 0
    private let metrics = BearyLANMetrics()

    var currentInterfaceDescription: String? {
        BearyLANInterface.description(for: nwConnection)
    }

    init(nwConnection: NWConnection, isServer: Bool) {
        self.nwConnection = nwConnection
        self.isServer = isServer
    }

    func start() {
        nwConnection.stateUpdateHandler = { [weak self] state in
            self?.handleState(state)
        }
        nwConnection.start(queue: queue)
        startSampler()
    }

    private func handleState(_ state: NWConnection.State) {
        switch state {
        case .ready:
            lock.lock()
            let fire = !readyFired
            readyFired = true
            lock.unlock()
            if fire {
                onReady?()
                receiveNext()
            }
        case .failed, .cancelled:
            failConnection()
        case .waiting(let error):
            // A TLS handshake failure (wrong PSK -> bad MAC) lands here,
            // not in .failed: Network.framework parks the connection and
            // would retry a handshake that can never succeed with the same
            // key. Fail fast instead of hanging until a higher timeout.
            // A .waiting with a path error stays retryable (transient).
            if case .tls = error {
                failConnection()
            }
        default:
            break
        }
    }

    /// Shared failure path for .failed / .cancelled / fatal .waiting.
    /// Idempotent: whichever terminal state arrives first wins.
    private func failConnection() {
        failAllPending(with: .cancelled)
        lock.lock()
        let fire = !failedFired
        failedFired = true
        lock.unlock()
        if fire {
            stopSampler()
            onFailed?()
        }
    }

    private func failAllPending(with error: APIError) {
        lock.lock()
        let requests = pendingRequests
        let acks = pendingPartAcks
        pendingRequests.removeAll()
        pendingPartAcks.removeAll()
        lock.unlock()
        for (_, pending) in requests {
            pending.timeout.cancel()
            pending.completion(.failure(error))
        }
        for (_, pending) in acks {
            pending.timeout.cancel()
            pending.completion(.failure(error))
        }
    }

    // MARK: Sending

    func sendMessage(_ message: BearyLANMessage, completion: ((Bool) -> Void)? = nil) {
        guard let data = message.encode() else {
            completion?(false)
            return
        }
        sendFrame(.json(data), completion: completion)
    }

    /// Sends a request and matches the response by id. Times out with a
    /// network error (the caller retries or surfaces failure; no silent retry
    /// here -- write retries live in the operation layer).
    func request(
        _ message: BearyLANMessage,
        timeout: TimeInterval = BearyLANConstants.requestTimeoutSeconds,
        completion: @escaping (Result<BearyLANMessage, APIError>) -> Void
    ) {
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let pending = self.pendingRequests.removeValue(forKey: message.id)
            self.lock.unlock()
            pending?.completion(.failure(.network(URLError(.timedOut))))
        }
        lock.lock()
        pendingRequests[message.id] = (completion, timeoutItem)
        lock.unlock()
        queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
        sendMessage(message) { [weak self] ok in
            guard let self else { return }
            if !ok {
                self.lock.lock()
                let pending = self.pendingRequests.removeValue(forKey: message.id)
                self.lock.unlock()
                pending?.timeout.cancel()
                pending?.completion(.failure(.network(URLError(.notConnectedToInternet))))
            }
        }
    }

    func sendMediaPart(header: BearyLANMediaPartHeader, bytes: Data, completion: ((Bool) -> Void)? = nil) {
        guard let headerData = try? JSONSerialization.data(withJSONObject: header.dictionary) else {
            completion?(false)
            return
        }
        sendFrame(.mediaPart(header: headerData, bytes: bytes), completion: completion)
    }

    /// Registers an awaited part ack (id "<uploadId>:<partNumber>") before
    /// the part is sent, so a fast ack cannot be missed.
    func awaitPartAck(
        uploadId: String,
        partNumber: Int,
        timeout: TimeInterval = BearyLANConstants.partTimeoutSeconds,
        completion: @escaping (Result<String, APIError>) -> Void
    ) {
        let key = "\(uploadId):\(partNumber)"
        let timeoutItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let pending = self.pendingPartAcks.removeValue(forKey: key)
            self.lock.unlock()
            pending?.completion(.failure(.network(URLError(.timedOut))))
        }
        lock.lock()
        pendingPartAcks[key] = (completion, timeoutItem)
        lock.unlock()
        queue.asyncAfter(deadline: .now() + timeout, execute: timeoutItem)
    }

    private func sendFrame(_ frame: BearyLANFrame, completion: ((Bool) -> Void)?) {
        let data = BearyLANFrameCodec.encode(frame)
        lock.lock()
        bytesSent += Int64(data.count)
        lock.unlock()
        metrics.noteBytesSent(data.count)
        nwConnection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil {
                self?.failAllPending(with: .network(URLError(.notConnectedToInternet)))
            }
            completion?(error == nil)
        })
    }

    // MARK: Receiving

    private func receiveNext() {
        nwConnection.receive(minimumIncompleteLength: 1, maximumLength: BearyLANConstants.maxFrameBytes) { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lock.lock()
                self.bytesReceived += Int64(data.count)
                self.lock.unlock()
                self.metrics.noteBytesReceived(data.count)
                let frames = self.decoder.append(data)
                for frame in frames {
                    self.dispatchFrame(frame)
                }
                if self.decoder.isCorrupt {
                    self.close()
                    return
                }
            }
            if error != nil {
                self.failAllPending(with: .cancelled)
                return
            }
            self.receiveNext()
        }
    }

    private func dispatchFrame(_ frame: BearyLANFrame) {
        switch frame {
        case .json(let data):
            guard let message = BearyLANMessage.decode(data) else { return }
            dispatchMessage(message)
        case .mediaPart(let headerData, let bytes):
            guard let object = try? JSONSerialization.jsonObject(with: headerData),
                  let dict = object as? [String: Any],
                  let header = BearyLANMediaPartHeader.decode(dict) else {
                return
            }
            onMediaPart?(header, bytes)
        }
    }

    private func dispatchMessage(_ message: BearyLANMessage) {
        if message.kind == BearyLANMessage.Kind.response {
            // Part ack first (id "<uploadId>:<partNumber>").
            if message.op == BearyLANSync.opMediaPartAck {
                lock.lock()
                let pending = pendingPartAcks.removeValue(forKey: message.id)
                lock.unlock()
                if let pending {
                    pending.timeout.cancel()
                    if let errorCode = message.errorCode {
                        pending.completion(.failure(BearyLANSync.apiError(for: errorCode)))
                    } else if let sha = (message.payload?["sha256"] as? String) {
                        pending.completion(.success(sha))
                    } else {
                        pending.completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "media-part-ack without sha256")))))
                    }
                }
                return
            }
            lock.lock()
            let pending = pendingRequests.removeValue(forKey: message.id)
            lock.unlock()
            if let pending {
                pending.timeout.cancel()
                if let errorCode = message.errorCode {
                    pending.completion(.failure(BearyLANSync.apiError(for: errorCode)))
                } else {
                    pending.completion(.success(message))
                }
            }
            return
        }
        onMessage?(message)
    }

    // MARK: Throughput sampler (spike-1)

    private func startSampler() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + BearyLANConstants.throughputSampleSeconds,
                       repeating: BearyLANConstants.throughputSampleSeconds)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let sentDelta = self.bytesSent - self.lastSampleSent
            let receivedDelta = self.bytesReceived - self.lastSampleReceived
            self.lastSampleSent = self.bytesSent
            self.lastSampleReceived = self.bytesReceived
            self.lock.unlock()
            guard sentDelta > 0 || receivedDelta > 0 else { return }
            self.metrics.noteThroughputSample(sentBytes: sentDelta, receivedBytes: receivedDelta)
            self.onThroughputSample?(sentDelta, receivedDelta)
        }
        timer.resume()
        sampler = timer
    }

    private func stopSampler() {
        sampler?.cancel()
        sampler = nil
    }

    // MARK: Teardown

    func close() {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        lock.unlock()
        stopSampler()
        failAllPending(with: .cancelled)
        nwConnection.cancel()
    }
}

// MARK: - Peer serving (the listener side answers from the local store)

/// Server half of the LAN protocol: answers a peer's requests from local
/// data. The transport never merges anything itself; it only serves what the
/// local store already holds, in the same JSON shapes the cloud serves.
protocol BearyLANPeerServing: AnyObject {
    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    )
    func serveFetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void)
    func serveFetchTrash(
        before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    )
    func servePublishEntry(body: [String: Any], completion: @escaping (Result<BearyPublishResult, APIError>) -> Void)
    func serveUpdateEntry(id: String, body: [String: Any], completion: @escaping (Result<Void, APIError>) -> Void)
    func serveDeleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void)
    func servePurgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void)
}

/// JSON helpers shared by the store server: encode a Codable value to a
/// plain dictionary (snake_case, like the cloud wire) and decode one back.
/// Using dictionaries throughout avoids depending on any struct's memberwise
/// initialiser.
enum BearyLANJSON {
    static func dictionary<T: Encodable>(from value: T) -> [String: Any]? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(value),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else {
            return nil
        }
        return dict
    }

    static func array<T: Encodable>(from values: [T]) -> [[String: Any]]? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(values),
              let object = try? JSONSerialization.jsonObject(with: data),
              let array = object as? [[String: Any]] else {
            return nil
        }
        return array
    }

    static func decode<T: Decodable>(_ type: T.Type, from dict: [String: Any]) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try? decoder.decode(type, from: data)
    }
}

/// Local-store-backed peer server. Reads come straight from
/// BearyEntrySyncStore / BearyTrashSyncStore; writes apply through the same
/// upsert/merge entry points the sync loop uses, so a peer's data lands in
/// the same files the cloud path would have written.
final class BearyLANLocalStoreServer: BearyLANPeerServing {

    let accountId: Int
    /// Trash retention in days (same 30-day rule the cloud trash uses).
    static let trashRetentionDays = 30

    init(accountId: Int) {
        self.accountId = accountId
    }

    func serveFetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // Local-first: everything stored locally is mine, so the scope does
        // not filter here; the sync loop pages with the same cursor it uses
        // against the cloud (created_at DESC, id DESC).
        guard var entries = BearyEntrySyncStore.loadAllEntries(accountId: accountId) else {
            completion(.success(EntryList(entries: [], mailboxCount: nil, trashCount: nil, tlCounts: nil, deliveredTotal: nil, recentPublished: nil)))
            return
        }
        entries.sort {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return ($0.id ?? "") > ($1.id ?? "")
        }
        // 只留本机不下发（2026-12-09 暗格）：这篇不上云也不走局域网；
        // 已归档的要正常下发（带 archived=1 过去，对方才藏得起来）。
        entries = entries.filter { !$0.isDeviceOnly }
        if let before {
            entries = entries.filter { entry in
                guard let created = entry.createdAt else { return false }
                if created != before { return created < before }
                return (entry.id ?? "") < (beforeId ?? "")
            }
        }
        let page = Array(entries.prefix(max(limit, 1)))
        guard let dicts = BearyLANJSON.array(from: page),
              let list = BearyLANJSON.decode(EntryList.self, from: ["entries": dicts]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "local entries do not re-decode")))))
            return
        }
        completion(.success(list))
    }

    func serveFetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        guard let found = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set([id]))?.first else {
            completion(.failure(.notFound))
            return
        }
        // 只留本机不下发（2026-12-09 暗格）：单篇直取同样挡一道。
        guard !found.isDeviceOnly else {
            completion(.failure(.notFound))
            return
        }
        completion(.success(found))
    }

    func serveFetchTrash(
        before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    ) {
        guard var items = BearyTrashSyncStore.loadAll(accountId: accountId) else {
            guard let page = BearyLANJSON.decode(TrashPage.self, from: ["items": [[String: Any]](), "has_more": false]) else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "empty trash page does not decode")))))
                return
            }
            completion(.success(page))
            return
        }
        items.sort {
            if $0.deletedAt != $1.deletedAt { return ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
            return $0.id > $1.id
        }
        if let before, let beforeMs = Int(before) {
            items = items.filter { item in
                guard let deleted = item.deletedAt else { return false }
                if deleted != beforeMs { return deleted < beforeMs }
                return item.id < (beforeId ?? "")
            }
        }
        let pageItems = Array(items.prefix(BearySyncTransportDefaults.pageLimit)).map { item -> TrashItem in
            // 暗格遮罩（2026-12-09 暗格）：暗格条目下发前把标题／正文／图 keys 置空，
            // 只留 id／日期／剩余天数供对方对账；isVaulted 随编解码往返，
            // 对方行同样只显示占位。
            guard item.isVaulted else { return item }
            var masked = item
            masked.title = nil
            masked.content = nil
            masked.imageKeys = []
            return masked
        }
        let hasMore = items.count > pageItems.count
        guard let dicts = BearyLANJSON.array(from: pageItems),
              let page = BearyLANJSON.decode(TrashPage.self, from: ["items": dicts, "has_more": hasMore]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "local trash does not re-decode")))))
            return
        }
        completion(.success(page))
    }

    func servePublishEntry(body: [String: Any], completion: @escaping (Result<BearyPublishResult, APIError>) -> Void) {
        var dict = body
        // 只留本机是纯本地标记（2026-12-09 暗格）：远端发来的 publish 绝不能
        // 给本机种上这个标记——对方的只留本机篇本就不该发过来，万一发了
        // 也在这里摘掉（落盘时 saveDay 的 nil 沿用旧值兜底）。
        dict.removeValue(forKey: "device_only")
        // Piece 2: the lan id is deterministic in the client_req (see the
        // BearyLANIdMap header for the full rule). A retried publish of the
        // same entry therefore gets the same lan id and upserts instead of
        // duplicating; the receiver records lanId -> clientReq so the entry
        // can later reconcile to its cloud id.
        let clientReq = body["client_req"] as? String
        let entryId = BearyLANIdMap.lanId(forClientReq: clientReq)
        let createdAtMs = Self.createdAtMs(for: body)
        dict["id"] = entryId
        dict["created_at"] = createdAtMs
        dict["publish_at"] = createdAtMs
        dict.removeValue(forKey: "client_req")
        dict.removeValue(forKey: "date")
        dict.removeValue(forKey: "publish_quote")
        guard let entry = BearyLANJSON.decode(Entry.self, from: dict),
              BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry),
              let response = BearyLANJSON.decode(BearyPublishResult.self, from: ["id": entryId, "publish_at": createdAtMs]) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN publish could not be stored")))))
            return
        }
        BearyLANIdMap.notePublished(accountId: accountId, lanId: entryId, clientReq: clientReq)
        completion(.success(response))
    }

    func serveUpdateEntry(id: String, body: [String: Any], completion: @escaping (Result<Void, APIError>) -> Void) {
        guard let existing = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set([id]))?.first,
              var dict = BearyLANJSON.dictionary(from: existing) else {
            completion(.failure(.notFound))
            return
        }
        // Overlay the caller's fields; explicit nulls clear (mirror the
        // cloud update body: a null value means "remove this field").
        for (key, value) in body {
            if value is NSNull {
                dict.removeValue(forKey: key)
            } else {
                dict[key] = value
            }
        }
        if let video = body["video"] as? [String: Any] {
            dict["video_key"] = video["key"]
            dict["video_poster_key"] = video["poster_key"]
            dict["video_duration"] = video["duration"]
        }
        if let liveVideos = body["live_videos"] as? [String: String] {
            dict["live_videos"] = liveVideos
        }
        // 只留本机是纯本地标记（2026-12-09 暗格）：远端 update 绝不能给本机
        // 种上这个标记（本机旧值由 saveDay 的 nil 沿用旧值兜底，不丢）。
        dict.removeValue(forKey: "device_only")
        dict["updated_at"] = Int(Date().timeIntervalSince1970 * 1000)
        guard let entry = BearyLANJSON.decode(Entry.self, from: dict),
              BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN update could not be stored")))))
            return
        }
        completion(.success(()))
    }

    func serveDeleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        guard let entry = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: Set([id]))?.first,
              let createdAt = entry.createdAt,
              let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
              var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else {
            completion(.failure(.notFound))
            return
        }
        guard dayEntries.contains(where: { $0.id == id }) else {
            completion(.failure(.notFound))
            return
        }
        dayEntries.removeAll { $0.id == id }
        guard BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries) else {
            completion(.failure(.network(URLError(.cannotWriteToFile))))
            return
        }
        var trash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        trash.removeAll { $0.id == id }
        trash.append(TrashItem(
            id: id, content: entry.content, createdAt: entry.createdAt,
            publishAt: entry.publishAt,
            deletedAt: Int(Date().timeIntervalSince1970 * 1000),
            daysLeft: Self.trashRetentionDays,
            published: entry.isPublic == true ? 1 : 0,
            visibility: entry.visibility, title: entry.title,
            imageKeys: entry.images, tzName: entry.tzName
        ))
        guard BearyTrashSyncStore.saveAll(accountId: accountId, items: trash) else {
            completion(.failure(.network(URLError(.cannotWriteToFile))))
            return
        }
        completion(.success(()))
    }

    func servePurgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        guard var items = BearyTrashSyncStore.loadAll(accountId: accountId),
              items.contains(where: { $0.id == id }) else {
            completion(.failure(.notFound))
            return
        }
        items.removeAll { $0.id == id }
        guard BearyTrashSyncStore.saveAll(accountId: accountId, items: items) else {
            completion(.failure(.network(URLError(.cannotWriteToFile))))
            return
        }
        completion(.success(()))
    }

    /// created_at for a LAN-published entry: the "date" field (YYYY-MM-DD)
    /// keeps its day, at the current time of day in the entry's time zone;
    /// without a date, now.
    private static func createdAtMs(for body: [String: Any]) -> Int {
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        guard let dateString = body["date"] as? String else { return nowMs }
        let tzName = body["tz_name"] as? String
        let timeZone = TimeZone(identifier: tzName ?? "") ?? TimeZone(identifier: "Asia/Shanghai") ?? TimeZone.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = timeZone
        guard let day = formatter.date(from: dateString) else { return nowMs }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let nowComponents = calendar.dateComponents([.hour, .minute, .second], from: Date())
        let merged = calendar.date(
            bySettingHour: nowComponents.hour ?? 0,
            minute: nowComponents.minute ?? 0,
            second: nowComponents.second ?? 0, of: day
        ) ?? day
        return Int(merged.timeIntervalSince1970 * 1000)
    }
}

// MARK: - Server-side media sessions (init -> part -> complete)

/// Receives chunked media on the listener side. Parts land as temp files
/// (never whole media in memory); on complete the parts are verified against
/// the caller's etags, concatenated, and stored under their content hash.
/// Sessions live in memory only: a restart drops them and the sender re-inits
/// from scratch (the client treats "unknown-upload" as start-over, same as
/// the video protocol's 404 handling).
final class BearyLANMediaStore {

    struct Session {
        var uploadId: String
        var totalSize: Int
        var partSize: Int
        var totalParts: Int
        var mimeType: String
        var confirmed: [Int: String] = [:]
        var previewBase64: String?
    }

    private let directory: URL
    private var sessions: [String: Session] = [:]
    private let lock = NSLock()

    init?() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let directory = caches.appendingPathComponent("lan-media", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        self.directory = directory
    }

    private func sessionDirectory(uploadId: String) -> URL {
        return directory.appendingPathComponent(uploadId, isDirectory: true)
    }

    private func partURL(uploadId: String, partNumber: Int) -> URL {
        return sessionDirectory(uploadId: uploadId).appendingPathComponent("part-\(partNumber)")
    }

    /// Init (or re-init for resume): an existing uploadId with the same
    /// total size resumes from the first unconfirmed part; anything else
    /// starts a fresh session. Returns the resume payload for the reply.
    func handleInit(payload: [String: Any]) -> [String: Any]? {
        guard let totalSize = payload["totalSize"] as? Int, totalSize > 0 else { return nil }
        let requestedId = payload["uploadId"] as? String
        lock.lock()
        defer { lock.unlock() }
        if let requestedId, let session = sessions[requestedId], session.totalSize == totalSize {
            let next = nextPartIndex(of: session)
            return resumePayload(for: session, nextPartIndex: next)
        }
        let uploadId = requestedId ?? UUID().uuidString
        let partSize = BearyLANConstants.mediaPartBytes
        let totalParts = (totalSize + partSize - 1) / partSize
        let session = Session(
            uploadId: uploadId, totalSize: totalSize, partSize: partSize,
            totalParts: totalParts, mimeType: payload["mimeType"] as? String ?? "application/octet-stream",
            previewBase64: payload["previewBase64"] as? String
        )
        sessions[uploadId] = session
        try? FileManager.default.createDirectory(at: sessionDirectory(uploadId: uploadId), withIntermediateDirectories: true)
        return resumePayload(for: session, nextPartIndex: 0)
    }

    private func nextPartIndex(of session: Session) -> Int {
        for index in 0..<session.totalParts {
            if session.confirmed[index + 1] == nil { return index }
        }
        return session.totalParts
    }

    private func resumePayload(for session: Session, nextPartIndex: Int) -> [String: Any] {
        var confirmed: [String: String] = [:]
        for (partNumber, sha) in session.confirmed {
            confirmed[String(partNumber)] = sha
        }
        return [
            "uploadId": session.uploadId,
            "nextPartIndex": nextPartIndex,
            "partSize": session.partSize,
            "totalParts": session.totalParts,
            "confirmed": confirmed,
        ]
    }

    /// Stores one part after verifying its sha256. Returns the sha on
    /// success, nil on mismatch / unknown session / bad length.
    func handlePart(header: BearyLANMediaPartHeader, bytes: Data) -> String? {
        guard bytes.count == header.length,
              BearyCrypto.sha256Hex(bytes) == header.sha256 else {
            return nil
        }
        lock.lock()
        guard var session = sessions[header.uploadId],
              header.partNumber >= 1, header.partNumber <= session.totalParts else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        do {
            try bytes.write(to: partURL(uploadId: header.uploadId, partNumber: header.partNumber), options: .atomic)
        } catch {
            return nil
        }
        lock.lock()
        session.confirmed[header.partNumber] = header.sha256
        sessions[header.uploadId] = session
        lock.unlock()
        return header.sha256
    }

    /// Verifies every part against the caller's etags, concatenates them
    /// into one file named by the content hash, and returns
    /// {key, previewKey?, size}. Key is the total-content sha256 hex; the
    /// peer resolves it by reading that file (wired by the routing piece).
    func handleComplete(payload: [String: Any]) -> [String: Any]? {
        guard let uploadId = payload["uploadId"] as? String,
              let parts = payload["parts"] as? [[String: Any]] else {
            return nil
        }
        lock.lock()
        guard let session = sessions[uploadId] else {
            lock.unlock()
            return nil
        }
        lock.unlock()
        guard parts.count == session.totalParts else { return nil }
        for part in parts {
            guard let number = part["partNumber"] as? Int,
                  let sha = part["sha256"] as? String,
                  session.confirmed[number] == sha else {
                return nil
            }
        }
        let finalURL = directory.appendingPathComponent("assembled-\(uploadId)")
        FileManager.default.createFile(atPath: finalURL.path, contents: nil)
        guard let handle = try? FileHandle(forWritingTo: finalURL) else { return nil }
        var hasher = SHA256()
        var ok = true
        for partNumber in 1...session.totalParts {
            guard let chunk = try? Data(contentsOf: partURL(uploadId: uploadId, partNumber: partNumber)) else {
                ok = false
                break
            }
            hasher.update(data: chunk)
            handle.write(chunk)
        }
        try? handle.close()
        guard ok else {
            try? FileManager.default.removeItem(at: finalURL)
            return nil
        }
        let totalHash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let storedURL = directory.appendingPathComponent(totalHash)
        try? FileManager.default.removeItem(at: storedURL)
        do {
            try FileManager.default.moveItem(at: finalURL, to: storedURL)
        } catch {
            return nil
        }
        var result: [String: Any] = ["key": totalHash, "size": session.totalSize]
        if let previewBase64 = session.previewBase64,
           let previewData = Data(base64Encoded: previewBase64) {
            let previewHash = BearyCrypto.sha256Hex(previewData)
            let previewURL = directory.appendingPathComponent(previewHash)
            try? previewData.write(to: previewURL, options: .atomic)
            result["previewKey"] = previewHash
        }
        lock.lock()
        sessions.removeValue(forKey: uploadId)
        lock.unlock()
        try? FileManager.default.removeItem(at: sessionDirectory(uploadId: uploadId))
        return result
    }

    func handleAbort(uploadId: String) {
        lock.lock()
        sessions.removeValue(forKey: uploadId)
        lock.unlock()
        try? FileManager.default.removeItem(at: sessionDirectory(uploadId: uploadId))
    }

    /// Stored media file for a completed key (nil when absent).
    func fileURL(forKey key: String) -> URL? {
        let url = directory.appendingPathComponent(key)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

// MARK: - Publish bodies (same field rules as the cloud request bodies)

/// Builds the LAN publish/update request bodies with the same field rules as
/// BearyAPI.publishEntry / updateEntry (non-nil fields only, explicit nulls
/// for clears, visibility -> published mapping). Kept here so this PR does
/// not touch BearyNativeCommon; the routing piece may later share one
/// builder for both roads.
enum BearyLANPublishBody {

    static func publish(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool
    ) -> [String: Any] {
        var body: [String: Any] = ["content": content, "images": images, "client_req": clientReq]
        if let tz = timeZoneName { body["tz_name"] = tz }
        if let live = liveVideos, !live.isEmpty { body["live_videos"] = live }
        if let video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        }
        if let t = title { body["title"] = t }
        if let w = weather { body["weather"] = w }
        if weather != nil, let temp = temperature { body["temperature_c"] = temp }
        if let loc = locationName { body["location_name"] = loc }
        if let district = locationDistrict { body["location_district"] = district }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if let q = quoteId { body["quote_id"] = q }
        if publishQuote { body["publish_quote"] = 1 }
        if let p = published { body["published"] = p }
        if let v = visibility {
            body["visibility"] = v
            if v == "friends" { body["published"] = 0 }
            if v == "public" { body["published"] = 1 }
            if v == "private" { body["published"] = 0 }
        }
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        if let tags, !tags.isEmpty { body["tags"] = tags }
        if let d = date { body["date"] = d }
        return body
    }

    static func update(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool
    ) -> [String: Any] {
        var body: [String: Any] = ["id": id, "content": content, "images": images]
        if let live = liveVideos { body["live_videos"] = live }
        if let video {
            body["video"] = ["key": video.key, "poster_key": video.posterKey, "duration": video.duration]
        } else if clearVideo {
            body["video"] = NSNull()
        }
        if let w = weather { body["weather"] = w }
        if let q = quoteId { body["quote_id"] = q }
        if let t = title { body["title"] = t }
        if let mentioned = mentionedUserId { body["mentioned_user_id"] = mentioned }
        if clearMentioned { body["mentioned_user_id"] = NSNull() }
        if let loc = locationName { body["location_name"] = loc }
        if clearLocationName { body["location_name"] = NSNull() }
        if let district = locationDistrict { body["location_district"] = district }
        if clearLocationDistrict { body["location_district"] = NSNull() }
        if let lat = locationLatitude { body["location_lat"] = lat }
        if let lng = locationLongitude { body["location_lng"] = lng }
        if clearLocationCoords {
            body["location_lat"] = NSNull()
            body["location_lng"] = NSNull()
        }
        if let v = locationCountry { body["location_country"] = v }
        if let v = locationRegion { body["location_region"] = v }
        if let v = locationCity { body["location_city"] = v }
        if let v = locationStreet { body["location_street"] = v }
        if clearLocationDetail {
            body["location_country"] = NSNull()
            body["location_region"] = NSNull()
            body["location_city"] = NSNull()
            body["location_street"] = NSNull()
        }
        if let temp = temperature { body["temperature_c"] = temp }
        if let tags { body["tags"] = tags }
        if let baseline = baselineUpdatedAt { body["baseline_updated_at"] = baseline }
        if force { body["force"] = true }
        if silentImageSwap { body["silent_image_swap"] = true }
        return body
    }
}

// MARK: - BearyLANSync (BearySyncTransport over one framed connection)

/// LAN transport: Bonjour discovery + TLS-PSK connection + framed JSON +
/// chunked media. Owns the listener, the browser and at most one live
/// connection; either side may initiate requests over it.
///
/// Lifecycle (driven by the routing piece, later): start() in the foreground,
/// suspendForBackground() on backgrounding, resumeFromForeground() on return.
/// Discovery restarts on reconnect; browsing stops the moment a connection
/// is up (TN3213: an ongoing browse drags the live connection's performance).
final class BearyLANSync: BearySyncTransport {

    // MARK: Ops (request op names; responses carry no op)

    static let opFetchEntries = "fetchEntries"
    static let opFetchEntry = "fetchEntry"
    static let opFetchTrash = "fetchTrash"
    static let opPublishEntry = "publishEntry"
    static let opUpdateEntry = "updateEntry"
    static let opDeleteEntry = "deleteEntry"
    static let opPurgeTrash = "purgeTrash"
    static let opMediaInit = "media-init"
    static let opMediaComplete = "media-complete"
    static let opMediaAbort = "media-abort"
    static let opMediaPartAck = "media-part-ack"
    static let opHello = "hello"

    /// Serial queue for all listener / browser / connection work.
    static let queue = DispatchQueue(label: BearyLANConstants.queueLabel)

    // MARK: TLS-PSK parameters

    /// Parameters for one PSK (client side, or a listener with a single peer).
    static func tlsParameters(psk: Data, identity: Data, includePeerToPeer: Bool = true) -> NWParameters {
        return tlsParameters(psks: [(psk: psk, identity: identity)], includePeerToPeer: includePeerToPeer)
    }

    /// Parameters registering every PSK (listener side: the handshake picks
    /// the PSK by the identity the client presents).
    static func tlsParameters(psks: [(psk: Data, identity: Data)], includePeerToPeer: Bool = true) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        // PSK-only: pin TLS 1.2 and offer the PSK ciphersuite explicitly.
        // Without the ciphersuite the handshake has no PSK suite to agree
        // on and can stall until the connect timeout (CI: loopback connects
        // timed out at 10 s).
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        if let pskSuite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(tlsOptions.securityProtocolOptions, pskSuite)
        }
        for pair in psks {
            // The C PSK call takes dispatch_data_t (__DispatchData). Build
            // it from a DispatchData struct (WWDC 2019 peer-to-peer sample
            // pattern): `Data as __DispatchData` does not coerce, and the
            // struct itself does not convert either — only the struct cast
            // through `as __DispatchData` works.
            let pskData = pair.psk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                DispatchData(bytes: raw)
            } as __DispatchData
            let identityData = pair.identity.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                DispatchData(bytes: raw)
            } as __DispatchData
            sec_protocol_options_add_pre_shared_key(
                tlsOptions.securityProtocolOptions, pskData, identityData
            )
        }
        let parameters = NWParameters(tls: tlsOptions)
        parameters.includePeerToPeer = includePeerToPeer
        return parameters
    }

    // MARK: Error mapping (wire error codes <-> APIError)

    static func apiError(for errorCode: String) -> APIError {
        switch errorCode {
        case "not-found": return .notFound
        case "unknown-upload": return .http(404, nil)
        case "mismatch", "unknown-op": return .http(400, nil)
        default: return .network(URLError(.unknown))
        }
    }

    static func errorCode(for error: APIError) -> String {
        switch error {
        case .notFound: return "not-found"
        case .http(let status, _): return status == 404 ? "unknown-upload" : "failed"
        case .decoding: return "mismatch"
        default: return "failed"
        }
    }

    // MARK: State

    struct PeerInfo {
        var peerDeviceId: String
        var peerDeviceName: String?
        var interfaceDescription: String?
    }

    var transportKind: BearySyncTransportKind { .lan }

    var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return currentConnection != nil
    }

    /// The device id of the currently connected peer (nil when not
    /// connected). Routing uses it for the first-sync gate and for
    /// unpair revocation.
    var connectedPeerDeviceId: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentPeer?.peerDeviceId
    }

    /// Closes the current peer connection, if any (unpair revocation: the
    /// revoked peer must not keep a live socket).
    func disconnectCurrentPeer() {
        Self.queue.async { [weak self] in
            self?.closeCurrentConnection(reason: "peer unpaired")
        }
    }

    /// Fires on connect / disconnect (routing + status display observe this).
    var onAvailabilityChanged: ((Bool) -> Void)?
    var onPeerConnected: ((PeerInfo) -> Void)?
    var onPeerDisconnected: ((String) -> Void)?

    let accountId: Int
    let peerServer: BearyLANPeerServing
    let pairingManager: BearyLANPairingManager
    let metrics = BearyLANMetrics()

    private let mediaStore: BearyLANMediaStore?
    private let uploadQueue = DispatchQueue(label: "com.teddyhn.beary.lan-sync.upload")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var currentConnection: BearyLANConnection?
    private var currentPeer: PeerInfo?
    /// Incoming connections awaiting hello validation (retained until
    /// adopted as currentConnection or closed).
    private var pendingConnections: [ObjectIdentifier: BearyLANConnection] = [:]
    /// Outgoing connections awaiting hello completion (retained until the
    /// attempt resolves).
    private var pendingOutgoing: [ObjectIdentifier: BearyLANConnection] = [:]
    private var started = false
    private var attemptedEndpoints: Set<String> = []
    private var pendingHellos: [ObjectIdentifier: DispatchWorkItem] = [:]
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundTeardown: DispatchWorkItem?
    private let lock = NSLock()

    init(
        accountId: Int,
        peerServer: BearyLANPeerServing,
        pairingManager: BearyLANPairingManager = .shared
    ) {
        self.accountId = accountId
        self.peerServer = peerServer
        self.pairingManager = pairingManager
        self.mediaStore = BearyLANMediaStore()
    }

    // MARK: Lifecycle

    func start() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard !self.started else {
                self.lock.unlock()
                return
            }
            self.started = true
            self.lock.unlock()
            self.startListenerIfPaired()
            self.startBrowser()
        }
    }

    func stop() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            self.started = false
            self.lock.unlock()
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.closeCurrentConnection(reason: "stopped")
        }
    }

    // MARK: Background (foreground-only design)

    /// Called on backgrounding: keeps the in-flight request alive via
    /// beginBackgroundTask, then pauses (closes the connection, stops
    /// browsing/listening) after the grace period. Resume by offset on the
    /// next foreground (see resumeFromForeground).
    func suspendForBackground() {
        metrics.noteBackgroundTaskStarted()
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            guard let self else { return }
            self.metrics.noteBackgroundTaskExpired()
            self.tearDownForBackground()
        }
        let teardown = DispatchWorkItem { [weak self] in
            self?.tearDownForBackground()
        }
        backgroundTeardown = teardown
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.backgroundGraceSeconds, execute: teardown)
    }

    func resumeFromForeground() {
        backgroundTeardown?.cancel()
        backgroundTeardown = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
            metrics.noteBackgroundTaskEnded()
        }
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldRun = self.started
            self.lock.unlock()
            if shouldRun {
                self.startListenerIfPaired()
                self.startBrowser()
            }
        }
    }

    private func tearDownForBackground() {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.browser?.cancel()
            self.browser = nil
            self.listener?.cancel()
            self.listener = nil
            self.closeCurrentConnection(reason: "backgrounded")
            if self.backgroundTask != .invalid {
                UIApplication.shared.endBackgroundTask(self.backgroundTask)
                self.backgroundTask = .invalid
                self.metrics.noteBackgroundTaskEnded()
            }
        }
    }

    // MARK: Listener

    /// Whether peer-to-peer (AWDL) link technologies are offered. True in
    /// production. Loopback tests set it false: the simulator has no AWDL
    /// interface, and with it on, loopback connects stall in .waiting
    /// (EADDRNOTAVAIL) or take seconds to fall back (CI-diagnosed).
    var peerToPeerEnabled = true

    /// Test seam: the port the listener bound (nil when not listening).
    var listeningPort: NWEndpoint.Port? {
        // Same 0-until-bound rule as BearyLANPairingSession.listeningEndpoint.
        guard let port = listener?.port, port.rawValue != 0 else { return nil }
        return port
    }

    /// Starts only the listener (no browsing). Used by loopback tests; the
    /// app uses start(), which also browses.
    func startListenerOnly() {
        Self.queue.async { [weak self] in
            self?.startListenerIfPaired()
        }
    }

    private func startListenerIfPaired() {
        let paired = pairingManager.pairedDevices(accountId: accountId)
        let psks: [(psk: Data, identity: Data)] = paired.compactMap { record in
            guard let psk = record.pskData else { return nil }
            return (psk: psk, identity: Data(record.peerDeviceId.utf8))
        }
        guard !psks.isEmpty else { return }
        let parameters = Self.tlsParameters(psks: psks, includePeerToPeer: peerToPeerEnabled)
        guard let listener = try? NWListener(using: parameters) else { return }
        let txt = NWTXTRecord([
            BearyLANConstants.txtPeerID: pairingManager.localPeerID,
            BearyLANConstants.txtDeviceName: pairingManager.localDeviceName,
            BearyLANConstants.txtProtocolVersion: String(BearyLANConstants.protocolVersion),
        ])
        listener.service = NWListener.Service(
            name: pairingManager.localDeviceName, type: BearyLANConstants.serviceType, txtRecord: txt
        )
        listener.newConnectionHandler = { [weak self] newConnection in
            self?.handleIncoming(newConnection)
        }
        self.listener = listener
        listener.start(queue: Self.queue)
    }

    private func handleIncoming(_ nwConnection: NWConnection) {
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: true)
        lock.lock()
        pendingConnections[ObjectIdentifier(connection)] = connection
        lock.unlock()
        connection.onMessage = { [weak self, weak connection] message in
            guard let self, let connection else { return }
            self.handleIncomingMessage(message, from: connection)
        }
        connection.onMediaPart = { [weak self, weak connection] header, bytes in
            guard let self, let connection else { return }
            self.handleIncomingMediaPart(header: header, bytes: bytes, on: connection)
        }
        connection.onFailed = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let wasCurrent = self.currentConnection === connection
            self.pendingConnections.removeValue(forKey: ObjectIdentifier(connection))
            self.lock.unlock()
            if wasCurrent {
                self.closeCurrentConnection(reason: "peer disconnected")
            }
            connection.close()
        }
        let key = ObjectIdentifier(connection)
        let timeout = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let pending = self.pendingHellos.removeValue(forKey: key) != nil
            self.lock.unlock()
            if pending {
                self.dropPendingConnection(connection)
                connection.close()
            }
        }
        lock.lock()
        pendingHellos[key] = timeout
        lock.unlock()
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.connectTimeoutSeconds, execute: timeout)
        connection.start()
    }

    private func dropPendingConnection(_ connection: BearyLANConnection) {
        lock.lock()
        pendingConnections.removeValue(forKey: ObjectIdentifier(connection))
        lock.unlock()
    }

    // MARK: Browser

    private func startBrowser() {
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: BearyLANConstants.serviceType, domain: nil), using: parameters)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            for result in results {
                self.lock.lock()
                let connected = self.currentConnection != nil
                let key = result.endpoint.debugDescription
                let tried = self.attemptedEndpoints.contains(key)
                if !connected, !tried {
                    self.attemptedEndpoints.insert(key)
                }
                self.lock.unlock()
                if connected || tried { continue }
                self.connect(to: result.endpoint)
            }
        }
        self.browser = browser
        browser.start(queue: Self.queue)
    }

    /// Stops browsing the moment a connection is up (TN3213).
    private func stopBrowser() {
        browser?.cancel()
        browser = nil
    }

    // MARK: Outgoing connections

    /// Connects to a discovered endpoint, trying each stored PSK in turn
    /// (the peer's identity is confirmed in the hello exchange, since
    /// NWBrowser does not surface TXT records).
    func connect(to endpoint: NWEndpoint) {
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            guard self.currentConnection == nil else {
                self.lock.unlock()
                return
            }
            let paired = self.pairingManager.pairedDevices(accountId: self.accountId)
            self.lock.unlock()
            self.tryPSKs(paired, endpoint: endpoint, index: 0)
        }
    }

    /// Direct-connect primitive (loopback tests + pairing join path): one
    /// PSK, one peer. The hello exchange validates the peer before the
    /// connection is adopted.
    func connect(
        to endpoint: NWEndpoint,
        psk: Data,
        peerDeviceId: String,
        completion: @escaping (Result<BearyLANConnection, APIError>) -> Void
    ) {
        let parameters = Self.tlsParameters(
            psk: psk, identity: Data(pairingManager.localPeerID.utf8),
            includePeerToPeer: peerToPeerEnabled
        )
        let nwConnection = NWConnection(to: endpoint, using: parameters)
        attemptConnection(nwConnection, expectedPeerDeviceId: peerDeviceId, completion: completion)
    }

    private func tryPSKs(_ paired: [BearyLANPairedDevice], endpoint: NWEndpoint, index: Int) {
        guard index < paired.count else { return }
        guard let psk = paired[index].pskData else {
            tryPSKs(paired, endpoint: endpoint, index: index + 1)
            return
        }
        connect(to: endpoint, psk: psk, peerDeviceId: paired[index].peerDeviceId) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                // Adopted inside attemptConnection; nothing more to do.
                break
            case .failure:
                self.tryPSKs(paired, endpoint: endpoint, index: index + 1)
            }
        }
    }

    private func attemptConnection(
        _ nwConnection: NWConnection,
        expectedPeerDeviceId: String,
        completion: @escaping (Result<BearyLANConnection, APIError>) -> Void
    ) {
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: false)
        lock.lock()
        pendingOutgoing[ObjectIdentifier(connection)] = connection
        lock.unlock()
        var done = false
        let completeOnce: (Result<BearyLANConnection, APIError>) -> Void = { [weak self] result in
            guard !done else { return }
            done = true
            if let self {
                self.lock.lock()
                self.pendingOutgoing.removeValue(forKey: ObjectIdentifier(connection))
                self.lock.unlock()
            }
            completion(result)
        }
        connection.onReady = { [weak self, weak connection] in
            guard let self, let connection else { return }
            let hello = BearyLANMessage(
                id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: Self.opHello,
                payload: [
                    "peerDeviceId": self.pairingManager.localPeerID,
                    "peerDeviceName": self.pairingManager.localDeviceName,
                    "accountId": self.accountId,
                    "proto": BearyLANConstants.protocolVersion,
                ]
            )
            connection.request(hello) { result in
                switch result {
                case .success(let reply):
                    guard let payload = reply.payload,
                          let peerDeviceId = payload["peerDeviceId"] as? String,
                          let peerAccountId = payload["accountId"] as? Int,
                          let proto = payload["proto"] as? Int,
                          peerDeviceId == expectedPeerDeviceId,
                          peerAccountId == self.accountId,
                          proto == BearyLANConstants.protocolVersion else {
                        connection.close()
                        completeOnce(.failure(.unauthorized))
                        return
                    }
                    // Adopt first, then report: adoption swaps onFailed to
                    // the disconnect handler, and completeOnce guards the
                    // caller against a failure racing in between. (Adoption
                    // must precede the success report: isAvailable reads
                    // currentConnection, so reporting first lets a caller
                    // observe success while the client still looks
                    // unavailable — testLoopbackFetchEntriesIntoRealMergePath
                    // failed exactly that way on a loaded runner.)
                    self.adoptConnection(
                        connection, peerDeviceId: peerDeviceId,
                        peerDeviceName: payload["peerDeviceName"] as? String
                    )
                    completeOnce(.success(connection))
                case .failure(let error):
                    connection.close()
                    completeOnce(.failure(error))
                }
            }
        }
        connection.onFailed = {
            completeOnce(.failure(.network(URLError(.notConnectedToInternet))))
        }
        connection.onMessage = { [weak self, weak connection] message in
            guard let self, let connection else { return }
            self.handleIncomingMessage(message, from: connection)
        }
        connection.onMediaPart = { [weak self, weak connection] header, bytes in
            guard let self, let connection else { return }
            self.handleIncomingMediaPart(header: header, bytes: bytes, on: connection)
        }
        connection.start()
        Self.queue.asyncAfter(deadline: .now() + BearyLANConstants.connectTimeoutSeconds) { [weak connection] in
            guard let connection else { return }
            if !done {
                connection.close()
                completeOnce(.failure(.network(URLError(.timedOut))))
            }
        }
    }

    private func adoptConnection(_ connection: BearyLANConnection, peerDeviceId: String, peerDeviceName: String?) {
        lock.lock()
        currentConnection = connection
        let peer = PeerInfo(
            peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
            interfaceDescription: connection.currentInterfaceDescription
        )
        currentPeer = peer
        lock.unlock()
        stopBrowser()
        metrics.noteSessionStarted(
            direction: "outgoing", peerID: peerDeviceId, peerName: peerDeviceName,
            interfaceDescription: peer.interfaceDescription
        )
        connection.onFailed = { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.lock.lock()
            let wasCurrent = self.currentConnection === connection
            self.lock.unlock()
            if wasCurrent {
                self.closeCurrentConnection(reason: "peer disconnected")
            }
        }
        onAvailabilityChanged?(true)
        onPeerConnected?(peer)
    }

    private func closeCurrentConnection(reason: String) {
        lock.lock()
        let connection = currentConnection
        let peer = currentPeer
        currentConnection = nil
        currentPeer = nil
        attemptedEndpoints.removeAll()
        lock.unlock()
        connection?.close()
        if peer != nil {
            metrics.noteSessionEnded(reason: reason)
            onAvailabilityChanged?(false)
            onPeerDisconnected?(reason)
        }
        // Resume browsing so the peer is found again next foreground.
        Self.queue.async { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let shouldRun = self.started
            self.lock.unlock()
            if shouldRun, self.browser == nil {
                self.startBrowser()
            }
        }
    }

    // MARK: Incoming messages (server side)

    private func handleIncomingMessage(_ message: BearyLANMessage, from connection: BearyLANConnection) {
        if message.kind == BearyLANMessage.Kind.request, message.op == Self.opHello {
            guard let payload = message.payload,
                  let peerDeviceId = payload["peerDeviceId"] as? String,
                  let peerAccountId = payload["accountId"] as? Int,
                  let proto = payload["proto"] as? Int,
                  proto == BearyLANConstants.protocolVersion,
                  pairingManager.isPairingValid(accountId: accountId, peerDeviceId: peerDeviceId, peerAccountId: peerAccountId) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                dropPendingConnection(connection)
                connection.close()
                return
            }
            let key = ObjectIdentifier(connection)
            lock.lock()
            pendingHellos.removeValue(forKey: key)?.cancel()
            pendingConnections.removeValue(forKey: key)
            let alreadyConnected = currentConnection != nil
            lock.unlock()
            reply(to: message, payload: [
                "peerDeviceId": pairingManager.localPeerID,
                "peerDeviceName": pairingManager.localDeviceName,
                "accountId": accountId,
                "proto": BearyLANConstants.protocolVersion,
            ], errorCode: nil, on: connection)
            guard !alreadyConnected else {
                // A second peer connected while one is live: answer the hello
                // (so it knows we are here) but do not adopt it. Close after
                // a beat so the reply flushes first.
                Self.queue.asyncAfter(deadline: .now() + 1) {
                    connection.close()
                }
                return
            }
            let peerDeviceName = payload["peerDeviceName"] as? String
            lock.lock()
            currentConnection = connection
            let peer = PeerInfo(
                peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
                interfaceDescription: connection.currentInterfaceDescription
            )
            currentPeer = peer
            lock.unlock()
            stopBrowser()
            metrics.noteSessionStarted(
                direction: "incoming", peerID: peerDeviceId, peerName: peerDeviceName,
                interfaceDescription: peer.interfaceDescription
            )
            onAvailabilityChanged?(true)
            onPeerConnected?(peer)
            return
        }
        guard message.kind == BearyLANMessage.Kind.request, let op = message.op else { return }
        let payload = message.payload ?? [:]
        switch op {
        case Self.opFetchEntries:
            let scope = scopeFromRaw(payload["scope"] as? String)
            peerServer.serveFetchEntries(
                scope: scope, limit: payload["limit"] as? Int ?? BearySyncTransportDefaults.pageLimit,
                before: payload["before"] as? Int, beforeId: payload["beforeId"] as? String
            ) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let list):
                    guard let dicts = BearyLANJSON.array(from: list.entries ?? []) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["entries": dicts], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveFetchEntry(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let entry):
                    self.reply(to: message, payload: BearyLANJSON.dictionary(from: entry), errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opFetchTrash:
            peerServer.serveFetchTrash(before: payload["before"] as? String, beforeId: payload["beforeId"] as? String) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let page):
                    guard let dicts = BearyLANJSON.array(from: page.items) else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    self.reply(to: message, payload: ["items": dicts, "has_more": page.hasMore], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opPublishEntry:
            peerServer.servePublishEntry(body: payload) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let response):
                    guard let id = response.id else {
                        self.reply(to: message, payload: nil, errorCode: "failed", on: connection)
                        return
                    }
                    var payload: [String: Any] = ["id": id]
                    if let publishAt = response.publishAt { payload["publish_at"] = publishAt }
                    self.reply(to: message, payload: payload, errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opUpdateEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveUpdateEntry(id: id, body: payload) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opDeleteEntry:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.serveDeleteEntry(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opPurgeTrash:
            guard let id = payload["id"] as? String else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            peerServer.servePurgeTrash(id: id) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.reply(to: message, payload: [:], errorCode: nil, on: connection)
                case .failure(let error):
                    self.reply(to: message, payload: nil, errorCode: Self.errorCode(for: error), on: connection)
                }
            }
        case Self.opMediaInit:
            guard let mediaStore,
                  let replyPayload = mediaStore.handleInit(payload: payload) else {
                reply(to: message, payload: nil, errorCode: "failed", on: connection)
                return
            }
            reply(to: message, payload: replyPayload, errorCode: nil, on: connection)
        case Self.opMediaComplete:
            guard let mediaStore,
                  let replyPayload = mediaStore.handleComplete(payload: payload) else {
                reply(to: message, payload: nil, errorCode: "mismatch", on: connection)
                return
            }
            reply(to: message, payload: replyPayload, errorCode: nil, on: connection)
        case Self.opMediaAbort:
            if let uploadId = payload["uploadId"] as? String {
                mediaStore?.handleAbort(uploadId: uploadId)
            }
            reply(to: message, payload: [:], errorCode: nil, on: connection)
        default:
            reply(to: message, payload: nil, errorCode: "unknown-op", on: connection)
        }
    }

    private func handleIncomingMediaPart(header: BearyLANMediaPartHeader, bytes: Data, on connection: BearyLANConnection) {
        guard let mediaStore else { return }
        if let sha = mediaStore.handlePart(header: header, bytes: bytes) {
            metrics.noteChunk(uploadId: header.uploadId, offset: header.offset, bytes: bytes.count, hashOK: true)
            let ack = BearyLANMessage(
                id: "\(header.uploadId):\(header.partNumber)",
                kind: BearyLANMessage.Kind.response, op: Self.opMediaPartAck,
                payload: ["partNumber": header.partNumber, "sha256": sha]
            )
            connection.sendMessage(ack)
        } else {
            metrics.noteChunk(uploadId: header.uploadId, offset: header.offset, bytes: bytes.count, hashOK: false)
            let ack = BearyLANMessage(
                id: "\(header.uploadId):\(header.partNumber)",
                kind: BearyLANMessage.Kind.response, op: Self.opMediaPartAck,
                payload: ["partNumber": header.partNumber], errorCode: "mismatch"
            )
            connection.sendMessage(ack)
        }
    }

    private func reply(to request: BearyLANMessage, payload: [String: Any]?, errorCode: String?, on connection: BearyLANConnection) {
        let response = BearyLANMessage(
            id: request.id, kind: BearyLANMessage.Kind.response,
            op: nil, payload: payload, errorCode: errorCode
        )
        connection.sendMessage(response)
    }

    private func scopeFromRaw(_ raw: String?) -> BearyAPI.Scope {
        switch raw {
        case "mine": return .mine
        case "saved": return .saved
        case "liked": return .liked
        case "mailbox": return .mailbox
        // Deleted social scopes (plaza/delivered/friends/following) fall through to .timeline.
        default: return .timeline
        }
    }

    // MARK: BearySyncTransport

    private func liveConnection() -> BearyLANConnection? {
        lock.lock()
        defer { lock.unlock() }
        return currentConnection
    }

    private func sendRequest(
        op: String, payload: [String: Any],
        completion: @escaping (Result<BearyLANMessage, APIError>) -> Void
    ) {
        guard let connection = liveConnection() else {
            completion(.failure(.network(URLError(.notConnectedToInternet))))
            return
        }
        let message = BearyLANMessage(
            id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: op, payload: payload
        )
        connection.request(message, completion: completion)
    }

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // LAN serves the local store: the cloud-only knobs (since/vis/
        // forceRefresh) have no LAN meaning and are ignored here; the sync
        // loop pages with before/beforeId exactly as against the cloud.
        var payload: [String: Any] = ["scope": scope.rawValue, "limit": limit]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        sendRequest(op: Self.opFetchEntries, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard let list = reply.decodePayload(EntryList.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntries reply does not decode")))))
                    return
                }
                completion(.success(list))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        sendRequest(op: Self.opFetchEntry, payload: ["id": id]) { result in
            switch result {
            case .success(let reply):
                guard let entry = reply.decodePayload(Entry.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchEntry reply does not decode")))))
                    return
                }
                completion(.success(entry))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        var payload: [String: Any] = [:]
        if let before { payload["before"] = before }
        if let beforeId { payload["beforeId"] = beforeId }
        sendRequest(op: Self.opFetchTrash, payload: payload) { result in
            switch result {
            case .success(let reply):
                guard let page = reply.decodePayload(TrashPage.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN fetchTrash reply does not decode")))))
                    return
                }
                completion(.success(page))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        let body = BearyLANPublishBody.publish(
            content: content, images: images, weather: weather, quoteId: quoteId,
            published: published, mentionedUserId: mentionedUserId, title: title,
            clientReq: clientReq, locationName: locationName,
            locationDistrict: locationDistrict, locationLatitude: locationLatitude,
            locationLongitude: locationLongitude, locationCountry: locationCountry,
            locationRegion: locationRegion, locationCity: locationCity,
            locationStreet: locationStreet, temperature: temperature,
            liveVideos: liveVideos, visibility: visibility, tags: tags,
            date: date, timeZoneName: timeZoneName, video: video, publishQuote: publishQuote
        )
        sendRequest(op: Self.opPublishEntry, payload: body) { result in
            switch result {
            case .success(let reply):
                guard let response = reply.decodePayload(BearyPublishResult.self) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN publishEntry reply does not decode")))))
                    return
                }
                completion(.success(response))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func updateEntry(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let body = BearyLANPublishBody.update(
            id: id, content: content, images: images, weather: weather,
            quoteId: quoteId, title: title, mentionedUserId: mentionedUserId,
            clearMentioned: clearMentioned, locationName: locationName,
            locationDistrict: locationDistrict, clearLocationName: clearLocationName,
            clearLocationDistrict: clearLocationDistrict,
            locationLatitude: locationLatitude, locationLongitude: locationLongitude,
            clearLocationCoords: clearLocationCoords,
            locationCountry: locationCountry, locationRegion: locationRegion,
            locationCity: locationCity, locationStreet: locationStreet,
            clearLocationDetail: clearLocationDetail, temperature: temperature,
            liveVideos: liveVideos, tags: tags,
            baselineUpdatedAt: baselineUpdatedAt, force: force,
            silentImageSwap: silentImageSwap, video: video, clearVideo: clearVideo
        )
        sendRequest(op: Self.opUpdateEntry, payload: body) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opDeleteEntry, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        sendRequest(op: Self.opPurgeTrash, payload: ["id": id]) { result in
            switch result {
            case .success: completion(.success(()))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int, thumbDataUrl: String?,
        videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // Cloud contract is base64 dataUrls; LAN decodes them back to bytes
        // and streams raw. A malformed dataUrl is a caller bug, not a
        // network failure, so it fails fast with .decoding.
        guard let data = Self.dataFromDataURL(dataUrl) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "uploadImage dataUrl is not a base64 data URL")))))
            return nil
        }
        let thumbData = thumbDataUrl.flatMap(Self.dataFromDataURL)
        let liveVideoData = videoDataUrl.flatMap(Self.dataFromDataURL)
        uploadMedia(
            data: data, mimeType: Self.mimeTypeFromDataURL(dataUrl) ?? "image/jpeg",
            width: width, height: height, thumbData: thumbData,
            liveVideoData: liveVideoData, fingerprint: fingerprint,
            progress: uploadProgress, completion: completion
        )
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        let resume = BearyMediaResumeState()
        runMediaSession(
            totalSize: data.count, mimeType: mimeType, width: width, height: height,
            fingerprint: fingerprint, previewData: thumbData,
            readChunk: { offset, length in
                guard offset >= 0, length > 0, offset < data.count else { return nil }
                let end = min(offset + length, data.count)
                return data.subdata(in: offset..<end)
            },
            resume: resume, progress: progress, onResumeState: nil,
            isCancelled: { false }
        ) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let main):
                guard let liveVideoData else {
                    guard let response = BearyLANJSON.decode(BearyUploadResult.self, from: ["key": main.key]) else {
                        completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN upload reply does not decode")))))
                        return
                    }
                    completion(.success(response))
                    return
                }
                // Live video rides a second session; its key is the liveKey.
                self.runMediaSession(
                    totalSize: liveVideoData.count, mimeType: "video/mp4", width: width, height: height,
                    fingerprint: nil, previewData: nil,
                    readChunk: { offset, length in
                        guard offset >= 0, length > 0, offset < liveVideoData.count else { return nil }
                        let end = min(offset + length, liveVideoData.count)
                        return liveVideoData.subdata(in: offset..<end)
                    },
                    resume: BearyMediaResumeState(), progress: nil, onResumeState: nil,
                    isCancelled: { false }
                ) { liveResult in
                    switch liveResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let live):
                        guard let response = BearyLANJSON.decode(BearyUploadResult.self, from: ["key": main.key, "live_key": live.key]) else {
                            completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN live upload reply does not decode")))))
                            return
                        }
                        completion(.success(response))
                    }
                }
            }
        }
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            completion(.failure(.network(URLError(.fileDoesNotExist))))
            return
        }
        runMediaSession(
            totalSize: fileSize, mimeType: mimeType, width: width, height: height,
            fingerprint: nil, previewData: posterData,
            readChunk: { offset, length in
                do {
                    try handle.seek(toOffset: UInt64(offset))
                    return try handle.read(upToCount: length)
                } catch {
                    return nil
                }
            },
            resume: resume, progress: progress, onResumeState: onResumeState,
            isCancelled: isCancelled
        ) { result in
            try? handle.close()
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let uploaded):
                completion(.success(BearyMediaUploadSuccess(key: uploaded.key, posterKey: uploaded.previewKey)))
            }
        }
    }

    // MARK: Chunked media session (init -> part -> complete, resumable)

    /// Runs one chunked upload on the upload queue (NOT the connection queue:
    /// part acks arrive on the connection queue, so blocking this queue on a
    /// semaphore is safe). Mirrors BearyVideoChunkedUpload.upload's flow.
    private func runMediaSession(
        totalSize: Int, mimeType: String, width: Int, height: Int,
        fingerprint: String?, previewData: Data?,
        readChunk: @escaping (Int, Int) -> Data?,
        resume: BearyMediaResumeState,
        progress: ((Int64, Int64) -> Void)?,
        onResumeState: ((BearyMediaResumeState) -> Void)?,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<(key: String, previewKey: String?), APIError>) -> Void
    ) {
        uploadQueue.async { [weak self] in
            guard let self else { return }
            guard let connection = self.liveConnection() else {
                completion(.failure(.network(URLError(.notConnectedToInternet))))
                return
            }
            var state = resume
            let isResume = state.uploadId != nil
            let uploadId = state.uploadId ?? UUID().uuidString
            // init (fresh or resume): the server answers with the next part
            // index and the confirmed etags for this uploadId.
            var initPayload: [String: Any] = [
                "uploadId": uploadId,
                "totalSize": totalSize,
                "partSize": BearyLANConstants.mediaPartBytes,
                "mimeType": mimeType,
                "width": width,
                "height": height,
            ]
            if let fingerprint { initPayload["fingerprint"] = fingerprint }
            if !isResume, let previewData {
                initPayload["previewBase64"] = previewData.base64EncodedString()
            }
            guard !isCancelled() else {
                completion(.failure(.cancelled))
                return
            }
            let initResult = self.sendRequestSync(connection: connection, op: Self.opMediaInit, payload: initPayload)
            switch initResult {
            case .failure(let error):
                if case .http(404, _) = error {
                    // Unknown session (peer restarted): start over fresh.
                    self.runMediaSession(
                        totalSize: totalSize, mimeType: mimeType, width: width, height: height,
                        fingerprint: fingerprint, previewData: previewData, readChunk: readChunk,
                        resume: BearyMediaResumeState(), progress: progress,
                        onResumeState: onResumeState, isCancelled: isCancelled, completion: completion
                    )
                    return
                }
                completion(.failure(error))
                return
            case .success(let reply):
                guard let payload = reply.payload,
                      let serverUploadId = payload["uploadId"] as? String,
                      let nextPartIndex = payload["nextPartIndex"] as? Int,
                      let partSize = payload["partSize"] as? Int,
                      let totalParts = payload["totalParts"] as? Int,
                      partSize > 0, totalParts > 0 else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-init reply does not decode")))))
                    return
                }
                state.uploadId = serverUploadId
                state.partSize = partSize
                state.totalParts = totalParts
                state.nextPartIndex = nextPartIndex
                if let confirmed = payload["confirmed"] as? [String: String] {
                    for (key, sha) in confirmed {
                        if let number = Int(key) {
                            state.etags[number] = sha
                        }
                    }
                }
                if isResume {
                    self.metrics.noteResume(
                        uploadId: serverUploadId,
                        fromOffset: resume.nextPartIndex * resume.partSize,
                        toOffset: nextPartIndex * partSize
                    )
                }
                onResumeState?(state)
            }
            guard let confirmedUploadId = state.uploadId,
                  state.partSize > 0, state.totalParts > 0 else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-init left no session")))))
                return
            }
            let total = Int64(totalSize)
            // Parts in order; each confirmed before the next is sent.
            while state.nextPartIndex < state.totalParts {
                guard !isCancelled() else {
                    // No abort: the server session stays so the next
                    // foreground resumes from nextPartIndex.
                    completion(.failure(.cancelled))
                    return
                }
                let index = state.nextPartIndex
                let partNumber = index + 1
                let offset = index * state.partSize
                let length = min(state.partSize, totalSize - offset)
                guard length > 0, let chunk = readChunk(offset, length) else {
                    completion(.failure(.network(URLError(.fileDoesNotExist))))
                    return
                }
                let sha = BearyCrypto.sha256Hex(chunk)
                let header = BearyLANMediaPartHeader(
                    uploadId: confirmedUploadId, partNumber: partNumber,
                    offset: offset, length: length, sha256: sha
                )
                var partOK = false
                var lastError: APIError?
                for attempt in 1...BearyLANConstants.maxPartAttempts {
                    guard !isCancelled() else { break }
                    if attempt > 1 {
                        self.metrics.noteRetry(partNumber: partNumber, attempt: attempt)
                        Thread.sleep(forTimeInterval: 1)
                    }
                    let ack = self.sendPartSync(connection: connection, header: header, chunk: chunk)
                    switch ack {
                    case .success(let ackSha):
                        if ackSha == sha {
                            partOK = true
                        } else {
                            lastError = .http(400, nil)
                        }
                    case .failure(let error):
                        // "mismatch" (400) means the bytes arrived corrupted:
                        // re-read and resend the same part. Network errors
                        // retry too; anything else fails fast.
                        switch error {
                        case .http(400, _), .network:
                            lastError = error
                        case .cancelled:
                            lastError = error
                            break
                        default:
                            lastError = error
                        }
                        if case .cancelled = error { break }
                        if case .http(let status, _) = error, status != 400 {
                            // Non-retryable HTTP error (e.g. unknown-upload
                            // 404): do not burn the remaining attempts.
                            if status == 404 {
                                completion(.failure(error))
                                return
                            }
                        }
                    }
                    if partOK { break }
                    if case .cancelled = lastError { break }
                }
                guard !isCancelled() else {
                    completion(.failure(.cancelled))
                    return
                }
                guard partOK else {
                    completion(.failure(lastError ?? .network(URLError(.timedOut))))
                    return
                }
                state.etags[partNumber] = sha
                state.nextPartIndex += 1
                onResumeState?(state)
                progress?(min(total, Int64(state.nextPartIndex * state.partSize)), total)
            }
            // Complete: hand the etags back for the server to verify.
            guard !isCancelled() else {
                completion(.failure(.cancelled))
                return
            }
            let parts = state.etags.sorted(by: { $0.key < $1.key })
                .map { ["partNumber": $0.key, "sha256": $0.value] as [String: Any] }
            guard parts.count == state.totalParts else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media parts incomplete at complete")))))
                return
            }
            let completeResult = self.sendRequestSync(
                connection: connection, op: Self.opMediaComplete,
                payload: ["uploadId": confirmedUploadId, "parts": parts]
            )
            switch completeResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let reply):
                guard let payload = reply.payload,
                      let key = payload["key"] as? String else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(DecodingError.Context(codingPath: [], debugDescription: "LAN media-complete reply does not decode")))))
                    return
                }
                completion(.success((key: key, previewKey: payload["previewKey"] as? String)))
            }
        }
    }

    /// Synchronous request wrapper for the upload queue: blocks the upload
    /// queue (never the connection queue) until the response arrives.
    private func sendRequestSync(
        connection: BearyLANConnection, op: String, payload: [String: Any]
    ) -> Result<BearyLANMessage, APIError> {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<BearyLANMessage, APIError>?
        let message = BearyLANMessage(
            id: UUID().uuidString, kind: BearyLANMessage.Kind.request, op: op, payload: payload
        )
        connection.request(message) { outcome in
            result = outcome
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + BearyLANConstants.partTimeoutSeconds)
        return result ?? .failure(.network(URLError(.timedOut)))
    }

    /// Sends one part and waits for its ack (upload queue only).
    private func sendPartSync(
        connection: BearyLANConnection, header: BearyLANMediaPartHeader, chunk: Data
    ) -> Result<String, APIError> {
        let semaphore = DispatchSemaphore(value: 0)
        var result: Result<String, APIError>?
        connection.awaitPartAck(uploadId: header.uploadId, partNumber: header.partNumber) { outcome in
            result = outcome
            semaphore.signal()
        }
        connection.sendMediaPart(header: header, bytes: chunk)
        // Wait for the ack itself, which only arrives after the part was
        // sent. If the send failed outright the ack times out and the caller
        // retries.
        _ = semaphore.wait(timeout: .now() + BearyLANConstants.partTimeoutSeconds)
        return result ?? .failure(.network(URLError(.timedOut)))
    }

    // MARK: dataURL helpers (cloud uploadImage contract)

    static func dataFromDataURL(_ dataUrl: String) -> Data? {
        guard let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let base64 = String(dataUrl[dataUrl.index(after: comma)...])
        return Data(base64Encoded: base64)
    }

    static func mimeTypeFromDataURL(_ dataUrl: String) -> String? {
        guard dataUrl.hasPrefix("data:") else { return nil }
        let rest = dataUrl.dropFirst("data:".count)
        guard let semicolon = rest.firstIndex(of: ";") else { return nil }
        return String(rest[..<semicolon])
    }
}
