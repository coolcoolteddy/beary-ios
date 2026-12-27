import Foundation

/// 待发登出项：本地 token 已丢弃、服务端会话尚未注销的登出请求。
/// 存一份 JSON 数组，单条 Keychain 项（与账号项同 service，
/// account = "beary.pending-logout"；账号枚举只认 beary.acct. 前缀，
/// 不会把它当账号读出）。条目身份是 (userId, token) 一对：同账号
/// 先后两枚 token 是两条独立条目，互不覆盖、互不撤条。
struct BearyPendingLogout: Codable, Equatable {
    var userId: Int
    var token: String
    var enqueuedAtMs: Int
    var attempts: Int
}

/// 登出队列的纯列表变换（无 Keychain、无网络），供单测直测世代隔离。
enum BearyLogoutQueueLogic {
    /// 入队：只按同一枚 token 去重（重入队重置 attempts 并排到队尾），
    /// 同账号的其它 token 条目原样保留，各自等自己的撤销确认。
    static func enqueued(_ list: [BearyPendingLogout], userId: Int,
                         token: String, nowMs: Int) -> [BearyPendingLogout] {
        var next = list.filter { !($0.userId == userId && $0.token == token) }
        next.append(BearyPendingLogout(userId: userId, token: token,
                                       enqueuedAtMs: nowMs, attempts: 0))
        return next
    }

    /// 撤条：只撤与回包那枚 token 一致的条目，旧 token 的成功
    /// 不得删掉同账号新 token 的待登出条目。
    static func removing(_ list: [BearyPendingLogout], userId: Int,
                         token: String) -> [BearyPendingLogout] {
        list.filter { !($0.userId == userId && $0.token == token) }
    }

    /// 记一次失败：只给与回包那枚 token 一致的条目加 attempts，
    /// 返回加之前的 attempts（供退避档位）；条目已不在队列时返回
    /// nil，调用方应继续 flush 下一条而不是停链。
    static func recordingFailure(_ list: [BearyPendingLogout], userId: Int,
                                 token: String)
        -> (list: [BearyPendingLogout], attemptsBefore: Int?) {
        var next = list
        guard let index = next.firstIndex(where: { $0.userId == userId && $0.token == token }) else {
            return (next, nil)
        }
        let before = next[index].attempts
        next[index].attempts += 1
        return (next, before)
    }
}
