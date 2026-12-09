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
            let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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
            return code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "dm_not_allowed"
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
