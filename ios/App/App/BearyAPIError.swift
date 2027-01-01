import Foundation
import UIKit

// O-2 拆分：API 错误类型＋服务端错误体（自 BearyAPI.swift 纯搬移，零行为变化）

enum APIError: Error {
    case network(Error)
    /// 5-31：非标准错误体时也携带服务端原始信息片段（截断后，供 toast/日志
    /// 用；分流不变，仍是 .http 不升 .server）。标准错误体仍走 .server(码, 状态)。
    /// 无片段时为 nil；现有裸 `case .http:` 匹配不受第二值影响。
    case http(Int, String?)
    /// 审计第 9 项：同时保留业务码与 HTTP 状态。status 由 mapStatus /
    /// 隔离请求等已知 HTTP 状态的路径下发；verify / bind / sendCode 等
    /// 展示文案路径（第一值是 message 而非业务码）传 nil，不凭文案判权限。
    case server(String, Int?)
    case decoding(Error)
    case unauthorized
    /// 审计 P1-7：带原因的 401（/me 专用）：服务端体含 reason（banned/kicked/expired）
    /// 与 message；revoked 原因一次性发放，fetchMe 处解出后经 refreshMe 透传界面层分流提示。
    /// 其余请求仍走裸 .unauthorized（全局 onUnauthorized 口径不变）。
    case authFailure(reason: String?, message: String?)
    case notFound
    case cancelled
}

extension APIError {
    /// 审计第 9 项：权限失效统一判定（私信页用；其他页原有 .server 分流不动）。
    /// - 裸 HTTP 403；
    /// - 带业务码的 403（.server 第二值 = 403，旧 mapStatus 丢状态时漏网的正是这类）；
    /// - 业务码本身表权限失效（dm_not_allowed / blocked），即使状态未保留。
    /// 非 403 的 .server（如 rate_limited）不在此列，仍走通用 toast / loadFailed。
    var isPermissionDenied: Bool {
        switch self {
        case .http(let status, _):
            return status == 403
        case .server(let code, let status):
            if status == 403 { return true }
            let normalized = code.trimmed.lowercased()
            return normalized == "dm_not_allowed" || normalized == "blocked"
        default:
            return false
        }
    }

    /// 档位不允许（私信横幅分支，非会话关闭）：仅 dm_not_allowed。
    /// .http 沿旧口径看原始片段含码；.server 看业务码精确相等（码已是精确字段，不再含码子串）。
    var isDMNotAllowed: Bool {
        switch self {
        case .http(let status, let snippet):
            return status == 403 && snippet?.contains("dm_not_allowed") == true
        case .server(let code, _):
            return code.trimmed.lowercased() == "dm_not_allowed"
        default:
            return false
        }
    }

    /// 超时／结果未知：底层 URLError 为超时或连接中途丢失时，请求是否
    /// 已落库无法从客户端确认，调用方不得按“肯定没发出去”处理，也不得
    /// 鼓励用户无条件立即重发（私信无去重键，重发可能重复落库）。
    var isTimeoutOrUnknownResult: Bool {
        guard case .network(let underlying) = self,
              let urlError = underlying as? URLError else { return false }
        return urlError.code == .timedOut || urlError.code == .networkConnectionLost
    }

    /// 离线：底层 URLError 为无网络连接（本机离线、开发者模式断网模拟亦然）。
    /// 个人页自动重试一次的门用：离线时重试必败，不追试。
    var isOffline: Bool {
        guard case .network(let underlying) = self,
              let urlError = underlying as? URLError else { return false }
        return urlError.code == .notConnectedToInternet
    }
}

struct ServerErrorBody: Decodable {
    var error: String?
    var message: String?
    /// /me 401 体带 reason（expired/kicked/banned）；其余接口无此字段时为 nil。
    var reason: String?
}

// MARK: - 同步失败统一分类（iCloud／局域网共用）

/// 同步路失败的统一分类：此前 iCloud 除未登录／删区／冲突外
/// 全归 .network，空间满、限流、附件缺失都当断网重试，用户
/// 看不到真原因；局域网 wire 码同样只剩 failed。四类新分类
/// （限流／空间满／附件缺失／部分失败）加断网与暂停确认，
/// 两条路共用同一套，失败文案与 outbox 退避都认这一层。
enum BearySyncFailureKind: String, Equatable {
    /// 限流／服务忙（CK requestRateLimited／zoneBusy／
    /// serviceUnavailable，LAN rate-limited）：按 retryAfter 退避。
    case throttled
    /// 存储空间满（CK quotaExceeded，LAN storage-full）：
    /// 停自动重试，提示清理空间后手动重试。
    case storageFull
    /// 附件文件缺失（CK assetFileNotFound／assetFileModified，
    /// LAN asset-missing）：单条失败，查本地源重传，不当网络。
    case assetMissing
    /// 部分失败（CK partialFailure，LAN partial）：逐条落
    /// 失败队列，其余条目不受牵连。
    case partial
    /// 真断网（CK networkUnavailable／networkFailure）：
    /// 与上面四类分开，文案说检查网络。
    case unreachable
    /// 同步暂停等用户确认（iCloud 账号指纹门）：不重试，
    /// 确认弹窗是主入口，同步条只说明暂停。
    case paused
}

