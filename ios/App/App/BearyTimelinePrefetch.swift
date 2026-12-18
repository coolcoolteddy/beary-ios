import UIKit

// O-2 拆分：时间线时间线预取与首屏缓存（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

/// 112：时间线 willDisplay 预取的卡片首图下采样宽度（pt）——与卡片
/// bearyStripWidth(forKey:dims:height:) 同公式：
/// 216 × 宽高比，夹在 216×0.55…216×2.22，无 dims 时 280；调用方再 × scale。
enum BearyTimelinePrefetchStrip {
    static func width(for entry: Entry) -> CGFloat {
        let height: CGFloat = BearyImageStrip.height
        if let dims = entry.imgDims, let firstKey = entry.images?.first,
           let d = dims[firstKey], d.count >= 2, d[0] > 0, d[1] > 0 {
            let raw = height * CGFloat(d[0]) / CGFloat(d[1])
            return round(max(height * 0.55, min(height * 2.22, raw)))
        }
        return 280
    }
}

/// 110：时间线首屏磁盘缓存（与原首页缓存同款结构与桶口径）。时间线是本人全部日记，
/// 快照不做公开过滤；桶按用户隔离，游客不写盘（首屏成功写盘处
/// 只在已登录时调用）。快照字段：savedAt、entries、hasMore、
/// trashCount、计数 total/priv/pub（TlCounts 仅 Decodable，故拆存）。
enum BearyTimelineCache {
    /// 审计 13：与原首页缓存同款——读写与编解码走独立串行队列，
    /// 不占主线程；读写同队列保证同一会话内写后读顺序。快照只存窗口
    /// （snapshotEntryLimit 条，随翻页增长的整表不再落盘）；窗口外还有
    /// 篇时 hasMore 强制为真，截断后的分页游标是窗口末条，before 续拉
    /// 恰好取回被截掉的旧篇，续接不断。
    private static let ioQueue = DispatchQueue(label: "beary.timelineCache.io", qos: .utility)
    static let snapshotEntryLimit = 60

    /// 审计 22 项：按桶的失效代次——purge
    /// 同步推进代次、删除进 ioQueue；save/load 调用时固定代次、队列内
    /// 执行时再次校验。purge 前已排队的写被弃写，purge 前排队的读在
    /// 代次已变时改发 nil，删除后旧任务不能重新落盘、旧快照不能递给
    /// 退出后的界面。代次只由 purge 推进，退出后重登同一桶读写正常。
    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    private struct Snapshot: Codable {
        var savedAt: TimeInterval
        var entries: [Entry]
        var hasMore: Bool
        var trashCount: Int
        var total: Int?
        var priv: Int?
        var pub: Int?
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("beary_timeline_cache_\(bucket).json")
    }

