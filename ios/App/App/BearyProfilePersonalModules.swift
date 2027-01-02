import UIKit
import NaturalLanguage

// MARK: - 批 D：我的页个性化模块（纯逻辑，与 UI 解耦）
//
// 口径（2026-10-30 批 D 任务书 + 两份预览）：
// - 数据只走已有字段聚合（日记日期 / 心情 / 天气 / 正文 / 创建时间），不新增表、不新增高频写库。
// - 他人页一律公开口径：visibleEntries 在客户端再做一次 fail-closed 过滤
//   （他人页 isPublic != true 的条目全部排除，私密当天按空白/不计入/不泄露；
//   服务端是否已过滤不影响本层结论——服务端漏发私密条目时本层同样挡住）。
// - 占位条目（placeholder == true，iCity 私密占位）永远排除；无 id 条目排除。
// - 空态塌掉：调用方（ProfileVC renderModules）按本层返回的空信号整卡隐藏，
//   不留空标题；唯一例外是「那年今日」空态——预览明确要求显示解释性空态卡
//   （「往年今天还没有日记，不编造」），那不是空标题，是有文案的空态。
// - 年度回顾入口卡与词汇指纹（年报首屏主视觉 + 写作统计卡
//   紧凑版）只本人可见（#112 他人页模块组不渲染）；统计仍走
//   BearyWordprint.swift 与本文件 wordprint() 的双层 fail-closed 过滤。
// - 主题氛围不是一张卡：见 BearyProfileThemeTint（默认墨色现行，不新增 theme_tint 列，
//   可自选功能待 Li 另定后再把该列绑到 applyProfileThemeTint 的入参上）。

/// 主题氛围三档（预览示意值）。默认 .ink = 现行底色，视觉零变化；
/// 选色 UI 与 theme_tint 列均未开通——本枚举只是把「底色取哪」收敛到一处，
/// 以后开通时只改调用方传入的档位，不动卡片布局。
enum BearyProfileThemeTint {
    case ink
    case warmOrange
    case calmBlue

    var headerBackground: UIColor {
        switch self {
        case .ink:
            return BearyColors.bg
        case .warmOrange:
            return BearyColors.profileThemeWarmBackground
        case .calmBlue:
            return BearyColors.profileThemeCalmBackground
        }
    }
}

enum BearyProfilePersonalLogic {

    // MARK: - 可见口径

    /// 本人：全部非占位日记（公开 + 私密）；他人：有效公开篇。
    /// 草稿 / 回收站条目服务端 author scope 本就不下发；本地若混入无 id 条目一律排除。
    /// 服务端 scope 口径仍需抓包核对，App 侧不依赖服务端单点过滤。
    /// 暗格篇一律排除（2026-12-09 暗格）：热力图、写得最久的一段、最近四周
    /// 的节奏、年度回顾、那年今日、随机回顾都经此处取数。
    /// 上锁篇内容一律排除（2026-12-11 日记上锁）：正文派生处不得露锁住的内容；
    /// 篇数／日期统计走 countableEntries（2026-12-19 Li 定上锁就应该记）。
    static func visibleEntries(_ entries: [Entry], isOwn: Bool, isMutualFriend: Bool = false) -> [Entry] {
        entries.filter { entry in
            guard let id = entry.id, !id.isEmpty else { return false }
            // 露档：暗格／上锁／示例／占位全排除（谓词唯一真相）。
            guard entry.isContentExposable else { return false }
            if isOwn { return true }
            // 他人态只认公开篇。
            // 当前调用链（个人模块语料仅本人页拉取、他人页模块不拉语料；作者
            // scope 服务端已滤过期篇）下此改不改变线上行为，属纵深防御：
            // 语料在过期前拉取、过期后仍在内存时，他人聚合不再把过期篇算进去。
            return entry.isPublic == true
        }
    }

    /// 统计口径（2026-12-19 Li 定）：本人上锁篇计入篇数／日期／连续等元数据统计，
    /// 只计不露——正文、字数、心情、词、照片、标签等内容派生仍走 visibleEntries。
    /// 暗格、示例、占位仍排除；他人仍只认公开未上锁篇。
    static func countableEntries(_ entries: [Entry], isOwn: Bool, isMutualFriend: Bool = false) -> [Entry] {
        entries.filter { entry in
            guard let id = entry.id, !id.isEmpty else { return false }
            // 计档：上锁计、暗格／示例／占位不计（谓词唯一真相）。
            guard entry.isCountable else { return false }
            if isOwn { return true }
            guard !entry.isFaceLocked else { return false }
            return entry.isPublic == true
        }
    }

    /// 回顾口径日历：最新一篇日记的时区；无日记时用设备时区。
    /// 热力窗口、统计本月/连续、年度回顾与年报的年/月/日归属共用此入口；
    /// 那年今日的「今天」仍走设备时区，小时/季节/星期仍按各篇时区。
    static func reviewCalendar(entries: [Entry], fallback: Calendar? = nil) -> Calendar {
        let latest = entries.compactMap { entry -> (Int, Entry)? in
            guard let createdAt = entry.createdAt else { return nil }
            return (createdAt, entry)
        }.max(by: { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return (lhs.1.id ?? "") < (rhs.1.id ?? "")
        })?.1
        return latest?.diaryCalendar ?? fallback ?? BearyBeijingDay.deviceCalendar
    }

