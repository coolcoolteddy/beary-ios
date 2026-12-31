import UIKit

// O-2 拆分：时间与名字／正文／天气／标题（自 BearyNativeCommon.swift 纯搬移，零行为变化）


// MARK: - 时间与名字

/// 日期完全本地化（2026-11-21）：相对时间跟 App 语言，绝对日期／数字／周起始日跟 region（本地化规范 v4 §二）。
/// 时区不由本支定：各处沿用既有口径——写死 GMT+8 的地方调用方仍传 GMT+8，
/// 没写过时区的地方跟设备（timeZone 传 nil，即不设）；日记时区（按写入时
/// 设备时区记录、展示用该时区，2026-11-21 15:01 Li 定，取代“时区永远北京
/// 时间”）另开一支做，不在本支里。
/// 中文当原文：语言为中文时沿用既有格式串，输出与改前逐字节一致；非中文走系统模板
/// （setLocalizedDateFormatFromTemplate／RelativeDateTimeFormatter），英文输出以系统
/// 模板实际输出为准，是草稿、待 Li 定稿。@handle 不本地化，不归这里管。
/// 2026-11-25 日记时间改版（Li 定）：日记绝对日期改“/”格式（见 slashDateString／
/// slashDateTimeString），时分只在详情页显示；日记时间走 BearyVisibilityText
/// .diaryTimeString；时区参数已留口（nil = 设备时区），日记时区由 #2094 接线。
/// 语言切换重建根界面（见 BearyAppLanguage.didChangeNotification），formatter 按
/// 当前语言缓存、语言变了下次调用重建；调用方只在主线程做行渲染
/// （DateFormatter 非线程安全，与既有静态 formatter 同约束）。
enum BearyLocalizedDate {
    /// App 有效 locale（本地化规范 v4 §二）：language 与 region 分开。
    /// language：简体中文档→zh-Hans；English 档→en；跟随系统→系统首选语言属于 {zh, en} 时用它，否则用 en。
    /// region：简体中文档→CN；其余→系统地区。日期／数字／周起始日一律按 region 生成，不再用 Locale.current 混算。
    static var locale: Locale {
        BearyLanguageResolver.currentSelection.locale
    }

    /// 部署目标仍为 iOS 15（升 16 的 #2054 未合），不用 iOS 16 才有的
    /// Locale.Language API；languageCode 在 15 上可用。
    static var isChinese: Bool { locale.languageCode == "zh" }

    /// 既有写死时区（与原有各处 GMT+8 同值；本支不新定口径，只是把原来
    /// 散在各处的 `TimeZone(secondsFromGMT: 8 * 3600)` 收到一处）。
    static var gmt8: TimeZone {
        TimeZone(secondsFromGMT: 8 * 3600) ?? .current
    }
    /// 既有写死时区（照片页原来用的 Asia/Shanghai，与 GMT+8 同值）。
    static var shanghai: TimeZone {
        TimeZone(identifier: "Asia/Shanghai") ?? gmt8
    }

    /// 一周首日（1=周日 … 7=周六），默认跟系统，可在本机覆盖，不受语言档影响
    /// （本地化规范 §五：简体中文档下也不固定周一）。取设备日历的
    /// 首日（美国 1=周日，欧洲多数地区 2=周一）。只影响时间线周条／
    /// 月历的列对齐，不动时区口径。
    static var firstWeekday: Int {
        // 与月历格对齐同一入口（含异常值钳制），表头与格子不许各算各的。
        BearyBeijingDay.localeFirstWeekday
    }

    /// 星期单字头（veryShortWeekdaySymbols），按首日起排，供月历表头用：
    /// 中文为 ["一"…"日"]，与改前写死值一致；非中文取系统单字（如 "S" "M" …）。
    static var orderedVeryShortWeekdaySymbols: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        let symbols = cal.veryShortWeekdaySymbols // 周日开头，索引 0=周日
        let start = firstWeekday - 1
        guard start > 0, start < symbols.count else { return symbols }
        return Array(symbols[start...] + symbols[..<start])
    }

    /// 星期短名（shortWeekdaySymbols），按首日起排，供热力图星期列用：
    /// 中文为 ["周日"…"周六"]，与改前写死值一致；非中文取系统短名（如 "Sun" "Mon" …）。
    /// 日期类文案走系统本地化，不进 String Catalog（本地化规范 v7：日期完全本地化）。
    static var orderedShortWeekdaySymbols: [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        let symbols = cal.shortWeekdaySymbols // 周日开头，索引 0=周日
        let start = firstWeekday - 1
        guard start > 0, start < symbols.count else { return symbols }
        return Array(symbols[start...] + symbols[..<start])
    }

    private static var cachedLocaleID: String?
    private static var cachedFormatters: [String: DateFormatter] = [:]
    private static var cachedRelativeFormatter: RelativeDateTimeFormatter?
    private static var cachedRelativeLocaleID: String?

    private static func resetCacheIfNeeded() {
        let id = locale.identifier
        if cachedLocaleID != id {
            cachedLocaleID = id
            cachedFormatters.removeAll()
            cachedRelativeFormatter = nil
            cachedRelativeLocaleID = nil
        }
    }

    /// 与 timeZone 对应的日历（nil = 设备日历）。
    static func calendar(for timeZone: TimeZone?) -> Calendar {
        guard let timeZone = timeZone else { return Calendar.current }
        return BearyBeijingDay.calendar(timeZone: timeZone)
    }

    /// 由年月日拼 Date：与格式化用同一时区（nil = 设备），中午 12 点拼，
    /// 跨时区也不挪日。供插值型日期（那年今日／周标题／
    /// ID 卡生日）非中文分支用。
    static func dateFromComponents(year: Int, month: Int, day: Int, timeZone: TimeZone? = nil) -> Date? {
        var comps = DateComponents()
        comps.year = year; comps.month = month; comps.day = day; comps.hour = 12
        return calendar(for: timeZone).date(from: comps)
    }

    /// 中文用既有格式串（输出与改前一致），非中文用系统模板。
    /// timeZone：nil = 跟设备（不设，沿用各处原来没写时区的行为）；
    /// 传值 = 该处原来写死的时区。
    static func formatter(template: String, zhFormat: String, timeZone: TimeZone? = nil) -> DateFormatter {
        resetCacheIfNeeded()
        let key = template + "|" + zhFormat + "|" + (timeZone?.identifier ?? "device")
        if let f = cachedFormatters[key] { return f }
        let f = BearyBeijingDay.localizedFormatter(locale: locale, template: template,
            zhFormat: zhFormat, timeZone: timeZone)
        cachedFormatters[key] = f
        return f
    }

    /// H:mm（小时不补零，卡片／详情／通知同口径）。
    static func timeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
    }
    /// HH:mm（小时补零，草稿箱／时间线行内时间同口径）。
    static func timeStringPadded(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "jmm", zhFormat: "HH:mm", timeZone: timeZone).string(from: date)
    }
    /// M月d日 H:mm（小时不补零）。
    static func monthDayTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: timeZone).string(from: date)
    }
    /// yyyy年M月d日。
    static func yearMonthDayString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: timeZone).string(from: date)
    }
    /// M月d日。
    static func monthDayString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "MMMMd", zhFormat: "M月d日", timeZone: timeZone).string(from: date)
    }
    /// 月日插值（如 ID 卡生日“11月3日”）：走共享 formatter（中文 M月d日，非中文按模板）。
    static func monthDayString(month: Int, day: Int, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: Date())
        guard let date = dateFromComponents(year: year, month: month, day: day, timeZone: timeZone) else { return "\(month)/\(day)" }
        return monthDayString(from: date, timeZone: timeZone)
    }
    /// yyyy年M月。
    static func yearMonthString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMMMM", zhFormat: "yyyy年M月", timeZone: timeZone).string(from: date)
    }
    /// 短日期（Plus 有效期／注销倒计时）：中文 yyyy年M月d日（2026-12-15
    /// Li 定不用斜杠日期），非中文走系统 locale 模板（月日年顺序随地区）。
    static func shortDateString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMd", zhFormat: "yyyy年M月d日", timeZone: timeZone).string(from: date)
    }
    /// 短日期时间（注销倒计时括号里）：中文 yyyy年M月d日 HH:mm，
    /// 非中文走系统 locale 模板。
    static func shortDateTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        formatter(template: "yyyyMdjmm", zhFormat: "yyyy年M月d日 HH:mm", timeZone: timeZone).string(from: date)
    }
    /// 日记绝对日期（统一入口；函数名沿用 slash* 免全仓改名，输出已
    /// 不再是斜杠式）：2026-12-15 Li 定按语言习惯——中文「12月15日」
    /// 不用 12/15，非中文走系统 locale 模板（MMMMd，如 December 15）；
    /// 同年只写月日、跨年带年，不带时分；年份判定与显示走传入时区
    /// （nil = 设备时区）。顶栏／时间线／卡片／收藏／暗格／回收站等
    /// 日记日期同走本入口，一处改全跟走。
    static func slashDateString(from date: Date, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: date)
        let currentYear = calendar(for: timeZone).component(.year, from: Date())
        if year == currentYear {
            return monthDayString(from: date, timeZone: timeZone)
        }
        return yearMonthDayString(from: date, timeZone: timeZone)
    }
    /// 日记日期＋星期（详情页页标题位常驻日期时间，2026-12-17 Li 定）：中文同年
    /// 「12月16日 星期三」、跨年带年；非中文走 locale 模板。
    static func slashDateWeekdayString(from date: Date, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: date)
        let currentYear = calendar(for: timeZone).component(.year, from: Date())
        if year == currentYear {
            return formatter(template: "MMMMdEEEE", zhFormat: "M月d日 EEEE", timeZone: timeZone).string(from: date)
        }
        return formatter(template: "yyyyMMMMdEEEE", zhFormat: "yyyy年M月d日 EEEE", timeZone: timeZone).string(from: date)
    }
    /// 日记日期＋时刻（统一入口，名沿用 slash*）：中文同年「12月15日
    /// 18:23」、跨年带年；非中文走系统 locale 模板、时刻跟系统
    /// 12/24 小时制。详情顶栏无障碍文案／评论／批注时间同走本入口
    /// （批注在途支变基后自动跟随）。
    static func slashDateTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        let year = calendar(for: timeZone).component(.year, from: date)
        let currentYear = calendar(for: timeZone).component(.year, from: Date())
        if year == currentYear {
            return monthDayTimeString(from: date, timeZone: timeZone)
        }
        return formatter(template: "yyyyMMMMdjmm", zhFormat: "yyyy年M月d日 H:mm", timeZone: timeZone).string(from: date)
    }
    /// yyyy年M月d日 HH:mm（账号类日期时间）。
    static func yearMonthDayTimeString(from date: Date, timeZone: TimeZone? = nil) -> String {
        yearMonthDayString(from: date, timeZone: timeZone) + " " + timeStringPadded(from: date, timeZone: timeZone)
    }

    /// RelativeDateTimeFormatter：locale 跟 App 语言；不另 pin 日历／时区
    /// （相对时间原来就是纯秒数差，不跟任何日历走）。
    static func relativeFormatter() -> RelativeDateTimeFormatter {
        resetCacheIfNeeded()
        if cachedRelativeLocaleID != locale.identifier {
            let f = RelativeDateTimeFormatter()
            f.locale = locale
            f.unitsStyle = .full
            cachedRelativeFormatter = f
            cachedRelativeLocaleID = locale.identifier
        }
        return cachedRelativeFormatter!
    }

    /// 1 分钟内：文案走 catalog（date.relative.justNow：中文“刚刚”，英文 now，Li 2026-11-21 定稿）。
    static func justNowString(date: Date) -> String {
        NSLocalizedString("date.relative.justNow", comment: "")
    }
    /// X 分钟前：中文走 catalog（date.relative.minutesAgo），非中文如 5 minutes ago。
    /// 私信／通知用；日记去“前”走 diaryMinutesString。
    static func minutesAgoString(_ value: Int) -> String {
        if isChinese { return NSString.localizedStringWithFormat(NSLocalizedString("date.relative.minutesAgo", comment: "") as NSString, value) as String }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 60))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }
    /// X 小时前：中文走 catalog（date.relative.hoursAgo），非中文如 2 hours ago。
    /// 私信／通知用；日记去“前”走 diaryHoursString。
    static func hoursAgoString(_ value: Int) -> String {
        if isChinese { return NSString.localizedStringWithFormat(NSLocalizedString("date.relative.hoursAgo", comment: "") as NSString, value) as String }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 3600))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }
    /// X 天前：中文走 catalog（date.relative.daysAgo），非中文如 3 days ago（1 天为 yesterday）。
    /// 私信／通知用；日记去“前”走 diaryDaysString。
    static func daysAgoString(_ value: Int) -> String {
        if isChinese { return NSString.localizedStringWithFormat(NSLocalizedString("date.relative.daysAgo", comment: "") as NSString, value) as String }
        let ref = Date().addingTimeInterval(TimeInterval(-value * 24 * 3600))
        return relativeFormatter().localizedString(for: ref, relativeTo: Date())
    }

    /// 日记相对时间（2026-11-25 Li 定去“前”）：X 分钟／X 小时／X 天，中英文都走
    /// catalog（date.relative.minutes／hours／days），不带“前”／"ago"。
    /// 英文单复数走 catalog plural variation，须 localizedStringWithFormat
    /// 才会按数量选 one／other，String(format:) 不处理 stringsdict 复数规则。
    /// 刚刚／昨天／前天不动（前天是一个词，不是后缀）。
    static func diaryMinutesString(_ value: Int) -> String {
        NSString.localizedStringWithFormat(NSLocalizedString("date.relative.minutes", comment: "") as NSString, value) as String
    }
    static func diaryHoursString(_ value: Int) -> String {
        NSString.localizedStringWithFormat(NSLocalizedString("date.relative.hours", comment: "") as NSString, value) as String
    }
    static func diaryDaysString(_ value: Int) -> String {
        NSString.localizedStringWithFormat(NSLocalizedString("date.relative.days", comment: "") as NSString, value) as String
    }

    /// “今天／昨天”：中文走 catalog（date.relative.today／yesterday），非中文走 doesRelativeDateFormatting（如 Today／Yesterday）。
    /// timeZone 与调用方判定今天／昨天用的日历一致（卡片／草稿箱／回收站三处原来都是 GMT+8）。
    static func todayWord(timeZone: TimeZone? = nil) -> String { relativeDayWord(for: Date(), timeZone: timeZone) }
    static func yesterdayWord(timeZone: TimeZone? = nil) -> String {
        let yesterday = calendar(for: timeZone).date(byAdding: .day, value: -1, to: Date()) ?? Date()
        return relativeDayWord(for: yesterday, timeZone: timeZone)
    }
    private static func relativeDayWord(for date: Date, timeZone: TimeZone? = nil) -> String {
        if isChinese {
            let key = calendar(for: timeZone).isDateInToday(date) ? "date.relative.today" : "date.relative.yesterday"
            return NSLocalizedString(key, comment: "")
        }
        let f = DateFormatter()
        f.locale = locale
        if let timeZone = timeZone { f.timeZone = timeZone }
        f.dateStyle = .medium
        f.timeStyle = .none
        f.doesRelativeDateFormatting = true
        return f.string(from: date)
    }

    /// “Plus 至 <短日期>”后缀：走 catalog（plus.untilSuffix；英文为草稿，待 Li 定稿）。
    static func plusUntilSuffix(untilMs: Int, timeZone: TimeZone? = nil) -> String {
        let date = Date(millisecondsSince1970: untilMs)
        return String(format: NSLocalizedString("plus.untilSuffix", comment: ""), shortDateString(from: date, timeZone: timeZone))
    }
}


