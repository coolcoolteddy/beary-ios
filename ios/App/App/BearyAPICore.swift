import Foundation
import UIKit

// O-2 拆分：会话／鉴权状态／GET 去重缓存（自 BearyAPI.swift 纯搬移，零行为变化）

extension Notification.Name {
    static let bearyAuthEpochDidChange = Notification.Name("bearyAuthEpochDidChange")
}

extension BearyAPI {

    static var authEpochDidChange: Notification.Name { .bearyAuthEpochDidChange }

    func bumpAuthEpoch() {
        authStateQueue.sync {
            BearyPeoplePublicationFence.shared.retirePreparedRow()
            _authEpoch += 1
        }
        // Even the same account can lose its credential authority. Notify
        // existing player owners after invalidation and outside the auth lock.
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.authEpochDidChange)
        }
    }

    /// 第 7 轮 #7：加载回包过期判定（账号 ID + 鉴权代次双重校验）。
    /// 只比账号 ID 不够：A→B→A 快切后旧 A 请求回包时账号 ID 再次
    /// 相等，会通过旧校验、把过期数据写回新列表；authEpoch 在每次
    /// 权威登录态变迁时单调 +1（见 SessionManager），两次切号后
    /// 代次已变，旧回包凭代次丢弃。调用方在请求发起时同时捕获
    /// （账号 ID，authEpoch），回包时凭本方法判定；纯函数，可用
    /// 可控代次单测复现（见 BearyCoreTests 的
    /// BearyAccountLoadStalenessTests）。
    static func isStaleAccountLoad(requestAccountId: Int?, requestEpoch: Int, currentAccountId: Int?, currentEpoch: Int) -> Bool {
        requestAccountId != currentAccountId || requestEpoch != currentEpoch
    }

    /// 权威登录态提交/清态时同步更新账号身份（SessionManager 调用，
    /// 与 bumpAuthEpoch 同队列；nil = 无当前账号）。不走本方法只 bump
    /// epoch 的旧路径一律补上本调用，否则重试前的账号比对永远对不上。
    func setAuthAccountId(_ id: Int?) {
        authStateQueue.sync {
            if _authAccountId != id { BearyPeoplePublicationFence.shared.retirePreparedRow(ownerChanged: true) }
            _authAccountId = id
        }
    }

    /// A-P0-2 去重／缓存键（纯函数，可单测复现）。
    static func getDedupKey(path: String, query: [String: String], accountId: Int?, epoch: Int, responseTypeName: String) -> String {
        let sortedQuery = query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let accountPart = accountId.map { "\($0)" } ?? "local"
        return "\(accountPart)|\(epoch)|\(responseTypeName)|\(path)|\(sortedQuery)"
    }

    /// A-P0-2 缓存读：命中须在 TTL 内；过期即删、按未命中处理。
    /// 类型擦除后存 Any，读出时 as? 校验——类型对不上按未命中
    /// 处理（键已含响应类型名，正常路径不会走到这支）。
    func cachedGetValue<T>(forKey key: String) -> T? {
        getDedupLock.lock()
        defer { getDedupLock.unlock() }
        guard let entry = getCache[key], Date().timeIntervalSince(entry.at) < entry.ttl else {
            getCache.removeValue(forKey: key)
            return nil
        }
        return entry.value as? T
    }

    /// A-P0-2 缓存写：只由网络回包调用，写入前凭发起时捕获的
    /// （账号，代次）复核——发起后已切号的晚到回包不落盘（与
    /// storeSearchFirstPage 同口径）；写入时先清过期、再按容量
    /// 上限淘最旧（与搜索首屏缓存同款 50 条上限）。
    func storeGetValue<T>(_ value: T, forKey key: String, ttl: TimeInterval, accountId: Int?, epoch: Int) {
        getDedupLock.lock()
        defer { getDedupLock.unlock() }
        guard !Self.isStaleAccountLoad(requestAccountId: accountId, requestEpoch: epoch, currentAccountId: authAccountId, currentEpoch: authEpoch) else { return }
        let now = Date()
        let expiredKeys = getCache.filter { now.timeIntervalSince($0.value.at) >= $0.value.ttl }.map { $0.key }
        for expiredKey in expiredKeys {
            getCache.removeValue(forKey: expiredKey)
        }
        while getCache.count >= Self.getCacheMaxEntries,
              let oldestKey = getCache.min(by: { $0.value.at < $1.value.at })?.key {
            getCache.removeValue(forKey: oldestKey)
        }
        getCache[key] = (at: now, ttl: ttl, value: value)
    }

    /// A-P0-2 写后失效：写请求成功即清全部 GET 缓存（服务端已变，
    /// 旧缓存不得再 serve）。只清缓存，不碰在途表——在途回包是
    /// 发起前的数据，调用方凭自己的代际／序号守卫处理。
    func invalidateGetCache() {
        getDedupLock.lock()
        defer { getDedupLock.unlock() }
        getCache.removeAll()
    }

    /// A-P0-2 类型擦除：把具名 completion 包成 Any 回包的等在途者。
    /// 擦除后类型对不上（键已含类型名，正常路径不会发生）时按解码
    /// 失败回传，不静默吞掉、不 crash。
    func erasedGetWaiter<T>(for completion: @escaping (Result<T, APIError>) -> Void) -> (Result<Any, APIError>) -> Void {
        return { result in
            switch result {
            case .success(let value):
                if let typed = value as? T {
                    completion(.success(typed))
                } else {
                    completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    static func makeDedicatedSession() -> URLSession {
        let config = URLSessionConfiguration.default
        // 通用端点 session 级超时 10s（R2 P1-11：此前另有一处 60s
        // 死赋值被本值覆盖、注释与实际漂移，现只留一处、行为不变）；
        // 长耗时端点走 defaultTimeout 表经 req.timeoutInterval 放宽。
        // 断网时等网络恢复再发、不立即失败；整资源上限 300s。
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 300
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 6
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.urlCache = nil
        return URLSession(configuration: config, delegate: uploadProgressDelegate, delegateQueue: nil)
    }
    func defaultTimeout(for path: String, method: String) -> TimeInterval? {
        if method == "POST" && path == "/beary/api/images/upload" { return Self.uploadTimeout }
        if method == "POST" && path == "/beary/api/entries" { return Self.publishTimeout }
        if method == "GET" && path == "/beary/api/search" { return Self.searchTimeout }
        if Self.isOptimisticWrite(path: path, method: method) { return Self.optimisticWriteTimeout }
        return nil
    }

    /// 乐观写端点判定（#11）：写路径均带目标 id，故按前后缀判，不逐条列 id；
    /// 读路径（GET 列表／详情）不在此列，仍走 session 级 10 秒默认。
    /// 覆盖：点赞／取消点赞、收藏、回应、置顶／取消置顶、
    /// 删帖（DELETE 单篇）。
    static func isOptimisticWrite(path: String, method: String) -> Bool {
        guard path.hasPrefix("/beary/api/entries/") else { return false }
        if method == "DELETE" {
            // DELETE /beary/api/entries/:id（删帖）：正好 4 段，排除子资源。
            return path.split(separator: "/").count == 4
        }
        guard method == "POST" else { return false }
        return path.hasSuffix("/like") || path.hasSuffix("/emote")
            || path.hasSuffix("/pin") || path.hasSuffix("/unpin")
            || path.hasSuffix("/archive") || path.hasSuffix("/unarchive")
    }
}