    /// 平均每 N 天一篇的除数：今年只算到今天已过的天数，往年算全年。
    static func elapsedDaysInYear(year: Int, calendar: Calendar, now: Date = Date()) -> Int {
        let fullYear: Int
        if let probe = calendar.date(from: DateComponents(year: year, month: 6, day: 15)),
           let range = calendar.range(of: .day, in: .year, for: probe) {
            fullYear = range.count
        } else {
            fullYear = 365
        }
        guard calendar.component(.year, from: now) == year,
              let janFirst = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) else {
            return fullYear
        }
        let elapsed = (calendar.dateComponents([.day], from: janFirst, to: calendar.startOfDay(for: now)).day ?? 0) + 1
        return min(fullYear, max(1, elapsed))
    }

    /// 指定日历时区下的日 key（yyyy-MM-dd），热力计数共用。
    static func dayKey(for timestampMs: Int, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: Date(millisecondsSince1970: timestampMs))
        return BearyBeijingDay.dayKey(year: parts.year ?? 0, month: parts.month ?? 0, day: parts.day ?? 0)
    }

    /// 日起点的 Date，用作 streak 去重键。
    static func startOfDay(for timestampMs: Int, calendar: Calendar) -> Date? {
        let date = Date(millisecondsSince1970: timestampMs)
        return calendar.startOfDay(for: date)
    }

    /// 按各篇自身时区定日，再落到传入日历的同名日期起点：
    /// 热力／连续／写作天数与时间线日组同口径，不被最新一篇
    /// 时区整体平移（08 R3）。
    static func entryDayStart(_ entry: Entry, calendar: Calendar) -> Date? {
        guard let createdAt = entry.createdAt else { return nil }
        let parts = entry.diaryCalendar.dateComponents(
            [.year, .month, .day], from: Date(millisecondsSince1970: createdAt))
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        return calendar.date(from: DateComponents(year: year, month: month, day: day))
    }

    // MARK: - 写作统计

    struct WritingStats {
        var total: Int
        /// 正文字符数（content.count；标题不计；中英字符各计 1，与编辑器字数口径的字符计数一致）。
        var totalChars: Int
        /// 最常写时段：2 小时桶（00–02 … 22–24）中条数最多者；无条目时为 nil。
        /// 平手取最早时段（稳定、不随字典序抖动）。
        /// 须领先桶至少 2 篇且严格领先第二名，否则为 nil（样本不足或并列时不宣称“最常”）。
        var bestSlotStartHour: Int?
        /// 写得最久的一段（天数）：全部可见篇里的最长连续写作天数，不算当前连续。
        var longestStreakDays: Int
        /// 当前连续天数：今天写了从今天往回数，今天没写但昨天写了从昨天往回数，
        /// 都没写为 0（年度回顾只有最长连续，无当前连续，2026-12-14 加）。
        var currentStreakDays: Int
        /// 本月篇数（传入 calendar 的当前年月；年度回顾只有写得最多月，无本月实时数）。
        var thisMonthCount: Int
        /// 最近四周的节奏：近 28 天内写过的天数 ÷ 4（平均每周写几天）。
        var rhythmDaysPerWeek: Double
        var topMoodKey: String?
        var topWeatherKey: String?
    }

    static func writingStats(entries: [Entry], now: Date, calendar: Calendar) -> WritingStats {
        // fail-closed（R3 11-01）：入口先按计档过滤，调用方
        // 传全量也不把暗格／示例／占位算进统计；上锁仍计
        // 篇数／日期，内容派生分支仍判 isFaceLocked 只计不露。
        // 现调用方传 visible（计档子集），结果不变。
        // 未来篇不进统计（11-N1）：总篇数／字数／时段／心情／天气／
        // 连续与本月同走 BearyReviewCutoff 一处判据。
        let entries = BearyReviewCutoff.entries(entries.filter { $0.isCountable }, now: now)
        let total = entries.count
        let totalChars = entries.reduce(0) { $0 + ($1.isFaceLocked ? 0 : BearyText.plainTextWithoutInlineTokens($1.content ?? "").count) }
        // 2 小时桶。
        var slotCounts = [Int: Int](minimumCapacity: 12)
        var moodCounts: [String: Int] = [:]
        var weatherCounts: [String: Int] = [:]
        var moodLastSeen: [String: Int] = [:]
        var weatherLastSeen: [String: Int] = [:]
        var writtenDays = Set<Date>()
        for entry in entries {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            let hour = entry.diaryCalendar.component(.hour, from: date)
            slotCounts[(hour / 2) * 2, default: 0] += 1
            if !entry.isFaceLocked, let key = BearyText.firstMoodKey(in: entry.content ?? "") {
                moodCounts[key, default: 0] += 1
                moodLastSeen[key] = max(moodLastSeen[key] ?? 0, createdAt)
            }
            if !entry.isFaceLocked, let weather = entry.weather, !weather.isEmpty {
                weatherCounts[weather, default: 0] += 1
                weatherLastSeen[weather] = max(weatherLastSeen[weather] ?? 0, createdAt)
            }
            if let dayStart = BearyProfilePersonalLogic.entryDayStart(entry, calendar: calendar) {
                writtenDays.insert(dayStart)
            }
        }
        var bestSlot: Int?
        var bestSlotCount = 0
        var secondSlotCount = 0
        for startHour in stride(from: 0, through: 22, by: 2) {
            let count = slotCounts[startHour] ?? 0
            if count > bestSlotCount {
                secondSlotCount = bestSlotCount
                bestSlotCount = count
                bestSlot = startHour
            } else if count > secondSlotCount {
                secondSlotCount = count
            }
        }
        // 最低样本量门槛：领先桶至少 2 篇、且严格领先第二名，否则不宣称“最常”，
        // 置 nil 由调用方显示“—”。1 篇即冠名与并列（平手）都在此过滤；
        // 平手取最早的扫描逻辑本身不动——平手时 secondSlotCount == bestSlotCount。
        if bestSlotCount < 2 || secondSlotCount >= bestSlotCount { bestSlot = nil }
        return WritingStats(
            total: total,
            totalChars: totalChars,
            bestSlotStartHour: bestSlot,
            longestStreakDays: longestStreak(writtenDays: writtenDays, calendar: calendar),
            currentStreakDays: currentStreak(writtenDays: writtenDays, now: now, calendar: calendar),
            thisMonthCount: thisMonthCount(entries: entries, now: now, calendar: calendar),
            rhythmDaysPerWeek: rhythmDaysPerWeek(writtenDays: writtenDays, now: now, calendar: calendar),
            // 2026-11-21 最常心情改从正文 [mood:] 记号里算：每篇取正文首枚
            // 白名单内记号算一票（BearyText.firstMoodKey），不再依赖 entry.mood。
            topMoodKey: topKey(moodCounts, lastSeen: moodLastSeen),
            topWeatherKey: topKey(weatherCounts, lastSeen: weatherLastSeen)
        )
    }

    /// 众数：计数最高者；平手取最近一次出现者（R3-02-5，不再按
    /// 字典序选与近期情绪无关的代表），再平手取字典序最小保稳定。
    /// lastSeen 只记未上锁样本（内容派生不读锁篇）。
    private static func topKey(_ counts: [String: Int], lastSeen: [String: Int]) -> String? {
        counts.keys.max {
            let lhs = (counts[$0] ?? 0, lastSeen[$0] ?? 0)
            let rhs = (counts[$1] ?? 0, lastSeen[$1] ?? 0)
            if lhs != rhs { return lhs < rhs }
            return $0 > $1
        }
    }

    /// 最近四周的节奏：近 28 天内（相对 now，同一 calendar）写过的天数 ÷ 4，
    /// 即平均每周写几天；无篇时为 0。窗口取今天往前 27 天（含今天共 28 天）。
    static func rhythmDaysPerWeek(writtenDays: Set<Date>, now: Date, calendar: Calendar) -> Double {
        let today = calendar.startOfDay(for: now)
        guard let windowStart = calendar.date(byAdding: .day, value: -27, to: today) else { return 0 }
        let days = writtenDays.filter { $0 >= windowStart && $0 <= today }.count
        return Double(days) / 4.0
    }

    /// 最长连续天数（年报首屏与写作统计共用）：对去重后的本地日集合从小到大扫一遍。
    static func longestStreak(writtenDays: Set<Date>, calendar: Calendar) -> Int {
        let sorted = writtenDays.sorted()
        var best = 0
        var run = 0
        var previous: Date?
        for day in sorted {
            if let prev = previous,
               let next = calendar.date(byAdding: .day, value: 1, to: prev),
               calendar.isDate(next, inSameDayAs: day) {
                run += 1
            } else {
                run = 1
            }
            best = max(best, run)
            previous = day
        }
        return best
    }

    /// 当前连续天数：锚点取今天（写了）或昨天（今天没写、昨天写了），
    /// 从锚点逐日往回数到断档为止；两天都没写为 0。
    static func currentStreak(writtenDays: Set<Date>, now: Date, calendar: Calendar) -> Int {
        let today = calendar.startOfDay(for: now)
        var cursor: Date
        if writtenDays.contains(today) {
            cursor = today
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
                  writtenDays.contains(yesterday) {
            cursor = yesterday
        } else {
            return 0
        }
        var streak = 0
        while writtenDays.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        return streak
    }

    /// 本月篇数：与连续／节奏同口径——各篇按自身时区定日、落到
    /// 传入 calendar（最新一篇时区）同名日期，再与 now 在该日历的
    /// 年月比；不按各篇时区各算各的当前月。
    static func thisMonthCount(entries: [Entry], now: Date, calendar: Calendar) -> Int {
        let nowParts = calendar.dateComponents([.year, .month], from: now)
        return entries.filter { entry in
            guard let dayStart = entryDayStart(entry, calendar: calendar) else { return false }
            let parts = calendar.dateComponents([.year, .month], from: dayStart)
            return parts.year == nowParts.year && parts.month == nowParts.month
        }.count
    }

    // MARK: - 那年今日

    struct ThisDayHistory {
        var year: Int
        /// 该年当天条目（createdAt 降序；卡片主显首篇，多篇时展开列表）。
        var entries: [Entry]
    }

    /// 同月同日、往年（年份 < 今天年份）按年份倒序，只取最近一年。
    /// 月日按各篇自己的时区算，「今天」按传入的 calendar（调用方传设备
    /// 时区日历）；无时区记录的旧篇按 calendar 时区兜底（v28 §二）。
    static func thisDayInHistory(entries: [Entry], today: Date, calendar: Calendar) -> ThisDayHistory? {
        thisDayHistoryByYear(entries: entries, today: today, calendar: calendar).first
    }

    /// 同月同日、往年（年份 < 今天年份）按年份倒序全量分组：每年条目
    /// createdAt 降序。thisDayInHistory 只取其中最近一年；卡片展开态用
    /// 全量分组解释各年份（只含有记录的年份；无记录年份调用方不渲染）。
    /// calendar 只定「今天」（调用方传设备时区日历）；各篇月日按各篇自己
    /// 的时区算，无时区记录的旧篇按 calendar 时区兜底（v28 §二）。
    static func thisDayHistoryByYear(entries: [Entry], today: Date, calendar: Calendar) -> [ThisDayHistory] {
        let todayParts = calendar.dateComponents([.year, .month, .day], from: today)
        guard let todayYear = todayParts.year,
              let todayMonth = todayParts.month,
              let todayDay = todayParts.day else { return [] }
        var byYear: [Int: [Entry]] = [:]
        for entry in entries {
            // 隐私 a（2026-12-20）：本体 fail-closed——暗格／上锁篇永不进
            // 那年今日（通知排程、小组件、回顾卡共用此入口，不靠调用方
            // 先滤；调用方已滤时此处为无操作）。
            guard entry.isContentVisible else { continue }
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            // 日记时区（2026-11-21 v20 §二）：月日归属按各篇自身时区；
            // “今天”仍走传入日历（调用方传查看设备日历）。
            let parts = entry.diaryCalendar.dateComponents([.year, .month, .day], from: date)
            // 2月29日篇在非闰年落到2月28日翻到，不再三年消失（08 R9）。
            let leapDayFallback = todayMonth == 2 && todayDay == 28
                && parts.month == 2 && parts.day == 29
                && calendar.range(of: .day, in: .month, for: today)?.count == 28
            guard let year = parts.year, year < todayYear,
                  (parts.month == todayMonth && parts.day == todayDay) || leapDayFallback else { continue }
            byYear[year, default: []].append(entry)
        }
        return byYear.keys.sorted(by: >).map { year in
            ThisDayHistory(year: year, entries: (byYear[year] ?? []).sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) })
        }
    }

    // MARK: - 记忆回访（原随机漫步，2026-12-14 Li 定改）

    /// 按日记年龄加权抽旧篇：权重 sqrt(min(年龄天数, 1095))，越久没翻
    /// 越容易被抽到，sqrt 压住最老篇霸榜；近 30 天的篇先排除（刚写的
    /// 不算回访），池里全是近篇时放宽到全池，不藏卡。excludingId 指定的
    /// 上一篇排除在外。不新增任何记录（无抽取历史落盘）。
    /// 候选为空时返回 nil，调用方保留当前卡片。
    static func memoryEntry(pool: [Entry], excludingId: String?, now: Date = Date()) -> Entry? {
        let candidates: [Entry]
        if let excluding = excludingId, !excluding.isEmpty {
            candidates = pool.filter { $0.id != excluding }
        } else {
            candidates = pool
        }
        // 未来篇不进回访池（导入未来日不冒充旧篇，08 R13）；
        // 无日期篇同样不进（年龄无从算），故先要求有日期再走统一截断。
        let pastCandidates = BearyReviewCutoff.entries(
            candidates.filter { $0.createdAt != nil }, now: now)
        guard !pastCandidates.isEmpty else { return nil }
        func ageDays(_ entry: Entry) -> Double {
            guard let createdAt = entry.createdAt else { return 0 }
            return now.timeIntervalSince(Date(millisecondsSince1970: createdAt)) / 86400 // beary-lint: allow —— 年龄权重换算，非日界判定
        }
        let old = pastCandidates.filter { ageDays($0) >= 30 }
        let weighted = old.isEmpty ? pastCandidates : old
        let weights = weighted.map { sqrt(max(min(ageDays($0), 1095), 1)) }
        let totalWeight = weights.reduce(0, +)
        guard totalWeight > 0 else { return weighted.first }
        var roll = Double.random(in: 0..<totalWeight)
        for (entry, weight) in zip(weighted, weights) {
            roll -= weight
            if roll < 0 { return entry }
        }
        return weighted.last
    }

    // MARK: - 年度回顾

    /// Shared live entrance projection. The latest countable diary selects the review
    /// calendar, while each diary retains its own calendar for year membership.
    static func yearReviewEntrance(countable: [Entry], isOwn: Bool, now: Date = Date()) -> AnnualReportFillLogic.Entrance? {
        // 未来篇不点亮入口、不进计数（11-N1，与年报胶囊同判据）；
        // 回顾日历也只看已发生篇，未来篇时区不平移季节判定。
        #if DEBUG && targetEnvironment(simulator)
        let now = BearyScreenshotSeed.annualInstant ?? now
        #endif
        let countable = BearyReviewCutoff.entries(countable, now: now)
        let calendar = reviewCalendar(entries: countable)
        return AnnualReportFillLogic.seasonalEntrance(now: now, calendar: calendar, isOwn: isOwn) { year in
            yearEntries(entries: countable, year: year, calendar: calendar).count
        }
    }

    /// 当年条目（按各篇自身时区算年，2026-11-21 v20 §二），createdAt 降序。
    /// 当年条目是年度回顾总篇数、最长连续与词汇指纹的共同源头。
    static func yearEntries(entries: [Entry], year: Int, calendar: Calendar) -> [Entry] {
        entries.filter { entry in
            guard let createdAt = entry.createdAt else { return false }
            let date = Date(millisecondsSince1970: createdAt)
            return entry.diaryCalendar.component(.year, from: date) == year
        }.sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
    }

    /// 每月正文总字数（年报趋势图用）：下标 0 = 1 月；字数剔内联记号，
    /// 标题不计；月份按各篇自身时区；calendar 参数保留签名兼容旧调用。
    static func monthlyChars(entries: [Entry], calendar: Calendar) -> [Int] {
        var monthlyChars = [Int](repeating: 0, count: 12)
        for entry in entries where !entry.isFaceLocked {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            if let month = entry.diaryCalendar.dateComponents([.month], from: date).month, (1...12).contains(month) {
                monthlyChars[month - 1] += BearyText.plainTextWithoutInlineTokens(entry.content ?? "").count
            }
        }
        return monthlyChars
    }

    /// 停用词（中文高频虚词 + 人称代词 + 时间副词骨架；只拦虚词，不拦实词——
    /// 「秋天」「路上」这类内容词不在表里）。
    static let stopwords: Set<String> = [
        "的", "了", "在", "是", "我", "和", "有", "就", "这", "那", "不", "也", "都", "还",
        "被", "对", "与", "或", "但", "而", "个", "为", "从", "到", "给", "让", "向", "用",
        "比", "跟", "及", "若", "如", "因", "所以", "然", "则", "且", "并", "却", "当",
        "会", "能", "可以", "要", "应", "着", "过", "得", "地", "之", "其", "所", "此",
        "些", "每", "各", "自己", "我们", "你们", "他们", "她", "他", "它", "怎么", "什么",
        "为什么", "时候", "今天", "明天", "昨天", "现在", "然后", "之后", "之前", "已经",
        "正在", "一起", "一点", "一些", "没有", "不是", "不要", "不能", "不会", "可是",
        "还是", "就是", "只有", "除了", "如果", "虽然", "尽管", "因为", "于是", "接着",
        "首先", "其次", "最后", "总共", "其实", "\u{771F}\u{7684}", "特别", "非常", "很", "太", "更", "最",
        "一个", "这个", "那个", "这里", "那里", "这样", "那样", "怎么", "什么", "谁",
        "哪", "吗", "吧", "呢", "啊", "呀", "哦", "嗯", "哈哈",
        // 英文高频功能词（小写形，判定前先折叠大小写）：只拦虚词，
        // May/Will 等可作实词/人名者不拦。
        "the", "and", "for", "with", "that", "this", "from", "have", "has",
        "had", "was", "were", "are", "but", "not", "you", "your", "yours",
        "she", "her", "hers", "him", "his", "they", "them", "their",
        "what", "when", "where", "which", "who", "whom", "how", "all",
        "any", "can", "could", "would", "should", "just", "than",
        "then", "there", "here", "into", "over", "under", "about", "after",
        "before", "because", "very", "too", "also", "only", "more", "most",
        "some", "such", "own", "same", "once", "again", "out", "off",
    ]

    // MARK: - 词汇指纹

    /// 词汇指纹单条：月份分布按「篇数」计（同一篇内词出现多次，当月只计 1 篇），
    /// 故 12 个月篇数之和恒等于 docCount；该不变量由构造方式保证（见 wordprint）。
    struct WordprintItem {
        var word: String
        var docCount: Int
        var totalCount: Int
        var monthDocCounts: [Int: Int]
    }

    struct Wordprint {
        var year: Int
        var entryCount: Int
        var items: [WordprintItem]
    }

    /// 有词条目的年份（降序）：只取年份数字，不算任何一年的词表——
    /// 看当年不触发旧年重算；切到旧年时只算旧年那一张。
    /// 年份按各篇自身时区算（2026-11-21 v20 §二）；传入 calendar 不再用于归属。
    static func availableYears(entries: [Entry], isOwn: Bool, calendar: Calendar, now: Date = Date()) -> [Int] {
        var years = Set<Int>()
        // 未来年不进年份切换器（11-N1）：只有未来篇的年份不出现，
        // 今年只有未来篇时今年也不出现，与入口计数同口径。
        for entry in BearyReviewCutoff.entries(countableEntries(entries, isOwn: isOwn), now: now) {
            guard let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            years.insert(entry.diaryCalendar.component(.year, from: date))
        }
        return years.sorted(by: >)
    }

    /// 词汇指纹：只算指定 year 一年，排序按出现篇数降序（不是总次数），
    /// 平手时总次数降序、再按首次出现顺序；默认取前 15（任务书 10-20 的中值），
    /// 紧凑版调用方再取前 4。分词与过滤口径沿用批 D 常出现的词：当年正文走
    /// 系统 NLTokenizer（zh-Hans，词单位），过滤停用词 / 标点 / 单字 / 纯数字 /
    /// emoji（见 isCountableWord）；同一篇内重复按实际次数计入总次数，
    /// 出现篇数与月份分布按篇计（每篇每词每月各计 1 次）。
    /// fail-closed：入参即使是未过滤的全量语料，本函数也先走 visibleEntries
    /// 再过滤一次；无 createdAt 的条目无法归属年份，不计入。
    /// 不新增写库：纯内存计算，调用方传入的已是内存语料；切年份只重算当选年份。
    /// 注意：NLTokenizer 是设备端分词，无网络、无新依赖；分词质量以系统为准，
    /// 不自写二元切分（自写切分会把「秋天」切成「秋」「天」或拼出不存在的词）。
    /// 批 D 的 frequentWords（仅总次数、无篇数、无月份、无他人过滤）已被本函数
    /// 取代：其唯一调用方年报首屏已改走本函数，故直接删除，不留两套词表。
    static func wordprint(entries: [Entry], year: Int, isOwn: Bool, limit: Int = 15, calendar: Calendar) -> Wordprint {
        let visible = visibleEntries(entries, isOwn: isOwn)
        let yearEntriesValue = yearEntries(entries: visible, year: year, calendar: calendar)
        var totalCounts: [String: Int] = [:]
        var docCounts: [String: Int] = [:]
        var monthDocCounts: [String: [Int: Int]] = [:]
        var firstSeen: [String: Int] = [:]
        var lastSeen: [String: Int] = [:]
        var order = 0
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        for entry in yearEntriesValue {
            guard let content = entry.content, !content.isEmpty,
                  let createdAt = entry.createdAt else { continue }
            let date = Date(millisecondsSince1970: createdAt)
            // 词汇指纹月份按篇时区（2026-11-21 v20 §二）。
            let month = entry.diaryCalendar.component(.month, from: date)
            var entryCounts: [String: Int] = [:]
            // 先剔 [mood:]/[gif:] 等内联记号再分词（08 R10）。
            let plain = BearyText.plainTextWithoutInlineTokens(content)
            tokenizer.string = plain
            tokenizer.enumerateTokens(in: plain.startIndex..<plain.endIndex) { range, _ in
                let rawToken = String(plain[range])
                // 纯 ASCII 词折叠大小写再计（The/the 同词）；中文不变。
                let token = rawToken.allSatisfy({ $0.isASCII }) ? rawToken.lowercased() : rawToken
                order += 1
                guard isCountableWord(token) else { return true }
                if firstSeen[token] == nil { firstSeen[token] = order }
                lastSeen[token] = order
                entryCounts[token, default: 0] += 1
                return true
            }
            for (word, count) in entryCounts {
                totalCounts[word, default: 0] += count
                docCounts[word, default: 0] += 1
                var months = monthDocCounts[word] ?? [:]
                months[month, default: 0] += 1
                monthDocCounts[word] = months
            }
        }
        let effectiveLimit = max(0, limit)
        let items = docCounts.map { (word: $0.key, docCount: $0.value, totalCount: totalCounts[$0.key] ?? 0, months: monthDocCounts[$0.key] ?? [:]) }.sorted {
            if $0.docCount != $1.docCount { return $0.docCount > $1.docCount }
            if $0.totalCount != $1.totalCount { return $0.totalCount > $1.totalCount }
            // 平手取最近出现（R3-17-N01），不再旧词霸榜。
            return (lastSeen[$0.word] ?? 0) > (lastSeen[$1.word] ?? 0)
        }.prefix(effectiveLimit).map {
            WordprintItem(word: $0.word, docCount: $0.docCount, totalCount: $0.totalCount, monthDocCounts: $0.months)
        }
        return Wordprint(year: year, entryCount: yearEntries(entries: countableEntries(entries, isOwn: isOwn), year: year, calendar: calendar).count, items: items)
    }

    /// 可计词：长度 ≥2 字符；全部 scalar 为字母（CJK 与拉丁字母均属字母，
    /// 标点 / 数字 / emoji / 空白至此已排除）；不在停用词表里。
    private static func isCountableWord(_ token: String) -> Bool {
        guard token.count >= 2 else { return false }
        guard !stopwords.contains(token) else { return false }
        for scalar in token.unicodeScalars {
            guard CharacterSet.letters.contains(scalar) else { return false }
        }
        return true
    }

    // MARK: - 词汇指纹后台计算与缓存
    //
    // 问题：wordprint() 逐篇跑 NLTokenizer，调用方（个人页 renderStats、
    // 年报 renderSelectedYear）都在主线程；日记多时进个人页 / 切年份会
    // 卡住界面。本节只动线程与缓存，同步 wordprint() 一字不动——口径、
    // 排序、文案的唯一事实来源仍是它；后台算的是同一个函数、同一输入
    // 顺序，故结果与同步计算完全一致。
    // 缓存键 = 账号 + 年份 + limit + isOwn + 语料指纹。服务端没有给这份
    // 内存语料下发数据版本号，故指纹即数据版本：取影响结果的全部字段
    // （按计算顺序排列的当年可见条目的 id / createdAt / 正文 / 可见性
    // 字段），增删改篇、可见性翻转都会换键；切号、切年本来
    // 就换键。指纹只做 Hasher 哈希，不存正文、不写库、不落盘。
    // 完成回调一律回主线程；缓存命中时同步回调（调用方在主线程时即
    // 本次渲染内回填，无闪烁）。调用方另以代次号 + 年份丢弃过期回调——
    // 本层不替调用方判定“当前年份 / 当前账号”，因为本层不知道界面状态。

    private static let wordprintQueue = DispatchQueue(label: "com.beary.wordprint", qos: .userInitiated)
    private static let wordprintCacheLock = NSLock()
    private static var wordprintCache: [WordprintCacheKey: Wordprint] = [:]
    private static var wordprintCacheOrder: [WordprintCacheKey] = []
    private static let wordprintCacheLimit = 16

    struct WordprintCacheKey: Hashable {
        var accountKey: String
        var year: Int
        var limit: Int
        var isOwn: Bool
        var fingerprint: Int
    }

    /// 语料指纹：与 wordprint() 内部完全相同的过滤顺序
    /// （visibleEntries → yearEntries），只喂影响结果的字段；时区也喂入，
    /// 设备时区变化导致年份归属变化时同样换键。
    static func wordprintFingerprint(entries: [Entry], year: Int, isOwn: Bool, calendar: Calendar) -> Int {
        var hasher = Hasher()
        hasher.combine(calendar.timeZone.identifier)
        let yearEntriesValue = yearEntries(entries: visibleEntries(entries, isOwn: isOwn), year: year, calendar: calendar)
        hasher.combine(yearEntriesValue.count)
        for entry in yearEntriesValue {
            hasher.combine(entry.id)
            hasher.combine(entry.createdAt)
            hasher.combine(entry.content)
            hasher.combine(entry.isPublic)
            hasher.combine(entry.placeholder)
            hasher.combine(entry.isFaceLocked)
            hasher.combine(entry.isArchived)
            hasher.combine(entry.tzName)
        }
        return hasher.finalize()
    }

    /// 后台算 wordprint：指纹与缓存查键都在后台队列，命中 / 未命中一律
    /// 回主线程回调。调用方必须在回调里凭自己的代次号与年份复核“仍是
    /// 当前请求”，过期结果一律丢弃。缓存键字段（accountKey / 年 /
    /// limit / isOwn / 指纹）与失效语义与同步版一字不差。
    static func wordprintAsync(
        accountKey: String,
        entries: [Entry],
        year: Int,
        isOwn: Bool,
        limit: Int = 15,
        calendar: Calendar,
        completion: @escaping (Wordprint) -> Void
    ) {
        // 12：指纹遍历（逐篇哈希）不再在主线程同步做——连同缓存查键一起
        // 进后台队列；键组成与失效语义不变，只是回填改为一律异步回主线程
        // （调用方本就按异步回调守卫代次与年份）。entries 是值类型数组，
        // 闭包捕获即快照，后台只读快照，调用方后续改动不影响本次计算。
        wordprintQueue.async {
            let key = WordprintCacheKey(
                accountKey: accountKey,
                year: year,
                limit: limit,
                isOwn: isOwn,
                fingerprint: wordprintFingerprint(entries: entries, year: year, isOwn: isOwn, calendar: calendar)
            )
            wordprintCacheLock.lock()
            let cached = wordprintCache[key]
            wordprintCacheLock.unlock()
            if let cached = cached {
                DispatchQueue.main.async {
                    completion(cached)
                }
                return
            }
            // Entry 是值类型、wordprint 内 tokenizer 现建现用不共享，
            // 后台只读语料，故跨线程安全；结果同样是值类型。
            let value = wordprint(entries: entries, year: year, isOwn: isOwn, limit: limit, calendar: calendar)
            wordprintCacheLock.lock()
            if wordprintCache[key] == nil {
                wordprintCacheOrder.append(key)
                if wordprintCacheOrder.count > wordprintCacheLimit {
                    let evicted = wordprintCacheOrder.removeFirst()
                    wordprintCache.removeValue(forKey: evicted)
                }
            }
            wordprintCache[key] = value
            wordprintCacheLock.unlock()
            DispatchQueue.main.async {
                completion(value)
            }
        }
    }

    // MARK: - 写作统计后台计算与缓存（审计 08，与词汇指纹同款口径）
    //
    // 问题：renderStats 在主线程同步调 writingStats()，逐篇 reduce 算字符数
    // ＋ 2 小时桶／心情／天气／写作节奏，日记多时进个人页会卡住界面。本节只动
    // 线程与缓存，同步 writingStats() 一字不动——口径的唯一事实来源仍是它；
    // 后台算的是同一个函数、同一输入顺序，故结果与同步计算完全一致。
    // 缓存键 = 账号 + isOwn + 当日起点 + 语料指纹。指纹喂影响结果的全部字段
    // （可见条目的 id / createdAt / 正文 / 心情 / 天气 / 可见性字段）：内容改、
    // 可见性翻转、删篇、恢复都会换键。写作节奏依赖“今天”，故键内另含当日起点，
    // 跨天后旧缓存不再命中。指纹只做 Hasher 哈希，不存正文、不写库、不落盘。
    // 完成回调一律回主线程；缓存命中时同步回调（调用方在主线程时即本次渲染
    // 内回填，无闪烁）。调用方另以代次号丢弃过期回调——本层不替调用方判定
    // “当前账号”，因为本层不知道界面状态。

    private static let writingStatsQueue = DispatchQueue(label: "com.beary.writingstats", qos: .userInitiated)
    private static let writingStatsCacheLock = NSLock()
    private static var writingStatsCache: [WritingStatsCacheKey: WritingStats] = [:]
    private static var writingStatsCacheOrder: [WritingStatsCacheKey] = []
    private static let writingStatsCacheLimit = 16

    struct WritingStatsCacheKey: Hashable {
        var accountKey: String
        var isOwn: Bool
        var dayStart: Date
        var fingerprint: Int
    }

    /// 语料指纹：只喂 writingStats() 读到的字段与可见性字段；点赞／收藏
    /// 字段不喂入（见上）。时区也喂入，设备时区变化导致时段桶／连续天数
    /// 归属变化时同样换键。调用方传入的已是可见语料（renderStats 的 visible），
    /// 故此处不再重复 visibleEntries 过滤。
    static func writingStatsFingerprint(entries: [Entry], calendar: Calendar, now: Date = Date()) -> Int {
        var hasher = Hasher()
        hasher.combine(calendar.timeZone.identifier)
        hasher.combine(entries.count)
        for entry in entries {
            hasher.combine(entry.id)
            hasher.combine(entry.createdAt)
            // 未来截断态进指纹（11-N1）：未来篇跨过 now 后换键，
            // 不被同日缓存挡住继续少算。
            hasher.combine(BearyReviewCutoff.includes(entry, now: now))
            hasher.combine(entry.content)
            hasher.combine(entry.weather)
            hasher.combine(entry.isPublic)
            hasher.combine(entry.visibility)
            hasher.combine(entry.placeholder)
            hasher.combine(entry.isFaceLocked)
            hasher.combine(entry.isArchived)
            hasher.combine(entry.tzName)
        }
        return hasher.finalize()
    }

    /// 在后台计算指纹、查询缓存和统计，完成后一律回主线程。
    /// 调用方必须在回调里凭自己的代次号复核
    /// “仍是当前请求”，过期结果一律丢弃。
    static func writingStatsAsync(
        accountKey: String,
        entries: [Entry],
        isOwn: Bool,
        calendar: Calendar,
        now: Date = Date(),
        completion: @escaping (WritingStats) -> Void
    ) {
        // Fingerprinting visits all diary text; it belongs on the same worker queue
        // as the aggregate, including cache hits.
        writingStatsQueue.async {
            let key = WritingStatsCacheKey(
                accountKey: accountKey,
                isOwn: isOwn,
                dayStart: calendar.startOfDay(for: now),
                fingerprint: writingStatsFingerprint(entries: entries, calendar: calendar, now: now)
            )
            writingStatsCacheLock.lock()
            let cached = writingStatsCache[key]
            writingStatsCacheLock.unlock()
            if let cached = cached {
                DispatchQueue.main.async { completion(cached) }
                return
            }
            let value = writingStats(entries: entries, now: now, calendar: calendar)
            writingStatsCacheLock.lock()
            if writingStatsCache[key] == nil {
                writingStatsCacheOrder.append(key)
                if writingStatsCacheOrder.count > writingStatsCacheLimit {
                    let evicted = writingStatsCacheOrder.removeFirst()
                    writingStatsCache.removeValue(forKey: evicted)
                }
            }
            writingStatsCache[key] = value
            writingStatsCacheLock.unlock()
            DispatchQueue.main.async {
                completion(value)
            }
        }
    }
}

