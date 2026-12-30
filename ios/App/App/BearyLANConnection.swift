import CryptoKit
import Foundation
import Network
import Security
import UIKit

// O-2 拆分：单连接（帧化、请求／响应）（自 BearyLANSync.swift 纯搬移，零行为变化）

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

    private let queue = BearyLANSync.queue
    private var decoder = BearyLANFrameDecoder()
    private var pendingRequests: [String: (completion: (Result<BearyLANMessage, APIError>) -> Void, timeout: DispatchWorkItem)] = [:]
    private var pendingPartAcks: [String: (token: UUID, completion: (Result<String, APIError>) -> Void)] = [:]
    // v1 replies carry no attempt nonce. Never reassign an uncertain wire
    // key on this socket, even after another media-init or a late reply.
    private var retiredPartKeys: Set<String> = []
    #if DEBUG
    // Accessed only by the serial upload queue in the loopback fixture.
    var testPartTimeout: TimeInterval?
    var testBeforeProfileMutation: (() -> Void)?
    #endif
    private let lock = NSLock()
    private var closed = false
    private var readyFired = false
    private var failedFired = false
    /// Only the metrics lifecycle; network callbacks keep their old order.
    private var metricsTerminalClaimed = false
    private var sampler: DispatchSourceTimer?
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
        case .failed(let error):
            failConnection(with: Self.apiError(for: error))
        case .cancelled:
            failConnection()
        case .waiting(let error):
            // A TLS handshake failure (wrong PSK -> bad MAC) lands here,
            // not in .failed: Network.framework parks the connection and
            // would retry a handshake that can never succeed with the same
            // key. Fail fast instead of hanging until a higher timeout.
            // A .waiting with a path error stays retryable (transient).
            // TLS 失败是配对问题不是断网：分类 auth，文案说
            // 重新配对，不再全归 cancelled 通用失败。
            if case .tls = error {
                failConnection(with: .authFailure(reason: "lan-pairing",
                                                  message: nil))
            }
        default:
            break
        }
    }

    /// NWError 分类：TLS 是配对问题、POSIX 连接类是对方
    /// 不可达、取消是取消；不再一律 .cancelled 让同步条
    /// 只剩通用失败。
    private static func apiError(for error: NWError) -> APIError {
        switch error {
        case .tls:
            return .authFailure(reason: "lan-pairing", message: nil)
        case .posix(let code):
            if code == .ECANCELED { return .cancelled }
            if code == .ETIMEDOUT { return .network(URLError(.timedOut)) }
            return .network(URLError(.cannotConnectToHost))
        case .dns:
            return .network(URLError(.cannotFindHost))
        @unknown default:
            return .network(URLError(.unknown))
        }
    }

    /// Shared failure path for .failed / .cancelled / fatal .waiting.
    /// Idempotent: whichever terminal state arrives first wins.
    private func failConnection(with error: APIError = .cancelled) {
        // A pending business completion can reenter close. Claim the log
        // terminal first, without moving any external callback under lock.
        lock.lock()
        claimMetricsTerminalLocked(reason: "peer disconnected")
        lock.unlock()
        failAllPending(with: error)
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
        // A contentProcessed error can drain waiters before the socket closes.
        retiredPartKeys.formUnion(acks.keys)
        pendingPartAcks.removeAll()
        lock.unlock()
        for (_, pending) in requests {
            pending.timeout.cancel()
            pending.completion(.failure(error))
        }
        for (_, pending) in acks {
            pending.completion(.failure(error))
        }
    }

    // MARK: Sending

    func sendMessage(_ message: BearyLANMessage, requestTimer: DispatchWorkItem? = nil, completion: ((Bool) -> Void)? = nil) {
        guard let data = message.encode() else {
            completion?(false)
            return
        }
        let operation = message.op
        sendFrame(.json(data), admission: message.submission, messageID: message.id,
                  requestTimer: requestTimer) { ok in
            if !ok {
                // Never log remote operation strings, request IDs or payloads.
                switch operation {
                case BearyLANSync.opSyncBookmarks: BearyLog.debug(tag: "BearyLAN", message: "bookmark send failed")
                case BearyLANSync.opSyncProfileAssets: BearyLog.debug(tag: "BearyLAN", message: "profile send failed")
                case BearyLANSync.opSyncAttachments: BearyLog.debug(tag: "BearyLAN", message: "attachment send failed")
                case BearyLANSync.opSyncBooks: BearyLog.debug(tag: "BearyLAN", message: "book send failed")
                default: break
                }
            }
            completion?(ok)
        }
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
        sendMessage(message, requestTimer: timeoutItem) { [weak self] ok in
            guard let self else { return }
            if !ok {
                self.lock.lock()
                guard self.pendingRequests[message.id]?.timeout === timeoutItem else { self.lock.unlock(); return }
                let pending = self.pendingRequests.removeValue(forKey: message.id)
                self.lock.unlock()
                pending?.timeout.cancel()
                pending?.completion(.failure(.network(URLError(.notConnectedToInternet))))
            }
        }
    }

    @discardableResult
    func sendMediaPart(header: BearyLANMediaPartHeader, bytes: Data, admission: BearyLANMessage.Submission? = nil, completion: ((Bool) -> Void)? = nil) -> Bool {
        guard let headerData = try? JSONSerialization.data(withJSONObject: header.dictionary) else {
            completion?(false)
            return false
        }
        return sendFrame(.mediaPart(header: headerData, bytes: bytes), admission: admission, completion: completion)
    }

    func partRetired(uploadId: String, partNumber: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return retiredPartKeys.contains("\(uploadId):\(partNumber)")
    }

    /// Register before sending. The serial upload queue owns the only deadline.
    /// Discard is for unsent frames. Submitted timeouts must expire the key.
    func registerPartAck(
        uploadId: String,
        partNumber: Int,
        completion: @escaping (Result<String, APIError>) -> Void
    ) -> (() -> Void)? {
        registerPartAttempt(uploadId: uploadId, partNumber: partNumber, completion: completion)?.discard
    }

    func registerPartAttempt(
        uploadId: String, partNumber: Int,
        completion: @escaping (Result<String, APIError>) -> Void
    ) -> (discard: () -> Void, reject: () -> Void, expire: () -> Void)? {
        let key = "\(uploadId):\(partNumber)"
        let token = UUID()
        lock.lock()
        defer { lock.unlock() }
        guard !closed, !failedFired, !retiredPartKeys.contains(key), pendingPartAcks[key] == nil else { return nil }
        pendingPartAcks[key] = (token, completion)
        let remove = { [weak self] (expire: Bool) -> Bool in
            guard let self else { return false }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.pendingPartAcks[key]?.token == token else { return false }
            if expire { self.retiredPartKeys.insert(key) }
            self.pendingPartAcks[key] = nil
            return true
        }
        return ({ _ = remove(false) },
                { if remove(false) { completion(.failure(.cancelled)) } },
                { _ = remove(true) })
    }

    @discardableResult
    private func sendFrame(_ frame: BearyLANFrame, admission: BearyLANMessage.Submission? = nil,
                           messageID: String? = nil, requestTimer: DispatchWorkItem? = nil,
                           completion: ((Bool) -> Void)?) -> Bool {
        let data = BearyLANFrameCodec.encode(frame)
        return submitFrame(data, admission: admission, messageID: messageID, requestTimer: requestTimer,
                           deadline: .now() + .milliseconds(250), attempt: 0, completion: completion)
    }

    // Defer only unsent JSON on table contention. Never sleep with the
    // transport lifetime held. Binary parts require synchronous admission.
    private func submitFrame(_ data: Data, admission: BearyLANMessage.Submission?, messageID: String?,
                             requestTimer: DispatchWorkItem?, deadline: DispatchTime, attempt: Int,
                             completion: ((Bool) -> Void)?) -> Bool {
        var sent = false
        let submit = { [self] in
            lock.lock()
            defer { lock.unlock() }
            guard !closed, !failedFired else { return }
            if let requestTimer, let messageID,
               pendingRequests[messageID]?.timeout !== requestTimer { return }
            if attempt > 0 && DispatchTime.now() >= deadline { return }
            nwConnection.send(content: data, completion: .contentProcessed { [weak self] error in
                if error != nil {
                    self?.failAllPending(with: .network(URLError(.notConnectedToInternet)))
                }
                completion?(error == nil)
            })
            sent = true
            metrics.noteBytesSent(data.count)
        }
        var busy = false
        if let admission {
            _ = admission.attempt(submit, { busy = true })
        } else { submit() }
        if sent { return true }
        if busy, messageID != nil, attempt < 12, DispatchTime.now() < deadline {
            queue.asyncAfter(deadline: .now() + .milliseconds(min(25, 2 << min(attempt, 4)))) { [weak self] in
                guard let self else { completion?(false); return }
                _ = self.submitFrame(data, admission: admission, messageID: messageID, requestTimer: requestTimer,
                                     deadline: deadline, attempt: attempt + 1, completion: completion)
            }
            return false
        }
        BearyLog.debug(tag: "BearyLAN", message: busy ? "submission busy limit" : "submission retired")
        completion?(false)
        return false
    }

    // MARK: Receiving

    private func receiveNext() {
        nwConnection.receive(minimumIncompleteLength: 1, maximumLength: BearyLANConstants.maxFrameBytes) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lock.lock()
                self.metrics.noteBytesReceived(data.count)
                self.lock.unlock()
                let frames = self.decoder.append(data)
                for frame in frames {
                    self.dispatchFrame(frame)
                }
                if self.decoder.isCorrupt {
                    self.close()
                    return
                }
            }
            // A peer that hangs up gracefully (FIN) never moves the
            // connection out of .ready: the receive just completes with
            // isComplete. Surface that as a failure like .failed does --
            // the pairing display side counts a wrong-code joiner (which
            // hangs up without confirming) only when this fires, and a
            // sync peer that goes away must end its session the same way.
            if error != nil || isComplete {
                // 对方断开／接收出错是连接丢失，不是本端取消：
                // 文案说无法连接，用户查对方设备与网络。
                self.failConnection(with: error.map { Self.apiError(for: $0) }
                    ?? .network(URLError(.networkConnectionLost)))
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
                    // Keep unsupported-op distinct from a protocol mismatch on legacy peers.
                    let failure: APIError = errorCode == "unknown-op"
                        ? .http(400, "unknown-op") : BearyLANSync.apiError(for: errorCode)
                    pending.completion(.failure(failure))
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
            defer { self.lock.unlock() }
            // The terminal claim, exact byte snapshot and log admission
            // share this lock. A late timer cannot publish after terminal.
            guard !self.metricsTerminalClaimed,
                  let sample = self.metrics.takeThroughputSample(),
                  sample.sent > 0 || sample.received > 0 else { return }
            self.metrics.noteThroughputSample(sentBytes: sample.sent, receivedBytes: sample.received)
        }
        lock.lock()
        guard !metricsTerminalClaimed, sampler == nil else {
            lock.unlock()
            // Balance the still-suspended source before releasing it.
            timer.cancel()
            timer.resume()
            return
        }
        sampler = timer
        timer.resume()
        lock.unlock()
    }

    private func stopSampler() {
        lock.lock()
        let timer = sampler
        sampler = nil
        lock.unlock()
        timer?.cancel()
    }

    // MARK: Teardown

    func noteAdoptedSession(direction: String, peerID: String, peerName: String?, interfaceDescription: String?) {
        lock.lock()
        defer { lock.unlock() }
        // Finish/close marks the connection terminal under this same lock;
        // a delayed adoption cannot mint a session in the intervening gap.
        guard !closed, !failedFired, !metricsTerminalClaimed else { return }
        metrics.noteSessionStarted(direction: direction, peerID: peerID, peerName: peerName,
                                   interfaceDescription: interfaceDescription)
    }

    /// Called only with the connection lock. All metric operations take
    /// connection -> metrics, never the reverse. Logging is the existing
    /// non-callback os.Logger path; pending business callbacks stay outside.
    private func claimMetricsTerminalLocked(reason: String) {
        guard !metricsTerminalClaimed else { return }
        metricsTerminalClaimed = true
        metrics.noteSessionEnded(reason: reason)
    }

    func close(metricsReason: String = "peer disconnected") {
        lock.lock()
        guard !closed else {
            lock.unlock()
            return
        }
        closed = true
        claimMetricsTerminalLocked(reason: metricsReason)
        lock.unlock()
        stopSampler()
        failAllPending(with: .cancelled)
        nwConnection.cancel()
    }
}
