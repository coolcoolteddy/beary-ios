import Foundation
import UIKit

// O-2 拆分：搜索（含首页缓存）（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    func cachedSearchFirstPage(q: String) -> SearchResult? {
        searchFirstPageCacheLock.lock()
        defer { searchFirstPageCacheLock.unlock() }
        guard let entry = searchFirstPageCache[q] else { return nil }
        guard entry.accountId == authAccountId,
              Date().timeIntervalSince(entry.at) < Self.searchFirstPageTTL else {
            searchFirstPageCache.removeValue(forKey: q)
            return nil
        }
        return entry.result
    }

    /// 写缓存：只由 search(q:completion:) 的网络回包调用，入参 accountId /
    /// epoch 为发起时捕获的值（见 search）。写入前凭 isStaleAccountLoad
    /// 复核：发起后已切号的晚到回包不落盘（此处再守一次，防以后新增调用方
    /// 漏传）；写入时先清过期条目（不等下次同词查询才删），再按容量上限
    /// 淘最旧条目；最后按捕获的账号与同一 now 落盘，不再读现值。
    /// 锁内读 authAccountId/authEpoch 与 cachedSearchFirstPage 同口径
    /// （authStateQueue 与 searchFirstPageCacheLock 是两个不同队列，
    /// 无嵌套反向持有）。
    func storeSearchFirstPage(q: String, result: SearchResult, accountId: Int?, epoch: Int) {
        searchFirstPageCacheLock.lock()
        defer { searchFirstPageCacheLock.unlock() }
        guard !Self.isStaleAccountLoad(requestAccountId: accountId, requestEpoch: epoch, currentAccountId: authAccountId, currentEpoch: authEpoch) else { return }
        let now = Date()
        let expiredKeys = searchFirstPageCache.filter { now.timeIntervalSince($0.value.at) >= Self.searchFirstPageTTL }.map(\.key)
        for key in expiredKeys {
            searchFirstPageCache.removeValue(forKey: key)
        }
        while searchFirstPageCache.count >= Self.searchFirstPageCacheMaxEntries,
              let oldestKey = searchFirstPageCache.min(by: { $0.value.at < $1.value.at })?.key {
            searchFirstPageCache.removeValue(forKey: oldestKey)
        }
        searchFirstPageCache[q] = (at: now, accountId: accountId, result: result)
    }

    @discardableResult
    func search(q: String, completion: @escaping (Result<SearchResult, APIError>) -> Void) -> URLSessionDataTask? {
        if let cached = cachedSearchFirstPage(q: q) {
            // 与网络回包同一异步口径：调用方在回调里切主线程并凭序号守卫
            // 丢弃旧回包，同步回包会打乱该时序，故仍异步回包；无在途任务可取消。
            DispatchQueue.global(qos: .userInitiated).async { completion(.success(cached)) }
            return nil
        }
        // 发起时捕获（账号 ID，authEpoch）：回包写缓存前凭它复核，
        // 发起后切号的晚到回包不落盘（见 storeSearchFirstPage）。
        // 回包本身仍原样交调用方（调用方凭序号守卫丢弃旧回包做展示），
        // 本处只守缓存写入，不改投递语义。
        let requestAccountId = authAccountId
        let requestEpoch = authEpoch
        return search(q: q, before: nil, beforeId: nil) { [weak self] result in
            if case .success(let data) = result {
                self?.storeSearchFirstPage(q: q, result: data, accountId: requestAccountId, epoch: requestEpoch)
            }
            completion(result)
        }
    }

    /// sweep32-2 搜索翻页：服务端游标与列表同口径——日记组（entries/mine）
    /// 按 created_at DESC + id DESC，传 before（末条 created_at 毫秒）+
    /// before_id（末条 id）取下一批（各 LIMIT 20）；用户组按 id 升序，只传
    /// before_id（末条用户 id，id > before_id）取下一批（LIMIT 8）。
    /// 注意同一请求的三组共用同一套游标参：调用方翻页时按组各发一请求、
    /// 只取该组结果（见 BearySearchViewController.loadMore），不把一组的
    /// 游标套到另一组，否则会重复或漏项。
    @discardableResult
    func search(q: String, before: Int?, beforeId: String?, completion: @escaping (Result<SearchResult, APIError>) -> Void) -> URLSessionDataTask? {
        var query: [String: String] = ["q": q]
        if let beforeValue = before {
            query["before"] = "\(beforeValue)"
        }
        if let beforeIdValue = beforeId, !beforeIdValue.isEmpty {
            query["before_id"] = beforeIdValue
        }
        return request("/beary/api/search", query: query, completion: completion)
    }
}
