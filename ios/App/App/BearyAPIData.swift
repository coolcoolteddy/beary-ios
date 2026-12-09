import Foundation
import UIKit

// O-2 拆分：base64url 编解码（Data 扩展）（自 BearyAPI.swift 纯搬移，零行为变化）

/// base64url 编解码（服务端 Passkey 字段一律 base64url 无填充；Foundation
/// 只有标准 base64，`+`/`/` 与填充须手动换掉／补齐）。欢迎页与设置页
/// 两处调用方共用，放 BearyAPI.swift（全仓此前无 base64url 工具）。
extension Data {
    init?(base64URLEncoded string: String) {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padding = base64.count % 4
        if padding > 0 {
            base64 += String(repeating: "=", count: 4 - padding)
        }
        self.init(base64Encoded: base64)
    }

    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