/// 月柱点选容器：读屏双击（accessibilityActivate）与手势点选走同一 selectMonth(_:)，
/// 不另写业务逻辑（审计 ①-P1）。
private final class BearyMonthColumnView: UIStackView {
    var onActivate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

/// 每月字数趋势图（纯 UIView，不引图表库；复用心情条形的 orange/surface2 配色）。
/// 12 根柱按当月正文总字数归一（最高月 = 满高），柱顶标当月字数，柱下标月份；
/// 颜色全走 BearyColors 动态色，深浅切换自动跟走。
final class BearyMonthlyCharsChartView: UIView {
    private var selectedMonth: Int?
    private var monthValueLabels: [(month: Int, label: UILabel)] = []
    private var monthValues: [Int] = []
    /// 选中月完整数值行（图表上方，titleRow 内；无选中月时隐藏）。
    private var selectedValueLabel: UILabel?

    private var monthColumns: [UIStackView] = []
    /// 点选浮层（点选／读屏激活时显示选中月完整数值）；点另一月移动、点浮层本身关闭、重建图表时移除。
    private var valuePopover: UIView?
    private var popoverMonth: Int?
    /// 上次按实宽判定的窄屏状态；只在宽窄翻转时重刷柱顶数字，避免 layoutSubviews 里反复写 text。
    private var lastNarrowState: Bool?

