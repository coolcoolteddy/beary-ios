import Foundation

/// 年报加料 v3 纯逻辑（细化占比／趣味句区间／连续段定位）。
/// 只做算术与区间判定，不碰文案与视图；文案 key 由年报页按枚举选。
/// 口径（DETAIL-SPEC／FUN-SPEC，Li 2026-12-17 定）：
/// - 占比整数百分比四舍五入；两分占比第二项用 100 减第一项，和恒为 100。
/// - 趣味句比值用未四舍五入原值判定，区间外返回 nil（隐藏，不硬凑）。
/// - 连续段与 longestStreak 同源（北京时间日计数），平手取最早段。
enum AnnualReportFillLogic {

    /// The review entrance is seasonal, independent of the report's internal year picker.
    struct Entrance: Equatable {
        let year: Int
        let count: Int
    }

    static func seasonalEntrance(now: Date, calendar: Calendar?, isOwn: Bool,
                                 countForYear: (Int) -> Int) -> Entrance? {
        guard isOwn, let calendar else { return nil }
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let currentYear = components.year, let month = components.month else { return nil }
        guard month == 12 || month == 1 else { return nil }
        let year = month == 12 ? currentYear : currentYear - 1
        let count = countForYear(year)
        guard count > 0 else { return nil }
        return Entrance(year: year, count: count)
    }

    /// Dec→Jan retains the same report year. Only the opening and closing
    /// seasonal boundaries need a wake-up; the review timezone owns both.
    static func nextEntranceBoundary(now: Date, calendar: Calendar) -> Date? {
        let components = calendar.dateComponents([.year, .month], from: now)
        guard let year = components.year, let month = components.month else { return nil }
        let next: DateComponents
        if month == 12 {
            next = DateComponents(year: year + 1, month: 2, day: 1)
        } else if month == 1 {
            next = DateComponents(year: year, month: 2, day: 1)
        } else {
            next = DateComponents(year: year, month: 12, day: 1)
        }
        guard let boundary = calendar.date(from: next), boundary > now else { return nil }
        return boundary
    }

    // MARK: - 占比

    /// 整数百分比（四舍五入）；分母非正或分子为负时 nil（整块／整行隐藏）。
    static func percent(part: Int, total: Int) -> Int? {
        guard total > 0, part >= 0 else { return nil }
        // 先乘后除单次运算：113/200 先除再乘会得 56.4999… 误舍为 56。
        return Int((Double(part * 100) / Double(total)).rounded())
    }

    /// 小数据占比：原始占比不足 1% 时 nil（全站统一隐藏，不显示 0%／<1%）。
    static func smallPercent(part: Int, total: Int) -> Int? {
        guard total > 0, part >= 0, Double(part) / Double(total) >= 0.01 else { return nil }
        return percent(part: part, total: total)
    }

    /// 两分占比（上／下半年、工作日／周末）：第二项 = 100 - 第一项，避免 99／101。
    static func splitPercents(first: Int, second: Int) -> (first: Int, second: Int)? {
        guard first >= 0, second >= 0, first + second > 0,
              let firstPercent = percent(part: first, total: first + second) else { return nil }
        return (firstPercent, 100 - firstPercent)
    }

    // MARK: - 趣味句区间

    enum TopMonthFun {
        /// 最高月 ≥ 1.8 倍月均：顶了快两个普通月。
        case nearlyTwoMonths
        /// 1.4–1.8 倍月均：比普通月份勤快不少。
        case busierThanUsual
    }

    /// 最高月篇数 / 月均（total/12）；不足 1.4 倍隐藏。
    static func topMonthFun(bestMonthCount: Int, total: Int) -> TopMonthFun? {
        guard total > 0, bestMonthCount > 0 else { return nil }
        // 单次除法：15/(100/12) 两步算会略小于 1.8 误判档位。
        let ratio = Double(bestMonthCount * 12) / Double(total)
        if ratio >= 1.8 { return .nearlyTwoMonths }
        if ratio >= 1.4 { return .busierThanUsual }
        return nil
    }

    enum HalvesFun {
        /// 下／上 ≥ 1.7：下半年像换了个档位。
        case secondHalfSurge
        /// 下／上 ≤ 0.6：上半年更勤快。
        case firstHalfBusier
        /// 下／上 0.85–1.18：上下半年很稳。
        case steady
    }

    /// 任一半为 0 时 nil（加料块本身也隐藏，见 DETAIL-SPEC）。
    static func halvesFun(firstHalf: Int, secondHalf: Int) -> HalvesFun? {
        guard firstHalf > 0, secondHalf > 0 else { return nil }
        let ratio = Double(secondHalf) / Double(firstHalf)
        if ratio >= 1.7 { return .secondHalfSurge }
        if ratio <= 0.6 { return .firstHalfBusier }
        if ratio >= 0.85, ratio <= 1.18 { return .steady }
        return nil
    }

