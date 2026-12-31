import UIKit

// MARK: - 年度报告（故事版）
//
// 入口：回顾页模块区「年度报告」卡片（BearyProfileViewController.openAnnualReport）。
// 设计：预览 ~/workspace/tmp-checks/annual-report-preview/preview.html（v4 重设计）。
// 数据：本机当年可见日记（visibleEntries → yearEntries），没数据的页直接跳过、不造数。
// 表情：中间页 6 只小熊动态表情走 BearyEmoteView（Lottie）；节日行／结尾横条走
//   节日表情库（11 组×20 款），按真实写日记的节日窗口算出来，没有写过的节日不出现。
// 创意年份：封面大字与副标题／结尾页脚迷你版均手绘排版——衬线数字大小错落＋
//   微旋转，0 换成笑脸小太阳（SunView 手绘），不用系统印刷体直接排版。

// MARK: - 调色板（v12 暖纸面；不进 BearyColors——这套只属于年报这一页）

private enum AnnualReportPalette {
    /// 纸面：浅 #FBF5EA / 深暖 #211B13（与完整版年报 FancyV12 同值）。
    static var paper: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 33 / 255, green: 27 / 255, blue: 19 / 255, alpha: 1)
            : UIColor(red: 251 / 255, green: 245 / 255, blue: 234 / 255, alpha: 1)
    } }
    /// 卡片底：浅 #FFFDF8 / 深暖 #2D251A。
    static var card: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 45 / 255, green: 37 / 255, blue: 26 / 255, alpha: 1)
            : UIColor(red: 255 / 255, green: 253 / 255, blue: 248 / 255, alpha: 1)
    } }
    /// 卡片描边：浅 #F3E7D3 / 深 #4A3D28。
    static var cardBorder: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 74 / 255, green: 61 / 255, blue: 40 / 255, alpha: 1)
            : UIColor(red: 243 / 255, green: 231 / 255, blue: 211 / 255, alpha: 1)
    } }
    /// 分隔线：浅 #EADFCB / 深 #3A2F1E。
    static var divider: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 47 / 255, blue: 30 / 255, alpha: 1)
            : UIColor(red: 234 / 255, green: 223 / 255, blue: 203 / 255, alpha: 1)
    } }
    /// 轨道底（标签条／点阵空点）：浅 #F0E6D2 / 深 #3A2F1E。
    static var track: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 47 / 255, blue: 30 / 255, alpha: 1)
            : UIColor(red: 240 / 255, green: 230 / 255, blue: 210 / 255, alpha: 1)
    } }
    /// 淡条（柱状图未高亮档）：浅 #EFD9B8 / 深 #4A3A24。
    static var paleBar: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 74 / 255, green: 58 / 255, blue: 36 / 255, alpha: 1)
            : UIColor(red: 239 / 255, green: 217 / 255, blue: 184 / 255, alpha: 1)
    } }
    /// 空照片格虚线：浅 #D8C9AE / 深 #5A4A33。
    static var emptyBorder: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 90 / 255, green: 74 / 255, blue: 51 / 255, alpha: 1)
            : UIColor(red: 216 / 255, green: 201 / 255, blue: 174 / 255, alpha: 1)
    } }
    /// 墨：浅 #2B2118 / 深暖纸白 #F5EAD6。
    static var ink: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 245 / 255, green: 234 / 255, blue: 214 / 255, alpha: 1)
            : UIColor(red: 43 / 255, green: 33 / 255, blue: 24 / 255, alpha: 1)
    } }
    /// 灰：浅 #6B5B49（纸底约 6.0:1，小字达 4.5）/ 深 #C9B8A3。
    static var gray: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 201 / 255, green: 184 / 255, blue: 163 / 255, alpha: 1)
            : UIColor(red: 107 / 255, green: 91 / 255, blue: 73 / 255, alpha: 1)
    } }
    /// 冷知识引文色：浅 #6B5B49 / 深 #C9B8A3（引文卡片上的次要文字）。
    static var factQuoteText: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 201 / 255, green: 184 / 255, blue: 163 / 255, alpha: 1)
            : UIColor(red: 107 / 255, green: 91 / 255, blue: 73 / 255, alpha: 1)
    } }
    /// 两色按进度插值（0 = from，1 = to）：先按当前 trait 解析动态色再取 RGBA 分量。
    /// 任一分量取不到时回落到 to（调色板全是 RGB 色，正常不会走到）。
    static func interpolatedColor(from: UIColor, to: UIColor, fraction: CGFloat, traitCollection: UITraitCollection) -> UIColor {
        let t = fraction.clampedToUnit
        var fr: CGFloat = 0, fg: CGFloat = 0, fb: CGFloat = 0, fa: CGFloat = 0
        var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 0
        guard from.resolvedColor(with: traitCollection).getRed(&fr, green: &fg, blue: &fb, alpha: &fa),
              to.resolvedColor(with: traitCollection).getRed(&tr, green: &tg, blue: &tb, alpha: &ta) else { return to }
        return UIColor(
            red: fr + (tr - fr) * t,
            green: fg + (tg - fg) * t,
            blue: fb + (tb - fb) * t,
            alpha: fa + (ta - fa) * t
        )
    }
    /// 主橙 #E86A2C，深浅同值。填充／大字／描边走它。
    static let orange = UIColor(red: 232 / 255, green: 106 / 255, blue: 44 / 255, alpha: 1)
    /// 小字橙：浅色加深到深陶土 #B4471F（纸面 #FBF5EA 上约 5.0:1，
    /// 主橙小字仅约 2.96:1）；深色与主橙同值不动。
    static var orangeText: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 232 / 255, green: 106 / 255, blue: 44 / 255, alpha: 1)
            : UIColor(red: 180 / 255, green: 71 / 255, blue: 31 / 255, alpha: 1)
    } }
    /// 浅橙 #F2A65E，深浅同值。
    static let orangeLight = UIColor(red: 242 / 255, green: 166 / 255, blue: 94 / 255, alpha: 1)
    /// 蜜桃 #F6C89F（小太阳脸／热力 1 档），深浅同值。
    static let peach = UIColor(red: 246 / 255, green: 200 / 255, blue: 159 / 255, alpha: 1)
    /// 深陶土 #B4471F（热力 4 档），深浅同值。
    static let clay = UIColor(red: 180 / 255, green: 71 / 255, blue: 31 / 255, alpha: 1)
    /// 春粉 #DE7D9B（封面装饰星），深浅同值。
    static let springPink = UIColor(red: 222 / 255, green: 125 / 255, blue: 155 / 255, alpha: 1)
    /// 秋金 #C98A2B（封面装饰星），深浅同值。
    static let autumnGold = UIColor(red: 201 / 255, green: 138 / 255, blue: 43 / 255, alpha: 1)
    /// 淡金 #FBE3B0（折线图上层波段／月亮），深浅同值。
    static let paleGold = UIColor(red: 251 / 255, green: 227 / 255, blue: 176 / 255, alpha: 1)
    /// 冬蓝 #5B7FA6（v5 四季页冬季），深浅同值。
    static let winterBlue = UIColor(red: 91 / 255, green: 127 / 255, blue: 166 / 255, alpha: 1)
    /// 深夜页底 #241B12（恒深，不跟随系统深浅）。
    static let night = UIColor(red: 36 / 255, green: 27 / 255, blue: 18 / 255, alpha: 1)
    /// 深夜页加料卡底／描边（恒深，比页底亮一阶，纸白低透明描边）。
    static let nightCard = UIColor(red: 54 / 255, green: 43 / 255, blue: 32 / 255, alpha: 1)
    static let nightCardBorder = UIColor(red: 245 / 255, green: 234 / 255, blue: 214 / 255, alpha: 0.18)
    /// 深夜页趣味句浅橙 #F2C8A0（恒深底上保证小字对比，预览 v3 实况）。
    static let nightFun = UIColor(red: 242 / 255, green: 200 / 255, blue: 160 / 255, alpha: 1)
    /// 深夜页纸白 #F5EAD6（恒定，深夜页底固定深色，文字不跟随系统深浅）。
    static let nightPaper = UIColor(red: 245 / 255, green: 234 / 255, blue: 214 / 255, alpha: 1)
    /// 底带副文／深夜备注 #C9B8A3：浅底带墨底用此色；深模式底带翻成纸白底时改用灰。
    static var bandSub: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 107 / 255, green: 91 / 255, blue: 73 / 255, alpha: 1)
            : UIColor(red: 201 / 255, green: 184 / 255, blue: 163 / 255, alpha: 1)
    } }
    /// 连续页桃底：浅 #FDEBD7 / 深暖 #3A2A1A。
    static var streak: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 58 / 255, green: 42 / 255, blue: 26 / 255, alpha: 1)
            : UIColor(red: 253 / 255, green: 235 / 255, blue: 215 / 255, alpha: 1)
    } }
    /// 进度条未走段：浅 #E3D6BC / 深白 28%。
    static var segTrack: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 251 / 255, green: 245 / 255, blue: 234 / 255, alpha: 0.28)
            : UIColor(red: 227 / 255, green: 214 / 255, blue: 188 / 255, alpha: 1)
    } }
    /// 点阵卡描边：浅 #EFE3CC / 深 #4A3D28。
    static var dotCardBorder: UIColor { UIColor { t in
        t.userInterfaceStyle == .dark
            ? UIColor(red: 74 / 255, green: 61 / 255, blue: 40 / 255, alpha: 1)
            : UIColor(red: 239 / 255, green: 227 / 255, blue: 204 / 255, alpha: 1)
    } }

    /// 热力档位（0–4）→ 暖色：0 空点用轨道底，1 蜜桃、2 浅橙、3 主橙、4 深陶土。
    static func heatColor(forLevel level: Int) -> UIColor {
        switch level {
        case 1: return peach
        case 2: return orangeLight
        case 3: return orange
        case 4: return clay
        default: return track
        }
    }
}

// MARK: - 度量（预览 px → pt，一处收口；时长一律走这里，lint 不拦命名常量）

private enum AnnualReportMetrics {
    static let pageSide: CGFloat = 24
    static let pageBottom: CGFloat = 40
    /// 故事页内容顶（.page padding-top 96）；金句页正文在其内再加 150（共 246）。
    static let storyTop: CGFloat = 96
    static let coverTop: CGFloat = 118
    static let quoteTextTop: CGFloat = 150
    /// 连续页／字数页／结尾页用 padding-top 覆盖 96（不是叠加）。
    static let streakTop: CGFloat = 150
    static let wordsTop: CGFloat = 120
    static let finalTop: CGFloat = 108
    static let nightMoonTop: CGFloat = 30
    static let topBarTop: CGFloat = 16
    static let topBarSide: CGFloat = 20
    static let topBarRowHeight: CGFloat = 28
    static let segTop: CGFloat = 10
    static let segGap: CGFloat = 4
    static let festRowTop: CGFloat = 26
    static let festLineTop: CGFloat = 12
    static let festItemMinGap: CGFloat = 4
    static let festNameGap: CGFloat = 6
    static let festClusterTop: CGFloat = 22
    static let festClusterGap: CGFloat = 11
    /// v5 新页：24 小时分布图（条宽 8、区高 150、最高 112、最小 3、错峰 22ms）。
    static let hourBarWidth: CGFloat = 8
    static let hourChartHeight: CGFloat = 150
    static let hourBarMaxHeight: CGFloat = 112
    static let hourBarMinHeight: CGFloat = 3
    static let hourBarStagger: TimeInterval = 0.022
    /// v5 新页：每月全览小柱状图（区高 190、最高 135、最小 6、条宽 15，同 P6 结构）。
    static let miniBarAreaHeight: CGFloat = 190
    static let miniBarMaxHeight: CGFloat = 135
    static let miniBarMinHeight: CGFloat = 6
    static let miniBarWidth: CGFloat = 15
    static let moodFaceSize: CGFloat = 64
    static let moodStarSize: CGFloat = 16
    static let moodStarGap: CGFloat = 10
    static let moodNameTop: CGFloat = 14
    static let moodCountTop: CGFloat = 4
    static let moodRowTop: CGFloat = 44
    /// 冷知识事实栈间距（大字→行 6；预览 v6 .fact-line margin-top 6）。
    static let factStackSpacing: CGFloat = 6
    /// 冷知识天气分段条高 10（圆角取半高药丸）。
    static let weatherBarHeight: CGFloat = 10
    static let seasonGridGap: CGFloat = 12
    static let seasonCardRadius: CGFloat = BearyCorners.groupedCard
    static let seasonBarHeight: CGFloat = 3
    static let seasonBarInset: CGFloat = 16
    static let ticketRadius: CGFloat = BearyCorners.groupedCard
    static let ticketMidMargin: CGFloat = 22
    static let ticketMidGap: CGFloat = 12
    static let chipGap: CGFloat = 10
    static let chipsTop: CGFloat = 30
    static let cityRuleTop: CGFloat = 26
    static let photoMonthTop: CGFloat = 5
    static let msLineHeight: CGFloat = 8
    static let msLineRadius: CGFloat = 4
    static let msLineGap: CGFloat = 10
    static let msLineTop: CGFloat = 16
    static let wordDotSize: CGFloat = 8
    static let wordDotGap: CGFloat = 5
    static let wordColWidth: CGFloat = 52
    static let wordCountColWidth: CGFloat = 44
    static let tagColWidth: CGFloat = 62
    static let tagCountColWidth: CGFloat = 40
    /// 词／标签列上限：长词到顶换行（最多两行）不缩字，不把点阵／轨道挤出屏。
    static let wordColMaxWidth: CGFloat = 120
    static let tagColMaxWidth: CGFloat = 140
    static let tagTrackMinWidth: CGFloat = 24
    static let tagTrackHeight: CGFloat = 8
    static let tagTrackRadius: CGFloat = 4
    static let sectionDotRadius: CGFloat = 3.5
    static let edgeCardRadius: CGFloat = BearyCorners.groupedCard
    static let edgeCardPadding: CGFloat = 20
    static let coverBearWidth: CGFloat = 148
    static let coverYearTop: CGFloat = 16
    static let coverSquiggleWidth: CGFloat = 190
    static let coverSquiggleHeight: CGFloat = 12
    static let coverTitleTop: CGFloat = 20
    static let coverSubTop: CGFloat = 14
    static let coverGoBottom: CGFloat = 72
    static let postcardInset: CGFloat = 14
    static let postcardLineWidth: CGFloat = 1.5
    static let grainAlpha: CGFloat = 0.04
    static let grainTile: CGFloat = 140
    static let glowFireSize: CGFloat = 130
    static let glowMoonSize: CGFloat = 180
    static let kickerWaveWidth: CGFloat = 84
    static let kickerWaveHeight: CGFloat = 7
    static let bignumWaveWidth: CGFloat = 112
    static let bignumWaveCompactWidth: CGFloat = 84
    static let bignumWaveHeight: CGFloat = 9
    static let bignumWaveOverlap: CGFloat = 2
    static let segHeight: CGFloat = 4
    static let segRadius: CGFloat = 2
    static let dotGap: CGFloat = 3
    static let dotColumns: Int = 26
    static let dotCardRadius: CGFloat = BearyCorners.groupedCard
    static let dotCardTopPadding: CGFloat = 13
    static let dotCardSidePadding: CGFloat = 10
    static let dotCardBottomPadding: CGFloat = 11
    static let bandTopPadding: CGFloat = 26
    static let bandBottomPadding: CGFloat = 42
    static let bandTopRadius: CGFloat = BearyCorners.groupedCard
    static let bookCardTop: CGFloat = 42
    static let bookCardRadius: CGFloat = BearyCorners.groupedCard
    static let tickHeight: CGFloat = 34
    static let tickGap: CGFloat = 3
    static let tickWidth: CGFloat = 4
    static let barAreaHeight: CGFloat = 190
    static let barWidth: CGFloat = 15
    static let barMaxHeight: CGFloat = 150
    static let barMinHeight: CGFloat = 6
    static let fireSize: CGFloat = 46
    static let moonSize: CGFloat = 84
    static let orbitWidth: CGFloat = 150
    static let orbitHeight: CGFloat = 76
    static let photoGridGap: CGFloat = 8
    static let photoRadius: CGFloat = BearyCorners.small
    static let photoBorderWidth: CGFloat = 3
    static let cityWaveWidth: CGFloat = 150
    static let cityWaveHeight: CGFloat = 9
    static let tapeWidth: CGFloat = 92
    static let tapeHeight: CGFloat = 22
    static let barStarSize: CGFloat = 16
    static let quoteTop: CGFloat = 92
    static let quoteLeft: CGFloat = 20
    static let festEmoteSize: CGFloat = 30
    static let festClusterEmoteSize: CGFloat = 26
    static let emoteHappySize: CGFloat = 46
    static let emoteSmallSize: CGFloat = 40
    static let emoteLargeSize: CGFloat = 72
    static let countUpDuration: TimeInterval = 1.1
    static let lineDrawDuration: TimeInterval = 1.4
    static let lineDrawDelay: TimeInterval = 0.15
    static let barRiseDuration: TimeInterval = 0.65
    static let barRiseDamping: CGFloat = 1
    static let barRiseVelocity: CGFloat = 0.4
    static let barStagger: TimeInterval = 0.04
    static let dotStagger: TimeInterval = 0.012
    /// 创意年份数字间距（封面大字 2、迷你版 1；lint 不认裸 spacing）。
    static let yearDigitGap: CGFloat = 2
    static let miniYearDigitGap: CGFloat = 1
    /// 副标题行内间距（迷你年份与前缀 1；页脚迷你年份与后缀 1）。
    static let miniYearSubGap: CGFloat = 1
    static let footerYearGap: CGFloat = 1
    /// 城市页 pin 与标题行间距 6。
    static let pinKickerGap: CGFloat = 6
    /// 柱状图柱间距 6（P6/P16 共用）。
    static let barGap: CGFloat = 6
    /// 小时图列内间距 5（峰值标签与柱）。
    static let hourColumnGap: CGFloat = 5
    /// 四季卡篇数与单位间距 2。
    static let seasonCountGap: CGFloat = 2
    /// 出发钮内边距 15/62、分享钮 15/30、再次显示钮 10（预览 v5 按钮样式）。
    static let buttonVerticalInset: CGFloat = 15
    static let goButtonHorizontalInset: CGFloat = 62
    static let shareButtonHorizontalInset: CGFloat = 30
    static let ghostButtonInset: CGFloat = 10
    /// 点阵淡入时长 0.3（按列错峰）。
    static let dotFadeDuration: TimeInterval = 0.3
    static let festStagger: TimeInterval = 0.12
    static let clusterStagger: TimeInterval = 0.1
    static let bobDuration: TimeInterval = 2.6
    static let bobLift: CGFloat = 7
    static let bobRotation: CGFloat = 4
    static let charsPerPage: Int = 400
    /// 加料卡（月份前三／上下半年／工作日周末／连续段／夜里日记）：内边距 18、
    /// 横条高 8 圆角 4、双色条高 12 两段间 2 分隔、行距 10、与备注间距 24。
    static let fillCardPadding: CGFloat = 18
    static let fillBarHeight: CGFloat = 8
    static let fillBarRadius: CGFloat = 4
    static let fillDualBarHeight: CGFloat = 12
    static let fillDualGap: CGFloat = 2
    static let fillRowGap: CGFloat = 10
    static let fillTopGap: CGFloat = 24
    static let fillMonthColWidth: CGFloat = 52
    static let fillCountColWidth: CGFloat = 56
    /// 趣味句小橙点直径（与节标题橙点同尺寸语言，略大一号贴句首）。
    static let fillFunDotSize: CGFloat = 7
}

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

    private static func writtenFestivals(writtenDays: Set<Date>, year: Int, calendar: Calendar) -> [AnnualReportFestival] {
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

// MARK: - 手绘小件（v4 精致化；全部矢量绘制，不贴图）

/// 手绘波浪线：small 为 120×9 波形（标题行／大数字／宁波／脚注下划线），
/// cover 为 190×12 波形（封面加长下划线）；均按视图尺寸拉伸。
private final class SquiggleView: UIView {
    enum Variant { case small, cover }
    private let variant: Variant
    var lineWidth: CGFloat = 2.5 { didSet { shapeLayer.lineWidth = lineWidth } }
    private let shapeLayer = CAShapeLayer()

    init(variant: Variant = .small) {
        self.variant = variant
        super.init(frame: .zero)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.lineCap = .round
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    override init(frame: CGRect) {
        self.variant = .small
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.lineCap = .round
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        switch variant {
        case .small:
            // 120×9 波形：M2 6 Q17 1, 32 5.5 T62 5.5 T92 5.5 T118 5（T 为前一段控制点的镜像）。
            path.move(to: CGPoint(x: 2, y: 6))
            path.addQuadCurve(to: CGPoint(x: 32, y: 5.5), controlPoint: CGPoint(x: 17, y: 1))
            path.addQuadCurve(to: CGPoint(x: 62, y: 5.5), controlPoint: CGPoint(x: 47, y: 10))
            path.addQuadCurve(to: CGPoint(x: 92, y: 5.5), controlPoint: CGPoint(x: 77, y: 1))
            path.addQuadCurve(to: CGPoint(x: 118, y: 5), controlPoint: CGPoint(x: 107, y: 10))
            path.apply(CGAffineTransform(scaleX: bounds.width / 120, y: bounds.height / 9))
        case .cover:
            // 190×12 波形：M3 8 Q18 2, 36 7 T72 7 T108 7 T144 7 T187 6。
            path.move(to: CGPoint(x: 3, y: 8))
            path.addQuadCurve(to: CGPoint(x: 36, y: 7), controlPoint: CGPoint(x: 18, y: 2))
            path.addQuadCurve(to: CGPoint(x: 72, y: 7), controlPoint: CGPoint(x: 54, y: 12))
            path.addQuadCurve(to: CGPoint(x: 108, y: 7), controlPoint: CGPoint(x: 90, y: 2))
            path.addQuadCurve(to: CGPoint(x: 144, y: 7), controlPoint: CGPoint(x: 126, y: 12))
            path.addQuadCurve(to: CGPoint(x: 187, y: 6), controlPoint: CGPoint(x: 162, y: 2))
            path.apply(CGAffineTransform(scaleX: bounds.width / 190, y: bounds.height / 12))
        }
        shapeLayer.path = path.cgPath
    }
}

/// 波浪分隔线（P11 两节之间）：60×8 单元波形横向平铺，透明度 0.55。
private final class SquiggleDividerView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        shapeLayer.lineWidth = 2
        shapeLayer.lineCap = .round
        shapeLayer.opacity = 0.55
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        // 单元波形 60×8：M1 5 Q8 1, 16 4.5 T31 4.5 T46 4.5 T59 4.5；单张拉伸即覆全宽。
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: 5))
        path.addQuadCurve(to: CGPoint(x: 16, y: 4.5), controlPoint: CGPoint(x: 8, y: 1))
        path.addQuadCurve(to: CGPoint(x: 31, y: 4.5), controlPoint: CGPoint(x: 24, y: 8))
        path.addQuadCurve(to: CGPoint(x: 46, y: 4.5), controlPoint: CGPoint(x: 39, y: 1))
        path.addQuadCurve(to: CGPoint(x: 59, y: 4.5), controlPoint: CGPoint(x: 54, y: 8))
        path.apply(CGAffineTransform(scaleX: bounds.width / 60, y: bounds.height / 8))
        shapeLayer.path = path.cgPath
    }
}

/// 四角星（18×18 手绘星形，封面装饰／7 月柱顶／月亮旁）。
private final class StarView: UIView {
    var fillColor: UIColor = AnnualReportPalette.orange { didSet { shapeLayer.fillColor = fillColor.cgColor } }
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = fillColor.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 9, y: 0))
        path.addLine(to: CGPoint(x: 10.8, y: 6.2))
        path.addLine(to: CGPoint(x: 17, y: 8))
        path.addLine(to: CGPoint(x: 10.8, y: 9.8))
        path.addLine(to: CGPoint(x: 9, y: 16))
        path.addLine(to: CGPoint(x: 7.2, y: 9.8))
        path.addLine(to: CGPoint(x: 1, y: 8))
        path.addLine(to: CGPoint(x: 7.2, y: 6.2))
        path.close()
        path.apply(CGAffineTransform(scaleX: bounds.width / 18, y: bounds.height / 18))
        shapeLayer.path = path.cgPath
    }
}

/// 笑脸小太阳：大版带脸（封面 2026 里的 0），迷你版只有圆脸＋射线（副标题／页脚年份里用）。
/// 几何按预览 SVG 画：8 条射线＋蜜桃圆脸＋橙色描边；大版另有两眼＋微笑。
private final class SunView: UIView {
    private let detailed: Bool

    init(detailed: Bool) {
        self.detailed = detailed
        super.init(frame: .zero)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let size = min(bounds.width, bounds.height)
        guard size > 0 else { return }
        // 全部坐标按 120 盒归一化；线宽按版式取相对值（大版 4/120，迷你版 2/24）。
        let unit: CGFloat = size / 120
        let rayWidth: CGFloat = detailed ? 4 * unit : 10 * unit
        let circleWidth: CGFloat = detailed ? 4 * unit : 9 * unit
        let center = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let faceRadius: CGFloat = 30 * unit
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineCap(.round)
        // 8 条射线：圆外 11pt 起、向外 13pt。
        let rayInner: CGFloat = faceRadius + 11 * unit
        let rayOuter: CGFloat = faceRadius + 24 * unit
        context.setLineWidth(rayWidth)
        for angle in stride(from: CGFloat(0), to: CGFloat.pi * 2, by: CGFloat.pi / 4) {
            let inner = CGPoint(x: center.x + rayInner * cos(angle), y: center.y + rayInner * sin(angle))
            let outer = CGPoint(x: center.x + rayOuter * cos(angle), y: center.y + rayOuter * sin(angle))
            context.move(to: inner)
            context.addLine(to: outer)
        }
        context.strokePath()
        // 圆脸。
        context.setFillColor(AnnualReportPalette.peach.cgColor)
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineWidth(circleWidth)
        context.addArc(center: center, radius: faceRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.drawPath(using: .fillStroke)
        guard detailed else { return }
        // 两眼＋微笑。
        context.setFillColor(AnnualReportPalette.orange.cgColor)
        let eyeRadius: CGFloat = 3.2 * unit
        context.addArc(center: CGPoint(x: center.x - 8 * unit, y: center.y - 4 * unit), radius: eyeRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.fillPath()
        context.addArc(center: CGPoint(x: center.x + 10 * unit, y: center.y - 4 * unit), radius: eyeRadius, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true)
        context.fillPath()
        let smile = UIBezierPath()
        smile.move(to: CGPoint(x: center.x - 10 * unit, y: center.y + 8 * unit))
        smile.addQuadCurve(to: CGPoint(x: center.x + 10 * unit, y: center.y + 8 * unit), controlPoint: CGPoint(x: center.x, y: center.y + 16 * unit))
        context.setStrokeColor(AnnualReportPalette.orange.cgColor)
        context.setLineWidth(3.5 * unit)
        context.setLineCap(.round)
        context.addPath(smile.cgPath)
        context.strokePath()
    }
}

/// 创意年份大字：衬线数字大小错落＋微旋转，0 换成笑脸太阳（大版带脸）。
/// 位置规格（4 位年份，第 1 位 98/-4°/-5、第 2 位 92/+5°/+3、第 3 位 88/+2.5°/+4、
//  第 4 位 94/-2°/-3；0 固定 86 太阳，用所在位的旋转与位移）。
private final class CreativeYearView: UIView {
    private let year: Int

    init(year: Int) {
        self.year = year
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = String(year)
        let digits = String(year)
        let specs: [(size: CGFloat, degrees: CGFloat, dy: CGFloat)] = [
            (98, -4, -5),
            (92, 5, 3),
            (88, 2.5, 4),
            (94, -2, -3),
        ]
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AnnualReportMetrics.yearDigitGap
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        for (index, char) in digits.enumerated() {
            let spec = index < specs.count ? specs[index] : (size: 92, degrees: 0, dy: 0)
            let radians = spec.degrees * CGFloat.pi / 180
            if char == "0" {
                let sun = SunView(detailed: true)
                sun.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    sun.widthAnchor.constraint(equalToConstant: 86),
                    sun.heightAnchor.constraint(equalToConstant: 86),
                ])
                sun.transform = CGAffineTransform(rotationAngle: radians).translatedBy(x: 0, y: spec.dy)
                stack.addArrangedSubview(sun)
            } else {
                let label = UILabel()
                label.translatesAutoresizingMaskIntoConstraints = false
                label.font = BearyDynamicType.annualReportCoverYearDigitFont(pointSize: spec.size)
                label.adjustsFontForContentSizeCategory = true
                label.textColor = AnnualReportPalette.orangeText
                label.text = String(char)
                label.transform = CGAffineTransform(rotationAngle: radians).translatedBy(x: 0, y: spec.dy)
                stack.addArrangedSubview(label)
            }
        }
    }

    required init?(coder: NSCoder) { return nil }
}

/// 迷你年份（副标题／结尾页脚里 inline 的年份）：无衬线小字＋微旋转，0 换迷你太阳（无脸）。
/// 位置旋转：第 1 位 -4°、第 3 位 +3°（下沉 0.5pt）、第 4 位 -2°；太阳 0.95em、下沉 0.14em、转 8°。
private final class MiniYearView: UIView {
    init(year: Int, font: UIFont, textColor: UIColor) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityLabel = String(year)
        let digits = String(year)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AnnualReportMetrics.miniYearDigitGap
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        let rotations: [CGFloat] = [-4, 0, 3, -2]
        for (index, char) in digits.enumerated() {
            let degrees = index < rotations.count ? rotations[index] : 0
            let radians = degrees * CGFloat.pi / 180
            if char == "0" {
                let sunSize = font.pointSize * 0.95
                let sun = SunView(detailed: false)
                sun.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    sun.widthAnchor.constraint(equalToConstant: sunSize),
                    sun.heightAnchor.constraint(equalToConstant: sunSize),
                ])
                sun.transform = CGAffineTransform(rotationAngle: 8 * CGFloat.pi / 180).translatedBy(x: 0, y: font.pointSize * 0.14)
                stack.addArrangedSubview(sun)
            } else {
                let label = UILabel()
                label.translatesAutoresizingMaskIntoConstraints = false
                label.font = font
                label.adjustsFontForContentSizeCategory = true
                label.textColor = textColor
                label.text = String(char)
                var transform = CGAffineTransform(rotationAngle: radians)
                if index == 2 { transform = transform.translatedBy(x: 0, y: 0.5) }
                label.transform = transform
                stack.addArrangedSubview(label)
            }
        }
    }

    required init?(coder: NSCoder) { return nil }
}

/// 径向柔光（火苗／月亮光晕）：CAGradientLayer radial，
/// endPoint 的 x/y 分别定横纵半径，须同取 1 才是圆光；
/// 取 (1, 0.5) 纵半径为 0，光晕会被拉成方形色块（封面小熊同款已删）。
private final class RadialGlowView: UIView {
    private let glowLayer = CAGradientLayer()
    private let color: UIColor
    private let innerAlpha: CGFloat
    private let fadeStop: CGFloat

    init(color: UIColor, innerAlpha: CGFloat, fadeStop: CGFloat) {
        self.color = color
        self.innerAlpha = innerAlpha
        self.fadeStop = fadeStop
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 1)
        layer.addSublayer(glowLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        glowLayer.frame = bounds
        glowLayer.colors = [color.withAlphaComponent(innerAlpha).cgColor, UIColor.clear.cgColor]
        glowLayer.locations = [0, fadeStop as NSNumber]
    }
}

/// 明信片描边框（封面＋结尾）：四角半径不一（左上 24/28、右上 28/22、
//  右下 22/30、左下 30/24），橙色 38% 描边 1.5。
private final class PostcardBorderView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.withAlphaComponent(0.38).cgColor
        shapeLayer.lineWidth = AnnualReportMetrics.postcardLineWidth
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = unevenRoundedRectPath(
            in: bounds,
            topLeft: CGSize(width: 24, height: 28),
            topRight: CGSize(width: 28, height: 22),
            bottomRight: CGSize(width: 22, height: 30),
            bottomLeft: CGSize(width: 30, height: 24)
        )
    }
}

/// 四角半径各不相同的圆角矩形路径（每角椭圆弧；addArc 的 transform 参数做椭圆缩放）。
private func unevenRoundedRectPath(in rect: CGRect, topLeft: CGSize, topRight: CGSize, bottomRight: CGSize, bottomLeft: CGSize) -> CGPath {
    let path = CGMutablePath()
    let left = rect.minX
    let right = rect.maxX
    let top = rect.minY
    let bottom = rect.maxY
    func arc(center: CGPoint, radii: CGSize, startDegrees: CGFloat, endDegrees: CGFloat) {
        let transform = CGAffineTransform(translationX: center.x, y: center.y).scaledBy(x: radii.width, y: radii.height)
        path.addArc(center: .zero, radius: 1, startAngle: startDegrees * CGFloat.pi / 180, endAngle: endDegrees * CGFloat.pi / 180, clockwise: true, transform: transform)
    }
    path.move(to: CGPoint(x: left, y: top + topLeft.height))
    arc(center: CGPoint(x: left + topLeft.width, y: top + topLeft.height), radii: topLeft, startDegrees: 180, endDegrees: 270)
    path.addLine(to: CGPoint(x: right - topRight.width, y: top))
    arc(center: CGPoint(x: right - topRight.width, y: top + topRight.height), radii: topRight, startDegrees: 270, endDegrees: 360)
    path.addLine(to: CGPoint(x: right, y: bottom - bottomRight.height))
    arc(center: CGPoint(x: right - bottomRight.width, y: bottom - bottomRight.height), radii: bottomRight, startDegrees: 0, endDegrees: 90)
    path.addLine(to: CGPoint(x: left + bottomLeft.width, y: bottom))
    arc(center: CGPoint(x: left + bottomLeft.width, y: bottom - bottomLeft.height), radii: bottomLeft, startDegrees: 90, endDegrees: 180)
    path.closeSubpath()
    return path
}

