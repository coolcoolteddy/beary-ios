import CryptoKit
import Foundation
import Network
import UIKit

// 实时编辑轻版（2026-12-22 Li 定，排 154 之后）：同账号已配对设备
// 打开同一篇自动连接、逐字实时同步。复用局域网扫码配对的 PSK
// （BearyLANPairingManager），不新增配对步骤；会话内逐字操作带
// 左邻锚点（简化 RGA），不改存储格式、不做永久 CRDT；断线靠
// 现有同步与冲突副本兜底。上锁/暗格不参与：调用方不启动会话，
// 本文件不发任何发现流量。独立附件与标题不实时，只同步正文；正文内嵌
// 心情/GIF 以 [mood:]/[gif:] 记号形态随正文同步（种子/本地差分/远端
// 回填都走编辑器记号口径，绝不传 textView.text 的 U+FFFC 占位）。
// 最多 2 台：已有对端时新连接直接拒绝。

struct BearyRealtimeMessage: Codable {
    var kind: String // hello / ready / ops / cursor / bye
    var peerId: String?
    var diaryHash: String?
    var nonce: String?
    var proof: String?
    var textHash: String?
    var nodes: [BearyRealtimeNode]?
    var cursorAnchor: String?
}

enum BearyRealtimeState {
    case idle
    case unpaired
    case connecting(peerName: String)
    case live(peerName: String)
    case disconnected
}

/// 一次实时编辑会话：监听 + 浏览同服务，已配对且同篇才握手。
/// 广播只带 peer-id，不带日记 id/标题/正文；篇目比对在
/// PSK 证明通过后的加密帧里做 diaryHash。
final class BearyRealtimeEditorSession {
    static let serviceType = "_beary-edit._tcp"

    private let diaryKey: String
    private var replica: BearyRealtimeReplica
    private var initiating = false
    private let queue = DispatchQueue(label: "com.teddyhn.beary.realtime-editor")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection? // local-first: allow same-account LAN realtime editor
    private var sessionKey: SymmetricKey?
    private var sendSeq: UInt64 = 0
    private var receiveBuffer = Data()
    private(set) var peerName: String?
    typealias Scope = BearyRealtimeScope<BearyHandoffDraftTarget>
    let scope: Scope
    private let lifetime: BearyRealtimeLifetime
    var subscription: UUID { lifetime.subscription }
    var delivery: BearyRealtimeDelivery? {
        guard !stopped, let revision = lifetime.current else { return nil }
        return .init(subscription: subscription, revision: revision)
    }

    private var pendingNodes: [BearyRealtimeNode] = []
    private var pendingBytes = 0
    private var readyForOperations = false
    private var stopped: Bool {
        let origin = scope.owner
        return lifetime.current == nil || !origin.isRevisionCurrent
            || BearySyncRouter.lanEpoch != scope.lanEpoch || !BearyLANSyncEnabled.isEnabled
    }

    func accepts(_ revision: UUID) -> Bool {
        !stopped && lifetime.current == revision
    }
    private var lastResults: Set<NWBrowser.Result> = []
    private var retryDelay: TimeInterval = 2

    var onStateChange: ((BearyRealtimeState) -> Void)?
    var onRemoteOperations: ((UUID) -> Void)?
    var onRemoteCursor: ((Int) -> Void)?

    private var diaryHash: String {
        SHA256.hash(data: Data(diaryKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(scope: Scope, initialText: String) {
        self.scope = scope
        self.diaryKey = scope.subject.key
        let tag = String(BearyLANPairingManager.shared.localPeerID.prefix(8))
        let lifetime = BearyRealtimeLifetime()
        self.lifetime = lifetime
        let version = lifetime.localVersion
        self.replica = BearyRealtimeReplica(text: "", tag: tag, version: version)
        queue.async { [weak self] in
            self?.replica = BearyRealtimeReplica(text: initialText, tag: tag, version: version)
        }
    }

    // All callbacks, including the banner, use the originating connection.
    private func deliver(_ action: @escaping (BearyRealtimeEditorSession, UUID) -> Void) {
        guard let revision = lifetime.current else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.accepts(revision) else { return }
            action(self, revision)
        }
    }

    private func report(_ state: BearyRealtimeState) {
        deliver { session, _ in session.onStateChange?(state) }
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            // 没配对过任何设备时发现永远连不上，明确告诉用户，
            // 不再静默无反应（2026-12-23 真机未触发）。
            if BearyLANPairingManager.shared.pairedDevices(accountId: 0).isEmpty {
                BearyLog.debug(tag: "Realtime", message: "start-no-paired-device")
                self.report(.unpaired)
            }
            self.startListener()
            self.startBrowser()
        }
    }

    func stop() {
        // Revoke synchronously. The queued shutdown must outlive the VC's reference.
        guard lifetime.stop() else { return }
        onRemoteOperations = nil
        onStateChange = nil
        onRemoteCursor = nil
        queue.async { [self] in
            connection?.cancel()
            listener?.cancel()
            browser?.cancel()
            connection = nil
            sessionKey = nil
            pendingNodes.removeAll()
        }
    }

    func localTextChanged(_ newText: String, cursorUTF16: Int) {
        guard let version = lifetime.noteInput() else { return }
        let input = BearyRealtimeReplica.Input(version: version, text: newText, cursor: cursorUTF16)
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.applyLocalChangeOnQueue(input)
        }
    }