    enum WeekdayFun {
        /// 最高星期 ≥ 2 倍最低星期：勤快一倍多。
        case moreThanDouble
        /// 1.5–2 倍：明显更勤快。
        case clearlyBusier
    }

    /// 最低星期为 0 时 nil（比值无意义，不硬夸）。
    static func weekdayFun(bestCount: Int, worstCount: Int) -> WeekdayFun? {
        guard worstCount > 0, bestCount > worstCount else { return nil }
        let ratio = Double(bestCount) / Double(worstCount)
        if ratio >= 2 { return .moreThanDouble }
        if ratio >= 1.5 { return .clearlyBusier }
        return nil
    }

    enum StreakFun {
        case oneWeek
        case almostTwoWeeks
        case twoWeeks
        case threeWeeks
        case fourWeeks
        case overMonth
    }

    /// 只在凑整／跨月时说话，其余天数隐藏。
    static func streakFun(streakDays: Int) -> StreakFun? {
        switch streakDays {
        case 7: return .oneWeek
        case 13: return .almostTwoWeeks
        case 14: return .twoWeeks
        case 21: return .threeWeeks
        case 28: return .fourWeeks
        case 30...: return .overMonth
        default: return nil
        }
    }

    enum NightFun {
        case fifth
        case third
        case half
        case most
    }

    /// 晚九点后占比（与细行同源 hourCounts[21...23]）；区间外隐藏。
    static func nightFun(afterNineCount: Int, total: Int) -> NightFun? {
        guard total > 0, afterNineCount > 0 else { return nil }
        let fraction = Double(afterNineCount) / Double(total)
        if fraction >= 0.60 { return .most }
        if fraction >= 0.45, fraction <= 0.55 { return .half }
        if fraction >= 0.28, fraction <= 0.38 { return .third }
        if fraction >= 0.15, fraction <= 0.25 { return .fifth }
        return nil
    }

    // MARK: - 连续段

    struct LongestRun {
        var start: Date
        var end: Date
        /// 段长（天），须与 AnnualReportData.longestStreak 一致。
        var length: Int
        /// 段内篇数（dayCounts 求和）。
        var entries: Int
        /// 段内最忙的一天（平手取最早）与当天篇数。
        var busiestDay: Date
        var busiestCount: Int
    }

    /// 最长连续段定位：dayCounts 的日键须为同一日历的日首（北京时间）。
    /// 平手取最早段；段内最忙日平手取最早。无数据 nil。
    static func longestRun(dayCounts: [Date: Int], calendar: Calendar) -> LongestRun? {
        let days = dayCounts.keys.sorted()
        guard let first = days.first else { return nil }
        var bestStart = first
        var bestEnd = first
        var bestLength = 1
        var runStart = first
        var previous = first
        var runLength = 1
        for day in days.dropFirst() {
            if calendar.date(byAdding: .day, value: 1, to: previous) == day {
                runLength += 1
            } else {
                runStart = day
                runLength = 1
            }
            if runLength > bestLength {
                bestLength = runLength
                bestStart = runStart
                bestEnd = day
            }
            previous = day
        }
        var entries = 0
        var busiestDay = bestStart
        var busiestCount = 0
        var cursor = bestStart
        for _ in 0..<bestLength {
            let count = dayCounts[cursor] ?? 0
            entries += count
            if count > busiestCount {
                busiestCount = count
                busiestDay = cursor
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
            cursor = next
        }
        return LongestRun(start: bestStart, end: bestEnd, length: bestLength,
                          entries: entries, busiestDay: busiestDay, busiestCount: busiestCount)
    }

    // MARK: - 星期出现次数与深夜高峰时

    /// 当年每个星期几出现次数（周一起始 0–6，各 52／53 次）。
    /// firstWeekdayIndex 为 1 月 1 日的星期序号（周一 = 0），由调用方按日历算。
    static func weekdayOccurrences(firstWeekdayIndex: Int, daysInYear: Int) -> [Int] {
        guard (0..<7).contains(firstWeekdayIndex), daysInYear > 0 else {
            return [Int](repeating: 0, count: 7)
        }
        var counts = [Int](repeating: daysInYear / 7, count: 7)
        for offset in 0..<(daysInYear % 7) {
            counts[(firstWeekdayIndex + offset) % 7] += 1
        }
        return counts
    }

    // MARK: - 入口季节

    /// 年度报告入口季节（2026-12-20 Li 定）：12 月 1 日至次年 1 月 31 日
    /// 入口可见，其余月份隐藏不占位。返回入口指向的报告年份：
    /// 12 月为当年（算到今天），次年 1 月为上年（全年）；不在季节内 nil。
    /// 日历由调用方定（入口显隐走查看设备时区，与那年今日同口径）。
    static func seasonYear(now: Date, calendar: Calendar) -> Int? {
        let parts = calendar.dateComponents([.year, .month], from: now)
        guard let year = parts.year, let month = parts.month else { return nil }
        switch month {
        case 12: return year
        case 1: return year - 1
        default: return nil
        }
    }

    /// 夜里最常写的时段：21→22→23→0→1→2→3→4 顺序取最大，平手取较早时段。
    /// hourCounts 须为 24 项；全零或长度不对 nil。
    static func mostFrequentNightHour(hourCounts: [Int]) -> (hour: Int, count: Int)? {
        guard hourCounts.count == 24 else { return nil }
        var best: (hour: Int, count: Int)?
        for hour in [21, 22, 23, 0, 1, 2, 3, 4] where hourCounts[hour] > (best?.count ?? 0) {
            best = (hour, hourCounts[hour])
        }
        return best
    }
}

/// 年度回顾把数字和单位分开排版；选择对应本地化单位而不是从显示文字反推数量。
/// 现有中英目录均保留原复数/中文，单数目录仅补英文语法。
enum AnnualReportCountCopy {
    enum Key: String, CaseIterable {
        case days = "year_review.fancy.unit_days"
        case entries = "year_review.fancy.unit_entries"
        case fancyChars = "year_review.fancy.unit_chars"
        case fancyPhotos = "year_review.fancy.unit_photos"
        case chars = "annual_report.unit_chars"
        case pages = "annual_report.unit_pages"
        case photos = "annual_report.unit_photos"
        case mostDayPast = "annual_report.trivia_most_day_past"
        case exclaimPast = "annual_report.trivia_exclaim_past"
        case nightPast = "annual_report.night_note_past"
        case nightCurrent = "annual_report.night_note"
        case fancyNightPast = "year_review.fancy.late_night_caption_past"
        case fancyNightCurrent = "year_review.fancy.late_night_caption"