/// 全页纸纹颗粒：140×140 轻量噪点平铺，透明度 4%（v4；一次生成、静态缓存，不影响性能）。
private final class PaperGrainView: UIView {
    private static let grainImage: UIImage = {
        let size = Int(AnnualReportMetrics.grainTile)
        var bytes = [UInt8](repeating: 0, count: size * size * 4)
        for index in 0..<(size * size) {
            let gray = UInt8.random(in: 0...255)
            bytes[index * 4] = gray
            bytes[index * 4 + 1] = gray
            bytes[index * 4 + 2] = gray
            bytes[index * 4 + 3] = 255
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let cg = CGImage(
                  width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                  bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { return UIImage() }
        return UIImage(cgImage: cg)
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(patternImage: Self.grainImage)
        alpha = AnnualReportMetrics.grainAlpha
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }
}

/// 月亮（深夜页）：预览 SVG 新月形＋右上小星。外弧 r12（大弧）＋内弧 r9.5（小弧）
//  在 34 盒里算好圆心与起止角，按视图尺寸缩放；描边橙、填充淡金。
private final class MoonView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let star = StarView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = AnnualReportPalette.paleGold.cgColor
        shapeLayer.strokeColor = AnnualReportPalette.orange.cgColor
        layer.addSublayer(shapeLayer)
        star.fillColor = AnnualReportPalette.orange
        addSubview(star)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let scale = bounds.width / 34
        shapeLayer.lineWidth = 2.4 * scale
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 24, y: 20))
        path.addArc(withCenter: CGPoint(x: 12.41, y: 16.89), radius: 12, startAngle: 15 * CGFloat.pi / 180, endAngle: 277.6 * CGFloat.pi / 180, clockwise: true)
        path.addArc(withCenter: CGPoint(x: 21.5, y: 10.84), radius: 9.5, startAngle: 218 * CGFloat.pi / 180, endAngle: 74.7 * CGFloat.pi / 180, clockwise: false)
        path.close()
        path.apply(CGAffineTransform(scaleX: scale, y: scale))
        shapeLayer.path = path.cgPath
        let starSize = bounds.width * 10 / 34
        star.frame = CGRect(x: bounds.width * 22 / 34 - starSize / 2, y: bounds.width * 8 / 34 - starSize / 2, width: starSize, height: starSize)
    }
}

// MARK: - 图表（P3 折线、P4 点阵）

/// P3 月度折线图：342×200 视图空间；装饰色带固定，其余按每月写的天数算。
/// y(v) = 111 − 72 × v / maxV；x = 16 + i × 310/11；最佳月圆点 r6.5 橙填，其余 r4.5 纸填。
private final class LineChartView: UIView {
    private let values: [Int]
    private let lineLayer = CAShapeLayer()
    private let areaLayer = CAShapeLayer()
    private let band1Layer = CAShapeLayer()
    private let band2Layer = CAShapeLayer()
    private var dotLayers: [CAShapeLayer] = []
    /// 减动效用时现读，不在出生时定死（系统开关中途改即时生效）。
    private var reduceMotion: Bool { !BearyMotion.animated(true) }
    private var hasAnimated = false

    init(values: [Int]) {
        self.values = values
        super.init(frame: .zero)
        band1Layer.fillColor = AnnualReportPalette.paleGold.withAlphaComponent(0.65).cgColor
        band2Layer.fillColor = AnnualReportPalette.peach.withAlphaComponent(0.55).cgColor
        areaLayer.fillColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.14).cgColor
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.strokeColor = AnnualReportPalette.orange.cgColor
        lineLayer.lineWidth = 3
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        lineLayer.strokeEnd = 0
        layer.addSublayer(band1Layer)
        layer.addSublayer(band2Layer)
        layer.addSublayer(areaLayer)
        layer.addSublayer(lineLayer)
        isUserInteractionEnabled = false
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        // 审查批2-33：折线图读屏报结论句（最多月＋天数），不逐点读。
        isAccessibilityElement = true
        let peak = values.max() ?? 0
        let peakMonths = peak > 0 ? values.enumerated().filter { $0.element == peak }.map { $0.offset + 1 } : []
        if peakMonths.isEmpty {
            accessibilityLabel = NSLocalizedString("annual_report.chart_empty_label", comment: "")
        } else if peakMonths.count > 1 {
            let joined = peakMonths.map { String($0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            accessibilityLabel = String(format: AnnualReportCountCopy.text(.lineChartTied, count: peak), joined, peak)
        } else {
            accessibilityLabel = String(format: AnnualReportCountCopy.text(.lineChart, count: peak), peakMonths.first ?? 1, peak)
        }
    }

    required init?(coder: NSCoder) { return nil }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 页面开着开减动效：在途描边/淡入即时停、落终态。
    @objc private func reduceMotionChanged() {
        guard reduceMotion else { return }
        lineLayer.removeAllAnimations()
        lineLayer.strokeEnd = 1
        for dot in dotLayers { dot.removeAllAnimations(); dot.opacity = 1 }
    }

    private func point(at index: Int, maxValue: Int, scaleX: CGFloat, scaleY: CGFloat) -> CGPoint {
        let value = index < values.count ? values[index] : 0
        let x = (16 + CGFloat(index) * 310 / 11) * scaleX
        let y = maxValue > 0 ? (111 - 72 * CGFloat(value) / CGFloat(maxValue)) * scaleY : 111 * scaleY
        return CGPoint(x: x, y: y)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scaleX = bounds.width / 342
        let scaleY = bounds.height / 200
        let maxValue = values.max() ?? 0
        let scale = CGAffineTransform(scaleX: scaleX, y: scaleY)
        // 装饰色带（固定路径）。
        let band1 = UIBezierPath()
        band1.move(to: CGPoint(x: 0, y: 143))
        band1.addQuadCurve(to: CGPoint(x: 170, y: 135), controlPoint: CGPoint(x: 80, y: 117))
        band1.addQuadCurve(to: CGPoint(x: 342, y: 127), controlPoint: CGPoint(x: 260, y: 153))
        band1.addLine(to: CGPoint(x: 342, y: 200))
        band1.addLine(to: CGPoint(x: 0, y: 200))
        band1.close()
        band1.apply(scale)
        band1Layer.path = band1.cgPath
        band1Layer.frame = bounds
        let band2 = UIBezierPath()
        band2.move(to: CGPoint(x: 0, y: 161))
        band2.addQuadCurve(to: CGPoint(x: 220, y: 157), controlPoint: CGPoint(x: 120, y: 141))
        band2.addQuadCurve(to: CGPoint(x: 342, y: 149), controlPoint: CGPoint(x: 320, y: 173))
        band2.addLine(to: CGPoint(x: 342, y: 200))
        band2.addLine(to: CGPoint(x: 0, y: 200))
        band2.close()
        band2.apply(scale)
        band2Layer.path = band2.cgPath
        band2Layer.frame = bounds
        // 数据区与折线。
        let points = (0..<12).map { point(at: $0, maxValue: maxValue, scaleX: scaleX, scaleY: scaleY) }
        let area = UIBezierPath()
        if let first = points.first {
            area.move(to: first)
            for point in points.dropFirst() { area.addLine(to: point) }
            area.addLine(to: CGPoint(x: 326 * scaleX, y: 200 * scaleY))
            area.addLine(to: CGPoint(x: 16 * scaleX, y: 200 * scaleY))
            area.close()
        }
        areaLayer.path = area.cgPath
        areaLayer.frame = bounds
        let line = UIBezierPath()
        if let first = points.first {
            line.move(to: first)
            for point in points.dropFirst() { line.addLine(to: point) }
        }
        lineLayer.path = line.cgPath
        lineLayer.frame = bounds
        // 圆点：最佳月 r6.5 橙填，其余 r4.5 纸填、橙描边 2.5。
        for layer in dotLayers { layer.removeFromSuperlayer() }
        dotLayers = []
        for (index, point) in points.enumerated() {
            let isBest = values[index] == maxValue && maxValue > 0
            let dot = CAShapeLayer()
            dot.path = UIBezierPath(arcCenter: point, radius: isBest ? 6.5 : 4.5, startAngle: 0, endAngle: CGFloat.pi * 2, clockwise: true).cgPath
            dot.fillColor = (isBest ? AnnualReportPalette.orange : AnnualReportPalette.paper).cgColor
            dot.strokeColor = AnnualReportPalette.orange.cgColor
            dot.lineWidth = 2.5
            dot.opacity = (hasAnimated || reduceMotion) ? 1 : 0
            dot.name = isBest ? "best" : "normal"
            dot.frame = bounds
            layer.addSublayer(dot)
            dotLayers.append(dot)
        }
        if reduceMotion || hasAnimated {
            lineLayer.strokeEnd = 1
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        band1Layer.fillColor = AnnualReportPalette.paleGold.withAlphaComponent(0.65).cgColor
        band2Layer.fillColor = AnnualReportPalette.peach.withAlphaComponent(0.55).cgColor
        areaLayer.fillColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.14).cgColor
        for dot in dotLayers {
            dot.fillColor = (dot.name == "best" ? AnnualReportPalette.orange : AnnualReportPalette.paper).cgColor
            dot.strokeColor = AnnualReportPalette.orange.cgColor
        }
    }

    /// 入场：折线 1.4s 描边（0.15s 延迟）＋圆点依次淡入；减动效直接到终态。
    func animateIn() {
        guard !reduceMotion else { return }
        hasAnimated = true
        lineLayer.strokeEnd = 1
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = AnnualReportMetrics.lineDrawDuration
        draw.beginTime = CACurrentMediaTime() + AnnualReportMetrics.lineDrawDelay
        draw.fillMode = .backwards
        lineLayer.add(draw, forKey: "annualReportLineDraw")
        for (index, dot) in dotLayers.enumerated() {
            dot.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.3
            fade.beginTime = CACurrentMediaTime() + AnnualReportMetrics.lineDrawDelay + Double(index) * 0.04
            fade.fillMode = .backwards
            dot.add(fade, forKey: "annualReportDotFade")
        }
    }
}

/// P4 点阵年历卡：米白底＋描边＋圆角 14＋投影；365 点按当天篇数分档
/// （0 空、1 f1、2 f2、3 f3、4+ f4），按列错峰淡入。
private final class DotGridView: UIView {
    private let dayCounts: [Int: Int]
    private let daysInYear: Int
    private var dots: [UIView] = []
    private var heightConstraint: NSLayoutConstraint?
    /// 减动效用时现读，不在出生时定死。
    private var reduceMotion: Bool { !BearyMotion.animated(true) }

