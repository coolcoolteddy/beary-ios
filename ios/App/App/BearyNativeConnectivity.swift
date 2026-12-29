import UIKit
import Network

// O-2 拆分：离线连接与 outbox／网络可达性（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 离线连接状态与离线 outbox（数据同步审阅 #3）
// 幂等开关类（置顶）在无网时落盘排队、联网后只发最后一次；
// 删除走在途落盘续传；改资料离线先写 pending＋乐观快照，联网自动提交。
// 预检（isOffline）只是快路：监控首报到达前、或在途中断网时，
// 仍由各写点失败分支的 .network 分流兜底进队。

/// NWPathMonitor 驱动的在线状态：只在主线程读写；首次 path 回调前按在线算
/// （监控通常立即回第一次 path；误判由在途 .network 分流兜底）。
enum BearyConnectivity {
    private static let monitor = NWPathMonitor()
    private static var started = false
    private static var offline = false
    /// 首报是否已到；未到前按弱网保守处理（只拉缩略图），
    /// 与图片预热口径一致：绝不在 monitor 首报前按 Wi-Fi 放量。
    private static var pathKnown = false
    private static var onWiFi = false
    /// 低数据模式（isConstrained）：系统级省流信号，Wi-Fi 下也按弱网算。
    private static var constrained = false
    /// 离线→在线时回调一次（供 outbox 补发）；在线→离线不回调。
    static var onBecameOnline: (() -> Void)?

    static var isOffline: Bool {
        startIfNeeded()
        return offline
    }

    /// 弱网档：蜂窝、低数据模式、离线，或首报未到。只按系统信号分档，
    /// 不自己测速；只影响列表/详情的图片档位，点开大图仍拉原图。
    static var isWeakNetwork: Bool {
        startIfNeeded()
        return offline || !pathKnown || !onWiFi || constrained
    }

    /// 低数据模式（系统明确省流信号）：图片降档只认它，
    /// 蜂窝本身不再算弱网（2026-12-21 Li 反馈首页缩略图糊：
    /// 5G 下恒走 480px 缩略图、点开才清晰）。
    static var isConstrained: Bool {
        startIfNeeded()
        return pathKnown && constrained
    }

    /// 列表/详情是否只拉缩略图：旧口径保留给评论旧图等
    /// 无 key 的远程图；日记图走加载器按本机字节判定
    /// （BearyImageLoader.shouldUseThumbnailOnly）。
    static var shouldLoadThumbnailOnly: Bool {
        isWeakNetwork
    }

    static func startIfNeeded() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            DispatchQueue.main.async {
                let nowOffline = path.status != .satisfied
                let wasOffline = offline
                offline = nowOffline
                pathKnown = true
                onWiFi = path.usesInterfaceType(.wifi)
                constrained = path.isConstrained
                if wasOffline && !nowOffline {
                    onBecameOnline?()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "beary.connectivity"))
    }
}


/// 离线 outbox：幂等开关类写意图的持久队列。
/// 文件 beary_offline_outbox_<accountId>.json，Application Support 目录，
/// DM 待发同款落盘口径（整文件 JSON、原子写）；同键只留最后一次
/// （key = kind + entryId／userId）。文件损坏时丢弃旧队、不阻塞。
/// 补发：在线变化或回前台时触发；逐条串行；收到任何服务端回包（成功或
/// HTTP／业务失败）即删条、继续下一条——服务端已裁决，重试无意义，
/// 界面以下次拉取为准对齐；只有传输层失败（.network）才保留并停链等下次。
enum BearyOfflineOutbox {
    struct QueuedWrite: Codable {
        var kind: String // follow / pin
        var entryId: String?
        var userId: Int?
        var followTarget: String? // following / mutual / followedBy / none
        var pinned: Bool?
        var emoteKeys: [String]? // kind=emote: desired mine keys (empty = none)
        var enqueuedAtMs: Int
    }

    private enum FlushOutcome {
        case drop // 删条，继续下一条
        case keepStop // 保留，停链
    }

    private static var flushing = false

    /// 冷启动接线（SceneDelegate willConnectTo 调一次）：起监控，
    /// 离线→在线时自动补发。
    static func start() {
        BearyConnectivity.onBecameOnline = {
            BearyOfflineOutbox.flush()
            BearyPendingProfileEdit.resumeIfNeeded()
        }
        BearyConnectivity.startIfNeeded()
    }

    static func enqueuePin(entryId: String, pinned: Bool) {
        enqueue(QueuedWrite(kind: "pin", entryId: entryId, userId: nil, followTarget: nil, pinned: pinned, emoteKeys: nil, enqueuedAtMs: nowMs()))
    }

