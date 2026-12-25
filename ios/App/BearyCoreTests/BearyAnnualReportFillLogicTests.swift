import XCTest

/// 年报加料 v3 纯逻辑单测：占比两分和、除零隐藏、连续段平手取最早且
/// 段长与 longestStreak 口径一致、趣味句区间边界与隐藏路径。
/// 逻辑文件同时编入 App 与测试 target（无宿主 App），直接断言纯函数。
final class BearyAnnualReportFillLogicTests: XCTestCase {

    func testSeasonalEntranceUsesReviewCalendarAndExactReportYear() {
        let formatter = ISO8601DateFormatter()
        var east = Calendar(identifier: .gregorian)
        east.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var west = Calendar(identifier: .gregorian)
        west.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let beforeDecember = formatter.date(from: "2026-11-30T15:00:00Z")!
        let january = formatter.date(from: "2026-12-31T15:00:00Z")!
        let february = formatter.date(from: "2027-01-31T15:00:00Z")!
        let counts = [2025: 4, 2026: 2, 2027: 9]
        func entrance(_ now: Date, _ calendar: Calendar?, own: Bool = true) -> AnnualReportFillLogic.Entrance? {
            AnnualReportFillLogic.seasonalEntrance(now: now, calendar: calendar, isOwn: own) { counts[$0] ?? 0 }
        }
        XCTAssertEqual(entrance(beforeDecember, east), .init(year: 2026, count: 2))
        XCTAssertNil(entrance(beforeDecember, west))
        XCTAssertEqual(entrance(january, east), .init(year: 2026, count: 2))
        XCTAssertEqual(entrance(january, west), .init(year: 2026, count: 2))
        XCTAssertNil(entrance(february, east))
        XCTAssertEqual(entrance(february, west), .init(year: 2026, count: 2))
        XCTAssertNil(entrance(beforeDecember, nil))
        XCTAssertNil(entrance(january, east, own: false))
        XCTAssertNil(AnnualReportFillLogic.seasonalEntrance(now: january, calendar: east, isOwn: true) {
            $0 == 2027 ? 9 : 0
        })
    }

    func testNextEntranceBoundaryUsesReviewTimezoneAndSkipsSameReportJanuary() {
        let formatter = ISO8601DateFormatter()
        var east = Calendar(identifier: .gregorian)
        east.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        var west = Calendar(identifier: .gregorian)
        west.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let november = formatter.date(from: "2026-11-30T14:59:59Z")!
        let december = formatter.date(from: "2026-11-30T15:00:00Z")!
        let january = formatter.date(from: "2026-12-31T15:00:00Z")!
        let eastClose = formatter.date(from: "2027-01-31T15:00:00Z")!
        XCTAssertEqual(AnnualReportFillLogic.nextEntranceBoundary(now: november, calendar: east), december)
        XCTAssertEqual(AnnualReportFillLogic.nextEntranceBoundary(now: december, calendar: east), eastClose)
        XCTAssertEqual(AnnualReportFillLogic.nextEntranceBoundary(now: january, calendar: east), eastClose)
        XCTAssertEqual(AnnualReportFillLogic.nextEntranceBoundary(now: december, calendar: west),
                       formatter.date(from: "2026-12-01T08:00:00Z"))
        XCTAssertEqual(AnnualReportFillLogic.nextEntranceBoundary(now: eastClose, calendar: east),
                       formatter.date(from: "2027-11-30T15:00:00Z"))
        XCTAssertNotEqual(AnnualReportFillLogic.Entrance(year: 2026, count: 2), .init(year: 2026, count: 3))
    }

    func testCountCopySelectsSingularOnlyForOne() {
        for key in AnnualReportCountCopy.Key.allCases {
            XCTAssertEqual(key.localizationKey(count: 0), key.rawValue)
            XCTAssertEqual(key.localizationKey(count: 1), key.rawValue + ".one")
            XCTAssertEqual(key.localizationKey(count: 2), key.rawValue)
            XCTAssertEqual(key.localizationKey(count: 1001), key.rawValue)
        }
    }