    init(dayOfYearCounts: [Int: Int], daysInYear: Int) {
        self.dayCounts = dayOfYearCounts
        self.daysInYear = daysInYear
        super.init(frame: .zero)
        backgroundColor = AnnualReportPalette.card
        layer.borderWidth = 1
        layer.borderColor = AnnualReportPalette.dotCardBorder.cgColor
        layer.cornerRadius = AnnualReportMetrics.dotCardRadius
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 9
        layer.shadowOffset = CGSize(width: 0, height: 6)
        isUserInteractionEnabled = false
        // 审查批2-33：点阵图读屏报结论句（写了几天／全年几天），点子不逐个读。
        isAccessibilityElement = true
        accessibilityLabel = String(format: NSLocalizedString("annual_report.chart_dot_label", comment: ""), dayCounts.values.filter { $0 > 0 }.count, daysInYear)
        for day in 1...daysInYear {
            let count = dayCounts[day] ?? 0
            let dot = UIView()
            dot.backgroundColor = color(for: count)
            dot.alpha = 0
            addSubview(dot)
            dots.append(dot)
        }
        let constraint = heightAnchor.constraint(equalToConstant: 0)
        constraint.isActive = true
        heightConstraint = constraint
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    /// 页面开着开减动效：错峰淡入即时停、全部显现。
    @objc private func reduceMotionChanged() {
        guard reduceMotion else { return }
        for dot in dots { dot.layer.removeAllAnimations(); dot.alpha = 1 }
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        layer.borderColor = AnnualReportPalette.dotCardBorder.cgColor
    }

    private func color(for count: Int) -> UIColor {
        switch count {
        case 0: return AnnualReportPalette.emptyBorder
        case 1: return AnnualReportPalette.peach
        case 2: return AnnualReportPalette.orangeLight
        case 3: return AnnualReportPalette.orange
        default: return AnnualReportPalette.clay
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let columns = AnnualReportMetrics.dotColumns
        let gap = AnnualReportMetrics.dotGap
        let innerWidth = bounds.width - AnnualReportMetrics.dotCardSidePadding * 2
        let dotSize = (innerWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)
        guard dotSize > 0 else { return }
        let rows = (daysInYear + columns - 1) / columns
        let totalHeight = AnnualReportMetrics.dotCardTopPadding
            + CGFloat(rows) * dotSize + CGFloat(max(rows - 1, 0)) * gap
            + AnnualReportMetrics.dotCardBottomPadding
        if let constraint = heightConstraint, abs(constraint.constant - totalHeight) > 0.5 {
            constraint.constant = totalHeight
        }
        for (index, dot) in dots.enumerated() {
            let column = index % columns
            let row = index / columns
            dot.frame = CGRect(
                x: AnnualReportMetrics.dotCardSidePadding + CGFloat(column) * (dotSize + gap),
                y: AnnualReportMetrics.dotCardTopPadding + CGFloat(row) * (dotSize + gap),
                width: dotSize, height: dotSize
            )
            dot.layer.cornerRadius = dotSize / 2
        }
    }

    /// 入场：按列错峰淡入（列号 × 12ms）；减动效直接显现。
    func animateIn() {
        if reduceMotion {
            for dot in dots { dot.alpha = 1 }
            return
        }
        for (index, dot) in dots.enumerated() {
            let column = index % AnnualReportMetrics.dotColumns
            UIView.animate(withDuration: AnnualReportMetrics.dotFadeDuration, delay: Double(column) * AnnualReportMetrics.dotStagger, options: [.curveEaseOut], animations: {
                dot.alpha = 1
            }, completion: nil)
        }
    }
}

/// 小熊裁切图（LogoHorizontal 资产，620×220 大写 Beary；裁 (30,10,189,204)，
//  按实际像素宽换算；静态缓存一次）。
private enum BearImage {
    static let image: UIImage? = {
        guard let source = UIImage(named: "LogoHorizontal"), let cg = source.cgImage else { return nil }
        let scale = CGFloat(cg.width) / 620
        let crop = CGRect(x: 30 * scale, y: 10 * scale, width: 189 * scale, height: 204 * scale)
        guard let cropped = cg.cropping(to: crop) else { return nil }
        return UIImage(cgImage: cropped, scale: source.scale, orientation: .up)
    }()
}

/// 数字滚动（count-up，1.1s ease-out cubic，千分位 en-US 分隔）。
private final class CountUpAnimator {
    private let label: UILabel
    private let target: Int
    private let duration: TimeInterval
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private let countUnitLabel: UILabel?
    private let countUnitKey: AnnualReportCountCopy.Key?
    private var lastUnitWasSingular: Bool?
    // 不走 BearyFormatters：此处写死 en_US 分组，与默认 locale 版不等价；
    // 已是类内 static 共享，保留原样。
    private static let formatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        return formatter
    }()

    init(label: UILabel, target: Int, duration: TimeInterval = AnnualReportMetrics.countUpDuration,
         unitLabel: UILabel? = nil, unitKey: AnnualReportCountCopy.Key? = nil) {
        self.label = label
        self.target = target
        self.duration = duration
        self.countUnitLabel = unitLabel
        self.countUnitKey = unitKey
        if let key = unitKey {
            unitLabel?.accessibilityLabel = AnnualReportCountCopy.text(key, count: target)
        }
        // 审查批2-32：读屏 label／value 恒为终值，滚动中间值不被读到。
        label.accessibilityLabel = Self.grouped(target)
        label.accessibilityValue = Self.grouped(target)
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    @objc private func reduceMotionChanged() {
        if !BearyMotion.animated(true) { stop() }
    }

    func start() {
        stop()
        label.accessibilityValue = Self.grouped(target)
        // 审查批2-32：减动效直设终值，不滚动。
        guard BearyMotion.animated(true) else {
            setDisplayedValue(target)
            return
        }
        setDisplayedValue(0)
        startTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        // count-up 限 30fps（18 新轻微 3）：数字滚动视觉无差，省逐帧格式化。
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        // 停在半途直设终值，不残留滚动中间值（start 会先 stop 再归零重滚，不受影响）。
        setDisplayedValue(target)
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - startTime
        let progress = (elapsed / duration).clampedToUnit
        let eased = 1 - pow(1 - progress, 3)
        setDisplayedValue(Int((Double(target) * eased).rounded()))
        if progress >= 1 { stop() }
    }

    private func setDisplayedValue(_ value: Int) {
        label.text = Self.grouped(value)
        let singular = value == 1
        if let unitLabel = countUnitLabel, let key = countUnitKey, lastUnitWasSingular != singular {
            unitLabel.text = AnnualReportCountCopy.text(key, count: value)
            lastUnitWasSingular = singular
        }
    }

    /// 千分位分组字符串（与 count-up 终态一致的 en-US 格式）。
    static func grouped(_ value: Int) -> String {
        formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }
}

/// 浮动动画（bob 2.6s：上下 7px＋旋转 ±4°，循环；additive，不改动视图原位置）。
private func bobAnimation(stagger: TimeInterval) -> CAAnimationGroup {
    let move = CABasicAnimation(keyPath: "position.y")
    move.fromValue = 0
    move.toValue = -AnnualReportMetrics.bobLift
    move.duration = AnnualReportMetrics.bobDuration / 2
    move.autoreverses = true
    move.isAdditive = true
    move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    let rotate = CABasicAnimation(keyPath: "transform.rotation.z")
    rotate.fromValue = -AnnualReportMetrics.bobRotation * CGFloat.pi / 180
    rotate.toValue = AnnualReportMetrics.bobRotation * CGFloat.pi / 180
    rotate.duration = AnnualReportMetrics.bobDuration / 2
    rotate.autoreverses = true
    rotate.isAdditive = true
    rotate.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    let group = CAAnimationGroup()
    group.animations = [move, rotate]
    group.duration = AnnualReportMetrics.bobDuration
    group.repeatCount = .infinity
    group.beginTime = CACurrentMediaTime() + stagger
    group.fillMode = .backwards
    return group
}

// MARK: - 报告控制器（v5：18 页；封面不占进度段，段数 = 可见页数 − 1）

final class BearyAnnualReportViewController: UIViewController, UIScrollViewDelegate, UIAdaptivePresentationControllerDelegate {
    var reviewSource: BearyReviewPresentation?

    private weak var reportShareItem: BearyReviewReportItem?
    private weak var annualShareSheet: UIActivityViewController?
    private weak var annualShareWindow: UIWindow?
    private weak var annualShareReader: AnnualReader?
    private weak var annualShareSource: BearyReviewPresentation?
    private var annualShareToken: UUID?

    // Only the same sheet may reopen this reader, and only after real dismissal.
    private func restorePhotosAfterShare(_ token: UUID) {
        guard annualShareToken == token, presentedViewController == nil,
              annualShareSheet?.presentingViewController == nil else { return }
        let openingReader = annualShareReader
        let sameHost = reader === openingReader && reviewSource === annualShareSource &&
            viewIfLoaded?.window === annualShareWindow && annualShareWindow != nil &&
            !isBeingDismissed && reviewSource?.canShareAnnualReport == true
        annualShareToken = nil
        annualShareSheet = nil; annualShareWindow = nil; annualShareReader = nil; annualShareSource = nil
        guard sameHost else {
            // Do not automatically grant a different window/source a new lease.
            // A genuine later appearance may independently establish authority.
            openingReader?.hide()
            openingReader?.endPhotoShare(token)
            return
        }
        openingReader?.endPhotoShare(token)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === annualShareSheet,
              let token = annualShareToken else { return }
        awaitShareDismissal(token)
    }

    private func awaitShareDismissal(_ token: UUID, remaining: Int = 30) {
        guard annualShareToken == token else { return }
        restorePhotosAfterShare(token)
        guard annualShareToken == token, remaining > 0 else { return }
        // UIKit can call its completion before its actual presentation dies.
        // Poll only this ended sheet for a bounded period; never revive under a modal.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.awaitShareDismissal(token, remaining: remaining - 1)
        }
    }

    func withdrawAnnualReport() {
        reportShareItem?.retire()
        reader?.retire()
        reader = nil
        album = nil
        pages.removeAll()
        entries.removeAll()
        data = AnnualReportData(entries: [], year: data.year)
        wordprint = nil
        guard isViewLoaded else { return }
        scrollView.delegate = nil
        stopAllEmotes()
        builtPages.removeAll()
        NotificationCenter.default.removeObserver(self)
        BearyReviewPresentation.clearOwnedContent(viewIfLoaded)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        reviewSource?.check()
        if let token = annualShareToken { restorePhotosAfterShare(token) }
        reader?.show()
    }
    private enum PageKind {
        case cover, quote, days, dots, words, bars, streak, night, photos, cities, wordsTags,
             hours, longest, seasons, moods, monthly, firstLast, weekday, trivia, final, plusLocked
    }

    private struct BuiltPage {
        let view: UIView
        let emotes: [(BearyEmoteView, TimeInterval)]
        let countUps: [CountUpAnimator]
        let animateIn: (() -> Void)?
    }

    private var reader: AnnualReader?
    private var annualGateLocked: Bool {
        guard let album else { return true }
        return BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: album.chapters.count, freePageCount: BearyPlusGate.freeAnnualReportPageCount,
            canUsePlus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser))
    }
    private var annualExportAllowed: Bool {
        guard let reader else { return album == nil && reviewSource?.canShareAnnualReport == true && !isPlusLocked && pages.last == .final }
        return reader.exportable && !annualGateLocked && reviewSource?.canShareAnnualReport == true
    }
    private func updateAnnualGate() {
        reviewSource?.check()
        guard let reader, reviewSource?.current == true else { return }
        let locked = annualGateLocked
        pages = visiblePages()
        if locked { reportShareItem?.retire() }
        reader.recheck(locked: locked)
    }
    private func mountAnnualReader(_ album: AnnualAlbum) {
        guard let openingSource = reviewSource, openingSource.canShareAnnualReport else { withdrawAnnualReport(); return }
        let reader = AnnualReader(album: album, locked: annualGateLocked)
        self.reader = reader
        reader.valid = { [weak self, weak reader, weak openingSource] in
            guard let self, let reader, let openingSource, self.reader === reader,
                  self.reviewSource === openingSource, openingSource.canShareAnnualReport,
                  !self.isBeingDismissed, self.viewIfLoaded?.window != nil else { return false }
            return true
        }
        reader.photoHostVisible = { [weak self, weak reader, weak openingSource] in
            guard let self, let reader, let openingSource else { return false }
            return self.reader === reader && self.reviewSource === openingSource &&
                self.viewIfLoaded?.window === reader.window && reader.window != nil &&
                self.presentedViewController == nil && self.annualShareToken == nil &&
                !self.isBeingDismissed
        }
        reader.captureSection = { [weak self, weak reader, weak openingSource] window in
            guard let self, let reader, let openingSource, self.reader === reader,
                  self.reviewSource === openingSource, self.viewIfLoaded?.window === window,
                  !self.isBeingDismissed else { return nil }
            return openingSource.captureAnnualSection(on: window)
        }
        reader.capturePhoto = { [weak self, weak reader, weak openingSource] photo, window in
            guard let self, let reader, let openingSource, self.reader === reader,
                  self.reviewSource === openingSource, self.viewIfLoaded?.window === window,
                  !self.isBeingDismissed, self.presentedViewController == nil else { return nil }
            return openingSource.captureAnnualPhoto(photo, on: window)
        }
        reader.admitAction = { [weak self, weak reader] in
            guard let self,let reader,self.reviewSource?.canShareAnnualReport == true else { return false }
            let locked = self.annualGateLocked
            if locked == reader.full { self.updateAnnualGate(); return false }
            return true
        }
        reader.requestCheck = { [weak self] in self?.updateAnnualGate() }
        reader.close = { [weak self] in self?.closeTapped() }
        reader.plus = { [weak self] in self?.openPlusForAnnualReport() }
        reader.export = { [weak self] button in self?.shareTapped(button) }
        view.backgroundColor = BearyReviewPaper.page
        view.addSubview(reader)
        reader.translatesAutoresizingMaskIntoConstraints = false
        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            reader.topAnchor.constraint(equalTo: guide.topAnchor),reader.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            reader.leadingAnchor.constraint(equalTo: guide.leadingAnchor),reader.trailingAnchor.constraint(equalTo: guide.trailingAnchor)
        ])
    }
    var album: AnnualAlbum?
    private var data: AnnualReportData
    private var entries: [Entry]
    private let accountKey: String
    private var pages: [PageKind] = []
    private var builtPages: [BuiltPage] = []
    private let scrollView = UIScrollView()
    private let topBar = UIView()
    private let topBarTitle = UILabel()
    private let topBarCloseButton = BearyGlassButton.navCircle(type: .system)
    private var segRow: AnnualReportPageControlView?
    /// 本次翻页由进度段 adjustable 发起（其 value 已播报，落定不重复报）。
    private var pageAnnouncementFromControl = false
    private var segFills: [UIView] = []
    private var currentIndex = 0
    /// 翻页动画的目标页：动画中 currentIndex 仍是出发页，落定才切换；
    /// 点按方向与连点都按目标页算，不会判反。
    private var targetIndex: Int?
    private var lastLaidOutWidth: CGFloat = 0
    private var wordprint: BearyProfilePersonalLogic.Wordprint?
    private var wordRowsStack: UIStackView?
    private var wordPlaceholder: UILabel?
    private var seasonWordPills: [UILabel] = []
    private var hasRebuiltForWordprint = false
    /// 免费预览页数（2026-12-20 Li 点头专家 48 第二批第 6 条）：封面、金句、
    /// 记录天数、点阵前 4 页免费看。轻截断（同日 Li 批准预览）：第 5 页起
    /// 不再逐页模糊，合并成一张锁定页（进度 4+1），其余锁定页免费档不建，
    /// 完整年度报告归 Plus。页数不足 5 页的年份全免费，不设门。
    /// 页数数值登记在 BearyPlusGate.freeAnnualReportPageCount。
    /// 当前已套用的门态；买完 Plus 返回翻转时整页重建解锁，不用重进页面。
    private var appliedPlusGate: Bool?
    /// 被合并进锁定页的真实页种（只留页种点名后面内容，不建页）。
    private var lockedPageKinds: [PageKind] = []

    private var isPlusLocked: Bool { pages.contains(.plusLocked) }

    /// 按当前 Plus 门算可见页：免费档前 4 页＋一张合并锁定页；
    /// Plus 或总页数不足时全页可见。门走 BearyPlusGate 唯一口径：
    /// 未登录恒非 Plus（开发者覆盖除外），离线宽限同回顾长页一扇门。
    /// 锁不锁的纯判定走 BearyPlusGateLogic（进单测 target）。
    private func visiblePages(excludeWordsTags: Bool = false) -> [PageKind] {
        let raw = Self.computePages(data: data, excludeWordsTags: excludeWordsTags)
        guard BearyPlusGateLogic.isAnnualReportLocked(
            pageCount: raw.count, freePageCount: BearyPlusGate.freeAnnualReportPageCount,
            canUsePlus: BearyPlusGate.canUsePlusFeature(
                user: SessionManager.shared.currentUser)) else {
            lockedPageKinds = []
            return raw
        }
        lockedPageKinds = Array(raw.dropFirst(BearyPlusGate.freeAnnualReportPageCount))
        return Array(raw.prefix(BearyPlusGate.freeAnnualReportPageCount)) + [.plusLocked]
    }

    /// 往年年报（5H）：文案里的「今年」只在看往年时换成带年份的版本，
    /// 看今年时原样不动。当前年按回顾口径日历（最新一篇时区）算。
    private var isPastYear: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if let now = BearyScreenshotSeed.annualInstant { return data.year < data.reviewCalendar.component(.year, from: now) }
        #endif
        return data.year < data.reviewCalendar.component(.year, from: Date())
    }

    /// 无参数文案的往年版：pastKey 的格式串带一个 %d（年份）。
    private func annualText(_ key: String, pastKey: String) -> String {
        isPastYear
            ? String(format: NSLocalizedString(pastKey, comment: ""), data.year)
            : NSLocalizedString(key, comment: "")
    }

    init(data: AnnualReportData, entries: [Entry], accountKey: String) {
        self.data = data
        self.entries = entries
        self.accountKey = accountKey
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    required init?(coder: NSCoder) { return nil }

    // MARK: 页面清单（没数据的页跳过，不留空态）

    private static func computePages(data: AnnualReportData, excludeWordsTags: Bool = false) -> [PageKind] {
        var pages: [PageKind] = [.cover, .quote]
        // 无篇的年份只出封面＋金句＋结尾，不出全零假结论页（入口本已拦 total=0，这里兜底）。
        if data.total > 0 {
            pages.append(.days)
            pages.append(.dots)
            if data.totalChars > 0 { pages.append(.words) }
            pages.append(.bars)
            pages.append(.streak)
        }
        if data.lateNight != nil { pages.append(.night) }
        if data.totalPhotos > 0 { pages.append(.photos) }
        if !data.cities.isEmpty { pages.append(.cities) }
        if !excludeWordsTags, !data.topTags.isEmpty || data.totalChars > 0 { pages.append(.wordsTags) }
        if data.peakHour != nil { pages.append(.hours) }
        if data.longestEntry != nil { pages.append(.longest) }
        if data.total > 0 { pages.append(.seasons) }
        if !data.moodTop3.isEmpty { pages.append(.moods) }
        if data.total > 0 { pages.append(.monthly) }
        // 只写 1 篇时首末是同一篇，不出重复双卡。
        if data.total > 1, data.firstEntry != nil, data.lastEntry != nil { pages.append(.firstLast) }
        if data.bestWeekday != nil { pages.append(.weekday) }
        if data.triviaFactsPresent { pages.append(.trivia) }
        pages.append(.final)
        return pages
    }

    // MARK: 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = AnnualReportPalette.paper
        pages = visiblePages()
        if let album { mountAnnualReader(album); return }
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        BearyReviewPaper.keepTopClear(scrollView)
        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.delegate = self
        view.addSubview(scrollView)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.cancelsTouchesInView = false
        scrollView.addGestureRecognizer(tap)
        buildPages()
        buildTopBar()
        loadWordprint()
        showPage(0)
        // 常驻 bob 门控变化即停／续当前页浮动（表情本身动画不动）。
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(persistentAnimationGateChanged),
                name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func persistentAnimationGateChanged() {
        guard isViewLoaded, view.window != nil,
              builtPages.indices.contains(currentIndex),
              !(isPlusLocked && currentIndex >= BearyPlusGate.freeAnnualReportPageCount) else { return }
        for (emote, stagger) in builtPages[currentIndex].emotes {
            if BearyMotion.allowsPersistentAnimation {
                emote.layer.add(bobAnimation(stagger: stagger), forKey: "annualReportBob")
            } else {
                emote.layer.removeAnimation(forKey: "annualReportBob")
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reviewSource?.check()
        guard reviewSource?.current != false else { return }
        if reader != nil { updateAnnualGate(); return }
        // 从 Plus 页买完返回：门态翻转即整页重建（锁定页换回真实页，
        // 或反之），停在当前下标不用重进；在锁定页买完正好落到
        // 第一张原锁定页。
        let gate = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        if let applied = appliedPlusGate, applied != gate {
            rebuildForGateChange()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if presentedViewController is UIActivityViewController {
            // The summary-only system item may continue, but no private photo
            // reads/cache survive leaving the report's visible window.
            reader?.discardMedia()
            reader?.paper.layer.contents = nil
        } else { reader?.hide() }
        // 退后台/关闭时停掉表情与数字滚动，不在离屏继续跑。
        stopAllEmotes()
    }

    /// 深浅切换时重贴当前页底色（插值色是解析后的静态色，不跟随 trait 自动变）。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        guard reader == nil, pages.indices.contains(currentIndex) else { return }
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard reader == nil else { return }
        let width = scrollView.bounds.width
        let height = scrollView.bounds.height
        guard width > 0, height > 0 else { return }
        // 页框与 contentSize 全由 buildPages 的约束链推导（frameLayoutGuide
        // 定页宽高、contentLayoutGuide 链式 leading），这里只在宽度变化
        // （旋转/分屏）时把 offset 停回当前页，不再手动写 page.frame——
        // frame 与页内约束混用时列宽按零宽求解、整页一字一行（152 真机）。
        if abs(width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = width
            scrollView.contentOffset = CGPoint(x: CGFloat(currentIndex) * width, y: 0)
        }
    }

    // MARK: 建页与顶栏

    private func buildPages() {
        builtPages = pages.map { buildPage($0) }
        for built in builtPages { scrollView.addSubview(built.view) }
        // 页框纯约束：每页宽高 = scrollView 可视框，横向链式 leading，
        // 首尾钉 contentLayoutGuide，contentSize 由约束推导。旧版页是
        // frame-based（translates 默认 true、初始 zero frame、布局时手动
        // 改 frame），页内内容列约束锚 page 宽，求解时拿到零/旧宽，
        // 列宽塌成一字宽、很多页文字一字一行竖排（152 真机金句页）；
        // 上一修的列宽下限 240@800 在零宽地基前必被打破，治不了根。
        var previous: UIView?
        for built in builtPages {
            let page = built.view
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                page.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                page.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
                page.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
                page.leadingAnchor.constraint(
                    equalTo: previous?.trailingAnchor ?? scrollView.contentLayoutGuide.leadingAnchor),
            ])
            previous = page
        }
        if let last = previous {
            last.trailingAnchor.constraint(
                equalTo: scrollView.contentLayoutGuide.trailingAnchor).isActive = true
        }
        // 表情建好即播，全部页一次建完会让离屏页一直播；先全停，进页再播。
        for built in builtPages {
            for (emote, _) in built.emotes { emote.stop() }
        }
        appliedPlusGate = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
    }

    /// 门态翻转后整页重建：页清单按新门重算，旧页摘掉、段行重建，
    /// 词表已到则回填新页；当前下标 clamp 后停回原位。
    private func rebuildForGateChange() {
        stopAllEmotes()
        for built in builtPages { built.view.removeFromSuperview() }
        wordRowsStack = nil
        wordPlaceholder = nil
        seasonWordPills = []
        pages = visiblePages(excludeWordsTags: hasRebuiltForWordprint)
        currentIndex = min(currentIndex, pages.count - 1)
        targetIndex = nil
        buildPages()
        buildSegments()
        lastLaidOutWidth = 0
        view.setNeedsLayout()
        view.layoutIfNeeded()
        scrollView.contentOffset = CGPoint(x: CGFloat(currentIndex) * scrollView.bounds.width, y: 0)
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
        updateTopBar()
        updatePageAccessibility()
        startPage(currentIndex)
        if let wordprint = wordprint {
            fillWordRows(with: wordprint)
            fillSeasonWords(with: wordprint)
        }
    }

    @objc private func openPlusForAnnualReport() {
        BearyPlusGate.presentPlusPage(from: self)
    }

    private func buildTopBar() {
        topBar.translatesAutoresizingMaskIntoConstraints = false
        // Keep the continuous interpolated page behind the controls while scrubbing.
        topBar.backgroundColor = .clear
        topBar.isUserInteractionEnabled = false
        view.addSubview(topBar)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AnnualReportMetrics.topBarTop),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: AnnualReportMetrics.topBarSide),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -AnnualReportMetrics.topBarSide),
            topBar.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.topBarRowHeight + AnnualReportMetrics.segTop + AnnualReportMetrics.segHeight),
        ])
        // 标题行：居中标题＋右侧 ×（44pt 命中）。
        let titleRow = UIView()
        titleRow.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(titleRow)
        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: topBar.topAnchor),
            titleRow.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            titleRow.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            titleRow.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.topBarRowHeight),
        ])
        topBarTitle.translatesAutoresizingMaskIntoConstraints = false
        topBarTitle.font = BearyDynamicType.annualCappedPageTitleFont()
        topBarTitle.adjustsFontForContentSizeCategory = true
        topBarTitle.textAlignment = .center
        topBarTitle.text = String(format: NSLocalizedString("annual_report.topbar_title", comment: ""), data.year)
        titleRow.addSubview(topBarTitle)
        // 标题居中但不压右侧 ×：左右各留 68，居中降 defaultHigh，长标题先截断。
        let titleCenterX = topBarTitle.centerXAnchor.constraint(equalTo: titleRow.centerXAnchor)
        titleCenterX.priority = .defaultHigh
        NSLayoutConstraint.activate([
            titleCenterX,
            topBarTitle.centerYAnchor.constraint(equalTo: titleRow.centerYAnchor),
            topBarTitle.leadingAnchor.constraint(greaterThanOrEqualTo: titleRow.leadingAnchor, constant: 68),
            topBarTitle.trailingAnchor.constraint(lessThanOrEqualTo: titleRow.trailingAnchor, constant: -68),
        ])
        // × 不放在顶栏里（顶栏不接手势、点按要透给滚动视图翻页），而是直接挂在
        // view 上、与标题行右端对齐；封面页与顶栏一起隐藏（封面自带 ×）。
        topBarCloseButton.translatesAutoresizingMaskIntoConstraints = false
        topBarCloseButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        topBarCloseButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        topBarCloseButton.accessibilityLabel = NSLocalizedString("annual_report.close", comment: "")
        view.addSubview(topBarCloseButton)
        NSLayoutConstraint.activate([
            topBarCloseButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AnnualReportMetrics.topBarTop - 8),
            topBarCloseButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -AnnualReportMetrics.topBarSide - 6),
            topBarCloseButton.widthAnchor.constraint(equalToConstant: 44),
            topBarCloseButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        buildSegments()
        updateTopBar()
    }

    /// 进度段（页数 − 1 段，封面不占段）；重建页面后只重建段行，不动标题与 ×。
    private func buildSegments() {
        segRow?.removeFromSuperview()
        segRow = nil
        segFills = []
        let row = AnnualReportPageControlView()
        // 审查批2-33：进度段作 adjustable 页码元素（上下滑翻页，value 报第几页）。
        row.isAccessibilityElement = true
        row.accessibilityTraits = .adjustable
        row.accessibilityLabel = NSLocalizedString("annual_report.page_label", comment: "")
        row.onIncrement = { [weak self] in
            guard let self = self else { return }
            // adjustable 自身会播报新 value，落定播报跳过防双报（封面除外）。
            self.pageAnnouncementFromControl = true
            self.goToPage(min((self.targetIndex ?? self.currentIndex) + 1, self.pages.count - 1))
        }
        row.onDecrement = { [weak self] in
            guard let self = self else { return }
            self.pageAnnouncementFromControl = true
            self.goToPage(max((self.targetIndex ?? self.currentIndex) - 1, 0))
        }
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = AnnualReportMetrics.segGap
        row.distribution = .fillEqually
        topBar.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topBar.topAnchor, constant: AnnualReportMetrics.topBarRowHeight + AnnualReportMetrics.segTop),
            row.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            row.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.segHeight),
        ])
        segRow = row
        // 锁定档进度 4+1（预览定版）：4 段免费页走满＋1 段锁定页轨道，
        // 停在锁定页时前 4 段亮、末段不亮；Plus 档段数＝页数−1 照旧。
        let segmentCount = isPlusLocked ? BearyPlusGate.freeAnnualReportPageCount + 1 : max(pages.count - 1, 1)
        for _ in 0..<segmentCount {
            let track = UIView()
            track.backgroundColor = AnnualReportPalette.segTrack
            track.layer.cornerRadius = AnnualReportMetrics.segRadius
            let fill = UIView()
            fill.backgroundColor = AnnualReportPalette.orange
            fill.layer.cornerRadius = AnnualReportMetrics.segRadius
            fill.translatesAutoresizingMaskIntoConstraints = false
            track.addSubview(fill)
            NSLayoutConstraint.activate([
                fill.topAnchor.constraint(equalTo: track.topAnchor),
                fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
                fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
                fill.trailingAnchor.constraint(equalTo: track.trailingAnchor),
            ])
            fill.isHidden = true
            row.addArrangedSubview(track)
            segFills.append(fill)
        }
    }

    /// 顶栏只在封面之后显示；深夜页走纸白（标题／×／走完段），其余页走墨色／橙色。
    private func updateTopBar() {
        topBar.isHidden = currentIndex == 0
        topBarCloseButton.isHidden = currentIndex == 0
        segRow?.accessibilityValue = String(format: NSLocalizedString("annual_report.page_value", comment: ""), currentIndex + 1, pages.count)
        let isNight = pages[currentIndex] == .night
        let foreground = isNight ? AnnualReportPalette.paper : AnnualReportPalette.ink
        topBarTitle.textColor = foreground
        topBarCloseButton.tintColor = foreground
        for (index, fill) in segFills.enumerated() {
            fill.isHidden = index >= currentIndex
            fill.backgroundColor = isNight ? AnnualReportPalette.paper : AnnualReportPalette.orange
        }
    }

    // MARK: 翻页

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: scrollView)
        var target: UIView? = scrollView.hitTest(location, with: nil)
        while let current = target {
            if current is UIControl { return }
            target = current.superview
        }
        let pageWidth = scrollView.bounds.width
        guard pageWidth > 0 else { return }
        // 左右区按可见位置判断：location 是内容坐标，减当前 offset 才是手指在屏幕上的位置；
        // 目标页只算下一页基准，动画未落定时连点右侧继续前进、不判反退回。
        let baseIndex = targetIndex ?? currentIndex
        let xInVisiblePage = location.x - scrollView.contentOffset.x
        if xInVisiblePage < pageWidth * 0.34 {
            goToPage(baseIndex - 1)
        } else {
            goToPage(baseIndex + 1)
        }
    }

    private func goToPage(_ index: Int) {
        let clamped = min(max(index, 0), pages.count - 1)
        guard clamped != (targetIndex ?? currentIndex) else { return }
        targetIndex = clamped
        // 目标一确定就启动入场，页面滑入过程中动画同步进行，不等落定才从空白播。
        if clamped != currentIndex { startPage(clamped) }
        let animated = BearyMotion.animated(true)
        scrollView.setContentOffset(CGPoint(x: CGFloat(clamped) * scrollView.bounds.width, y: 0), animated: animated)
        if !animated { pageChanged(to: clamped) }
    }

    @objc private func closeTapped() {
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func startTapped() {
        goToPage(1)
    }

    @objc private func replayTapped() {
        goToPage(0)
    }

    /// 滚动中：根视图底色按手指进度在相邻两页底色之间插值（点按翻页的 animated 滚动
    /// 也会走这里，时长约 0.35–0.4s，与翻页动画同步；深夜页↔浅色页过渡最明显）。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0, pages.count > 1 else { return }
        let progress = min(max(scrollView.contentOffset.x / width, 0), CGFloat(pages.count - 1))
        let fromIndex = Int(floor(progress))
        let toIndex = min(fromIndex + 1, pages.count - 1)
        let fraction = progress - CGFloat(fromIndex)
        view.backgroundColor = AnnualReportPalette.interpolatedColor(
            from: pageBackgroundColor(for: pages[fromIndex]),
            to: pageBackgroundColor(for: pages[toIndex]),
            fraction: fraction,
            traitCollection: traitCollection
        )
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        // 抓停/改向时作废旧目标，点按基准回到当前页。
        targetIndex = nil
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint, targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        let target = min(max(Int((targetContentOffset.pointee.x / width).rounded()), 0), pages.count - 1)
        targetIndex = target
        if target != currentIndex { startPage(target) }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 慢拖停稳松手没有减速回调，这里直接落定，避免状态停在上一页。
        guard !decelerate else { return }
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        pageChanged(to: Int((scrollView.contentOffset.x / width).rounded()))
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        pageChanged(to: Int((scrollView.contentOffset.x / width).rounded()))
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 0 else { return }
        pageChanged(to: Int((scrollView.contentOffset.x / width).rounded()))
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
    }

    private func pageChanged(to index: Int) {
        let clamped = min(max(index, 0), pages.count - 1)
        targetIndex = nil
        guard clamped != currentIndex else { return }
        stopPage(currentIndex)
        currentIndex = clamped
        updateTopBar()
        updatePageAccessibility()
        // R2 G-27：翻页落定播报页码（复用进度段 value 文案）；回封面时
        // 进度段随顶栏隐藏，播报是唯一落点确认。焦点不强抢，滑动态势
        // 翻页的用户焦点仍在原元素附近、由系统按新树落位。
        let fromControl = pageAnnouncementFromControl
        pageAnnouncementFromControl = false
        if UIAccessibility.isVoiceOverRunning, !(fromControl && currentIndex > 0) {
            UIAccessibility.post(
                notification: .announcement,
                argument: String(format: NSLocalizedString("annual_report.page_value", comment: ""),
                                 currentIndex + 1, pages.count))
        }
        // 入场已在目标确定时启动；这里不重复启动，避免动画重播一遍。
    }

    /// 离屏页对 VoiceOver 隐藏，只读当前页。
    private func updatePageAccessibility() {
        for (index, built) in builtPages.enumerated() {
            built.view.accessibilityElementsHidden = index != currentIndex
        }
    }

    private func showPage(_ index: Int) {
        currentIndex = min(max(index, 0), pages.count - 1)
        targetIndex = nil
        view.backgroundColor = pageBackgroundColor(for: pages[currentIndex])
        updateTopBar()
        updatePageAccessibility()
        startPage(currentIndex)
    }

    private func startPage(_ index: Int) {
        guard builtPages.indices.contains(index) else { return }
        let built = builtPages[index]
        for (emote, stagger) in built.emotes {
            if BearyMotion.animated(true) {
                emote.replayFromStart()
                // bob 是常驻无限浮动：低电量时只停浮动，表情照播。
                if BearyMotion.allowsPersistentAnimation {
                    emote.layer.add(bobAnimation(stagger: stagger), forKey: "annualReportBob")
                } else {
                    emote.layer.removeAnimation(forKey: "annualReportBob")
                }
            } else {
                // 减动效：表情停在首帧，不播 Lottie 也不浮动。
                emote.stop()
            }
        }
        built.animateIn?()
    }

    private func stopPage(_ index: Int) {
        guard builtPages.indices.contains(index) else { return }
        let built = builtPages[index]
        for (emote, _) in built.emotes {
            emote.layer.removeAnimation(forKey: "annualReportBob")
            emote.stop()
        }
        for countUp in built.countUps { countUp.stop() }
    }

    private func stopAllEmotes() {
        for (index, _) in builtPages.enumerated() { stopPage(index) }
    }

    // MARK: 常写的词（异步回填）

    private func loadWordprint() {
        BearyProfilePersonalLogic.wordprintAsync(
            accountKey: accountKey, entries: entries, year: data.year, isOwn: true,
            limit: 5, calendar: data.reviewCalendar
        ) { [weak self] wordprint in
            guard let self, self.reviewSource?.current != false else { return }
            self.wordprint = wordprint
            self.applyWordprint(wordprint)
        }
    }

    private func applyWordprint(_ wordprint: BearyProfilePersonalLogic.Wordprint) {
        // 词表到了为空且无标签：整页移除并重建（下标 clamp）。
        if wordprint.items.isEmpty, data.topTags.isEmpty, pages.contains(.wordsTags), !hasRebuiltForWordprint {
            hasRebuiltForWordprint = true
            rebuildPages(excludingWordsTags: true)
            return
        }
        fillWordRows(with: wordprint)
        fillSeasonWords(with: wordprint)
    }

    private func rebuildPages(excludingWordsTags: Bool) {
        // 删页在当前页之前时下标前移一格，停留在同一内容页。
        let removedIndex = pages.firstIndex(of: .wordsTags)
        stopAllEmotes()
        for built in builtPages { built.view.removeFromSuperview() }
        wordRowsStack = nil
        wordPlaceholder = nil
        seasonWordPills = []
        pages = visiblePages(excludeWordsTags: excludingWordsTags)
        if let removedIndex = removedIndex, removedIndex < currentIndex {
            currentIndex -= 1
        }
        targetIndex = nil
        buildPages()
        // 顶栏段数跟着新页数走（只重建段行）。
        buildSegments()
        lastLaidOutWidth = 0
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let clamped = min(currentIndex, pages.count - 1)
        currentIndex = clamped
        scrollView.contentOffset = CGPoint(x: CGFloat(clamped) * scrollView.bounds.width, y: 0)
        view.backgroundColor = pageBackgroundColor(for: pages[clamped])
        updateTopBar()
        updatePageAccessibility()
        startPage(clamped)
        if let wordprint = wordprint {
            fillWordRows(with: wordprint)
            fillSeasonWords(with: wordprint)
        }
    }

    /// 词行回填（P11）：词＋“N 篇”＋12 点条（亮起数 = 篇数，上限 12）＋“×N”出现次数。
    private func fillWordRows(with wordprint: BearyProfilePersonalLogic.Wordprint) {
        guard let stack = wordRowsStack else { return }
        wordPlaceholder?.removeFromSuperview()
        wordPlaceholder = nil
        // 词表为空但有标签：隐藏词节标题与分隔线，不留空白节。
        if wordprint.items.isEmpty {
            stack.isHidden = true
            stack.superview?.viewWithTag(9101)?.isHidden = true
            if !data.topTags.isEmpty {
                stack.superview?.viewWithTag(9102)?.isHidden = true
            }
        }
        for subview in stack.arrangedSubviews { stack.removeArrangedSubview(subview); subview.removeFromSuperview() }
        let maxDoc = wordprint.items.map({ $0.docCount }).max() ?? 0
        for item in wordprint.items {
            stack.addArrangedSubview(wordRow(word: item.word, docCount: item.docCount, totalCount: item.totalCount, maxDoc: maxDoc))
        }
    }

    /// 当季 top 词（P14）：同一张 wordprint 的月分布按季加总；平手沿用全局排序。
    private func fillSeasonWords(with wordprint: BearyProfilePersonalLogic.Wordprint) {
        let seasonMonths: [[Int]] = [[3, 4, 5], [6, 7, 8], [9, 10, 11], [12, 1, 2]]
        for (index, months) in seasonMonths.enumerated() {
            guard seasonWordPills.indices.contains(index) else { continue }
            var bestWord: String?
            var bestCount = 0
            for item in wordprint.items {
                let count = months.reduce(0) { $0 + (item.monthDocCounts[$1] ?? 0) }
                if count > bestCount {
                    bestCount = count
                    bestWord = item.word
                }
            }
            seasonWordPills[index].text = bestWord
            seasonWordPills[index].isHidden = bestWord == nil
        }
    }

    // MARK: 分享（结尾页渲染成图走系统分享；渲染失败回落文字摘要）

    @objc private func shareTapped(_ sender: UIButton) {
        guard let source = reviewSource, source.canShareAnnualReport,
              presentedViewController == nil, sender.isDescendant(of: view) else { return }
        if reader != nil, !annualExportAllowed { return }
        guard !isPlusLocked, pages.last == .final else {
            shareTextFallback(from: sender, source: source)
            return
        }
        let image: UIImage
        if let reader {
            let summary = AnnualKeepsake(data)
            #if DEBUG && targetEnvironment(simulator)
            let candidate = BearyScreenshotSeed.annualTextFailure ? nil : summary.image(reader.paper)
            #else
            let candidate = summary.image(reader.paper)
            #endif
            guard let rendered = candidate else {
                shareTextFallback(from: sender, source: source)
                return
            }
            image = rendered
        } else {
            let card = makeAnnualShareCard()
            card.frame = CGRect(x: 0, y: 0, width: 360, height: 520)
            card.layoutIfNeeded()
            let renderer = UIGraphicsImageRenderer(size: card.bounds.size)
            image = renderer.image { context in card.layer.render(in: context.cgContext) }
        }
        guard let cgImage = image.cgImage, cgImage.width > 0, cgImage.height > 0 else {
            shareTextFallback(from: sender, source: source)
            return
        }
        BearyReviewHandoff.deliver(image, allowed: {
            self.reviewSource === source && source.canShareAnnualReport && !self.isPlusLocked && self.pages.last == .final && self.annualExportAllowed
        }) { card in
            presentReportShare(.image(card), source: source, from: sender)
        }
    }

    /// 分享专用卡（离屏渲染，不进页面层级）：明信片描边＋小熊＋
    /// 年份标题＋篇数摘要＋结尾句＋页脚，无任何按钮。卡面恒浅纸面，
    /// 深色模式下分享出去也是同一张纸卡。
    private func makeAnnualShareCard() -> UIView {
        let card = UIView()
        card.backgroundColor = AnnualReportPalette.paper
        let border = PostcardBorderView()
        border.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(border)
        let column = UIStackView()
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.alignment = .center
        column.spacing = BearySpace.lg
        card.addSubview(column)
        let bear = UIImageView(image: BearImage.image)
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.contentMode = .scaleAspectFit
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = BearyDynamicType.annualReportCoverTitleFont()
        title.textColor = AnnualReportPalette.ink
        title.textAlignment = .center
        title.numberOfLines = 0
        title.text = String(format: NSLocalizedString("annual_report.topbar_title", comment: ""), data.year)
        let summary = UILabel()
        summary.translatesAutoresizingMaskIntoConstraints = false
        summary.font = BearyDynamicType.annualPaperSecondaryFont()
        summary.textColor = AnnualReportPalette.gray
        summary.textAlignment = .center
        summary.numberOfLines = 0
        summary.text = shareSummaryText()
        let finalLine = UILabel()
        finalLine.translatesAutoresizingMaskIntoConstraints = false
        finalLine.font = BearyDynamicType.annualReportFinalLineFont()
        finalLine.textColor = AnnualReportPalette.ink
        finalLine.textAlignment = .center
        finalLine.numberOfLines = 0
        finalLine.text = NSLocalizedString("annual_report.final_line", comment: "")
        let foot = UILabel()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.font = BearyDynamicType.annualPaperSecondaryFont()
        foot.textColor = AnnualReportPalette.gray
        foot.textAlignment = .center
        foot.text = String(data.year) + NSLocalizedString("annual_report.final_foot_suffix", comment: "")
        for arranged in [bear, title, summary, finalLine, foot] {
            column.addArrangedSubview(arranged)
        }
        NSLayoutConstraint.activate([
            border.topAnchor.constraint(equalTo: card.topAnchor, constant: AnnualReportMetrics.postcardInset),
            border.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -AnnualReportMetrics.postcardInset),
            border.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: AnnualReportMetrics.postcardInset),
            border.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -AnnualReportMetrics.postcardInset),
            column.centerYAnchor.constraint(equalTo: card.centerYAnchor),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 36),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -36),
            bear.widthAnchor.constraint(equalToConstant: 118),
            bear.heightAnchor.constraint(equalToConstant: 118 * 204 / 189),
            title.widthAnchor.constraint(equalTo: column.widthAnchor),
            summary.widthAnchor.constraint(equalTo: column.widthAnchor),
            finalLine.widthAnchor.constraint(equalTo: column.widthAnchor),
            foot.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        column.setCustomSpacing(28, after: summary)
        return card
    }

    /// 分享摘要一句（卡面与文字回落共用）：往年版不说「今年」。
    private func shareSummaryText() -> String {
        String(format: NSLocalizedString(
            isPastYear ? "annual_report.share_fallback_past" : "annual_report.share_fallback",
            comment: ""), data.year, data.total, data.writtenDays.count)
    }

    private func shareTextFallback(from sender: UIButton, source: BearyReviewPresentation) {
        let summary = shareSummaryText()
        BearyReviewHandoff.deliver(summary, allowed: {
            self.reviewSource === source && source.canShareAnnualReport && self.annualExportAllowed
        }) { text in
            presentReportShare(.text(text), source: source, from: sender)
        }
    }

    private func presentReportShare(_ payload: BearyReviewReportItem.Payload,
                                    source: BearyReviewPresentation, from sender: UIButton) {
        let requiresSection = reader != nil
        let originalSection = reader?.sectionPermit
        guard !requiresSection || (originalSection?.isCurrent == true && viewIfLoaded?.window != nil) else { return }
        let item = BearyReviewReportItem(payload) { [weak self, weak source] sheet in
            guard let self, let source, self.reviewSource === source, !self.isBeingDismissed,
                  self.presentedViewController === sheet else { return false }
            return source.canShareAnnualReport && self.annualExportAllowed
                && (!requiresSection || originalSection?.isCurrent == true)
        }
        let activity = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        guard reviewSource === source, source.canShareAnnualReport, annualExportAllowed, !isBeingDismissed,
              (!requiresSection || originalSection?.isCurrent == true),
              presentedViewController == nil, sender.isDescendant(of: view) else { item.finish(); return }
        reportShareItem?.retire()
        reportShareItem = item
        item.bind(activity)
        #if DEBUG && targetEnvironment(simulator)
        if BearyScreenshotSeed.annualInstant != nil {
            // Observe the actual payload after the normal admission checks. No destination is selected.
            switch payload {
            case .image(let image):
                let size = image.cgImage.map { "\($0.width)x\($0.height)" } ?? "missing"
                activity.view.accessibilityIdentifier = "annual.image." + size
            case .text(let text):
                let expected = "My 2026 annual report: entries 16, days written 16."
                activity.view.accessibilityIdentifier = text == expected && isPastYear ? "annual.text.past.2026.16" : "annual.text.mismatch"
            }
        }
        #endif
        let token = UUID()
        if let reader, let window = viewIfLoaded?.window {
            annualShareToken = token; annualShareSheet = activity
            annualShareWindow = window; annualShareReader = reader; annualShareSource = source
            #if DEBUG && targetEnvironment(simulator)
            let wasExecuting = reader.shareProbeExecuting
            #endif
            reader.pausePhotosForShare(token)
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-AnnualSharePauseProbe") {
                activity.view.accessibilityIdentifier = reader.consumeSharePauseProbe(wasExecuting) ?
                    "annual.share.paused" : "annual.share.pause.failed"
            }
            #endif
        }
        activity.presentationController?.delegate = self
        BearyShareSheet.present(activity, from: self, sourceView: sender, sourceRect: sender.bounds) {
            [weak self, weak item] _, _, _, _ in
            item?.finish()
            DispatchQueue.main.async {
                self?.awaitShareDismissal(token)
            }
        }
        activity.presentationController?.delegate = self
        if presentedViewController !== activity { restorePhotosAfterShare(token) }
    }
}

// MARK: - 建页小件

/// 和纸胶带（92×22，卡片顶 -11 居中，转 -2°，底色浅橙 55%，左右白虚线边，投影）。
private final class TapeView: UIView {
    private let edgeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = AnnualReportPalette.orangeLight.withAlphaComponent(0.55)
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.14
        layer.shadowRadius = 2.5
        layer.shadowOffset = CGSize(width: 0, height: 2)
        edgeLayer.strokeColor = UIColor.white.withAlphaComponent(0.65).cgColor
        edgeLayer.lineWidth = 1
        edgeLayer.lineDashPattern = [4, 3]
        edgeLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(edgeLayer)
        transform = CGAffineTransform(rotationAngle: -2 * CGFloat.pi / 180)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        edgeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 1, y: 0))
        path.addLine(to: CGPoint(x: 1, y: bounds.height))
        path.move(to: CGPoint(x: bounds.width - 1, y: 0))
        path.addLine(to: CGPoint(x: bounds.width - 1, y: bounds.height))
        edgeLayer.path = path.cgPath
    }
}

/// 虚线横线（票根中间行两侧，1.5px 虚线 #D8C9AE）。
private final class DashedLineView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.strokeColor = UIColor(red: 216 / 255, green: 201 / 255, blue: 174 / 255, alpha: 1).cgColor
        shapeLayer.lineWidth = 1.5
        shapeLayer.lineDashPattern = [5, 4]
        shapeLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        let path = UIBezierPath()
        path.move(to: CGPoint(x: 0, y: bounds.height / 2))
        path.addLine(to: CGPoint(x: bounds.width, y: bounds.height / 2))
        shapeLayer.path = path.cgPath
    }
}

private extension BearyAnnualReportViewController {
    /// 页底板：底色＋全页纸纹＋裁剪（月亮轨道伸出左沿时按预览裁掉）。
    /// 故事页（透明：底色由根视图按翻页进度插值提供，见 scrollViewDidScroll；
    /// 分享渲染时再由 shareTapped 按末页底色垫底）。
    func makePage() -> UIView {
        let page = UIView()
        // 页框走 buildPages 约束链（见该处注释），绝不 frame-based：
        // translates 默认 true＋zero frame 会让页内列宽按零宽求解竖排。
        page.translatesAutoresizingMaskIntoConstraints = false
        page.backgroundColor = .clear
        page.clipsToBounds = true
        // 页一造好就挂进 scrollView：建页期间页内多处锚 view.safeAreaLayoutGuide
        // 激活约束，页游离时两端无共同祖先、打开年度报告即崩（140 实证）。
        scrollView.addSubview(page)
        let grain = PaperGrainView()
        grain.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(grain)
        NSLayoutConstraint.activate([
            grain.topAnchor.constraint(equalTo: page.topAnchor),
            grain.bottomAnchor.constraint(equalTo: page.bottomAnchor),
            grain.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            grain.trailingAnchor.constraint(equalTo: page.trailingAnchor),
        ])
        return page
    }

    /// 内容画布横向约束：窄屏左右留 side，宽屏上限 cap 居中
    /// （年报/Fancy 沉浸页内容列上限 600，与全站内容列同口径；
    /// 背景纸色/纸纹/底带本体仍全宽）。宽度等式 999 钉常态宽、
    /// required 上限在宽屏仍胜出；750 与多行标签压缩阻力同级，
    /// solver 会把列塌成一字宽、标签一字一行（148 真机引言页）。
    func constrainCanvas(_ canvas: UIView, on page: UIView, side: CGFloat, cap: CGFloat) {
        let widthEquality = canvas.widthAnchor.constraint(
            equalTo: page.widthAnchor, constant: -side * 2)
        widthEquality.priority = UILayoutPriority(999)
        // 宽下限 240@800：子件固定宽总和超列宽时 solver 只能压缩子件，
        // 不许把内容列塌窄（塌窄即多行标签一字一行、整页竖排）；下限
        // 取常数避开宽屏 cap 600 与 page-2side 下限的必冲突。
        let widthFloor = canvas.widthAnchor.constraint(greaterThanOrEqualToConstant: 240)
        widthFloor.priority = UILayoutPriority(800)
        NSLayoutConstraint.activate([
            canvas.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            canvas.leadingAnchor.constraint(
                greaterThanOrEqualTo: page.leadingAnchor, constant: side),
            canvas.trailingAnchor.constraint(
                lessThanOrEqualTo: page.trailingAnchor, constant: -side),
            canvas.widthAnchor.constraint(lessThanOrEqualToConstant: cap),
            widthEquality,
            widthFloor,
        ])
    }

    /// 内容列（左右 24、宽屏上限 600 居中，顶 = safeArea.top + top；
    /// 高度由内部竖排决定）。fill 列内 arranged 件不得带 required
    /// 定宽/分数宽（会反钉列宽竖排），定宽件先包容器再入列。
    func contentColumn(on page: UIView, top: CGFloat) -> UIStackView {
        let column = UIStackView()
        column.translatesAutoresizingMaskIntoConstraints = false
        column.axis = .vertical
        column.alignment = .fill
        page.addSubview(column)
        column.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor, constant: top).isActive = true
        constrainCanvas(column, on: page,
                        side: AnnualReportMetrics.pageSide,
                        cap: BearyDesktop.columnWidth)
        return column
    }

    /// 标题行（16 bold＋下波浪线 84×7，标题下 2pt；居中时波浪线居中）。
    func kickerView(_ text: String, centered: Bool = false, color: UIColor = AnnualReportPalette.ink) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualReportKickerFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.text = text
        container.addSubview(label)
        let wave = SquiggleView()
        wave.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(wave)
        if centered {
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: container.topAnchor),
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                wave.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
                wave.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                wave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveWidth),
                wave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveHeight),
                wave.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: container.topAnchor),
                label.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                wave.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
                wave.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                wave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveWidth),
                wave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveHeight),
                wave.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }
        return container
    }

    /// 大数字行：数字（count-up 目标，由调用方建）＋单位（30／紧凑 26），
    /// 下波浪线 112×9（紧凑 84×9），左 4、与数字底重叠 2。
    func bignumView(numberLabel: UILabel, unit: String, compact: Bool = false, unitColor: UIColor = AnnualReportPalette.ink, centered: Bool = false, unitLabel: UILabel? = nil) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .lastBaseline
        row.spacing = BearySpace.xs
        container.addSubview(row)
        row.addArrangedSubview(numberLabel)
        let unitLabel = unitLabel ?? UILabel()
        unitLabel.translatesAutoresizingMaskIntoConstraints = false
        unitLabel.font = compact ? BearyDynamicType.annualReportUnitCompactFont() : BearyDynamicType.annualReportUnitFont()
        unitLabel.adjustsFontForContentSizeCategory = true
        unitLabel.textColor = unitColor
        unitLabel.text = unit
        row.addArrangedSubview(unitLabel)
        let wave = SquiggleView()
        wave.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(wave)
        if centered {
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: container.topAnchor),
                row.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                wave.topAnchor.constraint(equalTo: row.bottomAnchor, constant: -AnnualReportMetrics.bignumWaveOverlap),
                wave.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                wave.widthAnchor.constraint(equalToConstant: compact ? AnnualReportMetrics.bignumWaveCompactWidth : AnnualReportMetrics.bignumWaveWidth),
                wave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.bignumWaveHeight),
                wave.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        } else {
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: container.topAnchor),
                row.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                row.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor),
                wave.topAnchor.constraint(equalTo: row.bottomAnchor, constant: -AnnualReportMetrics.bignumWaveOverlap),
                wave.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 4),
                wave.widthAnchor.constraint(equalToConstant: compact ? AnnualReportMetrics.bignumWaveCompactWidth : AnnualReportMetrics.bignumWaveWidth),
                wave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.bignumWaveHeight),
                wave.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            ])
        }
        return container
    }

    /// 数字标签（96／紧凑 64，衬线 semibold；初始 0，count-up 填充）。
    func bignumNumberLabel(compact: Bool = false, color: UIColor = AnnualReportPalette.ink) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = compact ? BearyDynamicType.annualReportBignumCompactFont() : BearyDynamicType.annualReportBignumFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.text = "0"
        return label
    }

    /// 备注行（13 灰，行高 1.7；加粗部分走橙色）。
    func noteLabel(_ text: String, color: UIColor = AnnualReportPalette.gray) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualPaperSecondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.7
        label.attributedText = NSAttributedString(string: text, attributes: [.paragraphStyle: style])
        return label
    }

    /// 备注行（富文本：加粗段橙色加粗，其余灰）。
    func noteLabel(parts: [(String, Bool)]) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.numberOfLines = 0
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.7
        let text = NSMutableAttributedString()
        for (string, bold) in parts {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: bold ? BearyDynamicType.annualReportNoteBoldFont() : BearyDynamicType.annualPaperSecondaryFont(),
                .foregroundColor: bold ? AnnualReportPalette.orangeText : AnnualReportPalette.gray,
                .paragraphStyle: style,
            ]
            text.append(NSAttributedString(string: string, attributes: attributes))
        }
        label.attributedText = text
        return label
    }

    /// 节标题（16 bold＋7px 橙点，间距 8）。
    func sectionTitle(_ text: String) -> UIView {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = AnnualReportPalette.orange
        dot.layer.cornerRadius = AnnualReportMetrics.sectionDotRadius
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
        ])
        row.addArrangedSubview(dot)
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualReportSectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = AnnualReportPalette.ink
        label.text = text
        row.addArrangedSubview(label)
        return row
    }

    /// 动态表情（BearyEmoteView，animated: true 建好即播；深夜页用 _dark 版）。
    func emoteView(key: String, size: CGFloat, dark: Bool = false) -> BearyEmoteView {
        let emote = BearyEmoteView(key: dark ? key + "_dark" : key, animated: true)
        emote.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            emote.widthAnchor.constraint(equalToConstant: size),
            emote.heightAnchor.constraint(equalToConstant: size),
        ])
        return emote
    }

    /// 右下角小表情（40px，右 28、下 44；P9/P11 用右 24、下 20）。
    func cornerEmote(on page: UIView, key: String, right: CGFloat = 28, bottom: CGFloat = 44, dark: Bool = false, size: CGFloat = AnnualReportMetrics.emoteSmallSize) -> BearyEmoteView {
        let emote = emoteView(key: key, size: size, dark: dark)
        page.addSubview(emote)
        NSLayoutConstraint.activate([
            emote.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -right),
            emote.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -bottom),
        ])
        return emote
    }

    /// 日记标题或首句（标题优先；首句去 [mood:]/[gif:] 记号、超 60 字截断）。
    func entryHeadline(_ entry: Entry) -> String? {
        if let title = entry.title?.trimmed, !title.isEmpty {
            return title.truncated(to: 60)
        }
        guard let content = entry.content else { return nil }
        let stripped = BearyText.plainTextWithoutInlineTokens(content)
        let first = stripped.components(separatedBy: .newlines)
            .map { $0.trimmed }
            .first(where: { !$0.isEmpty })
        guard let line = first, !line.isEmpty else { return nil }
        return line.truncated(to: 60)
    }

    /// “M 月 d 日”（按该篇自身时区）。
    func monthDayString(for date: Date, timeZone: TimeZone) -> String {
        BearyLocalizedDate.monthDayString(from: date, timeZone: timeZone)
    }
}

