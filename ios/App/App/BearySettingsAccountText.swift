import UIKit

// O-2 拆分：账户页文案与时间口径 BearyAccountText（自 BearySettingsViewController.swift 纯搬移，零行为变化）


// MARK: - 账户页文案与时间口径（与网页 account.html 同款）

/// 2026-10-29 第 7、11 项：本格式化 helper 改 internal，供独立子页
/// BearySettingsSubpages.swift 复用（原 private 致子页编译失败）；纯格式化，无状态。
enum BearyAccountText {
    /// 永久会员阈值：网页与服务端同款常量（plus_until >= 该值即永久）。
    static let permanentThreshold: Int = 4102444800000

    /// 2026-11-21 日期完全本地化：走共享 helper，跟 App 语言；时区沿用
    /// 既有行为（原来没写时区，跟设备走）；中文输出与改前一致。
    /// ISO 档仍只建一次复用（导出后台链用，见 isoString）。
    private static let isoFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        fmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'"
        return fmt
    }()

    static func dateString(ms: Int?) -> String {
        guard let value = ms, value > 0 else { return "–" }
        let date = Date(millisecondsSince1970: value)
        return BearyLocalizedDate.yearMonthDayString(from: date)
    }

    static func dateTimeString(ms: Int?) -> String {
        guard let value = ms, value > 0 else { return "–" }
        let date = Date(millisecondsSince1970: value)
        return BearyLocalizedDate.yearMonthDayTimeString(from: date)
    }

    /// 毫秒转 ISO（网页导出 toMs + toISOString 同口径：秒级值先 ×1000）。
    static func isoString(ms: Int?) -> String? {
        guard let value = ms, value != 0 else { return nil }
        let msValue = value < 1000000000000 ? value * 1000 : value
        let date = Date(millisecondsSince1970: msValue)
        return isoFormatter.string(from: date)
    }

    /// 网页 loadSessions 同款设备名回退：服务端 device 为空时按 UA 推断。
    static func deviceName(session: BearyAccountSession) -> String {
        if let dev = session.device, !dev.isEmpty { return dev }
        let ua = session.ua ?? ""
        if ua.contains("iPhone") { return "iPhone" }
        if ua.contains("iPad") { return "iPad" }
        if ua.contains("Android") { return "Android" }
        if ua.contains("Mac") { return "Mac" }
        if ua.contains("Windows") { return "Windows" }
        return NSLocalizedString("settings.session.device_browser", comment: "")
    }

    /// 网页 pdGrants 同款来源文案；未知来源一律“系统赠送”，不编造新来源名。
    static func grantSourceName(_ source: String?) -> String {
        switch source {
        case "admin", "gift": return NSLocalizedString("plus.grant.admin", comment: "")
        case "testflight": return NSLocalizedString("plus.grant.testflight", comment: "")
        case "redeem_code": return NSLocalizedString("plus.grant.redeem_code", comment: "")
        case "purchase": return NSLocalizedString("plus.grant.purchase", comment: "")
        case "referral_inviter": return NSLocalizedString("plus.grant.referral_inviter", comment: "")
        case "referral_invitee": return NSLocalizedString("plus.grant.referral_invitee", comment: "")
        case "iap_monthly": return NSLocalizedString("plus.grant.iap_monthly", comment: "")
        case "iap_yearly": return NSLocalizedString("plus.grant.iap_yearly", comment: "")
        case "iap_lifetime": return NSLocalizedString("plus.grant.iap_lifetime", comment: "")
        default: return NSLocalizedString("plus.grant.system", comment: "")
        }
    }

    static func grantValueText(days: Int?) -> String {
        if days == -1 { return NSLocalizedString("plus.grant.lifetime", comment: "") }
        if days == 0 { return NSLocalizedString("plus.grant.cancelled", comment: "") }
        if let value = days { return NSString.localizedStringWithFormat(NSLocalizedString("plus.grant.days", comment: "") as NSString, value) as String }
        return "–"
    }
}
