import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：共享在途加载器（自 BearyEntrySync.swift 纯搬移，零行为变化）

/// C3 地图日记入口（r17）：地图页从全量日记派生地点组展示；账号、数据范围、
/// 排序与游标一致的请求共用在途结果，不重复发网络、不各持一份重复内存全文。
///
/// 措辞修正：两页现行都不写盘，只各持一份内存全文——本修法去掉的是重复
/// 网络请求与重复内存全文，不是“去掉重复写盘”。存档读的是既有按日落盘
/// （BearyEntrySyncStore），不新增写盘口。
///
/// 取数顺序（同一请求键内）：
///   1. 内存短缓存：60 秒内同一账号同一 scope 的完整网络结果，直接复用；
///   2. 按日存档：仅 timeline scope 时读盘；完整（完成标记＋篇数对上）
///      即直接回；半截盘先把可读日当部分结果画出来、后台再拉网络补全，
///      不整单丢弃；无可读日才回落网络。游客读 -1 桶存档按完整结果回
///      （不落网络）；登录账号存档/网络结果与 -1 桶残留篇合并；
///   3. 网络游标分页：limit 50、上限 10 页（与两页现行 cap 同值），在途的
///      同键请求挂到同一批回包上，不另发请求。
/// 截断语义统一（落地前置）：地图此前截断直接成表无标记。
/// 现统一由本加载器出 isCapped（第 10 页仍满 50 篇）与续拉游标
/// （resumeBefore/resumeBeforeId/resumePage），地图据此补截断标记并得续拉游标。
///
/// 校验与清理：每次交付前校验账号（当前登录 id == 发起时 id）与会话代次
/// （BearyAPI.authEpoch，退出/401 时递增）；任一不符即丢弃，不写回页面。
/// 内存短缓存与在途表只活内存，退出/401 时由 SessionManager 的
/// purgeLocalSnapshotsForCurrentAccount 调 invalidateAll() 清掉（盘上按日
/// 存档走既有的 BearyEntrySyncStore.purgeAccount）；切账号不走 purge，
/// 靠请求键里的 viewerId 与代次校验隔离，旧账号结果不会递给新账号。
/// 调用方须在主线程调 load/loadResuming/invalidateAll；回包一律回主线程。
final class BearySharedEntryLoader {
    static let shared = BearySharedEntryLoader()

    /// 一次全量取数的结果（完整或中断后的部分结果）。
    struct SharedEntryLoad {
        /// 全量日记（服务端序 created_at DESC, id DESC；部分结果时为已收页）。
        var entries: [Entry]
        /// 是否触顶：10 页拉满且第 10 页仍满 50 篇（仅展示最近拉取的 500 篇）。
        var isCapped: Bool
        /// 是否中断后的部分结果（失败发生在已收页之后，或翻页提前终止：
        /// 满页无可用游标、游标未推进——结果可能不完整，不当完整结果）。
        var isPartial: Bool
        /// 中断续拉游标（isPartial 时有效；触顶完整时亦带末页游标供按需续拉新一批）。
        var resumeBefore: Int?
        var resumeBeforeId: String?
        var resumePage: Int
        /// 来源：存档 / 网络 / 内存短缓存。地图页据此区分半截存档
        /// 先画（终态仍在途）与网络中途失败的部分结果。
        var source: Source
        enum Source { case archive, network, memory }
    }

    /// 请求键：数据范围（scope 文本 + 作者 id）+ 观看者账号。
    /// timeline 与 author(authorId) 是不同范围，不共用；同一作者、同一
    /// 观看者、同一排序与游标的请求才共用在途结果。
    struct RequestKey: Hashable {
        var scopeKey: String
        var viewerId: Int?
    }

    private struct Waiter {
        var epoch: Int
        var viewerId: Int?
        var completion: (SharedEntryLoad?) -> Void
    }

    private struct InFlight {
        var waiters: [Waiter]
        /// 本次加载的唯一标识：退出/401 清理只清表不取消网络任务，
        /// 旧回调回包时凭它校验——同键的新加载已占位时旧结果不得结算。
        var loadId: UUID
    }

    private struct MemoryEntry {
        var load: SharedEntryLoad
        var epoch: Int
        var viewerId: Int?
        var fetchedAt: Date
    }

    /// 分页常量：与两页现行 cap 同值（10 页 × 50 篇）。
    static let pageLimit = 50
    static let maxPages = 10
    /// 内存短缓存有效期：连续打开地图只同步一次；过期后重新取数，
    /// 不拿旧内存当长期真相（长期真相仍是存档与网络）。
    static let memoryTTL: TimeInterval = 60

