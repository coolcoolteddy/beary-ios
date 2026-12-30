import CoreGraphics
import Foundation

/// 回顾热力图纯建模：月份窗、逐日格、范围内篇数与最长连写。
/// 只依赖 Foundation／BearyBeijingDay，编进 App 与 BearyCoreTests。
/// 绘制仍在 BearyHeatmapView；这里产出与旧主线程逐月逐日循环相同的结果。

struct BearyHeatmapMonth: Equatable {
    var year: Int
    var month: Int
}

struct BearyHeatmapDayCell: Equatable {
    var count: Int
    var future: Bool
    var emote: String?
}

struct BearyHeatmapPreparedModel: Equatable {
    var dayCounts: [String: Int]
    var dayEmoteKeys: [String: String]
    var allMonths: [BearyHeatmapMonth]
    var todayYear: Int
    var todayMonth: Int
    var todayDay: Int
    /// 本月档范围内篇数（未来日不计）。
    var monthRangeTotal: Int
    /// 全年档（近 12 个月窗）范围内篇数（未来日不计）。
    var yearRangeTotal: Int
    /// 全历史最长连写，与旧 longestStreak 同一口径。
    var longestStreak: Int
    /// 本月档逐日格，下标对应月份再对应日-1。
    var monthGrid: [[BearyHeatmapDayCell]]
    /// 全年档逐日格。
    var yearGrid: [[BearyHeatmapDayCell]]

    /// Only the currently displayed, nonfuture writing cells can respond.
    func hasTraceableMood(inYear: Bool) -> Bool {
        (inYear ? yearGrid : monthGrid).contains { month in
            month.contains { $0.count > 0 && !$0.future && $0.emote != nil }
        }
    }
}

/// A per-view work ticket, not a presentation or privacy authority.
/// The worker only reads this lock-protected scalar. Superseded jobs skip
/// computation before entering the shared serial queue's expensive stages.
final class BearyHeatmapWorkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Int?

    func replace(with generation: Int) {
        lock.withLock { latest = generation }
    }

    func cancel() {
        lock.withLock { latest = nil }
    }

    func isLatest(_ generation: Int) -> Bool {
        lock.withLock { latest == generation }
    }
}

enum BearyHeatmapGridModel {
    static let maxMonths = 12

    /// 首篇月 → 当前月逐月列出，超 12 个月截近 12 个月；无篇返回空。
    /// 与 BearyHeatmapView.displayMonths 原循环逐字同口径。
    static func displayMonths(dayCounts: [String: Int], todayYear: Int, todayMonth: Int) -> [BearyHeatmapMonth] {
        var first: BearyHeatmapMonth?
        for (key, count) in dayCounts where count > 0 {
            let parts = key.split(separator: "-")
            guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
                  (1...12).contains(month) else { continue }
            let ref = BearyHeatmapMonth(year: year, month: month)
            if let current = first {
                if (ref.year, ref.month) < (current.year, current.month) { first = ref }
            } else {
                first = ref
            }
        }
        guard var start = first else { return [] }
        let today = BearyHeatmapMonth(year: todayYear, month: todayMonth)
        if (start.year, start.month) > (today.year, today.month) { start = today }
        var list: [BearyHeatmapMonth] = []
        var cursor = start
        while (cursor.year, cursor.month) <= (today.year, today.month) {
            list.append(cursor)
            cursor = cursor.month == 12
                ? BearyHeatmapMonth(year: cursor.year + 1, month: 1)
                : BearyHeatmapMonth(year: cursor.year, month: cursor.month + 1)
        }
        return Array(list.suffix(maxMonths))
    }

