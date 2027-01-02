import Foundation

/// 持久同步脏表（outbox，本地化批2支5）：本机已改、尚未确认推到
/// 同步路对端的条目登记。旧口径没有显式脏表——推集合每轮靠
/// localOrigin／回收站／deviceOnly 现场重算，iCloud 待发集只活在
/// 内存（引擎状态落盘恢复时 pending 清掉重派生），失败也没有退避时刻，重启后
/// attempts 与下次重试时间全丢。本表把「哪篇脏、什么操作、失败
/// 几次、何时再试、最近一次错」落盘，重启后原样恢复：kick 先
/// reconcile（重算集合只作播种与兜底，不再是唯一真相），退避
/// 未到期且无到期项时日记腿不跑、由定时器到期再 kick。
///
/// 文件与同步状态文件同款：Application Support 下与账号桶平行的
/// 单文件 beary_entry_sync_-1_outbox.json、原子写。日记是单桶
/// （localBucketAccountId = -1，不认登录账号），脏表随单桶共用
/// 一份，accountId 参数只作调用方身份、不分文件。不进账号桶
/// 目录——commitFullSync 换盘（staging→活盘）会把桶内非日文件
/// 一并换掉，脏表不能随换盘消失。清单桶时随 purgeAccount
/// 一并删（见 BearyEntrySyncStore.purgeAccount）。
/// 损坏按空表处理：reconcile 会按 localOrigin／回收站重新播种，
/// 丢的只是 attempts／退避时刻，不丢条目本身。
enum BearySyncOutbox {

    /// 脏操作：save = 本机新版待推；delete = 对端副本待删
    /// （回收站条目、只留本机篇的旧对端副本）。
    enum Op: String, Codable, Equatable {
        case save
        case delete
    }

    struct Item: Codable, Equatable {
        var entryId: String
        var op: Op
        /// 已失败轮次（成功确认即摘表，不留成功计数）。
        var attempts: Int
        /// 下次可重试时刻（毫秒戳）；新登记即登记时刻（立即可试）。
        var nextRetryAtMs: Int
        /// 最近一次失败摘要（内部排障用，不展示给用户，截断落盘）。
        var lastError: String?
        /// 停自动重试的原因（分类 kind 的 rawValue，如
        /// storageFull）：非空时退避门恒拦、定时器不排，
        /// 等用户处理后手动同步（force 绕过退避门）；成功
        /// 摘表或换一种失败记账时清。旧文件无此键解 nil。
        var blockedReason: String? = nil
        var updatedAtMs: Int
    }

    /// 首退避秒数：失败后半分钟再试，给断网／对端重启留恢复窗，
    /// 又不让用户等太久；之后指数翻倍、封顶半小时。
    static let baseBackoffSeconds: Double = 30
    static let maxBackoffSeconds: Double = 30 * 60

    private static let lock = NSLock()

