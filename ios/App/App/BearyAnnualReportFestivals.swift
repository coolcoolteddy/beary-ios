import UIKit

extension AnnualReportData {
    // MARK: - 节日窗口（~/workspace/teddy_site/FESTIVALS.md；App 内无现成节日日期逻辑，按此规则现算）

    /// 节日定义：窗口以日历日序号（公历年月日的序数，与时区无关）
    /// 闭区间表示。写作日按回顾时区的年月日取同一序号比对：回顾
    /// 时区东于北京时，本地午夜换算北京时间日序号会早一天，公历
    /// 节日同移抵消、农历固定 +8 不移，农历节日就错一天（专家 r3
    /// 第 11 位）；统一走年月日序数后三边同口径。
    private struct FestivalDef {
        let id: String
        let emoteKey: String
        /// 窗口起止（日历日序号，闭区间）。
        let window: ClosedRange<Int>
    }

    private static func dayOrdinal(year: Int, month: Int, day: Int) -> Int? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let date = utc.date(from: DateComponents(year: year, month: month, day: day)) else { return nil }
        return utc.ordinality(of: .day, in: .era, for: date)
    }

    /// 农历某日 → 日历日序号。农历历法的 year 分量是干支纪年（1–60 循环），
    /// 把公历年直接塞进去换算不出目标日期；改为在目标公历年内逐日扫描农历月日
    /// （正月／五月／七月／八月／九月的节日均落在同公历年内，闰月不算）。
    private static func lunarDayNumber(year: Int, month: Int, day: Int) -> Int? {
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        guard var date = gregorian.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
        for _ in 0..<366 {
            let comps = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
            if comps.month == month, comps.day == day, comps.isLeapMonth != true {
                let parts = gregorian.dateComponents([.year, .month, .day], from: date)
                guard let y = parts.year, let m = parts.month, let d = parts.day else { return nil }
                return dayOrdinal(year: y, month: m, day: d)
            }
            guard let next = gregorian.date(byAdding: .day, value: 1, to: date) else { return nil }
            date = next
            if gregorian.component(.year, from: date) != year { break }
        }
        return nil
    }

    /// 复活节（Computus，Anonymous Gregorian 算法）→ 日历日序号。
    private static func easterDayNumber(year: Int) -> Int? {
        let a = year % 19
        let b = year / 100
        let c = year % 100
        let d = b / 4
        let e = b % 4
        let f = (b + 8) / 25
        let g = (b - f + 1) / 3
        let h = (19 * a + b - d - g + 15) % 30
        let i = c / 4
        let k = c % 4
        let l = (32 + 2 * e + 2 * i - h - k) % 7
        let m = (a + 11 * h + 22 * l) / 451
        let month = (h + l - 7 * m + 114) / 31
        let day = ((h + l - 7 * m + 114) % 31) + 1
        return dayOrdinal(year: year, month: month, day: day)
    }

    /// 某月第 n 个周几 → 日历日序号（weekday: 1 周日 … 7 周六）。
    /// 周几由年月日唯一决定，走 UTC 公历算，不受回顾时区影响。
    private static func nthWeekdayNumber(year: Int, month: Int, weekday: Int, ordinal: Int) -> Int? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let first = utc.date(from: DateComponents(year: year, month: month, day: 1)) else { return nil }
        let firstWeekday = utc.component(.weekday, from: first)
        let day = 1 + (weekday - firstWeekday + 7) % 7 + (ordinal - 1) * 7
        guard let range = utc.range(of: .day, in: .month, for: first), day <= range.count else { return nil }
        return dayOrdinal(year: year, month: month, day: day)
    }

    private static func festivalDefs(year: Int) -> [FestivalDef] {
        // 表情 key：与时间线月历节日角标同款（Li 2026-12-20 定最明显的一个：
        // 元宵兔灯／复活节彩蛋／七夕银河／中秋月饼已换款，格内与节日行同步）；
        // 节日库里有专属组的用该组代表款；没有专属组的节日
        // （国庆／愚人节／母亲节／父亲节／感恩节）取意思
        // 最贴的现成款，见 PR 说明，Li 可纠。
        var defs: [FestivalDef] = []
        func add(_ id: String, _ emoteKey: String, _ window: ClosedRange<Int>?) {
            guard let window = window else { return }
            defs.append(FestivalDef(id: id, emoteKey: emoteKey, window: window))
        }
        func single(_ n: Int?) -> ClosedRange<Int>? {
            guard let n = n else { return nil }
            return n...n
        }
        func solar(_ festival: BearyBeijingDay.AdditionalFestival) -> ClosedRange<Int>? {
            guard let day = BearyBeijingDay.additionalSolarFestivalDay(year: year, festival: festival) else { return nil }
            return single(dayOrdinal(year: year, month: day.month, day: day.day))
        }
        add("newyear", "clockstrikesmidnight", single(dayOrdinal(year: year, month: 1, day: 1)))
        let festivalZone = BearyBeijingDay.calendar.timeZone
        if let first = BearyBeijingDay.lunarNewYearDate(year: year, timeZone: festivalZone) {
            let parts = BearyBeijingDay.calendar(timeZone: festivalZone).dateComponents([.month, .day], from: first)
            if let month = parts.month, let day = parts.day,
               let start = dayOrdinal(year: year, month: month, day: day) {
                add("eve", "evecouplet", single(start - 1))
                add("spring", "lantern", start...(start + 6))
            }
        }
        add("lantern", "rabbitpaperlantern", single(lunarDayNumber(year: year, month: 1, day: 15)))
        add("valentine", "valentineheartarrow", single(dayOrdinal(year: year, month: 2, day: 14)))
        if let easter = easterDayNumber(year: year) {
            add("easter", "paintedeasteregg", (easter - 1)...(easter + 1))
        }
        add("aprilfools", "bearjackinbox", single(dayOrdinal(year: year, month: 4, day: 1)))
        add("qingming", "qingmingrainumbrella", solar(.qingming))
        if let start = lunarDayNumber(year: year, month: 5, day: 4) {
            add("duanwu", "duanwudragonboat", start...(start + 2))
        }
        add("mothersday", "marigoldbloom", single(nthWeekdayNumber(year: year, month: 5, weekday: 1, ordinal: 2)))
        add("qixi", "milkywaytwoshores", single(lunarDayNumber(year: year, month: 7, day: 7)))
        add("fathersday", "teapour", single(nthWeekdayNumber(year: year, month: 6, weekday: 1, ordinal: 3)))
        if let start = lunarDayNumber(year: year, month: 8, day: 14) {
            add("midautumn", "splitmooncake", start...(start + 2))
        }
        add("chongyang", "chongyangmountainview", single(lunarDayNumber(year: year, month: 9, day: 9)))
        if let start = dayOrdinal(year: year, month: 10, day: 1) {
            add("guoqing", "newyearfirework", start...(start + 6))
        }
        if let start = dayOrdinal(year: year, month: 10, day: 28) {
            add("halloween", "pumpkin", start...(start + 3))
        }
        add("thanksgiving", "persimmononbranch", single(nthWeekdayNumber(year: year, month: 11, weekday: 5, ordinal: 4)))
        add("dongzhi", "dongzhidumplingsvinegar", solar(.dongzhi))
        if let start = dayOrdinal(year: year, month: 12, day: 20) {
            add("christmas", "christmastree", start...(start + 6))
        }
        return defs
    }

    /// 节日名 key：已有的年报文案保持原键，新增节气复用选择器文案。
    private static func festivalNameKey(for id: String) -> String {
        switch id {
        case "newyear", "eve", "spring", "lantern", "easter", "qixi", "midautumn", "halloween", "christmas", "qingming", "dongzhi":
            return "emote_picker.festival.\(id)"
        default:
            return "annual_report.festival.\(id)"
        }
    }

    static func writtenFestivals(writtenDays: Set<Date>, year: Int, calendar: Calendar) -> [AnnualReportFestival] {
        // 写作日是回顾时区的日界 Date：按回顾时区取年月日再转序数，
        // 与节日窗口同口径（不经北京时间换算，东于北京不错一天）。
        let writtenNumbers = Set(writtenDays.compactMap { day -> Int? in
            let parts = calendar.dateComponents([.year, .month, .day], from: day)
            guard let y = parts.year, let m = parts.month, let d = parts.day else { return nil }
            return dayOrdinal(year: y, month: m, day: d)
        })
        guard !writtenNumbers.isEmpty else { return [] }
        return festivalDefs(year: year)
            .filter { def in writtenNumbers.contains { def.window.contains($0) } }
            .sorted { $0.window.lowerBound < $1.window.lowerBound }
            .map { AnnualReportFestival(id: $0.id, nameKey: festivalNameKey(for: $0.id), emoteKey: $0.emoteKey) }
    }
}