// MARK: - 18 页构建（v5 预览逐页对齐；数字全部来自 AnnualReportData，不写死示例数）

private extension BearyAnnualReportViewController {
    private func buildPage(_ kind: PageKind) -> BuiltPage {
        switch kind {
        case .cover: return buildCover()
        case .quote: return buildQuote()
        case .days: return buildDays()
        case .dots: return buildDots()
        case .words: return buildWords()
        case .bars: return buildBars()
        case .streak: return buildStreak()
        case .night: return buildNight()
        case .photos: return buildPhotos()
        case .cities: return buildCities()
        case .wordsTags: return buildWordsTags()
        case .hours: return buildHours()
        case .longest: return buildLongest()
        case .seasons: return buildSeasons()
        case .moods: return buildMoods()
        case .monthly: return buildMonthly()
        case .firstLast: return buildFirstLast()
        case .weekday: return buildWeekday()
        case .trivia: return buildTrivia()
        case .final: return buildFinal()
        case .plusLocked: return buildPlusLocked()
        }
    }

    /// 月份名（1月…12月；走共享 formatter，中文 M月、非中文按模板）。
    func monthShortName(_ month: Int) -> String {
        let formatter = BearyLocalizedDate.formatter(template: "MMMM", zhFormat: "M月", timeZone: nil)
        guard let date = Calendar.current.date(from: DateComponents(year: 2024, month: month, day: 1)) else { return "\(month)" }
        return formatter.string(from: date)
    }

    /// 星期名（周一起始 0–6）：完整名走 EEEE（中文“星期五”／英文 Friday），
    /// 短名走 EEE（中文“周五”／英文 Fri）；基准日 2024-01-01 为周一。
    func weekdayName(_ index: Int, short: Bool) -> String {
        let formatter = BearyLocalizedDate.formatter(template: short ? "EEE" : "EEEE", zhFormat: short ? "EEE" : "EEEE", timeZone: nil)
        guard let base = Calendar.current.date(from: DateComponents(year: 2024, month: 1, day: 1)),
              let date = Calendar.current.date(byAdding: .day, value: index, to: base) else { return "\(index)" }
        return formatter.string(from: date)
    }

    /// 平手并列都列（2026-12-19 Li 定）：与峰值／谷值相等的下标全取，
    /// 文案列全部并列项，不再取最早单一宣称「之最」。
    func tiedIndices(_ values: [Int], peak: Bool) -> [Int] {
        // 只在写过（>0）的项里取峰／谷：没写过的星期／月不列「最少」，
        // 全零时返回空，调用方不伪称某项之最。
        let written = values.enumerated().filter { $0.element > 0 }
        guard let target = peak ? written.map({ $0.element }).max() : written.map({ $0.element }).min() else { return [] }
        return written.filter { $0.element == target }.map { $0.offset }
    }

    func tiedMonthNames(_ values: [Int]) -> String {
        let indices = tiedIndices(values, peak: true)
        return indices.map { monthShortName($0 + 1) }
            .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
    }

    func tiedWeekdayNames(_ values: [Int], peak: Bool) -> String {
        let indices = tiedIndices(values, peak: peak)
        return indices.map { weekdayName($0, short: false) }
            .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
    }

    /// 每页底色（翻页过渡与分享底色共用；页面视图本身透明，颜色由根视图提供）。
    /// 只有三档：纸面（多数页）、桃底（连续页）、深色（深夜页）。
    private func pageBackgroundColor(for kind: PageKind) -> UIColor {
        switch kind {
        case .night: return AnnualReportPalette.night
        case .streak: return AnnualReportPalette.streak
        default: return AnnualReportPalette.paper
        }
    }

    /// v6 冷知识天气色（预览 v6 配色；雪为纸白，图例里带描边）。
    func weatherColor(for key: String) -> UIColor {
        switch key {
        case "sun": return AnnualReportPalette.orangeLight
        case "cloud": return AnnualReportPalette.peach
        case "cloudy": return AnnualReportPalette.emptyBorder
        case "rain": return AnnualReportPalette.winterBlue
        case "snow": return AnnualReportPalette.card
        case "fog": return AnnualReportPalette.bandSub
        case "thunder": return AnnualReportPalette.orange
        case "wind": return AnnualReportPalette.autumnGold
        case "night": return AnnualReportPalette.ink
        default: return AnnualReportPalette.track
        }
    }