    /// 柱顶数值文案：仅选中月显示完整数字；其余过万简写（1.2万），万以下完整。
    /// 峰值月不再在柱顶写完整数——选中月的完整数值见图表上方独立行。
    /// 本支不改这条规则，只决定柱顶常显“显／不显”（见 displayValueText）。
    private func monthValueText(month: Int, value: Int, maxValue: Int) -> String {
        if month == selectedMonth { return "\(value)" }
        if value >= 10000 {
            let text = String(format: "%.1f", Double(value) / 10000.0)
            let compact = text.hasSuffix(".0") ? String(text.dropLast(2)) : text
            return String(format: NSLocalizedString("year_review.compact_ten_thousand", comment: ""), compact)
        }
        return "\(value)"
    }

    /// 窄屏判定：12 列 fillEqually、间距 2，列宽 = (总宽 − 11×2) / 12；
    /// 6 位完整数 11pt 约 40pt，列宽 < 34pt 时常显数字会超列宽。
    private func isNarrowChart() -> Bool {
        guard bounds.width > 0 else { return false }
        return (bounds.width - 11 * 2) / 12 < 34
    }

    /// 柱顶常显文案：窄屏默认只留选中月与峰值月，其余留空（定高占位，柱形高度不动）；
    /// 完整数值走点选浮层（showValuePopover）与读屏 label。宽屏沿用现行全部常显。
    private func displayValueText(month: Int, value: Int, maxValue: Int) -> String {
        if isNarrowChart(), month != selectedMonth, !(maxValue > 0 && value == maxValue) { return "" }
        return monthValueText(month: month, value: value, maxValue: maxValue)
    }