    /// Response intent queue: same-key keeps only the latest desired
    /// mine set; flush retries on reconnect. Local state is never
    /// rolled back for a queued response.
    static func enqueueEmote(entryId: String, mineKeys: [String]) {
        // 非 cloud 路不入队：回应已落本地字段随同步路对账，
        // 服务器补发队列在现行选路下永不消费，入队只堆磁盘。
        // 调用方已有同款门，这里兜底直调。存量旧条目由 flush
        // 非 cloud 路落盘清理。
        guard let accountId = SessionManager.shared.currentUser?.id,
              BearyEntrySync.shared.roadKind(for: accountId) == .cloud else { return }
        enqueue(QueuedWrite(kind: "emote", entryId: entryId, userId: nil, followTarget: nil, pinned: nil, emoteKeys: mineKeys, enqueuedAtMs: nowMs()))
        flush()
    }

    static func flush() {
        guard !flushing else { return }
        guard let accountId = SessionManager.shared.currentUser?.id else { return }
        var list = load(accountId: accountId)
        // 非 cloud 路存量清理（离线也清，不等联网）：emote 意图
        // 已落本地字段、follow 社交已删，两类条目永不消费，
        // 落盘删掉不留磁盘堆积。pin 条目不在此清，走下方迁移。
        if BearyEntrySync.shared.roadKind(for: accountId) != .cloud {
            let pruned = list.filter { $0.kind != "emote" && $0.kind != "follow" }
            if pruned.count != list.count {
                list = pruned
                save(list, accountId: accountId)
            }
        }
        guard !BearyConnectivity.isOffline else { return }
        guard !list.isEmpty else { return }
        // 路线门（功能本地化补核）：置顶已是日记本地字段（pinned/
        // pinnedAt 落盘、随四路同步对账），新置顶不再进本队列
        // （BearyDiaryPin.needsServer 恒 false）。存量旧 pin 条目
        // 只在 Beary 云路线才补发服务器；非云路线（iCloud/WebDAV/
        // Dropbox/LAN/仅本机，含路线未解析默认 .local——现行选路
        // 永不返回 .cloud）一次性迁移到本地字段后删条，不再直连
        // BearyAPI.pinEntry/unpinEntry。
        if BearyEntrySync.shared.roadKind(for: accountId) != .cloud {
            list = migrateQueuedPins(list, accountId: accountId)
            // emote／follow 存量已在 flush 入口落盘清理，这里
            // 只剩迁移后的非 pin 条目（现行无此类新条目）。
            guard !list.isEmpty else { return }
        }
        flushing = true
        flushNext(list, accountId: accountId)
    }

    /// 存量旧 pin 条目一次性迁移：意图落回本地 pinned 字段
    /// （patchPinned 同步 bump updatedAt，四路同步认本地版为新），
    /// 条目从队列文件删掉。本地态已等于意图时也补一记 patch，
    /// 确保同步脏标记在；本地态与意图相反且本地写更新
    /// （updatedAt 晚于入队时刻，入队后又本地改过置顶）时以
    /// 本地为准、旧意图作废；篇已不在本地（已删）意图同样作废。
    /// 非 pin 条目原样保留，走正常补发链。
    private static func migrateQueuedPins(_ list: [QueuedWrite], accountId: Int) -> [QueuedWrite] {
        // 同篇多条旧 pin 只认最后一条意图（enqueue 本已同键去重，
        // 存量文件防手改/旧版重复）：先去重再迁移，免得第一条
        // patch bump 的 updatedAt 把后续条目误判成本地更新跳过。
        var lastPinByEntryId: [String: QueuedWrite] = [:]
        for write in list where write.kind == "pin" {
            if let entryId = write.entryId { lastPinByEntryId[entryId] = write }
        }
        let pins = Array(lastPinByEntryId.values)
        guard !pins.isEmpty else { return list }
        // 本地库读失败（nil）与篇已删（空数组）分开：读失败时
        // 旧 pin 条目留在队列文件里下次 flush 再迁，本轮只放行
        // 非 pin 条目补发，绝不误丢未迁移意图。
        guard let loaded = BearyEntrySyncStore.loadEntries(
            accountId: accountId, byIds: Set(lastPinByEntryId.keys)) else {
            return list.filter { $0.kind != "pin" }
        }
        let loadedById = Dictionary(
            loaded.compactMap { entry in entry.id.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first })
        for write in pins {
            guard let entryId = write.entryId, let pinned = write.pinned,
                  let entry = loadedById[entryId] else { continue }
            if entry.isPinned == pinned {
                BearyEntrySyncStore.patchPinned(
                    accountId: accountId, entryId: entryId,
                    pinned: pinned ? 1 : 0,
                    pinnedAt: pinned ? (entry.pinnedAt ?? write.enqueuedAtMs) : nil)
            } else if (entry.updatedAt ?? 0) <= write.enqueuedAtMs {
                BearyEntrySyncStore.patchPinned(
                    accountId: accountId, entryId: entryId,
                    pinned: pinned ? 1 : 0,
                    pinnedAt: pinned ? write.enqueuedAtMs : nil)
            }
        }
        let rest = list.filter { $0.kind != "pin" }
        save(rest, accountId: accountId)
        return rest
    }