    static func fileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("beary_entry_sync_-1_outbox.json")
    }

    // MARK: - 退避口径（纯函数，单测直测）

    /// 第 attempts 次失败后的退避秒数：30s 起指数翻倍、封顶
    /// 30 分钟，再乘 0.8–1.2 的 jitter（jitterUnit 由调用方给
    /// 0...1，生产传随机、单测传定值）——多设备同刻失败不齐步
    /// 重试撞对端。封顶在 jitter 之后再钳一次，永不超半小时。
    static func backoffSeconds(attempts: Int, jitterUnit: Double) -> Double {
        let exponent = Double(max(0, min(attempts - 1, 10)))
        let base = min(maxBackoffSeconds, baseBackoffSeconds * pow(2, exponent))
        let jitter = 0.8 + 0.4 * min(1, max(0, jitterUnit))
        return min(maxBackoffSeconds, base * jitter)
    }

    /// 退避门判定：表非空、每一项都失败过且未到期时回最早到期
    /// 时刻（调用方据此跳过本轮并设定时器）；有任一项到期
    /// （含新登记 attempts 为 0 的项）即回 nil——新脏篇不被旧
    /// 失败的退避拖住，整轮照常跑（推集合本就整批重算）。
    /// 停自动重试项（blockedReason 非空，如 iCloud 空间满）
    /// 永不到期：全表只剩这类项时回 Int.max 哨兵，调用方
    /// 据此只拦不排定时器，等用户手动同步。blockedReason
    /// 带路后缀（storageFull:icloud／storageFull:lan）：
    /// 只拦同一条路，另一条路照常跑（iCloud 满不饿死
    /// 局域网，反之亦然）；roadKey 为 nil 时全拦。
    static func backoffUntilMs(items: [Item], nowMs: Int,
                               roadKey: String? = nil) -> Int? {
        guard !items.isEmpty else { return nil }
        var earliest: Int?
        var hasBlocked = false
        for item in items {
            if let blockedReason = item.blockedReason {
                // 非本路的 blocked 跳过继续扫：表里同时有两条
                // 路的 blocked 时，本路那条仍须拦住本路；只有
                // 全表无本路 blocked、无退避未到期项时才放行
                // （另一条路跑成功摘表或失败改记本路原因）。
                if let roadKey, blockedReason.contains(":"),
                   !blockedReason.hasSuffix(":" + roadKey) {
                    continue
                }
                hasBlocked = true
                continue
            }
            if item.attempts == 0 || item.nextRetryAtMs <= nowMs { return nil }
            earliest = min(earliest ?? item.nextRetryAtMs, item.nextRetryAtMs)
        }
        if let earliest { return earliest }
        return hasBlocked ? Int.max : nil
    }

    /// 日记腿成功收尾后剩余 save 项的处置（纯函数，单测直测）：
    /// 仍在本地待推集合（localOnly 非只留本机）里、却没被本轮
    /// 拉回确认的 = unconfirmed（推不出去，不能假报已同步）；
    /// 已不在本地待推集合的 = stale（条目已删／已转只留本机／
    /// 残留登记），摘表自愈，不再让「几篇等待同步」永久挂着。
    static func remainingSaveDisposition(
        remainingSaveIds: Set<String>, localPendingIds: Set<String>
    ) -> (stale: Set<String>, unconfirmed: Set<String>) {
        (stale: remainingSaveIds.subtracting(localPendingIds),
         unconfirmed: remainingSaveIds.intersection(localPendingIds))
    }

    // MARK: - 读写（锁内读-改-写，文件小、原子写）

    static func load(accountId: Int) -> [Item] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked(accountId: accountId)
    }

    private static func loadLocked(accountId: Int) -> [Item] {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let decoded = BearyStoreSchema.decodeArray(
                  Item.self, from: data, decoder: JSONDecoder()) else { return [] }
        if !decoded.badRawItems.isEmpty {
            BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
        }
        let items = decoded.items
        // 同 id 重复只认首条（写侧恒去重，这里防手工改坏的文件）。
        var seen = Set<String>()
        return items.filter { !$0.entryId.isEmpty && seen.insert($0.entryId).inserted }
    }

    @discardableResult
    private static func saveLocked(accountId: Int, items: [Item]) -> Bool {
        guard let url = fileURL(accountId: accountId) else { return false }
        let sorted = items.sorted { $0.entryId < $1.entryId }
        guard BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(sorted, encoder: JSONEncoder()) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// 登记／更新一项：同 id 同 op 只刷 updatedAtMs，attempts 与
    /// 退避时刻保留（重复播种不清失败计数）；op 翻转（删后恢复、
    /// 改只留本机等）是新意图，attempts 清零、立即可试。
    @discardableResult
    static func upsert(accountId: Int, entryId: String, op: Op, nowMs: Int) -> Bool {
        guard !entryId.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        var items = loadLocked(accountId: accountId)
        let index = items.firstIndex(where: { $0.entryId == entryId })
        upsertLocked(&items, index: index, entryId: entryId, op: op, nowMs: nowMs)
        return saveLocked(accountId: accountId, items: items)
    }

    private static func upsertLocked(_ items: inout [Item], index: Int?, entryId: String, op: Op, nowMs: Int) {
        if let index {
            if items[index].op != op {
                items[index] = Item(entryId: entryId, op: op, attempts: 0,
                                    nextRetryAtMs: nowMs, lastError: nil, updatedAtMs: nowMs)
            } else {
                items[index].updatedAtMs = nowMs
            }
        } else {
            items.append(Item(entryId: entryId, op: op, attempts: 0,
                              nextRetryAtMs: nowMs, lastError: nil, updatedAtMs: nowMs))
        }
    }

    /// 按现场重算集合播种：saves = localOrigin 非只留本机篇，
    /// deletes = 回收站 id＋只留本机篇（对端旧副本待删）；同 id
    /// 两边都在时 delete 胜（已删／已转只留本机不再推新版）。
    /// 表里有、现场没有的项保留不动——可能是上轮推成功但收尾
    /// 前被杀 App 的残留，下轮成功确认时摘，不凭「现场没有」
    /// 猜它已同步。回播种后的全表（退避门判定用）。
    @discardableResult
    static func reconcile(accountId: Int, saves: Set<String>, deletes: Set<String>, nowMs: Int) -> [Item] {
        lock.lock()
        defer { lock.unlock() }
        var items = loadLocked(accountId: accountId)
        // loadLocked already deduplicates IDs; keep the same array and append order.
        let pendingSaves = saves.subtracting(deletes)
        let useIndex = pendingSaves.count + deletes.count > 1
        var positions: [String: Int] = [:]
        if useIndex {
            positions.reserveCapacity(items.count)
            for index in items.indices { positions[items[index].entryId] = index }
        }
        func seed(_ entryId: String, op: Op) {
            let index = useIndex ? positions[entryId] : items.firstIndex(where: { $0.entryId == entryId })
            if useIndex, index == nil { positions[entryId] = items.count }
            upsertLocked(&items, index: index, entryId: entryId, op: op, nowMs: nowMs)
        }
        for entryId in pendingSaves where !entryId.isEmpty {
            seed(entryId, op: .save)
        }
        for entryId in deletes where !entryId.isEmpty {
            seed(entryId, op: .delete)
        }
        _ = saveLocked(accountId: accountId, items: items)
        return items
    }

    /// 一轮失败记账：命中项（entryIds 为 nil 即全表）attempts
    /// +1、按退避口径排 nextRetryAtMs、记 lastError。回命中项
    /// 里最早的下次重试时刻（定时器用）；无命中回 nil。
    /// 分类失败另带口径：minimumDelaySeconds 是对端 retryAfter
    /// 的下限（限流，本地退避与它取大、封顶 6 小时）；
    /// blockedReason 非空是停自动重试（空间满），命中项记
    /// blocked、回 Int.max 哨兵（调用方只拦不排定时器）。
    /// 非 blocked 的新失败清旧 blocked——手动重试后失败
    /// 原因已变，不再按旧原因停摆。
    struct FailureReceipt: Equatable {
        let matchedIDs: Set<String>
        let persisted: Bool
        let retryAtMs: Int?
        // A disk failure cannot count as a durable retry record. The computed
        // time is still useful to schedule one guarded in-process retry.
        let automaticRetryAtMs: Int?
    }

    @discardableResult
    static func markFailure(accountId: Int, entryIds: Set<String>? = nil,
                            error: String, nowMs: Int, jitterUnit: Double,
                            minimumDelaySeconds: Double? = nil,
                            blockedReason: String? = nil,
                            clearBlockedReason: Bool = true) -> Int? {
        let receipt = recordFailure(accountId: accountId, entryIds: entryIds, error: error,
            nowMs: nowMs, jitterUnit: jitterUnit, minimumDelaySeconds: minimumDelaySeconds,
            blockedReason: blockedReason, clearBlockedReason: clearBlockedReason)
        return receipt.persisted ? receipt.retryAtMs : nil
    }

    @discardableResult
    static func recordFailure(accountId: Int, entryIds: Set<String>? = nil,
                              error: String, nowMs: Int, jitterUnit: Double,
                              minimumDelaySeconds: Double? = nil,
                              blockedReason: String? = nil,
                              clearBlockedReason: Bool = true) -> FailureReceipt {
        lock.lock()
        defer { lock.unlock() }
        return prepareFailure(items: loadLocked(accountId: accountId), entryIds: entryIds,
            error: error, nowMs: nowMs, jitterUnit: jitterUnit, minimumDelaySeconds: minimumDelaySeconds,
            blockedReason: blockedReason, clearBlockedReason: clearBlockedReason) {
            saveLocked(accountId: accountId, items: $0)
        }
    }

    // Pure candidate calculation with the actual persistence receipt supplied
    // by the locked caller; allows synthetic rejected-write regression cases.
    static func prepareFailure(items original: [Item], entryIds: Set<String>? = nil,
                               error: String, nowMs: Int, jitterUnit: Double,
                               minimumDelaySeconds: Double? = nil, blockedReason: String? = nil,
                               clearBlockedReason: Bool = true,
                               persist: ([Item]) -> Bool) -> FailureReceipt {
        var items = original
        var earliest: Int?
        var automatic: Int?
        var matched = Set<String>()
        for index in items.indices {
            if let entryIds, !entryIds.contains(items[index].entryId) { continue }
            matched.insert(items[index].entryId)
            items[index].attempts += 1
            var delaySeconds = backoffSeconds(attempts: items[index].attempts, jitterUnit: jitterUnit)
            if let minimumDelaySeconds {
                delaySeconds = min(max(delaySeconds, minimumDelaySeconds), 6 * 3600)
            }
            items[index].nextRetryAtMs = nowMs + Int(delaySeconds * 1000)
            items[index].lastError = String(error.prefix(200))
            if blockedReason != nil || clearBlockedReason {
                items[index].blockedReason = blockedReason
            }
            items[index].updatedAtMs = nowMs
            if items[index].blockedReason == nil {
                automatic = min(automatic ?? items[index].nextRetryAtMs, items[index].nextRetryAtMs)
            }
            if blockedReason != nil {
                earliest = Int.max
            } else if earliest != Int.max {
                earliest = min(earliest ?? items[index].nextRetryAtMs, items[index].nextRetryAtMs)
            }
        }
        let persisted = !matched.isEmpty && persist(items)
        return FailureReceipt(matchedIDs: matched, persisted: persisted,
                              retryAtMs: earliest, automaticRetryAtMs: automatic)
    }

    /// 成功确认摘表：只摘 id 与 op 都对得上的项（save 成功不摘
    /// 同 id 后来翻转的 delete，反之亦然）。回摘后是否已空。
    @discardableResult
    static func clear(accountId: Int, entryIds: Set<String>, op: Op) -> Bool {
        guard !entryIds.isEmpty else { return load(accountId: accountId).isEmpty }
        lock.lock()
        defer { lock.unlock() }
        var items = loadLocked(accountId: accountId)
        items.removeAll { $0.op == op && entryIds.contains($0.entryId) }
        return saveLocked(accountId: accountId, items: items) && items.isEmpty
    }

    /// 清单桶时清表（随单桶一并删，见 purgeAccount）。脏表是
    /// 单桶共用一份：清某个登录账号不得删掉单桶的待推登记，
    /// 只有清单桶本身（-1）才删文件。
    static func purge(accountId: Int) {
        guard accountId == -1 else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let url = fileURL(accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
