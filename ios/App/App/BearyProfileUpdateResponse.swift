import UIKit

// O-2 拆分：profile 保存回包（含签名／生日／城市诚实口径）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

struct BearyProfileUpdateResponse: Decodable {
    var ok: Bool?
    /// 服务端回包是否原样带回 signature（审计-个人页设置：签名诚实口径）。
    /// 后端 PUT 回包前回读当前行原样 echo 该键；回包不带该键即“未确认落库”，
    /// 不写本地已提交态；键存在但值为 null = 已确认清空。
    var signature: String?
    var signatureKeyPresent: Bool = false
    /// 服务端回包是否原样带回 birthday_year / birthday_month / birthday_day（签名诚实口径同款）。
    var birthdayYear: Int?
    var birthdayMonth: Int?
    var birthdayDay: Int?
    var birthdayKeyPresent: Bool = false
    /// 服务端回包是否原样带回 country / region / city（生日诚实口径同款）。
    var country: String?
    var region: String?
    var city: String?
    var cityKeyPresent: Bool = false

    enum CodingKeys: String, CodingKey {
        case ok
        case signature
        case birthdayYear
        case birthdayMonth
        case birthdayDay
        case country
        case region
        case city
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok)
        signatureKeyPresent = container.contains(.signature)
        signature = try container.decodeIfPresent(String.self, forKey: .signature)
        birthdayKeyPresent = container.contains(.birthdayYear) || container.contains(.birthdayMonth) || container.contains(.birthdayDay)
        birthdayYear = try container.decodeIfPresent(Int.self, forKey: .birthdayYear)
        birthdayMonth = try container.decodeIfPresent(Int.self, forKey: .birthdayMonth)
        birthdayDay = try container.decodeIfPresent(Int.self, forKey: .birthdayDay)
        cityKeyPresent = container.contains(.country) || container.contains(.region) || container.contains(.city)
        country = try container.decodeIfPresent(String.self, forKey: .country)
        region = try container.decodeIfPresent(String.self, forKey: .region)
        city = try container.decodeIfPresent(String.self, forKey: .city)
    }
}