    private func notifyPending() {
        guard !replica.isFrozen, !replica.awaitingEditor, !pendingNodes.isEmpty else { return }
        deliver { session, revision in session.onRemoteOperations?(revision) }
    }

    // The editor must acknowledge the exact projection before it becomes
    // a diff baseline. Neither the merge nor the reply waits on another queue.
    func consumeRemoteOperations(_ revision: UUID, local: String, cursorUTF16: Int,
                                 apply: @escaping (String) -> BearyRealtimeReplica.Decision) {
        let version = lifetime.localVersion
        queue.async { [weak self] in
            guard let self, self.accepts(revision), !self.replica.isFrozen, !self.replica.awaitingEditor,
                  !self.pendingNodes.isEmpty, let delivery = self.delivery else { return }
            guard self.lifetime.localVersion == version else {
                self.notifyPending()
                return
            }
            if !self.replica.document.text.utf8.elementsEqual(local.utf8) {
                self.applyLocalChangeOnQueue(.init(version: version, text: local, cursor: cursorUTF16))
            }
            guard self.accepts(revision), !self.replica.isFrozen,
                  self.replica.document.text.utf8.elementsEqual(local.utf8),
                  let projection = self.replica.project(self.pendingNodes, for: delivery) else { return }
            let count = self.pendingNodes.count
            let bytes = self.pendingBytes
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                let decision: BearyRealtimeReplica.Decision
                if !self.accepts(revision) || self.lifetime.localVersion != version {
                    decision = .notApplied
                } else {
                    decision = apply(projection.text)
                }
                self.queue.async { [weak self] in
                    guard let self, !self.stopped else { return }
                    let active = self.delivery
                    switch self.replica.acknowledge(projection.id, decision: decision, active: active) {
                    case .committed:
                        // Later arrivals are a different batch.
                        self.pendingNodes.removeFirst(count)
                        self.pendingBytes -= bytes
                    case .retry, .retired:
                        break
                    case .freeze:
                        self.freezeRealtime()
                        return
                    case .obsolete:
                        return
                    }
                    // Apply coalesced input against the visible graph before
                    // another projection or a replacement connection.
                    if let latest = self.replica.deferred { self.applyLocalChangeOnQueue(latest) }
                    self.notifyPending()
                    if self.connection == nil { self.tryConnect() }
                }
            }
        }
    }

    private func freezeRealtime() {
        // Keep this subscription installed until a normal scope change.
        // Local editing and saves remain independent.
        teardownConnection()
        listener?.cancel()
        browser?.cancel()
        report(.disconnected)
    }

    private func applyLocalChangeOnQueue(_ input: BearyRealtimeReplica.Input) {
        guard !replica.isFrozen, !stopped else { return }
        guard let ops = replica.record(input, live: readyForOperations) else {
            // An inexact offline edit must not erase a previous peer graph.
            // Keep the last confirmed version. Both handshake gates stay
            // closed until a full editor snapshot round-trips exactly.
            if replica.isFrozen { freezeRealtime() }
            return
        }
        guard readyForOperations, !stopped else { return }
        if !ops.isEmpty {
            send(BearyRealtimeMessage(kind: "ops", nodes: ops))
        }
        send(BearyRealtimeMessage(
            kind: "cursor",
            cursorAnchor: replica.document.anchor(beforeUTF16Offset: input.cursor)))
    }

    // MARK: - 发现与连接

    private func startListener() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        guard let listener = try? NWListener(using: params) else { return }
        var txt = NWTXTRecord()
        txt["peer-id"] = BearyLANPairingManager.shared.localPeerID
        listener.service = NWListener.Service(
            name: BearyLANPairingManager.shared.localPeerID,
            type: Self.serviceType, txtRecord: txt)
        listener.newConnectionHandler = { [weak self] conn in
            guard let self, !self.stopped else { conn.cancel(); return }
            // 最多 2 台：已有对端直接拒绝第三台。
            if self.connection != nil {
                conn.cancel()
                return
            }
            self.adopt(conn, initiator: false)
        }
        listener.start(queue: queue)
        self.listener = listener
    }

    private func startBrowser() {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil),
            using: params)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self, !self.stopped else { return }
            self.lastResults = results
            self.tryConnect()
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    /// 从最近一次浏览结果里挑已配对对端发起连接。握手被拒/断线后
    /// 浏览结果不会重发，必须靠缓存结果重试，否则会话永久死亡、
    /// 只能关掉编辑器重开（2026-12-23 真机未触发根因之一）。
    private func tryConnect() {
        guard connection == nil, !stopped, !replica.isFrozen, !replica.awaitingEditor else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        for result in lastResults {
            guard case let .service(name, _, _, _) = result.endpoint,
                  name != BearyLANPairingManager.shared.localPeerID,
                  pairedDevice(peerId: name) != nil,
                  // 双连接防撞：peerID 小的一方发起。
                  BearyLANPairingManager.shared.localPeerID < name
            else { continue }
            BearyLog.debug(tag: "Realtime", message: "discovered-paired-peer-connecting")
            let conn = NWConnection(to: result.endpoint, using: params) // local-first: allow same-account LAN realtime editor
            adopt(conn, initiator: true, peerId: name)
            break
        }
    }

    private func pairedDevice(peerId: String) -> BearyLANPairedDevice? {
        BearyLANPairingManager.shared.pairedDevices(accountId: 0)
            .first { $0.peerDeviceId == peerId && $0.pskData != nil }
    }

    private func adopt(_ conn: NWConnection, initiator: Bool, peerId: String? = nil) { // local-first: allow same-account LAN realtime editor
        guard !stopped, !replica.isFrozen, !replica.awaitingEditor else { conn.cancel(); return }
        initiating = initiator
        lifetime.rotate()
        pendingNodes.removeAll()
        pendingBytes = 0
        readyForOperations = false
        connection = conn
        receiveBuffer = Data()
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn, self.connection === conn, !self.stopped else { return }
            switch state {
            case .ready:
                if initiator, let peerId {
                    self.sendHello(to: peerId)
                }
                self.receiveLoop()
            case .failed, .cancelled:
                self.teardownConnection()
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func teardownConnection() {
        lifetime.rotate()
        pendingNodes.removeAll()
        pendingBytes = 0
        readyForOperations = false
        connection?.cancel()
        connection = nil
        sessionKey = nil
        peerName = nil
        guard !stopped, !replica.isFrozen else { return }
        report(.disconnected)
        guard let revision = lifetime.current else { return }
        // 退避重试：不同篇/正文未对齐被拒时不狂连，同步对齐或
        // 对方切到同一篇后下一轮重试自动连上。
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.accepts(revision) else { return }
            self.tryConnect()
        }
    }

    // MARK: - 握手（PSK 证明 + 派生会话密钥）

    private func proof(psk: Data, nonce: String) -> String {
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data("\(nonce)|\(diaryHash)".utf8),
            using: SymmetricKey(data: psk))
        return Data(mac).base64EncodedString()
    }

    private func sendHello(to peerId: String) {
        guard let device = pairedDevice(peerId: peerId), let psk = device.pskData else {
            connection?.cancel()
            return
        }
        let nonce = UUID().uuidString
        peerName = device.peerDeviceName ?? "iPhone"
        report(.connecting(peerName: peerName ?? "iPhone"))
        sendPlain(BearyRealtimeMessage(
            kind: "hello",
            peerId: BearyLANPairingManager.shared.localPeerID,
            diaryHash: diaryHash, nonce: nonce,
            proof: proof(psk: psk, nonce: nonce)))
        deriveKey(psk: psk, nonce: nonce)
    }

    private func handleHello(_ message: BearyRealtimeMessage) {
        guard !initiating, !readyForOperations, !replica.awaitingEditor,
              replica.localVersion == lifetime.localVersion,
              let peerId = message.peerId,
              let device = pairedDevice(peerId: peerId),
              let psk = device.pskData,
              let nonce = message.nonce,
              message.diaryHash == diaryHash,
              message.proof == proof(psk: psk, nonce: nonce)
        else {
            // 未配对/不同篇/证明不过：直接断，不回任何内容。
            BearyLog.debug(tag: "Realtime", message: "hello-rejected")
            connection?.cancel()
            return
        }
        peerName = device.peerDeviceName ?? "iPhone"
        retryDelay = 2
        deriveKey(psk: psk, nonce: nonce)
        let bodyHash = textHash(replica.document.text)
        guard replica.localVersion == lifetime.localVersion else { teardownConnection(); return }
        send(BearyRealtimeMessage(kind: "ready", textHash: bodyHash))
        readyForOperations = true
        report(.live(peerName: peerName ?? "iPhone"))
    }

    private func deriveKey(psk: Data, nonce: String) {
        sessionKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: psk),
            salt: Data(nonce.utf8),
            info: Data("beary-realtime-editor-v1".utf8),
            outputByteCount: 32)
    }

    private func textHash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 帧收发（长度前缀 + ChaChaPoly，hello 除外）

    private func sendPlain(_ message: BearyRealtimeMessage) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        sendFrame(data, encrypted: false)
    }

    private func send(_ message: BearyRealtimeMessage) {
        guard let key = sessionKey,
              let plain = try? JSONEncoder().encode(message),
              let sealed = try? ChaChaPoly.seal(plain, using: key)
        else { return }
        sendSeq += 1
        sendFrame(sealed.combined, encrypted: true)
    }

    private func sendFrame(_ payload: Data, encrypted: Bool) {
        var frame = Data()
        var length = UInt32(payload.count + 1).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(encrypted ? 1 : 0)
        frame.append(payload)
        guard !stopped, !replica.isFrozen else { return }
        connection?.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        guard let conn = connection, !stopped else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self, weak conn] data, _, isComplete, error in
            guard let self, let conn, self.connection === conn, !self.stopped else { return }
            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.drainFrames()
                guard self.connection === conn else { return }
            }
            if isComplete || error != nil {
                self.teardownConnection()
                return
            }
            self.receiveLoop()
        }
    }

    private func drainFrames() {
        while connection != nil, !stopped, receiveBuffer.count >= 5 {
            let length = receiveBuffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard length > 0, length < 4 * 1024 * 1024 else {
                connection?.cancel()
                return
            }
            guard receiveBuffer.count >= 4 + length else { return }
            let encrypted = receiveBuffer[4] == 1
            let payload = receiveBuffer.subdata(in: 5..<(4 + length))
            receiveBuffer.removeSubrange(0..<(4 + length))
            handle(payload: payload, encrypted: encrypted)
        }
    }

    private func handle(payload: Data, encrypted: Bool) {
        let plain: Data
        if encrypted {
            guard let key = sessionKey,
                  let box = try? ChaChaPoly.SealedBox(combined: payload),
                  let opened = try? ChaChaPoly.open(box, using: key)
            else { return }
            plain = opened
        } else {
            plain = payload
        }
        guard let message = try? JSONDecoder().decode(BearyRealtimeMessage.self, from: plain)
        else { return }
        switch message.kind {
        case "hello":
            handleHello(message)
        case "ready":
            // 正文不一致先走现有同步对齐，不进实时（不改存储兜底）。
            if encrypted, initiating, !readyForOperations, !replica.awaitingEditor,
               replica.localVersion == lifetime.localVersion,
               message.textHash == textHash(replica.document.text),
               replica.localVersion == lifetime.localVersion {
                readyForOperations = true
                retryDelay = 2
                report(.live(peerName: peerName ?? "iPhone"))
            } else {
                BearyLog.debug(tag: "Realtime", message: "text-mismatch-wait-sync")
                teardownConnection()
            }
        case "ops":
            guard encrypted, !stopped, readyForOperations, !replica.isFrozen,
                  let nodes = message.nodes, !nodes.isEmpty else { return }
            // Bound deferred input by the existing frame budget. On overflow
            // reconnect through the normal text-alignment path.
            guard pendingBytes + plain.count < 4 * 1024 * 1024 else {
                teardownConnection()
                return
            }
            pendingBytes += plain.count
            let needsDelivery = pendingNodes.isEmpty
            pendingNodes.append(contentsOf: nodes)
            if needsDelivery { notifyPending() }
        case "cursor":
            let offset = replica.document.utf16Offset(afterAnchor: message.cursorAnchor)
            deliver { session, _ in session.onRemoteCursor?(offset) }
        case "bye":
            teardownConnection()
        default:
            break
        }
    }
}
