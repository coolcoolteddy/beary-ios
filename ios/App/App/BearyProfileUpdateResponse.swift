import UIKit

// O-2 拆分：profile 保存回包（含签名诚实口径）（自 BearyEditProfileViewController.swift 纯搬移，零行为变化）

struct BearyProfileUpdateResponse: Decodable {
    var ok: Bool?
    /// 服务端回包是否原样带回 signature（审计-个人页设置：签名诚实口径）。
    /// 后端 PUT 回包前回读当前行原样 echo 该键；回包不带该键即“未确认落库”，
    /// 不写本地已提交态；键存在但值为 null = 已确认清空。
    var signature: String?
    var signatureKeyPresent: Bool = false

    enum CodingKeys: String, CodingKey {
        case ok
        case signature
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok)
        signatureKeyPresent = container.contains(.signature)
        signature = try container.decodeIfPresent(String.self, forKey: .signature)
    }
}
