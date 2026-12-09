import UIKit

// O-2 拆分：账户接口响应模型（9 个响应模型 struct）（自 BearySettingsViewController.swift 纯搬移，零行为变化）

// MARK: - 账户接口响应模型（BearyAPI 的 decoder 用 convertFromSnakeCase，只写 camelCase 名）

struct BearyAccountSession: Codable {
    var sessionIdValue: String?
    var isCurrent: Bool?
    var createdAt: Int?
    var expiresAt: Int?
    var expired: Bool?
    var ua: String?
    var device: String?
    var ip: String?
    var region: String?
    var lastActive: Int?

    enum CodingKeys: String, CodingKey {
        case sessionIdValue = "id"
        case isCurrent
        case createdAt
        case expiresAt
        case expired
        case ua
        case device
        case ip
        case region
        case lastActive
    }
}

struct BearyAccountSessionsResponse: Codable {
    var ok: Bool?
    var sessions: [BearyAccountSession]?
    var activeCount: Int?
}

extension BearyAccountSessionsResponse {
    /// 设备数文案：activeCount 有则标“（活跃）”；缺失时回落全量计数，
    /// 此时不标“（活跃）”（回落值含过期行，标活跃会误导）。
    var deviceCountText: String {
        if let active = activeCount {
            return String(format: NSLocalizedString("settings.devices.count_active", comment: ""), active)
        }
        return String(format: NSLocalizedString("settings.devices.count", comment: ""), (sessions ?? []).count)
    }
}

/// 登录设备快照（缓存优先第 19 条）：/sessions 成功回包即按账号落盘
/// （UserDefaults 存整份回包 JSON，sessions＋activeCount 一起存）；
/// 冷开进设备页先画快照、后台再静默刷新。键按账号分桶
/// （beary.accountSessionsSnapshot.<uid>），读只读当前账号的桶；
/// 退出时屏上旧数据由既有 handleUserChanged
/// 清掉（只清展示，与 BearyBlockedStore 各桶落盘互不
/// 干扰同口径）；登出后重登同一账号仍可复用本号快照。
enum BearyAccountSessionsSnapshot {
    private static let baseKey = "beary.accountSessionsSnapshot"

    private static func key(for accountId: Int) -> String {
        return baseKey + "." + String(accountId)
    }

    static func save(_ resp: BearyAccountSessionsResponse, accountId: Int?) {
        guard let accountId = accountId,
              let data = try? JSONEncoder().encode(resp) else { return }
        UserDefaults.standard.set(data, forKey: key(for: accountId))
    }

    static func load(accountId: Int? = BearyAPI.shared.authAccountId) -> BearyAccountSessionsResponse? {
        guard let accountId = accountId,
              let data = UserDefaults.standard.data(forKey: key(for: accountId)) else { return nil }
        return try? JSONDecoder().decode(BearyAccountSessionsResponse.self, from: data)
    }
}

struct BearyPlusGrant: Decodable {
    var days: Int?
    var source: String?
    var createdAt: Int?
    var untilAfter: Int?
}

struct BearyPlusDetailResponse: Decodable {
    var ok: Bool?
    var personalUntil: Int?
    var freeUntil: Int?
    var effectiveUntil: Int?
    var permanent: Bool?
    var grants: [BearyPlusGrant]?
}

/// POST /api/account/plus-verify 回包（内购验单）：ok:true 带 plus／plusUntil／
/// permanent／productId／alreadyVerified；ok:false 带 error 码。
struct BearyPlusVerifyResponse: Decodable {
    var ok: Bool
    var plus: Bool?
    var plusUntil: Int?
    var permanent: Bool?
    var productId: String?
    var alreadyVerified: Bool?
    var error: String?
}

struct BearyAccountOkResponse: Decodable {
    var ok: Bool?
}

struct BearyAccountDeleteResponse: Decodable {
    var ok: Bool?
    var deleteAt: Int?
}
