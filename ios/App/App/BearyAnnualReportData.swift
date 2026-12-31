import UIKit

// MARK: - 数据

/// 写过日记的节日：按真实写日记日期落进节日窗口算出，按窗口开始日排序。
struct AnnualReportFestival {
    let id: String
    let nameKey: String
    let emoteKey: String
}

struct AnnualReportData {
    struct DayCount {
        var date: Date
        var count: Int
    }
    struct LongestEntry {
        var entry: Entry
        var chars: Int
        var date: Date
    }
    struct LateNight {
        var entry: Entry
        var date: Date
        var lateDays: Int
    }
    struct TagCount {
        var name: String
        var count: Int
    }
    struct CityCount {
        var name: String
        var count: Int
    }
    struct PhotoCount {
        var entry: Entry
        var count: Int
        var date: Date
    }
    struct MonthPhoto {
        var entry: Entry
        var imageKey: String?
    }
    struct MoodCount {
        var key: String
        var count: Int
    }
    struct EdgeEntry {
        var entry: Entry
        var date: Date
    }
    /// v6 冷知识：最长的一句话（断句后去空白的原句＋全句字数）。
    struct SentenceInfo {
        var text: String
        var chars: Int
    }
    /// v6 冷知识：某天气写过的天数（按天计）。
    struct WeatherDays {
        var key: String
        var days: Int
    }

    let year: Int
    let reviewCalendar: Calendar
    let total: Int
    let writtenDays: Set<Date>
    let dayCounts: [Date: Int]
    let daysInYear: Int
    /// 今年已过天数（往年=全年）：覆盖率分母（08 R4）。
    let elapsedDaysInYear: Int
    let longestStreak: Int
    let longestGap: Int?
    let averageDaysPerEntry: Double
    let mostWrittenDay: DayCount?
    let monthlyDayCounts: [Int]
    let bestMonthByDays: Int?
    let lateNight: LateNight?
    let totalChars: Int
    let averageCharsPerEntry: Int
    let shortestChars: Int
    let longestEntry: LongestEntry?
    let pages: Int
    let monthCounts: [Int]
    /// 每月写过的天数（各篇自身时区 (年,月,日) 去重，与 monthCounts 同源，防混算）。
    let monthWrittenDays: [Int]
    let bestMonth: Int?
    let hourCounts: [Int]
    let peakHour: Int?
    let nightEntryCount: Int
    let afterNineCount: Int
    let moodTop3: [MoodCount]
    let seasonCounts: [Int]
    let firstEntry: EdgeEntry?
    let lastEntry: EdgeEntry?
    /// v6：写作星期（周一起始 0–6，按各篇自身时区）、最常写的那天与最少的那天（单值仅作锚点，平手展示并列全列）。
    let weekdayCounts: [Int]
    /// 每个星期几写过的天数（各篇自身时区去重，与 weekdayCounts 同源）。
    let weekdayWrittenDays: [Int]
    let bestWeekday: Int?
    let worstWeekday: Int?
    /// v6 冷知识：正文里「！」的总次数。
    let exclamationCount: Int
    /// v6 冷知识：最长的一句话（无正文时 nil）。
    let longestSentence: SentenceInfo?
    /// v6 冷知识：各天气写过的天数（按天计，篇数降序、平手按先出现）。
    let weatherDays: [WeatherDays]
    /// v6 冷知识：相邻两篇之间最长隔了几天（回顾口径日差；<1 天时 nil）。
    let longestEntryGapDays: Int?

    /// v6 冷知识：至少一条有数据（感叹号／最多一天／最长句／天气／最长间隔）。
    var triviaFactsPresent: Bool {
        exclamationCount > 0 || mostWrittenDay != nil || longestSentence != nil
            || !weatherDays.isEmpty || longestEntryGapDays != nil
    }
    let topTags: [TagCount]
    let cities: [CityCount]
    let totalPhotos: Int
    let mostPhotosEntry: PhotoCount?
    let monthlyPhotos: [Int: MonthPhoto]
    let writtenFestivals: [AnnualReportFestival]

