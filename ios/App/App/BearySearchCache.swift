import UIKit

// O-2 拆分：搜索首屏磁盘快照（账号隔离桶）（自 BearySearchViewController.swift 纯搬移，零行为变化）

/// 搜索首屏磁盘快照：只存最近 historyLimit 条查询的首屏结果（新在前、
/// 同词去重），每条 query + users≤8 + entries≤20 + mine≤20 + savedAt。
/// 桶按账号隔离（有号用号、无号 "local"，见下方 bucket）；
/// 退出时由 SessionManager.purgeLocalSnapshots 同清。
/// 只存服务端成功回包的首屏（断网本地 FTS 结果不存，下次冷启可重算）。
enum BearySearchCache {
    static let historyLimit = 3
    static let usersLimit = 8
    static let entriesLimit = 20
    static let mineLimit = 20

    /// 搜索快照桶（原 BearyFeedCache.bucket 口径：有号用号、无号 "local"；
    /// 冷启 /me 未回包时用上次已知用户 id；BearyFeedCache 随广场页删了，口径搬过来）。
    static func bucket(userId: Int?) -> String {
        if let id = userId { return "\(id)" }
        return "local"
    }

    /// 上次已知登录用户 id（冷启桶提示；key 沿用原 BearyFeedCache 的，旧安装已存的值继续用）。
    static func lastKnownUserId() -> Int? {
        let v = UserDefaults.standard.integer(forKey: BearyLocalBucket.lastUserIdKey)
        return v == 0 ? nil : v
    }

    private static let filePrefix = "beary_search_cache_"
    private static let ioQueue = DispatchQueue(label: "beary.searchCache.io", qos: .utility)

    struct Snapshot: Codable {
        var query: String
        var savedAt: TimeInterval
        // 旧快照解码兼容：本页不再读 users（公开／用户组已删）。
        var users: [SearchUser]
        var entries: [Entry]
        var mine: [Entry]
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    /// 代次屏障（同磁盘快照审计口径）：purge 同步推进代次、
    /// 删除进 ioQueue；purge 前排队的写在执行时因代次已变被弃写，不再
    /// 重新创建刚删除的旧账号缓存。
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

    private static func readHistory(bucket: String) -> [Snapshot] {
        guard let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return (try? decoder.decode([Snapshot].self, from: data)) ?? []
    }

    private static func writeHistory(bucket: String, history: [Snapshot]) {
        guard let url = fileURL(bucket: bucket) else { return }
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        guard let data = try? encoder.encode(history) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        // 搜索快照含查询词与条目、可重算，不进设备备份（每次写后重设）。
        FileManager.excludeFromBackup(url)
    }

    /// 读最近历史（新在前）；无文件/损坏返回 []。读盘 + 解码在缓存 IO
    /// 队列，回包到主线程；桶已换时旧回包由调用方 searchSeq 守卫丢弃。
    static func load(bucket: String, completion: @escaping ([Snapshot]) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            let history = readHistory(bucket: bucket)
            let result = capturedGeneration == generation(for: bucket) ? history : []
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// 存一条查询的首屏结果：同词去重、新在前、截断到 historyLimit 条。
    /// 各组截到首屏页宽（用户组 8、日记组 20，与 updateSearchPagination
    /// 的页宽一致）；写盘异步进行，调用方先应用界面、不等写盘。
    static func save(bucket: String?, query: String, result: SearchResult) {
        guard let bucket = bucket, !bucket.isEmpty, !query.isEmpty else { return }
        let snap = Snapshot(
            query: query,
            savedAt: Date().timeIntervalSince1970,
            users: Array((result.users ?? []).prefix(usersLimit)),
            entries: Array((result.entries ?? []).prefix(entriesLimit)),
            mine: Array((result.mine ?? []).prefix(mineLimit))
        )
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            var history = readHistory(bucket: bucket).filter { $0.query != query }
            history.insert(snap, at: 0)
            writeHistory(bucket: bucket, history: Array(history.prefix(historyLimit)))
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