    static func load(bucket: String, completion: @escaping ((entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var result: (entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                // 旧快照存的是服务端副本：读盘时叠当前上锁／暗格态，
                // 冷启动首帧遮罩就在、暗格篇被分节过滤（见 BearyDiaryLock）。
                result = (BearyDiaryLock.overlayLocalPrivacyState(snap.entries, accountId: BearyDiaryLock.currentAccountId),
                          snap.hasMore, snap.trashCount, snap.total, snap.priv, snap.pub, snap.savedAt)
            }
            // 代次已变（期间 purge 过）：旧快照不再递出，改发 nil。
            let captured = capturedGeneration == generation(for: bucket) ? result : nil
            DispatchQueue.main.async { completion(captured) }
        }
    }

    static func save(bucket: String, entries: [Entry], hasMore: Bool, trashCount: Int, counts: TlCounts?) {
        let capped = Array(entries.prefix(snapshotEntryLimit))
        let storedHasMore = hasMore || entries.count > snapshotEntryLimit
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, entries: capped, hasMore: storedHasMore, trashCount: trashCount, total: counts?.total, priv: counts?.priv, pub: counts?.pub)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            guard let data = try? JSONEncoder().encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 秒开-本地持久化：登出 / 会话失效时清当前账号的时间线快照。
    /// 时间线含私密日记，此前无 purge 入口、登出后文件仍留盘，是本批
    /// 补的缺口（广场 / 图片 / 日落盘此前已有清理，见 SessionManager）。
    /// 只删传入的桶，不碰其他账号的桶；账号切换（不退出）绝不调这里，
    /// 旧号快照保留、切回可复用。
    /// 审计 22 项：删除进入 ioQueue，不再同步删文件（同步删与异步写
    /// 不在同一队列时，删后仍在途的写会重新创建文件）；删除块排在此前
    /// 所有读写块之后，且代次屏障已先弃写 purge 前排队的写。
    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// 110：首页加载时的时间线首屏预取（一次/启动，见任务“首页加载时
/// 预取时间线首屏”）。触发点在首页首屏成功回包后（缓存命中走静默
/// 刷新时同样触发）；只在已登录时跑（游客时间线 401，不发无用请求）；
/// 只写时间线缓存，绝不碰时间线 VC 状态（VC 未创建时尤其不能碰）；
/// 预取失败静默丢弃（下次首页首屏成功再试，标志只在成功存盘后置位）；
/// 缓存已有且 10 分钟内新鲜时不重复拉（时间线 VC 每次打开仍静默
/// 刷新对齐，预取只负责冷启动前置，不替代刷新）。
/// 秒开·首屏再瘦：预取与时间线首屏同口径，只拉 12 条（原 50 条），
/// 否则预取本身就是一份 50 条首屏成本，瘦身白做。
enum BearyTimelinePrefetch {
    private static var didPrefetch = false
    /// 秒开-启动瘦身：待发的空闲预取（首屏回包后 2 秒才真正发请求，见 maybePrefetch；
    /// 时间线自己开页时取消——自己的首拉已覆盖，不再重复发一份）。
    private static var pendingWorkItem: DispatchWorkItem?
    /// 审计 13：异步新鲜度检查在途标志 + 代际——检查在途时被取消，
    /// 回包不再排队新任务（见 cancelPendingPrefetch）。
    private static var freshnessCheckInFlight = false
    private static var prefetchGeneration = 0
    /// A4：在途首屏请求（预取发出）：同账号、同筛选的时间线首拉可接手，
    /// 不再另发一份；预取自己的回包处理（写缓存）也挂在这里，与接手方
    /// 共享同一份回包。锁只护注册表读写，回包分发在锁外。
    private final class InFlightFirstPage {
        let userId: Int
        let vis: String?
        var handlers: [(Result<EntryList, APIError>) -> Void] = []
        init(userId: Int, vis: String?) {
            self.userId = userId
            self.vis = vis
        }
    }
    private static var inFlightFirstPage: InFlightFirstPage?
    private static let inFlightLock = NSLock()

    /// C2：didPrefetch 跨线程读写（主线程读、API 回包与缓存 IO 回调写），
    /// 用 inFlightLock 保护每一次读与写，只补同步，不改预热逻辑。
    private static func isPrefetched() -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        return didPrefetch
    }
    private static func markPrefetched() {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        didPrefetch = true
    }

    /// A4：预取发首屏请求——与时间线首屏统一走轻量入口
    /// fetchTimelineFirstPage（scope=timeline + limit=12 + slim=1），
    /// 两条路径请求同一份首屏；发出前先登记在途，同账号、同筛选的
    /// 首拉可接手，不再另发。
    private static func fetchFirstPageForPrefetch(userId: Int, bucket: String) {
        let flight = InFlightFirstPage(userId: userId, vis: nil)
        // 预取自己的回包处理：成功写缓存、置 didPrefetch；失败不置位，
        // 下次首拉成功时可再排队；接手方各按首拉口径自行处理成败。
        flight.handlers.append { result in
            guard case .success(let list) = result, let entries = list.entries, !entries.isEmpty else { return }
            BearyTimelineCache.save(bucket: bucket, entries: entries, hasMore: BearyPagination.hasMoreByPage(count: entries.count, pageSize: 12), trashCount: list.trashCount ?? 0, counts: list.tlCounts)
            markPrefetched()
        }
        inFlightLock.lock()
        inFlightFirstPage = flight
        inFlightLock.unlock()
        BearyAPI.shared.fetchTimelineFirstPage(vis: nil) { result in
            inFlightLock.lock()
            if inFlightFirstPage === flight { inFlightFirstPage = nil }
            let handlers = flight.handlers
            inFlightLock.unlock()
            for handler in handlers { handler(result) }
        }
    }

    /// A4：时间线首拉接手在途预取——同账号、同筛选（vis 相等，全部档为
    /// nil）且预取首屏请求已在途时，把首拉回包处理挂上去，不再另发请
    /// 求；返回 false 时调用方照常自发请求。
    static func adoptFirstPageIfInFlight(userId: Int, vis: String?, completion: @escaping (Result<EntryList, APIError>) -> Void) -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        guard let flight = inFlightFirstPage, flight.userId == userId, flight.vis == vis else { return false }
        flight.handlers.append(completion)
        return true
    }