    /// 图例小圆点（8pt；雪色纸白时带 1px 描边，否则在纸面上看不见）。
    func weatherSwatchImage(color: UIColor, bordered: Bool) -> UIImage {
        let size = CGSize(width: 12, height: 12)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            let rect = CGRect(x: 1, y: 1, width: 10, height: 10)
            color.setFill()
            context.cgContext.fillEllipse(in: rect)
            if bordered {
                context.cgContext.setStrokeColor(AnnualReportPalette.emptyBorder.cgColor)
                context.cgContext.setLineWidth(1)
                context.cgContext.strokeEllipse(in: rect)
            }
        }
    }

    /// 胶囊主钮（封面出发／尾页分享现行同款）：filled 胶囊＋17 bold＋
    /// 彩色投影（半径 11、下移 10）；底色／字色／横内边距／投影色与
    /// 不透明度／可选图标由调用方传，数值与两处原手写逐项一致。
    private func makeCapsuleButton(title: String, backgroundColor: UIColor, foregroundColor: UIColor, horizontalInset: CGFloat, shadowColor: UIColor, shadowOpacity: Float, image: UIImage? = nil) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.baseBackgroundColor = backgroundColor
        config.baseForegroundColor = foregroundColor
        config.title = title
        if let image {
            config.image = image
            config.imagePadding = BearySpace.sm
        }
        config.contentInsets = NSDirectionalEdgeInsets(top: AnnualReportMetrics.buttonVerticalInset, leading: horizontalInset, bottom: AnnualReportMetrics.buttonVerticalInset, trailing: horizontalInset)
        config.cornerStyle = .capsule
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = BearyDynamicType.annualReportButtonFont()
            return outgoing
        }
        let button = UIButton(configuration: config)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.layer.cornerRadius = 999
        button.layer.shadowColor = shadowColor.cgColor
        button.layer.shadowOpacity = shadowOpacity
        button.layer.shadowRadius = 11
        button.layer.shadowOffset = CGSize(width: 0, height: 10)
        return button
    }

    /// 合并锁定页（轻截断预览定版）：标题清楚，字数与月度柱图模糊
    /// 渐隐，下面点名后面内容（按真实锁定页种过滤，没数据的类目不
    /// 点名），墨色胶囊解锁钮收尾。其余锁定页免费档不建；底层影
    /// 关点按与无障碍，模糊下数字不被读屏读出。
    private func buildPlusLocked() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.wordsTop)
        let kicker = kickerView(NSLocalizedString("annual_report.words_kicker", comment: ""))
        column.addArrangedSubview(kicker)

        let teaserStack = UIStackView()
        teaserStack.translatesAutoresizingMaskIntoConstraints = false
        teaserStack.axis = .vertical
        let numberLabel = bignumNumberLabel(compact: true)
        numberLabel.text = CountUpAnimator.grouped(data.totalChars)
        teaserStack.addArrangedSubview(bignumView(
            numberLabel: numberLabel,
            unit: AnnualReportCountCopy.text(.chars, count: data.totalChars),
            compact: true))
        let (barsView, animateBars) = barChartView(
            values: data.monthCounts, areaHeight: 150, maxBarHeight: 110,
            barWidth: AnnualReportMetrics.barWidth, showCountLabels: false, showStar: false)
        teaserStack.addArrangedSubview(barsView)
        teaserStack.setCustomSpacing(BearySpace.xxl, after: teaserStack.arrangedSubviews[0])

        let teaserWrap = UIView()
        teaserWrap.translatesAutoresizingMaskIntoConstraints = false
        teaserWrap.addSubview(teaserStack)
        NSLayoutConstraint.activate([
            teaserStack.topAnchor.constraint(equalTo: teaserWrap.topAnchor),
            teaserStack.bottomAnchor.constraint(equalTo: teaserWrap.bottomAnchor),
            teaserStack.leadingAnchor.constraint(equalTo: teaserWrap.leadingAnchor),
            teaserStack.trailingAnchor.constraint(equalTo: teaserWrap.trailingAnchor),
        ])
        teaserStack.isUserInteractionEnabled = false
        teaserStack.accessibilityElementsHidden = true
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.isUserInteractionEnabled = false
        teaserWrap.addSubview(blur)
        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: teaserWrap.topAnchor),
            blur.bottomAnchor.constraint(equalTo: teaserWrap.bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: teaserWrap.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: teaserWrap.trailingAnchor),
        ])
        let fade = AnnualPaperFadeView()
        fade.translatesAutoresizingMaskIntoConstraints = false
        teaserWrap.addSubview(fade)
        NSLayoutConstraint.activate([
            fade.leadingAnchor.constraint(equalTo: teaserWrap.leadingAnchor),
            fade.trailingAnchor.constraint(equalTo: teaserWrap.trailingAnchor),
            fade.bottomAnchor.constraint(equalTo: teaserWrap.bottomAnchor),
            fade.heightAnchor.constraint(equalToConstant: 80),
        ])
        column.addArrangedSubview(teaserWrap)
        column.setCustomSpacing(BearySpace.sm, after: kicker)
        column.setCustomSpacing(BearySpace.xxxl, after: teaserWrap)

        // 点名后面内容：预览类目序，按真实锁定页种过滤。
        let categories: [(kinds: [PageKind], key: String)] = [
            ([.bars, .monthly], "annual_report.plus_locked_more_months"),
            ([.streak], "annual_report.plus_locked_more_streak"),
            ([.night], "annual_report.plus_locked_more_night"),
            ([.photos], "annual_report.plus_locked_more_photos"),
            ([.cities], "annual_report.plus_locked_more_cities"),
            ([.moods], "annual_report.plus_locked_more_moods"),
            ([.firstLast], "annual_report.plus_locked_more_first_last"),
            ([.trivia], "annual_report.plus_locked_more_trivia"),
        ]
        let names = categories
            .filter { category in category.kinds.contains { lockedPageKinds.contains($0) } }
            .map { NSLocalizedString($0.key, comment: "") }
        if !names.isEmpty {
            let moreLabel = UILabel()
            moreLabel.translatesAutoresizingMaskIntoConstraints = false
            moreLabel.font = BearyDynamicType.annualPaperCaptionFont()
            moreLabel.adjustsFontForContentSizeCategory = true
            moreLabel.textColor = AnnualReportPalette.gray
            moreLabel.textAlignment = .center
            moreLabel.text = NSLocalizedString("annual_report.plus_locked_more_label", comment: "")
            column.addArrangedSubview(moreLabel)
            let moreList = UILabel()
            moreList.translatesAutoresizingMaskIntoConstraints = false
            moreList.font = BearyDynamicType.annualPaperSecondaryFont()
            moreList.adjustsFontForContentSizeCategory = true
            moreList.textColor = AnnualReportPalette.ink
            moreList.textAlignment = .center
            moreList.numberOfLines = 0
            moreList.text = names.joined(separator: " · ")
            column.addArrangedSubview(moreList)
            column.setCustomSpacing(BearySpace.sm, after: moreLabel)
            column.setCustomSpacing(BearySpace.xxl, after: moreList)
        }

        // 墨色胶囊（预览定版）：深色下墨翻纸白、字翻纸色，始终反差。
        let button = makeCapsuleButton(
            title: NSLocalizedString("annual_report.plus_unlock", comment: ""),
            backgroundColor: AnnualReportPalette.ink,
            foregroundColor: AnnualReportPalette.paper,
            horizontalInset: AnnualReportMetrics.shareButtonHorizontalInset,
            shadowColor: AnnualReportPalette.ink,
            shadowOpacity: 0.18)
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.addTarget(self, action: #selector(openPlusForAnnualReport), for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        button.bearyAddPressFeedback()
        column.addArrangedSubview(button)
        return BuiltPage(view: page, emotes: [], countUps: [], animateIn: animateBars)
    }

    private func buildCover() -> BuiltPage {
        let page = makePage()
        let border = PostcardBorderView()
        border.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(border)
        NSLayoutConstraint.activate([
            border.topAnchor.constraint(equalTo: page.topAnchor, constant: AnnualReportMetrics.postcardInset),
            border.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -AnnualReportMetrics.postcardInset),
        ])
        // 明信片描边随内容列收：上限比内容列宽两边各 pageSide-postcardInset。
        constrainCanvas(border, on: page,
                        side: AnnualReportMetrics.postcardInset,
                        cap: BearyDesktop.columnWidth
                            + (AnnualReportMetrics.pageSide
                                - AnnualReportMetrics.postcardInset) * 2)
        // 封面 ×（顶 16、右 20，44pt 命中；顶栏只在第 2 页起显示，封面自带 ×）。
        let closeButton = BearyGlassButton.navCircle(type: .system)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        closeButton.tintColor = AnnualReportPalette.ink
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.accessibilityLabel = NSLocalizedString("annual_report.close", comment: "")
        page.addSubview(closeButton)
        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AnnualReportMetrics.topBarTop),
            closeButton.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -AnnualReportMetrics.topBarSide - 6),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        // 4 颗装饰星（位置按预览：d1 上 96 左 34、d2 上 210 右 40、d3 上 470 左 44、d4 上 560 右 52）。
        let decos: [(CGFloat, CGFloat?, CGFloat?, CGFloat, UIColor)] = [
            (18, 34, nil, 96, AnnualReportPalette.orange),
            (14, nil, 40, 210, AnnualReportPalette.orangeLight),
            (12, 44, nil, 470, AnnualReportPalette.springPink),
            (16, nil, 52, 560, AnnualReportPalette.autumnGold),
        ]
        for (size, left, right, top, color) in decos {
            let star = StarView()
            star.fillColor = color
            star.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(star)
            var constraints: [NSLayoutConstraint] = [
                star.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: top),
                star.widthAnchor.constraint(equalToConstant: size),
                star.heightAnchor.constraint(equalToConstant: size),
            ]
            if let left = left {
                constraints.append(star.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: left))
            } else if let right = right {
                constraints.append(star.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -right))
            }
            NSLayoutConstraint.activate(constraints)
        }
        // 封面内容：小熊（暖光在后）＋创意年份＋加长波浪线＋标题＋副标题。
        let inner = UIStackView()
        inner.translatesAutoresizingMaskIntoConstraints = false
        inner.axis = .vertical
        inner.alignment = .center
        inner.spacing = 0
        page.addSubview(inner)
        inner.topAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.topAnchor,
            constant: AnnualReportMetrics.coverTop).isActive = true
        constrainCanvas(inner, on: page,
                        side: AnnualReportMetrics.pageSide,
                        cap: BearyDesktop.columnWidth)
        let bearWrap = UIView()
        bearWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bearWrap.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.coverBearWidth),
            bearWrap.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.coverBearWidth * 204 / 189),
        ])
        let bear = UIImageView(image: BearImage.image)
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.backgroundColor = .clear
        bear.contentMode = .scaleAspectFit
        bearWrap.addSubview(bear)
        NSLayoutConstraint.activate([
            bear.topAnchor.constraint(equalTo: bearWrap.topAnchor),
            bear.bottomAnchor.constraint(equalTo: bearWrap.bottomAnchor),
            bear.leadingAnchor.constraint(equalTo: bearWrap.leadingAnchor),
            bear.trailingAnchor.constraint(equalTo: bearWrap.trailingAnchor),
        ])
        inner.addArrangedSubview(bearWrap)
        let yearView = CreativeYearView(year: data.year)
        yearView.translatesAutoresizingMaskIntoConstraints = false
        inner.addArrangedSubview(yearView)
        inner.setCustomSpacing(AnnualReportMetrics.coverYearTop, after: bearWrap)
        let coverWave = SquiggleView(variant: .cover)
        coverWave.lineWidth = 3
        coverWave.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            coverWave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.coverSquiggleWidth),
            coverWave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.coverSquiggleHeight),
        ])
        coverWave.transform = CGAffineTransform(rotationAngle: -1 * CGFloat.pi / 180)
        inner.addArrangedSubview(coverWave)
        inner.setCustomSpacing(8, after: yearView)
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        title.font = BearyDynamicType.annualReportCoverTitleFont()
        title.adjustsFontForContentSizeCategory = true
        title.textColor = AnnualReportPalette.ink
        title.textAlignment = .center
        let titleText = NSLocalizedString("annual_report.cover_title", comment: "")
        let kerned = NSMutableAttributedString(string: titleText)
        if titleText.count > 1 {
            kerned.addAttribute(.kern, value: 10, range: NSRange(location: 0, length: titleText.count - 1))
        }
        title.attributedText = kerned
        inner.addArrangedSubview(title)
        inner.setCustomSpacing(AnnualReportMetrics.coverTitleTop, after: coverWave)
        let sub = UIStackView()
        sub.translatesAutoresizingMaskIntoConstraints = false
        sub.axis = .horizontal
        sub.alignment = .center
        sub.spacing = AnnualReportMetrics.miniYearSubGap
        let subPrefix = UILabel()
        subPrefix.translatesAutoresizingMaskIntoConstraints = false
        subPrefix.font = BearyDynamicType.annualPaperSecondaryFont()
        subPrefix.adjustsFontForContentSizeCategory = true
        subPrefix.textColor = AnnualReportPalette.gray
        subPrefix.text = NSString.localizedStringWithFormat(NSLocalizedString("annual_report.cover_sub_prefix", comment: "") as NSString, data.total) as String
        sub.addArrangedSubview(subPrefix)
        sub.addArrangedSubview(MiniYearView(year: data.year, font: BearyDynamicType.annualPaperSecondaryFont(), textColor: AnnualReportPalette.gray))
        inner.addArrangedSubview(sub)
        inner.setCustomSpacing(AnnualReportMetrics.coverSubTop, after: title)
        // 出发钮（底 72，墨底纸字，17 bold，内边距 15/62，胶囊，投影）。
        let goButton = makeCapsuleButton(
            title: NSLocalizedString("annual_report.cover_go", comment: ""),
            backgroundColor: AnnualReportPalette.ink,
            foregroundColor: AnnualReportPalette.paper,
            horizontalInset: AnnualReportMetrics.goButtonHorizontalInset,
            shadowColor: UIColor(red: 43 / 255, green: 33 / 255, blue: 24 / 255, alpha: 1),
            shadowOpacity: 0.28)
        goButton.addTarget(self, action: #selector(startTapped), for: .touchUpInside)
        page.addSubview(goButton)
        NSLayoutConstraint.activate([
            goButton.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            goButton.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -AnnualReportMetrics.coverGoBottom),
        ])
        return BuiltPage(view: page, emotes: [], countUps: [], animateIn: nil)
    }

    /// 金句页：橙色大引号＋三行金句（* 为橙色 26 号脚注标）＋脚注＋波浪线＋开心表情。
    private func buildQuote() -> BuiltPage {
        let page = makePage()
        let quoteMark = UILabel()
        quoteMark.translatesAutoresizingMaskIntoConstraints = false
        quoteMark.font = BearyDynamicType.annualReportQuoteMarkFont()
        quoteMark.adjustsFontForContentSizeCategory = true
        quoteMark.textColor = AnnualReportPalette.orangeText
        quoteMark.text = "“"
        quoteMark.transform = CGAffineTransform(rotationAngle: -6 * CGFloat.pi / 180)
        page.addSubview(quoteMark)
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop + AnnualReportMetrics.quoteTextTop)
        NSLayoutConstraint.activate([
            quoteMark.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: AnnualReportMetrics.quoteTop),
            quoteMark.leadingAnchor.constraint(
                equalTo: column.leadingAnchor,
                constant: AnnualReportMetrics.quoteLeft - AnnualReportMetrics.pageSide),
        ])
        let quote = UILabel()
        quote.translatesAutoresizingMaskIntoConstraints = false
        quote.numberOfLines = 0
        let quoteStyle = NSMutableParagraphStyle()
        quoteStyle.lineHeightMultiple = 1.6
        let quoteText = NSMutableAttributedString()
        let quoteLines = NSLocalizedString("annual_report.quote_text", comment: "")
        let quoteParts = quoteLines.components(separatedBy: "\n")
        for (index, line) in quoteParts.enumerated() {
            if index > 0 { quoteText.append(NSAttributedString(string: "\n")) }
            if line.hasSuffix("*") {
                let body = String(line.dropLast())
                quoteText.append(NSAttributedString(string: body, attributes: [
                    .font: BearyDynamicType.annualReportQuoteFont(),
                    .foregroundColor: AnnualReportPalette.ink,
                    .paragraphStyle: quoteStyle,
                ]))
                quoteText.append(NSAttributedString(string: "*", attributes: [
                    .font: BearyDynamicType.annualReportQuoteFootnoteMarkFont(),
                    .foregroundColor: AnnualReportPalette.orangeText,
                    .baselineOffset: 12,
                    .paragraphStyle: quoteStyle,
                ]))
            } else {
                quoteText.append(NSAttributedString(string: line, attributes: [
                    .font: BearyDynamicType.annualReportQuoteFont(),
                    .foregroundColor: AnnualReportPalette.ink,
                    .paragraphStyle: quoteStyle,
                ]))
            }
        }
        quote.attributedText = quoteText
        column.addArrangedSubview(quote)
        column.setCustomSpacing(34, after: quote)
        // 波浪线定宽 64 不能直接进 fill 列：fill 把 arranged 两边钉满列宽，
        // 定宽 required 反把整列钉成 64 宽、金句一字一行（153 真机）。
        // 包一层容器，容器填满列宽、波浪线靠左定宽。
        let footWave = SquiggleView()
        footWave.translatesAutoresizingMaskIntoConstraints = false
        let footWaveWrap = UIView()
        footWaveWrap.translatesAutoresizingMaskIntoConstraints = false
        footWaveWrap.addSubview(footWave)
        NSLayoutConstraint.activate([
            footWave.widthAnchor.constraint(equalToConstant: 64),
            footWave.heightAnchor.constraint(equalToConstant: 8),
            footWave.topAnchor.constraint(equalTo: footWaveWrap.topAnchor),
            footWave.bottomAnchor.constraint(equalTo: footWaveWrap.bottomAnchor),
            footWave.leadingAnchor.constraint(equalTo: footWaveWrap.leadingAnchor),
        ])
        column.addArrangedSubview(footWaveWrap)
        let happy = emoteView(key: "happy", size: AnnualReportMetrics.emoteHappySize)
        page.addSubview(happy)
        NSLayoutConstraint.activate([
            happy.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            happy.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -96),
        ])
        return BuiltPage(view: page, emotes: [(happy, 0)], countUps: [], animateIn: nil)
    }

    /// P3 写了多少天＋月度折线图。
    private func buildDays() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(annualText("annual_report.days_kicker", pastKey: "annual_report.days_kicker_past")))
        let numberLabel = bignumNumberLabel()
        let countUnit = UILabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: AnnualReportCountCopy.text(.days, count: 0), unitLabel: countUnit))
        column.setCustomSpacing(8, after: column.arrangedSubviews[0])
        let chart = LineChartView(values: data.monthlyDayCounts)
        chart.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(chart)
        column.setCustomSpacing(48, after: column.arrangedSubviews[1])
        NSLayoutConstraint.activate([
            chart.heightAnchor.constraint(equalTo: chart.widthAnchor, multiplier: 200 / 342),
        ])
        let months = UIStackView()
        months.translatesAutoresizingMaskIntoConstraints = false
        months.axis = .horizontal
        months.distribution = .equalSpacing
        for month in 1...12 {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.annualReportAxisFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = AnnualReportPalette.gray
            label.text = monthShortName(month)
            months.addArrangedSubview(label)
        }
        column.addArrangedSubview(months)
        column.setCustomSpacing(6, after: chart)
        let bestMonth = data.bestMonthByDays ?? 1
        let bestCount = data.monthlyDayCounts[bestMonth - 1]
        let daysTied = tiedIndices(data.monthlyDayCounts, peak: true).count > 1
        let note = noteLabel(parts: [
            (String(format: NSLocalizedString("annual_report.days_note_prefix", comment: ""), tiedMonthNames(data.monthlyDayCounts)), false),
            (String(format: NSLocalizedString("annual_report.days_note_count", comment: ""), bestCount), true),
            (AnnualReportCountCopy.text(daysTied ? .daysSuffixTied : .daysSuffix, count: bestCount), false),
        ])
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: months)
        // 小数据：全年覆盖率＋平均每个写作日篇数（覆盖不足 1% 隐藏）。
        if data.total > 0, !data.writtenDays.isEmpty,
           let coverage = AnnualReportFillLogic.smallPercent(part: data.writtenDays.count, total: data.elapsedDaysInYear) {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_days_coverage", comment: ""),
                                coverage, oneDecimalString(Double(data.total) / Double(data.writtenDays.count))), to: column)
        }
        let countUp = CountUpAnimator(label: numberLabel, target: data.writtenDays.count, unitLabel: countUnit, unitKey: .days)
        return BuiltPage(view: page, emotes: [], countUps: [countUp], animateIn: {
            countUp.start()
            chart.animateIn()
        })
    }

    /// P4 点阵年历＋节日行＋底带（写了多少篇／平均几天写一篇）。
    private func buildDots() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(String(format: NSLocalizedString("annual_report.dots_kicker", comment: ""), data.daysInYear, data.writtenDays.count)))
        column.setCustomSpacing(10, after: column.arrangedSubviews[0])
        var dayOfYearCounts: [Int: Int] = [:]
        let calendar = data.reviewCalendar
        for (day, count) in data.dayCounts {
            if let dayOfYear = calendar.ordinality(of: .day, in: .year, for: day) {
                dayOfYearCounts[dayOfYear] = count
            }
        }
        let grid = DotGridView(dayOfYearCounts: dayOfYearCounts, daysInYear: data.daysInYear)
        grid.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(grid)
        var emotes: [(BearyEmoteView, TimeInterval)] = []
        if !data.writtenFestivals.isEmpty {
            let festRow = UIStackView()
            festRow.translatesAutoresizingMaskIntoConstraints = false
            festRow.axis = .vertical
            festRow.spacing = AnnualReportMetrics.festLineTop
            let festLabel = noteLabel(annualText("annual_report.fest_row_label", pastKey: "annual_report.fest_row_label_past"))
            festRow.addArrangedSubview(festLabel)
            let festLine = UIStackView()
            festLine.translatesAutoresizingMaskIntoConstraints = false
            festLine.axis = .horizontal
            // 8 项等宽均分列宽：固定 30+22 间距合计 394 超 iPhone 列宽
            // 354 会溢出挤压；等宽后每项约 37，间距收为下限口径。
            festLine.distribution = .fillEqually
            festLine.spacing = AnnualReportMetrics.festItemMinGap
            festLine.alignment = .top
            for (index, festival) in data.writtenFestivals.prefix(8).enumerated() {
                let item = UIStackView()
                item.translatesAutoresizingMaskIntoConstraints = false
                item.axis = .vertical
                item.alignment = .center
                item.spacing = AnnualReportMetrics.festNameGap
                let emote = emoteView(key: festival.emoteKey, size: AnnualReportMetrics.festEmoteSize)
                item.addArrangedSubview(emote)
                let name = UILabel()
                name.translatesAutoresizingMaskIntoConstraints = false
                name.font = BearyDynamicType.annualReportFestNameFont()
                name.adjustsFontForContentSizeCategory = true
                name.numberOfLines = 1
                name.adjustsFontSizeToFitWidth = true
                name.minimumScaleFactor = 0.8
                name.lineBreakMode = .byTruncatingTail
                name.textAlignment = .center
                name.textColor = AnnualReportPalette.gray
                name.text = NSLocalizedString(festival.nameKey, comment: "")
                item.addArrangedSubview(name)
                // 宽上限须等 name 进 item 后再激活：游离时两端无共同祖先，
                // 打开年度报告即崩（150 真机 .ips 实证，节日行才触发）。
                name.widthAnchor.constraint(lessThanOrEqualTo: item.widthAnchor).isActive = true
                festLine.addArrangedSubview(item)
                emotes.append((emote, Double(min(index, 5)) * AnnualReportMetrics.festStagger))
            }
            festRow.addArrangedSubview(festLine)
            column.addArrangedSubview(festRow)
            column.setCustomSpacing(AnnualReportMetrics.festRowTop, after: grid)
        }
        // 底带（全幅贴页底，上圆角 18）：总篇数＋平均几天写一篇。
        let band = UIView()
        band.translatesAutoresizingMaskIntoConstraints = false
        band.backgroundColor = AnnualReportPalette.ink
        band.layer.cornerRadius = AnnualReportMetrics.bandTopRadius
        band.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        page.addSubview(band)
        NSLayoutConstraint.activate([
            band.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            band.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            band.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        let bandStack = UIStackView()
        bandStack.translatesAutoresizingMaskIntoConstraints = false
        bandStack.axis = .vertical
        bandStack.spacing = BearySpace.sm
        band.addSubview(bandStack)
        NSLayoutConstraint.activate([
            bandStack.topAnchor.constraint(equalTo: band.topAnchor, constant: AnnualReportMetrics.bandTopPadding),
            bandStack.bottomAnchor.constraint(equalTo: band.bottomAnchor, constant: -AnnualReportMetrics.bandBottomPadding),
        ])
        constrainCanvas(bandStack, on: band,
                        side: AnnualReportMetrics.pageSide,
                        cap: BearyDesktop.columnWidth)
        let bandNum = UILabel()
        bandNum.translatesAutoresizingMaskIntoConstraints = false
        let bandNumText = NSMutableAttributedString(string: "\(data.total) ", attributes: [
            .font: BearyDynamicType.annualReportBandNumFont(),
            .foregroundColor: AnnualReportPalette.paper,
        ])
        bandNumText.append(NSAttributedString(string: AnnualReportCountCopy.text(.entries, count: data.total), attributes: [
            .font: BearyDynamicType.annualReportBandNumSmallFont(),
            .foregroundColor: AnnualReportPalette.paper,
        ]))
        bandNum.attributedText = bandNumText
        bandStack.addArrangedSubview(bandNum)
        let bandSub = UILabel()
        bandSub.translatesAutoresizingMaskIntoConstraints = false
        bandSub.font = BearyDynamicType.annualPaperSecondaryFont()
        bandSub.adjustsFontForContentSizeCategory = true
        bandSub.textColor = AnnualReportPalette.bandSub
        bandSub.text = NSString.localizedStringWithFormat(NSLocalizedString("annual_report.band_sub", comment: "") as NSString, data.total, data.averageDaysPerEntry) as String
        bandStack.addArrangedSubview(bandSub)
        return BuiltPage(view: page, emotes: emotes, countUps: [], animateIn: { grid.animateIn() })
    }

    /// P5 总字数＋书页换算卡。
    private func buildWords() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.wordsTop)
        column.addArrangedSubview(kickerView(annualText("annual_report.words_kicker", pastKey: "annual_report.words_kicker_past")))
        let numberLabel = bignumNumberLabel(compact: true)
        let countUnit = UILabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: AnnualReportCountCopy.text(.chars, count: 0), compact: true, unitLabel: countUnit))
        column.setCustomSpacing(8, after: column.arrangedSubviews[0])
        // 书页卡（和纸胶带＋约 N 页＋刻度条＋换算式）。
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = AnnualReportPalette.card
        card.layer.borderWidth = 1
        card.layer.borderColor = AnnualReportPalette.cardBorder.cgColor
        card.layer.cornerRadius = AnnualReportMetrics.bookCardRadius
        card.layer.shadowColor = BearyShadow.annualCardShadowColor
        card.layer.shadowOpacity = 0.10
        card.layer.shadowRadius = 13
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        column.addArrangedSubview(card)
        column.setCustomSpacing(AnnualReportMetrics.bookCardTop, after: column.arrangedSubviews[1])
        let tape = TapeView()
        tape.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(tape)
        NSLayoutConstraint.activate([
            tape.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.tapeWidth),
            tape.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.tapeHeight),
            tape.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            tape.topAnchor.constraint(equalTo: card.topAnchor, constant: -AnnualReportMetrics.tapeHeight / 2),
        ])
        let cardStack = UIStackView()
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = BearySpace.lg
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 24),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
        ])
        let bookNum = UILabel()
        bookNum.translatesAutoresizingMaskIntoConstraints = false
        let bookNumText = NSMutableAttributedString(string: String(format: NSLocalizedString("annual_report.book_num_prefix", comment: ""), data.pages), attributes: [
            .font: BearyDynamicType.annualReportBookNumFont(),
            .foregroundColor: AnnualReportPalette.ink,
        ])
        bookNumText.append(NSAttributedString(string: " " + AnnualReportCountCopy.text(.pages, count: data.pages), attributes: [
            .font: BearyDynamicType.annualReportBookNumSmallFont(),
            .foregroundColor: AnnualReportPalette.ink,
        ]))
        bookNum.attributedText = bookNumText
        cardStack.addArrangedSubview(bookNum)
        let ticks = TicksView()
        ticks.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            ticks.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.tickHeight),
        ])
        cardStack.addArrangedSubview(ticks)
        let bookMath = noteLabel(String(format: AnnualReportCountCopy.text(.bookMath, first: data.totalChars, second: data.pages), CountUpAnimator.grouped(data.totalChars), data.pages))
        cardStack.addArrangedSubview(bookMath)
        let note1 = noteLabel(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.words_note1", comment: "") as NSString, data.averageCharsPerEntry, data.shortestChars) as String)
        column.addArrangedSubview(note1)
        column.setCustomSpacing(14, after: card)
        if let longest = data.longestEntry {
            let note2 = noteLabel(String(format: AnnualReportCountCopy.text(.wordsLongest, count: longest.chars), CountUpAnimator.grouped(longest.chars), monthDayString(for: longest.date, timeZone: longest.entry.diaryCalendar.timeZone)))
            column.addArrangedSubview(note2)
            column.setCustomSpacing(6, after: note1)
        }
        // 小数据：平均每个写作日字数。
        if !data.writtenDays.isEmpty, data.totalChars > 0 {
            let perDay = Int((Double(data.totalChars) / Double(data.writtenDays.count)).rounded())
            addSmallNote(String(format: AnnualReportCountCopy.text(.wordsPerDay, count: perDay),
                                CountUpAnimator.grouped(perDay)), to: column)
        }
        let thinking = cornerEmote(on: page, key: "thinking")
        let countUp = CountUpAnimator(label: numberLabel, target: data.totalChars, unitLabel: countUnit, unitKey: .chars)
        return BuiltPage(view: page, emotes: [(thinking, 0)], countUps: [countUp], animateIn: { countUp.start() })
    }

    /// P6 写得最多的月（月度柱状图）。
    private func buildBars() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        let bestMonth = data.bestMonth ?? 1
        column.addArrangedSubview(sectionTitle(String(format: NSLocalizedString("year_review.fancy.most_month_title", comment: ""), tiedMonthNames(data.monthCounts))))
        let (barsView, animateBars) = barChartView(values: data.monthCounts, areaHeight: AnnualReportMetrics.barAreaHeight, maxBarHeight: AnnualReportMetrics.barMaxHeight, barWidth: AnnualReportMetrics.barWidth, showCountLabels: false, showStar: true)
        column.addArrangedSubview(barsView)
        column.setCustomSpacing(26, after: column.arrangedSubviews[0])
        let bestCount = data.monthCounts[bestMonth - 1]
        let barsTied = tiedIndices(data.monthCounts, peak: true).count > 1
        let note = noteLabel(parts: [
            (String(format: NSLocalizedString("annual_report.bars_note_prefix", comment: ""), tiedMonthNames(data.monthCounts)), false),
            (String(format: NSLocalizedString("annual_report.bars_note_count", comment: ""), bestCount), true),
            (AnnualReportCountCopy.text(barsTied ? .barsSuffixTied : .barsSuffix, count: bestCount), false),
        ])
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: barsView)
        // 加料 v3：月份前三（篇数·占比·写作天数·每写作日篇数，同源口径；
        // 只算写过的月，平手取较早月，不足两个月整块隐藏）＋小数据＋趣味句。
        let ranked = data.monthCounts.enumerated().filter { $0.element > 0 }
            .sorted { $0.element != $1.element ? $0.element > $1.element : $0.offset < $1.offset }
        guard ranked.count >= 2, data.total > 0 else {
            return BuiltPage(view: page, emotes: [], countUps: [], animateIn: animateBars)
        }
        let top = Array(ranked.prefix(3))
        let (card, stack) = fillCard(title: NSLocalizedString("annual_report.fill_top_months_title", comment: ""))
        var animations: [() -> Void] = []
        var labelParts: [String] = []
        for (index, item) in top.enumerated() {
            let writtenDays = data.monthWrittenDays[item.offset]
            let percent = AnnualReportFillLogic.percent(part: item.element, total: data.total) ?? 0
            let perDay = writtenDays > 0 ? Double(item.element) / Double(writtenDays) : 0
            let detail = String(format: AnnualReportCountCopy.text(.topMonth, first: item.element, second: writtenDays),
                                item.element, percent, writtenDays, oneDecimalString(perDay))
            // 行：月名＋细数据一行（细数据右对齐、大字号换行），横条整宽在下，不挤条。
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .vertical
            rowStack.spacing = BearySpace.xs
            let header = UIStackView()
            header.translatesAutoresizingMaskIntoConstraints = false
            header.axis = .horizontal
            header.alignment = .top
            header.spacing = BearySpace.md
            let monthLabel = UILabel()
            monthLabel.translatesAutoresizingMaskIntoConstraints = false
            monthLabel.font = BearyDynamicType.annualPaperSecondaryFont()
            monthLabel.adjustsFontForContentSizeCategory = true
            monthLabel.textColor = AnnualReportPalette.ink
            monthLabel.numberOfLines = 0
            monthLabel.text = monthShortName(item.offset + 1)
            monthLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            NSLayoutConstraint.activate([monthLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.fillMonthColWidth)])
            header.addArrangedSubview(monthLabel)
            let detailLabel = fillLine(detail)
            detailLabel.textAlignment = .right
            header.addArrangedSubview(detailLabel)
            rowStack.addArrangedSubview(header)
            let (bar, animate) = fillBar(fraction: CGFloat(item.element) / CGFloat(max(bestCount, 1)), color: index == 0 ? AnnualReportPalette.orange : AnnualReportPalette.orangeLight, staggerIndex: index)
            animations.append(animate)
            rowStack.addArrangedSubview(bar)
            let previous = stack.arrangedSubviews[stack.arrangedSubviews.count - 1]
            stack.addArrangedSubview(rowStack)
            stack.setCustomSpacing(index == 0 ? 14 : AnnualReportMetrics.fillRowGap, after: previous)
            labelParts.append(monthShortName(item.offset + 1) + NSLocalizedString("annual_report.fill_label_separator", comment: "") + detail)
        }
        // 小数据：有记录的月份数（最佳月占比已在细行里，不重复）。
        let recordedLine = fillLine(String(format: NSLocalizedString("annual_report.small_months_recorded", comment: ""), ranked.count))
        let beforeRecorded = stack.arrangedSubviews[stack.arrangedSubviews.count - 1]
        stack.addArrangedSubview(recordedLine)
        stack.setCustomSpacing(BearySpace.md, after: beforeRecorded)
        labelParts.append(recordedLine.attributedText?.string ?? "")
        // 趣味句：最高月相对月均，区间外隐藏。
        var funText: String?
        if !barsTied, let fun = AnnualReportFillLogic.topMonthFun(bestMonthCount: bestCount, total: data.total) {
            let key = fun == .nearlyTwoMonths ? "annual_report.fill_fun_top_month_nearly_two" : "annual_report.fill_fun_top_month_busier"
            funText = String(format: NSLocalizedString(key, comment: ""), monthShortName(bestMonth))
        }
        addFillFun(funText, to: stack)
        if let funText = funText { labelParts.append(funText) }
        card.accessibilityLabel = labelParts.joined(separator: NSLocalizedString("annual_report.fill_label_separator", comment: ""))
        column.addArrangedSubview(card)
        NSLayoutConstraint.activate([card.widthAnchor.constraint(equalTo: column.widthAnchor)])
        column.setCustomSpacing(AnnualReportMetrics.fillTopGap, after: note)
        return BuiltPage(view: page, emotes: [], countUps: [], animateIn: { animateBars(); animations.forEach { $0() } })
    }

    /// 最长连续段（回顾口径日，平手取最早段，与 longestStreak 同源）。
    func longestRun() -> AnnualReportFillLogic.LongestRun? {
        AnnualReportFillLogic.longestRun(dayCounts: data.dayCounts, calendar: data.reviewCalendar)
    }

    /// P7 最长连续（桃底、居中、火＋暖光）。
    private func buildStreak() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.streakTop)
        column.alignment = .center
        column.addArrangedSubview(kickerView(NSLocalizedString("annual_report.streak_kicker", comment: ""), centered: true))
        let numberLabel = bignumNumberLabel()
        let countUnit = UILabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: AnnualReportCountCopy.text(.days, count: 0), centered: true, unitLabel: countUnit))
        column.setCustomSpacing(8, after: column.arrangedSubviews[0])
        // 火（46pt）＋暖光晕（130×130，居中于火）。
        let fireWrap = UIView()
        fireWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            fireWrap.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.glowFireSize),
            fireWrap.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.glowFireSize),
        ])
        let fireGlow = RadialGlowView(color: AnnualReportPalette.orangeLight, innerAlpha: 0.35, fadeStop: 0.70)
        fireGlow.translatesAutoresizingMaskIntoConstraints = false
        fireWrap.addSubview(fireGlow)
        NSLayoutConstraint.activate([
            fireGlow.topAnchor.constraint(equalTo: fireWrap.topAnchor),
            fireGlow.bottomAnchor.constraint(equalTo: fireWrap.bottomAnchor),
            fireGlow.leadingAnchor.constraint(equalTo: fireWrap.leadingAnchor),
            fireGlow.trailingAnchor.constraint(equalTo: fireWrap.trailingAnchor),
        ])
        let fire = UIImageView(image: BearyIconImages.image(named: "icon_fire", pointSize: AnnualReportMetrics.fireSize))
        fire.translatesAutoresizingMaskIntoConstraints = false
        fire.tintColor = AnnualReportPalette.orange
        fireWrap.addSubview(fire)
        NSLayoutConstraint.activate([
            fire.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.fireSize),
            fire.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.fireSize),
            fire.centerXAnchor.constraint(equalTo: fireWrap.centerXAnchor),
            fire.centerYAnchor.constraint(equalTo: fireWrap.centerYAnchor),
        ])
        column.addArrangedSubview(fireWrap)
        column.setCustomSpacing(26, after: column.arrangedSubviews[1])
        let note1: UILabel
        if let gap = data.longestGap {
            note1 = noteLabel(String(format: NSLocalizedString("annual_report.streak_note1", comment: ""), data.averageDaysPerEntry, gap))
        } else {
            note1 = noteLabel(String(format: NSLocalizedString("annual_report.streak_note1_avg_only", comment: ""), data.averageDaysPerEntry))
        }
        note1.textAlignment = .center
        column.addArrangedSubview(note1)
        NSLayoutConstraint.activate([note1.widthAnchor.constraint(equalTo: column.widthAnchor)])
        column.setCustomSpacing(14, after: fireWrap)
        if let most = data.mostWrittenDay {
            let note2 = noteLabel(String(format: NSLocalizedString("annual_report.streak_note2", comment: ""), monthDayString(for: most.date, timeZone: data.reviewCalendar.timeZone), most.count))
            note2.textAlignment = .center
            column.addArrangedSubview(note2)
            NSLayoutConstraint.activate([note2.widthAnchor.constraint(equalTo: column.widthAnchor)])
            column.setCustomSpacing(6, after: note1)
        }
        // 加料 v3：连续段起止卡（段内篇数·日均／段内最忙日／占写作日小数据／趣味句；
        // 段长不足 2 天或与 longestStreak 对不上整块隐藏）。
        if data.longestStreak >= 2, let run = longestRun(), run.length == data.longestStreak {
            let (card, stack) = fillCard(title: NSLocalizedString("annual_report.fill_streak_title", comment: ""), centered: true)
            let dateLabel = UILabel()
            dateLabel.translatesAutoresizingMaskIntoConstraints = false
            dateLabel.font = BearyDynamicType.annualReportTicketDateFont()
            dateLabel.adjustsFontForContentSizeCategory = true
            dateLabel.textColor = AnnualReportPalette.ink
            dateLabel.textAlignment = .center
            dateLabel.numberOfLines = 0
            let startText = monthDayString(for: run.start, timeZone: data.reviewCalendar.timeZone)
            let endText = monthDayString(for: run.end, timeZone: data.reviewCalendar.timeZone)
            dateLabel.text = String(format: NSLocalizedString("annual_report.fill_streak_range", comment: ""), startText, endText)
            stack.addArrangedSubview(dateLabel)
            stack.setCustomSpacing(8, after: stack.arrangedSubviews[0])
            let entriesText = String(format: NSLocalizedString("annual_report.fill_streak_entries", comment: ""),
                                     run.entries, oneDecimalString(Double(run.entries) / Double(run.length)))
            let entriesLine = fillLine(entriesText, centered: true)
            stack.addArrangedSubview(entriesLine)
            // 居中卡内多行行钉满卡内宽：只靠 intrinsic 时 solver 可把
            // 行压成一字宽（竖排）；dateLabel/busyLine/shareLine 同口径。
            for row in [dateLabel, entriesLine] {
                row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.setCustomSpacing(6, after: dateLabel)
            var labelParts = [dateLabel.text ?? "", entriesText]
            var previous: UIView = entriesLine
            if run.busiestCount > 0 {
                let busyText = String(format: AnnualReportCountCopy.text(.streakBusy, count: run.busiestCount),
                                      monthDayString(for: run.busiestDay, timeZone: data.reviewCalendar.timeZone), run.busiestCount)
                let busyLine = fillLine(busyText, centered: true)
                stack.addArrangedSubview(busyLine)
                busyLine.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                stack.setCustomSpacing(4, after: previous)
                previous = busyLine
                labelParts.append(busyText)
            }
            // 小数据：最长连续占写作日（不足 1% 隐藏）。
            if let share = AnnualReportFillLogic.smallPercent(part: run.length, total: data.writtenDays.count) {
                let shareText = String(format: NSLocalizedString("annual_report.small_streak_share", comment: ""), share)
                let shareLine = fillLine(shareText, centered: true)
                stack.addArrangedSubview(shareLine)
                shareLine.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                stack.setCustomSpacing(4, after: previous)
                labelParts.append(shareText)
            }
            // 趣味句居中卡内左对齐一行（预览 v3），区间外隐藏。
            var funText: String?
            if let fun = AnnualReportFillLogic.streakFun(streakDays: run.length) {
                let key: String
                switch fun {
                case .oneWeek: key = "annual_report.fill_fun_streak_week"
                case .almostTwoWeeks: key = "annual_report.fill_fun_streak_almost_two_weeks"
                case .twoWeeks: key = "annual_report.fill_fun_streak_two_weeks"
                case .threeWeeks: key = "annual_report.fill_fun_streak_three_weeks"
                case .fourWeeks: key = "annual_report.fill_fun_streak_four_weeks"
                case .overMonth: key = "annual_report.fill_fun_streak_over_month"
                }
                funText = NSLocalizedString(key, comment: "")
            }
            addFillFun(funText, to: stack)
            if let funText = funText { labelParts.append(funText) }
            card.accessibilityLabel = labelParts.joined(separator: NSLocalizedString("annual_report.fill_label_separator", comment: ""))
            column.addArrangedSubview(card)
            NSLayoutConstraint.activate([card.widthAnchor.constraint(equalTo: column.widthAnchor)])
            column.setCustomSpacing(AnnualReportMetrics.fillTopGap, after: column.arrangedSubviews[column.arrangedSubviews.count - 2])
        }
        let cheer = cornerEmote(on: page, key: "cheer", right: 28, bottom: 84, size: AnnualReportMetrics.emoteLargeSize)
        let countUp = CountUpAnimator(label: numberLabel, target: data.longestStreak, unitLabel: countUnit, unitKey: .days)
        return BuiltPage(view: page, emotes: [(cheer, 0)], countUps: [countUp], animateIn: { countUp.start() })
    }

    /// P8 最晚一天（深底、月亮左对齐、两行大字）。
    private func buildNight() -> BuiltPage {
        guard let lateNight = data.lateNight else { return buildQuote() }
        let page = makePage()
        // 3 颗装饰星（位置与颜色按预览：16px #F2A65E 上 120 右 44；11px #F6C89F 上 300 右 70；13px #FBE3B0 上 430 左 52）。
        let nightStars: [(CGFloat, CGFloat?, CGFloat?, CGFloat, UIColor)] = [
            (16, nil, 44, 120, AnnualReportPalette.orangeLight),
            (11, nil, 70, 300, AnnualReportPalette.peach),
            (13, 52, nil, 430, AnnualReportPalette.paleGold),
        ]
        for (size, left, right, top, color) in nightStars {
            let star = StarView()
            star.fillColor = color
            star.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(star)
            var constraints: [NSLayoutConstraint] = [
                star.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: top),
                star.widthAnchor.constraint(equalToConstant: size),
                star.heightAnchor.constraint(equalToConstant: size),
            ]
            if let left = left {
                constraints.append(star.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: left))
            } else if let right = right {
                constraints.append(star.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -right))
            }
            NSLayoutConstraint.activate(constraints)
        }
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop + AnnualReportMetrics.nightMoonTop)
        column.alignment = .leading
        // 月亮（84×84，左对齐；光晕 180＋虚线轨道 150×76 倾斜 -16°，居中于月亮）。
        let moonWrap = UIView()
        moonWrap.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            moonWrap.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.moonSize),
            moonWrap.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.moonSize),
        ])
        let moonGlow = RadialGlowView(color: AnnualReportPalette.paleGold, innerAlpha: 0.16, fadeStop: 0.70)
        moonGlow.translatesAutoresizingMaskIntoConstraints = false
        moonWrap.addSubview(moonGlow)
        NSLayoutConstraint.activate([
            moonGlow.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.glowMoonSize),
            moonGlow.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.glowMoonSize),
            moonGlow.centerXAnchor.constraint(equalTo: moonWrap.centerXAnchor),
            moonGlow.centerYAnchor.constraint(equalTo: moonWrap.centerYAnchor),
        ])
        let orbit = OrbitView()
        orbit.translatesAutoresizingMaskIntoConstraints = false
        moonWrap.addSubview(orbit)
        NSLayoutConstraint.activate([
            orbit.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.orbitWidth),
            orbit.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.orbitHeight),
            orbit.centerXAnchor.constraint(equalTo: moonWrap.centerXAnchor),
            orbit.centerYAnchor.constraint(equalTo: moonWrap.centerYAnchor),
        ])
        let moon = MoonView()
        moon.translatesAutoresizingMaskIntoConstraints = false
        moonWrap.addSubview(moon)
        NSLayoutConstraint.activate([
            moon.topAnchor.constraint(equalTo: moonWrap.topAnchor),
            moon.bottomAnchor.constraint(equalTo: moonWrap.bottomAnchor),
            moon.leadingAnchor.constraint(equalTo: moonWrap.leadingAnchor),
            moon.trailingAnchor.constraint(equalTo: moonWrap.trailingAnchor),
        ])
        column.addArrangedSubview(moonWrap)
        column.addArrangedSubview(kickerView(NSLocalizedString("year_review.fancy.late_night_title", comment: ""), color: AnnualReportPalette.nightPaper))
        column.setCustomSpacing(6, after: column.arrangedSubviews[1])
        // 两行大字：「凌晨」纸白＋时间橙色，波浪线在第二行下。
        let nightNum = UIView()
        nightNum.translatesAutoresizingMaskIntoConstraints = false
        let line1 = UILabel()
        line1.translatesAutoresizingMaskIntoConstraints = false
        line1.font = BearyDynamicType.annualReportBignumFont()
        line1.adjustsFontForContentSizeCategory = true
        line1.textColor = AnnualReportPalette.nightPaper
        line1.text = NSLocalizedString("annual_report.night_prefix", comment: "")
        nightNum.addSubview(line1)
        let line2 = UILabel()
        line2.translatesAutoresizingMaskIntoConstraints = false
        line2.font = BearyDynamicType.annualReportBignumFont()
        line2.adjustsFontForContentSizeCategory = true
        line2.textColor = AnnualReportPalette.orange
        line2.text = BearyLocalizedDate.timeString(from: lateNight.date, timeZone: lateNight.entry.diaryTimeZone)
        nightNum.addSubview(line2)
        let nightWave = SquiggleView()
        nightWave.translatesAutoresizingMaskIntoConstraints = false
        nightNum.addSubview(nightWave)
        NSLayoutConstraint.activate([
            line1.topAnchor.constraint(equalTo: nightNum.topAnchor),
            line1.leadingAnchor.constraint(equalTo: nightNum.leadingAnchor),
            line2.topAnchor.constraint(equalTo: line1.bottomAnchor),
            line2.leadingAnchor.constraint(equalTo: nightNum.leadingAnchor),
            nightWave.topAnchor.constraint(equalTo: line2.bottomAnchor, constant: -AnnualReportMetrics.bignumWaveOverlap),
            nightWave.leadingAnchor.constraint(equalTo: nightNum.leadingAnchor, constant: 4),
            nightWave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.bignumWaveWidth),
            nightWave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.bignumWaveHeight),
            nightWave.bottomAnchor.constraint(equalTo: nightNum.bottomAnchor),
        ])
        column.addArrangedSubview(nightNum)
        column.setCustomSpacing(14, after: column.arrangedSubviews[2])
        let nightDate = monthDayString(for: lateNight.date, timeZone: lateNight.entry.diaryTimeZone)
        let note = noteLabel(isPastYear
            ? String(format: AnnualReportCountCopy.text(.nightPast, count: lateNight.lateDays), nightDate, data.year, lateNight.lateDays)
            : String(format: AnnualReportCountCopy.text(.nightCurrent, count: lateNight.lateDays), nightDate, lateNight.lateDays),
            color: AnnualReportPalette.nightPaper.withAlphaComponent(0.75))
        column.addArrangedSubview(note)
        NSLayoutConstraint.activate([note.widthAnchor.constraint(equalTo: column.widthAnchor)])
        column.setCustomSpacing(14, after: nightNum)
        // 加料 v3：夜里的日记卡（晚九点后篇数·占比／过零点篇数·占比·夜晚数／
        // 最常深夜时段／趣味句；晚九点后为 0 整块隐藏，单项为 0 只藏该行）。
        if data.afterNineCount > 0, data.total > 0 {
            let percent = AnnualReportFillLogic.percent(part: data.afterNineCount, total: data.total) ?? 0
            let (card, stack) = fillCard(title: NSLocalizedString("annual_report.fill_night_title", comment: ""), dark: true)
            let mainText = String(format: AnnualReportCountCopy.text(.nightMain, count: data.afterNineCount), data.afterNineCount, percent)
            let mainLine = fillLine(mainText, dark: true)
            stack.addArrangedSubview(mainLine)
            stack.setCustomSpacing(10, after: stack.arrangedSubviews[0])
            var labelParts = [mainText]
            var previous: UIView = mainLine
            if data.nightEntryCount > 0 {
                let subPercent = AnnualReportFillLogic.percent(part: data.nightEntryCount, total: data.total) ?? 0
                let subText = String(format: AnnualReportCountCopy.text(.nightSub, count: data.nightEntryCount),
                                     data.nightEntryCount, subPercent, lateNight.lateDays)
                let subLine = fillLine(subText, dark: true)
                stack.addArrangedSubview(subLine)
                stack.setCustomSpacing(4, after: previous)
                previous = subLine
                labelParts.append(subText)
            }
            if let peak = AnnualReportFillLogic.mostFrequentNightHour(hourCounts: data.hourCounts) {
                let peakText = String(format: AnnualReportCountCopy.text(.nightPeak, count: peak.count), peak.hour, peak.count)
                let peakLine = fillLine(peakText, dark: true)
                stack.addArrangedSubview(peakLine)
                stack.setCustomSpacing(4, after: previous)
                labelParts.append(peakText)
            }
            var funText: String?
            if let fun = AnnualReportFillLogic.nightFun(afterNineCount: data.afterNineCount, total: data.total) {
                let key: String
                switch fun {
                case .fifth: key = "annual_report.fill_fun_night_fifth"
                case .third: key = "annual_report.fill_fun_night_third"
                case .half: key = "annual_report.fill_fun_night_half"
                case .most: key = "annual_report.fill_fun_night_most"
                }
                funText = NSLocalizedString(key, comment: "")
            }
            addFillFun(funText, to: stack, dark: true)
            if let funText = funText { labelParts.append(funText) }
            card.accessibilityLabel = labelParts.joined(separator: NSLocalizedString("annual_report.fill_label_separator", comment: ""))
            column.addArrangedSubview(card)
            NSLayoutConstraint.activate([card.widthAnchor.constraint(equalTo: column.widthAnchor)])
            column.setCustomSpacing(AnnualReportMetrics.fillTopGap, after: note)
        }
        let sleepy = cornerEmote(on: page, key: "sleepy", right: 28, bottom: 52, dark: true, size: AnnualReportMetrics.emoteLargeSize)
        return BuiltPage(view: page, emotes: [(sleepy, 0)], countUps: [], animateIn: nil)
    }

    /// P9 这一年的照片（每月首张缩略图 4 列网格，无图月为虚线空格）。
    private func buildPhotos() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(NSLocalizedString("year_review.fancy.photos_title", comment: "")))
        let numberLabel = bignumNumberLabel()
        let countUnit = UILabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: AnnualReportCountCopy.text(.photos, count: 0), unitLabel: countUnit))
        column.setCustomSpacing(8, after: column.arrangedSubviews[0])
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = AnnualReportMetrics.photoGridGap
        for row in 0..<3 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = AnnualReportMetrics.photoGridGap
            for month in (row * 4 + 1)...(row * 4 + 4) {
                rowStack.addArrangedSubview(photoCell(month: month))
            }
            grid.addArrangedSubview(rowStack)
        }
        column.addArrangedSubview(grid)
        column.setCustomSpacing(24, after: column.arrangedSubviews[1])
        if let most = data.mostPhotosEntry {
            let note = noteLabel(String(format: NSLocalizedString("annual_report.photos_note", comment: ""), most.count, monthDayString(for: most.date, timeZone: most.entry.diaryTimeZone)))
            column.addArrangedSubview(note)
            column.setCustomSpacing(14, after: grid)
        }
        // 小数据：平均每篇照片＋有照片的月份数。
        if data.totalPhotos > 0, data.total > 0 {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_photos_per_entry", comment: ""),
                                oneDecimalString(Double(data.totalPhotos) / Double(data.total)),
                                data.monthlyPhotos.count), to: column)
        }
        let love = cornerEmote(on: page, key: "love", right: 24, bottom: 20)
        let countUp = CountUpAnimator(label: numberLabel, target: data.totalPhotos, unitLabel: countUnit, unitKey: .photos)
        return BuiltPage(view: page, emotes: [(love, 0)], countUps: [countUp], animateIn: { countUp.start() })
    }

    /// 单月照片格（有图：白边拍立得＋缩略图＋重试钮；无图：虚线空格；奇数格 -1.2°、偶数格 +1°）。
    func photoCell(month: Int) -> UIView {
        let wrap = UIStackView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        wrap.axis = .vertical
        wrap.alignment = .fill
        let cell = UIView()
        cell.translatesAutoresizingMaskIntoConstraints = false
        cell.layer.cornerRadius = AnnualReportMetrics.photoRadius
        cell.layer.borderWidth = AnnualReportMetrics.photoBorderWidth
        cell.layer.borderColor = AnnualReportPalette.card.cgColor
        cell.layer.shadowColor = UIColor(red: 90 / 255, green: 60 / 255, blue: 20 / 255, alpha: 1).cgColor
        cell.layer.shadowOpacity = 0.14
        cell.layer.shadowRadius = 5
        cell.layer.shadowOffset = CGSize(width: 0, height: 4)
        // cell 不裁剪，阴影才能画出格外；圆角裁剪改由内层 imageView
        // 承担（无图虚线格在下方分支恢复裁剪，行为不变）。
        cell.clipsToBounds = false
        cell.heightAnchor.constraint(equalTo: cell.widthAnchor).isActive = true
        cell.transform = CGAffineTransform(rotationAngle: (month % 2 == 1 ? -1.2 : 1.0) * CGFloat.pi / 180)
        if reviewSource?.current != false, let photo = data.monthlyPhotos[month], photo.entry.isContentExposable, let key = photo.imageKey, let url = BearyImageURLs.imageURL(key: key, thumb: BearyImageLoader.shared.shouldUseThumbnailOnly(forKey: key)) {
            let imageView = UIImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            // 内缩白边宽、圆角扣白边宽：图片不盖 cell 层白边，内缘
            // 与白边内侧圆角对齐。
            imageView.layer.cornerRadius = max(0, AnnualReportMetrics.photoRadius - AnnualReportMetrics.photoBorderWidth)
            cell.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.topAnchor.constraint(equalTo: cell.topAnchor, constant: AnnualReportMetrics.photoBorderWidth),
                imageView.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -AnnualReportMetrics.photoBorderWidth),
                imageView.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: AnnualReportMetrics.photoBorderWidth),
                imageView.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -AnnualReportMetrics.photoBorderWidth),
            ])
            let retry = bearyFeedRetryButton(target: self, action: #selector(photoRetryTapped(_:)))
            cell.addSubview(retry)
            NSLayoutConstraint.activate([
                retry.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                retry.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                retry.widthAnchor.constraint(equalToConstant: 44),
                retry.heightAnchor.constraint(equalToConstant: 44),
            ])
            bearyFeedLoadImage(into: imageView, url: url, retryButton: retry, downsampleToWidth: 360) { [weak self, weak imageView] _ in
                guard let self, self.reviewSource?.current != false else { imageView?.bearySetImage(url: nil); return }
            }
        } else {
            cell.backgroundColor = AnnualReportPalette.card
            cell.layer.borderWidth = 0
            cell.layer.shadowOpacity = 0
            // 无图格无阴影，恢复裁剪：底色与虚线仍按圆角收边，不变。
            cell.clipsToBounds = true
            let dashed = DashedBorderView()
            dashed.translatesAutoresizingMaskIntoConstraints = false
            dashed.strokeColor = AnnualReportPalette.emptyBorder
            dashed.lineWidth = 1.5
            cell.addSubview(dashed)
            NSLayoutConstraint.activate([
                dashed.topAnchor.constraint(equalTo: cell.topAnchor),
                dashed.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
                dashed.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                dashed.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            ])
            cell.isAccessibilityElement = true
            cell.accessibilityLabel = String(format: NSLocalizedString("year_review.fancy.photo_month_empty_accessibility", comment: ""), monthShortName(month))
        }
        wrap.addArrangedSubview(cell)
        let monthLabel = UILabel()
        monthLabel.translatesAutoresizingMaskIntoConstraints = false
        monthLabel.font = BearyDynamicType.annualReportMonthFont()
        monthLabel.adjustsFontForContentSizeCategory = true
        monthLabel.textColor = AnnualReportPalette.gray
        monthLabel.textAlignment = .center
        monthLabel.text = monthShortName(month)
        wrap.addArrangedSubview(monthLabel)
        wrap.setCustomSpacing(AnnualReportMetrics.photoMonthTop, after: cell)
        return wrap
    }

    @objc private func photoRetryTapped(_ sender: BearyFeedRetryButton) {
        guard reviewSource?.current != false, sender.isDescendant(of: view) else { return }
        bearyFeedPerformRetry(sender)
    }

    /// P10 城市（pin 图标标题＋最大城市＋波浪线＋其余城市 chips）。
    private func buildCities() -> BuiltPage {
        guard let top = data.cities.first else { return buildQuote() }
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        // 标题行：pin 图标（22pt 墨色）＋文字＋波浪线。
        let kickerContainer = UIView()
        kickerContainer.translatesAutoresizingMaskIntoConstraints = false
        let kickerRow = UIStackView()
        kickerRow.translatesAutoresizingMaskIntoConstraints = false
        kickerRow.axis = .horizontal
        kickerRow.alignment = .center
        kickerRow.spacing = AnnualReportMetrics.pinKickerGap
        let pin = UIImageView(image: BearyIconImages.image(named: "icon_pin", pointSize: 22))
        pin.translatesAutoresizingMaskIntoConstraints = false
        pin.tintColor = AnnualReportPalette.ink
        NSLayoutConstraint.activate([
            pin.widthAnchor.constraint(equalToConstant: 22),
            pin.heightAnchor.constraint(equalToConstant: 22),
        ])
        kickerRow.addArrangedSubview(pin)
        let kickerLabel = UILabel()
        kickerLabel.translatesAutoresizingMaskIntoConstraints = false
        kickerLabel.font = BearyDynamicType.annualReportKickerFont()
        kickerLabel.adjustsFontForContentSizeCategory = true
        kickerLabel.textColor = AnnualReportPalette.ink
        kickerLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("year_review.fancy.cities_title", comment: "") as NSString, data.cities.count) as String
        kickerRow.addArrangedSubview(kickerLabel)
        kickerContainer.addSubview(kickerRow)
        let kickerWave = SquiggleView()
        kickerWave.translatesAutoresizingMaskIntoConstraints = false
        kickerContainer.addSubview(kickerWave)
        NSLayoutConstraint.activate([
            kickerRow.topAnchor.constraint(equalTo: kickerContainer.topAnchor),
            kickerRow.leadingAnchor.constraint(equalTo: kickerContainer.leadingAnchor),
            kickerWave.topAnchor.constraint(equalTo: kickerRow.bottomAnchor, constant: 2),
            kickerWave.leadingAnchor.constraint(equalTo: kickerContainer.leadingAnchor),
            kickerWave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveWidth),
            kickerWave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.kickerWaveHeight),
            kickerWave.bottomAnchor.constraint(equalTo: kickerContainer.bottomAnchor),
        ])
        column.addArrangedSubview(kickerContainer)
        // 最大城市：62 衬线＋「· N 篇」20 灰，波浪线在城市名下。
        let cityContainer = UIView()
        cityContainer.translatesAutoresizingMaskIntoConstraints = false
        let cityRow = UIStackView()
        cityRow.translatesAutoresizingMaskIntoConstraints = false
        cityRow.axis = .horizontal
        cityRow.alignment = .lastBaseline
        // 单位模板自带点前空格（「 · N 篇」），行距归零防双份间距。
        cityRow.spacing = 0
        let cityLabel = UILabel()
        cityLabel.translatesAutoresizingMaskIntoConstraints = false
        cityLabel.font = BearyDynamicType.annualReportCityFont()
        cityLabel.adjustsFontForContentSizeCategory = true
        // 长城市名／大字号最多两行换行，不缩字号。
        cityLabel.numberOfLines = 2
        cityLabel.lineBreakMode = .byTruncatingTail
        // 长城市名压缩下限：不许被单位标签挤成一字一行。
        let cityFloor = cityLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 120)
        cityFloor.priority = UILayoutPriority(999)
        cityFloor.isActive = true
        cityLabel.textColor = AnnualReportPalette.ink
        cityLabel.text = top.name
        cityRow.addArrangedSubview(cityLabel)
        let cityUnit = UILabel()
        cityUnit.translatesAutoresizingMaskIntoConstraints = false
        cityUnit.font = BearyDynamicType.annualReportCityUnitFont()
        cityUnit.adjustsFontForContentSizeCategory = true
        cityUnit.textColor = AnnualReportPalette.gray
        cityUnit.text = NSString.localizedStringWithFormat(NSLocalizedString("annual_report.cities_top_unit", comment: "") as NSString, top.count) as String
        cityRow.addArrangedSubview(cityUnit)
        cityContainer.addSubview(cityRow)
        let cityWave = SquiggleView()
        cityWave.translatesAutoresizingMaskIntoConstraints = false
        cityContainer.addSubview(cityWave)
        cityLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        cityUnit.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            cityRow.topAnchor.constraint(equalTo: cityContainer.topAnchor),
            cityRow.leadingAnchor.constraint(equalTo: cityContainer.leadingAnchor),
            cityRow.trailingAnchor.constraint(lessThanOrEqualTo: cityContainer.trailingAnchor),
            cityWave.topAnchor.constraint(equalTo: cityRow.bottomAnchor, constant: -4),
            cityWave.leadingAnchor.constraint(equalTo: cityContainer.leadingAnchor, constant: 2),
            cityWave.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.cityWaveWidth),
            cityWave.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.cityWaveHeight),
            cityWave.bottomAnchor.constraint(equalTo: cityContainer.bottomAnchor),
        ])
        column.addArrangedSubview(cityContainer)
        column.setCustomSpacing(10, after: kickerContainer)
        let note1 = noteLabel(String(format: NSLocalizedString("annual_report.cities_note", comment: ""), top.name))
        column.addArrangedSubview(note1)
        column.setCustomSpacing(14, after: cityContainer)
        if data.cities.count > 1 {
            let rule = UIView()
            rule.translatesAutoresizingMaskIntoConstraints = false
            rule.backgroundColor = AnnualReportPalette.divider
            NSLayoutConstraint.activate([rule.heightAnchor.constraint(equalToConstant: 1)])
            column.addArrangedSubview(rule)
            column.setCustomSpacing(AnnualReportMetrics.cityRuleTop, after: note1)
            let flow = ChipFlowView()
            flow.translatesAutoresizingMaskIntoConstraints = false
            // chips 封顶 8 个，城市再多也不撑爆页面（总数在标题里已报）。
            for city in data.cities.dropFirst().prefix(8) {
                flow.addChip(city.name)
            }
            column.addArrangedSubview(flow)
            column.setCustomSpacing(AnnualReportMetrics.chipsTop, after: rule)
        }
        // 小数据：去过城市数＋第一名占（有城市记录篇数）占比，不足 1% 隐藏。
        let cityTotal = data.cities.reduce(0) { $0 + $1.count }
        if let share = AnnualReportFillLogic.smallPercent(part: top.count, total: cityTotal) {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_cities_share", comment: ""),
                                data.cities.count, share), to: column)
            column.setCustomSpacing(14, after: column.arrangedSubviews[column.arrangedSubviews.count - 2])
        }
        return BuiltPage(view: page, emotes: [], countUps: [], animateIn: nil)
    }

    /// P11 常写的词＋标签（词行由 wordprint 异步回填；标签行直接用 topTags）。
    private func buildWordsTags() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        let wordsTitle = sectionTitle(annualText("year_review.fancy.top_words_title", pastKey: "year_review.fancy.top_words_title_past"))
        wordsTitle.tag = 9101
        column.addArrangedSubview(wordsTitle)
        let rowsStack = UIStackView()
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        rowsStack.axis = .vertical
        rowsStack.spacing = BearySpace.md
        column.addArrangedSubview(rowsStack)
        column.setCustomSpacing(18, after: column.arrangedSubviews[0])
        wordRowsStack = rowsStack
        if wordprint == nil {
            let placeholder = noteLabel(NSLocalizedString("annual_report.words_loading", comment: ""))
            column.addArrangedSubview(placeholder)
            column.setCustomSpacing(18, after: rowsStack)
            wordPlaceholder = placeholder
        }
        // 两节间波浪分隔（上 36、波浪 8、下 14）。
        let divider = SquiggleDividerView()
        divider.tag = 9102
        divider.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([divider.heightAnchor.constraint(equalToConstant: 8)])
        column.addArrangedSubview(divider)
        column.setCustomSpacing(36, after: wordPlaceholder ?? rowsStack)
        let tagsTitle = sectionTitle(NSLocalizedString("year_review.fancy.top_tags_title", comment: ""))
        tagsTitle.isHidden = data.topTags.isEmpty
        divider.isHidden = data.topTags.isEmpty
        column.addArrangedSubview(tagsTitle)
        column.setCustomSpacing(14, after: divider)
        var tagFills: [(UIView, CGFloat)] = []
        let peak = data.topTags.map { $0.count }.max() ?? 1
        for tag in data.topTags {
            let (row, fill, _) = tagRow(tag: tag, peak: peak)
            column.addArrangedSubview(row)
            tagFills.append((fill, CGFloat(tag.count) / CGFloat(peak)))
        }
        let wink = cornerEmote(on: page, key: "wink", right: 24, bottom: 20)
        return BuiltPage(view: page, emotes: [(wink, 0)], countUps: [], animateIn: {
            for (fill, ratio) in tagFills {
                guard let track = fill.superview else { continue }
                // 填充宽用比例约束（fill 宽 = 轨道宽 × ratio），不写绝对值快照：
                // 入场时布局未完成或之后改宽都不会错位/溢出。
                for constraint in track.constraints + fill.constraints where constraint.firstItem === fill && constraint.firstAttribute == .width {
                    constraint.isActive = false
                }
                let target = fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: ratio)
                target.isActive = true
                track.clipsToBounds = true
                track.layoutIfNeeded()
                // 减动效直设终值；否则整条从左侧滑入（位移，不改宽度生长）。
                guard BearyMotion.animated(true) else { continue }
                fill.transform = CGAffineTransform(translationX: -fill.bounds.width, y: 0)
                UIView.animate(withDuration: AnnualReportMetrics.barRiseDuration, delay: 0, usingSpringWithDamping: AnnualReportMetrics.barRiseDamping, initialSpringVelocity: AnnualReportMetrics.barRiseVelocity, options: [.curveEaseOut], animations: {
                    fill.transform = .identity
                }, completion: nil)
            }
        })
    }

    /// 词行：词（52 宽）＋「N 篇」（44 宽）＋ 12 点条（亮起数＝篇数，上限 12）＋「×N」出现次数（推到最右）。
    func wordRow(word: String, docCount: Int, totalCount: Int, maxDoc: Int) -> UIView {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        let wordLabel = UILabel()
        wordLabel.translatesAutoresizingMaskIntoConstraints = false
        wordLabel.font = BearyDynamicType.annualReportWordFont()
        wordLabel.adjustsFontForContentSizeCategory = true
        // 长词最多两行换行，不缩字号；列宽先让、点阵不挤出屏。
        wordLabel.numberOfLines = 2
        wordLabel.lineBreakMode = .byWordWrapping
        wordLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        wordLabel.textColor = AnnualReportPalette.ink
        wordLabel.text = word
        NSLayoutConstraint.activate([
            wordLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.wordColWidth),
            wordLabel.widthAnchor.constraint(lessThanOrEqualToConstant: AnnualReportMetrics.wordColMaxWidth),
        ])
        row.addArrangedSubview(wordLabel)
        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.annualPaperSecondaryFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.numberOfLines = 1
        countLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        countLabel.textColor = AnnualReportPalette.gray
        countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("annual_report.word_doc_count", comment: "") as NSString, docCount) as String
        NSLayoutConstraint.activate([countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.wordCountColWidth)])
        row.addArrangedSubview(countLabel)
        let dots = UIStackView()
        dots.translatesAutoresizingMaskIntoConstraints = false
        dots.axis = .horizontal
        dots.spacing = AnnualReportMetrics.wordDotGap
        let lit = min(docCount, 12)
        for index in 0..<12 {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = index < lit ? AnnualReportPalette.orange : AnnualReportPalette.track
            dot.layer.cornerRadius = AnnualReportMetrics.wordDotSize / 2
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.wordDotSize),
                dot.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.wordDotSize),
            ])
            dots.addArrangedSubview(dot)
        }
        dots.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        row.addArrangedSubview(dots)
        let spacer = UIView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        let occ = UILabel()
        occ.translatesAutoresizingMaskIntoConstraints = false
        occ.font = BearyDynamicType.annualReportOccFont()
        occ.adjustsFontForContentSizeCategory = true
        occ.numberOfLines = 1
        occ.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        occ.textColor = AnnualReportPalette.orangeText
        occ.text = String(format: NSLocalizedString("annual_report.occ_format", comment: ""), totalCount)
        row.addArrangedSubview(occ)
        return row
    }

    /// 标签行：标签（62 宽，名前加 #）＋「N 篇」（40 宽）＋「×N」（＝篇数）＋轨道（填充渐变，宽＝篇数/峰值）。
    func tagRow(tag: AnnualReportData.TagCount, peak: Int) -> (UIView, UIView, NSLayoutConstraint) {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 0
        let tagLabel = UILabel()
        tagLabel.translatesAutoresizingMaskIntoConstraints = false
        tagLabel.font = BearyDynamicType.annualReportTagFont()
        tagLabel.adjustsFontForContentSizeCategory = true
        // 长标签最多两行换行，不缩字号；列宽先让、轨道不挤出屏。
        tagLabel.numberOfLines = 2
        tagLabel.lineBreakMode = .byWordWrapping
        tagLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tagLabel.textColor = AnnualReportPalette.ink
        tagLabel.text = String(format: NSLocalizedString("annual_report.tag_format", comment: ""), tag.name)
        NSLayoutConstraint.activate([
            tagLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.tagColWidth),
            tagLabel.widthAnchor.constraint(lessThanOrEqualToConstant: AnnualReportMetrics.tagColMaxWidth),
        ])
        row.addArrangedSubview(tagLabel)
        let countLabel = UILabel()
        countLabel.translatesAutoresizingMaskIntoConstraints = false
        countLabel.font = BearyDynamicType.annualPaperSecondaryFont()
        countLabel.adjustsFontForContentSizeCategory = true
        countLabel.numberOfLines = 1
        countLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        countLabel.textColor = AnnualReportPalette.gray
        countLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("annual_report.word_doc_count", comment: "") as NSString, tag.count) as String
        NSLayoutConstraint.activate([countLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.tagCountColWidth)])
        row.addArrangedSubview(countLabel)
        let occ = UILabel()
        occ.translatesAutoresizingMaskIntoConstraints = false
        occ.font = BearyDynamicType.annualReportOccFont()
        occ.adjustsFontForContentSizeCategory = true
        occ.numberOfLines = 1
        occ.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        occ.textColor = AnnualReportPalette.orangeText
        occ.text = String(format: NSLocalizedString("annual_report.occ_format", comment: ""), tag.count)
        row.addArrangedSubview(occ)
        let track = UIView()
        track.translatesAutoresizingMaskIntoConstraints = false
        track.backgroundColor = AnnualReportPalette.track
        track.layer.cornerRadius = AnnualReportMetrics.tagTrackRadius
        NSLayoutConstraint.activate([
            track.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.tagTrackHeight),
            track.widthAnchor.constraint(greaterThanOrEqualToConstant: AnnualReportMetrics.tagTrackMinWidth),
        ])
        track.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // 填充用 CAGradientLayer 作图层的视图，渐变自动跟随 fill 的尺寸。
        let fill = GradientFillView()
        fill.translatesAutoresizingMaskIntoConstraints = false
        fill.layer.cornerRadius = AnnualReportMetrics.tagTrackRadius
        track.addSubview(fill)
        let fillWidth = fill.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            fillWidth,
        ])
        row.addArrangedSubview(track)
        row.setCustomSpacing(2, after: countLabel)
        row.setCustomSpacing(12, after: occ)
        return (row, fill, fillWidth)
    }

    /// P12 最常写在 21 点（24 小时分布，峰值标 21 点）。
    private func buildHours() -> BuiltPage {
        let page = makePage()
        let star1 = StarView()
        star1.fillColor = AnnualReportPalette.orangeLight
        star1.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(star1)
        NSLayoutConstraint.activate([
            star1.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 130),
            star1.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -40),
            star1.widthAnchor.constraint(equalToConstant: 15),
            star1.heightAnchor.constraint(equalToConstant: 15),
        ])
        let star2 = StarView()
        star2.fillColor = AnnualReportPalette.peach
        star2.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(star2)
        NSLayoutConstraint.activate([
            star2.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 330),
            star2.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 30),
            star2.widthAnchor.constraint(equalToConstant: 11),
            star2.heightAnchor.constraint(equalToConstant: 11),
        ])
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        // 时段桶：0–6 深夜、6–12 早上、12–18 下午、18–24 晚上，取篇数最多的时段（平手取最早）。
        let buckets = [(0, 6, "annual_report.period_night"), (6, 12, "annual_report.period_morning"), (12, 18, "annual_report.period_afternoon"), (18, 24, "annual_report.period_evening")]
        var bestPeriodKey = buckets[0].2
        var bestPeriodCount = -1
        for (start, end, key) in buckets {
            let count = data.hourCounts[start..<end].reduce(0, +)
            if count > bestPeriodCount {
                bestPeriodCount = count
                bestPeriodKey = key
            }
        }
        column.addArrangedSubview(kickerView(String(format: NSLocalizedString("year_review.fancy.most_common_hour_title", comment: ""), NSLocalizedString(bestPeriodKey, comment: ""))))
        let sub2 = noteLabel(NSLocalizedString("annual_report.hours_sub", comment: ""))
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(14, after: column.arrangedSubviews[0])
        guard let peakHour = data.peakHour else { return buildQuote() }
        let numberLabel = bignumNumberLabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: NSLocalizedString("annual_report.unit_hour", comment: "")))
        column.setCustomSpacing(8, after: sub2)
        // 小时图：24 条，条宽 8、最小 3、区高 150、底边框 1px；峰值橙、次高两档暖色。
        let peakCount = data.hourCounts.max() ?? 1
        let distinctSorted = Array(Set(data.hourCounts)).sorted(by: >)
        let secondCount = distinctSorted.count > 1 ? distinctSorted[1] : nil
        let thirdCount = distinctSorted.count > 2 ? distinctSorted[2] : nil
        let chart = UIView()
        chart.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([chart.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.hourChartHeight)])
        let border = UIView()
        border.translatesAutoresizingMaskIntoConstraints = false
        border.backgroundColor = AnnualReportPalette.divider
        chart.addSubview(border)
        NSLayoutConstraint.activate([
            border.leadingAnchor.constraint(equalTo: chart.leadingAnchor),
            border.trailingAnchor.constraint(equalTo: chart.trailingAnchor),
            border.bottomAnchor.constraint(equalTo: chart.bottomAnchor),
            border.heightAnchor.constraint(equalToConstant: 1),
        ])
        let barsStack = UIStackView()
        barsStack.translatesAutoresizingMaskIntoConstraints = false
        barsStack.axis = .horizontal
        barsStack.alignment = .bottom
        barsStack.distribution = .fillEqually
        barsStack.spacing = AnnualReportMetrics.barGap
        chart.addSubview(barsStack)
        NSLayoutConstraint.activate([
            barsStack.topAnchor.constraint(equalTo: chart.topAnchor),
            barsStack.bottomAnchor.constraint(equalTo: chart.bottomAnchor),
            barsStack.leadingAnchor.constraint(equalTo: chart.leadingAnchor),
            barsStack.trailingAnchor.constraint(equalTo: chart.trailingAnchor),
        ])
        var barTargets: [(BarView, CGFloat)] = []
        for hour in 0..<24 {
            let count = data.hourCounts[hour]
            let height = max(CGFloat(count) * AnnualReportMetrics.hourBarMaxHeight / CGFloat(max(peakCount, 1)), AnnualReportMetrics.hourBarMinHeight)
            let color: UIColor
            if count == peakCount, count > 0 {
                color = AnnualReportPalette.orange
            } else if let second = secondCount, count == second, count > 0 {
                color = AnnualReportPalette.orangeLight
            } else if let third = thirdCount, count == third, count > 0 {
                color = AnnualReportPalette.orangeLight
            } else {
                color = AnnualReportPalette.paleBar
            }
            let col = UIStackView()
            col.translatesAutoresizingMaskIntoConstraints = false
            col.axis = .vertical
            col.alignment = .center
            col.spacing = AnnualReportMetrics.hourColumnGap
            if count == peakCount, peakCount > 0 {
                let peakLabel = UILabel()
                peakLabel.translatesAutoresizingMaskIntoConstraints = false
                peakLabel.font = BearyDynamicType.annualReportPeakLabelFont()
                peakLabel.adjustsFontForContentSizeCategory = true
                // 每列仅约 9pt：标签限宽 36 居中溢出到邻列上方，不许
                // 把列撑宽挤压整图；大字号缩字保完整。
                peakLabel.numberOfLines = 1
                peakLabel.adjustsFontSizeToFitWidth = true
                peakLabel.minimumScaleFactor = 0.7
                peakLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
                peakLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 36).isActive = true
                // 不设最小宽 required：24 列等宽每列仅约 9，min 24 会与
                // fillEqually 总宽 required 冲突被 solver 任意打破；
                // 标签宽由文字决定、居中溢出邻列上方即可。
                peakLabel.textColor = AnnualReportPalette.orangeText
                peakLabel.text = String(format: NSLocalizedString("annual_report.hours_peak_label", comment: ""), peakHour)
                col.addArrangedSubview(peakLabel)
            }
            let bar = BarView(color: color, topRadius: 4, bottomRadius: 2)
            bar.translatesAutoresizingMaskIntoConstraints = false
            // 整柱升入：裁剪容器定高，柱子整根从基线下抬上来，高度不变。
            let clip = UIView()
            clip.translatesAutoresizingMaskIntoConstraints = false
            clip.clipsToBounds = true
            clip.addSubview(bar)
            NSLayoutConstraint.activate([
                clip.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.hourBarWidth),
                clip.heightAnchor.constraint(equalToConstant: height),
                bar.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
                bar.heightAnchor.constraint(equalToConstant: height),
            ])
            if BearyMotion.animated(true) {
                bar.transform = CGAffineTransform(translationX: 0, y: height)
            }
            col.addArrangedSubview(clip)
            barsStack.addArrangedSubview(col)
            barTargets.append((bar, height))
        }
        // 审查批2-33：小时柱图读屏报结论句（峰值时段＋篇数）。
        chart.isAccessibilityElement = true
        let peakHours = tiedIndices(data.hourCounts, peak: true)
        if peakHours.isEmpty {
            chart.accessibilityLabel = NSLocalizedString("annual_report.chart_empty_label", comment: "")
        } else if peakHours.count > 1 {
            let joined = peakHours.map { String($0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            chart.accessibilityLabel = String(format: AnnualReportCountCopy.text(.hourChartTied, count: peakCount), joined, peakCount)
        } else {
            chart.accessibilityLabel = String(format: AnnualReportCountCopy.text(.hourChart, count: peakCount), peakHour, peakCount)
        }
        column.addArrangedSubview(chart)
        column.setCustomSpacing(34, after: column.arrangedSubviews[2])
        let axis = UIStackView()
        axis.translatesAutoresizingMaskIntoConstraints = false
        axis.axis = .horizontal
        axis.distribution = .equalSpacing
        for label in ["0", "6", "12", "18", "24"] {
            let axisLabel = UILabel()
            axisLabel.translatesAutoresizingMaskIntoConstraints = false
            axisLabel.font = BearyDynamicType.annualReportAxisFont()
            axisLabel.adjustsFontForContentSizeCategory = true
            axisLabel.textColor = AnnualReportPalette.gray
            axisLabel.text = label
            axis.addArrangedSubview(axisLabel)
        }
        column.addArrangedSubview(axis)
        column.setCustomSpacing(8, after: chart)
        let note = noteLabel(parts: [
            (NSLocalizedString("annual_report.hours_note_prefix", comment: ""), false),
            ("\(data.nightEntryCount)", true),
            (AnnualReportCountCopy.text(.hoursMid, count: data.nightEntryCount), false),
            ("\(data.afterNineCount)", true),
            (AnnualReportCountCopy.text(.hoursSuffix, count: data.afterNineCount), false),
        ])
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: axis)
        if peakHours.count > 1 {
            let joined = peakHours.map { String($0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            addSmallNote(String(format: AnnualReportCountCopy.text(.hoursTied, count: peakCount), joined, peakCount), to: column)
        }
        // 小数据：高峰小时占比，不足 1% 隐藏。
        if let share = AnnualReportFillLogic.smallPercent(part: peakCount, total: data.total) {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_hours_peak_share", comment: ""), share), to: column)
        }
        let goodnight = cornerEmote(on: page, key: "goodnight", right: 28, bottom: 44)
        let countUp = CountUpAnimator(label: numberLabel, target: peakHour)
        return BuiltPage(view: page, emotes: [(goodnight, 0)], countUps: [countUp], animateIn: {
            countUp.start()
            for (index, (bar, _)) in barTargets.enumerated() {
                guard BearyMotion.animated(true) else { continue }
                UIView.animate(withDuration: AnnualReportMetrics.barRiseDuration, delay: Double(index) * AnnualReportMetrics.hourBarStagger, usingSpringWithDamping: AnnualReportMetrics.barRiseDamping, initialSpringVelocity: AnnualReportMetrics.barRiseVelocity, options: [.curveEaseOut], animations: {
                    bar.transform = .identity
                }, completion: nil)
            }
        })
    }

    /// P13 写得最长的一篇（手稿卡＋装饰文行）。
    private func buildLongest() -> BuiltPage {
        guard let longest = data.longestEntry else { return buildQuote() }
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(NSLocalizedString("annual_report.longest_kicker", comment: "")))
        let sub2 = noteLabel(monthDayString(for: longest.date, timeZone: longest.entry.diaryTimeZone))
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(14, after: column.arrangedSubviews[0])
        let numberLabel = bignumNumberLabel()
        let countUnit = UILabel()
        column.addArrangedSubview(bignumView(numberLabel: numberLabel, unit: AnnualReportCountCopy.text(.chars, count: 0), unitLabel: countUnit))
        column.setCustomSpacing(8, after: sub2)
        // 手稿卡（米白底、描边、圆角 18、内边距 20/22/18、上边距 30、投影、顶部和纸胶带）。
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = AnnualReportPalette.card
        card.layer.borderWidth = 1
        card.layer.borderColor = AnnualReportPalette.cardBorder.cgColor
        card.layer.cornerRadius = AnnualReportMetrics.bookCardRadius
        card.layer.shadowColor = BearyShadow.annualCardShadowColor
        card.layer.shadowOpacity = 0.10
        card.layer.shadowRadius = 13
        card.layer.shadowOffset = CGSize(width: 0, height: 8)
        column.addArrangedSubview(card)
        column.setCustomSpacing(AnnualReportMetrics.bookCardTop, after: column.arrangedSubviews[2])
        let tape = TapeView()
        tape.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(tape)
        NSLayoutConstraint.activate([
            tape.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.tapeWidth),
            tape.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.tapeHeight),
            tape.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            tape.topAnchor.constraint(equalTo: card.topAnchor, constant: -AnnualReportMetrics.tapeHeight / 2),
        ])
        let cardStack = UIStackView()
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = 0
        card.addSubview(cardStack)
        NSLayoutConstraint.activate([
            cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -18),
            cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
        ])
        let dayCount = data.dayCounts[longest.date] ?? 1
        let dateRow = UILabel()
        dateRow.translatesAutoresizingMaskIntoConstraints = false
        dateRow.font = BearyDynamicType.annualReportNoteBoldFont()
        dateRow.adjustsFontForContentSizeCategory = true
        dateRow.textColor = AnnualReportPalette.orangeText
        dateRow.text = dayCount <= 1
            ? String(format: NSLocalizedString("annual_report.longest_day_single", comment: ""), monthDayString(for: longest.date, timeZone: longest.entry.diaryTimeZone))
            : String(format: NSLocalizedString("annual_report.longest_day_multi", comment: ""), monthDayString(for: longest.date, timeZone: longest.entry.diaryTimeZone), dayCount)
        cardStack.addArrangedSubview(dateRow)
        // 7 条装饰文行（高 8、圆角 4、间距 10、上边距 16；奇 #EADFCB、偶 #F0E6D2）。
        let lineWidths: [CGFloat] = [1.0, 0.92, 1.0, 0.78, 1.0, 0.88, 0.60]
        var previous: UIView = dateRow
        var previousGap: CGFloat = AnnualReportMetrics.msLineTop
        for (index, fraction) in lineWidths.enumerated() {
            let line = UIView()
            line.translatesAutoresizingMaskIntoConstraints = false
            line.backgroundColor = index % 2 == 0 ? AnnualReportPalette.divider : AnnualReportPalette.track
            line.layer.cornerRadius = AnnualReportMetrics.msLineRadius
            // 线宽是栈宽的分数、fill 又把线两边钉满栈宽，分数<1 时
            // 两式只在栈宽 0 处成立，整列被压窄竖排（153 真机）。
            // 包容器填满栈宽，线在容器内按分数靠左。
            let lineWrap = UIView()
            lineWrap.translatesAutoresizingMaskIntoConstraints = false
            lineWrap.addSubview(line)
            cardStack.addArrangedSubview(lineWrap)
            NSLayoutConstraint.activate([
                line.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.msLineHeight),
                line.widthAnchor.constraint(equalTo: lineWrap.widthAnchor, multiplier: fraction),
                line.topAnchor.constraint(equalTo: lineWrap.topAnchor),
                line.bottomAnchor.constraint(equalTo: lineWrap.bottomAnchor),
                line.leadingAnchor.constraint(equalTo: lineWrap.leadingAnchor),
            ])
            cardStack.setCustomSpacing(previousGap, after: previous)
            previous = lineWrap
            previousGap = AnnualReportMetrics.msLineGap
        }
        let ellipsis = UILabel()
        ellipsis.translatesAutoresizingMaskIntoConstraints = false
        ellipsis.font = BearyDynamicType.annualCappedSecondaryFont()
        ellipsis.adjustsFontForContentSizeCategory = true
        ellipsis.textColor = AnnualReportPalette.gray
        let ellipsisText = NSMutableAttributedString(string: "……")
        ellipsisText.addAttribute(.kern, value: 2, range: NSRange(location: 0, length: ellipsisText.length))
        ellipsis.attributedText = ellipsisText
        cardStack.addArrangedSubview(ellipsis)
        cardStack.setCustomSpacing(12, after: previous)
        let note1 = noteLabel(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.longest_note1", comment: "") as NSString, data.shortestChars) as String)
        column.addArrangedSubview(note1)
        column.setCustomSpacing(14, after: card)
        let note2 = noteLabel(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.longest_note2", comment: "") as NSString, data.averageCharsPerEntry) as String)
        column.addArrangedSubview(note2)
        column.setCustomSpacing(6, after: note1)
        // 小数据：最长篇占全年字数＋是平均篇幅的倍数，分母为 0／占比不足 1% 隐藏。
        if data.averageCharsPerEntry > 0,
           let share = AnnualReportFillLogic.smallPercent(part: longest.chars, total: data.totalChars) {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_longest_share", comment: ""),
                                share, oneDecimalString(Double(longest.chars) / Double(data.averageCharsPerEntry))), to: column)
        }
        let proud = cornerEmote(on: page, key: "proud", right: 28, bottom: 44)
        let countUp = CountUpAnimator(label: numberLabel, target: longest.chars, unitLabel: countUnit, unitKey: .chars)
        return BuiltPage(view: page, emotes: [(proud, 0)], countUps: [countUp], animateIn: { countUp.start() })
    }

    /// P14 四季（2×2 季卡＋当季词胶囊，由 wordprint 回填）。
    private func buildSeasons() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(NSLocalizedString("annual_report.seasons_kicker", comment: "")))
        let seasonNames = [
            NSLocalizedString("annual_report.season_spring", comment: ""),
            NSLocalizedString("annual_report.season_summer", comment: ""),
            NSLocalizedString("annual_report.season_autumn", comment: ""),
            NSLocalizedString("annual_report.season_winter", comment: ""),
        ]
        let seasonColors: [UIColor] = [
            AnnualReportPalette.springPink,
            AnnualReportPalette.orange,
            AnnualReportPalette.autumnGold,
            AnnualReportPalette.winterBlue,
        ]
        // 季词胶囊 13pt 小字：夏季橙走加深档，其余季色与填充同值。
        let seasonTextColors: [UIColor] = [
            AnnualReportPalette.springPink,
            AnnualReportPalette.orangeText,
            AnnualReportPalette.autumnGold,
            AnnualReportPalette.winterBlue,
        ]
        var countUps: [CountUpAnimator] = []
        var pills: [PillLabel] = []
        let grid = UIStackView()
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.axis = .vertical
        grid.spacing = AnnualReportMetrics.seasonGridGap
        for row in 0..<2 {
            let rowStack = UIStackView()
            rowStack.translatesAutoresizingMaskIntoConstraints = false
            rowStack.axis = .horizontal
            rowStack.distribution = .fillEqually
            rowStack.spacing = AnnualReportMetrics.seasonGridGap
            for index in (row * 2)..<(row * 2 + 2) {
                let color = seasonColors[index]
                let count = index < data.seasonCounts.count ? data.seasonCounts[index] : 0
                let card = UIView()
                card.translatesAutoresizingMaskIntoConstraints = false
                card.backgroundColor = AnnualReportPalette.card
                card.layer.borderWidth = 1
                card.layer.borderColor = AnnualReportPalette.cardBorder.cgColor
                card.layer.cornerRadius = AnnualReportMetrics.seasonCardRadius
                card.layer.shadowColor = BearyShadow.annualCardShadowColor
                card.layer.shadowOpacity = 0.08
                card.layer.shadowRadius = 9
                card.layer.shadowOffset = CGSize(width: 0, height: 6)
                // 顶部 3px 季节色条（左右各留 16、底圆角 3）。
                let bar = UIView()
                bar.translatesAutoresizingMaskIntoConstraints = false
                bar.backgroundColor = color
                bar.layer.cornerRadius = AnnualReportMetrics.seasonBarHeight
                bar.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
                card.addSubview(bar)
                NSLayoutConstraint.activate([
                    bar.topAnchor.constraint(equalTo: card.topAnchor),
                    bar.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.seasonBarHeight),
                    bar.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: AnnualReportMetrics.seasonBarInset),
                    bar.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -AnnualReportMetrics.seasonBarInset),
                ])
                let cardStack = UIStackView()
                cardStack.translatesAutoresizingMaskIntoConstraints = false
                cardStack.axis = .vertical
                cardStack.alignment = .leading
                cardStack.spacing = 0
                card.addSubview(cardStack)
                NSLayoutConstraint.activate([
                    cardStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 18),
                    cardStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
                    cardStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
                    cardStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
                ])
                let name = UILabel()
                name.translatesAutoresizingMaskIntoConstraints = false
                name.font = BearyDynamicType.annualReportSeasonNameFont()
                name.adjustsFontForContentSizeCategory = true
                name.textColor = AnnualReportPalette.ink
                name.text = seasonNames[index]
                cardStack.addArrangedSubview(name)
                let countRow = UIStackView()
                countRow.translatesAutoresizingMaskIntoConstraints = false
                countRow.axis = .horizontal
                countRow.alignment = .lastBaseline
                countRow.spacing = AnnualReportMetrics.seasonCountGap
                let countLabel = UILabel()
                countLabel.translatesAutoresizingMaskIntoConstraints = false
                countLabel.font = BearyDynamicType.annualReportSeasonNumFont()
                countLabel.adjustsFontForContentSizeCategory = true
                countLabel.textColor = AnnualReportPalette.ink
                countLabel.text = "0"
                countRow.addArrangedSubview(countLabel)
                let countUnit = UILabel()
                countUnit.translatesAutoresizingMaskIntoConstraints = false
                countUnit.font = BearyDynamicType.annualReportSeasonNumSmallFont()
                countUnit.adjustsFontForContentSizeCategory = true
                countUnit.textColor = AnnualReportPalette.gray
                countUnit.text = AnnualReportCountCopy.text(.entries, count: 0)
                countRow.addArrangedSubview(countUnit)
                cardStack.addArrangedSubview(countRow)
                cardStack.setCustomSpacing(6, after: name)
                let pill = PillLabel()
                pill.translatesAutoresizingMaskIntoConstraints = false
                pill.font = BearyDynamicType.annualReportSeasonWordFont()
                pill.adjustsFontForContentSizeCategory = true
                pill.textColor = seasonTextColors[index]
                pill.textAlignment = .center
                pill.layer.borderWidth = 1
                pill.layer.borderColor = color.cgColor
                pill.layer.cornerRadius = 999
                pill.isHidden = true
                cardStack.addArrangedSubview(pill)
                cardStack.setCustomSpacing(8, after: countRow)
                pills.append(pill)
                countUps.append(CountUpAnimator(label: countLabel, target: count, unitLabel: countUnit, unitKey: .entries))
                rowStack.addArrangedSubview(card)
            }
            grid.addArrangedSubview(rowStack)
        }
        seasonWordPills = pills
        column.addArrangedSubview(grid)
        column.setCustomSpacing(30, after: column.arrangedSubviews[0])
        // 备注：最多季／最少季（最少只算写过的季；最多＝最少时只写前半句）。
        let nonZero = data.seasonCounts.enumerated().filter { $0.element > 0 }
        let mostIndex = data.seasonCounts.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
        let leastIndex = nonZero.min(by: { $0.element < $1.element })?.offset
        let note: UILabel
        if let least = leastIndex, least != mostIndex {
            note = noteLabel(String(format: NSLocalizedString("annual_report.seasons_note", comment: ""), seasonNames[mostIndex], data.seasonCounts[mostIndex], seasonNames[least], data.seasonCounts[least]))
        } else {
            note = noteLabel(String(format: NSLocalizedString("annual_report.seasons_note_most_only", comment: ""), seasonNames[mostIndex], data.seasonCounts[mostIndex]))
        }
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: grid)
        // 小数据：最旺季占全年占比，不足 1% 隐藏。
        if let share = AnnualReportFillLogic.smallPercent(part: data.seasonCounts[mostIndex],
                                                           total: data.seasonCounts.reduce(0, +)) {
            addSmallNote(String(format: NSLocalizedString("annual_report.small_seasons_share", comment: ""),
                                seasonNames[mostIndex], share), to: column)
        }
        let shy = cornerEmote(on: page, key: "shy", right: 28, bottom: 44)
        return BuiltPage(view: page, emotes: [(shy, 0)], countUps: countUps, animateIn: {
            for countUp in countUps { countUp.start() }
        })
    }

    /// P15 最常出现的心情（Top 3 心情脸横排，第 1 名带橙色小星）。
    private func buildMoods() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(NSLocalizedString("annual_report.moods_kicker", comment: "")))
        let sub2 = noteLabel(NSLocalizedString("annual_report.moods_sub", comment: ""))
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(10, after: column.arrangedSubviews[0])
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.distribution = .fillEqually
        var emotes: [(BearyEmoteView, TimeInterval)] = []
        for (index, mood) in data.moodTop3.enumerated() {
            let item = UIStackView()
            item.translatesAutoresizingMaskIntoConstraints = false
            item.axis = .vertical
            item.alignment = .center
            item.spacing = 0
            if index == 0 {
                let star = StarView()
                star.fillColor = AnnualReportPalette.orange
                star.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    star.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.moodStarSize),
                    star.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.moodStarSize),
                ])
                item.addArrangedSubview(star)
                item.setCustomSpacing(AnnualReportMetrics.moodStarGap, after: star)
            } else {
                let spacer = UIView()
                spacer.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    spacer.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.moodStarSize),
                    spacer.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.moodStarSize),
                ])
                item.addArrangedSubview(spacer)
                item.setCustomSpacing(AnnualReportMetrics.moodStarGap, after: spacer)
            }
            let face = emoteView(key: mood.key, size: AnnualReportMetrics.moodFaceSize)
            item.addArrangedSubview(face)
            emotes.append((face, 0))
            let name = UILabel()
            name.translatesAutoresizingMaskIntoConstraints = false
            name.font = BearyDynamicType.annualReportMoodNameFont()
            name.adjustsFontForContentSizeCategory = true
            name.textColor = AnnualReportPalette.ink
            name.text = BearyText.moodNames[mood.key] ?? mood.key
            item.addArrangedSubview(name)
            item.setCustomSpacing(AnnualReportMetrics.moodNameTop, after: face)
            let countLabel = UILabel()
            countLabel.translatesAutoresizingMaskIntoConstraints = false
            countLabel.font = BearyDynamicType.annualReportMoodCountFont()
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.textColor = AnnualReportPalette.orangeText
            countLabel.text = String(format: NSLocalizedString("annual_report.occ_format", comment: ""), mood.count)
            item.addArrangedSubview(countLabel)
            item.setCustomSpacing(AnnualReportMetrics.moodCountTop, after: name)
            row.addArrangedSubview(item)
        }
        column.addArrangedSubview(row)
        column.setCustomSpacing(AnnualReportMetrics.moodRowTop, after: sub2)
        // 备注：倍数／多出／单心情三档。
        if let first = data.moodTop3.first {
            let firstName = BearyText.moodNames[first.key] ?? first.key
            if let second = data.moodTop3.dropFirst().first {
                let secondName = BearyText.moodNames[second.key] ?? second.key
                let note1: UILabel
                if first.count >= second.count * 2, second.count > 0 {
                    let ratio = Int((Double(first.count) / Double(second.count)).rounded())
                    note1 = noteLabel(String(format: NSLocalizedString("annual_report.moods_note1_times", comment: ""), firstName, first.count, secondName, ratio))
                } else {
                    note1 = noteLabel(String(format: AnnualReportCountCopy.text(.moodMore, count: first.count), firstName, first.count, secondName, first.count - second.count))
                }
                column.addArrangedSubview(note1)
                column.setCustomSpacing(14, after: row)
                let note2 = noteLabel(String(format: AnnualReportCountCopy.text(.moodSecond, count: second.count), secondName, second.count))
                column.addArrangedSubview(note2)
                column.setCustomSpacing(6, after: note1)
            } else {
                let note1 = noteLabel(String(format: AnnualReportCountCopy.text(.moodSingle, count: first.count), firstName, first.count))
                column.addArrangedSubview(note1)
                column.setCustomSpacing(14, after: row)
            }
        }
        return BuiltPage(view: page, emotes: emotes, countUps: [], animateIn: nil)
    }

    /// P16 每月全览（12 个月每月篇数，柱顶带篇数标签）。
    private func buildMonthly() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(sectionTitle(NSLocalizedString("annual_report.monthly_title", comment: "")))
        let sub2 = noteLabel(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.monthly_sub", comment: "") as NSString, data.total) as String)
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(10, after: column.arrangedSubviews[0])
        let (barsView, animateBars) = barChartView(values: data.monthCounts, areaHeight: AnnualReportMetrics.miniBarAreaHeight, maxBarHeight: AnnualReportMetrics.miniBarMaxHeight, barWidth: AnnualReportMetrics.miniBarWidth, showCountLabels: true, showStar: false)
        column.addArrangedSubview(barsView)
        column.setCustomSpacing(26, after: sub2)
        // 备注：最多月／最少月（最少只算写过的月；多个最少月用「、」连接＋「各 N 篇最少」）。
        let peak = data.monthCounts.max() ?? 0
        let bestMonths = peak > 0 ? data.monthCounts.enumerated().filter { $0.element == peak }.map { $0.offset + 1 } : []
        let bestMonth = bestMonths.first ?? 1
        let nonZero = data.monthCounts.enumerated().filter { $0.element > 0 }
        let leastCount = nonZero.map { $0.element }.min() ?? 0
        let leastMonths = nonZero.filter { $0.element == leastCount }.map { $0.offset + 1 }
        let note: UILabel
        if peak == 0 {
            note = noteLabel("")
            note.isHidden = true
        } else if leastCount == peak || leastMonths.isEmpty {
            // 全月同数（含全零外）或无最少月：并列全列，不单称某月最多。
            if bestMonths.count > 1 {
                let joinedBest = bestMonths.map { String(format: NSLocalizedString("annual_report.monthly_least_one", comment: ""), $0) }
                    .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
                note = noteLabel(String(format: AnnualReportCountCopy.text(.monthlyTiedOnly, count: peak), joinedBest, peak))
            } else {
                note = noteLabel(String(format: NSLocalizedString("annual_report.monthly_note_most_only", comment: ""), bestMonth, peak))
            }
        } else if bestMonths.count > 1 {
            let joinedBest = bestMonths.map { String(format: NSLocalizedString("annual_report.monthly_least_one", comment: ""), $0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            if leastMonths.count == 1 {
                note = noteLabel(String(format: NSLocalizedString("annual_report.monthly_note_tied", comment: ""), joinedBest, peak, leastMonths[0], leastCount))
            } else {
                let joinedLeast = leastMonths.map { String(format: NSLocalizedString("annual_report.monthly_least_one", comment: ""), $0) }
                    .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
                note = noteLabel(String(format: NSLocalizedString("annual_report.monthly_note_tied_multi", comment: ""), joinedBest, peak, joinedLeast, leastCount))
            }
        } else if leastMonths.count == 1 {
            note = noteLabel(String(format: NSLocalizedString("annual_report.monthly_note", comment: ""), bestMonth, peak, leastMonths[0], leastCount))
        } else {
            let joined = leastMonths.map { String(format: NSLocalizedString("annual_report.monthly_least_one", comment: ""), $0) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            note = noteLabel(String(format: NSLocalizedString("annual_report.monthly_note_multi", comment: ""), bestMonth, peak, joined, leastCount))
        }
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: barsView)
        // 加料 v3：上半年／下半年双色条＋细行（篇数·占比·月均·写作天数，
        // 写作天数与 monthCounts 同源）＋趣味句；任一半为 0 或总篇数太少整块隐藏。
        let firstHalf = data.monthCounts.prefix(6).reduce(0, +)
        let secondHalf = data.monthCounts.suffix(6).reduce(0, +)
        guard data.total >= 4, firstHalf > 0, secondHalf > 0,
              let split = AnnualReportFillLogic.splitPercents(first: firstHalf, second: secondHalf) else {
            return BuiltPage(view: page, emotes: [], countUps: [], animateIn: animateBars)
        }
        let (card, stack) = fillCard(title: NSLocalizedString("annual_report.fill_halves_title", comment: ""))
        let (dual, animateDual) = fillDualBar(leftFraction: CGFloat(firstHalf) / CGFloat(firstHalf + secondHalf), leftColor: AnnualReportPalette.orangeLight, rightColor: AnnualReportPalette.peach, staggerIndex: 0)
        stack.addArrangedSubview(dual)
        stack.setCustomSpacing(14, after: stack.arrangedSubviews[0])
        let firstHalfWrittenDays = data.monthWrittenDays.prefix(6).reduce(0, +)
        let secondHalfWrittenDays = data.monthWrittenDays.suffix(6).reduce(0, +)
        let firstText = String(format: AnnualReportCountCopy.text(.firstHalf, first: firstHalf, second: firstHalfWrittenDays),
                               firstHalf, split.first, oneDecimalString(Double(firstHalf) / 6),
                               firstHalfWrittenDays)
        let firstLine = fillLine(firstText)
        stack.addArrangedSubview(firstLine)
        stack.setCustomSpacing(8, after: dual)
        let secondText = String(format: AnnualReportCountCopy.text(.secondHalf, first: secondHalf, second: secondHalfWrittenDays),
                                secondHalf, split.second, oneDecimalString(Double(secondHalf) / 6),
                                secondHalfWrittenDays)
        let secondLine = fillLine(secondText)
        stack.addArrangedSubview(secondLine)
        stack.setCustomSpacing(4, after: firstLine)
        var labelParts = [firstText, secondText]
        var funText: String?
        if let fun = AnnualReportFillLogic.halvesFun(firstHalf: firstHalf, secondHalf: secondHalf) {
            let key: String
            switch fun {
            case .secondHalfSurge: key = "annual_report.fill_fun_halves_surge"
            case .firstHalfBusier: key = "annual_report.fill_fun_halves_first"
            case .steady: key = "annual_report.fill_fun_halves_steady"
            }
            funText = NSLocalizedString(key, comment: "")
        }
        addFillFun(funText, to: stack)
        if let funText = funText { labelParts.append(funText) }
        card.accessibilityLabel = labelParts.joined(separator: NSLocalizedString("annual_report.fill_label_separator", comment: ""))
        column.addArrangedSubview(card)
        NSLayoutConstraint.activate([card.widthAnchor.constraint(equalTo: column.widthAnchor)])
        column.setCustomSpacing(AnnualReportMetrics.fillTopGap, after: note)
        return BuiltPage(view: page, emotes: [], countUps: [], animateIn: { animateBars(); animateDual() })
    }

    /// P17 今年第一篇 & 最后一篇（两张票根卡＋虚线中间行）。
    private func buildFirstLast() -> BuiltPage {
        guard let first = data.firstEntry, let last = data.lastEntry else { return buildQuote() }
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(annualText("annual_report.first_last_kicker", pastKey: "annual_report.first_last_kicker_past")))
        let tickets = UIStackView()
        tickets.translatesAutoresizingMaskIntoConstraints = false
        tickets.axis = .vertical
        tickets.spacing = 0
        tickets.addArrangedSubview(ticketCard(entry: first.entry, date: first.date, meta: NSLocalizedString("annual_report.first_last_first_meta", comment: "")))
        let mid = UIStackView()
        mid.translatesAutoresizingMaskIntoConstraints = false
        mid.axis = .horizontal
        mid.alignment = .center
        mid.spacing = AnnualReportMetrics.ticketMidGap
        let dash1 = DashedLineView()
        dash1.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dash1.heightAnchor.constraint(equalToConstant: 2)])
        mid.addArrangedSubview(dash1)
        let midLabel = UILabel()
        midLabel.translatesAutoresizingMaskIntoConstraints = false
        midLabel.font = BearyDynamicType.annualCappedSecondaryFont()
        midLabel.adjustsFontForContentSizeCategory = true
        midLabel.textColor = AnnualReportPalette.gray
        midLabel.text = NSLocalizedString("annual_report.first_last_mid", comment: "")
        mid.addArrangedSubview(midLabel)
        let dash2 = DashedLineView()
        dash2.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([dash2.heightAnchor.constraint(equalToConstant: 2)])
        mid.addArrangedSubview(dash2)
        tickets.addArrangedSubview(mid)
        tickets.setCustomSpacing(AnnualReportMetrics.ticketMidMargin, after: tickets.arrangedSubviews[0])
        tickets.setCustomSpacing(AnnualReportMetrics.ticketMidMargin, after: mid)
        tickets.addArrangedSubview(ticketCard(entry: last.entry, date: last.date, meta: String(format: NSLocalizedString("annual_report.first_last_last_meta", comment: ""), data.total)))
        column.addArrangedSubview(tickets)
        column.setCustomSpacing(34, after: column.arrangedSubviews[0])
        // 小数据：首末篇间隔（回顾口径日差）＋期间篇数；间隔不足 1 天整条隐藏。
        let calendar = data.reviewCalendar
        if let firstDay = BearyProfilePersonalLogic.entryDayStart(first.entry, calendar: calendar),
           let lastDay = BearyProfilePersonalLogic.entryDayStart(last.entry, calendar: calendar),
           let interval = calendar.dateComponents([.day], from: firstDay, to: lastDay).day,
           interval >= 1 {
            addSmallNote(String(format: AnnualReportCountCopy.text(.firstLast, first: interval, second: data.total),
                                interval, data.total), to: column)
            column.setCustomSpacing(14, after: tickets)
        }
        let peek = cornerEmote(on: page, key: "peek", right: 28, bottom: 44)
        return BuiltPage(view: page, emotes: [(peek, 0)], countUps: [], animateIn: nil)
    }

    /// 票根卡：日期 26 衬线＋引文（标题优先，否则首句，加「」）＋「第 N 篇」12 灰。
    func ticketCard(entry: Entry, date: Date, meta: String) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = AnnualReportPalette.card
        card.layer.borderWidth = 1
        card.layer.borderColor = AnnualReportPalette.cardBorder.cgColor
        card.layer.cornerRadius = AnnualReportMetrics.ticketRadius
        card.layer.shadowColor = BearyShadow.annualCardShadowColor
        card.layer.shadowOpacity = 0.08
        card.layer.shadowRadius = 9
        card.layer.shadowOffset = CGSize(width: 0, height: 6)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -20),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
        ])
        let dateLabel = UILabel()
        dateLabel.translatesAutoresizingMaskIntoConstraints = false
        dateLabel.font = BearyDynamicType.annualReportTicketDateFont()
        dateLabel.adjustsFontForContentSizeCategory = true
        dateLabel.textColor = AnnualReportPalette.ink
        dateLabel.text = monthDayString(for: date, timeZone: entry.diaryTimeZone)
        stack.addArrangedSubview(dateLabel)
        if let headline = entryHeadline(entry) {
            let quote = UILabel()
            quote.translatesAutoresizingMaskIntoConstraints = false
            quote.numberOfLines = 0
            quote.font = BearyDynamicType.annualCappedSecondaryFont()
            quote.adjustsFontForContentSizeCategory = true
            quote.textColor = AnnualReportPalette.ink
            quote.text = String(format: NSLocalizedString("annual_report.quote_wrap_format", comment: ""), headline)
            stack.addArrangedSubview(quote)
            stack.setCustomSpacing(8, after: dateLabel)
        }
        let metaLabel = UILabel()
        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = BearyDynamicType.annualPaperCaptionFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = AnnualReportPalette.gray
        metaLabel.text = meta
        stack.addArrangedSubview(metaLabel)
        stack.setCustomSpacing(8, after: stack.arrangedSubviews[stack.arrangedSubviews.count - 2])
        return card
    }

    /// P18 写作星期（v6）：kicker 为最多那天＋「是你的写作日」；7 柱（峰值星＋篇数标签）；
    /// 备注比最少那天（多一倍还多／两倍／多 N 篇／不比较）；惊讶表情右下。
    private func buildWeekday() -> BuiltPage {
        guard let best = data.bestWeekday else { return buildQuote() }
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        let bestName = tiedWeekdayNames(data.weekdayCounts, peak: true)
        let weekdayTied = tiedIndices(data.weekdayCounts, peak: true).count > 1
        column.addArrangedSubview(kickerView(String(format: NSLocalizedString(weekdayTied ? "annual_report.weekday_kicker_tied" : "annual_report.weekday_kicker", comment: ""), bestName)))
        let sub2 = noteLabel(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.weekday_sub", comment: "") as NSString, data.total) as String)
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(14, after: column.arrangedSubviews[0])
        let labels = (0..<7).map { weekdayName($0, short: true) }
        let (barsView, animateBars) = barChartView(values: data.weekdayCounts, areaHeight: AnnualReportMetrics.miniBarAreaHeight, maxBarHeight: AnnualReportMetrics.miniBarMaxHeight, barWidth: AnnualReportMetrics.miniBarWidth, showCountLabels: true, showStar: true, labels: labels)
        column.addArrangedSubview(barsView)
        column.setCustomSpacing(26, after: sub2)
        // 备注：最多那天比最少那天（多一倍还多／两倍／多 N 篇／不比较）。
        let bestCount = data.weekdayCounts[best]
        // 最少只算写过的星期，篇数与并列名单同源（worstWeekday 含 0 篇日，不用）。
        let worstIndices = tiedIndices(data.weekdayCounts, peak: false)
        let worstCount = worstIndices.first.map { data.weekdayCounts[$0] } ?? bestCount
        let worstName = tiedWeekdayNames(data.weekdayCounts, peak: false)
        let worstTied = worstIndices.count > 1
        let parts: [(String, Bool)]
        if bestCount > worstCount, worstCount > 0, bestCount > worstCount * 2 {
            parts = [
                (String(format: NSLocalizedString("annual_report.weekday_note_prefix", comment: ""), bestName), false),
                (NSString.localizedStringWithFormat(NSLocalizedString("annual_report.weekday_note_count", comment: "") as NSString, bestCount) as String, true),
                (String(format: NSLocalizedString("annual_report.weekday_note_suffix_double", comment: ""), worstName), false),
            ]
        } else if bestCount > worstCount, worstCount > 0, bestCount == worstCount * 2 {
            parts = [
                (String(format: NSLocalizedString("annual_report.weekday_note_prefix", comment: ""), bestName), false),
                (NSString.localizedStringWithFormat(NSLocalizedString("annual_report.weekday_note_count", comment: "") as NSString, bestCount) as String, true),
                (String(format: NSLocalizedString("annual_report.weekday_note_suffix_twice", comment: ""), worstName), false),
            ]
        } else if bestCount > worstCount {
            parts = [
                (String(format: NSLocalizedString("annual_report.weekday_note_prefix", comment: ""), bestName), false),
                (NSString.localizedStringWithFormat(NSLocalizedString("annual_report.weekday_note_count", comment: "") as NSString, bestCount) as String, true),
                (String(format: NSLocalizedString("annual_report.weekday_note_suffix_more", comment: ""), worstName, bestCount - worstCount), false),
            ]
        } else {
            parts = [
                (String(format: NSLocalizedString("annual_report.weekday_note_prefix", comment: ""), bestName), false),
                (NSString.localizedStringWithFormat(NSLocalizedString("annual_report.weekday_note_count", comment: "") as NSString, bestCount) as String, true),
            ]
        }
        let weekdayNote = noteLabel(parts: parts)
        column.addArrangedSubview(weekdayNote)
        column.setCustomSpacing(14, after: barsView)
        // 加料 v3：工作日／周末双色条＋细行（篇数·占比·每 10 个该类日子篇数，
        // 分母为当年该星期几出现次数）＋最常写星期行＋趣味句；任一为 0 整块隐藏。
        let workCount = data.weekdayCounts.prefix(5).reduce(0, +)
        let weekendCount = data.weekdayCounts.suffix(2).reduce(0, +)
        var animateDual: (() -> Void)?
        if workCount > 0, weekendCount > 0,
           let split = AnnualReportFillLogic.splitPercents(first: workCount, second: weekendCount) {
            let (card, stack) = fillCard(title: NSLocalizedString("annual_report.fill_work_weekend_title", comment: ""))
            let (dual, animate) = fillDualBar(leftFraction: CGFloat(workCount) / CGFloat(workCount + weekendCount), leftColor: AnnualReportPalette.orangeLight, rightColor: AnnualReportPalette.peach, staggerIndex: 0)
            animateDual = animate
            stack.addArrangedSubview(dual)
            stack.setCustomSpacing(14, after: stack.arrangedSubviews[0])
            // 当年每个星期几出现次数：1 月 1 日星期序号（周一 = 0）＋全年天数。
            let calendar = data.reviewCalendar
            let janFirst = calendar.date(from: DateComponents(year: data.year, month: 1, day: 1))
            let janFirstIndex = janFirst.map { (calendar.component(.weekday, from: $0) + 5) % 7 } ?? 0
            let occurrences = AnnualReportFillLogic.weekdayOccurrences(firstWeekdayIndex: janFirstIndex, daysInYear: data.daysInYear)
            let workDays = occurrences.prefix(5).reduce(0, +)
            let weekendDays = occurrences.suffix(2).reduce(0, +)
            let workText = String(format: AnnualReportCountCopy.text(.weekdayWork, count: workCount),
                                  workCount, split.first,
                                  oneDecimalString(workDays > 0 ? Double(workCount) * 10 / Double(workDays) : 0))
            let workLine = fillLine(workText)
            stack.addArrangedSubview(workLine)
            stack.setCustomSpacing(8, after: dual)
            let weekendText = String(format: AnnualReportCountCopy.text(.weekdayWeekend, count: weekendCount),
                                     weekendCount, split.second,
                                     oneDecimalString(weekendDays > 0 ? Double(weekendCount) * 10 / Double(weekendDays) : 0))
            let weekendLine = fillLine(weekendText)
            stack.addArrangedSubview(weekendLine)
            stack.setCustomSpacing(4, after: workLine)
            var labelParts = [workText, weekendText]
            let previous: UIView = weekendLine
            if data.total > 0 {
                let bestText = String(format: AnnualReportCountCopy.text(weekdayTied ? .weekdayBestTied : .weekdayBest, count: bestCount),
                                      bestName, bestCount,
                                      AnnualReportFillLogic.percent(part: bestCount, total: data.total) ?? 0)
                let bestLine = fillLine(bestText)
                stack.addArrangedSubview(bestLine)
                stack.setCustomSpacing(4, after: previous)
                labelParts.append(bestText)
            }
            var funText: String?
            if !weekdayTied, !worstTied, let fun = AnnualReportFillLogic.weekdayFun(bestCount: bestCount, worstCount: worstCount) {
                let key = fun == .moreThanDouble ? "annual_report.fill_fun_weekday_double" : "annual_report.fill_fun_weekday_clearly"
                funText = String(format: NSLocalizedString(key, comment: ""), bestName, worstName)
            }
            addFillFun(funText, to: stack)
            if let funText = funText { labelParts.append(funText) }
            card.accessibilityLabel = labelParts.joined(separator: NSLocalizedString("annual_report.fill_label_separator", comment: ""))
            column.addArrangedSubview(card)
            NSLayoutConstraint.activate([card.widthAnchor.constraint(equalTo: column.widthAnchor)])
            column.setCustomSpacing(AnnualReportMetrics.fillTopGap, after: weekdayNote)
        }
        // 两颗装饰星（预览 v6：橙浅 15px 顶 130 右 40；桃 11px 顶 330 左 30）。
        let deco1 = StarView()
        deco1.fillColor = AnnualReportPalette.orangeLight
        deco1.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(deco1)
        let deco2 = StarView()
        deco2.fillColor = AnnualReportPalette.peach
        deco2.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(deco2)
        NSLayoutConstraint.activate([
            deco1.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 130),
            deco1.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -40),
            deco1.widthAnchor.constraint(equalToConstant: 15),
            deco1.heightAnchor.constraint(equalToConstant: 15),
            deco2.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 330),
            deco2.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 30),
            deco2.widthAnchor.constraint(equalToConstant: 11),
            deco2.heightAnchor.constraint(equalToConstant: 11),
        ])
        let surprised = cornerEmote(on: page, key: "surprised")
        return BuiltPage(view: page, emotes: [(surprised, 0)], countUps: [], animateIn: { animateBars(); animateDual?() })
    }

    /// P19 几个冷知识（v6）：5 条事实卡（只显示有数据的条），事实间 64×8 波浪分隔；
    /// 天气事实带分段条＋图例；无语表情右下。
    private func buildTrivia() -> BuiltPage {
        let page = makePage()
        let column = contentColumn(on: page, top: AnnualReportMetrics.storyTop)
        column.addArrangedSubview(kickerView(NSLocalizedString("annual_report.trivia_title", comment: "")))
        let sub2 = noteLabel(annualText("annual_report.trivia_sub", pastKey: "annual_report.trivia_sub_past"))
        column.addArrangedSubview(sub2)
        column.setCustomSpacing(14, after: column.arrangedSubviews[0])
        let facts = UIStackView()
        facts.translatesAutoresizingMaskIntoConstraints = false
        facts.axis = .vertical
        facts.spacing = 0
        column.addArrangedSubview(facts)
        column.setCustomSpacing(22, after: sub2)
        // 事实行（15 墨，行高 1.5；预览 v6 .fact-line；与 13 灰的 noteLabel 不同）。
        func factLine(_ text: String) -> UILabel {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.font = BearyDynamicType.annualCappedSecondaryFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = AnnualReportPalette.ink
            label.numberOfLines = 0
            let style = NSMutableParagraphStyle()
            style.lineHeightMultiple = 1.5
            label.attributedText = NSAttributedString(string: text, attributes: [.paragraphStyle: style])
            return label
        }
        var isFirstFact = true
        // 事实间波浪分隔（64×8，橙 55%；首条不加）。
        func addFactSeparator() {
            guard !isFirstFact else { return }
            let sep = SquiggleView()
            sep.translatesAutoresizingMaskIntoConstraints = false
            sep.alpha = 0.55
            // 定宽 64 直接进 fill 的 facts 会把整列钉成 64 宽竖排
            // （153 真机冷知识页）；包容器填满、分隔线靠左定宽。
            let sepWrap = UIView()
            sepWrap.translatesAutoresizingMaskIntoConstraints = false
            sepWrap.addSubview(sep)
            facts.addArrangedSubview(sepWrap)
            facts.setCustomSpacing(14, after: facts.arrangedSubviews[facts.arrangedSubviews.count - 2])
            facts.setCustomSpacing(16, after: sepWrap)
            NSLayoutConstraint.activate([
                sep.widthAnchor.constraint(equalToConstant: 64),
                sep.heightAnchor.constraint(equalToConstant: 8),
                sep.topAnchor.constraint(equalTo: sepWrap.topAnchor),
                sep.bottomAnchor.constraint(equalTo: sepWrap.bottomAnchor),
                sep.leadingAnchor.constraint(equalTo: sepWrap.leadingAnchor),
            ])
        }
        // 事实大字（34 衬线 semibold；数值橙、单位墨 18；感叹号 44）。
        func factBig(parts: [(String, Bool, CGFloat)]) -> UILabel {
            let label = UILabel()
            label.translatesAutoresizingMaskIntoConstraints = false
            label.numberOfLines = 0
            let text = NSMutableAttributedString()
            for (string, orange, size) in parts {
                text.append(NSAttributedString(string: string, attributes: [
                    .font: BearyDynamicType.annualReportFactBigFont(pointSize: size),
                    .foregroundColor: orange ? AnnualReportPalette.orangeText : AnnualReportPalette.ink,
                ]))
            }
            label.attributedText = text
            return label
        }
        // 1. 感叹号（大字「！」44 橙＋行「你今年用了 N 个感叹号」）。
        if data.exclamationCount > 0 {
            addFactSeparator()
            let fact = UIStackView()
            fact.translatesAutoresizingMaskIntoConstraints = false
            fact.axis = .vertical
            fact.spacing = AnnualReportMetrics.factStackSpacing
            fact.addArrangedSubview(factBig(parts: [("！", true, 44)]))
            fact.addArrangedSubview(factLine(isPastYear
                ? String(format: AnnualReportCountCopy.text(.exclaimPast, count: data.exclamationCount), data.year, data.exclamationCount)
                : NSString.localizedStringWithFormat(NSLocalizedString("annual_report.trivia_exclaim", comment: "") as NSString, data.exclamationCount) as String))
            facts.addArrangedSubview(fact)
            isFirstFact = false
        }
        // 2. 最多的一天（大字日期＋行「那天写了 N 篇，是今年最多产的一天」）。
        if let most = data.mostWrittenDay {
            addFactSeparator()
            let fact = UIStackView()
            fact.translatesAutoresizingMaskIntoConstraints = false
            fact.axis = .vertical
            fact.spacing = AnnualReportMetrics.factStackSpacing
            fact.addArrangedSubview(factBig(parts: [(monthDayString(for: most.date, timeZone: data.reviewCalendar.timeZone), true, 34)]))
            fact.addArrangedSubview(factLine(isPastYear
                ? String(format: AnnualReportCountCopy.text(.mostDayPast, count: most.count), most.count, data.year)
                : NSString.localizedStringWithFormat(NSLocalizedString("annual_report.trivia_most_day", comment: "") as NSString, most.count) as String))
            facts.addArrangedSubview(fact)
            isFirstFact = false
        }
        // 3. 最长的一句话（大字「N 字」＋行「最长的一句话」＋引文卡）。
        if let sentence = data.longestSentence {
            addFactSeparator()
            let fact = UIStackView()
            fact.translatesAutoresizingMaskIntoConstraints = false
            fact.axis = .vertical
            fact.spacing = AnnualReportMetrics.factStackSpacing
            fact.addArrangedSubview(factBig(parts: [
                (String(sentence.chars), true, 34),
                (" " + AnnualReportCountCopy.text(.chars, count: sentence.chars), false, 18),
            ]))
            fact.addArrangedSubview(factLine(NSLocalizedString("annual_report.trivia_sentence_line", comment: "")))
            let quoteText = sentence.text.truncated(to: 30)
            let quote = UILabel()
            quote.translatesAutoresizingMaskIntoConstraints = false
            quote.numberOfLines = 0
            quote.font = BearyDynamicType.annualReportFactQuoteFont()
            quote.adjustsFontForContentSizeCategory = true
            quote.textColor = AnnualReportPalette.factQuoteText
            quote.text = String(format: NSLocalizedString("annual_report.quote_wrap_format", comment: ""), quoteText)
            let quoteCard = UIView()
            quoteCard.translatesAutoresizingMaskIntoConstraints = false
            quoteCard.backgroundColor = AnnualReportPalette.card
            quoteCard.layer.borderColor = AnnualReportPalette.cardBorder.cgColor
            quoteCard.layer.borderWidth = 1
            quoteCard.layer.cornerRadius = BearyCorners.single
            quoteCard.addSubview(quote)
            NSLayoutConstraint.activate([
                quote.topAnchor.constraint(equalTo: quoteCard.topAnchor, constant: BearySpace.compactInset),
                quote.bottomAnchor.constraint(equalTo: quoteCard.bottomAnchor, constant: -BearySpace.compactInset),
                quote.leadingAnchor.constraint(equalTo: quoteCard.leadingAnchor, constant: BearySpace.cardInset),
                quote.trailingAnchor.constraint(equalTo: quoteCard.trailingAnchor, constant: -BearySpace.cardInset),
            ])
            fact.addArrangedSubview(quoteCard)
            fact.setCustomSpacing(9, after: fact.arrangedSubviews[1])
            facts.addArrangedSubview(fact)
            isFirstFact = false
        }
        // 4. 最常见天气（大字「晴天」＋行＋分段条＋图例）。
        if let topWeather = data.weatherDays.first {
            addFactSeparator()
            let fact = UIStackView()
            fact.translatesAutoresizingMaskIntoConstraints = false
            fact.axis = .vertical
            fact.spacing = AnnualReportMetrics.factStackSpacing
            let topName = BearyText.weatherNames[topWeather.key] ?? topWeather.key
            fact.addArrangedSubview(factBig(parts: [(String(format: NSLocalizedString("annual_report.trivia_weather_big", comment: ""), topName), true, 34)]))
            fact.addArrangedSubview(factLine(String(format: NSLocalizedString("annual_report.trivia_weather", comment: ""), topName)))
            let totalWeatherDays = data.weatherDays.reduce(0) { $0 + $1.days }
            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            bar.backgroundColor = AnnualReportPalette.track
            bar.layer.cornerRadius = AnnualReportMetrics.weatherBarHeight / 2
            bar.clipsToBounds = true
            NSLayoutConstraint.activate([bar.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.weatherBarHeight)])
            let barStack = UIStackView()
            barStack.translatesAutoresizingMaskIntoConstraints = false
            barStack.axis = .horizontal
            barStack.spacing = 0
            bar.addSubview(barStack)
            NSLayoutConstraint.activate([
                barStack.topAnchor.constraint(equalTo: bar.topAnchor),
                barStack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
                barStack.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
                barStack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            ])
            for weather in data.weatherDays {
                let seg = UIView()
                seg.translatesAutoresizingMaskIntoConstraints = false
                seg.backgroundColor = weatherColor(for: weather.key)
                barStack.addArrangedSubview(seg)
                seg.widthAnchor.constraint(equalTo: barStack.widthAnchor, multiplier: CGFloat(weather.days) / CGFloat(max(totalWeatherDays, 1))).isActive = true
            }
            fact.addArrangedSubview(bar)
            fact.setCustomSpacing(10, after: fact.arrangedSubviews[1])
            let legend = UILabel()
            legend.translatesAutoresizingMaskIntoConstraints = false
            legend.numberOfLines = 0
            let legendText = NSMutableAttributedString()
            for (index, weather) in data.weatherDays.enumerated() {
                if index > 0 { legendText.append(NSAttributedString(string: "   ")) }
                let attachment = NSTextAttachment()
                attachment.image = weatherSwatchImage(color: weatherColor(for: weather.key), bordered: weather.key == "snow")
                attachment.bounds = CGRect(x: 0, y: -1, width: 8, height: 8)
                legendText.append(NSAttributedString(attachment: attachment))
                legendText.append(NSAttributedString(string: " "))
                legendText.append(NSAttributedString(string: BearyText.weatherNames[weather.key] ?? weather.key, attributes: [
                    .font: BearyDynamicType.annualPaperCaptionFont(),
                    .foregroundColor: AnnualReportPalette.gray,
                ]))
                legendText.append(NSAttributedString(string: " "))
                legendText.append(NSAttributedString(string: String(weather.days), attributes: [
                    .font: BearyDynamicType.annualReportMonthCountFont(),
                    .foregroundColor: AnnualReportPalette.ink,
                ]))
            }
            legend.attributedText = legendText
            fact.addArrangedSubview(legend)
            fact.setCustomSpacing(8, after: bar)
            facts.addArrangedSubview(fact)
            isFirstFact = false
        }
        // 5. 最长间隔（大字「N 天」＋行「最久一次隔了 N 天，然后你又回来了」）。
        if let gap = data.longestEntryGapDays {
            addFactSeparator()
            let fact = UIStackView()
            fact.translatesAutoresizingMaskIntoConstraints = false
            fact.axis = .vertical
            fact.spacing = AnnualReportMetrics.factStackSpacing
            fact.addArrangedSubview(factBig(parts: [
                (String(gap), true, 34),
                (" " + AnnualReportCountCopy.text(.days, count: gap), false, 18),
            ]))
            fact.addArrangedSubview(factLine(NSString.localizedStringWithFormat(NSLocalizedString("annual_report.trivia_gap", comment: "") as NSString, gap) as String))
            facts.addArrangedSubview(fact)
            isFirstFact = false
        }
        let speechless = cornerEmote(on: page, key: "speechless")
        return BuiltPage(view: page, emotes: [(speechless, 0)], countUps: [], animateIn: nil)
    }

    /// P18 结尾（明信片描边框＋小熊＋节日横条＋结束语＋分享＋再次显示＋页脚）。
    private func buildFinal() -> BuiltPage {
        let page = makePage()
        let border = PostcardBorderView()
        border.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(border)
        NSLayoutConstraint.activate([
            border.topAnchor.constraint(equalTo: page.topAnchor, constant: AnnualReportMetrics.postcardInset),
            border.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: -AnnualReportMetrics.postcardInset),
        ])
        // 明信片描边随内容列收：上限比内容列宽两边各 pageSide-postcardInset。
        constrainCanvas(border, on: page,
                        side: AnnualReportMetrics.postcardInset,
                        cap: BearyDesktop.columnWidth
                            + (AnnualReportMetrics.pageSide
                                - AnnualReportMetrics.postcardInset) * 2)
        let column = contentColumn(on: page, top: AnnualReportMetrics.finalTop)
        column.alignment = .center
        let bear = UIImageView(image: BearImage.image)
        bear.translatesAutoresizingMaskIntoConstraints = false
        bear.backgroundColor = .clear
        bear.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            bear.widthAnchor.constraint(equalToConstant: 118),
            bear.heightAnchor.constraint(equalToConstant: 118 * 204 / 189),
        ])
        column.addArrangedSubview(bear)
        var emotes: [(BearyEmoteView, TimeInterval)] = []
        if !data.writtenFestivals.isEmpty {
            let cluster = UIStackView()
            cluster.translatesAutoresizingMaskIntoConstraints = false
            cluster.axis = .horizontal
            cluster.spacing = AnnualReportMetrics.festClusterGap
            for (index, festival) in data.writtenFestivals.prefix(9).enumerated() {
                let emote = emoteView(key: festival.emoteKey, size: AnnualReportMetrics.festClusterEmoteSize)
                cluster.addArrangedSubview(emote)
                emotes.append((emote, Double(min(index, 5)) * AnnualReportMetrics.clusterStagger))
            }
            column.addArrangedSubview(cluster)
            column.setCustomSpacing(AnnualReportMetrics.festClusterTop, after: bear)
        }
        let finalLine = UILabel()
        finalLine.translatesAutoresizingMaskIntoConstraints = false
        finalLine.numberOfLines = 0
        finalLine.textAlignment = .center
        let finalStyle = NSMutableParagraphStyle()
        finalStyle.lineHeightMultiple = 1.65
        finalLine.attributedText = NSAttributedString(string: NSLocalizedString("annual_report.final_line", comment: ""), attributes: [
            .font: BearyDynamicType.annualReportFinalLineFont(),
            .foregroundColor: AnnualReportPalette.ink,
            .paragraphStyle: finalStyle,
        ])
        column.addArrangedSubview(finalLine)
        NSLayoutConstraint.activate([finalLine.widthAnchor.constraint(equalTo: column.widthAnchor)])
        column.setCustomSpacing(28, after: data.writtenFestivals.isEmpty ? bear : column.arrangedSubviews[column.arrangedSubviews.count - 2])
        let shareButton = makeCapsuleButton(
            title: String(format: NSLocalizedString("annual_report.share_button", comment: ""), data.year),
            backgroundColor: AnnualReportPalette.orange,
            foregroundColor: BearyColors.onBrand,
            horizontalInset: AnnualReportMetrics.shareButtonHorizontalInset,
            shadowColor: UIColor(red: 232 / 255, green: 106 / 255, blue: 44 / 255, alpha: 1),
            shadowOpacity: 0.35,
            image: BearyIconImages.image(named: "icon_share", pointSize: 20))
        shareButton.tintColor = BearyColors.onBrand
        shareButton.addTarget(self, action: #selector(shareTapped(_:)), for: .touchUpInside)
        column.addArrangedSubview(shareButton)
        column.setCustomSpacing(44, after: finalLine)
        var ghostConfig = UIButton.Configuration.plain()
        ghostConfig.title = NSLocalizedString("annual_report.replay", comment: "")
        ghostConfig.contentInsets = NSDirectionalEdgeInsets(top: AnnualReportMetrics.ghostButtonInset, leading: AnnualReportMetrics.ghostButtonInset, bottom: AnnualReportMetrics.ghostButtonInset, trailing: AnnualReportMetrics.ghostButtonInset)
        ghostConfig.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var outgoing = incoming
            outgoing.font = BearyDynamicType.annualCappedSecondaryFont()
            outgoing.foregroundColor = AnnualReportPalette.gray
            return outgoing
        }
        let ghostButton = UIButton(configuration: ghostConfig)
        ghostButton.translatesAutoresizingMaskIntoConstraints = false
        ghostButton.addTarget(self, action: #selector(replayTapped), for: .touchUpInside)
        NSLayoutConstraint.activate([ghostButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)])
        column.addArrangedSubview(ghostButton)
        column.setCustomSpacing(12, after: shareButton)
        // 页脚（底 40）：迷你年份＋「 · 把日子留在这里」。
        let foot = UIStackView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.axis = .horizontal
        foot.alignment = .center
        foot.spacing = AnnualReportMetrics.footerYearGap
        foot.addArrangedSubview(MiniYearView(year: data.year, font: BearyDynamicType.annualPaperSecondaryFont(), textColor: AnnualReportPalette.gray))
        let footSuffix = UILabel()
        footSuffix.translatesAutoresizingMaskIntoConstraints = false
        footSuffix.font = BearyDynamicType.annualPaperSecondaryFont()
        footSuffix.adjustsFontForContentSizeCategory = true
        footSuffix.textColor = AnnualReportPalette.gray
        let footText = NSMutableAttributedString(string: NSLocalizedString("annual_report.final_foot_suffix", comment: ""))
        footText.addAttribute(.kern, value: 1, range: NSRange(location: 0, length: footText.length))
        footSuffix.attributedText = footText
        foot.addArrangedSubview(footSuffix)
        page.addSubview(foot)
        NSLayoutConstraint.activate([
            foot.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            foot.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -AnnualReportMetrics.pageBottom),
        ])
        return BuiltPage(view: page, emotes: emotes, countUps: [], animateIn: nil)
    }

    /// 月度柱状图（P6／P16／P18 共用）：labels 为空时走月份名；峰值橙、次高浅橙、其余淡条；
    /// P6 最佳月柱顶小星（顶 -24），P16 每柱顶篇数标签（12 bold 灰、峰值橙、下 6），
    /// P18 星期页两者都要（星在篇数标签之上）。

    /// 加料卡：纸白卡底＋描边＋柔影（深夜页换恒深卡底），标题走节标题同款；
    /// 整卡一个读屏元素（调用方给完整结论句），子视图不逐个读。
    func fillCard(title: String, dark: Bool = false, centered: Bool = false) -> (UIView, UIStackView) {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = dark ? AnnualReportPalette.nightCard : AnnualReportPalette.card
        card.layer.borderWidth = 1
        card.layer.borderColor = (dark ? AnnualReportPalette.nightCardBorder : AnnualReportPalette.cardBorder).cgColor
        card.layer.cornerRadius = BearyCorners.groupedCard
        card.layer.shadowColor = BearyShadow.annualCardShadowColor
        card.layer.shadowOpacity = dark ? 0 : 0.08
        card.layer.shadowRadius = 9
        card.layer.shadowOffset = CGSize(width: 0, height: 6)
        card.isAccessibilityElement = true
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = centered ? .center : .fill
        stack.spacing = 0
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: AnnualReportMetrics.fillCardPadding),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -AnnualReportMetrics.fillCardPadding),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: AnnualReportMetrics.fillCardPadding),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -AnnualReportMetrics.fillCardPadding),
        ])
        if centered {
            let titleLabel = UILabel()
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.font = BearyDynamicType.annualPaperSecondaryFont()
            titleLabel.adjustsFontForContentSizeCategory = true
            titleLabel.textColor = AnnualReportPalette.gray
            titleLabel.textAlignment = .center
            titleLabel.numberOfLines = 0
            titleLabel.text = title
            stack.addArrangedSubview(titleLabel)
            titleLabel.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        } else if dark {
            let titleLabel = UILabel()
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.font = BearyDynamicType.annualReportSectionTitleFont()
            titleLabel.adjustsFontForContentSizeCategory = true
            titleLabel.textColor = AnnualReportPalette.nightPaper
            titleLabel.numberOfLines = 0
            titleLabel.text = title
            stack.addArrangedSubview(titleLabel)
        } else {
            stack.addArrangedSubview(sectionTitle(title))
        }
        return (card, stack)
    }

    /// 加料卡内文字行（13 灰／深夜纸白 75%，行高 1.7，大字号换行不截断）。
    func fillLine(_ text: String, dark: Bool = false, centered: Bool = false) -> UILabel {
        let label = noteLabel(text, color: dark ? AnnualReportPalette.nightPaper.withAlphaComponent(0.75) : AnnualReportPalette.gray)
        label.textAlignment = centered ? .center : .natural
        return label
    }

    /// 一位小数（locale 小数点／分组，走 NumberFormatter 不走 %.1f 写死）。
    func oneDecimalString(_ value: Double) -> String {
        BearyFormatters.oneDecimalString(value) ?? String(format: "%.1f", value)
    }

    /// 趣味句行：小橙点＋深橙一句（深夜页浅橙）；橙点装饰不读屏，
    /// 整句并入卡片读屏结论（调用方拼 accessibilityLabel）。
    func fillFunLine(_ text: String, dark: Bool = false) -> UIView {
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.alignment = .top
        row.spacing = BearySpace.sm
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = AnnualReportPalette.orange
        dot.layer.cornerRadius = AnnualReportMetrics.fillFunDotSize / 2
        dot.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.fillFunDotSize),
            dot.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.fillFunDotSize),
        ])
        let dotWrap = UIView()
        dotWrap.translatesAutoresizingMaskIntoConstraints = false
        dotWrap.addSubview(dot)
        NSLayoutConstraint.activate([
            dotWrap.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.fillFunDotSize),
            dot.topAnchor.constraint(equalTo: dotWrap.topAnchor, constant: 6),
            dot.leadingAnchor.constraint(equalTo: dotWrap.leadingAnchor),
            dot.bottomAnchor.constraint(lessThanOrEqualTo: dotWrap.bottomAnchor),
        ])
        row.addArrangedSubview(dotWrap)
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualReportNoteBoldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = dark ? AnnualReportPalette.nightFun : AnnualReportPalette.orangeText
        label.numberOfLines = 0
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.5
        label.attributedText = NSAttributedString(string: text, attributes: [.paragraphStyle: style])
        row.addArrangedSubview(label)
        return row
    }

    /// 趣味句入卡（text 为 nil 时整句隐藏，块照常）；与上一行间距 12。
    func addFillFun(_ text: String?, to stack: UIStackView, dark: Bool = false) {
        guard let text = text, let previous = stack.arrangedSubviews.last else { return }
        let funRow = fillFunLine(text, dark: dark)
        stack.addArrangedSubview(funRow)
        // 趣味行钉满卡内宽（居中卡只给上限时行可被压窄竖排），
        // 大字号靠标签换行不溢出。
        NSLayoutConstraint.activate([funRow.widthAnchor.constraint(equalTo: stack.widthAnchor)])
        stack.setCustomSpacing(BearySpace.md, after: previous)
    }

    /// 小数据 note 入列（text 为 nil 时隐藏）；与上一行间距 6，同备注行语言。
    func addSmallNote(_ text: String?, to column: UIStackView) {
        guard let text = text, let previous = column.arrangedSubviews.last else { return }
        column.addArrangedSubview(noteLabel(text))
        column.setCustomSpacing(6, after: previous)
    }

    /// 横条：淡轨道＋橙填充（宽按比例），入场从左生长（柱升入同时长同曲线，
    /// 调用方给错峰序号）；减动效直接终态。返回视图与入场闭包。
    func fillBar(fraction: CGFloat, color: UIColor, staggerIndex: Int) -> (UIView, () -> Void) {
        let track = UIView()
        track.translatesAutoresizingMaskIntoConstraints = false
        track.backgroundColor = AnnualReportPalette.track
        track.layer.cornerRadius = AnnualReportMetrics.fillBarRadius
        track.clipsToBounds = true
        NSLayoutConstraint.activate([track.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.fillBarHeight)])
        let fill = UIView()
        fill.translatesAutoresizingMaskIntoConstraints = false
        fill.backgroundColor = color
        fill.layer.cornerRadius = AnnualReportMetrics.fillBarRadius
        track.addSubview(fill)
        let clamped = fraction.clampedToUnit
        let target = fill.widthAnchor.constraint(equalTo: track.widthAnchor, multiplier: clamped)
        NSLayoutConstraint.activate([
            fill.topAnchor.constraint(equalTo: track.topAnchor),
            fill.bottomAnchor.constraint(equalTo: track.bottomAnchor),
            fill.leadingAnchor.constraint(equalTo: track.leadingAnchor),
            target,
        ])
        let zero = fill.widthAnchor.constraint(equalToConstant: 0)
        if BearyMotion.animated(true), clamped > 0 {
            target.priority = UILayoutPriority(999)
            zero.isActive = true
        }
        let animate = {
            guard BearyMotion.animated(true), zero.isActive else { return }
            track.superview?.layoutIfNeeded()
            zero.isActive = false
            target.priority = .required
            UIView.animate(withDuration: AnnualReportMetrics.barRiseDuration, delay: Double(staggerIndex) * AnnualReportMetrics.barStagger, usingSpringWithDamping: AnnualReportMetrics.barRiseDamping, initialSpringVelocity: AnnualReportMetrics.barRiseVelocity, options: [.curveEaseOut], animations: {
                track.superview?.layoutIfNeeded()
            }, completion: nil)
        }
        return (track, animate)
    }

    /// 双色条：左段按比例、右段补满，两段间 2pt 卡色分隔、外轮廓胶囊；
    /// 任一段为 0 时单色整条。入场左段生长、右段跟随。
    func fillDualBar(leftFraction: CGFloat, leftColor: UIColor, rightColor: UIColor, staggerIndex: Int) -> (UIView, () -> Void) {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.clipsToBounds = true
        container.layer.cornerRadius = AnnualReportMetrics.fillDualBarHeight / 2
        NSLayoutConstraint.activate([container.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.fillDualBarHeight)])
        let clamped = leftFraction.clampedToUnit
        if clamped <= 0 || clamped >= 1 {
            container.backgroundColor = clamped >= 1 ? leftColor : rightColor
            return (container, {})
        }
        let left = UIView()
        left.translatesAutoresizingMaskIntoConstraints = false
        left.backgroundColor = leftColor
        let right = UIView()
        right.translatesAutoresizingMaskIntoConstraints = false
        right.backgroundColor = rightColor
        container.addSubview(left)
        container.addSubview(right)
        let target = left.widthAnchor.constraint(equalTo: container.widthAnchor, multiplier: clamped, constant: -AnnualReportMetrics.fillDualGap / 2)
        NSLayoutConstraint.activate([
            left.topAnchor.constraint(equalTo: container.topAnchor),
            left.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            left.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            target,
            right.topAnchor.constraint(equalTo: container.topAnchor),
            right.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            right.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: AnnualReportMetrics.fillDualGap),
            right.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        let zero = left.widthAnchor.constraint(equalToConstant: 0)
        if BearyMotion.animated(true) {
            target.priority = UILayoutPriority(999)
            zero.isActive = true
        }
        let animate = {
            guard BearyMotion.animated(true), zero.isActive else { return }
            container.superview?.layoutIfNeeded()
            zero.isActive = false
            target.priority = .required
            UIView.animate(withDuration: AnnualReportMetrics.barRiseDuration, delay: Double(staggerIndex) * AnnualReportMetrics.barStagger, usingSpringWithDamping: AnnualReportMetrics.barRiseDamping, initialSpringVelocity: AnnualReportMetrics.barRiseVelocity, options: [.curveEaseOut], animations: {
                container.superview?.layoutIfNeeded()
            }, completion: nil)
        }
        return (container, animate)
    }

    func barChartView(values: [Int], areaHeight: CGFloat, maxBarHeight: CGFloat, barWidth: CGFloat, showCountLabels: Bool, showStar: Bool, labels: [String]? = nil) -> (UIView, () -> Void) {
        let peak = values.max() ?? 0
        let distinctSorted = Array(Set(values)).sorted(by: >)
        let second = distinctSorted.count > 1 ? distinctSorted[1] : nil
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        // 审查批2-33：柱图整体一个读屏元素报结论句（峰值项＋篇数），柱与月名不逐个读。
        container.isAccessibilityElement = true
        let peakIndices = peak > 0 ? values.enumerated().filter { $0.element == peak }.map { $0.offset } : []
        if peakIndices.isEmpty {
            container.accessibilityLabel = NSLocalizedString("annual_report.chart_empty_label", comment: "")
        } else {
            let peakLabel = peakIndices.map { labels?[$0] ?? monthShortName($0 + 1) }
                .joined(separator: NSLocalizedString("annual_report.tied_separator", comment: ""))
            container.accessibilityLabel = String(format: AnnualReportCountCopy.text(peakIndices.count > 1 ? .barChartTied : .barChart, count: peak), peakLabel, peak)
        }
        NSLayoutConstraint.activate([container.heightAnchor.constraint(equalToConstant: areaHeight)])
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .bottom
        stack.distribution = .fillEqually
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        // 柱列总高（星＋篇数＋柱＋月名）不得超图区高：先预留标签区再压柱高上限。
        let labelReserve: CGFloat = (showStar ? AnnualReportMetrics.barStarSize + 8 : 0)
            + (showCountLabels ? 21 : 0) + 27
        let effectiveMaxBarHeight = max(min(maxBarHeight, areaHeight - labelReserve), AnnualReportMetrics.barMinHeight)
        var barTargets: [BarView] = []
        for (index, count) in values.enumerated() {
            let month = index + 1
            let col = UIStackView()
            col.translatesAutoresizingMaskIntoConstraints = false
            col.axis = .vertical
            col.alignment = .center
            col.spacing = 0
            if showStar, count == peak, peak > 0 {
                let star = StarView()
                star.fillColor = AnnualReportPalette.orange
                star.translatesAutoresizingMaskIntoConstraints = false
                NSLayoutConstraint.activate([
                    star.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.barStarSize),
                    star.heightAnchor.constraint(equalToConstant: AnnualReportMetrics.barStarSize),
                ])
                col.addArrangedSubview(star)
                col.setCustomSpacing(8, after: star)
            }
            if showCountLabels {
                let countLabel = UILabel()
                countLabel.translatesAutoresizingMaskIntoConstraints = false
                countLabel.font = BearyDynamicType.annualReportMonthCountFont()
                countLabel.adjustsFontForContentSizeCategory = true
                countLabel.textColor = (count == peak && peak > 0) ? AnnualReportPalette.orangeText : AnnualReportPalette.gray
                countLabel.text = String(count)
                col.addArrangedSubview(countLabel)
                col.setCustomSpacing(6, after: countLabel)
            }
            let color: UIColor
            if count == peak, peak > 0 {
                color = AnnualReportPalette.orange
            } else if let second = second, count == second, count > 0 {
                color = AnnualReportPalette.orangeLight
            } else {
                color = AnnualReportPalette.paleBar
            }
            let bar = BarView(color: color, topRadius: 7, bottomRadius: 3)
            bar.translatesAutoresizingMaskIntoConstraints = false
            let target = max(CGFloat(count) * effectiveMaxBarHeight / CGFloat(max(peak, 1)), AnnualReportMetrics.barMinHeight)
            // 整柱升入：裁剪容器定高，柱子整根从基线下抬上来，高度不变。
            let clip = UIView()
            clip.translatesAutoresizingMaskIntoConstraints = false
            clip.clipsToBounds = true
            clip.addSubview(bar)
            NSLayoutConstraint.activate([
                clip.widthAnchor.constraint(equalToConstant: barWidth),
                clip.heightAnchor.constraint(equalToConstant: target),
                bar.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                bar.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
                bar.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
                bar.heightAnchor.constraint(equalToConstant: target),
            ])
            if BearyMotion.animated(true) {
                bar.transform = CGAffineTransform(translationX: 0, y: target)
            }
            col.addArrangedSubview(clip)
            barTargets.append(bar)
            let monthLabel = UILabel()
            monthLabel.translatesAutoresizingMaskIntoConstraints = false
            monthLabel.font = BearyDynamicType.annualReportMonthFont()
            monthLabel.adjustsFontForContentSizeCategory = true
            monthLabel.textColor = AnnualReportPalette.gray
            monthLabel.text = labels?[index] ?? monthShortName(month)
            col.addArrangedSubview(monthLabel)
            col.setCustomSpacing(6, after: bar)
            stack.addArrangedSubview(col)
        }
        let animate = {
            for (index, bar) in barTargets.enumerated() {
                guard BearyMotion.animated(true) else { continue }
                UIView.animate(withDuration: AnnualReportMetrics.barRiseDuration, delay: Double(index) * AnnualReportMetrics.barStagger, usingSpringWithDamping: AnnualReportMetrics.barRiseDamping, initialSpringVelocity: AnnualReportMetrics.barRiseVelocity, options: [.curveEaseOut], animations: {
                    bar.transform = .identity
                }, completion: nil)
            }
        }
        return (container, animate)
    }
}