    private func refreshMonthValueTexts() {
        let maxValue = monthValues.max() ?? 0
        for (month, label) in monthValueLabels {
            let value = month <= monthValues.count ? monthValues[month - 1] : 0
            label.text = displayValueText(month: month, value: value, maxValue: maxValue)
        }
        // R7-5：选中月的完整数值移到图表上方独立行显示。
        if let selected = selectedMonth, selected >= 1, selected <= monthValues.count {
            selectedValueLabel?.text = String(format: NSLocalizedString("year_review.month_chars", comment: ""), "\(selected)", "\(monthValues[selected - 1])")
            selectedValueLabel?.isHidden = false
        } else {
            selectedValueLabel?.isHidden = true
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let narrow = isNarrowChart()
        if lastNarrowState != narrow {
            lastNarrowState = narrow
            refreshMonthValueTexts()
        }
    }

    /// 月柱点选唯一入口：手势（monthColumnTapped）与读屏激活（BearyMonthColumnView
    /// .accessibilityActivate）共用，不另写业务逻辑（审计 ①-P1）。
    private func selectMonth(_ month: Int) {
        guard month >= 1, month <= 12 else { return }
        selectedMonth = month
        refreshMonthValueTexts()
        showValuePopover(for: month)
    }

    @objc private func monthColumnTapped(_ sender: UITapGestureRecognizer) {
        guard let month = sender.view?.tag else { return }
        selectMonth(month)
    }

    /// 点选浮层：选中月完整数值，numberFont 13pt 半粗（审计 ② 的可展开数值展示）；
    /// 浮层锚在选中月柱顶上方、横向夹在图表内，读屏激活时同步播报完整数值。
    private func showValuePopover(for month: Int) {
        guard month >= 1, month <= monthColumns.count, month <= monthValues.count else { return }
        let value = monthValues[month - 1]
        dismissValuePopover()
        let bubble = UIView()
        bubble.backgroundColor = BearyColors.surface3
        bubble.layer.cornerRadius = BearyCorners.small
        bubble.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.font = BearyDynamicType.numberFont()
        label.textColor = BearyColors.ink
        label.text = String(format: NSLocalizedString("year_review.month_chars", comment: ""), "\(month)", "\(value)")
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: BearySpace.compactInset),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -BearySpace.compactInset),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -4),
        ])
        bubble.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(valuePopoverTapped)))
        addSubview(bubble)
        let column = monthColumns[month - 1]
        NSLayoutConstraint.activate([
            bubble.bottomAnchor.constraint(equalTo: column.topAnchor, constant: -4),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            bubble.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        let centerX = bubble.centerXAnchor.constraint(equalTo: column.centerXAnchor)
        centerX.priority = .defaultHigh
        centerX.isActive = true
        valuePopover = bubble
        popoverMonth = month
        UIAccessibility.post(notification: .announcement, argument: String(format: NSLocalizedString("year_review.month_chars_announcement", comment: ""), "\(month)", "\(value)"))
    }

    @objc private func valuePopoverTapped() {
        dismissValuePopover()
    }

    private func dismissValuePopover() {
        valuePopover?.removeFromSuperview()
        valuePopover = nil
        popoverMonth = nil
    }

    func configure(monthlyChars: [Int]) {
        for view in subviews { view.removeFromSuperview() }
        selectedMonth = nil
        monthValueLabels = []
        monthColumns = []
        valuePopover = nil
        popoverMonth = nil
        lastNarrowState = nil
        monthValues = monthlyChars
        let maxValue = monthlyChars.max() ?? 0
        let titleRow = UIStackView()
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.sm
        titleRow.alignment = .center
        let maxLabel = UILabel()
        // 「最高 N 字」走 captionFont（13 regular scaled，审计 ②）。
        maxLabel.font = BearyDynamicType.captionFont()
        maxLabel.adjustsFontForContentSizeCategory = true
        maxLabel.textColor = BearyColors.gray
        maxLabel.text = maxValue > 0 ? String(format: NSLocalizedString("year_review.chart_max", comment: ""), "\(maxValue)") : NSLocalizedString("year_review.chart_empty", comment: "")
        titleRow.addArrangedSubview(maxLabel)
        // R7-5：选中月完整数值行（与最高字同款 13pt 灰字），无选中月时隐藏。
        let selectedLabel = UILabel()
        selectedLabel.font = BearyDynamicType.captionFont()
        selectedLabel.adjustsFontForContentSizeCategory = true
        selectedLabel.textColor = BearyColors.gray
        selectedLabel.isHidden = true
        selectedValueLabel = selectedLabel
        titleRow.addArrangedSubview(selectedLabel)
        let columns = UIStackView()
        columns.axis = .horizontal
        columns.spacing = 2 // beary-lint: allow — 12 列几何间距，无 token 值；改 4 会改列宽与窄屏判定
        columns.distribution = .fillEqually
        columns.alignment = .bottom
        for month in 1...12 {
            let value = month <= monthlyChars.count ? monthlyChars[month - 1] : 0
            let column = BearyMonthColumnView()
            column.axis = .vertical
            column.spacing = BearySpace.xs
            column.alignment = .center
            column.isUserInteractionEnabled = true
            column.tag = month
            column.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(monthColumnTapped(_:))))
            // 读屏双击与手势点选走同一 selectMonth(_:)（审计 ①-P1）；浮层内有完整数值。
            column.onActivate = { [weak self] in self?.selectMonth(month) }
            column.isAccessibilityElement = true
            column.accessibilityLabel = String(format: NSLocalizedString("year_review.month_chars_announcement", comment: ""), "\(month)", "\(value)")
            column.accessibilityHint = NSLocalizedString("year_review.chart_hint", comment: "")
            column.accessibilityTraits = .button
            let valueLabel = UILabel()
            // 12 列固定宽，柱顶数字走等宽数字入口（tabularDigitsFont，11pt，
            // 核心字阶最小档）：仅选中月显完整数，其余过万简写（见
            // monthValueText）。完整数值走点选浮层（见 showValuePopover）；
            // 窄屏默认只留选中月与峰值月（见 displayValueText）。单行定高，
            // 窄屏留空时不顶柱形；缩字只作极端字号下收进柱宽的兜底，
            // 下限 0.75（有效字号不低于约 8.25pt）。
            valueLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 11)
            valueLabel.adjustsFontForContentSizeCategory = true
            valueLabel.numberOfLines = 1
            valueLabel.adjustsFontSizeToFitWidth = true
            valueLabel.minimumScaleFactor = 0.75
            valueLabel.textAlignment = .center
            valueLabel.textColor = BearyColors.gray
            valueLabel.text = displayValueText(month: month, value: value, maxValue: maxValue)
            valueLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: valueLabel.font.lineHeight).isActive = true
            monthValueLabels.append((month, valueLabel))
            let track = UIView()
            track.backgroundColor = BearyColors.surface2
            track.layer.cornerRadius = 2 // beary-lint: allow（微元素小角，视觉与原 3pt 几乎一致）
            track.clipsToBounds = true
            track.heightAnchor.constraint(equalToConstant: 110).isActive = true
            let fill = UIView()
            fill.translatesAutoresizingMaskIntoConstraints = false
            fill.backgroundColor = BearyColors.orange
            track.addSubview(fill)
            let fillHeight = maxValue > 0 ? CGFloat(value) / CGFloat(maxValue) * 110 : 0
            NSLayoutConstraint.activate([
                fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                fill.trailingAnchor.constraint(equalTo: track.trailingAnchor),
                fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
                fill.heightAnchor.constraint(equalToConstant: fillHeight),
            ])
            let monthLabel = UILabel()
            // 月份走 captionFont（13pt scaled）；列宽有限时缩字只作兜底，
            // 下限 0.85，不裁字。
            monthLabel.font = BearyDynamicType.captionFont()
            monthLabel.adjustsFontForContentSizeCategory = true
            monthLabel.numberOfLines = 1
            monthLabel.adjustsFontSizeToFitWidth = true
            monthLabel.minimumScaleFactor = 0.85
            monthLabel.textAlignment = .center
            monthLabel.textColor = BearyColors.gray
            monthLabel.text = String(format: NSLocalizedString("year_review.month_label", comment: ""), "\(month)")
            column.addArrangedSubview(valueLabel)
            column.addArrangedSubview(track)
            column.addArrangedSubview(monthLabel)
            track.widthAnchor.constraint(equalTo: column.widthAnchor, multiplier: 0.6).isActive = true
            columns.addArrangedSubview(column)
            monthColumns.append(column)
        }
        let stack = UIStackView(arrangedSubviews: [titleRow, columns])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.md
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        isAccessibilityElement = false
        accessibilityLabel = String(format: NSLocalizedString("year_review.chart_accessibility", comment: ""), "\(maxValue)")
    }
}


// MARK: - 年度回顾页（点年度回顾入口后呈现；2026-11-23 Li 定恢复每月字数趋势：四项＋页脚）
//
// 只本人可见（入口卡只本人渲染，故本页不可达他人态）。内容全部来自调用方
// 传入的当年可见条目，不拉新接口：总篇数 / 最长连续 / 每月字数趋势 / 常出现的词。
// 无词时词一节整节省略（不留空标题）。

// MARK: - 年度回顾页（词汇指纹为主视觉）
//
// 可达性：只本人可达——本人经年度回顾入口卡或写作统计卡（点整卡进本页），
// 他人页模块组不渲染（#112），本页不可达他人态。传入的都是调用方已按
// visibleEntries 过滤的语料，本页再以 filteredEntries（构造时过滤一次）
// + wordprint 内部过滤一次兜底。
// 每年一张：年份选择器只列有词条目的年份（availableYears），切年份时
// renderSelectedYear 先清空动态栈再重建——旧年词行绝不残留到新年；
// 每次只算当选年份。同一次打开内切回看过的年份，聚合结果取缓存、
// 阅读位置恢复到上次离开处；年份选择器固定在顶部，不随内容滚动；
// 首次进入另一年摘要按切换方向短距移入，词行后到时单独淡入并保住锚点。
// 词汇指纹走后台算 + 内存缓存（键 = 账号 / 年份 /
// 语料指纹，不写库）：其余各节同步建好立即呈现，词行算完后插回栈顶，
// 顺序与同步版最终一致；快速连点年份时旧年结果凭代次丢弃。
// 无词时指纹一节整节省略（不留空标题），但口径徽标行仍单独出现。

final class BearyYearReviewViewController: UIViewController {

    /// 回顾口径日历：最新一篇时区（无日记用设备时区），见 reviewCalendar。
    private var reviewCalendar: Calendar {
        BearyProfilePersonalLogic.reviewCalendar(entries: filteredEntries)
    }