    static func daysInMonth(_ ref: BearyHeatmapMonth) -> Int {
        switch ref.month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = (ref.year % 4 == 0 && ref.year % 100 != 0) || ref.year % 400 == 0
            return leap ? 29 : 28
        }
    }

    static func isFuture(_ ref: BearyHeatmapMonth, day: Int, todayYear: Int, todayMonth: Int, todayDay: Int) -> Bool {
        (ref.year, ref.month) > (todayYear, todayMonth)
            || (ref.year == todayYear && ref.month == todayMonth && day > todayDay)
    }

    static func grid(months: [BearyHeatmapMonth], dayCounts: [String: Int], dayEmoteKeys: [String: String],
                     todayYear: Int, todayMonth: Int, todayDay: Int) -> [[BearyHeatmapDayCell]] {
        months.map { ref in
            (1...daysInMonth(ref)).map { day in
                let key = BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)
                return BearyHeatmapDayCell(
                    count: dayCounts[key] ?? 0,
                    future: isFuture(ref, day: day, todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay),
                    emote: dayEmoteKeys[key])
            }
        }
    }

    static func rangeTotal(months: [BearyHeatmapMonth], dayCounts: [String: Int],
                           todayYear: Int, todayMonth: Int, todayDay: Int) -> Int {
        var total = 0
        for ref in months {
            for day in 1...daysInMonth(ref) where !isFuture(ref, day: day, todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay) {
                total += dayCounts[BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)] ?? 0
            }
        }
        return total
    }

    /// 与旧 BearyHeatmapView.longestStreak 同一循环：键排序、未来日不计、跨月不断。
    static func longestStreak(dayCounts: [String: Int], todayYear: Int, todayMonth: Int, todayDay: Int) -> Int {
        let todayKey = BearyBeijingDay.dayKey(year: todayYear, month: todayMonth, day: todayDay)
        var best = 0
        var run = 0
        var previous: Int?
        for key in dayCounts.keys.sorted() where key <= todayKey && (dayCounts[key] ?? 0) > 0 {
            guard let (y, m, d) = BearyBeijingDay.parseDayKey(key),
                  let number = BearyBeijingDay.dayNumber(year: y, month: m, day: d) else { continue }
            run = (previous == number - 1) ? run + 1 : 1
            best = max(best, run)
            previous = number
        }
        return best
    }

    static func prepare(dayCounts: [String: Int], dayEmoteKeys: [String: String],
                        todayYear: Int, todayMonth: Int, todayDay: Int) -> BearyHeatmapPreparedModel {
        let allMonths = displayMonths(dayCounts: dayCounts, todayYear: todayYear, todayMonth: todayMonth)
        let monthMonths: [BearyHeatmapMonth]
        if allMonths.isEmpty {
            monthMonths = []
        } else {
            monthMonths = [BearyHeatmapMonth(year: todayYear, month: todayMonth)]
        }
        return BearyHeatmapPreparedModel(
            dayCounts: dayCounts,
            dayEmoteKeys: dayEmoteKeys,
            allMonths: allMonths,
            todayYear: todayYear,
            todayMonth: todayMonth,
            todayDay: todayDay,
            monthRangeTotal: rangeTotal(months: monthMonths, dayCounts: dayCounts,
                                        todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay),
            yearRangeTotal: rangeTotal(months: allMonths, dayCounts: dayCounts,
                                       todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay),
            longestStreak: longestStreak(dayCounts: dayCounts, todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay),
            monthGrid: grid(months: monthMonths, dayCounts: dayCounts, dayEmoteKeys: dayEmoteKeys,
                            todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay),
            yearGrid: grid(months: allMonths, dayCounts: dayCounts, dayEmoteKeys: dayEmoteKeys,
                           todayYear: todayYear, todayMonth: todayMonth, todayDay: todayDay))
    }

    /// 后台建模回主线程时：只有仍是当前这次 configure 的结果才允许覆盖画面。
    static func accepts(resultGeneration: Int, currentGeneration: Int) -> Bool {
        resultGeneration == currentGeneration
    }
}

/// 热力图位图缓存键：尺寸、缩放、外观、字号、语言、范围、今日、逐日数据与表情都进键。
/// 入场连线未画满时不缓存，避免把半截描线冻进位图。
struct BearyHeatmapBitmapCacheKey: Equatable {
    var width: CGFloat
    var height: CGFloat
    var scale: CGFloat
    var userInterfaceStyle: Int
    var accessibilityContrast: Int
    var contentSizeCategory: String
    var localeIdentifier: String
    var scopeIsMonth: Bool
    var isFullscreen: Bool
    var isPaperEmbedded: Bool
    var singleMonthRows: Int
    var todayYear: Int
    var todayMonth: Int
    var todayDay: Int
    var months: [BearyHeatmapMonth]
    var dayCounts: [String: Int]
    var dayEmoteKeys: [String: String]

    static func canStore(lineProgress: CGFloat) -> Bool {
        lineProgress >= 1
    }

    static func shouldReuse(cached: BearyHeatmapBitmapCacheKey?, incoming: BearyHeatmapBitmapCacheKey,
                            lineProgress: CGFloat) -> Bool {
        guard canStore(lineProgress: lineProgress), let cached else { return false }
        return cached == incoming
    }
}