    // MARK: - 内部

    private static func nowMs() -> Int {
        Date.nowMs
    }

    private static func key(of write: QueuedWrite) -> String {
        if let entryId = write.entryId { return write.kind + ":" + entryId }
        if let userId = write.userId { return write.kind + ":u\(userId)" }
        return write.kind
    }

    private static func fileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.ensureDirectory(at: base)
        }
        return base.appendingPathComponent("beary_offline_outbox_\(accountId).json")
    }

    private static func load(accountId: Int) -> [QueuedWrite] {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let decoded = BearyStoreSchema.decodeArray(
                  QueuedWrite.self, from: data, decoder: JSONDecoder()) else { return [] }
        if !decoded.badRawItems.isEmpty {
            BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
        }
        return decoded.items
    }

    private static func save(_ list: [QueuedWrite], accountId: Int) {
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(list, encoder: JSONEncoder()) else { return }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.writeAtomically(to: tmp)
            try FileManager.replaceItemOrMove(at: tmp, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
        }
    }

    private static func enqueue(_ write: QueuedWrite) {
        guard let accountId = SessionManager.shared.currentUser?.id else { return }
        var list = load(accountId: accountId)
        list.removeAll(where: { key(of: $0) == key(of: write) })
        list.append(write)
        save(list, accountId: accountId)
    }

    private static func remove(_ write: QueuedWrite, accountId: Int) {
        var list = load(accountId: accountId)
        list.removeAll(where: { key(of: $0) == key(of: write) })
        save(list, accountId: accountId)
    }

    /// 逐条串行补发：remain 按入队时间排序。
    private static func flushNext(_ remain: [QueuedWrite], accountId: Int) {
        guard let first = remain.first else {
            flushing = false
            return
        }
        let rest = Array(remain.dropFirst())
        send(first) { outcome in
            DispatchQueue.main.async {
                switch outcome {
                case .drop:
                    remove(first, accountId: accountId)
                    flushNext(rest, accountId: accountId)
                case .keepStop:
                    flushing = false
                }
            }
        }
    }

    /// 发一条：任何服务端回包（成功或 HTTP／业务失败）都算已裁决→删条；
    /// 只有传输层失败（.network）保留→停链等下次。
    private static func send(_ write: QueuedWrite, completion: @escaping (FlushOutcome) -> Void) {
        switch write.kind {
        case "emote":
            guard let entryId = write.entryId else { completion(.drop); return }
            let desired = Set(write.emoteKeys ?? [])
            // postEmote toggles one key, so diff against the server
            // mine set first; a retry after a partial failure simply
            // re-diffs, never double-toggles.
            BearyAPI.shared.fetchEntry(id: entryId) { result in
                DispatchQueue.main.async {
                    switch result {
                    case .failure(let err):
                        if case .network = err { completion(.keepStop) } else { completion(.drop) }
                    case .success(let server):
                        let mine = Set((server.emotes ?? []).filter { $0.mine == true }.compactMap { $0.emote })
                        let toggles = mine.symmetricDifference(desired).sorted()
                        func sendToggle(_ index: Int) {
                            guard index < toggles.count else { completion(.drop); return }
                            BearyAPI.shared.postEmote(id: entryId, emote: toggles[index]) { postResult in
                                DispatchQueue.main.async {
                                    switch postResult {
                                    case .success:
                                        sendToggle(index + 1)
                                    case .failure(let err):
                                        if case .network = err { completion(.keepStop) } else { completion(.drop) }
                                    }
                                }
                            }
                        }
                        sendToggle(0)
                    }
                }
            }
        case "pin":
            guard let entryId = write.entryId, let pinned = write.pinned else { completion(.drop); return }
            if pinned {
                BearyAPI.shared.pinEntry(id: entryId) { result in completion(outcome(of: result)) }
            } else {
                BearyAPI.shared.unpinEntry(id: entryId) { result in completion(outcome(of: result)) }
            }
        default:
            completion(.drop)
        }
    }

    private static func outcome<T>(of result: Result<T, APIError>) -> FlushOutcome {
        switch result {
        case .success: return .drop
        case .failure(let err):
            if case .network = err { return .keepStop }
            return .drop
        }
    }
}



