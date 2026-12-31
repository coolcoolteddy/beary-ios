import UIKit

// MARK: - 调色板（v12 暖纸面；不进 BearyColors——这套只属于年报这一页）

enum AnnualReportPalette {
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

enum AnnualReportMetrics {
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
