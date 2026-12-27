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

/// 逐字节点：插入指向左邻，删除用墓碑。种子节点 id 按下标确定，
/// 两边正文一致时种子完全重合、合并去重。
struct BearyRealtimeNode: Codable, Equatable {
    var id: String
    var left: String?
    var char: String
    var deleted: Bool
}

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

/// 会话内文档：节点集合并集即合并，同位置并发插入按 id 排序，
/// 两边结果一致、不丢字。
final class BearyRealtimeDocument {
    private(set) var nodes: [String: BearyRealtimeNode] = [:]
    private var seq = 0
    let deviceTag: String

    init(text: String, deviceTag: String) {
        self.deviceTag = deviceTag
        var left: String? = nil
        for (index, char) in text.enumerated() {
            let id = "seed:\(index)"
            nodes[id] = BearyRealtimeNode(id: id, left: left, char: String(char), deleted: false)
            left = id
        }
    }

    /// 可见节点顺序：从根出发深度优先，子节点按 id 降序
    /// （新插入的排在左邻之后、旧兄弟之前，RGA 常规序）。
    var visibleNodes: [BearyRealtimeNode] {
        var children: [String: [BearyRealtimeNode]] = [:]
        for node in nodes.values {
            children[node.left ?? "", default: []].append(node)
        }
        for key in children.keys {
            children[key]?.sort { $0.id > $1.id }
        }
        var result: [BearyRealtimeNode] = []
        func walk(_ parent: String) {
            for node in children[parent] ?? [] {
                if !node.deleted { result.append(node) }
                walk(node.id)
            }
        }
        walk("")
        return result
    }

    var text: String { visibleNodes.map(\.char).joined() }