    func testCountCopySelectsTwoIndependentCounts() {
        for key in AnnualReportCountCopy.PairKey.allCases {
            for first in [0, 1, 2, 1001] {
                for second in [0, 1, 2, 1001] {
                    let suffix: String
                    switch (first == 1, second == 1) {
                    case (true, true): suffix = ".one_both"
                    case (true, false): suffix = ".one_first"
                    case (false, true): suffix = ".one_second"
                    case (false, false): suffix = ""
                    }
                    XCTAssertEqual(key.localizationKey(first: first, second: second), key.rawValue + suffix)
                }
            }
        }
    }

    // MARK: - 占比

    func testPercentRoundingAndZeroDivision() {
        XCTAssertEqual(AnnualReportFillLogic.percent(part: 12, total: 74), 16)
        XCTAssertEqual(AnnualReportFillLogic.percent(part: 1, total: 3), 33)
        XCTAssertEqual(AnnualReportFillLogic.percent(part: 2, total: 3), 67)
        XCTAssertEqual(AnnualReportFillLogic.percent(part: 0, total: 10), 0)
        // 浮点边界：113/200 = 56.5% 四舍五入 57（先除再乘会误得 56）。
        XCTAssertEqual(AnnualReportFillLogic.percent(part: 113, total: 200), 57)
        XCTAssertEqual(AnnualReportFillLogic.splitPercents(first: 113, second: 87)?.first, 57)
        XCTAssertNil(AnnualReportFillLogic.percent(part: 1, total: 0))
        XCTAssertNil(AnnualReportFillLogic.percent(part: 0, total: 0))
    }

    func testSplitPercentsAlwaysSumTo100() {
        for (first, second) in [(25, 49), (1, 2), (1, 1), (33, 67), (1, 199), (0, 5), (5, 0)] {
            let split = AnnualReportFillLogic.splitPercents(first: first, second: second)
            XCTAssertNotNil(split, "\(first)/\(second)")
            XCTAssertEqual((split?.first ?? -1) + (split?.second ?? -1), 100, "\(first)/\(second)")
        }
        XCTAssertEqual(AnnualReportFillLogic.splitPercents(first: 25, second: 49)?.first, 34)
        XCTAssertEqual(AnnualReportFillLogic.splitPercents(first: 25, second: 49)?.second, 66)
        XCTAssertNil(AnnualReportFillLogic.splitPercents(first: 0, second: 0))
    }

    func testSmallPercentHidesBelowOnePercent() {
        XCTAssertNil(AnnualReportFillLogic.smallPercent(part: 1, total: 200))
        XCTAssertNil(AnnualReportFillLogic.smallPercent(part: 0, total: 10))
        XCTAssertNil(AnnualReportFillLogic.smallPercent(part: 1, total: 0))
        XCTAssertEqual(AnnualReportFillLogic.smallPercent(part: 1, total: 100), 1)
        XCTAssertEqual(AnnualReportFillLogic.smallPercent(part: 40, total: 100), 40)
    }

    // MARK: - 趣味句边界

    func testTopMonthFunBoundaries() {
        // 月均 10 篇（total 120）：18 篇正好 1.8 倍，14 篇正好 1.4 倍。
        XCTAssertEqual(AnnualReportFillLogic.topMonthFun(bestMonthCount: 18, total: 120), .nearlyTwoMonths)
        XCTAssertEqual(AnnualReportFillLogic.topMonthFun(bestMonthCount: 17, total: 120), .busierThanUsual)
        XCTAssertEqual(AnnualReportFillLogic.topMonthFun(bestMonthCount: 14, total: 120), .busierThanUsual)
        XCTAssertNil(AnnualReportFillLogic.topMonthFun(bestMonthCount: 13, total: 120))
        // 浮点边界：15 篇 / 月均(100/12) 恰为 1.8 倍。
        XCTAssertEqual(AnnualReportFillLogic.topMonthFun(bestMonthCount: 15, total: 100), .nearlyTwoMonths)
        XCTAssertNil(AnnualReportFillLogic.topMonthFun(bestMonthCount: 0, total: 120))
        XCTAssertNil(AnnualReportFillLogic.topMonthFun(bestMonthCount: 5, total: 0))
    }