    private let filteredEntries: [Entry]
    private let isOwnFlag: Bool
    private let availableYearValues: [Int]
    private var selectedYear: Int
    /// 按年聚合结果缓存（同一次打开内有效）：摘要文案／每月字数趋势只算一次，
    /// 切回看过的年份直接复用，不再从 filteredEntries 重算。
    /// 词汇指纹不另造缓存——它已有静态缓存（上限 16，按年＋指纹查）。
    private struct YearReviewAggregate {
        let summaryText: String
        let monthlyChars: [Int]
    }
    private var yearAggregateCache: [Int: YearReviewAggregate] = [:]
    /// 各年上次的阅读位置（contentOffset.y）：切年时保存离开的年份，
    /// 切回时恢复；首次进入的年份无记录，回到顶部。
    private var yearScrollOffsets: [Int: CGFloat] = [:]
    /// 本次渲染已恢复到的偏移（nil = 本次渲染尚未恢复）：词汇指纹
    /// 后到回调凭此判断恢复是否已跑过、用户是否已滚动。wordprintAsync
    /// 命中缓存也是 main.async 回调，没有“同步插回”；恢复总在回调前
    /// 跑过，nil 只作防御（此时按当前偏移判断顶部场景）。
    private var yearRestoreAppliedOffset: CGFloat?
    /// 词汇指纹在途代次：renderSelectedYear 每调一次即 +1；过期回调
    /// （旧年 / 旧语料）到达时凭此丢弃，最终只留最后选中的年份。
    private var wordprintRequest = 0
    /// 入场中暂存的词汇指纹：回调若在弹窗升起途中到达（isBeingPresented），
    /// 先存下、不立即插回——插回动画（布局从零帧展开）会跟升起动画撞上，
    /// 词行看起来从左滑入；等 viewDidAppear 再按代次／年份复核后插回，
    /// 那时弹窗已落定，词行只淡入、下方内容平滑下移。
    private var pendingWordprint: (value: BearyProfilePersonalLogic.Wordprint, request: Int)?
    /// 词汇指纹缓存的账号键：语料作者 id；取不到时退 isOwn 口径。
    /// 账号键只是纵深防御——语料指纹（篇 id + 正文）本身已区分不同
    /// 作者的语料，跨号串结果还须指纹也撞上才可能发生。
    private var wordprintAccountKey: String {
        if !filteredEntries.isEmpty {
            return "local"
        }
        return "own:unknown"
    }

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.wordprintTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        return label
    }()

    private let yearLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.titleBoldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        return label
    }()

    // Hit44：两钮已有 44×44 约束，point(inside:) 不再外扩（零行为变化）；类型统一为 Hit44 以防约束日后收窄。
    private lazy var prevYearButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_arrow_left", pointSize: 16), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = NSLocalizedString("profile.year_review.previous_year_accessibility", comment: "")
        buttonValue.addTarget(self, action: #selector(prevYearTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private lazy var nextYearButton: BearyHit44Button = {
        let buttonValue = BearyHit44Button(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_arrow_right", pointSize: 16), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = NSLocalizedString("profile.year_review.next_year_accessibility", comment: "")
        buttonValue.addTarget(self, action: #selector(nextYearTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let pickerRow: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = BearySpace.sm
        stack.alignment = .center
        return stack
    }()

    private let dynamicStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.xxl
        return stack
    }()

    /// 年份选择器固定头（标题＋年份行）：直接挂在 view 上，不随内容滚动；
    /// 内容滚动视图顶边改锚到它底部，内容再长选择器也不被顶走。
    private let yearHeaderStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 20 // beary-lint: allow（年份头内部标题→选择器密度，非组间距，保留现行值）
        return stack
    }()

    /// 内容滚动视图：提为属性，供切年保存／恢复各年阅读位置用。
    private let contentScrollView: UIScrollView = {
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        return scrollView
    }()

    private let wordprintView = BearyWordprintView(mode: .hero)

    init(year: Int, allEntries: [Entry], isOwn: Bool) {
        self.filteredEntries = BearyProfilePersonalLogic.visibleEntries(allEntries, isOwn: isOwn)
        self.isOwnFlag = isOwn
        let years = BearyProfilePersonalLogic.availableYears(entries: allEntries, isOwn: isOwn, calendar: BearyProfilePersonalLogic.reviewCalendar(entries: allEntries))
        self.availableYearValues = years
        self.selectedYear = years.contains(year) ? year : (years.first ?? year)
        super.init(nibName: nil, bundle: nil)
        wordprintView.onSelect = { [weak self] item in
            self?.presentWordDetail(item: item)
        }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        // 返回按钮统一（第 3 组）：全屏页左上角左箭头——此前是右上角叉叉，
        // 现改 icon_back 24pt 墨色、44×44、左＝安全区＋16、顶＝安全区顶。
        let backButton = BearyGlassButton.navCircle(type: .system)
        backButton.translatesAutoresizingMaskIntoConstraints = false
        backButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        backButton.tintColor = BearyColors.ink
        backButton.accessibilityLabel = NSLocalizedString("year_review.back", comment: "")
        backButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        backButton.bearyAddPressFeedback()
        view.addSubview(backButton)

        view.addSubview(contentScrollView)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.xxl
        contentScrollView.addSubview(stack)
        // 年份选择器固定头：标题＋年份行挂 view 上、不进滚动栈；
        // 滚动视图顶边锚到头底部，首屏视觉位置与原来一致（标题仍在安全区 +56）。
        view.addSubview(yearHeaderStack)
        yearHeaderStack.addArrangedSubview(titleLabel)
        yearHeaderStack.addArrangedSubview(pickerRow)
        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            backButton.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            backButton.widthAnchor.constraint(equalToConstant: 44),
            backButton.heightAnchor.constraint(equalToConstant: 44),
            yearHeaderStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 56),
            yearHeaderStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            yearHeaderStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            contentScrollView.topAnchor.constraint(equalTo: yearHeaderStack.bottomAnchor, constant: 20),
            contentScrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            contentScrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentScrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            stack.topAnchor.constraint(equalTo: contentScrollView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: contentScrollView.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: contentScrollView.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: contentScrollView.bottomAnchor, constant: -32),
            stack.widthAnchor.constraint(equalTo: contentScrollView.widthAnchor, constant: -32),
        ])

        let calendarIconView = UIImageView(image: BearyIconImages.image(named: "icon_calendar", pointSize: 16))
        calendarIconView.translatesAutoresizingMaskIntoConstraints = false
        calendarIconView.contentMode = .scaleAspectFit
        calendarIconView.tintColor = BearyColors.gray
        pickerRow.addArrangedSubview(calendarIconView)
        pickerRow.addArrangedSubview(yearLabel)
        let pickerSpacer = UIView()
        pickerSpacer.translatesAutoresizingMaskIntoConstraints = false
        pickerRow.addArrangedSubview(pickerSpacer)
        pickerRow.addArrangedSubview(prevYearButton)
        pickerRow.addArrangedSubview(nextYearButton)
        NSLayoutConstraint.activate([
            calendarIconView.widthAnchor.constraint(equalToConstant: 16),
            calendarIconView.heightAnchor.constraint(equalToConstant: 16),
            prevYearButton.widthAnchor.constraint(equalToConstant: 44),
            prevYearButton.heightAnchor.constraint(equalToConstant: 44),
            nextYearButton.widthAnchor.constraint(equalToConstant: 44),
            nextYearButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        stack.addArrangedSubview(dynamicStack)
        renderSelectedYear()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 入场中暂存的词行到此才插回：弹窗已落定，插回动画不再跟升起撞。
        // 代次／年份复核一次——升起途中用户若切了年，旧值直接丢弃。
        guard let pending = pendingWordprint, view.window != nil else {
            pendingWordprint = nil
            return
        }
        pendingWordprint = nil
        guard pending.request == wordprintRequest,
              pending.value.year == selectedYear else { return }
        insertWordprint(pending.value)
    }

    /// 当年聚合计算（摘要文案／每月字数趋势）：纯计算，
    /// 结果进 yearAggregateCache，同一次打开内切回该年直接复用。
    private func yearAggregate(for yearEntriesValue: [Entry], year: Int, calendar: Calendar) -> YearReviewAggregate {
        // 总篇数 / 最长连续（当年）。
        var writtenDays = Set<Date>()
        for entry in yearEntriesValue {
            if let createdAt = entry.createdAt,
               let dayStart = BearyProfilePersonalLogic.startOfDay(for: createdAt, calendar: calendar) {
                writtenDays.insert(dayStart)
            }
        }
        let longest = BearyProfilePersonalLogic.longestStreak(writtenDays: writtenDays, calendar: calendar)
        let summary = String(format: NSLocalizedString("year_review.mini.summary", comment: ""), year, yearEntriesValue.count, longest)
        return YearReviewAggregate(
            summaryText: summary,
            monthlyChars: BearyProfilePersonalLogic.monthlyChars(entries: yearEntriesValue, calendar: calendar)
        )
    }

    /// 恢复当前年的阅读位置：有记录回上次离开处，无记录回顶部；
    /// 超出内容高度时夹到可滚范围；记下本次恢复到的偏移，供词汇指纹
    /// 后到回调判断用户是否已滚动（见 wordprint 回调）。
    private func restoreYearScrollOffset() {
        view.layoutIfNeeded()
        let savedOffset = yearScrollOffsets[selectedYear] ?? 0
        let maxOffset = max(0, contentScrollView.contentSize.height - contentScrollView.bounds.height)
        let targetOffset = min(max(savedOffset, 0), maxOffset)
        contentScrollView.setContentOffset(CGPoint(x: 0, y: targetOffset), animated: false)
        yearRestoreAppliedOffset = targetOffset
    }

    /// 切年渲染。slideDirection：摘要首次移入方向（-1 = 左箭头进更早的年，
    /// 从左来；+1 = 右箭头进更晚的年，从右来；0 = 不滑入，如首次打开）。
    /// 摘要只在首次进入另一年时滑入；切回看过的年份走位置恢复，不再滑入。
    private func renderSelectedYear(slideDirection: CGFloat = 0) {
        // 代次先 +1：空年提前返回的分支同样作废在途旧请求，旧词行
        // 绝不插进新年的栈。
        wordprintRequest += 1
        let request = wordprintRequest
        yearRestoreAppliedOffset = nil
        BearyLabelFade.setText(String(format: NSLocalizedString("profile.year_review.accessibility_label", comment: ""), selectedYear), on: titleLabel, duration: BearyMotion.micro)
        BearyLabelFade.setText(String(format: NSLocalizedString("profile.year_label", comment: ""), selectedYear), on: yearLabel, duration: BearyMotion.micro)
        // 只有一年时整行选择器隐藏（年份已在标题里）；多年前后箭头按年份数组
        // 下标走，不按 year ± 1 算——缺少年份时 ± 1 会指到空年。
        BearyMotion.setHidden(availableYearValues.count <= 1, on: pickerRow)
        if let index = availableYearValues.firstIndex(of: selectedYear) {
            // 数组降序：左箭头 = 前一年（更早，下标 +1），右箭头 = 后一年（更晚，下标 -1）。
            prevYearButton.isEnabled = index + 1 < availableYearValues.count
            nextYearButton.isEnabled = index > 0
        } else {
            prevYearButton.isEnabled = false
            nextYearButton.isEnabled = false
        }
        BearyMotion.animateAlpha(prevYearButton, to: prevYearButton.isEnabled ? 1 : 0.3)
        BearyMotion.animateAlpha(nextYearButton, to: nextYearButton.isEnabled ? 1 : 0.3)

        // 先清空再重建：旧年词行、摘要绝不残留到新年。
        for arrangedView in dynamicStack.arrangedSubviews {
            dynamicStack.removeArrangedSubview(arrangedView)
            arrangedView.removeFromSuperview()
        }

        let calendar = reviewCalendar
        // 未来篇不进简版年报聚合（11-N1，与 Fancy 长页同判据）。
        let yearEntriesValue = BearyReviewCutoff.entries(
            BearyProfilePersonalLogic.yearEntries(entries: filteredEntries, year: selectedYear, calendar: calendar))
        guard !yearEntriesValue.isEmpty else {
            dynamicStack.addArrangedSubview(bearyMakeWordprintScopeBadge())
            let emptyStateView = BearyStateView()
            emptyStateView.configure(kind: .empty,
                                     title: NSLocalizedString("profile.year_review.empty_year", comment: ""),
                                     subtitle: nil, iconName: nil, actionTitle: nil)
            dynamicStack.addArrangedSubview(emptyStateView)
            // 空年同样恢复该年上次的位置（无聚合结果可缓存，只恢复偏移）。
            restoreYearScrollOffset()
            return
        }

        // 主视觉词汇指纹不在此处同步算（NLTokenizer 逐篇分词会卡住
        // 年份按钮事件）：其余各节先同步建好，词行在函数末尾后台请求，
        // 算完插回栈顶——最终顺序与同步版一致（词行在摘要之上）。
        // 同一次打开内切回看过的年份：聚合结果直接取缓存，不重算；
        // 首次进入才算并写入缓存（词汇指纹另有自己的静态缓存，不在此处）。
        let isFirstEntryToYear = yearAggregateCache[selectedYear] == nil
        let aggregate: YearReviewAggregate
        if let cached = yearAggregateCache[selectedYear] {
            aggregate = cached
        } else {
            let computed = yearAggregate(for: yearEntriesValue, year: selectedYear, calendar: calendar)
            yearAggregateCache[selectedYear] = computed
            aggregate = computed
        }
        let summaryLabel = UILabel()
        summaryLabel.numberOfLines = 0
        summaryLabel.font = BearyDynamicType.secondaryFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.ink
        summaryLabel.text = aggregate.summaryText
        dynamicStack.addArrangedSubview(summaryLabel)
        // 首次进入另一年：摘要按切换方向短距移入 0.25 秒（左箭头进更早的年
        // 从左来、右箭头进更晚的年从右来）；切回看过的年份走位置恢复，
        // 不再滑入；首次打开与减动效直接落位。
        if slideDirection != 0, isFirstEntryToYear,
           !UIAccessibility.isReduceMotionEnabled, summaryLabel.window != nil {
            summaryLabel.transform = CGAffineTransform(translationX: slideDirection * 16, y: 0)
            summaryLabel.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                summaryLabel.transform = .identity
                summaryLabel.alpha = 1
            })
        }

        // 每月字数趋势（底部；2026-11-23 Li 定从年报最小版恢复回年报页）。
        let chartTitle = UILabel()
        chartTitle.font = BearyDynamicType.sectionTitleFont()
        chartTitle.adjustsFontForContentSizeCategory = true
        chartTitle.textColor = BearyColors.ink
        chartTitle.text = NSLocalizedString("year_review.chart_title", comment: "")
        dynamicStack.addArrangedSubview(chartTitle)
        let chartView = BearyMonthlyCharsChartView()
        chartView.translatesAutoresizingMaskIntoConstraints = false
        chartView.configure(monthlyChars: aggregate.monthlyChars)
        dynamicStack.addArrangedSubview(chartView)

        // 词汇指纹后台算：指纹与分词都在后台，命中 / 未命中一律回主线程
        // 一次性插回栈顶，最终顺序与同步版一致。代次 + 年份双重守卫，
        // 旧年结果不得覆盖新年。
        let year = selectedYear
        BearyProfilePersonalLogic.wordprintAsync(
            accountKey: wordprintAccountKey,
            entries: BearyReviewCutoff.entries(filteredEntries),
            year: year,
            isOwn: isOwnFlag,
            calendar: calendar
        ) { [weak self] wordprintValue in
            guard let self = self,
                  self.wordprintRequest == request,
                  self.selectedYear == wordprintValue.year else { return }
            // 入场未完（弹窗还在升起）：先存下，等 viewDidAppear 再插回。
            // 立即插回会在升起动画里跑布局动画——词行从零帧展开，
            // 看起来像从左滑入，与底部升起的方向撞上。
            if self.isBeingPresented {
                self.pendingWordprint = (value: wordprintValue, request: request)
                return
            }
            self.insertWordprint(wordprintValue)
        }

        // 切回看过的年份恢复上次阅读位置；首次进入的年份回到顶部。
        // 词汇指纹一律异步回（命中缓存也不例外），此时内容尚未完整；
        // 入场途中到的回调先暂存，viewDidAppear 复核后插回（见上）；
        // 其余回调直接插回，见 insertWordprint。
        restoreYearScrollOffset()
    }

    /// 词汇指纹插回栈顶（淡入＋锚点补偿）。只在弹窗落定后调——入场途中
    /// 由回调暂存、viewDidAppear 复核后调；直接在升起途中跑会跟升起
    /// 动画撞上（布局从零帧展开，词行看起来从左滑入）。
    private func insertWordprint(_ wordprintValue: BearyProfilePersonalLogic.Wordprint) {
        // 栈顶插入会把下方内容顶下去：先插行，再按插入高度补偿，
        // 阅读锚点不动。wordprintAsync 命中缓存也是 DispatchQueue.main.async
        // 回调，没有“同步插回”——恢复总在回调前跑过，补法按当时状态分：
        // · 顶部场景（该年保存的位置就是顶部、用户未滚动）：不改偏移，
        //   把布局放进动画，让摘要平滑滑下、词行随之淡入；
        // · 恢复已跑且用户未滚动、保存了非顶部位置：按完整内容重算该年
        //   保存的位置（插前恢复值在短内容上可能被夹过）；
        // · 恢复已跑且用户已滚动：只补插入高度，保住当前阅读行。
        let insertedRow: UIView
        if !wordprintValue.items.isEmpty {
            self.wordprintView.configure(with: wordprintValue)
            insertedRow = self.wordprintView
        } else {
            // 无词时整节省略，只留口径行（与同步版一致）。
            insertedRow = bearyMakeWordprintScopeBadge()
        }
        self.dynamicStack.insertArrangedSubview(insertedRow, at: 0)
        // 顶部场景：该年保存的位置就是顶部，且用户自恢复后没有滚动
        // （恢复未跑时以当前停在顶部为准）。此时屏幕上正看着摘要，
        // 词行插在栈顶会把摘要顶下去 insertedHeight；旧路先 layoutIfNeeded
        // 瞬间落位、再只给词行淡入，摘要是跳下去的。这里把布局放进
        // 同一次动画，让下方内容平滑滑下、词行随之淡入，偏移保持 0，
        // 词行最终仍在顶部可见。已滚动、或保存了非顶部位置的场景
        // 走下面的偏移补偿，不动。
        let savedOffset = self.yearScrollOffsets[self.selectedYear] ?? 0
        let isTopScene: Bool = {
            guard savedOffset == 0 else { return false }
            if let restoredOffset = self.yearRestoreAppliedOffset {
                return self.contentScrollView.contentOffset.y == restoredOffset
            }
            return self.contentScrollView.contentOffset.y == 0
        }()
        if isTopScene {
            self.yearRestoreAppliedOffset = self.contentScrollView.contentOffset.y
            if UIAccessibility.isReduceMotionEnabled || insertedRow.window == nil {
                self.view.layoutIfNeeded()
                insertedRow.alpha = 1
            } else {
                insertedRow.alpha = 0
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                    self.view.layoutIfNeeded()
                    insertedRow.alpha = 1
                })
            }
            return
        }
        self.view.layoutIfNeeded()
        let insertedHeight = insertedRow.frame.height + self.dynamicStack.spacing
        if let restoredOffset = self.yearRestoreAppliedOffset {
            if self.contentScrollView.contentOffset.y == restoredOffset {
                let maxOffset = max(0, self.contentScrollView.contentSize.height - self.contentScrollView.bounds.height)
                let targetOffset = min(max(savedOffset, 0), maxOffset)
                self.contentScrollView.setContentOffset(CGPoint(x: 0, y: targetOffset), animated: false)
                self.yearRestoreAppliedOffset = targetOffset
            } else {
                let maxOffset = max(0, self.contentScrollView.contentSize.height - self.contentScrollView.bounds.height)
                let compensatedOffset = min(self.contentScrollView.contentOffset.y + insertedHeight, maxOffset)
                self.contentScrollView.contentOffset.y = compensatedOffset
                self.yearRestoreAppliedOffset = compensatedOffset
            }
        }
        // 词行单独淡入（减动效或尚未上屏时直接显形）；与偏移补偿互不干扰。
        if UIAccessibility.isReduceMotionEnabled || insertedRow.window == nil {
            insertedRow.alpha = 1
        } else {
            insertedRow.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                insertedRow.alpha = 1
            })
        }
    }

    @objc private func prevYearTapped() {
        guard let index = availableYearValues.firstIndex(of: selectedYear),
              index + 1 < availableYearValues.count else { return }
        // 切走前存下当年的阅读位置，同一次打开内切回时恢复。
        yearScrollOffsets[selectedYear] = contentScrollView.contentOffset.y
        selectedYear = availableYearValues[index + 1]
        renderSelectedYear(slideDirection: -1)
    }

    @objc private func nextYearTapped() {
        guard let index = availableYearValues.firstIndex(of: selectedYear),
              index > 0 else { return }
        // 切走前存下当年的阅读位置，同一次打开内切回时恢复。
        yearScrollOffsets[selectedYear] = contentScrollView.contentOffset.y
        selectedYear = availableYearValues[index - 1]
        renderSelectedYear(slideDirection: 1)
    }

    private func presentWordDetail(item: BearyProfilePersonalLogic.WordprintItem) {
        guard presentedViewController == nil else { return }
        let detail = BearyWordprintDetailViewController(item: item, year: selectedYear)
        BearySystemSheet.presentPageSheet(detail, from: self)
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}