    private let archiveQueue = DispatchQueue(label: "com.beary.shared-entry-archive", qos: .utility)
    private var memoryCache: [RequestKey: MemoryEntry] = [:]
    private var inFlight: [RequestKey: InFlight] = [:]

    private init() {}

    /// 请求键：scope 文本 + 作者 id（timeline 无作者 id）。
    static func key(for scope: BearyAPI.Scope, viewerId: Int?) -> RequestKey {
        let authorPart = scope.authorId.map { "\($0)" } ?? "-"
        return RequestKey(scopeKey: "\(scope.rawValue):\(authorPart)", viewerId: viewerId)
    }

    /// 全量取数：内存 → 存档（仅 timeline；完整直接回、半截先画再补）→ 网络（在途共用）。
    /// completion 在主线程调；半截盘时先调一次部分结果（isPartial），网络终态
    /// 再调一次，其余情形只调一次；nil 表示首页面失败（无任何数据可展示）。
    /// 调用方须容忍两次回包、以终态为准（两页的 applySharedLoad 均已按此
    /// 处理：部分结果先画、终态再替换）。
    func load(scope: BearyAPI.Scope, completion: @escaping (SharedEntryLoad?) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.load(scope: scope, completion: completion) }
            return
        }
        let viewerId = SessionManager.shared.currentUser?.id
        let epoch = BearyAPI.shared.authEpoch
        let key = Self.key(for: scope, viewerId: viewerId)
        let waiter = Waiter(epoch: epoch, viewerId: viewerId, completion: completion)
        if let cached = memoryCache[key],
           cached.epoch == epoch,
           cached.viewerId == viewerId,
           Date().timeIntervalSince(cached.fetchedAt) < Self.memoryTTL {
            var hit = cached.load
            hit.source = .memory
            deliver(waiter: waiter, load: hit)
            return
        }
        if inFlight[key] != nil {
            inFlight[key]?.waiters.append(waiter)
            return
        }
        let loadId = UUID()
        inFlight[key] = InFlight(waiters: [waiter], loadId: loadId)
        // 存档路：仅本人 timeline scope 时读盘。完整存档直接回；半截盘
        // （完成标记＋篇数对不上）不再整单丢弃——先把可读日画出来，
        // 再走网络补全（缓存优先：先画缓存、后台再刷新）。无可读日才走网络。
        // 本地化批3支10：游客（从未登录）读 -1 桶存档，不再落网络 401
        // 失败页；登录过又退出/身份未确认（hasPriorSession）不读 -1，
        // 游客篇不串给旧账号态。登录账号存档与 -1 桶残留篇（登录并入
        // 未完成保留的源篇）合并展示，网络终态同样并入、不被整批替换掉。
        let archiveAccountId = viewerId
            ?? (SessionManager.shared.hasPriorSession ? nil : BearyEntrySyncStore.localBucketAccountId)
        if case .timeline = scope, let archiveId = archiveAccountId {
            archiveQueue.async { [weak self] in
                let complete = BearyEntrySyncStore.loadAllEntries(accountId: archiveId)
                let readable = complete ?? BearyEntrySyncStore.loadReadableEntries(accountId: archiveId)
                    ?? BearyEntrySyncStore.loadReadableEntries(accountId: archiveId, requireCompletionMarker: false)
                // 登录态另读 -1 桶残留篇待合并；游客态主桶即 -1，不重复读。
                let guestEntries: [Entry] = viewerId == nil ? [] : (
                    BearyEntrySyncStore.loadReadableEntries(accountId: BearyEntrySyncStore.localBucketAccountId)
                        ?? BearyEntrySyncStore.loadReadableEntries(
                            accountId: BearyEntrySyncStore.localBucketAccountId,
                            requireCompletionMarker: false)
                        ?? [])
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if viewerId == nil {
                        // 游客存档即全部真相（无服务端可补）：完整/可读/空
                        // 都按完整结果回，不发网络、不亮失败态；暗格/上锁
                        // 过滤仍归地图页 applySharedLoad。
                        let load = SharedEntryLoad(
                            entries: readable ?? [], isCapped: false, isPartial: false,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.finish(key: key, load: load, cache: false, loadId: loadId)
                    } else if let entries = complete {
                        let load = SharedEntryLoad(
                            entries: BearyEntrySyncStore.mergingArchiveEntries(into: entries, guest: guestEntries),
                            isCapped: false, isPartial: false,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.finish(key: key, load: load, cache: false, loadId: loadId)
                    } else if let entries = readable {
                        // 半截盘先画：只结算给在途等待者，不清在途表、不进
                        // 内存短缓存，随后网络补全再结算一次终态。
                        let partial = SharedEntryLoad(
                            entries: BearyEntrySyncStore.mergingArchiveEntries(into: entries, guest: guestEntries),
                            isCapped: false, isPartial: true,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.deliverKeepingFlight(key: key, load: partial, loadId: loadId)
                        self.startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId, guestEntries: guestEntries)
                    } else if !guestEntries.isEmpty {
                        // 账号存档取不到、只有 -1 残留篇：先画残留篇，
                        // 网络终态再并入同一批，不整批替换丢掉。
                        let partial = SharedEntryLoad(
                            entries: BearyEntrySyncStore.mergingArchiveEntries(into: [], guest: guestEntries),
                            isCapped: false, isPartial: true,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.deliverKeepingFlight(key: key, load: partial, loadId: loadId)
                        self.startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId, guestEntries: guestEntries)
                    } else {
                        self.startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId, guestEntries: guestEntries)
                    }
                }
            }
            return
        }
        startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId)
    }

    /// 中断续拉：从上轮成功页的游标继续翻页，existing 为已收页（调用方持有），
    /// 回包为合并后的全量（完整或再次中断的部分结果）。不参与在途共用
    /// （续拉是失败恢复路，极少并发），完整回包仍进内存短缓存。
    func loadResuming(
        scope: BearyAPI.Scope,
        resumeBefore: Int,
        resumeBeforeId: String,
        resumePage: Int,
        existing: [Entry],
        // A map resume carries a filtered, owner-bound prefix. Never publish
        // that prefix to timeline consumers, even if delivery is cancelled.
        cacheResult: Bool = true,
        completion: @escaping (SharedEntryLoad?) -> Void
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.loadResuming(scope: scope, resumeBefore: resumeBefore, resumeBeforeId: resumeBeforeId, resumePage: resumePage, existing: existing, cacheResult: cacheResult, completion: completion)
            }
            return
        }
        let viewerId = SessionManager.shared.currentUser?.id
        let epoch = BearyAPI.shared.authEpoch
        let key = Self.key(for: scope, viewerId: viewerId)
        let waiter = Waiter(epoch: epoch, viewerId: viewerId, completion: completion)
        var seenIds = Set<String>()
        for entry in existing {
            if let id = entry.id, !id.isEmpty { seenIds.insert(id) }
        }
        let page = (before: resumeBefore, beforeId: resumeBeforeId, number: resumePage)
        // 功能本地化续查 16：游客／本地路／本地完整续拉不打服务器，
        // 以本地存档与已收页并集为准整批回（完整结果、无续拉游标）；
        // 本地不完整的存量账号仍走网络续拉补旧篇，云路行为不变。
        if case .timeline = scope {
            let archiveId = viewerId
                ?? (SessionManager.shared.hasPriorSession ? nil : BearyEntrySyncStore.localBucketAccountId)
            let localRoad = viewerId.map {
                BearyEntrySync.shared.roadKind(for: $0) == .local
            } ?? true
            if let archiveId = archiveId {
                archiveQueue.async { [weak self] in
                    let complete = BearyEntrySyncStore.loadAllEntries(accountId: archiveId)
                    guard localRoad || complete != nil else {
                        DispatchQueue.main.async {
                            self?.fetchNetworkPage(key: key, scope: scope, page: page, collected: existing, seenIds: seenIds) { [weak self] load in
                                guard let self = self else { return }
                                if cacheResult, let load = load, !load.isPartial {
                                    self.memoryCache[key] = MemoryEntry(load: load, epoch: epoch, viewerId: viewerId, fetchedAt: Date())
                                }
                                self.deliver(waiter: waiter, load: load)
                            }
                        }
                        return
                    }
                    let readable = complete ?? BearyEntrySyncStore.loadReadableEntries(accountId: archiveId)
                        ?? BearyEntrySyncStore.loadReadableEntries(accountId: archiveId, requireCompletionMarker: false)
                        ?? []
                    let merged = BearyEntrySyncStore.mergingArchiveEntries(into: readable, guest: existing)
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        let load = SharedEntryLoad(
                            entries: merged, isCapped: false, isPartial: false,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive)
                        self.deliver(waiter: waiter, load: load)
                    }
                }
                return
            }
        }
        fetchNetworkPage(key: key, scope: scope, page: page, collected: existing, seenIds: seenIds) { [weak self] load in
            guard let self = self else { return }
            if cacheResult, let load = load, !load.isPartial {
                self.memoryCache[key] = MemoryEntry(load: load, epoch: epoch, viewerId: viewerId, fetchedAt: Date())
            }
            self.deliver(waiter: waiter, load: load)
        }
    }

    /// 退出/401 清理：清内存短缓存与在途表；在途等待者按失败结算（nil），
    /// 页面走既有失败态，不悬在加载态。
    func invalidateAll() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.invalidateAll() }
            return
        }
        memoryCache.removeAll()
        let pending = inFlight
        inFlight.removeAll()
        for (_, flight) in pending {
            for waiter in flight.waiters {
                deliver(waiter: waiter, load: nil)
            }
        }
    }

    // MARK: - 内部分页（与两页现行分页同口径）

    private func startNetwork(key: RequestKey, scope: BearyAPI.Scope, fromPage: (before: Int, beforeId: String, number: Int)?, existing: [Entry], seenIds: Set<String>, loadId: UUID, guestEntries: [Entry] = []) {
        fetchNetworkPage(key: key, scope: scope, page: fromPage, collected: existing, seenIds: seenIds) { [weak self] load in
            guard let self = self else { return }
            if var load = load {
                // -1 桶残留篇并入网络终态（完整/部分同口径）：服务端
                // 列表没有这些本地篇，整批替换会把刚画出的残留篇丢掉；
                // 同 id 以网络版为准，续拉游标仍是网络末页游标不动。
                if !guestEntries.isEmpty {
                    load.entries = BearyEntrySyncStore.mergingArchiveEntries(into: load.entries, guest: guestEntries)
                }
                self.finish(key: key, load: load, cache: !load.isPartial, loadId: loadId)
            } else {
                self.finish(key: key, load: nil, cache: false, loadId: loadId)
            }
        }
    }

    /// 递归翻页：page == nil 时从头拉；page 有值时从游标续拉。
    /// 末页不满 50 篇即收尾；满 50 篇且页数到 10 即截断（isCapped）；
    /// 任一页失败时，已收页作部分结果回（isPartial + 续拉游标），
    /// 首页面失败则整体失败（nil）。
    /// 满 50 篇却无可用游标（末条缺 createdAt/id）或新游标与本页游标
    /// 相同（未推进）时停翻，按中断的部分结果回（isPartial），不当完整结果。
    private func fetchNetworkPage(
        key: RequestKey,
        scope: BearyAPI.Scope,
        page: (before: Int, beforeId: String, number: Int)?,
        collected: [Entry],
        seenIds: Set<String>,
        completion: @escaping (SharedEntryLoad?) -> Void
    ) {
        let pageNumber = page?.number ?? 1
        BearyAPI.shared.fetchEntries(scope: scope, limit: Self.pageLimit, before: page?.before, beforeId: page?.beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure:
                    if collected.isEmpty {
                        completion(nil)
                    } else {
                        completion(SharedEntryLoad(
                            entries: collected, isCapped: false, isPartial: true,
                            resumeBefore: page?.before, resumeBeforeId: page?.beforeId,
                            resumePage: pageNumber, source: .network
                        ))
                    }
                case .success(let list):
                    let pageEntries = list.entries ?? []
                    var nextCollected = collected
                    var nextSeenIds = seenIds
                    for entry in pageEntries {
                        if let id = entry.id, !id.isEmpty {
                            if nextSeenIds.contains(id) { continue }
                            nextSeenIds.insert(id)
                        }
                        nextCollected.append(entry)
                    }
                    let last = pageEntries.last
                    let isFullPage = pageEntries.count >= Self.pageLimit
                    // 满页但末条无可用游标（缺 createdAt 或 id 为空）：续翻无
                    // 入口，结果可能不完整，按中断的部分结果回，不当完整结果。
                    let hasCursor = last?.createdAt != nil && !(last?.id ?? "").isEmpty
                    if isFullPage, pageNumber < Self.maxPages, hasCursor,
                       let cursor = last?.createdAt, let lastId = last?.id {
                        // 推进校验：新游标与本页请求游标相同即服务端未推进
                        // （重复返回同一页），停翻并按部分结果回，避免翻到
                        // 10 页才停、空耗请求。
                        if page?.before == cursor && page?.beforeId == lastId {
                            BearyLog.debug(tag: "BearyEntrySync", message: "shared load cursor did not advance, stopping as partial")
                            completion(SharedEntryLoad(
                                entries: nextCollected, isCapped: false, isPartial: true,
                                resumeBefore: page?.before, resumeBeforeId: page?.beforeId,
                                resumePage: pageNumber, source: .network
                            ))
                            return
                        }
                        let nextPage = (before: cursor, beforeId: lastId, number: pageNumber + 1)
                        self.fetchNetworkPage(key: key, scope: scope, page: nextPage, collected: nextCollected, seenIds: nextSeenIds, completion: completion)
                        return
                    }
                    let capped = isFullPage && pageNumber >= Self.maxPages
                    let noCursorTruncated = isFullPage && pageNumber < Self.maxPages && !hasCursor
                    if noCursorTruncated {
                        BearyLog.debug(tag: "BearyEntrySync", message: "shared load full page has no cursor, stopping as partial")
                    }
                    // 触顶时亦带末页游标：地图“加载更多”从该游标续拉新一批
                    // （resumePage 从 1 重新计）；末页满页却无游标时不留入口。
                    completion(SharedEntryLoad(
                        entries: nextCollected, isCapped: capped, isPartial: noCursorTruncated,
                        resumeBefore: capped ? last?.createdAt : (noCursorTruncated ? page?.before : nil),
                        resumeBeforeId: capped ? last?.id : (noCursorTruncated ? page?.beforeId : nil),
                        resumePage: noCursorTruncated ? pageNumber : 1, source: .network
                    ))
                }
            }
        }
    }

    /// 半截盘先画：把一次中间结果发给当前在途等待者（逐个校验账号与
    /// 会话代次，同 deliver），但不清除在途表、不进内存短缓存——随后
    /// 的网络终态仍由 finish 结算给同一批等待者。加载标识对不上
    /// （在途表已被新加载或 invalidateAll 清掉）时直接丢弃。
    private func deliverKeepingFlight(key: RequestKey, load: SharedEntryLoad, loadId: UUID) {
        guard let flight = inFlight[key], flight.loadId == loadId else { return }
        for waiter in flight.waiters {
            deliver(waiter: waiter, load: load)
        }
    }

    /// 在途结算：发给全部等待者（逐个校验账号与会话代次），完整网络结果进内存短缓存。
    /// 先校验加载标识：旧加载的迟到回调（退出后重登同号、新请求已占同键）
    /// 不得结算新加载的等待者，也不得清掉新加载的在途表——直接丢弃。
    private func finish(key: RequestKey, load: SharedEntryLoad?, cache: Bool, loadId: UUID) {
        guard let flight = inFlight[key], flight.loadId == loadId else { return }
        inFlight[key] = nil
        if let load = load, cache, !load.isPartial, let first = flight.waiters.first {
            // 缓存记发起者的账号与代次（不用结算时现值：中途换号后结算的旧
            // 回包不得以新号名义入缓存）；下次命中时再由 load 的校验兜底。
            memoryCache[key] = MemoryEntry(load: load, epoch: first.epoch, viewerId: first.viewerId, fetchedAt: Date())
        }
        for waiter in flight.waiters {
            deliver(waiter: waiter, load: load)
        }
    }

    /// 交付守卫：账号或会话代次已变（退出/切号/401 后）的旧回包一律丢弃，
    /// 按失败结算（nil），不得写回新会话的页面。
    private func deliver(waiter: Waiter, load: SharedEntryLoad?) {
        guard waiter.epoch == BearyAPI.shared.authEpoch,
              SessionManager.shared.currentUser?.id == waiter.viewerId else {
            waiter.completion(nil)
            return
        }
        waiter.completion(load)
    }
}
// MARK: - 地图全量取数共用起步（十六遍第 7 条）

extension BearySharedEntryLoader {
    /// 地图 `fetchAllEntries` 的共用起步：代次＋游标复位＋共用加载＋代次守卫分发。
    /// 游标字段仍归各页持有——共享单例不能代持各页游标；
    /// 各页的成表消费（`applySharedLoad`）与加载态各留自己的。
    /// 语义与原代码逐行一致：`load` 的 completion 本已在主线程调（半截盘时两次），
    /// 原代码仍包一层 `DispatchQueue.main.async`，这里照旧保留。
    static func startFreshLoad(
        scope: BearyAPI.Scope,
        generation: inout Int,
        collected: inout [Entry],
        resumeBefore: inout Int?,
        resumeBeforeId: inout String?,
        resumePage: inout Int,
        interrupted: inout Bool,
        isCurrentGeneration: @escaping (Int) -> Bool,
        apply: @escaping (SharedEntryLoad?) -> Void
    ) {
        generation += 1
        collected = []
        resumeBefore = nil
        resumeBeforeId = nil
        resumePage = 1
        interrupted = false
        let capturedGeneration = generation
        shared.load(scope: scope) { load in
            DispatchQueue.main.async {
                guard isCurrentGeneration(capturedGeneration) else { return }
                apply(load)
            }
        }
    }
}