    func testHalvesFunBoundaries() {
        XCTAssertEqual(AnnualReportFillLogic.halvesFun(firstHalf: 10, secondHalf: 17), .secondHalfSurge)
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 10, secondHalf: 16))
        XCTAssertEqual(AnnualReportFillLogic.halvesFun(firstHalf: 10, secondHalf: 6), .firstHalfBusier)
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 10, secondHalf: 7))
        XCTAssertEqual(AnnualReportFillLogic.halvesFun(firstHalf: 100, secondHalf: 85), .steady)
        XCTAssertEqual(AnnualReportFillLogic.halvesFun(firstHalf: 100, secondHalf: 118), .steady)
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 100, secondHalf: 119))
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 100, secondHalf: 84))
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 0, secondHalf: 10))
        XCTAssertNil(AnnualReportFillLogic.halvesFun(firstHalf: 10, secondHalf: 0))
    }

    func testWeekdayFunBoundaries() {
        XCTAssertEqual(AnnualReportFillLogic.weekdayFun(bestCount: 14, worstCount: 7), .moreThanDouble)
        XCTAssertEqual(AnnualReportFillLogic.weekdayFun(bestCount: 13, worstCount: 7), .clearlyBusier)
        XCTAssertEqual(AnnualReportFillLogic.weekdayFun(bestCount: 15, worstCount: 10), .clearlyBusier)
        XCTAssertNil(AnnualReportFillLogic.weekdayFun(bestCount: 14, worstCount: 10))
        XCTAssertNil(AnnualReportFillLogic.weekdayFun(bestCount: 14, worstCount: 0))
        XCTAssertNil(AnnualReportFillLogic.weekdayFun(bestCount: 7, worstCount: 7))
    }

    func testStreakFunBoundaries() {
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 7), .oneWeek)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 13), .almostTwoWeeks)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 14), .twoWeeks)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 21), .threeWeeks)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 28), .fourWeeks)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 30), .overMonth)
        XCTAssertEqual(AnnualReportFillLogic.streakFun(streakDays: 45), .overMonth)
        for days in [0, 1, 6, 8, 12, 15, 20, 29] {
            XCTAssertNil(AnnualReportFillLogic.streakFun(streakDays: days), "\(days)")
        }
    }

    func testNightFunBoundaries() {
        // total 100 时篇数即百分比。
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 15, total: 100), .fifth)
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 25, total: 100), .fifth)
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 26, total: 100))
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 28, total: 100), .third)
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 38, total: 100), .third)
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 39, total: 100))
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 45, total: 100), .half)
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 55, total: 100), .half)
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 56, total: 100))
        XCTAssertEqual(AnnualReportFillLogic.nightFun(afterNineCount: 60, total: 100), .most)
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 14, total: 100))
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 0, total: 100))
        XCTAssertNil(AnnualReportFillLogic.nightFun(afterNineCount: 5, total: 0))
    }

    // MARK: - 连续段

    private func beijingCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return calendar
    }

    private func day(_ calendar: Calendar, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day)) ?? Date()
    }

    func testLongestRunTieTakesEarliestAndMatchesStreakLength() {
        let calendar = beijingCalendar()
        // 两段同为 3 天：取最早段；段内篇数与最忙日（平手取最早）一并核。
        let counts: [Date: Int] = [
            day(calendar, 3, 1): 1, day(calendar, 3, 2): 3, day(calendar, 3, 3): 3,
            day(calendar, 6, 10): 2, day(calendar, 6, 11): 2, day(calendar, 6, 12): 2,
            day(calendar, 9, 1): 5,
        ]
        let run = AnnualReportFillLogic.longestRun(dayCounts: counts, calendar: calendar)
        XCTAssertEqual(run?.start, day(calendar, 3, 1))
        XCTAssertEqual(run?.end, day(calendar, 3, 3))
        XCTAssertEqual(run?.length, 3)
        XCTAssertEqual(run?.entries, 7)
        XCTAssertEqual(run?.busiestDay, day(calendar, 3, 2))
        XCTAssertEqual(run?.busiestCount, 3)
    }

    func testLongestRunCrossMonthAndEmpty() {
        let calendar = beijingCalendar()
        let counts: [Date: Int] = [
            day(calendar, 11, 29): 1, day(calendar, 11, 30): 1,
            day(calendar, 12, 1): 2, day(calendar, 12, 2): 1,
        ]
        let run = AnnualReportFillLogic.longestRun(dayCounts: counts, calendar: calendar)
        XCTAssertEqual(run?.length, 4)
        XCTAssertEqual(run?.entries, 5)
        XCTAssertEqual(run?.busiestDay, day(calendar, 12, 1))
        XCTAssertNil(AnnualReportFillLogic.longestRun(dayCounts: [:], calendar: calendar))
    }

    // MARK: - 星期出现次数与深夜高峰时

    func testWeekdayOccurrences() {
        // 2026-01-01 为周四（周一起始序号 3），全年 365 天：周四多一次。
        let counts = AnnualReportFillLogic.weekdayOccurrences(firstWeekdayIndex: 3, daysInYear: 365)
        XCTAssertEqual(counts, [52, 52, 52, 53, 52, 52, 52])
        XCTAssertEqual(counts.reduce(0, +), 365)
        // 闰年 366 天、1 月 1 日周一：周一、周二各 53 次。
        XCTAssertEqual(AnnualReportFillLogic.weekdayOccurrences(firstWeekdayIndex: 0, daysInYear: 366),
                       [53, 53, 52, 52, 52, 52, 52])
        XCTAssertEqual(AnnualReportFillLogic.weekdayOccurrences(firstWeekdayIndex: 7, daysInYear: 365),
                       [Int](repeating: 0, count: 7))
    }

    // MARK: - 入口季节

    func testSeasonYearBoundaries() {
        let calendar = beijingCalendar()
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
            calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
        }
        // 12 月 1 日至次年 1 月 31 日可见：12 月指当年，1 月指上年。
        XCTAssertNil(AnnualReportFillLogic.seasonYear(now: date(2026, 11, 30), calendar: calendar))
        XCTAssertEqual(AnnualReportFillLogic.seasonYear(now: date(2026, 12, 1), calendar: calendar), 2026)
        XCTAssertEqual(AnnualReportFillLogic.seasonYear(now: date(2026, 12, 31), calendar: calendar), 2026)
        XCTAssertEqual(AnnualReportFillLogic.seasonYear(now: date(2027, 1, 1), calendar: calendar), 2026)
        XCTAssertEqual(AnnualReportFillLogic.seasonYear(now: date(2027, 1, 31), calendar: calendar), 2026)
        XCTAssertNil(AnnualReportFillLogic.seasonYear(now: date(2027, 2, 1), calendar: calendar))
        XCTAssertNil(AnnualReportFillLogic.seasonYear(now: date(2026, 6, 15), calendar: calendar))
    }

    func testMostFrequentNightHourTieAndEmpty() {
        var hours = [Int](repeating: 0, count: 24)
        hours[22] = 9
        hours[0] = 9
        hours[23] = 4
        // 22 点与 0 点平手，取较早时段 22 点；白天高峰不参与。
        hours[10] = 99
        XCTAssertEqual(AnnualReportFillLogic.mostFrequentNightHour(hourCounts: hours)?.hour, 22)
        XCTAssertEqual(AnnualReportFillLogic.mostFrequentNightHour(hourCounts: hours)?.count, 9)
        XCTAssertNil(AnnualReportFillLogic.mostFrequentNightHour(hourCounts: [Int](repeating: 0, count: 24)))
        XCTAssertNil(AnnualReportFillLogic.mostFrequentNightHour(hourCounts: [1, 2, 3]))
    }
}