enum BearyText {
    /// 邀请码格式：8 位大写字母或数字；邀请面板与登录页共用同一口径，
    /// 格式一改只改此处（此前两处逐字重复，一端改漏即一端放行、一端拦截）。
    static func isValidInviteCode(_ code: String) -> Bool {
        return code.range(of: "^[A-Z0-9]{8}$", options: .regularExpression) != nil
    }

    /// 审计-性能：逐行新建 DateFormatter 改静态复用（每种格式一个静态实例，
    /// 不复用同一实例改 dateFormat；调用方只在主线程做行渲染，不跨线程用）。
    /// 2026-11-21 日期完全本地化：formatter 跟 App 语言（见 BearyLocalizedDate），
    /// 按语言缓存、语言切换后下次调用重建；中文输出与改前逐字节一致。
    /// 审计四轮 14：月日时分静态复用——聊天页行渲染与 timeString 共用，
    /// 只在主线程用（DateFormatter 非线程安全，不跨线程用）。
    static var monthDayHourMinuteFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: BearyLocalizedDate.gmt8)
    }
    /// 北京时区（存量口径：无篇场景与旧签名回落用）。
    static var beijingTimeZone: TimeZone { BearyBeijingDay.timeZone(tzName: nil) }

    /// 跨年绝对日期（规范 §12）：同年不带年份，跨年「yyyy年M月d日」
    /// （不带时刻，与回收站 createdLabel 同口径）；显示走北京时区。
    static var yearMonthDayFormatter: DateFormatter {
        BearyLocalizedDate.formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: BearyLocalizedDate.gmt8)
    }

    /// 7 天外绝对时间：同年「M月d日 H:mm」，跨年「yyyy年M月d日」；
    /// 年份判定与显示均走传入时区的日历/时区。
    /// 无篇场景（旧签名）回落北京；日记面一律走带时区的重载。
    static func absoluteDateString(from date: Date) -> String {
        absoluteDateString(from: date, timeZone: beijingTimeZone)
    }
    static func absoluteDateString(from date: Date, timeZone: TimeZone) -> String {
        let calendar = BearyBeijingDay.calendar(timeZone: timeZone)
        let year = calendar.component(.year, from: date)
        let currentYear = calendar.component(.year, from: Date())
        if year == currentYear {
            return BearyLocalizedDate.formatter(template: "MMMMdjmm", zhFormat: "M月d日 H:mm", timeZone: timeZone).string(from: date)
        }
        return BearyLocalizedDate.formatter(template: "yyyyMMMMd", zhFormat: "yyyy年M月d日", timeZone: timeZone).string(from: date)
    }

    /// [24] 小项 6：统一为项目主流口径——今天 → H:mm；昨天 → 昨天 H:mm；
    /// 否则 M月d日 H:mm（小时不补零，与卡片/详情/通知/时间线引用一致），
    /// 跨年「yyyy年M月d日」（规范 §12）。
    /// 今天/昨天判定与显示走传入时区；无篇场景（旧签名）走查看设备时区——
    /// 私信与通知行共用本函数，它们没有日记时区（2026-11-21 日记时区口径）。
    /// created_at 是毫秒时间戳。
    static func timeString(ms: Int) -> String {
        timeString(ms: ms, timeZone: .current)
    }
    static func timeString(ms: Int, timeZone: TimeZone) -> String {
        let date = Date(millisecondsSince1970: ms)
        let cal = BearyBeijingDay.calendar(timeZone: timeZone)
        if cal.isDateInToday(date) {
            return BearyLocalizedDate.formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
        }
        if cal.isDateInYesterday(date) {
            return BearyLocalizedDate.yesterdayWord(timeZone: timeZone) + " " + BearyLocalizedDate.formatter(template: "jmm", zhFormat: "H:mm", timeZone: timeZone).string(from: date)
        }
        return absoluteDateString(from: date, timeZone: timeZone)
    }

    /// 心情 key → 名字（32 只熊脸＋8 只物件走 String Catalog mood.*，节日 320 款同走 mood.*；与网页 MOOD_DEFS 的 40 种不同集，
    /// 节日款是 App 侧新增、网页暂无同款名，见 bearMoodKeys 注释）。
    static let moodNames: [String: String] = [
        "agree": NSLocalizedString("mood.agree", comment: ""), "happy": NSLocalizedString("mood.happy", comment: ""), "applause": NSLocalizedString("mood.applause", comment: ""), "cheer": NSLocalizedString("mood.cheer", comment: ""),
        "comfort": NSLocalizedString("mood.comfort", comment: ""), "confused": NSLocalizedString("mood.confused", comment: ""), "love": NSLocalizedString("mood.love", comment: ""), "determined": NSLocalizedString("mood.determined", comment: ""),
        "facepalm": NSLocalizedString("mood.facepalm", comment: ""), "shy": NSLocalizedString("mood.shy", comment: ""), "goodnight": NSLocalizedString("mood.goodnight", comment: ""), "hug": NSLocalizedString("mood.hug", comment: ""),
        "wink": NSLocalizedString("mood.wink", comment: ""), "idea": NSLocalizedString("mood.idea", comment: ""), "kiss": NSLocalizedString("mood.kiss", comment: ""), "thinking": NSLocalizedString("mood.thinking", comment: ""),
        "listening": NSLocalizedString("mood.listening", comment: ""), "lonely": NSLocalizedString("mood.lonely", comment: ""), "speechless": NSLocalizedString("mood.speechless", comment: ""), "nope": NSLocalizedString("mood.nope", comment: ""),
        "surprised": NSLocalizedString("mood.surprised", comment: ""), "pat": NSLocalizedString("mood.pat", comment: ""), "peek": NSLocalizedString("mood.peek", comment: ""), "sleepy": NSLocalizedString("mood.sleepy", comment: ""),
        "proud": NSLocalizedString("mood.proud", comment: ""), "shrug": NSLocalizedString("mood.shrug", comment: ""), "sorry": NSLocalizedString("mood.sorry", comment: ""), "cry": NSLocalizedString("mood.cry", comment: ""),
        "angry": NSLocalizedString("mood.angry", comment: ""), "thanks": NSLocalizedString("mood.thanks", comment: ""), "zap": NSLocalizedString("mood.zap", comment: ""), "wave": NSLocalizedString("mood.wave", comment: ""),
        "candle": NSLocalizedString("mood.candle", comment: ""), "flower": NSLocalizedString("mood.flower", comment: ""), "letter": NSLocalizedString("mood.letter", comment: ""), "paperplane": NSLocalizedString("mood.paperplane", comment: ""),
        "sprout": NSLocalizedString("mood.sprout", comment: ""), "tea": NSLocalizedString("mood.tea", comment: ""), "umbrella": NSLocalizedString("mood.umbrella", comment: ""), "wish": NSLocalizedString("mood.wish", comment: ""),
        "pumpkin": NSLocalizedString("mood.pumpkin", comment: ""), "ghost": NSLocalizedString("mood.ghost", comment: ""), "bat": NSLocalizedString("mood.bat", comment: ""), "witchhat": NSLocalizedString("mood.witchhat", comment: ""),
        "candy": NSLocalizedString("mood.candy", comment: ""), "spider": NSLocalizedString("mood.spider", comment: ""), "lantern": NSLocalizedString("mood.lantern", comment: ""), "redenvelope": NSLocalizedString("mood.redenvelope", comment: ""),
        "dumpling": NSLocalizedString("mood.dumpling", comment: ""), "firecracker": NSLocalizedString("mood.firecracker", comment: ""), "liondance": NSLocalizedString("mood.liondance", comment: ""), "ingot": NSLocalizedString("mood.ingot", comment: ""),
        "clockstrikesmidnight": NSLocalizedString("mood.clockstrikesmidnight", comment: ""), "calendarflips": NSLocalizedString("mood.calendarflips", comment: ""), "partypopper": NSLocalizedString("mood.partypopper", comment: ""), "newyearclink": NSLocalizedString("mood.newyearclink", comment: ""),
        "sparklerstar": NSLocalizedString("mood.sparklerstar", comment: ""), "countdownskyburst": NSLocalizedString("mood.countdownskyburst", comment: ""), "hourglassturn": NSLocalizedString("mood.hourglassturn", comment: ""), "partyhattip": NSLocalizedString("mood.partyhattip", comment: ""),
        "newyeardiarypage": NSLocalizedString("mood.newyeardiarypage", comment: ""), "instantphotoejects": NSLocalizedString("mood.instantphotoejects", comment: ""), "balloonpair": NSLocalizedString("mood.balloonpair", comment: ""), "firstnewyearsunrise": NSLocalizedString("mood.firstnewyearsunrise", comment: ""),
        "openanewdoor": NSLocalizedString("mood.openanewdoor", comment: ""), "partyblowerunrolls": NSLocalizedString("mood.partyblowerunrolls", comment: ""), "ribbonspool": NSLocalizedString("mood.ribbonspool", comment: ""), "threecountdownlights": NSLocalizedString("mood.threecountdownlights", comment: ""),
        "startflagunfurls": NSLocalizedString("mood.startflagunfurls", comment: ""), "midnightticket": NSLocalizedString("mood.midnightticket", comment: ""), "newyearcitywindows": NSLocalizedString("mood.newyearcitywindows", comment: ""), "starwishjar": NSLocalizedString("mood.starwishjar", comment: ""),
        "foldingfan": NSLocalizedString("mood.foldingfan", comment: ""), "dragondance": NSLocalizedString("mood.dragondance", comment: ""), "festivaldrum": NSLocalizedString("mood.festivaldrum", comment: ""), "newyearfirework": NSLocalizedString("mood.newyearfirework", comment: ""),
        "mandarinoranges": NSLocalizedString("mood.mandarinoranges", comment: ""), "plumblossom": NSLocalizedString("mood.plumblossom", comment: ""), "koiswim": NSLocalizedString("mood.koiswim", comment: ""), "candiedhawthorn": NSLocalizedString("mood.candiedhawthorn", comment: ""),
        "chineseknot": NSLocalizedString("mood.chineseknot", comment: ""), "windowpapercut": NSLocalizedString("mood.windowpapercut", comment: ""), "festivejacket": NSLocalizedString("mood.festivejacket", comment: ""), "teapour": NSLocalizedString("mood.teapour", comment: ""),
        "reuniondoors": NSLocalizedString("mood.reuniondoors", comment: ""), "steamedprosperitycake": NSLocalizedString("mood.steamedprosperitycake", comment: ""), "revolvinglantern": NSLocalizedString("mood.revolvinglantern", comment: ""), "yuanxiaoinspoon": NSLocalizedString("mood.yuanxiaoinspoon", comment: ""),
        "rabbitpaperlantern": NSLocalizedString("mood.rabbitpaperlantern", comment: ""), "goldfishlantern": NSLocalizedString("mood.goldfishlantern", comment: ""), "lotuslampopens": NSLocalizedString("mood.lotuslampopens", comment: ""), "riddleslip": NSLocalizedString("mood.riddleslip", comment: ""),
        "lanternsonwire": NSLocalizedString("mood.lanternsonwire", comment: ""), "prismlantern": NSLocalizedString("mood.prismlantern", comment: ""), "rollyuanxiao": NSLocalizedString("mood.rollyuanxiao", comment: ""), "sesameyuanxiaosplit": NSLocalizedString("mood.sesameyuanxiaosplit", comment: ""),
        "sugarrabbit": NSLocalizedString("mood.sugarrabbit", comment: ""), "bearcarrieslantern": NSLocalizedString("mood.bearcarrieslantern", comment: ""), "lanternwick": NSLocalizedString("mood.lanternwick", comment: ""), "lanterntasselunwind": NSLocalizedString("mood.lanterntasselunwind", comment: ""),
        "lanternknot": NSLocalizedString("mood.lanternknot", comment: ""), "lanternfairgate": NSLocalizedString("mood.lanternfairgate", comment: ""), "paperlanternunfold": NSLocalizedString("mood.paperlanternunfold", comment: ""), "flouroveryuanxiao": NSLocalizedString("mood.flouroveryuanxiao", comment: ""),
        "floatinglanternreflection": NSLocalizedString("mood.floatinglanternreflection", comment: ""), "fairpinwheellantern": NSLocalizedString("mood.fairpinwheellantern", comment: ""), "chickhatching": NSLocalizedString("mood.chickhatching", comment: ""), "eggdyedip": NSLocalizedString("mood.eggdyedip", comment: ""),
        "eggroll": NSLocalizedString("mood.eggroll", comment: ""), "egghiddeningrass": NSLocalizedString("mood.egghiddeningrass", comment: ""), "easterbasket": NSLocalizedString("mood.easterbasket", comment: ""), "rabbitbehindfence": NSLocalizedString("mood.rabbitbehindfence", comment: ""),
        "rabbitleaps": NSLocalizedString("mood.rabbitleaps", comment: ""), "chocolaterabbitcrack": NSLocalizedString("mood.chocolaterabbitcrack", comment: ""), "carrottug": NSLocalizedString("mood.carrottug", comment: ""), "ribboneggunwinds": NSLocalizedString("mood.ribboneggunwinds", comment: ""),
        "chickfirststeps": NSLocalizedString("mood.chickfirststeps", comment: ""), "daffodilopens": NSLocalizedString("mood.daffodilopens", comment: ""), "springeggnest": NSLocalizedString("mood.springeggnest", comment: ""), "paintedeasteregg": NSLocalizedString("mood.paintedeasteregg", comment: ""),
        "egghuntlens": NSLocalizedString("mood.egghuntlens", comment: ""), "paperrabbitbunting": NSLocalizedString("mood.paperrabbitbunting", comment: ""), "hotcrossbun": NSLocalizedString("mood.hotcrossbun", comment: ""), "bunnyfootprinttrail": NSLocalizedString("mood.bunnyfootprinttrail", comment: ""),
        "littlespringlamb": NSLocalizedString("mood.littlespringlamb", comment: ""), "eastereggcarton": NSLocalizedString("mood.eastereggcarton", comment: ""), "paperplanebanks": NSLocalizedString("mood.paperplanebanks", comment: ""), "blowandpopbubbles": NSLocalizedString("mood.blowandpopbubbles", comment: ""),
        "bearjackinbox": NSLocalizedString("mood.bearjackinbox", comment: ""), "fourbladepinwheel": NSLocalizedString("mood.fourbladepinwheel", comment: ""), "spinningtop": NSLocalizedString("mood.spinningtop", comment: ""), "kitepullsline": NSLocalizedString("mood.kitepullsline", comment: ""),
        "balloondog": NSLocalizedString("mood.balloondog", comment: ""), "playgroundswing": NSLocalizedString("mood.playgroundswing", comment: ""), "sidewalkchalk": NSLocalizedString("mood.sidewalkchalk", comment: ""), "skippingrope": NSLocalizedString("mood.skippingrope", comment: ""),
        "toytrainrolls": NSLocalizedString("mood.toytrainrolls", comment: ""), "stackedblocksfall": NSLocalizedString("mood.stackedblocksfall", comment: ""), "paperboatwaves": NSLocalizedString("mood.paperboatwaves", comment: ""), "blanketpeekaboo": NSLocalizedString("mood.blanketpeekaboo", comment: ""),
        "yoyoreturns": NSLocalizedString("mood.yoyoreturns", comment: ""), "hopscotchstone": NSLocalizedString("mood.hopscotchstone", comment: ""), "toybinoculars": NSLocalizedString("mood.toybinoculars", comment: ""), "puzzlepiecesclick": NSLocalizedString("mood.puzzlepiecesclick", comment: ""),
        "windupduck": NSLocalizedString("mood.windupduck", comment: ""), "icecreamtilts": NSLocalizedString("mood.icecreamtilts", comment: ""), "magpiesbuildbridge": NSLocalizedString("mood.magpiesbuildbridge", comment: ""), "milkywaytwoshores": NSLocalizedString("mood.milkywaytwoshores", comment: ""),
        "threadtheneedle": NSLocalizedString("mood.threadtheneedle", comment: ""), "weavingshuttle": NSLocalizedString("mood.weavingshuttle", comment: ""), "qiaoguoonplate": NSLocalizedString("mood.qiaoguoonplate", comment: ""), "weaverhairpin": NSLocalizedString("mood.weaverhairpin", comment: ""),
        "cowherdstrawhat": NSLocalizedString("mood.cowherdstrawhat", comment: ""), "cowbyriver": NSLocalizedString("mood.cowbyriver", comment: ""), "starsanswer": NSLocalizedString("mood.starsanswer", comment: ""), "magpiebeyondwindow": NSLocalizedString("mood.magpiebeyondwindow", comment: ""),
        "brocadescroll": NSLocalizedString("mood.brocadescroll", comment: ""), "embroideryhoop": NSLocalizedString("mood.embroideryhoop", comment: ""), "floatingneedle": NSLocalizedString("mood.floatingneedle", comment: ""), "dewonsilk": NSLocalizedString("mood.dewonsilk", comment: ""),
        "grapetrellis": NSLocalizedString("mood.grapetrellis", comment: ""), "silkthreadsknot": NSLocalizedString("mood.silkthreadsknot", comment: ""), "magpiefeatheroverwater": NSLocalizedString("mood.magpiefeatheroverwater", comment: ""), "magpielands": NSLocalizedString("mood.magpielands", comment: ""),
        "qixistarmap": NSLocalizedString("mood.qixistarmap", comment: ""), "fruitofferingslice": NSLocalizedString("mood.fruitofferingslice", comment: ""), "moonbehindcloud": NSLocalizedString("mood.moonbehindcloud", comment: ""), "splitmooncake": NSLocalizedString("mood.splitmooncake", comment: ""),
        "jaderabbitpestle": NSLocalizedString("mood.jaderabbitpestle", comment: ""), "osmanthusinbreeze": NSLocalizedString("mood.osmanthusinbreeze", comment: ""), "moonthroughwindow": NSLocalizedString("mood.moonthroughwindow", comment: ""), "mooncakepress": NSLocalizedString("mood.mooncakepress", comment: ""),
        "osmanthustea": NSLocalizedString("mood.osmanthustea", comment: ""), "moonphases": NSLocalizedString("mood.moonphases", comment: ""), "rabbithugsmoon": NSLocalizedString("mood.rabbithugsmoon", comment: ""), "bridgeundermoon": NSLocalizedString("mood.bridgeundermoon", comment: ""),
        "moononwater": NSLocalizedString("mood.moononwater", comment: ""), "vasewithosmanthus": NSLocalizedString("mood.vasewithosmanthus", comment: ""), "persimmononbranch": NSLocalizedString("mood.persimmononbranch", comment: ""), "pomeloopen": NSLocalizedString("mood.pomeloopen", comment: ""),
        "silkmoonfan": NSLocalizedString("mood.silkmoonfan", comment: ""), "mooncakedrawer": NSLocalizedString("mood.mooncakedrawer", comment: ""), "moonlitletter": NSLocalizedString("mood.moonlitletter", comment: ""), "clayrabbitnod": NSLocalizedString("mood.clayrabbitnod", comment: ""),
        "rabbitswatchmoon": NSLocalizedString("mood.rabbitswatchmoon", comment: ""), "moonindiary": NSLocalizedString("mood.moonindiary", comment: ""), "hauntedcandle": NSLocalizedString("mood.hauntedcandle", comment: ""), "potionbottle": NSLocalizedString("mood.potionbottle", comment: ""),
        "cauldron": NSLocalizedString("mood.cauldron", comment: ""), "hauntedhouse": NSLocalizedString("mood.hauntedhouse", comment: ""), "creakycoffin": NSLocalizedString("mood.creakycoffin", comment: ""), "chatteringskull": NSLocalizedString("mood.chatteringskull", comment: ""),
        "witchbroom": NSLocalizedString("mood.witchbroom", comment: ""), "werewolfmoon": NSLocalizedString("mood.werewolfmoon", comment: ""), "mummyunwrapped": NSLocalizedString("mood.mummyunwrapped", comment: ""), "vampirebear": NSLocalizedString("mood.vampirebear", comment: ""),
        "monsterhand": NSLocalizedString("mood.monsterhand", comment: ""), "blackcat": NSLocalizedString("mood.blackcat", comment: ""), "crystalball": NSLocalizedString("mood.crystalball", comment: ""), "scarecrow": NSLocalizedString("mood.scarecrow", comment: ""),
        "marigoldbloom": NSLocalizedString("mood.marigoldbloom", comment: ""), "pathofpetals": NSLocalizedString("mood.pathofpetals", comment: ""), "marigoldarch": NSLocalizedString("mood.marigoldarch", comment: ""), "ofrendacandles": NSLocalizedString("mood.ofrendacandles", comment: ""),
        "papelpicadogarland": NSLocalizedString("mood.papelpicadogarland", comment: ""), "sugarskullflowerlines": NSLocalizedString("mood.sugarskullflowerlines", comment: ""), "pandemuerto": NSLocalizedString("mood.pandemuerto", comment: ""), "offeringwater": NSLocalizedString("mood.offeringwater", comment: ""),
        "copalwarmsmoke": NSLocalizedString("mood.copalwarmsmoke", comment: ""), "remembranceframe": NSLocalizedString("mood.remembranceframe", comment: ""), "basketofmarigolds": NSLocalizedString("mood.basketofmarigolds", comment: ""), "papelpicadounfolds": NSLocalizedString("mood.papelpicadounfolds", comment: ""),
        "marigoldflowercrown": NSLocalizedString("mood.marigoldflowercrown", comment: ""), "clayjugpours": NSLocalizedString("mood.clayjugpours", comment: ""), "candiedpumpkin": NSLocalizedString("mood.candiedpumpkin", comment: ""), "butterflyovermarigold": NSLocalizedString("mood.butterflyovermarigold", comment: ""),
        "catrinaflowerhat": NSLocalizedString("mood.catrinaflowerhat", comment: ""), "flowersonofrenda": NSLocalizedString("mood.flowersonofrenda", comment: ""), "altarclothunrolls": NSLocalizedString("mood.altarclothunrolls", comment: ""), "leaveamarigold": NSLocalizedString("mood.leaveamarigold", comment: ""),
        "christmastree": NSLocalizedString("mood.christmastree", comment: ""), "snowglobe": NSLocalizedString("mood.snowglobe", comment: ""), "surprisegift": NSLocalizedString("mood.surprisegift", comment: ""), "jinglereindeer": NSLocalizedString("mood.jinglereindeer", comment: ""),
        "santachimney": NSLocalizedString("mood.santachimney", comment: ""), "christmasstocking": NSLocalizedString("mood.christmasstocking", comment: ""), "candycanes": NSLocalizedString("mood.candycanes", comment: ""), "christmaswreath": NSLocalizedString("mood.christmaswreath", comment: ""),
        "gingerbreadbear": NSLocalizedString("mood.gingerbreadbear", comment: ""), "glassbauble": NSLocalizedString("mood.glassbauble", comment: ""), "snowmanhat": NSLocalizedString("mood.snowmanhat", comment: ""), "snowflakecrystal": NSLocalizedString("mood.snowflakecrystal", comment: ""),
        "snowycabin": NSLocalizedString("mood.snowycabin", comment: ""), "santasleigh": NSLocalizedString("mood.santasleigh", comment: ""), "twinchristmasbells": NSLocalizedString("mood.twinchristmasbells", comment: ""), "woolenmittens": NSLocalizedString("mood.woolenmittens", comment: ""),
        "mistletoe": NSLocalizedString("mood.mistletoe", comment: ""), "nutcracker": NSLocalizedString("mood.nutcracker", comment: ""), "hotcocoa": NSLocalizedString("mood.hotcocoa", comment: ""), "christmaspostbox": NSLocalizedString("mood.christmaspostbox", comment: ""),
        "evecouplet": NSLocalizedString("mood.evecouplet", comment: ""), "evepapercut": NSLocalizedString("mood.evepapercut", comment: ""), "evehomecoming": NSLocalizedString("mood.evehomecoming", comment: ""), "everedlantern": NSLocalizedString("mood.everedlantern", comment: ""),
        "evehiddensteam": NSLocalizedString("mood.evehiddensteam", comment: ""), "evedumplingblessing": NSLocalizedString("mood.evedumplingblessing", comment: ""), "evegroceries": NSLocalizedString("mood.evegroceries", comment: ""), "evespiritjar": NSLocalizedString("mood.evespiritjar", comment: ""),
        "evereunionseat": NSLocalizedString("mood.evereunionseat", comment: ""), "evefish": NSLocalizedString("mood.evefish", comment: ""), "evericecake": NSLocalizedString("mood.evericecake", comment: ""), "evejacket": NSLocalizedString("mood.evejacket", comment: ""),
        "evepillowsecret": NSLocalizedString("mood.evepillowsecret", comment: ""), "evetangerinepeel": NSLocalizedString("mood.evetangerinepeel", comment: ""), "evetearefill": NSLocalizedString("mood.evetearefill", comment: ""), "everedcandle": NSLocalizedString("mood.everedcandle", comment: ""),
        "evefirecrackers": NSLocalizedString("mood.evefirecrackers", comment: ""), "evebell": NSLocalizedString("mood.evebell", comment: ""), "eveseeds": NSLocalizedString("mood.eveseeds", comment: ""), "evelitwindow": NSLocalizedString("mood.evelitwindow", comment: ""),
        "qingmingrainumbrella": NSLocalizedString("mood.qingmingrainumbrella", comment: ""),
        "qingmingpapermoney": NSLocalizedString("mood.qingmingpapermoney", comment: ""),
        "qingminggravesoil": NSLocalizedString("mood.qingminggravesoil", comment: ""),
        "qingmingwillowbreeze": NSLocalizedString("mood.qingmingwillowbreeze", comment: ""),
        "qingmingstonebridge": NSLocalizedString("mood.qingmingstonebridge", comment: ""),
        "qingmingsweptleaves": NSLocalizedString("mood.qingmingsweptleaves", comment: ""),
        "qingmingwhitechrysanthemum": NSLocalizedString("mood.qingmingwhitechrysanthemum", comment: ""),
        "qingminghillsidememorial": NSLocalizedString("mood.qingminghillsidememorial", comment: ""),
        "qingmingincense": NSLocalizedString("mood.qingmingincense", comment: ""),
        "qingmingmemorialwine": NSLocalizedString("mood.qingmingmemorialwine", comment: ""),
        "qingmingmugwort": NSLocalizedString("mood.qingmingmugwort", comment: ""),
        "qingmingqingtuan": NSLocalizedString("mood.qingmingqingtuan", comment: ""),
        "qingmingspringtea": NSLocalizedString("mood.qingmingspringtea", comment: ""),
        "qingmingapricotvillage": NSLocalizedString("mood.qingmingapricotvillage", comment: ""),
        "qingmingbambooshoot": NSLocalizedString("mood.qingmingbambooshoot", comment: ""),
        "qingmingkite": NSLocalizedString("mood.qingmingkite", comment: ""),
        "qingmingflowerswing": NSLocalizedString("mood.qingmingflowerswing", comment: ""),
        "qingmingshepherdflute": NSLocalizedString("mood.qingmingshepherdflute", comment: ""),
        "qingmingswallowbranch": NSLocalizedString("mood.qingmingswallowbranch", comment: ""),
        "qingmingreturningboat": NSLocalizedString("mood.qingmingreturningboat", comment: ""),
        "dongzhidumplingsvinegar": NSLocalizedString("mood.dongzhidumplingsvinegar", comment: ""),
        "dongzhisweetpotatoballs": NSLocalizedString("mood.dongzhisweetpotatoballs", comment: ""),
        "dongzhininenineplum": NSLocalizedString("mood.dongzhininenineplum", comment: ""),
        "dongzhilongshadow": NSLocalizedString("mood.dongzhilongshadow", comment: ""),
        "dongzhipoundingrice": NSLocalizedString("mood.dongzhipoundingrice", comment: ""),
        "dongzhiosmanthuswine": NSLocalizedString("mood.dongzhiosmanthuswine", comment: ""),
        "dongzhifamilyhotpot": NSLocalizedString("mood.dongzhifamilyhotpot", comment: ""),
        "dongzhiredbeanrice": NSLocalizedString("mood.dongzhiredbeanrice", comment: ""),
        "dongzhifrostpersimmon": NSLocalizedString("mood.dongzhifrostpersimmon", comment: ""),
        "dongzhigiftslippers": NSLocalizedString("mood.dongzhigiftslippers", comment: ""),
        "dongzhiearmuffs": NSLocalizedString("mood.dongzhiearmuffs", comment: ""),
        "dongzhichestnut": NSLocalizedString("mood.dongzhichestnut", comment: ""),
        "dongzhisnowpine": NSLocalizedString("mood.dongzhisnowpine", comment: ""),
        "dongzhideershedsantler": NSLocalizedString("mood.dongzhideershedsantler", comment: ""),
        "dongzhispringwater": NSLocalizedString("mood.dongzhispringwater", comment: ""),
        "dongzhilongestnight": NSLocalizedString("mood.dongzhilongestnight", comment: ""),
        "dongzhiflyingscarf": NSLocalizedString("mood.dongzhiflyingscarf", comment: ""),
        "dongzhiwarmorange": NSLocalizedString("mood.dongzhiwarmorange", comment: ""),
        "dongzhisnowywindow": NSLocalizedString("mood.dongzhisnowywindow", comment: ""),
        "dongzhiwontons": NSLocalizedString("mood.dongzhiwontons", comment: ""),
        "valentineheartarrow": NSLocalizedString("mood.valentineheartarrow", comment: ""),
        "valentinesinglerose": NSLocalizedString("mood.valentinesinglerose", comment: ""),
        "valentinelipstickkiss": NSLocalizedString("mood.valentinelipstickkiss", comment: ""),
        "valentineheartseal": NSLocalizedString("mood.valentineheartseal", comment: ""),
        "valentinestolenchocolate": NSLocalizedString("mood.valentinestolenchocolate", comment: ""),
        "valentinechocolatedippedstrawberry": NSLocalizedString("mood.valentinechocolatedippedstrawberry", comment: ""),
        "valentinedessertsfortwo": NSLocalizedString("mood.valentinedessertsfortwo", comment: ""),
        "valentinetwostraws": NSLocalizedString("mood.valentinetwostraws", comment: ""),
        "valentineperfume": NSLocalizedString("mood.valentineperfume", comment: ""),
        "valentinesidebysidechairs": NSLocalizedString("mood.valentinesidebysidechairs", comment: ""),
        "valentinelovesong": NSLocalizedString("mood.valentinelovesong", comment: ""),
        "valentinecandlelitdinner": NSLocalizedString("mood.valentinecandlelitdinner", comment: ""),
        "valentineattractinghearts": NSLocalizedString("mood.valentineattractinghearts", comment: ""),
        "valentineheartballoon": NSLocalizedString("mood.valentineheartballoon", comment: ""),
        "valentinecouplephoto": NSLocalizedString("mood.valentinecouplephoto", comment: ""),
        "valentineopeninggift": NSLocalizedString("mood.valentineopeninggift", comment: ""),
        "valentineheartlock": NSLocalizedString("mood.valentineheartlock", comment: ""),
        "valentineheartglasses": NSLocalizedString("mood.valentineheartglasses", comment: ""),
        "valentineringbox": NSLocalizedString("mood.valentineringbox", comment: ""),
        "valentineflyingmessage": NSLocalizedString("mood.valentineflyingmessage", comment: ""),
        "duanwuwrapzongzi": NSLocalizedString("mood.duanwuwrapzongzi", comment: ""),
        "duanwuricetoleaf": NSLocalizedString("mood.duanwuricetoleaf", comment: ""),
        "duanwueggyolkzongzi": NSLocalizedString("mood.duanwueggyolkzongzi", comment: ""),
        "duanwusaltedegg": NSLocalizedString("mood.duanwusaltedegg", comment: ""),
        "duanwudragonboat": NSLocalizedString("mood.duanwudragonboat", comment: ""),
        "duanwudrumming": NSLocalizedString("mood.duanwudrumming", comment: ""),
        "duanwupaddle": NSLocalizedString("mood.duanwupaddle", comment: ""),
        "duanwugong": NSLocalizedString("mood.duanwugong", comment: ""),
        "duanwudoorartemisia": NSLocalizedString("mood.duanwudoorartemisia", comment: ""),
        "duanwusachet": NSLocalizedString("mood.duanwusachet", comment: ""),
        "duanwucolorfulcord": NSLocalizedString("mood.duanwucolorfulcord", comment: ""),
        "duanwueggnet": NSLocalizedString("mood.duanwueggnet", comment: ""),
        "duanwucalamussword": NSLocalizedString("mood.duanwucalamussword", comment: ""),
        "duanwumugwortgourd": NSLocalizedString("mood.duanwumugwortgourd", comment: ""),
        "duanwuorchidbath": NSLocalizedString("mood.duanwuorchidbath", comment: ""),
        "duanwupomegranateflower": NSLocalizedString("mood.duanwupomegranateflower", comment: ""),
        "duanwuwinejar": NSLocalizedString("mood.duanwuwinejar", comment: ""),
        "duanwugiftfan": NSLocalizedString("mood.duanwugiftfan", comment: ""),
        "duanwuwillowarchery": NSLocalizedString("mood.duanwuwillowarchery", comment: ""),
        "duanwunoonwater": NSLocalizedString("mood.duanwunoonwater", comment: ""),
        "chongyangmountainview": NSLocalizedString("mood.chongyangmountainview", comment: ""),
        "chongyangbambooandflask": NSLocalizedString("mood.chongyangbambooandflask", comment: ""),
        "chongyangsteppingstones": NSLocalizedString("mood.chongyangsteppingstones", comment: ""),
        "chongyanghillpavilion": NSLocalizedString("mood.chongyanghillpavilion", comment: ""),
        "chongyangpottedchrysanthemum": NSLocalizedString("mood.chongyangpottedchrysanthemum", comment: ""),
        "chongyangpickingchrysanthemum": NSLocalizedString("mood.chongyangpickingchrysanthemum", comment: ""),
        "chongyangchrysanthemumcomb": NSLocalizedString("mood.chongyangchrysanthemumcomb", comment: ""),
        "chongyangchrysanthemumwine": NSLocalizedString("mood.chongyangchrysanthemumwine", comment: ""),
        "chongyangcornel": NSLocalizedString("mood.chongyangcornel", comment: ""),
        "chongyangwindblownhat": NSLocalizedString("mood.chongyangwindblownhat", comment: ""),
        "chongyangchongyangcake": NSLocalizedString("mood.chongyangchongyangcake", comment: ""),
        "chongyangjujubecake": NSLocalizedString("mood.chongyangjujubecake", comment: ""),
        "chongyangsouthboundgeese": NSLocalizedString("mood.chongyangsouthboundgeese", comment: ""),
        "chongyangfrostedmaple": NSLocalizedString("mood.chongyangfrostedmaple", comment: ""),
        "chongyangginkgoleaves": NSLocalizedString("mood.chongyangginkgoleaves", comment: ""),
        "chongyangdryingpersimmon": NSLocalizedString("mood.chongyangdryingpersimmon", comment: ""),
        "chongyanglongevitynoodles": NSLocalizedString("mood.chongyanglongevitynoodles", comment: ""),
        "chongyangreadingtogether": NSLocalizedString("mood.chongyangreadingtogether", comment: ""),
        "chongyanglongevitypeach": NSLocalizedString("mood.chongyanglongevitypeach", comment: ""),
        "chongyangpinecrane": NSLocalizedString("mood.chongyangpinecrane", comment: ""),
    ]

    /// 节日心情 key：只有 LottieEmotes/ 下深浅 JSON，无 PNG 静态图；
    /// 不进资产检查（只认 PNG）、不进回应侧 BearyEmoteKeys.all；
    /// 内联渲染走 Lottie 静态帧（见 inlineAttachment），不走 PNG 口径；
    /// 现阶段不做领取门禁，人人可见可用。
    static let newyearMoodKeys: [String] = [
        "clockstrikesmidnight", "calendarflips", "partypopper", "newyearclink",
        "sparklerstar", "countdownskyburst", "hourglassturn", "partyhattip",
        "newyeardiarypage", "instantphotoejects", "balloonpair", "firstnewyearsunrise",
        "openanewdoor", "partyblowerunrolls", "ribbonspool", "threecountdownlights",
        "startflagunfurls", "midnightticket", "newyearcitywindows", "starwishjar"
    ]
    // 除夕 v5.2：编号与交付 index.csv 保持稳定；静态帧不改循环标记或原 JSON。
    static let eveMoodKeys: [String] = [
        "evecouplet", "evepapercut", "evehomecoming", "everedlantern",
        "evehiddensteam", "evedumplingblessing", "evegroceries", "evespiritjar",
        "evereunionseat", "evefish", "evericecake", "evejacket",
        "evepillowsecret", "evetangerinepeel", "evetearefill", "everedcandle",
        "evefirecrackers", "evebell", "eveseeds", "evelitwindow"
    ]
    static let eveMoodStaticFrames: [String: Int] = [
        "evecouplet": 87, "evepapercut": 116, "evehomecoming": 119, "everedlantern": 89,
        "evehiddensteam": 64, "evedumplingblessing": 35, "evegroceries": 63, "evespiritjar": 97,
        "evereunionseat": 164, "evefish": 96, "evericecake": 58, "evejacket": 127,
        "evepillowsecret": 42, "evetangerinepeel": 108, "evetearefill": 173, "everedcandle": 154,
        "evefirecrackers": 15, "evebell": 71, "eveseeds": 39, "evelitwindow": 367
    ]
    static let springMoodKeys: [String] = [
        "lantern", "redenvelope", "dumpling", "firecracker",
        "liondance", "ingot", "foldingfan", "dragondance",
        "festivaldrum", "newyearfirework", "mandarinoranges", "plumblossom",
        "koiswim", "candiedhawthorn", "chineseknot", "windowpapercut",
        "festivejacket", "teapour", "reuniondoors", "steamedprosperitycake"
    ]
    static let lanternMoodKeys: [String] = [
        "revolvinglantern", "yuanxiaoinspoon", "rabbitpaperlantern", "goldfishlantern",
        "lotuslampopens", "riddleslip", "lanternsonwire", "prismlantern",
        "rollyuanxiao", "sesameyuanxiaosplit", "sugarrabbit", "bearcarrieslantern",
        "lanternwick", "lanterntasselunwind", "lanternknot", "lanternfairgate",
        "paperlanternunfold", "flouroveryuanxiao", "floatinglanternreflection", "fairpinwheellantern"
    ]
    static let easterMoodKeys: [String] = [
        "chickhatching", "eggdyedip", "eggroll", "egghiddeningrass",
        "easterbasket", "rabbitbehindfence", "rabbitleaps", "chocolaterabbitcrack",
        "carrottug", "ribboneggunwinds", "chickfirststeps", "daffodilopens",
        "springeggnest", "paintedeasteregg", "egghuntlens", "paperrabbitbunting",
        "hotcrossbun", "bunnyfootprinttrail", "littlespringlamb", "eastereggcarton"
    ]
    static let childrenMoodKeys: [String] = [
        "paperplanebanks", "blowandpopbubbles", "bearjackinbox", "fourbladepinwheel",
        "spinningtop", "kitepullsline", "balloondog", "playgroundswing",
        "sidewalkchalk", "skippingrope", "toytrainrolls", "stackedblocksfall",
        "paperboatwaves", "blanketpeekaboo", "yoyoreturns", "hopscotchstone",
        "toybinoculars", "puzzlepiecesclick", "windupduck", "icecreamtilts"
    ]
    static let qixiMoodKeys: [String] = [
        "magpiesbuildbridge", "milkywaytwoshores", "threadtheneedle", "weavingshuttle",
        "qiaoguoonplate", "weaverhairpin", "cowherdstrawhat", "cowbyriver",
        "starsanswer", "magpiebeyondwindow", "brocadescroll", "embroideryhoop",
        "floatingneedle", "dewonsilk", "grapetrellis", "silkthreadsknot",
        "magpiefeatheroverwater", "magpielands", "qixistarmap", "fruitofferingslice"
    ]
    static let midautumnMoodKeys: [String] = [
        "moonbehindcloud", "splitmooncake", "jaderabbitpestle", "osmanthusinbreeze",
        "moonthroughwindow", "mooncakepress", "osmanthustea", "moonphases",
        "rabbithugsmoon", "bridgeundermoon", "moononwater", "vasewithosmanthus",
        "persimmononbranch", "pomeloopen", "silkmoonfan", "mooncakedrawer",
        "moonlitletter", "clayrabbitnod", "rabbitswatchmoon", "moonindiary"
    ]
    static let halloweenMoodKeys: [String] = [
        "pumpkin", "ghost", "bat", "witchhat",
        "candy", "spider", "hauntedcandle", "potionbottle",
        "cauldron", "hauntedhouse", "creakycoffin", "chatteringskull",
        "witchbroom", "werewolfmoon", "mummyunwrapped", "vampirebear",
        "monsterhand", "blackcat", "crystalball", "scarecrow"
    ]
    static let dayofthedeadMoodKeys: [String] = [
        "marigoldbloom", "pathofpetals", "marigoldarch", "ofrendacandles",
        "papelpicadogarland", "sugarskullflowerlines", "pandemuerto", "offeringwater",
        "copalwarmsmoke", "remembranceframe", "basketofmarigolds", "papelpicadounfolds",
        "marigoldflowercrown", "clayjugpours", "candiedpumpkin", "butterflyovermarigold",
        "catrinaflowerhat", "flowersonofrenda", "altarclothunrolls", "leaveamarigold"
    ]
    static let christmasMoodKeys: [String] = [
        "christmastree", "snowglobe", "surprisegift", "jinglereindeer",
        "santachimney", "christmasstocking", "candycanes", "christmaswreath",
        "gingerbreadbear", "glassbauble", "snowmanhat", "snowflakecrystal",
        "snowycabin", "santasleigh", "twinchristmasbells", "woolenmittens",
        "mistletoe", "nutcracker", "hotcocoa", "christmaspostbox"
    ]
    static let qingmingMoodKeys: [String] = [
        "qingmingrainumbrella", "qingmingpapermoney", "qingminggravesoil", "qingmingwillowbreeze",
        "qingmingstonebridge", "qingmingsweptleaves", "qingmingwhitechrysanthemum", "qingminghillsidememorial",
        "qingmingincense", "qingmingmemorialwine", "qingmingmugwort", "qingmingqingtuan",
        "qingmingspringtea", "qingmingapricotvillage", "qingmingbambooshoot", "qingmingkite",
        "qingmingflowerswing", "qingmingshepherdflute", "qingmingswallowbranch", "qingmingreturningboat"
    ]
    static let dongzhiMoodKeys: [String] = [
        "dongzhidumplingsvinegar", "dongzhisweetpotatoballs", "dongzhininenineplum", "dongzhilongshadow",
        "dongzhipoundingrice", "dongzhiosmanthuswine", "dongzhifamilyhotpot", "dongzhiredbeanrice",
        "dongzhifrostpersimmon", "dongzhigiftslippers", "dongzhiearmuffs", "dongzhichestnut",
        "dongzhisnowpine", "dongzhideershedsantler", "dongzhispringwater", "dongzhilongestnight",
        "dongzhiflyingscarf", "dongzhiwarmorange", "dongzhisnowywindow", "dongzhiwontons"
    ]
    static let valentineMoodKeys: [String] = [
        "valentineheartarrow", "valentinesinglerose", "valentinelipstickkiss", "valentineheartseal",
        "valentinestolenchocolate", "valentinechocolatedippedstrawberry", "valentinedessertsfortwo", "valentinetwostraws",
        "valentineperfume", "valentinesidebysidechairs", "valentinelovesong", "valentinecandlelitdinner",
        "valentineattractinghearts", "valentineheartballoon", "valentinecouplephoto", "valentineopeninggift",
        "valentineheartlock", "valentineheartglasses", "valentineringbox", "valentineflyingmessage"
    ]
    static let duanwuMoodKeys: [String] = [
        "duanwuwrapzongzi", "duanwuricetoleaf", "duanwueggyolkzongzi", "duanwusaltedegg",
        "duanwudragonboat", "duanwudrumming", "duanwupaddle", "duanwugong",
        "duanwudoorartemisia", "duanwusachet", "duanwucolorfulcord", "duanwueggnet",
        "duanwucalamussword", "duanwumugwortgourd", "duanwuorchidbath", "duanwupomegranateflower",
        "duanwuwinejar", "duanwugiftfan", "duanwuwillowarchery", "duanwunoonwater"
    ]
    static let chongyangMoodKeys: [String] = [
        "chongyangmountainview", "chongyangbambooandflask", "chongyangsteppingstones", "chongyanghillpavilion",
        "chongyangpottedchrysanthemum", "chongyangpickingchrysanthemum", "chongyangchrysanthemumcomb", "chongyangchrysanthemumwine",
        "chongyangcornel", "chongyangwindblownhat", "chongyangchongyangcake", "chongyangjujubecake",
        "chongyangsouthboundgeese", "chongyangfrostedmaple", "chongyangginkgoleaves", "chongyangdryingpersimmon",
        "chongyanglongevitynoodles", "chongyangreadingtogether", "chongyanglongevitypeach", "chongyangpinecrane"
    ]
    static let additionalFestivalMoodKeys: [String] = qingmingMoodKeys + dongzhiMoodKeys + valentineMoodKeys + duanwuMoodKeys + chongyangMoodKeys
    private static let additionalFestivalStaticFrames: [String: Int] = [
        "qingmingrainumbrella": 21,
        "qingmingpapermoney": 61,
        "qingminggravesoil": 61,
        "qingmingwillowbreeze": 72,
        "qingmingstonebridge": 158,
        "qingmingsweptleaves": 56,
        "qingmingwhitechrysanthemum": 86,
        "qingminghillsidememorial": 205,
        "qingmingincense": 100,
        "qingmingmemorialwine": 115,
        "qingmingmugwort": 63,
        "qingmingqingtuan": 64,
        "qingmingspringtea": 76,
        "qingmingapricotvillage": 72,
        "qingmingbambooshoot": 134,
        "qingmingkite": 43,
        "qingmingflowerswing": 13,
        "qingmingshepherdflute": 55,
        "qingmingswallowbranch": 5,
        "qingmingreturningboat": 194,
        "dongzhidumplingsvinegar": 0,
        "dongzhisweetpotatoballs": 0,
        "dongzhininenineplum": 0,
        "dongzhilongshadow": 0,
        "dongzhipoundingrice": 0,
        "dongzhiosmanthuswine": 0,
        "dongzhifamilyhotpot": 0,
        "dongzhiredbeanrice": 0,
        "dongzhifrostpersimmon": 0,
        "dongzhigiftslippers": 0,
        "dongzhiearmuffs": 0,
        "dongzhichestnut": 0,
        "dongzhisnowpine": 0,
        "dongzhideershedsantler": 0,
        "dongzhispringwater": 0,
        "dongzhilongestnight": 0,
        "dongzhiflyingscarf": 0,
        "dongzhiwarmorange": 0,
        "dongzhisnowywindow": 0,
        "dongzhiwontons": 0,
        "valentineheartarrow": 0,
        "valentinesinglerose": 0,
        "valentinelipstickkiss": 0,
        "valentineheartseal": 0,
        "valentinestolenchocolate": 0,
        "valentinechocolatedippedstrawberry": 0,
        "valentinedessertsfortwo": 0,
        "valentinetwostraws": 0,
        "valentineperfume": 0,
        "valentinesidebysidechairs": 0,
        "valentinelovesong": 0,
        "valentinecandlelitdinner": 0,
        "valentineattractinghearts": 0,
        "valentineheartballoon": 0,
        "valentinecouplephoto": 0,
        "valentineopeninggift": 0,
        "valentineheartlock": 0,
        "valentineheartglasses": 0,
        "valentineringbox": 0,
        "valentineflyingmessage": 0,
        "duanwuwrapzongzi": 0,
        "duanwuricetoleaf": 0,
        "duanwueggyolkzongzi": 0,
        "duanwusaltedegg": 0,
        "duanwudragonboat": 0,
        "duanwudrumming": 0,
        "duanwupaddle": 0,
        "duanwugong": 0,
        "duanwudoorartemisia": 0,
        "duanwusachet": 0,
        "duanwucolorfulcord": 0,
        "duanwueggnet": 0,
        "duanwucalamussword": 0,
        "duanwumugwortgourd": 0,
        "duanwuorchidbath": 0,
        "duanwupomegranateflower": 0,
        "duanwuwinejar": 0,
        "duanwugiftfan": 0,
        "duanwuwillowarchery": 0,
        "duanwunoonwater": 0,
        "chongyangmountainview": 0,
        "chongyangbambooandflask": 0,
        "chongyangsteppingstones": 0,
        "chongyanghillpavilion": 0,
        "chongyangpottedchrysanthemum": 0,
        "chongyangpickingchrysanthemum": 0,
        "chongyangchrysanthemumcomb": 0,
        "chongyangchrysanthemumwine": 0,
        "chongyangcornel": 0,
        "chongyangwindblownhat": 0,
        "chongyangchongyangcake": 0,
        "chongyangjujubecake": 0,
        "chongyangsouthboundgeese": 0,
        "chongyangfrostedmaple": 0,
        "chongyangginkgoleaves": 0,
        "chongyangdryingpersimmon": 0,
        "chongyanglongevitynoodles": 0,
        "chongyangreadingtogether": 0,
        "chongyanglongevitypeach": 0,
        "chongyangpinecrane": 0,
    ]
    static let festivalRecommendedStaticFrames = eveMoodStaticFrames.merging(additionalFestivalStaticFrames) { old, _ in old }
    static let festivalMoodKeys: [String] = newyearMoodKeys + eveMoodKeys + springMoodKeys + lanternMoodKeys + easterMoodKeys + childrenMoodKeys + qixiMoodKeys + midautumnMoodKeys + halloweenMoodKeys + dayofthedeadMoodKeys + christmasMoodKeys + additionalFestivalMoodKeys

    /// 内联心情记号（编辑器熊脸图 ↔ 落库纯文本的中间层）：
    /// 编辑器里心情是图片附件，正文/标题落库与后端都只存纯文本，故附件在
    /// 发出/存草稿时转成记号 `[mood:<key>]`，读回编辑器/卡片/详情时再转回图。
    /// 前 32 只熊脸＋后 8 只物件（2026-11-20 Li 定：编辑器统一表情入口
    /// 可插全部 40 只，8 只物件重进记号集）＋节日 320 款；
    /// 前 32 只即旧编辑器默认组（2026-11-18 选择器已删，不再另抄一份）；
    /// 节日款只进本集与 moodNames（资产检查只认 PNG）。
    /// 未知 key 的记号原样当文字，不凭空变图。用户手打的同形文字也会在读回时变图，
    /// 这是记号方案固有的撞形口径，已在交回说明里写明。
    static let bearMoodKeys: [String] = [
        "agree", "happy", "applause", "cheer", "comfort", "confused", "love", "determined",
        "facepalm", "shy", "goodnight", "hug", "wink", "idea", "kiss", "thinking",
        "listening", "lonely", "speechless", "nope", "surprised", "pat", "peek", "sleepy",
        "proud", "shrug", "sorry", "cry", "angry", "thanks", "zap", "wave",
        "candle", "flower", "letter", "paperplane", "sprout", "tea", "umbrella", "wish",
        "pumpkin", "ghost", "bat", "witchhat", "candy", "spider",
        "lantern", "redenvelope", "dumpling", "firecracker", "liondance", "ingot",
        "clockstrikesmidnight", "calendarflips", "partypopper", "newyearclink",
        "sparklerstar", "countdownskyburst", "hourglassturn", "partyhattip",
        "newyeardiarypage", "instantphotoejects", "balloonpair", "firstnewyearsunrise",
        "openanewdoor", "partyblowerunrolls", "ribbonspool", "threecountdownlights",
        "startflagunfurls", "midnightticket", "newyearcitywindows", "starwishjar",
        "foldingfan", "dragondance", "festivaldrum", "newyearfirework",
        "mandarinoranges", "plumblossom", "koiswim", "candiedhawthorn",
        "chineseknot", "windowpapercut", "festivejacket", "teapour",
        "reuniondoors", "steamedprosperitycake", "revolvinglantern", "yuanxiaoinspoon",
        "rabbitpaperlantern", "goldfishlantern", "lotuslampopens", "riddleslip",
        "lanternsonwire", "prismlantern", "rollyuanxiao", "sesameyuanxiaosplit",
        "sugarrabbit", "bearcarrieslantern", "lanternwick", "lanterntasselunwind",
        "lanternknot", "lanternfairgate", "paperlanternunfold", "flouroveryuanxiao",
        "floatinglanternreflection", "fairpinwheellantern", "chickhatching", "eggdyedip",
        "eggroll", "egghiddeningrass", "easterbasket", "rabbitbehindfence",
        "rabbitleaps", "chocolaterabbitcrack", "carrottug", "ribboneggunwinds",
        "chickfirststeps", "daffodilopens", "springeggnest", "paintedeasteregg",
        "egghuntlens", "paperrabbitbunting", "hotcrossbun", "bunnyfootprinttrail",
        "littlespringlamb", "eastereggcarton", "paperplanebanks", "blowandpopbubbles",
        "bearjackinbox", "fourbladepinwheel", "spinningtop", "kitepullsline",
        "balloondog", "playgroundswing", "sidewalkchalk", "skippingrope",
        "toytrainrolls", "stackedblocksfall", "paperboatwaves", "blanketpeekaboo",
        "yoyoreturns", "hopscotchstone", "toybinoculars", "puzzlepiecesclick",
        "windupduck", "icecreamtilts", "magpiesbuildbridge", "milkywaytwoshores",
        "threadtheneedle", "weavingshuttle", "qiaoguoonplate", "weaverhairpin",
        "cowherdstrawhat", "cowbyriver", "starsanswer", "magpiebeyondwindow",
        "brocadescroll", "embroideryhoop", "floatingneedle", "dewonsilk",
        "grapetrellis", "silkthreadsknot", "magpiefeatheroverwater", "magpielands",
        "qixistarmap", "fruitofferingslice", "moonbehindcloud", "splitmooncake",
        "jaderabbitpestle", "osmanthusinbreeze", "moonthroughwindow", "mooncakepress",
        "osmanthustea", "moonphases", "rabbithugsmoon", "bridgeundermoon",
        "moononwater", "vasewithosmanthus", "persimmononbranch", "pomeloopen",
        "silkmoonfan", "mooncakedrawer", "moonlitletter", "clayrabbitnod",
        "rabbitswatchmoon", "moonindiary", "hauntedcandle", "potionbottle",
        "cauldron", "hauntedhouse", "creakycoffin", "chatteringskull",
        "witchbroom", "werewolfmoon", "mummyunwrapped", "vampirebear",
        "monsterhand", "blackcat", "crystalball", "scarecrow",
        "marigoldbloom", "pathofpetals", "marigoldarch", "ofrendacandles",
        "papelpicadogarland", "sugarskullflowerlines", "pandemuerto", "offeringwater",
        "copalwarmsmoke", "remembranceframe", "basketofmarigolds", "papelpicadounfolds",
        "marigoldflowercrown", "clayjugpours", "candiedpumpkin", "butterflyovermarigold",
        "catrinaflowerhat", "flowersonofrenda", "altarclothunrolls", "leaveamarigold",
        "christmastree", "snowglobe", "surprisegift", "jinglereindeer",
        "santachimney", "christmasstocking", "candycanes", "christmaswreath",
        "gingerbreadbear", "glassbauble", "snowmanhat", "snowflakecrystal",
        "snowycabin", "santasleigh", "twinchristmasbells", "woolenmittens",
        "mistletoe", "nutcracker", "hotcocoa", "christmaspostbox",
    ] + eveMoodKeys + additionalFestivalMoodKeys
    /// 心情统计用白名单：前 32 只熊脸（旧 entry.mood 的取值域，也是服务端
    /// MOOD_KEYS 的 32 key）。节日 320 款是装饰贴纸，不进心情统计。
    static let baseMoodKeys: Set<String> = Set(bearMoodKeys.prefix(32))
    /// 记号正则单例（10 一般 6）：列表逐行渲染反复编译同一正则
    /// 是固定税；NSRegularExpression 线程安全，全仓共用一份。
    static let inlineTokenRegex = try? NSRegularExpression(
        pattern: "\\[mood:([a-z]+)\\]|\\[gif:([a-z0-9]+)\\]", options: [])
    static let sentenceRegex = try? NSRegularExpression(
        pattern: "[^。！？!?\\n]+[。！？!]?", options: [])
    static let trailingPartialTokenRegex = try? NSRegularExpression(
        pattern: "\\[(mood|gif):[a-z0-9]*$", options: [])
    /// 正文首枚心情记号：取正文里第一个白名单内的 [mood:<key>] 记号；
    /// 白名单外的记号（未知 key、节日贴纸）不计，继续往后找。每篇只算一票。
    /// 与渲染侧同款正则（inlineAttributedText），不另起一套。
    static func firstMoodKey(in plain: String) -> String? {
        guard let regex = inlineTokenRegex else { return nil }
        let ns = plain as NSString
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if baseMoodKeys.contains(key) { return key }
            }
        }
        return nil
    }
    /// 正文最后一句：去 [mood:]/[gif:] 记号后按 。！？!? 与换行分句，取最后一句
    /// 非空句（句末标点保留）；无可引用的句子时为 nil。留灯引用句与回来卡片共用：
    /// 21:00 提醒取最新可引用的那篇，回来卡片只取最新一篇的最后一句。
    /// 过长截断约 100 字，截断处补 … 表示未完。
    static func lastSentence(of content: String) -> String? {
        let stripped = plainTextWithoutInlineTokens(content)
        guard let regex = sentenceRegex else { return nil }
        let ns = stripped as NSString
        let sentences = regex.matches(in: stripped, options: [], range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range).trimmed }
            .filter { !$0.isEmpty }
        guard var last = sentences.last else { return nil }
        last = last.truncated(to: 100)
        return last
    }
    static let inlineMoodKeyAttribute = NSAttributedString.Key(rawValue: "BearyInlineMoodKey")
    static func inlineMoodToken(for key: String) -> String? {
        guard bearMoodKeys.contains(key) else { return nil }
        return "[mood:\(key)]"
    }
    /// 内联 GIF 记号属性（附件上存 rand，解析时按 rand 在 gifImageKeys 里找回完整 key）。
    static let inlineGifKeyAttribute = NSAttributedString.Key(rawValue: "BearyInlineGifKey")
    static func inlineGIFToken(for randKey: String) -> String? {
        guard !randKey.isEmpty, randKey.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789").contains($0) }) else { return nil }
        return "[gif:\(randKey)]"
    }
    /// 附件 → 记号：附件字符本身是 U+FFFC，绝不能原样落库；无记号属性的
    /// 未知附件直接跳过，不让占位符污染正文。
    static func inlinePlainText(from attributed: NSAttributedString?) -> String {
        guard let attributed = attributed, attributed.length > 0 else { return "" }
        var out = ""
        let str = attributed.string as NSString
        attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length), options: []) { attrs, range, _ in
            if let rand = attrs[inlineGifKeyAttribute] as? String, let token = inlineGIFToken(for: rand) {
                out += token
            } else if let key = attrs[inlineMoodKeyAttribute] as? String, let token = inlineMoodToken(for: key) {
                out += token
            } else if attrs[.attachment] == nil {
                out += str.substring(with: range)
            }
        }
        return out
    }
    /// 记号 → 附件：尺寸为传入字号的 1.875 倍（正文 17pt 时约 31.9pt，
    /// 2026-11-22 Li 定全站放大），基线按 descender 对齐；1.875 倍已超过
    /// 系统字体 ascent+descent（约 1.196 倍），有表情的行会被顶高、行距
    /// 不匀，Li 已接受（贴纸式显示）。
    static func inlineAttachment(for key: String, font: UIFont, dark: Bool) -> NSAttributedString? {
        guard bearMoodKeys.contains(key) else { return nil }
        let emoteSize = font.pointSize * 1.875
        let image: UIImage?
        if BearyText.festivalMoodKeys.contains(key) {
            // 节日款无 PNG：不走 BearyEmoteImages（深色缺失会进 C3 上报），
            // 直接渲染 Lottie 循环段末帧当静态图。
            image = BearyEmoteView.renderedStaticImage(for: key, dark: dark, size: CGSize(width: emoteSize, height: emoteSize))
        } else {
            image = BearyEmoteImages.image(for: key, dark: dark)
        }
        guard let image = image else { return nil }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: font.descender, width: emoteSize, height: emoteSize)
        attachment.accessibilityLabel = moodNames[key]
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(inlineMoodKeyAttribute, value: key, range: NSRange(location: 0, length: 1))
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: 1))
        return result
    }
    /// 记号 → GIF 附件：尺寸与心情同款（字号 1.875 倍、descender 基线）；
    /// image 是首帧（有缓存首帧时用它，否则 surface2 圆角占位）；动画不走
    /// 附件——卡片/详情/时间线与编辑器正文/标题都走覆盖层播动画。
    static func inlineGIFAttachment(randKey: String, font: UIFont, firstFrame: UIImage? = nil) -> NSAttributedString? {
        guard inlineGIFToken(for: randKey) != nil else { return nil }
        let emoteSize = font.pointSize * 1.875
        let attachment = NSTextAttachment()
        attachment.image = firstFrame ?? inlineGIFPlaceholderImage(size: emoteSize)
        attachment.bounds = CGRect(x: 0, y: font.descender, width: emoteSize, height: emoteSize)
        let result = NSMutableAttributedString(attachment: attachment)
        result.addAttribute(inlineGifKeyAttribute, value: randKey, range: NSRange(location: 0, length: 1))
        result.addAttribute(.font, value: font, range: NSRange(location: 0, length: 1))
        return result
    }

    /// GIF 占位：surface2 圆角矩形（首帧未到时露底，不留空白）。
    static func inlineGIFPlaceholderImage(size: CGFloat) -> UIImage? {
        let side = max(1, size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.image { _ in
            BearyColors.surface2.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerRadius: side * 0.2).fill()
        }
    }

    // MARK: - 正文仅表情放大（2026-11-18 Li 定）

    /// 仅表情放大倍数：与写日记页同款 ×2（参考图实测放大后约 2.2 倍，取 2 倍）。
    static let emojiOnlyFontScale: CGFloat = 2

    /// 正文是否“仅含 ≤3 个表情”：除空白外只剩表情、个数 1...3。
    /// 空白（空格/换行）不计；[mood:]/[gif:] 记号各算一个表情（2026-11-22
    /// Li 定）：先把记号换成单个表情占位再数，正则与 inlineAttributedText
    /// 的记号正则相同。
    /// 写日记页与卡片共用本实现（作曲侧私有副本已删）。
    static func isEmojiOnlyBodyText(_ plain: String) -> Bool {
        // 性能快路：无记号且明显超长（3 个最复杂表情序列也远不到此长）
        // 必非仅表情，跳过整篇正则替换＋过滤。时间线估高/configure 每行
        // 多次调用，长正文逐行整篇扫描是首页滚动固定税。
        if plain.utf16.count > 96, !plain.contains("[mood:"), !plain.contains("[gif:") {
            return false
        }
        let replaced: String
        if let regex = inlineTokenRegex {
            let ns = plain as NSString
            replaced = regex.stringByReplacingMatches(in: plain, options: [], range: NSRange(location: 0, length: ns.length), withTemplate: "🙂")
        } else {
            replaced = plain
        }
        let meaningful = replaced.filter { !$0.isWhitespace }
        guard (1...3).contains(meaningful.count) else { return false }
        return meaningful.allSatisfy { isEmojiCluster($0) }
    }

    /// 一个字素簇是否表情：至少一个“表情呈现”码点（或 VS16 序列），
    /// 且全部码点都是表情相关。Swift 的 Unicode.Scalar.Properties 没有
    /// Emoji_Component 一项，组件类码点改按值认：ZWJ、VS15/VS16、键帽
    /// （20E3 与 0-9/#/*）、标签字符（E0020–E007F，地区旗）。
    /// 这样纯数字、字母、“#”等不算表情；组合表情（ZWJ 全家、肤色、❤️、1️⃣）算一个。
    private static func isEmojiCluster(_ ch: Character) -> Bool {
        let scalars = ch.unicodeScalars
        guard scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) else { return false }
        return scalars.allSatisfy { s in
            s.properties.isEmoji || s.properties.isEmojiModifier
                || s.value == 0x200D || s.value == 0xFE0F || s.value == 0xFE0E || s.value == 0x20E3
                || (0x30...0x39).contains(s.value) || s.value == 0x23 || s.value == 0x2A
                || (0xE0020...0xE007F).contains(s.value)
        }
    }

    /// 正文生效字号：仅表情（≤3 个、无其他文字，[mood:]/[gif:] 记号算表情）时基准字号 ×2，否则基准字号。
    /// 与写日记页同款算法（bodyFont.withSize(pointSize × 2））。
    static func effectiveBodyFont(_ baseFont: UIFont, for plain: String) -> UIFont {
        isEmojiOnlyBodyText(plain) ? baseFont.withSize(baseFont.pointSize * emojiOnlyFontScale) : baseFont
    }

    /// 记号 → 富文本：心情与 GIF 共用同一正则分派；未解析到的记号留原文
    /// （未知心情 key、无对应 image key 的 GIF、旧客户端的手打文本都留原文，不崩）。
    /// gifImageKeys：本篇 images 里的完整 key（解析 [gif:] 时按 rand 找回）；
    /// gifFirstFrames：rand → 已缓存的首帧（编辑器回填时用，缺了即占位）。
    static func inlineAttributedText(from plain: String, font: UIFont, color: UIColor, paragraphStyle: NSParagraphStyle?, dark: Bool, gifImageKeys: [String]? = nil, gifFirstFrames: [String: UIImage]? = nil) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let paragraphStyle = paragraphStyle { attrs[.paragraphStyle] = paragraphStyle }
        // 性能快路：无记号前缀必无匹配，跳过整篇正则扫描（绝大多数日记
        // 无记号，时间线每行标题＋正文各扫一遍是滚动固定税）。
        guard plain.contains("[mood:") || plain.contains("[gif:") else {
            return NSAttributedString(string: plain, attributes: attrs)
        }
        guard let regex = inlineTokenRegex else {
            return NSAttributedString(string: plain, attributes: attrs)
        }
        let ns = plain as NSString
        let result = NSMutableAttributedString()
        var cursor = 0
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            let range = match.range
            if range.location > cursor {
                result.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: range.location - cursor)), attributes: attrs))
            }
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if let attachment = inlineAttachment(for: key, font: font, dark: dark) {
                    result.append(attachment)
                } else {
                    result.append(NSAttributedString(string: ns.substring(with: range), attributes: attrs))
                }
            } else {
                let rand = ns.substring(with: match.range(at: 2))
                if let keys = gifImageKeys, BearyGIF.fullKey(for: rand, in: keys) != nil,
                   let gifAttachment = inlineGIFAttachment(randKey: rand, font: font, firstFrame: gifFirstFrames?[rand]) {
                    result.append(gifAttachment)
                } else {
                    result.append(NSAttributedString(string: ns.substring(with: range), attributes: attrs))
                }
            }
            cursor = range.location + range.length
        }
        if cursor < ns.length {
            result.append(NSAttributedString(string: ns.substring(from: cursor), attributes: attrs))
        }
        return result
    }
    /// 可见字数：一个记号只算 1 字（图占 1 格），供草稿箱字数等纯文本面用；
    /// 编辑器内直接用 attributed 长度（附件本就是 1 格），不用本函数。
    static func inlineVisibleCount(of plain: String) -> Int {
        guard let regex = inlineTokenRegex else { return plain.count }
        let ns = plain as NSString
        var count = plain.count
        for match in regex.matches(in: plain, options: [], range: NSRange(location: 0, length: ns.length)) {
            if match.range(at: 1).location != NSNotFound {
                let key = ns.substring(with: match.range(at: 1))
                if bearMoodKeys.contains(key) { count -= (match.range.length - 1) }
            } else {
                count -= (match.range.length - 1)
            }
        }
        return count
    }

    /// 截断文本尾部的半截记号：服务端摘要按字切片，可能正好切在
    /// [mood:]/[gif:] 记号中间，残段无法匹配、渲染时会原文露出；
    /// 渲染前去掉。完整记号以 ] 结尾，不会被本正则误伤。
    static func stripTrailingPartialInlineToken(_ text: String) -> String {
        guard let regex = trailingPartialTokenRegex else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// 分享／纯文本面：去掉完整的 [mood:]/[gif:] 记号，只留文字。
    /// 与 inlineAttributedText 同一记号正则（渲染时留原文的未知 key／
    /// 大写等，这里同样保留）。未闭合的手打残段不在此处理——
    /// 截断后再走 stripTrailingPartialInlineToken 去尾部残段。
    static func plainTextWithoutInlineTokens(_ text: String) -> String {
        guard let regex = inlineTokenRegex else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    /// 读屏合并 label 专用：心情记号换心情名、GIF 记号去掉、尾部半截
    /// 记号去掉——拼 label 前对标题／正文原文先过这里，不读记号原文。
    static func accessibilityPlainText(_ text: String) -> String {
        BearyInlineToken.accessibilityText(text) { moodNames[$0] }
    }

    /// 天气 key → 中文名（与网页 WX_DEFS 同集 9 种）。
    static let weatherNames: [String: String] = [
        "sun": NSLocalizedString("weather.sun", comment: ""), "cloud": NSLocalizedString("weather.cloud", comment: ""), "cloudy": NSLocalizedString("weather.cloudy", comment: ""), "rain": NSLocalizedString("weather.rain", comment: ""), "snow": NSLocalizedString("weather.snow", comment: ""),
        "fog": NSLocalizedString("weather.fog", comment: ""), "thunder": NSLocalizedString("weather.thunder", comment: ""), "wind": NSLocalizedString("weather.wind", comment: ""), "night": NSLocalizedString("weather.night", comment: ""),
    ]

    /// 天气 key → Lottie 资源 key：night 对应 LottieWeather/moon；其余直通
    /// （drizzle/hail/overcast 也有对应 json）。
    static func weatherLottieKey(for weatherKey: String) -> String {
        weatherKey == "night" ? "moon" : weatherKey
    }

    // Only a recorded clear sky has a time-dependent appearance.
    static func weatherArtwork(_ key: String, createdAt: Int?, timeZone: TimeZone) -> String {
        guard key == "sun", let ms = createdAt else { return key }
        let hour = BearyBeijingDay.calendar(timeZone: timeZone).component(.hour, from: Date(millisecondsSince1970: ms))
        return (6..<18).contains(hour) ? key : "night"
    }

    /// 合法天气 key：九键 + 三别名（drizzle/hail/overcast）。
    static func isValidWeatherKey(_ key: String?) -> Bool {
        guard let key = key?.nonBlank else { return false }
        return weatherNames[key] != nil || ["drizzle", "hail", "overcast"].contains(key)
    }

    /// 气温合理域：-60...60 外按脏值不显/不入库。
    static func validatedTemperatureC(_ temp: Int?) -> Int? {
        guard let temp, (-60...60).contains(temp) else { return nil }
        return temp
    }

    static func weatherStaticKey(for weatherKey: String) -> String {
        switch weatherKey {
        case "drizzle": return "rain"
        case "hail": return "snow"
        case "overcast": return "cloudy"
        default: return weatherKey
        }
    }

    /// iCity：可见性切换无需确认（选择本身即确认，翻回即撤销），旧公开确认框常量已删除。
}


/// 天气 Lottie 覆盖层播／停（卡片落点行与详情页共用；原两处各写一套）。
/// 统一行为取详情版：已有覆盖层须仍挂在图标视图上且同 key 才重播；
/// 图标无底层静态图（fallback 为 nil）时不建覆盖层；无天气 key 或图标
/// 隐藏时停掉旧层。映射走 BearyText.weatherLottieKey（卡片原私有副本已删）。
/// 天气覆盖层带 pausesForPowerState：低电量模式或 thermalState serious/critical
/// 时停静态帧、恢复自动续播（播放器内口径，减动效优先）；时间线逐行、卡片、
/// 详情、编辑器天气选择器共用此入口，一并生效，不提示。
enum BearyWeatherLottie {
    @MainActor private static var assets: [String: UIImageAsset] = [:]

    @MainActor static func image(_ key: String, pointSize: CGFloat) -> UIImage? {
        guard BearyText.isValidWeatherKey(key), pointSize > 0 else { return nil }
        let id = "\(key)-\(pointSize)"
        if let asset = assets[id] { return asset.image(with: .current) }
        let asset = UIImageAsset()
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            guard let cg = UIImage(named: "icon_wx_\(key)", in: nil, compatibleWith: traits)?.cgImage else { return nil }
            let image = UIImage(cgImage: cg, scale: CGFloat(cg.width) / pointSize, orientation: .up)
            asset.register(image.withRenderingMode(.alwaysOriginal), with: traits)
        }
        assets[id] = asset
        return asset.image(with: .current)
    }

    /// 播：天气 key 非空且图标可见时建／重播覆盖层；否则停旧层。
    static func play(weatherKey: String?, iconView: UIImageView, overlay: inout BearyEmoteView?) {
        guard let weatherKey = weatherKey, !weatherKey.isEmpty, iconView.isHidden == false else {
            stop(overlay: &overlay)
            return
        }
        let lottieKey = BearyText.weatherLottieKey(for: weatherKey)
        if let existing = overlay, existing.superview === iconView, existing.emoteKey == lottieKey {
            iconView.image = nil
            existing.play()
            return
        }
        stop(overlay: &overlay)
        guard let fallback = iconView.image else { return }
        let view = BearyEmoteView(key: lottieKey, animated: true, fallbackImage: fallback, pausesForPowerState: true)
        view.isUserInteractionEnabled = false
        view.translatesAutoresizingMaskIntoConstraints = false
        iconView.image = nil
        iconView.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: iconView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: iconView.trailingAnchor),
            view.topAnchor.constraint(equalTo: iconView.topAnchor),
            view.bottomAnchor.constraint(equalTo: iconView.bottomAnchor),
        ])
        overlay = view
    }

    /// 停：停播并摘掉覆盖层，底层 wx 静态图即恢复。
    static func stop(overlay: inout BearyEmoteView?) {
        if let view = overlay, let host = view.superview as? UIImageView, host.image == nil {
            host.image = view.fallbackImageOverride
        }
        overlay?.stop()
        overlay?.removeFromSuperview()
        overlay = nil
    }
}