        case fancyCover = "year_review.fancy.cover_subtitle"
        case fancyMostDay = "year_review.fancy.rhythm_most_day"
        case fancyShortest = "year_review.fancy.chars_avg_label"
        case fancyLongest = "year_review.fancy.chars_longest"
        case fancyWordDocs = "year_review.fancy.word_doc_count"
        case lineChart = "annual_report.chart_line_label"
        case lineChartTied = "annual_report.chart_line_label_tied"
        case barChart = "annual_report.chart_bar_label"
        case barChartTied = "annual_report.chart_bar_label_tied"
        case hourChart = "annual_report.chart_hours_label"
        case hourChartTied = "annual_report.chart_hours_label_tied"
        case daysSuffix = "annual_report.days_note_suffix"
        case daysSuffixTied = "annual_report.days_note_suffix_tied"
        case barsSuffix = "annual_report.bars_note_suffix"
        case barsSuffixTied = "annual_report.bars_note_suffix_tied"
        case hoursMid = "annual_report.hours_note_mid"
        case hoursSuffix = "annual_report.hours_note_suffix"
        case hoursTied = "annual_report.hours_tied_note"
        case wordsLongest = "annual_report.words_note2"
        case wordsPerDay = "annual_report.small_words_per_day"
        case streakBusy = "annual_report.fill_streak_busiest"
        case nightMain = "annual_report.fill_night_main"
        case nightSub = "annual_report.fill_night_sub"
        case nightPeak = "annual_report.fill_night_peak"
        case monthlyTiedOnly = "annual_report.monthly_note_tied_only"
        case weekdayWork = "annual_report.fill_workdays_detail"
        case weekdayWeekend = "annual_report.fill_weekend_detail"
        case weekdayBest = "annual_report.fill_weekday_best"
        case weekdayBestTied = "annual_report.fill_weekday_best_tied"
        case moodMore = "annual_report.moods_note1_more"
        case moodSingle = "annual_report.moods_note1_single"
        case moodSecond = "annual_report.moods_note2"

        func localizationKey(count: Int) -> String {
            count == 1 ? rawValue + ".one" : rawValue
        }
    }

    /// 两个独立计数不互相借用复数规则；模板参数位置不变。
    enum PairKey: String, CaseIterable {
        case bookMath = "annual_report.book_math"
        case topMonth = "annual_report.fill_top_month_detail"
        case firstHalf = "annual_report.fill_first_half_detail"
        case secondHalf = "annual_report.fill_second_half_detail"
        case firstLast = "annual_report.small_first_last_interval"

        func localizationKey(first: Int, second: Int) -> String {
            switch (first == 1, second == 1) {
            case (true, true): return rawValue + ".one_both"
            case (true, false): return rawValue + ".one_first"
            case (false, true): return rawValue + ".one_second"
            case (false, false): return rawValue
            }
        }
    }

    static func text(_ key: PairKey, first: Int, second: Int) -> String {
        NSLocalizedString(key.localizationKey(first: first, second: second), comment: "")
    }

    static func text(_ key: Key, count: Int) -> String {
        NSLocalizedString(key.localizationKey(count: count), comment: "")
    }
}
