import Foundation

// MARK: - 北京日界（与服务端 (created_at + 8h) 日界同一口径）
//
// 第四轮审计 17：纯日期工具从 BearyTimelineViewController.swift 原样移出，
// 行为一字未动——只为让 BearyEntrySyncStore 不带整页时间线控制器进测试 target。

enum BearyBeijingDay {
    static var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? TimeZone.current
        cal.firstWeekday = 2
        return cal
    }

    /// 日记时区（2026-11-21 v20 §二）：写下时的设备时区 IANA 标识
    /// （如 Asia/Shanghai、America/New_York）。
    /// nil = 存量旧行（写时未记），回落 Asia/Shanghai，保持现有显示不变；
    /// 非法标识也回落 Asia/Shanghai。
    /// 存 IANA 名不存 offset：标识本身带夏令时规则，展示与分组由标识算出；
    /// 服务端按篇过滤/聚合在 JS 层用 Intl.DateTimeFormat 算（D1/SQLite 不认 IANA 名）。
    static func timeZone(tzName: String?) -> TimeZone {
        TimeZone(identifier: tzName ?? "Asia/Shanghai") ?? TimeZone(identifier: "Asia/Shanghai") ?? .current
    }

    /// 按时区名取公历（周一起始，与 calendar 同口径）。
    static func calendar(tzName: String?) -> Calendar {
        calendar(timeZone: timeZone(tzName: tzName))
    }

    /// 按时区取公历（周一起始）：此前编辑器计日／日期文案／MCP
    /// 连续天数等处各写一遍 gregorian+timeZone+firstWeekday，
    /// 收一处。firstWeekday 只影响周列对齐，取年月日／日界／
    /// 加减天数处与原默认首日口径结果相同。
    static func calendar(timeZone: TimeZone) -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        cal.firstWeekday = 2
        return cal
    }

    /// 查看设备时区的公历（周条“今天”格、那年今日的“今天”走查看语境）。
    static var deviceCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        cal.firstWeekday = 2
        return cal
    }

    enum LunarNewYearHoliday: Equatable {
        case eve, firstDay
    }

    enum AdditionalFestival: Equatable {
        case qingming, dongzhi, valentine, duanwu, chongyang
    }

    // Hong Kong Observatory civil-day conversion tables (2024–2040):
    // https://www.hko.gov.hk/en/gts/time/conversion.htm
    // shortcut: the finite verified range; extend from published tables before
    // 2041. Outside this range no solar-term day is guessed.
    private static let solarTermDays: [Int: (qingming: Int, dongzhi: Int)] = [
        2024: (4, 21), 2025: (4, 21), 2026: (5, 22), 2027: (5, 22),
        2028: (4, 21), 2029: (4, 21), 2030: (5, 22), 2031: (5, 22),
        2032: (4, 21), 2033: (4, 21), 2034: (5, 22), 2035: (5, 22),
        2036: (4, 21), 2037: (4, 21), 2038: (5, 22), 2039: (5, 22),
        2040: (4, 21)
    ]

    static func additionalSolarFestivalDay(year: Int, festival: AdditionalFestival) -> (month: Int, day: Int)? {
        guard let terms = solarTermDays[year] else { return nil }
        switch festival {
        case .qingming: return (4, terms.qingming)
        case .dongzhi: return (12, terms.dongzhi)
        default: return nil
        }
    }

    /// Like lunarNewYearHoliday, compare nominal civil dates in the caller's
    /// time zone. The published solar term day is not a fixed Gregorian guess.
    static func additionalFestivalHolidays(on date: Date, timeZone: TimeZone,
                                            lunarComponents: DateComponents? = nil) -> [AdditionalFestival] {
        var result: [AdditionalFestival] = []
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = timeZone
        let lunar = lunarComponents ?? chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        if lunar.isLeapMonth != true {
            if lunar.month == 5, lunar.day == 5 { result.append(.duanwu) }
            if lunar.month == 9, lunar.day == 9 { result.append(.chongyang) }
        }
        let dateParts = calendar(timeZone: timeZone).dateComponents([.year, .month, .day], from: date)
        if dateParts.month == 2, dateParts.day == 14 { result.append(.valentine) }
        if let year = dateParts.year {
            for festival in [AdditionalFestival.qingming, .dongzhi] {
                if let term = additionalSolarFestivalDay(year: year, festival: festival),
                   dateParts.month == term.month, dateParts.day == term.day {
                    result.append(festival)
                }
            }
        }
        return result
    }

    /// The official civil date boundary is shared by the picker, festival
    /// fall, calendar and annual report. The HKO 2027 conversion table lists
    /// February 5 as lunar December 29 and February 6 as first day; the new
    /// moon is at 23:56 local, close enough to midnight for calendar engines
    /// to disagree by one day. Correct this documented boundary only.
    /// https://www.hko.gov.hk/en/gts/time/calendar/pdf/files/2027e.pdf
    static func lunarNewYearHoliday(on date: Date, timeZone: TimeZone,
                                    lunarComponents: DateComponents? = nil) -> LunarNewYearHoliday? {
        let civil = calendar(timeZone: timeZone)
        let parts = civil.dateComponents([.year, .month, .day], from: date)
        if parts.year == 2027 {
            guard parts.month == 2 else { return nil }
            switch parts.day {
            case 5: return .eve
            case 6: return .firstDay
            default: return nil
            }
        }
        var lunar = Calendar(identifier: .chinese)
        lunar.timeZone = timeZone
        let today = lunarComponents ?? lunar.dateComponents([.month, .day, .isLeapMonth], from: date)
        if today.month == 1, today.day == 1, today.isLeapMonth != true { return .firstDay }
        // Lunar December can have 29 or 30 days. The next civil day, not
        // another 24 elapsed hours or a hard-coded day 30, proves the eve.
        guard today.month == 12, let day = today.day, day >= 29,
              let next = civil.date(byAdding: .day, value: 1, to: civil.startOfDay(for: date)) else { return nil }
        let tomorrow = lunar.dateComponents([.month, .day, .isLeapMonth], from: next)
        return tomorrow.month == 1 && tomorrow.day == 1 && tomorrow.isLeapMonth != true ? .eve : nil
    }

    /// Actual first day in the requested civil calendar year. The annual
    /// report uses this same rule and retains the existing seven-day window.
    static func lunarNewYearDate(year: Int, timeZone: TimeZone) -> Date? {
        let civil = calendar(timeZone: timeZone)
        guard var date = civil.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
        for _ in 0..<366 {
            if lunarNewYearHoliday(on: date, timeZone: timeZone) == .firstDay { return date }
            guard let next = civil.date(byAdding: .day, value: 1, to: date) else { return nil }
            date = next
            if civil.component(.year, from: date) != year { break }
        }
        return nil
    }

    /// 毫秒时间戳 → 指定时区的年月日。
    static func components(ofMs ms: Int, tzName: String?) -> (year: Int, month: Int, day: Int)? {
        let date = Date(millisecondsSince1970: ms)
        let comps = calendar(tzName: tzName).dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return nil }
        return (year, month, day)
    }

    /// 毫秒时间戳 → 指定时区的日 key（yyyy-MM-dd）。
    static func dayKey(ofMs ms: Int, tzName: String?) -> String? {
        guard let c = components(ofMs: ms, tzName: tzName) else { return nil }
        return dayKey(year: c.year, month: c.month, day: c.day)
    }

    /// 指定时区的今天（开发者模式假日优先，与 todayComponents 同口径）。
    static func todayComponents(timeZone: TimeZone) -> (year: Int, month: Int, day: Int)? {
        if let fake = BearyDevPreviewState.fakeDay { return fake }
        let comps = calendar(timeZone: timeZone).dateComponents([.year, .month, .day], from: Date())
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return nil }
        return (year, month, day)
    }

    static func pad2(_ value: Int) -> String {
        return value < 10 ? "0\(value)" : "\(value)"
    }

    static func monthKey(year: Int, month: Int) -> String {
        return "\(year)-\(pad2(month))"
    }

    static func dayKey(year: Int, month: Int, day: Int) -> String {
        return "\(year)-\(pad2(month))-\(pad2(day))"
    }

    /// 日 key（yyyy-MM-dd）拆年月日唯一入口：此前时间线日历／
    /// 日面板／编辑器改日／通知排程等 14 处各写一遍
    /// split("-")＋count==3＋Int 转换。语义与原样板逐字一致：
    /// 三段且每段可转 Int 才回值（不验月日范围、不验位数，
    /// 调用方原有范围校验保留）；只取年月或只取日的三处
    /// （热力图首月／月历目标月／锚点日）不走这里——它们不要求
    /// 其余段可转 Int，口径不同。
    static func parseDayKey(_ key: String) -> (year: Int, month: Int, day: Int)? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }
        return (year, month, day)
    }

    /// 归档文件名是否为日 key（yyyy-MM-dd.json 去后缀后）：
    /// 严格 4-2-2 位纯数字，与 parseDayKey 的宽口径不同——
    /// 扫归档目录认日文件此前两处各写一遍同一校验。
    static func isDayKey(_ key: String) -> Bool {
        let parts = key.split(separator: "-")
        return parts.count == 3
            && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
            && parts.allSatisfy { $0.allSatisfy(\.isNumber) }
    }

    /// 毫秒时间戳 → 北京年月日。
    static func components(ofMs ms: Int) -> (year: Int, month: Int, day: Int)? {
        let date = Date(millisecondsSince1970: ms)
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = comps.year, let month = comps.month, let day = comps.day else { return nil }
        return (year, month, day)
    }

    static func dayKey(ofMs ms: Int) -> String? {
        guard let c = components(ofMs: ms) else { return nil }
        return dayKey(year: c.year, month: c.month, day: c.day)
    }

    static func date(year: Int, month: Int, day: Int) -> Date? {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        return calendar.date(from: comps)
    }

    static func todayComponents() -> (year: Int, month: Int, day: Int)? {
        // 开发者模式时间旅行（仅内存）：假日优先；写路径一律不用本函数取真日期。
        if let fake = BearyDevPreviewState.fakeDay { return fake }
        return components(ofMs: Date.nowMs)
    }

    /// 北京日序号（自 epoch 起的天数），用于“未来日”比较与周一计算。
    static func dayNumber(year: Int, month: Int, day: Int) -> Int? {
        guard let date = date(year: year, month: month, day: day) else { return nil }
        return Int(floor((date.timeIntervalSince1970 + 8 * 3600) / 86400))
    }

    /// 北京日序号（自 epoch 起的天数），毫秒时间戳版——与 dayNumber(year:month:day:) 同一口径，
    /// 纯算术，不建 Date/Calendar。热力图窗口过滤共用此 helper，不再手写公式。
    static func dayNumber(ofMs ms: Int) -> Int {
        return Int(floor((TimeInterval(ms) / 1000.0 + 8 * 3600) / 86400))
    }

    static func todayNumber() -> Int? {
        guard let c = todayComponents() else { return nil }
        return dayNumber(year: c.year, month: c.month, day: c.day)
    }

    static func mondayOf(year: Int, month: Int, day: Int) -> (year: Int, month: Int, day: Int)? {
        guard let date = date(year: year, month: month, day: day) else { return nil }
        let weekday = calendar.component(.weekday, from: date)
        let offset = (weekday + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -offset, to: date) else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day], from: monday)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return (y, m, d)
    }

    /// 所在周的周首日：firstWeekday 为 Calendar weekday 编号（1=周日…7=周六），
    /// 与 mondayOf 同口径、只换锚点；firstWeekday=2 时与 mondayOf 等价。
    static func weekStartOf(year: Int, month: Int, day: Int, firstWeekday: Int) -> (year: Int, month: Int, day: Int)? {
        guard let date = date(year: year, month: month, day: day) else { return nil }
        let weekday = calendar.component(.weekday, from: date)
        let offset = (weekday - firstWeekday + 7) % 7
        guard let start = calendar.date(byAdding: .day, value: -offset, to: date) else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day], from: start)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return (y, m, d)
    }

    /// Fresh formatters share the native date locale/Chinese-format rule.
    /// The caller owns the formatter (background snapshots must not use the
    /// main-thread display cache).
    static func localizedFormatter(locale: Locale, template: String, zhFormat: String,
                                   timeZone: TimeZone? = nil) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = locale
        if let timeZone { formatter.timeZone = timeZone }
        if locale.languageCode == "zh" {
            formatter.dateFormat = zhFormat
        } else {
            formatter.setLocalizedDateFormatFromTemplate(template)
        }
        return formatter
    }

    /// Convert a date to the same calendar day key used by diary grouping.
    static func dayKey(for date: Date, calendar: Calendar) -> String? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return dayKey(year: year, month: month, day: day)
    }

    /// Seven viewing-calendar dates, with a locale-defined first weekday.
    /// Calendar day addition (not fixed seconds) handles DST and year rollover.
    static func weekDayKeys(containing date: Date, calendar: Calendar, firstWeekday: Int) -> Set<String> {
        let today = calendar.startOfDay(for: date)
        let first = (1...7).contains(firstWeekday) ? firstWeekday : 2
        let offset = (calendar.component(.weekday, from: today) - first + 7) % 7
        guard let start = calendar.date(byAdding: .day, value: -offset, to: today) else { return [] }
        let days = (0..<7).compactMap { day in
            calendar.date(byAdding: .day, value: day, to: start)
                .flatMap { dayKey(for: $0, calendar: calendar) }
        }
        guard days.count == 7 else { return [] }
        return Set(days)
    }

    /// 每周首日按 locale 取（#2092 日期本地化同口径）：时区仍是北京
    /// （GMT+8），只换每周首日；周一起始的 mondayOf 不动。
    /// 异常值回落周一（2）。
    static var localeFirstWeekday: Int {
        let fw = Calendar.current.firstWeekday
        return (1...7).contains(fw) ? fw : 2
    }

    /// 按 locale 首日算的本周首日（北京日界）：与 mondayOf 同形，
    /// 只是首日取 localeFirstWeekday 而非固定周一。
    static func weekStartOf(year: Int, month: Int, day: Int) -> (year: Int, month: Int, day: Int)? {
        guard let date = date(year: year, month: month, day: day) else { return nil }
        var cal = calendar
        cal.firstWeekday = localeFirstWeekday
        let weekday = cal.component(.weekday, from: date)
        let back = (weekday - cal.firstWeekday + 7) % 7
        guard let start = cal.date(byAdding: .day, value: -back, to: date) else { return nil }
        let comps = cal.dateComponents([.year, .month, .day], from: start)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return (y, m, d)
    }

    static func shifted(year: Int, month: Int, day: Int, byDays delta: Int) -> (year: Int, month: Int, day: Int)? {
        guard let date = date(year: year, month: month, day: day) else { return nil }
        guard let moved = calendar.date(byAdding: .day, value: delta, to: date) else { return nil }
        let comps = calendar.dateComponents([.year, .month, .day], from: moved)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        return (y, m, d)
    }

    static func shiftedMonth(year: Int, month: Int, byMonths delta: Int) -> (year: Int, month: Int)? {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = 1
        guard let date = calendar.date(from: comps) else { return nil }
        guard let moved = calendar.date(byAdding: .month, value: delta, to: date) else { return nil }
        let out = calendar.dateComponents([.year, .month], from: moved)
        guard let y = out.year, let m = out.month else { return nil }
        return (y, m)
    }

    static func daysInMonth(year: Int, month: Int) -> Int? {
        guard let date = date(year: year, month: month, day: 1) else { return nil }
        guard let range = calendar.range(of: .day, in: .month, for: date) else { return nil }
        return range.count
    }
}

// MARK: - 毫秒时间戳 → Date（全站统一入口）
//
// 各处手写的毫秒除以 1000 再转 Date（`/ 1000` 与 `/ 1000.0` 混用）
// 全部收敛到这里，算式语义一字未动。
// 放本文件：App target 与 BearyCoreTests target 都编它（BearyNativeCommon.swift
// 只进 App target，测试 target 编 BearyBeijingDay 等双 target 文件
// 时看不到放那里的定义）。
extension Date {
    /// 毫秒时间戳（整型）→ Date。
    init<T: BinaryInteger>(millisecondsSince1970 ms: T) {
        self.init(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
    }

    /// 毫秒时间戳（Double 型，如 SessionManager 的 tokenExpiresAtMs）→ Date。
    init(millisecondsSince1970 ms: Double) {
        self.init(timeIntervalSince1970: ms / 1000.0)
    }
}

// MARK: - 当前时刻毫秒（共享入口）

extension Date {
    /// 当前时刻毫秒（真实时间；开发者模式假时间不走这里）。
    static var nowMs: Int { Int(Date().timeIntervalSince1970 * 1000) }
}
