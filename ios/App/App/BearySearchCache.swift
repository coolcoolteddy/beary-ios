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

    private static let store = BearySnapshotCacheStore(filePrefix: "beary_search_cache_", queueLabel: "beary.searchCache.io")

    struct Snapshot: Codable {
        var query: String
        var savedAt: TimeInterval
        // 旧快照解码兼容：本页不再读 users（公开／用户组已删）。
        var users: [SearchUser]
        var entries: [Entry]
        var mine: [Entry]
    }

    private static func readHistory(bucket: String) -> [Snapshot] {
        store.read([Snapshot].self, from: store.fileURL(bucket: bucket)) ?? []
    }

    /// 旧结果快照不携带当前主档发布证明，故冷启只解码并恢复关键词。
    /// 不解码日记副本、不会把旧摘要交给控制器；仍沿用同桶代次与后台 IO。
    private struct QueryOnly: Decodable { let query: String }

    static func loadLatestQuery(bucket: String, completion: @escaping (String?) -> Void) {
        store.load(bucket: bucket, transform: { (history: [QueryOnly]?) -> [QueryOnly]? in history }) { history in
            completion(history?.first?.query)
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
        store.perform(bucket: bucket) {
            var history = readHistory(bucket: bucket).filter { $0.query != query }
            history.insert(snap, at: 0)
            store.write(Array(history.prefix(historyLimit)), to: store.fileURL(bucket: bucket))
        }
    }

    static func purge(bucket: String) {
        store.purge(bucket: bucket)
    }
}
