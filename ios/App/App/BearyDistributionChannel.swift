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

    /// 商店分发链路中的 TestFlight，不含显式 beta 本地包。
    static func isStoreTestFlight(channel: String?, receiptFileName: String?) -> Bool {
        isAppStore(channel: channel) && isTestFlight(channel: channel, receiptFileName: receiptFileName)
    }

    /// 当前包的商店分发收据必须明确是 TestFlight。
    static var isCurrentStoreTestFlight: Bool {
        isStoreTestFlight(channel: current,
                          receiptFileName: Bundle.main.appStoreReceiptURL?.lastPathComponent)
    }

    /// 需要真机主应用的服务入口额外检查编译类型及 bundle ID。
    /// 服务自己的内部试用开关、签名资格和身份授权仍由调用方负责。
    static var isCurrentMainAppTestFlight: Bool {
        #if DEBUG || targetEnvironment(simulator)
        return false
        #else
        return isCurrentStoreTestFlight && Bundle.main.bundleIdentifier == "com.teddyhn.beary"
        #endif
    }

    /// 已确认的正式商店安装，与测试版及渠道未知分开。
    static func isStoreInstallation(channel: String?, receiptFileName: String?) -> Bool {
        isAppStore(channel: channel) && receiptFileName == "receipt"
    }

    /// 当前包的渠道原值（缺失回 nil）。
    static var current: String? {
        Bundle.main.object(forInfoDictionaryKey: infoPlistKey) as? String
    }

    /// 公开下载链接（分享 Beary／更新回落共用，R3 审计
    /// 12-G1／21-M02）：只有正向确认是商店安装（appstore
    /// 渠道＋receipt 收据，与评分弹窗 canRequestReview 同
    /// 口径）才给商店页；TF、beta 侧载、模拟器无收据、渠道
    /// 缺失一律给公开 TestFlight——公测期商店页未上架，
    /// fail-closed 的 isTestFlight 反推会把未知包导向死链，
    /// 这里宁可晚切、不错切。上架后商店安装自动切商店页，
    /// 不再靠发版当天手改硬编码。
    static let testFlightURLString = "https://testflight.apple.com/join/CWkN8XuW"
    static let appStoreURLString = "https://apps.apple.com/app/id6838536458"

    static func publicAppURLString(channel: String?, receiptFileName: String?) -> String {
        isStoreInstallation(channel: channel, receiptFileName: receiptFileName)
            ? appStoreURLString : testFlightURLString
    }

    /// 当前包的公开下载链接。
    static var currentPublicAppURLString: String {
        publicAppURLString(
            channel: current,
            receiptFileName: Bundle.main.appStoreReceiptURL?.lastPathComponent)
    }

    /// 当前包是否测试版。
    static var isCurrentTestFlight: Bool {
        isTestFlight(
            channel: current,
            receiptFileName: Bundle.main.appStoreReceiptURL?.lastPathComponent)
    }

}
