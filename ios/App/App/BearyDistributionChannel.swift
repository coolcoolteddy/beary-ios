import Foundation

/// 发版渠道判定（fail-closed，2026-12-20 专家审计第 7 组，
/// 合并同日 TF 收据判定）：显式 "beta" 为测试版；"appstore"
/// 是同一构建先 TF 后商店的分发链路，再看收据分 TF 与
/// 商店版；缺失、拼错、未展开的变量一律按商店版计。
/// 渠道由构建配置注入 Info.plist
/// 的 BearyDistributionChannel：pbxproj 默认 beta（本地／模拟器／
/// 侧载），codemagic ios-appstore 打包时命令行注入 appstore 并
/// 在打包后断言产物渠道（tools/check-distribution-channel.py）。
/// 旧判定是「不等于 appstore 即测试版」——手动 Archive、换打包
/// 机、注入丢失时商店包会带着开发者模式与 Plus 本机解锁；
/// 翻正后漏注入的后果只是公测包少个开发者模式，不再是商店
/// 包多出解锁。本文件只依赖 Foundation，进单测 target 钉判定。
enum BearyDistributionChannel {
    /// Info.plist 渠道键名（与 check-distribution-channel.py 同口径）。
    static let infoPlistKey = "BearyDistributionChannel"

    /// 显式 beta 算测试版；appstore 看收据（sandboxReceipt
    /// 是 TestFlight、receipt 是商店版）；其余一律商店版
    /// （fail-closed，收据再像 TF 也不放行）。
    static func isTestFlight(channel: String?, receiptFileName: String?) -> Bool {
        if channel == "beta" { return true }
        if channel == "appstore" { return receiptFileName == "sandboxReceipt" }
        return false
    }

    /// 显式 appstore 才算商店渠道（评分弹窗等不可逆动作专用，
    /// 第三轮第 13 项）：与 isTestFlight 的 fail-closed 方向相反
    /// ——那里缺失按商店版是为关掉开发者解锁，这里缺失／拼错
    /// 一律不算商店渠道，宁可不触发，也不把一生一次的机会
    /// 烧在渠道不明的包上。
    static func isAppStore(channel: String?) -> Bool {
        channel == "appstore"
    }

    /// 当前包的渠道原值（缺失回 nil）。
    static var current: String? {
        Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String
    }

    /// 当前包是否测试版。
    static var isCurrentTestFlight: Bool {
        isTestFlight(
            channel: current,
            receiptFileName: Bundle.main.appStoreReceiptURL?.lastPathComponent)
    }

}