/// 一次分类后的同步失败：kind 定文案与退避口径，
/// retryAfterSeconds 是对端给的最小等待（限流），
/// failedEntryIds 是逐条失败的日记 id（部分失败／附件缺失
/// 只记这几条，不牵连全表），alreadyRecordedInOutbox 表示
/// 发送 delegate 已逐条记账，收尾层不再重复记。
struct BearySyncFailure: Equatable {
    var kind: BearySyncFailureKind
    var retryAfterSeconds: Double? = nil
    var failedEntryIds: [String] = []
    var alreadyRecordedInOutbox: Bool = false
    // Local iCloud delegate receipt, not part of the LAN wire protocol.
    // Handled means all per-item classifications were attempted; the durable
    // flag is true only when every relevant item actually persisted.
    var delegateOutboxHandled: Bool = false
    var delegateRetryAtMs: Int? = nil

    /// 空间满／暂停确认停自动重试：重试只会再撞同一堵墙，
    /// 等用户清理空间或确认后再手动跑。
    var stopsAutomaticRetry: Bool {
        kind == .storageFull || kind == .paused
    }

    /// 本次失败的退避秒数（纯函数）：限流认对端 retryAfter
    /// 与本地指数退避取大者、封顶 6 小时防对端给天文数字；
    /// 停重试类回 nil；其余走本地退避原样。
    func retryDelaySeconds(backoffSeconds: Double) -> Double? {
        if stopsAutomaticRetry { return nil }
        guard kind == .throttled, let retryAfterSeconds else {
            return backoffSeconds
        }
        return min(max(backoffSeconds, retryAfterSeconds), 6 * 3600)
    }
}

extension APIError {
    /// 分类失败的载体：仍走 .network（不新增 enum case，
    /// 全仓 exhaustive switch 不受影响），分类信息装在
    /// NSError 的 domain／userInfo 里，读侧只认 syncFailure。
    static func syncFailure(_ failure: BearySyncFailure,
                            underlying: Error? = nil) -> APIError {
        var userInfo: [String: Any] = [
            "bearySyncFailureKind": failure.kind.rawValue,
            "bearySyncFailedEntryIds": failure.failedEntryIds,
            "bearySyncAlreadyRecorded": failure.alreadyRecordedInOutbox,
            "bearySyncDelegateOutboxHandled": failure.delegateOutboxHandled,
            NSLocalizedDescriptionKey: "sync failure: \(failure.kind.rawValue)",
        ]
        if let retryAfterSeconds = failure.retryAfterSeconds {
            userInfo["bearySyncRetryAfterSeconds"] = retryAfterSeconds
        }
        if let at = failure.delegateRetryAtMs {
            userInfo["bearySyncDelegateRetryAtMs"] = at
        }
        if let underlying {
            userInfo[NSUnderlyingErrorKey] = underlying as NSError
        }
        return .network(NSError(domain: "BearySyncFailure", code: 0,
                                userInfo: userInfo))
    }

    /// 从 APIError 里读回分类；非分类失败回 nil，调用方
    /// 走原有口径（断网／鉴权／通用）。
    var syncFailure: BearySyncFailure? {
        guard case .network(let underlying) = self else { return nil }
        let nsError = underlying as NSError
        guard nsError.domain == "BearySyncFailure",
              let raw = nsError.userInfo["bearySyncFailureKind"] as? String,
              let kind = BearySyncFailureKind(rawValue: raw) else { return nil }
        return BearySyncFailure(
            kind: kind,
            retryAfterSeconds: (nsError.userInfo["bearySyncRetryAfterSeconds"] as? NSNumber)?.doubleValue,
            failedEntryIds: nsError.userInfo["bearySyncFailedEntryIds"] as? [String] ?? [],
            alreadyRecordedInOutbox: nsError.userInfo["bearySyncAlreadyRecorded"] as? Bool ?? false,
            delegateOutboxHandled: nsError.userInfo["bearySyncDelegateOutboxHandled"] as? Bool ?? false,
            delegateRetryAtMs: (nsError.userInfo["bearySyncDelegateRetryAtMs"] as? NSNumber)?.intValue)
    }
}