    /// 预取门控（功能本地化补审 6）：本地完整／本地路／MCP 退役
    /// 不预取 Beary API；仅本地不完整存量才预取服务器首屏。
    /// 完整判照 #3722：loadAllEntries(localAccountId) 非 nil，
    /// 读盘走后台队列，回主线程再决定。
    private static func shouldPrefetchFromServer(userId: Int, completion: @escaping (Bool) -> Void) {
        if BearyMCPInboxSync.isServerListRetired(userId: userId)
            || BearyEntrySync.shared.roadKind(for: userId) == .local {
            completion(false)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let localComplete = BearyEntrySyncStore.hasCompleteLocalEntries(
                accountId: SessionManager.localAccountId)
            DispatchQueue.main.async { completion(!localComplete) }
        }
    }

    static func maybePrefetch() {
        guard isPrefetched() == false, pendingWorkItem == nil, freshnessCheckInFlight == false,
              let uid = SessionManager.shared.currentUser?.id else { return }
        shouldPrefetchFromServer(userId: uid) { allowed in
            guard allowed, isPrefetched() == false, pendingWorkItem == nil,
                  freshnessCheckInFlight == false,
                  SessionManager.shared.currentUser?.id == uid else { return }
            maybePrefetchFromServer(uid: uid)
        }
    }

    private static func maybePrefetchFromServer(uid: Int) {
        let bucket = BearyLocalBucket.bucket(userId: uid)
        // 审计 13：新鲜度检查的读盘 + 解码走缓存 IO 队列，不占主线程；
        // 检查在途时被取消（时间线自己开页）须让回包不再排队，用代际守卫。
        let generation = prefetchGeneration
        freshnessCheckInFlight = true
        BearyTimelineCache.load(bucket: bucket) { snap in
            freshnessCheckInFlight = false
            guard generation == prefetchGeneration, isPrefetched() == false, pendingWorkItem == nil else { return }
            if let snap = snap, !snap.entries.isEmpty,
               Date().timeIntervalSince1970 - snap.savedAt < 600 {
                markPrefetched()
                return
            }
            // 秒开-启动瘦身：此前在首屏首拉成功当刻立即发时间线首拉，仍挤在
            // 首屏窗口里；现改为空闲 2 秒后再发——首屏图片/动效已让出窗口，且
            // 触发点仍在首屏回包之后。触发时重查登录态与缓存新鲜度：期间用户
            // 已开时间线（取消）或缓存已新（命中）时不再发；失败不置 didPrefetch，
            // 下次首拉成功时可再排队。取数口径跟随秒开·首屏再瘦（只拉 12 条，
            // #456 原文 50 已过期，不跟），与时间线首屏同一轻量入口（slim=1），
            // hasMore 阈值同步 12。
            let item = DispatchWorkItem {
                pendingWorkItem = nil
                guard isPrefetched() == false, let uid = SessionManager.shared.currentUser?.id else { return }
                // A4：第二次查缓存后、发请求前也复核代次——查盘期间时间线
                // 自己开页（cancelPendingPrefetch 代次 +1）时不再发请求。
                let generation = prefetchGeneration
                let bucket = BearyLocalBucket.bucket(userId: uid)
                BearyTimelineCache.load(bucket: bucket) { snap in
                    guard generation == prefetchGeneration, isPrefetched() == false else { return }
                    if let snap = snap, !snap.entries.isEmpty,
                       Date().timeIntervalSince1970 - snap.savedAt < 600 {
                        markPrefetched()
                        return
                    }
                    // 发请求前复核门控：等待期间本地变完整／切本地路即不发。
                    shouldPrefetchFromServer(userId: uid) { allowed in
                        guard allowed, generation == prefetchGeneration,
                              isPrefetched() == false,
                              SessionManager.shared.currentUser?.id == uid else { return }
                        fetchFirstPageForPrefetch(userId: uid, bucket: bucket)
                    }
                }
            }
            pendingWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
        }
    }

    /// 秒开-启动瘦身：时间线自己的首载接管时取消待发预取（在途请求不取消，
    /// 只写缓存、无界面副作用；时间线首拉会接手在途请求，不再另发一份，
    /// 见 adoptFirstPageIfInFlight）。审计 13：同时代际 +1，
    /// 让在途新鲜度检查的回包不再排队新任务。
    static func cancelPendingPrefetch() {
        prefetchGeneration += 1
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }
}
