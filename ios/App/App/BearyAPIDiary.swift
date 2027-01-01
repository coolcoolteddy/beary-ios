import Foundation
import UIKit

// O-2 拆分：日记／标签／法律文本／增量同步（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    /// 本地锁态叠加钩子：BearyAPIDiary 在 BearyCoreTests target 里，
    /// BearyDiaryLock 不在（它依赖 SessionManager，补注册会拖垮测试
    /// target 边界），故此处不直引 BearyDiaryLock，改由 App 启动时
    /// 注入（AppDelegate）；未注入（测试/扩展）时原样返回。
    static var localLockOverlay: ((EntryList) -> EntryList)?
    static var localLockOverlayEntries: (([Entry]) -> [Entry])?

    // MARK: - 日记

    func fetchEntries(
        scope: Scope,
        limit: Int = 20,
        before: Int? = nil,
        beforeId: String? = nil,
        since: Int? = nil,
        sinceId: String? = nil,
        vis: String? = nil,
        forceRefresh: Bool = false,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        var q: [String: String] = ["scope": scope.rawValue, "limit": "\(min(max(limit, 1), 50))"]
        // 时间线可见性筛子（scope=timeline）：vis=all 时不发参数（= 缺省口径，
        // 默认请求与旧请求一字不差）；其余四档才发 vis，避免旧服务端误解。
        if let v = vis, !v.isEmpty { q["vis"] = v }
        // 113 since 契约：since=<毫秒时间戳> + 可选 since_id 决胜，排序仍 DESC；
        // 其余=created_at（游标取数是调用方责任）；
        // 不带 since 的请求一字不动；since 与 before 同传 400——故 since 在途时
        // 一律不发 before/before_id（调用方误传也由本处压住，不发 400 请求）。
        if let s = since {
            q["since"] = "\(s)"
            if let sid = sinceId, !sid.isEmpty { q["since_id"] = sid }
        } else {
            if let b = before { q["before"] = "\(b)" }
            if let bid = beforeId { q["before_id"] = bid }
        }
        if let aid = scope.authorId { q["author_id"] = "\(aid)" }
        if let t = scope.tagValue { q["tag"] = t }
        // A-P0-2：只缓存无游标、无 since 的首页（切 tab 重进命中）；
        // 翻页（before）、增量同步（since）、gap-fill 一律走网络，
        // 同步完整性不受缓存影响。
        let firstPageTTL: TimeInterval? = (before == nil && beforeId == nil && since == nil) ? Self.getCacheTTL : nil
        // 服务端无 face_locked 列：回包先叠本地锁态再交调用方，
        // 否则各列表页刷新后上锁篇遮罩消失（见 BearyDiaryLock）。
        request("/beary/api/entries", query: q, cacheTTL: firstPageTTL, forceRefresh: forceRefresh) { (result: Result<EntryList, APIError>) in
            completion(result.map { Self.localLockOverlay?($0) ?? $0 })
        }
    }

    /// 我的标签：GET /beary/api/tags → [BearyTag]（登录；失败原样回传，调用方按无旧标签处理）。
    func fetchMyTags(completion: @escaping (Result<[BearyTag], APIError>) -> Void) {
        request("/beary/api/tags") { (result: Result<MyTagsResponse, APIError>) in
            switch result {
            case .success(let resp): completion(.success(resp.tags ?? []))
            case .failure(let error): completion(.failure(error))
            }
        }
    }

    /// 法律文本：GET /beary/api/legal?doc=<doc>（公开接口，无需登录）。
    /// suppressUnauthorized: true——游客在登录页同样拉取，401 只作失败回传，
    /// 绝不能触发 onUnauthorized 把已登录账号踢下线（原 URLSession 直调无此副作用）。
    /// 其余走统一出口：专用会话、Origin 头、BearyAppLog.api、GET 网络错重试 1 次。
    @discardableResult
    func fetchLegalText(doc: String, lang: String, completion: @escaping (Result<LegalTextResponse, APIError>) -> Void) -> URLSessionDataTask? {
        request("/beary/api/legal", query: ["doc": doc, "lang": lang], suppressUnauthorized: true, completion: completion)
    }

    /// 113 since 增量取数（含截断 gap-fill）：首发 since 一页（limit 50 封顶）；
    /// 未截断（< limit）即返回；截断时（== limit）以末条为 before 游标向后
    /// 续拉，直到撞见 knownIds（旧表头）或页不满或最多再拉 4 页——>50 条新篇
    /// 的缺口由此补齐，不靠下次刷新（下次游标已是最新，缺口永不到）。
    /// 补拉页失败、或 4 页耗尽仍未撞见旧表头时，entries 只是已收集到的新篇、
    /// 中间有缺口，以 hasGap=true 返回（不整批作废、也不谎报成功）；调用方
    /// 不得把游标推进到缺口之外，须置失败态并给重试/回落全量入口。
    /// 首发 since 失败时原样返回失败，调用方回落全量口径。sortKey 由调用方
    /// 按 scope 给（其余=createdAt），取不到
    /// 游标时停拉、同样记缺口。返回首包 EntryList 供调用方取计数
    /// （since 回包仅不含 recent_published）。
    func fetchEntriesSince(
        scope: Scope,
        since: Int,
        sinceId: String?,
        sortKey: @escaping (Entry) -> Int?,
        knownIds: Set<String>,
        vis: String? = nil,
        completion: @escaping (Result<EntriesSinceResult, APIError>) -> Void
    ) {
        fetchEntries(scope: scope, limit: 50, since: since, sinceId: sinceId, vis: vis) { [weak self] result in
            guard let strongSelf = self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let list):
                let collected = list.entries ?? []
                guard collected.count >= 50 else {
                    completion(.success(EntriesSinceResult(entries: collected, firstList: list, hasGap: false)))
                    return
                }
                strongSelf.fetchSinceGap(
                    scope: scope, sortKey: sortKey, knownIds: knownIds,
                    collected: collected, firstList: list, remainingPages: 4, vis: vis, completion: completion
                )
            }
        }
    }

    func fetchSinceGap(
        scope: Scope,
        sortKey: @escaping (Entry) -> Int?,
        knownIds: Set<String>,
        collected: [Entry],
        firstList: EntryList,
        remainingPages: Int,
        vis: String? = nil,
        completion: @escaping (Result<EntriesSinceResult, APIError>) -> Void
    ) {
        guard remainingPages > 0,
              let last = collected.last,
              let lastKey = sortKey(last), let lastId = last.id, !lastId.isEmpty else {
            // 页数耗尽或取不到游标：未接上旧表头，记缺口（不谎报成功）。
            completion(.success(EntriesSinceResult(entries: collected, firstList: firstList, hasGap: true)))
            return
        }
        fetchEntries(scope: scope, limit: 50, before: lastKey, beforeId: lastId, vis: vis) { [weak self] result in
            guard let strongSelf = self else { return }
            switch result {
            case .failure:
                // gap-fill 页失败：返回已收集的新篇、记缺口，不整批作废。
                completion(.success(EntriesSinceResult(entries: collected, firstList: firstList, hasGap: true)))
            case .success(let list):
                let batch = list.entries ?? []
                if batch.isEmpty {
                    // 服务端已无更旧条目：旧表头在服务端已不存在，无可补的缺口。
                    completion(.success(EntriesSinceResult(entries: collected, firstList: firstList, hasGap: false)))
                    return
                }
                var merged = collected
                var hitKnown = false
                // 页内/跨页去重（2026-12-13 同类审计）：游标边界重叠时
                // batch 与 collected、batch 内部都可能同 id 重复。
                var seenIds = Set(collected.compactMap { $0.id })
                for entry in batch {
                    if let entryId = entry.id, knownIds.contains(entryId) {
                        hitKnown = true
                        break
                    }
                    if let entryId = entry.id, !entryId.isEmpty {
                        if seenIds.contains(entryId) { continue }
                        seenIds.insert(entryId)
                    }
                    merged.append(entry)
                }
                if hitKnown || batch.count < 50 {
                    // 已接上旧表头，或已到服务端最旧处（短页，无更多可拉）。
                    completion(.success(EntriesSinceResult(entries: merged, firstList: firstList, hasGap: false)))
                } else {
                    strongSelf.fetchSinceGap(
                        scope: scope, sortKey: sortKey, knownIds: knownIds,
                        collected: merged, firstList: firstList,
                        remainingPages: remainingPages - 1, completion: completion
                    )
                }
            }
        }
    }

    /// Compatibility quote lookup, solely for a caller's verified existing
    /// legacy account. Same endpoint and lock overlay as ordinary fetchEntry,
    /// but explicitly bound to the checked token (no shared-cookie retry).
    func fetchLegacyQuote(id: String, token: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        let safe = id.urlPathEscaped
        requestWithToken("/beary/api/entries/\(safe)", token: token) { (result: Result<Entry, APIError>) in
            completion(result.map { Self.localLockOverlayEntries?([$0]).first ?? $0 })
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        let safe = id.urlPathEscaped
        // A-P0-2：单篇详情 45s 缓存（编辑／删帖等写请求成功即清缓存）。
        // 同列表口径：回包叠本地锁态，详情页据此遮罩／验锁不靠旧副本。
        request("/beary/api/entries/\(safe)", cacheTTL: Self.getCacheTTL) { (result: Result<Entry, APIError>) in
            completion(result.map { Self.localLockOverlayEntries?([$0]).first ?? $0 })
        }
    }
}