// MARK: - 回滚前复核（数据同步审阅 #6）
// 乐观写失败后、回滚前拉一次实体：若服务端态等于用户意图，说明写操作
// 其实已落地（回包丢了、或另一设备已按同一意图写过），静默保留成功态，
// 不回滚、不提示；否则按原样回滚＋失败反馈。只用于非 401 失败；
// 401 走登录门，不复核。复核本身失败（拉取失败、或服务端态不等于意图）
// 一律走回滚分支，不多弹提示。
enum BearyRollbackRefetch {
    /// fetch 拉实体；matches 判断服务端态是否等于用户意图。
    /// 相等时 completion 带服务端值（调用点静默保留成功态）；
    /// 否则 completion 带 nil（调用点按原样回滚＋失败反馈）。
    static func refetch<T>(fetch: @escaping (@escaping (Result<T, APIError>) -> Void) -> Void,
                           matches: @escaping (T) -> Bool,
                           completion: @escaping (T?) -> Void) {
        fetch { result in
            DispatchQueue.main.async {
                if case .success(let value) = result, matches(value) {
                    completion(value)
                } else {
                    completion(nil)
                }
            }
        }
    }
}


// MARK: - App 级网络可达性（P0-3：从 BearyImagePrefetcher 抽取的共享入口）

/// App 级网络可达性：全 App 共用的一份 NWPathMonitor（此前只活在
/// BearyImagePrefetcher 里；各处自起 monitor 会重复监听、首报口径分裂）。
/// 唯一事实源：isOnline、isPathKnown、isConstrained、isWiFi 均由同一份
/// path 快照导出；变化时主队列发 bearyReachabilityDidChange，
/// userInfo 带 isOnline。
/// 首报前口径：isOnline 初值 true——未确认前不报离线，离线横幅只在首报
/// 确认不通后才出现，不闪一下；预取预算仍按“未知即零”算（见
/// BearyImagePrefetcher，与抽取前一致），两者不共用初值。
/// retryOnceWhenOnline 是“失败首拉联网重试一次”的唯一入口：已在线且
/// 首报已到时下一 runloop 跑一次；离线或首报未到时排队，等下一次回到
/// 在线才跑一次，跑完即弃，永不重复。
final class BearyReachability {
    static let shared = BearyReachability()

    private let lock = NSLock()
    private var monitor: NWPathMonitor?
    private var monitorStarted = false
    private var pendingRetries: [() -> Void] = []
    private let queue = DispatchQueue(label: "com.beary.reachability", qos: .utility)

    /// 首报未到前为 true：不误报离线。首报后按 path.status 实况。
    private(set) var isOnline = true
    /// 首报是否已到。首报前预取预算为零、重试排队，均以此为准。
    private(set) var isPathKnown = false
    /// 低数据模式：仍算在线（横幅不出现），只影响预取预算。
    private(set) var isConstrained = false
    /// 当前路径是否走 Wi-Fi（预取预算分档用）。
    private(set) var isWiFi = false

    /// Read one monitor update even if its main-thread notification is still queued.
    var pathSnapshot: (known: Bool, online: Bool, constrained: Bool, wifi: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (isPathKnown, isOnline, isConstrained, isWiFi)
    }

    private init() {}

    /// 幂等启动：App 启动（SceneDelegate）与首次预取（BearyImagePrefetcher）
    /// 谁先到谁启动，只起一份 monitor。
    func start() {
        lock.lock()
        let started = monitorStarted
        lock.unlock()
        if started { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            self.lock.lock()
            self.isPathKnown = true
            let online = path.status == .satisfied
            self.isOnline = online
            self.isConstrained = path.isConstrained
            self.isWiFi = path.usesInterfaceType(.wifi)
            // 回到在线才放行排队重试：离线期间的排队项至此一次清掉，
            // 不再留到下一次；在线首报同样触发（冷启动首报未到前排队的重试）。
            let retries = online ? self.pendingRetries : []
            if online { self.pendingRetries = [] }
            self.lock.unlock()
            DispatchQueue.main.async {
                BearyBroadcast.post(name: .bearyReachabilityDidChange, object: self, userInfo: ["isOnline": online])
                for retry in retries { retry() }
            }
        }
        monitor.start(queue: queue)
        lock.lock()
        self.monitor = monitor
        monitorStarted = true
        lock.unlock()
    }

    /// 失败首拉的联网重试一次（P0-3）：work 恒在主队列跑一次。
    /// 已在线（且首报已到）时下一 runloop 即跑；离线或首报未到时排队，
    /// 等下一次回到在线才跑，跑完即弃；多次注册各跑一次，调用方自己
    /// 用标志位保证每轮失败只注册一次。
    func retryOnceWhenOnline(_ work: @escaping () -> Void) {
        lock.lock()
        let known = isPathKnown
        let online = isOnline
        if known && online {
            lock.unlock()
            DispatchQueue.main.async { work() }
            return
        }
        pendingRetries.append(work)
        lock.unlock()
        // 首报未到也可能 monitor 尚未启动（极早期调用）：补启动，
        // 否则排队项永远等不到首报。
        start()
    }
}