// MARK: - 报告小视图（柱形／刻度条／chips 流式布局／虚线边框／轨道／渐变填充／胶囊字）

/// 审查批2-33：进度段 adjustable 页码元素（VO 上下滑翻页）。
private final class AnnualReportPageControlView: UIStackView {
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?
    override func accessibilityIncrement() { onIncrement?() }
    override func accessibilityDecrement() { onDecrement?() }
}

/// 柱形（上圆角 7、下圆角 3；小时条上 4 下 2）：CAShapeLayer 路径随 bounds 走。
private final class BarView: UIView {
    private let shapeLayer = CAShapeLayer()
    private let fillColor: UIColor
    private let topRadius: CGFloat
    private let bottomRadius: CGFloat

    init(color: UIColor, topRadius: CGFloat, bottomRadius: CGFloat) {
        self.fillColor = color
        self.topRadius = topRadius
        self.bottomRadius = bottomRadius
        super.init(frame: .zero)
        shapeLayer.fillColor = color.cgColor
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        shapeLayer.fillColor = fillColor.resolvedColor(with: traitCollection).cgColor
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = unevenRoundedRectPath(
            in: bounds,
            topLeft: CGSize(width: topRadius, height: topRadius),
            topRight: CGSize(width: topRadius, height: topRadius),
            bottomRight: CGSize(width: bottomRadius, height: bottomRadius),
            bottomLeft: CGSize(width: bottomRadius, height: bottomRadius)
        )
    }
}