// MARK: - 模块卡片容器（与墙同口径：圆角 12、无描边、标题 14 粗体）
//
// 调用方（ProfileVC）只负责把卡片排进 modulesStack 并按显隐开关 isHidden；
// 卡片自身不决定可见性（可见性由语料口径定，见 renderModules）。

/// 模块卡内容栈（读屏）：整栈合成一个按钮元素（日期＋标题＋正文摘要
/// 进一个名称，见各 render 赋值），双击与点按手势同路进详情；栈外
/// 的标签行/展开钮/换一篇钮不在本元素内，照常单独可达。无主显篇
/// （空态）时调用方把 traits 切回 staticText，handler 内亦守空。
final class BearyAccessibleContentStackView: UIStackView {
    var accessibilityActivateHandler: (() -> Bool)?

    override func accessibilityActivate() -> Bool {
        if let handler = accessibilityActivateHandler {
            return handler()
        }
        return super.accessibilityActivate()
    }
}

/// The anniversary keeps the original authorized UIImageView/print button.
/// No copy, raster conversion, new photo source or mask-image cache.
final class BearyReviewPaperEdgePhotoView: UIImageView {
    private let paperMask = CAShapeLayer()
    private var appliedSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0, appliedSize != size else { return }
        appliedSize = size
        let w = size.width, h = size.height
        // Deliberate low-amplitude continuous paper edges (A, not a shadow).
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: h * 0.065))
        path.addCurve(to: CGPoint(x: w * 0.46, y: h * 0.04),
                      controlPoint1: CGPoint(x: w * 0.18, y: h * 0.09),
                      controlPoint2: CGPoint(x: w * 0.33, y: h * 0.005))
        path.addCurve(to: CGPoint(x: w, y: h * 0.01),
                      controlPoint1: CGPoint(x: w * 0.62, y: h * 0.09),
                      controlPoint2: CGPoint(x: w * 0.82, y: 0))
        path.addLine(to: CGPoint(x: w, y: h * 0.92))
        path.addCurve(to: CGPoint(x: w * 0.51, y: h * 0.94),
                      controlPoint1: CGPoint(x: w * 0.84, y: h * 0.97),
                      controlPoint2: CGPoint(x: w * 0.72, y: h * 0.88))
        path.addCurve(to: CGPoint(x: 0, y: h),
                      controlPoint1: CGPoint(x: w * 0.29, y: h * 0.99),
                      controlPoint2: CGPoint(x: w * 0.17, y: h * 0.9))
        path.close()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paperMask.frame = bounds
        paperMask.path = path.cgPath
        paperMask.fillColor = UIColor.black.cgColor
        if layer.mask !== paperMask { layer.mask = paperMask }
        CATransaction.commit()
    }
}

