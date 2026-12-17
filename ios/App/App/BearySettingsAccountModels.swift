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
            return NSString.localizedStringWithFormat(NSLocalizedString("settings.devices.count_active", comment: "") as NSString, active) as String
        }
        return NSString.localizedStringWithFormat(NSLocalizedString("settings.devices.count", comment: "") as NSString, (sessions ?? []).count) as String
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

struct BearyAccountOkResponse: Decodable {
    var ok: Bool?
}

struct BearyAccountDeleteResponse: Decodable {
    var ok: Bool?
    var deleteAt: Int?
}