/// 刻度条（书页装饰）：条数随宽自适应、封顶 60；高 12–34 确定性伪随机；
/// 底色浅橙，每 3 条主橙、每 5 条蜜桃。
private final class TicksView: UIView {
    private var builtWidth: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 宽变化（旋转/分屏/宽屏上限）按新宽重排，不锁首次布局的根数。
        guard bounds.width > 0, abs(bounds.width - builtWidth) > AnnualReportMetrics.tickWidth + AnnualReportMetrics.tickGap else { return }
        builtWidth = bounds.width
        for subview in subviews { subview.removeFromSuperview() }
        let count = min(Int((bounds.width + AnnualReportMetrics.tickGap) / (AnnualReportMetrics.tickWidth + AnnualReportMetrics.tickGap)), 60)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .bottom
        stack.spacing = AnnualReportMetrics.tickGap
        addSubview(stack)
        // 只钉左不钉右：bar 定宽总和若两边钉满 ticks，会反钉整列宽
        // （宽屏 60 根封顶时列被钉成 461 而非 600）。
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        ])
        for index in 0..<count {
            let height = 12 + CGFloat((index * 37) % 23)
            let bar = UIView()
            bar.translatesAutoresizingMaskIntoConstraints = false
            if (index + 1) % 5 == 0 {
                bar.backgroundColor = AnnualReportPalette.peach
            } else if (index + 1) % 3 == 0 {
                bar.backgroundColor = AnnualReportPalette.orange
            } else {
                bar.backgroundColor = AnnualReportPalette.orangeLight
            }
            bar.layer.cornerRadius = 2
            NSLayoutConstraint.activate([
                bar.widthAnchor.constraint(equalToConstant: AnnualReportMetrics.tickWidth),
                bar.heightAnchor.constraint(equalToConstant: height),
            ])
            stack.addArrangedSubview(bar)
        }
    }
}