    init(entries: [Entry], year: Int) {
        // 年度报告聚合量测：全量条目统计整段。
        let interval = BearyPerf.begin(BearyPerf.Name.annualReportAggregate)
        defer { BearyPerf.end(interval) }
        let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: entries)
        reviewCalendar = calendar
        let yearEntries = BearyProfilePersonalLogic.yearEntries(entries: entries, year: year, calendar: calendar)
        self.year = year
        total = yearEntries.count

        // 写作天数／最长连续：回顾口径日去重，与最小版年报同口径。
        var days = Set<Date>()
        var counts: [Date: Int] = [:]
        for entry in yearEntries {
            guard let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) else { continue }
            days.insert(day)
            counts[day, default: 0] += 1
        }
        writtenDays = days
        dayCounts = counts
        longestStreak = BearyProfilePersonalLogic.longestStreak(writtenDays: days, calendar: calendar)

        // 当年天数（365/366）；平均每 N 天一篇今年只算已过天数。
        if let probe = calendar.date(from: DateComponents(year: year, month: 6, day: 15)),
           let range = calendar.range(of: .day, in: .year, for: probe) {
            daysInYear = range.count
        } else {
            daysInYear = 365
        }
        let elapsedDays = BearyProfilePersonalLogic.elapsedDaysInYear(year: year, calendar: calendar)
        elapsedDaysInYear = elapsedDays
        averageDaysPerEntry = total > 0 ? Double(elapsedDays) / Double(total) : 0

        // 最久一次没写：相邻两个写的日子之间最大间隔（天数差 - 1）；少于 2 天不显示。
        let sortedDays = days.sorted()
        var gap: Int?
        if sortedDays.count >= 2 {
            var best = 0
            for index in sortedDays.indices.dropFirst() {
                let diff = calendar.dateComponents([.day], from: sortedDays[index - 1], to: sortedDays[index]).day ?? 0
                best = max(best, diff - 1)
            }
            gap = best
        }
        longestGap = gap

        // 写得最多的一天：回顾口径日计数；平手取最早一天。
        if let best = counts.max(by: { a, b in
            if a.value != b.value { return a.value < b.value }
            return a.key > b.key
        }) {
            mostWrittenDay = DayCount(date: best.key, count: best.value)
        } else {
            mostWrittenDay = nil
        }

        // 每月写的天数（回顾口径月）与写得最多的月。
        var monthDays = [Int](repeating: 0, count: 12)
        for day in days {
            let month = calendar.component(.month, from: day)
            if (1...12).contains(month) { monthDays[month - 1] += 1 }
        }
        monthlyDayCounts = monthDays
        bestMonthByDays = total > 0 ? monthDays.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset + 1 }) : nil

        // 深夜（00:00–05:00，按各篇自身时区）：最晚的一篇＋深夜写过的天数。
        var latest: (entry: Entry, date: Date, minutes: Int)?
        var lateDaySet = Set<Date>()
        for entry in yearEntries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let hour = entry.diaryCalendar.component(.hour, from: date)
            guard hour < 5 else { continue }
            let minutes = hour * 60 + entry.diaryCalendar.component(.minute, from: date)
            if let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) {
                lateDaySet.insert(day)
            }
            if !entry.isFaceLocked {
                if let current = latest {
                    if minutes > current.minutes || (minutes == current.minutes && createdAt > (current.entry.createdAt ?? 0)) {
                        latest = (entry, date, minutes)
                    }
                } else {
                    latest = (entry, date, minutes)
                }
            }
        }
        if let latest = latest {
            lateNight = LateNight(entry: latest.entry, date: latest.date, lateDays: lateDaySet.count)
        } else {
            lateNight = nil
        }

        // 字数：正文 content.count，标题不计；最短／最长只算写了字的篇。
        var chars = 0
        var withText: [(entry: Entry, count: Int, date: Date)] = []
        for entry in yearEntries where !entry.isFaceLocked {
            let count = BearyText.plainTextWithoutInlineTokens(entry.content ?? "").count
            chars += count
            if count > 0, let createdAt = entry.createdAt {
                withText.append((entry, count, Date(millisecondsSince1970: createdAt)))
            }
        }
        totalChars = chars
        let unlockedCount = yearEntries.filter { !$0.isFaceLocked }.count
        averageCharsPerEntry = unlockedCount > 0 ? Int((Double(chars) / Double(unlockedCount)).rounded()) : 0
        shortestChars = withText.map({ $0.count }).min() ?? 0
        if let longest = withText.max(by: { a, b in
            if a.count != b.count { return a.count < b.count }
            return a.date > b.date
        }) {
            longestEntry = LongestEntry(entry: longest.entry, chars: longest.count, date: longest.date)
        } else {
            longestEntry = nil
        }
        pages = totalChars > 0 ? max(1, Int((Double(totalChars) / Double(AnnualReportMetrics.charsPerPage)).rounded())) : 0

        // 月份分布（篇数，按各篇自身时区）＋每月写作天数（同源去重）。
        var months = [Int](repeating: 0, count: 12)
        var monthDaySets = [Set<Int>](repeating: [], count: 12)
        for entry in yearEntries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
            if let month = parts.month, (1...12).contains(month) {
                months[month - 1] += 1
                monthDaySets[month - 1].insert((parts.year ?? 0) * 10000 + month * 100 + (parts.day ?? 0))
            }
        }
        monthCounts = months
        monthWrittenDays = monthDaySets.map { $0.count }
        bestMonth = total > 0 ? months.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset + 1 }) : nil

        // 小时分布（24 小时，按各篇自身时区）与深夜篇数（0–5 点）。
        var hours = [Int](repeating: 0, count: 24)
        var nightCount = 0
        for entry in yearEntries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let hour = entry.diaryCalendar.component(.hour, from: date)
            if (0...23).contains(hour) { hours[hour] += 1 }
            if hour < 5 { nightCount += 1 }
        }
        hourCounts = hours
        nightEntryCount = nightCount
        afterNineCount = hours[21...23].reduce(0, +)
        peakHour = total > 0 ? hours.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset }) : nil

        // 心情 Top 3：每篇取正文首枚白名单 [mood:] 记号算一票（与写作统计同口径）；平手按先出现。
        var moodCounts: [String: Int] = [:]
        var moodFirstSeen: [String: Int] = [:]
        var moodOrder = 0
        for entry in yearEntries where !entry.isFaceLocked {
            guard let key = BearyText.firstMoodKey(in: entry.content ?? "") else { continue }
            moodOrder += 1
            if moodFirstSeen[key] == nil { moodFirstSeen[key] = moodOrder }
            moodCounts[key, default: 0] += 1
        }
        moodTop3 = moodCounts.map { MoodCount(key: $0.key, count: $0.value) }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return (moodFirstSeen[$0.key] ?? 0) < (moodFirstSeen[$1.key] ?? 0)
        }.prefix(3).map { $0 }

        // 四季篇数：春 3–5、夏 6–8、秋 9–11、冬 12–2（按各篇自身时区月份）。
        var seasons = [Int](repeating: 0, count: 4)
        for entry in yearEntries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let month = entry.diaryCalendar.component(.month, from: date)
            let season: Int
            switch month {
            case 3...5: season = 0
            case 6...8: season = 1
            case 9...11: season = 2
            default: season = 3
            }
            seasons[season] += 1
        }
        seasonCounts = seasons

        // 今年第一篇与最后一篇（按 createdAt）。
        let dated = yearEntries.filter { !$0.isFaceLocked }.compactMap { entry -> (entry: Entry, date: Date)? in
            guard let createdAt = entry.createdAt else { return nil }
            return (entry, Date(millisecondsSince1970: createdAt))
        }
        if let first = dated.min(by: { $0.date < $1.date }) {
            firstEntry = EdgeEntry(entry: first.entry, date: first.date)
        } else {
            firstEntry = nil
        }
        if let last = dated.max(by: { $0.date < $1.date }) {
            lastEntry = EdgeEntry(entry: last.entry, date: last.date)
        } else {
            lastEntry = nil
        }

        // v6：写作星期（周一起始，按各篇自身时区；weekday 1=周日）＋每星期写作天数（同源去重）。
        var weekdays = [Int](repeating: 0, count: 7)
        var weekdayDaySets = [Set<Int>](repeating: [], count: 7)
        for entry in yearEntries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let parts = entry.diaryCalendar.dateComponents([.year, .month, .day, .weekday], from: date)
            if let weekday = parts.weekday, (1...7).contains(weekday) {
                let index = (weekday + 5) % 7
                weekdays[index] += 1
                weekdayDaySets[index].insert((parts.year ?? 0) * 10000 + (parts.month ?? 0) * 100 + (parts.day ?? 0))
            }
        }
        weekdayCounts = weekdays
        weekdayWrittenDays = weekdayDaySets.map { $0.count }
        bestWeekday = total > 0 ? weekdays.enumerated().max(by: { $0.element < $1.element }).map({ $0.offset }) : nil
        worstWeekday = total > 0 ? weekdays.enumerated().min(by: { $0.element < $1.element }).map({ $0.offset }) : nil

        // v6 冷知识 1：正文里感叹号的总次数（全角「！」与半角「!」都计）。
        exclamationCount = yearEntries.filter { !$0.isFaceLocked }.reduce(0) { $0 + ($1.content ?? "").filter({ $0 == "！" || $0 == "!" }).count }

        // v6 冷知识 3：最长的一句话（去 [mood:]/[gif:] 记号后，按 。！？；…、
        // 半角 !?; 与换行断句；半角句点只在后跟空白/行尾且前非数字时断，
        // 防小数/版本号/URL 被切碎）。
        var bestSentence: SentenceInfo?
        let halfStop = try? NSRegularExpression(pattern: "(?<!\\d)\\.(?=\\s|$)")
        for entry in yearEntries where !entry.isFaceLocked {
            var plain = BearyText.plainTextWithoutInlineTokens(entry.content ?? "")
            if let halfStop {
                plain = halfStop.stringByReplacingMatches(in: plain, range: NSRange(plain.startIndex..., in: plain), withTemplate: "\n")
            }
            let pieces = plain.components(separatedBy: CharacterSet(charactersIn: "。！？；…!?;\n"))
            for piece in pieces {
                let text = piece.trimmed
                guard !text.isEmpty else { continue }
                if bestSentence == nil || text.count > bestSentence!.chars {
                    bestSentence = SentenceInfo(text: text, chars: text.count)
                }
            }
        }
        longestSentence = bestSentence

        // v6 冷知识 4：最常见的天气（按天计：每天取最早一篇的天气；当天无天气的篇不计入）。
        var dayWeather: [Date: (weather: String, createdAt: Int)] = [:]
        for entry in yearEntries where !entry.isFaceLocked {
            guard let createdAt = entry.createdAt,
                  let weather = entry.weather, !weather.isEmpty,
                  let day = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) else { continue }
            if let current = dayWeather[day] {
                if createdAt < current.createdAt {
                    dayWeather[day] = (weather, createdAt)
                }
            } else {
                dayWeather[day] = (weather, createdAt)
            }
        }
        var weatherDayCounts: [String: Int] = [:]
        var weatherFirstSeen: [String: Int] = [:]
        var weatherOrder = 0
        for day in dayWeather.keys.sorted() {
            guard let weather = dayWeather[day]?.weather else { continue }
            weatherOrder += 1
            if weatherFirstSeen[weather] == nil { weatherFirstSeen[weather] = weatherOrder }
            weatherDayCounts[weather, default: 0] += 1
        }
        weatherDays = weatherDayCounts.map { WeatherDays(key: $0.key, days: $0.value) }.sorted {
            if $0.days != $1.days { return $0.days > $1.days }
            return (weatherFirstSeen[$0.key] ?? 0) < (weatherFirstSeen[$1.key] ?? 0)
        }

        // v6 冷知识 5：相邻两篇之间最长隔了几天（回顾口径日差；<1 天不显示）。
        // Use the same named diary dates as the report grid. Chronological
        // timestamps can cross the date line and move backwards in local dates.
        // Keep the existing unlocked-entry scope for this trivia fact.
        let datedDays = Set(dated.compactMap {
            BearyProfilePersonalLogic.entryDayStart($0.entry, calendar: calendar)
        }).sorted()
        var maxEntryGap: Int?
        if datedDays.count >= 2 {
            var best = 0
            for index in datedDays.indices.dropFirst() {
                let diff = calendar.dateComponents([.day], from: datedDays[index - 1], to: datedDays[index]).day ?? 0
                best = max(best, diff)
            }
            if best >= 1 { maxEntryGap = best }
        }
        longestEntryGapDays = maxEntryGap

        // 标签：按篇计（同一篇里同一标签只计一次）；平手按先出现；取前 3。
        var tagCounts: [String: Int] = [:]
        var tagFirstSeen: [String: Int] = [:]
        var tagOrder = 0
        for entry in yearEntries where !entry.isFaceLocked {
            var seenTags = Set<String>()
            for tag in entry.tags ?? [] where seenTags.insert(tag).inserted {
                tagOrder += 1
                if tagFirstSeen[tag] == nil { tagFirstSeen[tag] = tagOrder }
                tagCounts[tag, default: 0] += 1
            }
        }
        topTags = tagCounts.map { TagCount(name: $0.key, count: $0.value) }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return (tagFirstSeen[$0.name] ?? 0) < (tagFirstSeen[$1.name] ?? 0)
        }.prefix(3).map { $0 }

        // 城市：只认市级归一结果，精确地点名不进城市榜；平手按先出现。
        var cityCounts: [String: Int] = [:]
        var cityFirstSeen: [String: Int] = [:]
        var cityOrder = 0
        for entry in yearEntries where !entry.isFaceLocked {
            guard let city = BearyLocationDisplay.normalizedCityName(city: entry.locationCity, name: entry.locationName) else { continue }
            cityOrder += 1
            if cityFirstSeen[city] == nil { cityFirstSeen[city] = cityOrder }
            cityCounts[city, default: 0] += 1
        }
        cities = cityCounts.map { CityCount(name: $0.key, count: $0.value) }.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return (cityFirstSeen[$0.name] ?? 0) < (cityFirstSeen[$1.name] ?? 0)
        }

        // 照片：总数＋照片最多的一篇（平手取最近）＋每月首张（每月最早的有图篇）。
        var photoTotal = 0
        var mostPhotos: PhotoCount?
        for entry in yearEntries {
            let count = entry.images?.count ?? 0
            if !entry.isFaceLocked { photoTotal += count }
            if !entry.isFaceLocked, count > 0, let createdAt = entry.createdAt {
                let date = Date(millisecondsSince1970: createdAt)
                if let current = mostPhotos {
                    if count > current.count || (count == current.count && createdAt > (current.entry.createdAt ?? 0)) {
                        mostPhotos = PhotoCount(entry: entry, count: count, date: date)
                    }
                } else {
                    mostPhotos = PhotoCount(entry: entry, count: count, date: date)
                }
            }
        }
        totalPhotos = photoTotal
        mostPhotosEntry = mostPhotos
        var monthly: [Int: MonthPhoto] = [:]
        for month in 1...12 {
            let monthEntries = yearEntries.filter { entry in
                guard let createdAt = entry.createdAt else { return false }
                let date = Date(millisecondsSince1970: createdAt)
                return entry.diaryCalendar.component(.month, from: date) == month
            }.sorted { ($0.createdAt ?? 0) < ($1.createdAt ?? 0) }
            if let first = monthEntries.first(where: { !$0.isFaceLocked && ($0.images?.count ?? 0) > 0 }) {
                monthly[month] = MonthPhoto(entry: first, imageKey: first.images?.first)
            }
        }
        monthlyPhotos = monthly

        // 写过日记的节日：当年写的日子落进哪个节日窗口，就贴哪个节日。
        writtenFestivals = Self.writtenFestivals(writtenDays: days, year: year, calendar: calendar)
    }

}