    /// 本地文本变化 → 逐字操作（公共前缀/后缀差分）。
    /// 拼音组词由调用方守卫：markedTextRange 非空时不调用，
    /// 提交后整词一次性进来。
    func applyLocalChange(newText: String) -> [BearyRealtimeNode] {
        let old = visibleNodes
        let oldChars = old.map(\.char)
        let newChars = newText.map { String($0) }
        var prefix = 0
        while prefix < oldChars.count, prefix < newChars.count,
              oldChars[prefix] == newChars[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < oldChars.count - prefix, suffix < newChars.count - prefix,
              oldChars[oldChars.count - 1 - suffix] == newChars[newChars.count - 1 - suffix] {
            suffix += 1
        }
        var ops: [BearyRealtimeNode] = []
        for index in prefix..<(oldChars.count - suffix) {
            var node = old[index]
            node.deleted = true
            nodes[node.id] = node
            ops.append(node)
        }
        var left: String? = prefix > 0 ? old[prefix - 1].id : nil
        for index in prefix..<(newChars.count - suffix) {
            seq += 1
            let id = "\(deviceTag):\(seq)"
            let node = BearyRealtimeNode(id: id, left: left, char: newChars[index], deleted: false)
            nodes[id] = node
            ops.append(node)
            left = id
        }
        return ops
    }

    /// 远端操作合并：集合并集，墓碑优先。
    func merge(_ incoming: [BearyRealtimeNode]) {
        for node in incoming {
            if let existing = nodes[node.id] {
                if node.deleted, !existing.deleted {
                    nodes[node.id] = node
                }
            } else {
                nodes[node.id] = node
            }
        }
    }

    /// 光标锚点：光标前一个可见节点 id（文首为 nil）。
    func anchor(beforeUTF16Offset offset: Int) -> String? {
        var count = 0
        var anchor: String? = nil
        for node in visibleNodes {
            if count >= offset { break }
            count += node.char.utf16.count
            anchor = node.id
        }
        return anchor
    }

    /// 锚点 → UTF-16 偏移（对方光标定位，锚点被删也停在原位附近）。
    func utf16Offset(afterAnchor anchor: String?) -> Int {
        guard let anchor else { return 0 }
        var count = 0
        for node in visibleNodes {
            count += node.char.utf16.count
            if node.id == anchor { return count }
        }
        return count
    }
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
    private let document: BearyRealtimeDocument
    private let queue = DispatchQueue(label: "com.teddyhn.beary.realtime-editor")
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection? // local-first: allow same-account LAN realtime editor
    private var sessionKey: SymmetricKey?
    private var sendSeq: UInt64 = 0
    private var receiveBuffer = Data()
    private(set) var peerName: String?
    private var stopped = false
    private var lastResults: Set<NWBrowser.Result> = []
    private var retryDelay: TimeInterval = 2

    var onStateChange: ((BearyRealtimeState) -> Void)?
    var onRemoteText: ((String) -> Void)?
    var onRemoteCursor: ((Int) -> Void)?

    private var diaryHash: String {
        SHA256.hash(data: Data(diaryKey.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(diaryKey: String, initialText: String) {
        self.diaryKey = diaryKey
        self.document = BearyRealtimeDocument(
            text: initialText,
            deviceTag: String(BearyLANPairingManager.shared.localPeerID.prefix(8)))
    }

    var currentText: String { document.text }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            // 没配对过任何设备时发现永远连不上，明确告诉用户，
            // 不再静默无反应（2026-12-23 真机未触发）。
            if BearyLANPairingManager.shared.pairedDevices(accountId: 0).isEmpty {
                BearyLog.debug(tag: "Realtime", message: "start-no-paired-device")
                DispatchQueue.main.async { [weak self] in
                    self?.onStateChange?(.unpaired)
                }
            }
            self.startListener()
            self.startBrowser()
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.stopped = true
            self.send(BearyRealtimeMessage(kind: "bye"))
            self.connection?.cancel()
            self.listener?.cancel()
            self.browser?.cancel()
            self.connection = nil
            self.sessionKey = nil
        }
    }

    /// 本地正文变化（组词提交后调用方才进来）。newText 与 cursorUTF16
    /// 都是记号形态口径（记号按原文长度计），与种子/远端回填一致。
    func localTextChanged(_ newText: String, cursorUTF16: Int) {
        queue.async { [weak self] in
            self?.applyLocalChangeOnQueue(newText: newText, cursorUTF16: cursorUTF16)
        }
    }

    /// 同步合并版：延后应用的远端正文在 Writing Tools／组词会话结束
    /// 后回填前，先把会话期间的本地改动差分进文档，再取合并后的
    /// 全文回填——直接拿延后期间收到的远端快照整篇替换会抹掉本地
    /// 会话改动。只许主线程调用（内部 queue.sync 等文档队列）。
    func mergedTextAfterLocalChange(_ newText: String, cursorUTF16: Int) -> String {
        queue.sync {
            applyLocalChangeOnQueue(newText: newText, cursorUTF16: cursorUTF16)
            return document.text
        }
    }

    private func applyLocalChangeOnQueue(newText: String, cursorUTF16: Int) {
        let ops = document.applyLocalChange(newText: newText)
        if !ops.isEmpty {
            send(BearyRealtimeMessage(kind: "ops", nodes: ops))
        }
        send(BearyRealtimeMessage(
            kind: "cursor",
            cursorAnchor: document.anchor(beforeUTF16Offset: cursorUTF16)))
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
            guard let self else { conn.cancel(); return }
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
        guard connection == nil, !stopped else { return }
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
        connection = conn
        receiveBuffer = Data()
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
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
        connection = nil
        sessionKey = nil
        peerName = nil
        guard !stopped else { return }
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.disconnected)
        }
        // 退避重试：不同篇/正文未对齐被拒时不狂连，同步对齐或
        // 对方切到同一篇后下一轮重试自动连上。
        let delay = retryDelay
        retryDelay = min(retryDelay * 2, 30)
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.tryConnect()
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
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.connecting(peerName: self?.peerName ?? "iPhone"))
        }
        sendPlain(BearyRealtimeMessage(
            kind: "hello",
            peerId: BearyLANPairingManager.shared.localPeerID,
            diaryHash: diaryHash, nonce: nonce,
            proof: proof(psk: psk, nonce: nonce)))
        deriveKey(psk: psk, nonce: nonce)
    }

    private func handleHello(_ message: BearyRealtimeMessage) {
        guard let peerId = message.peerId,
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
        send(BearyRealtimeMessage(
            kind: "ready", textHash: textHash(document.text)))
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(.live(peerName: self?.peerName ?? "iPhone"))
        }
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
        connection?.send(content: frame, completion: .contentProcessed { _ in })
    }

    private func receiveLoop() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65536) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.drainFrames()
            }
            if isComplete || error != nil {
                self.teardownConnection()
                return
            }
            self.receiveLoop()
        }
    }

    private func drainFrames() {
        while receiveBuffer.count >= 5 {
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
            if message.textHash == textHash(document.text) {
                retryDelay = 2
                DispatchQueue.main.async { [weak self] in
                    self?.onStateChange?(.live(peerName: self?.peerName ?? "iPhone"))
                }
            } else {
                BearyLog.debug(tag: "Realtime", message: "text-mismatch-wait-sync")
                connection?.cancel()
            }
        case "ops":
            guard let nodes = message.nodes else { return }
            document.merge(nodes)
            let text = document.text
            DispatchQueue.main.async { [weak self] in
                self?.onRemoteText?(text)
            }
        case "cursor":
            let offset = document.utf16Offset(afterAnchor: message.cursorAnchor)
            DispatchQueue.main.async { [weak self] in
                self?.onRemoteCursor?(offset)
            }
        case "bye":
            teardownConnection()
        default:
            break
        }
    }
}