/// 单个城市 chip（白底胶囊、描边、投影、17 bold）。
private final class ChipView: UIView {
    init(text: String) {
        super.init(frame: .zero)
        backgroundColor = AnnualReportPalette.card
        layer.borderWidth = 1
        layer.borderColor = AnnualReportPalette.cardBorder.cgColor
        layer.cornerRadius = 999
        layer.shadowColor = BearyShadow.annualCardShadowColor
        layer.shadowOpacity = 0.10
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 3)
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.annualReportChipFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = AnnualReportPalette.ink
        label.text = text
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
        ])
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        layer.borderColor = AnnualReportPalette.cardBorder.resolvedColor(with: traitCollection).cgColor
    }
}

/// chips 流式布局（多行换行，行间距与列间距均为 10）。
private final class ChipFlowView: UIView {
    private var chips: [ChipView] = []
    private var computedHeight: CGFloat = 0

    func addChip(_ text: String) {
        let chip = ChipView(text: text)
        chip.translatesAutoresizingMaskIntoConstraints = false
        addSubview(chip)
        chips.append(chip)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: computedHeight)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for chip in chips {
            let size = chip.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            if x > 0, x + size.width > bounds.width {
                x = 0
                y += rowHeight + AnnualReportMetrics.chipGap
                rowHeight = 0
            }
            chip.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
            x += size.width + AnnualReportMetrics.chipGap
            rowHeight = max(rowHeight, size.height)
        }
        let total = chips.isEmpty ? 0 : y + rowHeight
        if abs(total - computedHeight) > 0.5 {
            computedHeight = total
            invalidateIntrinsicContentSize()
        }
    }
}

/// 虚线圆角边框（无图照片格用）：CAShapeLayer 虚线描边，随 bounds 走。
private final class DashedBorderView: UIView {
    var strokeColor: UIColor = AnnualReportPalette.emptyBorder
    var lineWidth: CGFloat = 1.5
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.lineDashPattern = [4, 3]
        layer.addSublayer(shapeLayer)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) else { return }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.strokeColor = strokeColor.resolvedColor(with: traitCollection).cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.path = UIBezierPath(
            roundedRect: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2),
            cornerRadius: AnnualReportMetrics.photoRadius
        ).cgPath
    }
}

/// 月亮虚线轨道（150×76 椭圆、1.5px 虚线、倾斜 -16°）。
private final class OrbitView: UIView {
    private let shapeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        shapeLayer.fillColor = UIColor.clear.cgColor
        shapeLayer.strokeColor = UIColor(red: 242 / 255, green: 166 / 255, blue: 94 / 255, alpha: 0.55).cgColor
        shapeLayer.lineWidth = 1.5
        shapeLayer.lineDashPattern = [5, 4]
        layer.addSublayer(shapeLayer)
        transform = CGAffineTransform(rotationAngle: -16 * CGFloat.pi / 180)
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        shapeLayer.frame = bounds
        shapeLayer.path = UIBezierPath(ovalIn: bounds).cgPath
    }
}

/// 纸面渐隐：透明 → 纸色，盖在锁定影下段，影融进纸面。
/// 动态色在 trait 变化时重解析，深浅切换不留旧色带。
private final class AnnualPaperFadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        applyColors()
    }
    required init?(coder: NSCoder) { return nil }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }
    private func applyColors() {
        guard let gradient = layer as? CAGradientLayer else { return }
        let paper = AnnualReportPalette.paper.resolvedColor(with: traitCollection)
        gradient.colors = [paper.withAlphaComponent(0).cgColor, paper.cgColor]
        gradient.startPoint = CGPoint(x: 0.5, y: 0)
        gradient.endPoint = CGPoint(x: 0.5, y: 1)
    }
}

/// 渐变填充（标签轨道用）：CAGradientLayer 作图层，渐变自动跟随视图尺寸。
private final class GradientFillView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        if let layer = self.layer as? CAGradientLayer {
            layer.colors = [AnnualReportPalette.orangeLight.cgColor, AnnualReportPalette.orange.cgColor]
            layer.startPoint = CGPoint(x: 0, y: 0.5)
            layer.endPoint = CGPoint(x: 1, y: 0.5)
            layer.masksToBounds = true
        }
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) { return nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection),
              let layer = self.layer as? CAGradientLayer else { return }
        layer.colors = [AnnualReportPalette.orangeLight.resolvedColor(with: traitCollection).cgColor,
                        AnnualReportPalette.orange.resolvedColor(with: traitCollection).cgColor]
    }
}

/// 胶囊字（当季词用）：UILabel 自带内边距（左右 11、上下 3），边框与圆角由调用方配。
private final class PillLabel: UILabel {
    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + 22, height: size.height + 6)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.insetBy(dx: 11, dy: 3))
    }
}