// MARK: - 日记展示用标题

/// 展示用标题（离线保存／广场轮播共用，2026-11-22 Li 定可复用抽取第 9 项）：
/// 标题非空即用标题（不截），否则取正文行，再无即“无标题日记”。
/// 两处调用点原有行为除 fallback 文案外一律保留：
/// 离线 maxLength 24、只取首行；广场 maxLength 30、跳过空行取首个非空行。
/// 截断口落在记号中间时去掉半截记号（main 的新口径，BearyInlineToken.stripTrailingPartial）。
enum BearyEntryTitle {
    static func displayTitle(for entry: Entry, maxLength: Int, skipEmptyLines: Bool) -> String {
        if let title = entry.title?.trimmed, !title.isEmpty {
            return title
        }
        if skipEmptyLines {
            guard let content = entry.content else { return NSLocalizedString("entry.untitled", comment: "") }
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmed
                if !trimmed.isEmpty { return BearyInlineToken.stripTrailingPartial(String(trimmed.prefix(maxLength))) }
            }
        } else if let content = entry.content?.trimmed, !content.isEmpty {
            let firstLine = content.components(separatedBy: .newlines).first ?? content
            let trimmed = firstLine.trimmed
            if !trimmed.isEmpty { return BearyInlineToken.stripTrailingPartial(String(trimmed.prefix(maxLength))) }
        }
        return NSLocalizedString("entry.untitled", comment: "")
    }
}


/// 复制按钮「已复制」闪回：邀请码／诊断日志／主页链接三处共用。
/// 口径：统一闪 1.5 秒后恢复原标题，三处都有 VoiceOver 播报。
enum BearyCopyFlash {
    /// 三处统一的闪回时长。
    static let defaultDuration: TimeInterval = 1.5

    /// 点复制后按钮改「已复制」、播报、到时恢复原标题。
    static func flashCopied(on button: UIButton, originalTitle: String, duration: TimeInterval = defaultDuration, announce: String) {
        button.setTitle(NSLocalizedString("common.copied", comment: ""), for: .normal)
        UIAccessibility.post(notification: .announcement, argument: announce)
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak button] in
            button?.setTitle(originalTitle, for: .normal)
        }
    }
}