final class BearyProfilePersonalModulesCard: UIView {

    /// 05：VoiceOver 激活回调（统计卡：等价于点按整卡进年度回顾，由调用方注入；
    /// 其余卡不设，走默认行为）。UIView 的 accessibilityActivate 在此转发，
    /// 调用方无需为卡片另建子类。
    var accessibilityActivateHandler: (() -> Bool)?

    override func accessibilityActivate() -> Bool {
        if let handler = accessibilityActivateHandler {
            return handler()
        }
        return super.accessibilityActivate()
    }

    let contentStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.md
        return stack
    }()

    private let titleLabel = UILabel()
    private let headerStack = UIStackView()
    private var headerAction: UIView?
    private weak var anniversaryYears: UIView?
    private weak var anniversaryDateRow: UIStackView?
    private var anniversaryYearsWidth: NSLayoutConstraint?
    private var annualPaperBand = false
    private var annualPaperLeading: NSLayoutConstraint?
    private var annualPaperTrailing: NSLayoutConstraint?

    /// Only the anniversary uses the live year tabs in the heading at normal
    /// sizes. Large accessibility text gives the same tabs their own row.
    func configureAnniversaryHeader(years: UIView, dateRow: UIStackView) {
        guard anniversaryYears == nil else { return }
        let leading = UIStackView()
        leading.axis = .horizontal
        leading.alignment = .center
        leading.spacing = BearySpace.sm
        for view in headerStack.arrangedSubviews {
            headerStack.removeArrangedSubview(view)
            view.removeFromSuperview()
            if view === titleLabel || view is UIImageView { leading.addArrangedSubview(view) }
        }
        headerStack.addArrangedSubview(leading)
        headerStack.addArrangedSubview(years)
        anniversaryYears = years
        anniversaryDateRow = dateRow
        anniversaryYearsWidth = years.widthAnchor.constraint(equalTo: headerStack.widthAnchor, multiplier: 0.54).bearyPriority998()
        updateAnniversaryLayout()
    }

    func updateAnniversaryLayout() {
        guard let anniversaryYears, let dateRow = anniversaryDateRow else { return }
        let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        headerStack.axis = large ? .vertical : .horizontal
        headerStack.alignment = large ? .fill : .center
        anniversaryYearsWidth?.isActive = !large
        anniversaryYears.setContentHuggingPriority(.defaultLow, for: .horizontal)
        dateRow.axis = large ? .vertical : .horizontal
        dateRow.alignment = large ? .leading : .center
    }

    /// E: keep the real title, existing approved envelope and chevron; place
    /// the existing count below the title within one light paper band.
    func useAnnualPaperEntrance(summary: UILabel) {
        guard !annualPaperBand, let index = headerStack.arrangedSubviews.firstIndex(of: titleLabel) else { return }
        annualPaperBand = true
        headerStack.removeArrangedSubview(titleLabel)
        titleLabel.removeFromSuperview()
        let text = UIStackView(arrangedSubviews: [titleLabel, summary])
        text.axis = .vertical
        text.alignment = .fill
        text.spacing = BearySpace.xs
        headerStack.insertArrangedSubview(text, at: index)
        contentStack.isLayoutMarginsRelativeArrangement = true
        // The paper background bleeds out to the scroll column's edges;
        // the actual header stays aligned with the other module headings.
        contentStack.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: BearySpace.md, leading: 0, bottom: BearySpace.md, trailing: 0)
        let paper = UIView()
        paper.translatesAutoresizingMaskIntoConstraints = false
        paper.isUserInteractionEnabled = false
        paper.backgroundColor = UIColor { traits in
            BearyColors.orange.resolvedColor(with: traits).withAlphaComponent(
                traits.userInterfaceStyle == .dark ? 0.15 : 0.10)
        }
        insertSubview(paper, at: 0)
        let leading = paper.leadingAnchor.constraint(equalTo: leadingAnchor)
        let trailing = paper.trailingAnchor.constraint(equalTo: trailingAnchor)
        NSLayoutConstraint.activate([
            leading, trailing,
            paper.topAnchor.constraint(equalTo: topAnchor),
            paper.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        annualPaperLeading = leading
        annualPaperTrailing = trailing
    }

    /// Outset is relative to the actual Review column, not the device screen.
    func setAnnualPaperOutset(_ inset: CGFloat) {
        annualPaperLeading?.constant = -inset
        annualPaperTrailing?.constant = inset
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            updateAnniversaryLayout()
        }
    }

    /// 回顾书页：所有模块共用页面底色，无卡片轮廓和分隔线。
    /// 统一标题与右端入口，模块之间由外层栈的留白形成层次。
    init(title: String, showsChevron: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        clipsToBounds = false
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.titleBoldFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        // The flexible spacer must absorb surplus width before the reading
        // title, including a memory card with its "another entry" action.
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = title
        titleLabel.accessibilityTraits.insert(.header)
        headerStack.axis = .horizontal
        headerStack.alignment = .center
        headerStack.spacing = BearySpace.sm
        headerStack.addArrangedSubview(titleLabel)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let collapse = spacer.widthAnchor.constraint(equalToConstant: 0)
        collapse.priority = .defaultLow
        collapse.isActive = true
        headerStack.addArrangedSubview(spacer)
        if showsChevron {
            let chevron = BearyIconImageView.make(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
            chevron.tintColor = BearyColors.gray
            chevron.isAccessibilityElement = false
            NSLayoutConstraint.activate([
                chevron.widthAnchor.constraint(equalToConstant: 16),
                chevron.heightAnchor.constraint(equalToConstant: 16),
            ])
            headerStack.addArrangedSubview(chevron)
        }
        contentStack.addArrangedSubview(headerStack)
        addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: topAnchor),
            contentStack.leadingAnchor.constraint(equalTo: leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: trailingAnchor),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    func setReviewHeading(_ text: String) {
        titleLabel.text = text
    }

    func setReviewGlyph(_ glyph: BearyReviewPaper.TitleGlyph) {
        headerStack.insertArrangedSubview(BearyReviewPaper.glyph(glyph), at: 0)
    }

    /// The writing heatmap supplies its own heading; a duplicate stats
    /// heading would separate the footer from the data it describes.
    func hideReviewHeading() {
        headerStack.isHidden = true
    }

    func useQuietTitle() {
        titleLabel.font = BearyDynamicType.secondaryFont()
        titleLabel.textColor = BearyColors.gray
    }

    func setHeaderAction(_ action: UIView) {
        guard headerAction == nil else { return }
        headerAction = action
        action.setContentHuggingPriority(.required, for: .horizontal)
        action.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        headerStack.addArrangedSubview(action)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    // 04：四工厂全部改走 Dynamic Type 入口。
    // 12 / 15 有现成同值语义入口（captionFont / secondaryFont）；statValue
    // 20 semibold（2026-12-14 统计卡统一升档，原 16 bold），scaledFont 跟随字号档。
    // entryTitleLabel 是日记标题（那年今日／随机回顾卡），走 cardTitleFont，
    // 与卡片／详情标题同款 18pt 粗体（2026-12-10 Li 定：标题须比正文 17pt 大）。
    // label 侧一律配 adjustsFontForContentSizeCategory，字号档变化时自动跟随。
    static func statValueLabel() -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.statValueFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        return label
    }

    static func statKeyLabel(text: String) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.text = text
        return label
    }

    static func metaLabel() -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        return label
    }

    static func entryTitleLabel() -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.cardTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        return label
    }

    static func bodyLabel() -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        return label
    }
}
