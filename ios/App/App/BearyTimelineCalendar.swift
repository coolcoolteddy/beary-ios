import UIKit

/// Preserve label sizing, accessibility, color and festival suppression.
@MainActor final class TimelineInkNumber: UILabel {
    weak var flight: WeekInkFlight? { didSet { setNeedsDisplay() } }
    func fittedInkHeight(in rect: CGRect) -> CGFloat? {
        guard !traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
              let text, text.contains(where: { $0.isASCII && $0.isNumber }),
              text.allSatisfy({ $0 == "." || ($0.isASCII && $0.isNumber) }),
              rect.width > 0, rect.height > 0 else { return nil }
        let height = min(font.pointSize + 1, rect.height - 2,
                         (rect.width - 1) * 42 / BearyReviewInk.digitWidth(text))
        return height >= 12 ? height : nil
    }
    override func drawText(in rect: CGRect) {
        if flight != nil { return }
        guard let text, let height = fittedInkHeight(in: rect),
              let context = UIGraphicsGetCurrentContext(), let color = textColor else {
            super.drawText(in: rect)
            return
        }
        BearyReviewInk.digits(text, center: CGPoint(x: rect.midX, y: rect.midY),
                              height: height, angle: 0, color: color, in: context)
    }
}

// O-2 拆分：时间线日历模型与日历卡（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

// MARK: - 日历接口模型（BearyAPI.request + convertFromSnakeCase 解码）

struct BearyCalendarDayCount: Codable {
    var pub: Int?
    var priv: Int?
}

struct BearyCalendarMonthResponse: Codable {
    var month: String?
    var days: [String: BearyCalendarDayCount]?
    var monthTotal: Int?
}

extension BearyAPI {
    /// GET /beary/api/calendar?month=YYYY-MM。month 传空即服务端默认当月（北京月）。
    func fetchCalendar(month: String, completion: @escaping (Result<BearyCalendarMonthResponse, APIError>) -> Void) {
        var query: [String: String] = [:]
        if !month.isEmpty { query["month"] = month }
        request("/beary/api/calendar", query: query, completion: completion)
    }

    /// 当日列表：scope=timeline + date=YYYY-MM-DD（北京日）。复用 EntryList 解码
    /// （entries / trash_count / tl_counts 同列表口径；当日模式下调用方只用 entries）。
    /// vis 与 date 可叠加（时间线筛子口径）；vis 为 nil 时不发参数（= 缺省全部）。
    func fetchTimelineDay(date: String, vis: String? = nil, completion: @escaping (Result<EntryList, APIError>) -> Void) {
        var query: [String: String] = ["scope": "timeline", "date": date, "limit": "200"]
        if let v = vis, !v.isEmpty { query["vis"] = v }
        // 服务端无 face_locked 列：回包叠本地锁态（见 BearyDiaryLock）。
        request("/beary/api/entries", query: query) { (result: Result<EntryList, APIError>) in
            completion(result.map { BearyDiaryLock.overlayLocalLockState($0) })
        }
    }

    /// 秒开·首屏再瘦：时间线首屏专用取数（scope=timeline + limit=12 + slim=1）。
    /// 不走 BearyAPI.fetchEntries（其 limit 封顶 50 且无 slim 参数；本文件既有
    /// 日历/当日方法同款 extension 写法，走既有 BearyAPI.request 通用请求）。
    /// slim=1 在后端 patch 上线前被服务端忽略（回包不变，首屏照常 12 条），
    /// 上线后只裁卡片不渲染的字段，卡片渲染字段与计数一律保留（见文件头注释）。
    /// vis 为 nil 时不发参数（= 缺省全部，默认请求与旧请求一字不差）。
    func fetchTimelineFirstPage(vis: String? = nil, completion: @escaping (Result<EntryList, APIError>) -> Void) {
        var query: [String: String] = ["scope": "timeline", "limit": "12", "slim": "1"]
        if let v = vis, !v.isEmpty { query["vis"] = v }
        // 服务端无 face_locked 列：回包叠本地锁态（见 BearyDiaryLock）。
        request("/beary/api/entries", query: query) { (result: Result<EntryList, APIError>) in
            completion(result.map { BearyDiaryLock.overlayLocalLockState($0) })
        }
    }
}

// MARK: - 日历几何标记（网页 calMarksHtml 口径，原样移植）

enum BearyCalendarMarkColor {
    case published
    case unpublished

    var uiColor: UIColor {
        switch self {
        // 6–8pt 小标记走 deepOrangeText（规范 §7 小前景；深色同为品牌橙，
        // 浅色加深过非文字 3:1），几何形态与单色口径不变。
        case .published: return BearyColors.deepOrangeText
        case .unpublished: return BearyColors.blue
        }
    }
}

enum BearyCalendarMarkKind {
    case dot
    case triangle
    case square
    case pentagon
}

struct BearyCalendarMark {
    var kind: BearyCalendarMarkKind
    var color: BearyCalendarMarkColor
    var size: CGFloat
}

enum BearyCalendarMarks {
    /// 几何形状编码（2026-10-26 定版，2026-12-20 Li 批准用回）：
    /// 1 点、2 两点、3 三角形、4 正方形、5 五边形，多了拆开拼
    /// （6=五边形+点、8=五边形+三角形、10=两个五边形）。
    /// 纯本地单色橙，不分公开/私密。格宽约 41pt，形状 8pt+间距 2，
    /// 最多放 4 个五边形=20 篇，超 20 按 20 显示（写多少不限，
    /// 准确篇数看当日面板标题）。
    static func marks(published: Int, unpublished: Int) -> [BearyCalendarMark] {
        var remaining = min(max(published, 0) + max(unpublished, 0), 20)
        var out: [BearyCalendarMark] = []
        while remaining > 0 {
            switch remaining {
            case 5...:
                out.append(BearyCalendarMark(kind: .pentagon, color: .published, size: 8)); remaining -= 5
            case 4:
                out.append(BearyCalendarMark(kind: .square, color: .published, size: 8)); remaining -= 4
            case 3:
                out.append(BearyCalendarMark(kind: .triangle, color: .published, size: 8)); remaining -= 3
            default:
                out.append(BearyCalendarMark(kind: .dot, color: .published, size: 6)); remaining -= 1
            }
        }
        return out
    }
}

/// 一行几何标记：横向 gap 2、高 13（网页 .cal-dots 口径），用 UIBezierPath 实心绘制。
final class BearyCalendarMarkView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        // 黑圈根因之一：本视图从未设过背景。UIView 默认不透明，nil 背景
        // 在不透明图层上会画成黑块（沙漏 BearyHourglassView 同款教训，已在
        // 其 init 里用 .clear + isOpaque=false 修过）；此处照抄该 fix：
        // 显式透明底 + 非不透明，标记行只剩几何图形本身。
        backgroundColor = .clear
        isOpaque = false
        // P1-9：窄屏双状态高篇数日标记总宽可能超过格宽，超宽部分必须
        // 裁在本格内、不侵入相邻格；居中绘制见 draw（未超宽时与旧左对齐
        // 等价，因格内 markView 本就居中且宽 = 总宽）。
        clipsToBounds = true
    }

    required init?(coder: NSCoder) {
        return nil
    }

    var marks: [BearyCalendarMark] = [] {
        didSet { invalidateIntrinsicContentSize(); setNeedsDisplay() }
    }

    override var intrinsicContentSize: CGSize {
        var width: CGFloat = 0
        for (index, mark) in marks.enumerated() {
            if index > 0 { width += 2 }
            width += mark.size
        }
        return CGSize(width: width, height: 13)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        super.draw(rect)
        // P1-9：居中绘制——总宽 <= 框宽时起点与旧左对齐等价（框宽即总宽
        // 或框居中）；总宽 > 框宽（日历格宽上限裁剪）时左右对称裁剪，
        // 不偏向一侧侵入相邻格。几何/颜色/尺寸/间距口径一律不动。
        var totalWidth: CGFloat = 0
        for (index, mark) in marks.enumerated() {
            if index > 0 { totalWidth += 2 }
            totalWidth += mark.size
        }
        var cursor: CGFloat = (rect.width - totalWidth) / 2
        for mark in marks {
            let top = (13 - mark.size) / 2
            let box = CGRect(x: cursor, y: top, width: mark.size, height: mark.size)
            let path: UIBezierPath
            switch mark.kind {
            case .dot:
                path = UIBezierPath(ovalIn: box)
            case .triangle:
                let size = mark.size
                path = UIBezierPath()
                path.move(to: CGPoint(x: box.minX + size / 2, y: box.minY + 0.8))
                path.addLine(to: CGPoint(x: box.minX + size - 0.7, y: box.minY + size - 0.8))
                path.addLine(to: CGPoint(x: box.minX + 0.7, y: box.minY + size - 0.8))
                path.close()
            case .square:
                path = UIBezierPath(rect: CGRect(x: box.minX + 0.5, y: box.minY + 0.5, width: mark.size - 1, height: mark.size - 1))
            case .pentagon:
                let center = CGPoint(x: box.midX, y: box.midY)
                let radius = mark.size / 2 - 0.4
                path = UIBezierPath()
                for index in 0..<5 {
                    let angle = -Double.pi / 2 + Double(index) * (2 * Double.pi / 5)
                    let point = CGPoint(x: center.x + radius * CGFloat(cos(angle)), y: center.y + radius * CGFloat(sin(angle)))
                    if index == 0 {
                        path.move(to: point)
                    } else {
                        path.addLine(to: point)
                    }
                }
                path.close()
            }
            mark.color.uiColor.resolvedColor(with: traitCollection).setFill()
            path.fill()
            cursor += mark.size + 2
        }
    }
}

// MARK: - 日历格子模型

struct BearyCalendarDay: Equatable {
    var year: Int
    var month: Int
    var day: Int
    var isOffMonth: Bool
    var isFuture: Bool
    var isToday: Bool
    var isSelected: Bool
    var published: Int
    var unpublished: Int
    var dataLoaded: Bool
    var dataFailed: Bool
    var mutedMark = false

    func filtered(counts: [String: Int]?, selected: String?) -> Self {
        var result = self
        result.published = counts?[key] ?? 0
        result.unpublished = 0
        result.dataLoaded = counts != nil
        result.dataFailed = false
        result.mutedMark = counts != nil && result.published == 0 && isEnabled
        result.isSelected = result.isEnabled && selected == key
        return result
    }

    var key: String {
        return BearyBeijingDay.dayKey(year: year, month: month, day: day)
    }

    /// 网页口径（calCellBtn）：缓存缺省即 {pub:0,priv:0}，空日禁用；未来日禁用；
    /// 跨月占位格禁用。未加载月份的格子因此也是禁用态，待月份补拉到达、
    /// renderCalendar 重渲后才启用（与网页 calPatchDots 到达后启用一致）。
    var isEnabled: Bool {
        if isOffMonth || isFuture { return false }
        return published + unpublished > 0
    }
}

// MARK: - 节日正日标记（Li 2026-12-22 改定：只留动态节日表情居中 24pt、去右下小日期，只标正日）

/// 时间线月历／周条节日判定：口径与年报 festivalDefs 同源（16 节日），
/// 但只取正日一天、不取窗口（春节初一、国庆 10/1、圣诞 12/25 等）；
/// 儿童节／亡灵节与圣诞装扮期不进月历，节日飘落口径不混入。
/// 弱项三节（情人节／端午／重阳）现有表情小尺寸不可辨，暂缺视觉标记
/// （等红心／粽子／菊花换图），emoteKey 为 nil；读屏仍报节日名。
enum BearyCalendarFestivalBadge {
    struct Badge {
        /// 同日多节日全报（读屏按优先级拼名），视觉只贴最优先的一款。
        var nameKeys: [String]
        var emoteKey: String?
    }

    private struct Candidate {
        var priority: Int
        var nameKey: String
        var emoteKey: String?
    }

    // Calendar 构造一次复用（configure 在主线程逐格调用）；结果按年月日缓存，
    // 复用按钮反复配同一日期只查表，不重复农历换算。
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()
    private static let chineseCalendar: Calendar = {
        var calendar = Calendar(identifier: .chinese)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600) ?? .current
        return calendar
    }()
    private static let beijingCalendar: Calendar = BearyBeijingDay.calendar
    private static var cache: [Int: Badge] = [:]
    private static var missCache: Set<Int> = []

    static func badge(year: Int, month: Int, day: Int) -> Badge? {
        // 缓存有界（08 N4）：逐月翻历只增不淘汰会无界增长，
        // 超限整表清掉重算（单条计算便宜）。
        if cache.count + missCache.count > 4000 {
            cache.removeAll()
            missCache.removeAll()
        }
        let cacheKey = year * 10000 + month * 100 + day
        if let cached = cache[cacheKey] { return cached }
        if missCache.contains(cacheKey) { return nil }
        let result = computeBadge(year: year, month: month, day: day)
        if let result {
            cache[cacheKey] = result
        } else {
            missCache.insert(cacheKey)
        }
        return result
    }

    /// 同日多节日优先级显式定表：农历强节日（春节／元宵／七夕／中秋）＞
    /// 公历固定强节日 ＞ 复活节／指定星期节日 ＞ 新增节日代表图（不压制
    /// 原有强标记，如 2010-02-14 情人节撞春节、2020-10-01
    /// 国庆撞中秋）；读屏报全同日节日名，视觉贴最优先一款。
    private static func computeBadge(year: Int, month: Int, day: Int) -> Badge? {
        var candidates: [Candidate] = []
        // 公历固定日。
        switch (month, day) {
        case (1, 1):
            candidates.append(Candidate(priority: 1, nameKey: "emote_picker.festival.newyear", emoteKey: "clockstrikesmidnight"))
        case (4, 1):
            candidates.append(Candidate(priority: 1, nameKey: "annual_report.festival.aprilfools", emoteKey: "bearjackinbox"))
        case (10, 1):
            candidates.append(Candidate(priority: 1, nameKey: "annual_report.festival.guoqing", emoteKey: "newyearfirework"))
        case (10, 31):
            candidates.append(Candidate(priority: 1, nameKey: "emote_picker.festival.halloween", emoteKey: "pumpkin"))
        case (12, 25):
            candidates.append(Candidate(priority: 1, nameKey: "emote_picker.festival.christmas", emoteKey: "christmastree"))
        default:
            break
        }
        // 指定周日／周四（母亲节 5 月第 2 个周日、父亲节 6 月第 3 个周日、
        // 感恩节 11 月第 4 个周四）：星期由年月日唯一决定，走 UTC 公历算；
        // 只在可能月份算，其余月份不碰日历。
        if month == 5 || month == 6 || month == 11,
           let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: day)) {
            let weekday = utcCalendar.component(.weekday, from: date)
            if month == 5, weekday == 1, (8...14).contains(day) {
                candidates.append(Candidate(priority: 2, nameKey: "annual_report.festival.mothersday", emoteKey: "marigoldbloom"))
            }
            if month == 6, weekday == 1, (15...21).contains(day) {
                candidates.append(Candidate(priority: 2, nameKey: "annual_report.festival.fathersday", emoteKey: "teapour"))
            }
            if month == 11, weekday == 5, (22...28).contains(day) {
                candidates.append(Candidate(priority: 2, nameKey: "annual_report.festival.thanksgiving", emoteKey: "persimmononbranch"))
            }
        }
        // 复活节（Computus，与年报 easterDayNumber 同算法；只在 3／4 月算）。
        if month == 3 || month == 4 {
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
            if month == (h + l - 7 * m + 114) / 31, day == ((h + l - 7 * m + 114) % 31) + 1 {
                candidates.append(Candidate(priority: 2, nameKey: "emote_picker.festival.easter", emoteKey: "paintedeasteregg"))
            }
        }
        // 农历正日：目标公历日按北京时间换农历月日（闰月不算，与年报同口径）；
        // 4 月与 12 月不可能落农历节日正日，跳过换算。
        if let date = beijingCalendar.date(from: DateComponents(year: year, month: month, day: day)) {
            let lunar = month != 4 && month != 12
                ? chineseCalendar.dateComponents([.month, .day, .isLeapMonth], from: date) : nil
            if let comps = lunar {
                switch BearyBeijingDay.lunarNewYearHoliday(on: date, timeZone: beijingCalendar.timeZone, lunarComponents: comps) {
                case .eve:
                    candidates.append(Candidate(priority: 0, nameKey: "emote_picker.festival.eve", emoteKey: "evecouplet"))
                case .firstDay:
                    candidates.append(Candidate(priority: 0, nameKey: "emote_picker.festival.spring", emoteKey: "lantern"))
                case nil: break
                }
                if comps.isLeapMonth != true, let lunarMonth = comps.month, let lunarDay = comps.day {
                    switch (lunarMonth, lunarDay) {
                    case (1, 15):
                        candidates.append(Candidate(priority: 0, nameKey: "emote_picker.festival.lantern", emoteKey: "rabbitpaperlantern"))
                    case (7, 7):
                        candidates.append(Candidate(priority: 0, nameKey: "emote_picker.festival.qixi", emoteKey: "milkywaytwoshores"))
                    case (8, 15):
                        candidates.append(Candidate(priority: 0, nameKey: "emote_picker.festival.midautumn", emoteKey: "splitmooncake"))
                    default:
                        break
                    }
                }
            }
            for festival in BearyBeijingDay.additionalFestivalHolidays(on: date, timeZone: beijingCalendar.timeZone,
                                                                       lunarComponents: lunar) {
                switch festival {
                case .valentine:
                    candidates.append(Candidate(priority: 3, nameKey: "annual_report.festival.valentine", emoteKey: "valentineheartarrow"))
                case .duanwu:
                    candidates.append(Candidate(priority: 3, nameKey: "annual_report.festival.duanwu", emoteKey: "duanwudragonboat"))
                case .chongyang:
                    candidates.append(Candidate(priority: 3, nameKey: "annual_report.festival.chongyang", emoteKey: "chongyangmountainview"))
                case .qingming:
                    candidates.append(Candidate(priority: 3, nameKey: "emote_picker.festival.qingming", emoteKey: "qingmingrainumbrella"))
                case .dongzhi:
                    candidates.append(Candidate(priority: 3, nameKey: "emote_picker.festival.dongzhi", emoteKey: "dongzhidumplingsvinegar"))
                }
            }
        }
        guard !candidates.isEmpty else { return nil }
        let sorted = candidates.sorted { $0.priority < $1.priority }
        return Badge(nameKeys: sorted.map { $0.nameKey },
                     emoteKey: sorted.first { $0.emoteKey != nil }?.emoteKey)
    }
}

// MARK: - 日历格子按钮（数字圆 30 + 标记行 13，格高 44；320pt 宽下格宽仍是既有例外）

final class BearyCalendarDayButton: UIButton {
    private let numberLabel = TimelineInkNumber()
    private let markView = BearyCalendarMarkView()
    /// 节日态：动态表情居中占数字圆，不再叠右下小日期（Li 2026-12-22
    /// 改定，推翻 12-21 C 版小日期）；表情本体按 key 复用时整只替换，
    /// 可见时播、隐藏/AX 档停（减动效由 BearyEmoteView 内部落静态帧）。
    private var festivalBadgeView: BearyEmoteView?
    private var festivalBadgeKey: String?
    /// 当前格是否走节日表情态（有图标且非 AX 档）；configure 与 trait 变化共用。
    private var showsFestivalCentered = false
    private(set) var dayValue: BearyCalendarDay?
    // 主网格用独立描边；横滑预览仍由各格自己画圈。
    var drawsOwnSelectionRing = true
    var usesWeekInk = false

    fileprivate var sharedDigit: TimelineInkNumber? { showsFestivalCentered ? nil : numberLabel }
    fileprivate var selectedInkAnchor: TimelineInkNumber { numberLabel }
    fileprivate var selectedEmote: UIView? { showsFestivalCentered ? festivalBadgeView : nil }
    func selectionFrame(in view: UIView) -> CGRect {
        let rect = numberLabel.convert(numberLabel.bounds, to: view)
        let inset = usesWeekInk ? min(0, (rect.width - 32) / 2) : 0
        return rect.insetBy(dx: inset, dy: inset)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 黑圈根因之二：见 configure 注释。数字 label 同样显式非不透明，
        // 避免 nil/.clear 背景在不透明图层上被画成黑底。
        numberLabel.isOpaque = false
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.textAlignment = .center
        // 日期数字绑 Dynamic Type（15 scaled）；UI 审查二轮第 25 项选圆随字长：
        // 圆最小 30、格最小 44，大字号圆与格一起长（网格栈高随内容），
        // 默认字号仍 30 圆 / 44 格；圆宽封顶格宽，极端档缩字兜底不溢出邻格。
        numberLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow（日历日期 15 定档走 scaledFont 缩放）
        numberLabel.adjustsFontForContentSizeCategory = true
        numberLabel.adjustsFontSizeToFitWidth = true
        numberLabel.minimumScaleFactor = 0.7
        markView.translatesAutoresizingMaskIntoConstraints = false
        // 层级：表情在数字 label 之下（选中橙圈压住表情边缘、圈不断）。
        addSubview(numberLabel)
        addSubview(markView)
        NSLayoutConstraint.activate([
            numberLabel.topAnchor.constraint(equalTo: topAnchor, constant: 1), // beary-lint: allow
            numberLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            numberLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 30),
            numberLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
            numberLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            // 圆保持正圆：宽高相等随字长（字宽/行高取大者定边长）。
            numberLabel.widthAnchor.constraint(equalTo: numberLabel.heightAnchor),
            markView.topAnchor.constraint(equalTo: numberLabel.bottomAnchor),
            markView.centerXAnchor.constraint(equalTo: centerXAnchor),
            markView.heightAnchor.constraint(equalToConstant: 13),
            markView.bottomAnchor.constraint(equalTo: bottomAnchor),
            // P1-9：标记行宽上限 = 本格宽（fillEqually 均分后的格宽，随屏宽走，
            // 不写死 pt 值，避免窄屏 320 下 37pt 格被 42pt+ 双状态标记撑出、
            // 宽屏下又无谓裁剪）；超宽部分由 markView 居中裁剪消化。
            markView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            // 审计-时间线：320pt 下格宽约 41.1pt（(320-32)/7），小于 44pt 热区标准，为已知局限；只加注释，不改数值。
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 网页 .cal-d.dis .n 口径：color-mix(in srgb, var(--gray) 55%, transparent)，
    /// 即 gray 降到 55% 透明度，不是满值 gray。必须用 trait 闭包从 BearyColors.gray
    /// 现取再降透明度：浅色取 #737373、深色取 #a8a8a8，各自再取 55%，深色下也不错。
    private static var disabledTextColor: UIColor {
        return UIColor { trait in
            BearyColors.gray.resolvedColor(with: trait).withAlphaComponent(0.55)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 第 25 项：圆角随圆边长走（默认 30 边 → 15，与原固定值一致）。
        numberLabel.layer.cornerRadius = min(numberLabel.bounds.width, numberLabel.bounds.height) / 2
        layoutFestivalBadge()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 大字号 AX 档隐藏表情、恢复主数字（读屏仍报节日名）：
        // 重跑 configure 刷全量状态，不留主数字透明残影。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory,
           let dayValue {
            configure(day: dayValue)
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // BearyEmoteView 离窗自停、回窗不自起播：回窗强制重排，
        // layoutFestivalBadge 凭 showsFestivalCentered 决定 play/stop，
        // 切 tab/导航返回后表情不永久停在暂停帧。
        if window != nil {
            setNeedsLayout()
        } else if festivalBadgeView?.isPlayingNow == true {
            festivalBadgeView?.stop()
        }
    }

    /// 节日表情落位：24pt 正居中数字圆（去小日期后不再上移让位），
    /// 不动格高与篇数点行。AX 档/离窗时停播，不让明确看不见的格子
    /// 继续跑 Lottie（祖先隐藏/滚出屏与全仓动态表情同口径，不在此
    /// 单独钩）；play() 对已在播是空操作，layout 反复调用不会重播。
    private func layoutFestivalBadge() {
        guard let badgeView = festivalBadgeView, showsFestivalCentered, bounds.width > 0, window != nil else {
            festivalBadgeView?.isHidden = true
            if festivalBadgeView?.isPlayingNow == true { festivalBadgeView?.stop() }
            return
        }
        badgeView.isHidden = false
        let circle = numberLabel.frame
        let scale = min(circle.width, circle.height) / 30
        let iconSize = 24 * scale
        badgeView.frame = CGRect(x: circle.midX - iconSize / 2,
                                 y: circle.midY - iconSize / 2,
                                 width: iconSize, height: iconSize)
        if !badgeView.isPlayingNow { badgeView.play() }
    }

    func emphasize(_ keys: Set<String>?) {
        guard let day = dayValue else { return }
        markView.alpha = keys?.contains(day.key) == false ? 0.25 : 1
    }

    func configure(day: BearyCalendarDay) {
        if dayValue?.key != day.key || dayValue?.isSelected != day.isSelected {
            numberLabel.flight?.releaseInk()
        }
        dayValue = day
        accessibilityIdentifier = "calendar.day." + day.key
        // 日期本身立即更新语义；主网格的单一选中圈由卡片统一移动。
        numberLabel.alpha = numberLabel.flight == nil ? 1 : 0
        numberLabel.text = String(day.day)
        // 节日标记：本月节日正日一律标（未来日／空日也标，Li 2026-12-20
        // 真机：12/25 圣诞在未来被旧条件挡掉），只跨月占位格不标。
        // 读屏合并报日期＋节日名＋篇数（弱项三节无视觉标记也报节日名，
        // 同日多节日全报）；大字号 AX 档视觉恢复主数字，读屏口径不变。
        let festivalBadge = !day.isOffMonth
            ? BearyCalendarFestivalBadge.badge(year: day.year, month: day.month, day: day.day)
            : nil
        let festivalNames = festivalBadge?.nameKeys
            .map { NSLocalizedString($0, comment: "") }
            .joined(separator: NSLocalizedString("timeline.calendar.festival_name_separator", comment: ""))
        // 节日表情态只在有图标且非 AX 档成立；弱项三节/跨月/AX 走正常数字。
        // 先算态再换装：AX 档创建即静态，不先起播再等 layout 停。
        showsFestivalCentered = festivalBadge?.emoteKey != nil
            && !traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        updateFestivalBadge(emoteKey: festivalBadge?.emoteKey, animated: showsFestivalCentered)
        // F3：格子补网页 aria 口径无障碍文案（空日“无日记”）。
        // P2：跨月占位格文案与视觉一致——视觉侧占位格标记被清（marks=[],
        // 见下）、选中态被 isOffMonth 分支压掉、且 isEnabled=false，
        // 故文案不得报篇数（即使该日邻月本身有篇，当前占位格也未呈现）。
        // 审计-时间线：三态区分——未加载/失败不再谎报“无日记”（重试入口在失败悬浮条与统计行，不在本格）；
        // 占位格报“非本月”，不报篇数；今天/已选中补 trait 与 label 后缀。
        let dateText = BearyLanguageResolver.monthDayText(year: day.year, month: day.month, day: day.day) ?? day.key
        if day.isOffMonth {
            accessibilityLabel = String(format: NSLocalizedString("timeline.calendar.day_other_month_accessibility", comment: ""), dateText)
        } else if !day.dataLoaded {
            accessibilityLabel = day.dataFailed ? String(format: NSLocalizedString("timeline.calendar.day_load_failed_accessibility", comment: ""), dateText) : String(format: NSLocalizedString("timeline.calendar.day_loading_accessibility", comment: ""), dateText)
            if let festivalNames {
                accessibilityLabel = (accessibilityLabel ?? "") + String(
                    format: NSLocalizedString("timeline.calendar.festival_suffix", comment: ""), festivalNames)
            }
        } else if day.published + day.unpublished > 0 {
            if let festivalNames {
                accessibilityLabel = String(format: NSLocalizedString("timeline.calendar.festival_day_accessibility", comment: ""), dateText, festivalNames, day.published + day.unpublished)
            } else {
                accessibilityLabel = String(format: NSLocalizedString("timeline.day.accessibility", comment: ""), dateText, day.published + day.unpublished)
            }
        } else if let festivalNames {
            accessibilityLabel = String(format: NSLocalizedString("timeline.calendar.festival_no_diary_accessibility", comment: ""), dateText, festivalNames)
        } else {
            accessibilityLabel = String(format: NSLocalizedString("timeline.calendar.day_no_diary_accessibility", comment: ""), dateText)
        }
        var dayTraits: UIAccessibilityTraits = [.button]
        if day.isSelected { dayTraits.insert(.selected) }
        if !day.isEnabled { dayTraits.insert(.notEnabled) }
        accessibilityTraits = dayTraits
        if day.isToday { accessibilityLabel = (accessibilityLabel ?? "") + NSLocalizedString("timeline.calendar.today_suffix", comment: "") }
        if day.isSelected { accessibilityLabel = (accessibilityLabel ?? "") + NSLocalizedString("timeline.calendar.selected_suffix", comment: "") }
        markView.marks = day.isOffMonth ? [] : BearyCalendarMarks.marks(published: day.mutedMark ? 1 : day.published, unpublished: day.unpublished)
        // 标记行背景每格都显式清透明（init 已设，此处防复用残留）。
        markView.backgroundColor = .clear
        isEnabled = day.isEnabled
        numberLabel.layer.cornerRadius = 15 // beary-lint: allow
        numberLabel.layer.masksToBounds = true
        numberLabel.layer.borderWidth = 0
        // 黑圈根因（截图 19-24 日全黑、25 日正常已证实）：选中判定本身是对的
        // （只有 25 日是白字，即只有它走了 isSelected 分支；24 日灰字、19-23 日
        // 墨字也都符合各自文字分支）——错在背景侧：选中分支是全函数唯一设实色
        // 的地方，其余分支全写 nil 背景；nil 不是透明，在不透明图层上会画成
        // 黑底，于是非选中日也顶着墨色圆、文字（墨/灰）糊在上面；
        // 标记行更是从未设过背景，整行宽都黑。上一批只改了禁用文字灰度，没动
        // 背景，所以漏了这一处。修复：非选中分支一律显式 .clear（配合 init 的
        // isOpaque=false，才是真透明），选中分支保持墨底白字不变；几何标记不动。
        if day.isOffMonth {
            // L-09：跨月日期提至 #666666（旧 line #DBDBDB 白底仅 1.38:1）。
            numberLabel.textColor = BearyColors.timelineOffMonthText
            numberLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow（日历日期 15 定档走 scaledFont 缩放）
            numberLabel.backgroundColor = .clear
        } else if day.isSelected {
            let filled = usesWeekInk && !showsFestivalCentered
            numberLabel.textColor = filled ? BearyColors.onBrand : BearyColors.deepOrangeText
            numberLabel.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 15)) // 日历选中日使用动态字阶
            numberLabel.backgroundColor = .clear
            if drawsOwnSelectionRing && filled {
                numberLabel.backgroundColor = BearyColors.orange
            } else if drawsOwnSelectionRing {
                numberLabel.layer.borderWidth = 1.5
                // H-02：选中环描边走 deepOrangeText（橙描边白底仅 2.2:1）。
                numberLabel.layer.bearyDynamicBorderColor = BearyColors.deepOrangeText
            }
        } else if day.isToday {
            // 今天（未选中）只橙字、不描边，与选中日的橙圈区分。
            numberLabel.textColor = BearyColors.deepOrangeText
            numberLabel.font = BearyDynamicType.smallActionFont()
            numberLabel.backgroundColor = .clear
        } else if !day.isEnabled {
            numberLabel.textColor = BearyCalendarDayButton.disabledTextColor
            numberLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow（日历日期 15 定档走 scaledFont 缩放）
            numberLabel.backgroundColor = .clear
        } else {
            numberLabel.textColor = BearyColors.ink
            numberLabel.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow（日历日期 15 定档走 scaledFont 缩放）
            numberLabel.backgroundColor = .clear
        }
        // 节日表情态收尾：主数字只留选中橙圈、文字透明（日期只在读屏
        // 文案里报）；非节日态全量复位，复用与 AX 切换不留残影。
        if showsFestivalCentered {
            numberLabel.textColor = .clear
        }
        // 禁用节日（未来/空日）表情降透明度保留不可点提示（小日期灰色
        // 状态提示随删小日期消失）；今天即使空日也满色。今天未选中无
        // 橙字提示是「只留表情」的直接结果，不另加与选中圈撞义的标记。
        festivalBadgeView?.alpha = (day.isEnabled || day.isToday) ? 1 : 0.45
        setNeedsLayout()
    }
    /// 表情视图按 key 换装：同 key 复用不动，异 key 整只替换为动态
    /// 表情（减动效时 BearyEmoteView 内部只落静态完成帧）；无图标
    /// 摘掉并停播，不留残影也不留看不见的动画。
    private func updateFestivalBadge(emoteKey: String?, animated: Bool) {
        if festivalBadgeKey == emoteKey {
            return
        }
        festivalBadgeKey = emoteKey
        if festivalBadgeView?.isPlayingNow == true { festivalBadgeView?.stop() }
        festivalBadgeView?.removeFromSuperview()
        festivalBadgeView = nil
        if let emoteKey {
            let badgeView = BearyEmoteView(key: emoteKey, animated: animated)
            badgeView.isUserInteractionEnabled = false
            badgeView.isAccessibilityElement = false
            badgeView.accessibilityElementsHidden = true
            insertSubview(badgeView, belowSubview: numberLabel)
            festivalBadgeView = badgeView
        }
        setNeedsLayout()
    }
}

/// 年月标题栈：视觉字高小于 44，热区与读屏框上下扩到 44（不动布局，
/// 与旧数字把手 point(inside:) 同口径）；横向不扩，免得抢展开钮。
private final class BearyCalendarTitleStackView: BearyActivateStackView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let minHitHeight: CGFloat = 44
        let verticalInset = min(0, (bounds.height - minHitHeight) / 2)
        return bounds.insetBy(dx: 0, dy: verticalInset).contains(point)
    }

    override var accessibilityFrame: CGRect {
        get {
            let frame = super.accessibilityFrame
            let minHitHeight: CGFloat = 44
            guard frame.height > 0, frame.height < minHitHeight else { return frame }
            return frame.insetBy(dx: 0, dy: -(minHitHeight - frame.height) / 2)
        }
        set { super.accessibilityFrame = newValue }
    }
}

// MARK: - 日历卡（网页 .cal-card：边框 1 line、圆角 14、padding 16、底色 bg（与页面背景同色））

final class BearyCalendarCardView: UIView, UIGestureRecognizerDelegate {
    private let weekdayRow = UIStackView()

    func refreshWeekdayOrder() {
        invalidateHorizontalDrag()
        for (view, name) in zip(weekdayRow.arrangedSubviews, BearyLocalizedDate.orderedVeryShortWeekdaySymbols) {
            (view as? UILabel)?.text = name
        }
    }

    enum ViewMode {
        case week
        case month
    }

    var onSelectDay: ((BearyCalendarDay) -> Void)?
    var onToggleView: (() -> Void)?
    /// 周/月内前后步进（左滑 +1、右滑 -1；周模式 ±7 天、月模式 ±1 月，VC 内换算）。
    var onStepCalendar: ((Int) -> Void)?
    var onGoToday: (() -> Void)?
    /// 点年月标题出选择日期弹窗（2026-12-13 Li 定：长按拖动改年月去掉，
    /// 改点标题选日期；弹窗与落点由 VC 处理）。
    var onTapTitleDate: (() -> Void)?
    /// R15-L1：日历失败重试入口（卡内行，见 setLoadFailed）。旧口径在统计行
    /// 与顶部悬浮条各放一处，本支收掉两处、只留卡内一处。
    var onRetry: (() -> Void)?

    private let yearNumberLabel = TimelineInkNumber()
    private let monthNumberLabel = TimelineInkNumber()
    private let titleTextStack = BearyCalendarTitleStackView()
    private let titleRow = UIStackView()
    /// 本月篇数与年月同组；今天入口占固定右侧槽位（Li 2026-12-23 定）。
    let paperOrder = BearyHit44Button(type: .system)
    let filterButton = BearyHit44Button(type: .custom)
    private var filterDays: Set<String>?
    private let narrowFilterRow = UIStackView()
    private lazy var toggleWidth = toggleButton.widthAnchor.constraint(equalToConstant: 28)
    private lazy var filterMinimumHeight = filterButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)

    func fitFilter(width: CGFloat) {
        // The table header and the calendar card each inset their column by lg.
        // Use the actual available width, not just the device-width breakpoint.
        let available = max(1, width - 4 * BearySpace.lg)
        let title = filterButton.title(for: .normal) ?? ""
        let font = filterButton.titleLabel?.font ?? BearyDynamicType.captionFont()
        let naturalWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        let dateWidth = titleTextStack.arrangedSubviews.reduce(CGFloat.zero) {
            $0 + max(0, $1.intrinsicContentSize.width)
        } + titleTextStack.spacing * CGFloat(max(0, titleTextStack.arrangedSubviews.count - 1))
        let otherWidth = BearySpace.xs * 2 + dateWidth + toggleWidth.constant
            + max(0, todayButton.intrinsicContentSize.width) + BearySpace.sm + 44
        let separate = !filterButton.isHidden && (width < 375
            || traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            || max(44, naturalWidth) > available - otherWidth)
        // The existing separate row may itself need multiple lines on a small
        // device. Measure at its real width before UITableView fits the header.
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byCharWrapping
        let labelWidth = max(1, available - filterButton.contentEdgeInsets.left
            - filterButton.contentEdgeInsets.right - 2)
        let labelHeight = (title as NSString).boundingRect(
            with: CGSize(width: labelWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font, .paragraphStyle: paragraph], context: nil).height
        filterMinimumHeight.constant = separate ? max(44, ceil(labelHeight) + 2 * BearySpace.sm) : 44
        guard separate != (filterButton.superview === narrowFilterRow) else { return }
        filterButton.removeFromSuperview()
        narrowFilterRow.isHidden = !separate
        if separate {
            narrowFilterRow.insertArrangedSubview(filterButton, at: 0)
        } else {
            titleRow.insertArrangedSubview(filterButton, at: 3)
        }
    }

    func setFilter(tag: String?, count: Int?, keys: Set<String>?) {
        if filterDays != keys || filterButton.isHidden != (tag == nil) { invalidateHorizontalDrag() }
        toggleWidth.constant = tag == nil ? 28 : 44
        filterDays = keys
        for day in dayButtons { day.emphasize(keys) }
        filterButton.isHidden = tag == nil
        let label = tag.map { name in
            let suffix = count.map {
                NSString.localizedStringWithFormat(NSLocalizedString("timeline.stats.month_total_compact", comment: "") as NSString, $0) as String
            }
            return [name.hasPrefix("#") ? name : "#" + name, suffix].compactMap { $0 }.joined(separator: " ")
        }
        filterButton.accessibilityLabel = label
        filterButton.setTitle(label.map { "  \($0)  \u{00D7}  " }, for: .normal)
    }
    private let todayButton = BearyHit44Button(type: .system)
    private var todayVisible = false
    private let selectionRing = UIView()
    private var selectedRingKey: String?
    var sharedWeekDay: (BearyCalendarDay, TimelineInkNumber)? {
        guard lastRenderedMode == .week, let key = selectedRingKey,
              let button = buttonByKey[key], let day = button.dayValue,
              day.isSelected, !day.isOffMonth, !day.isFuture else { return nil }
        return (day, button.selectedInkAnchor)
    }
    // Calendar chrome is public even while counts are loading. Never project
    // a missing date, an off-month placeholder or an emote as a shared digit.
    var sharedWeekRing: UIView { selectionRing }
    var selectedWeekEmote: UIView? {
        guard let key = selectedRingKey else { return nil }
        return buttonByKey[key]?.selectedEmote
    }
    func sharedWeekNumber(_ key: String) -> TimelineInkNumber? {
        guard lastRenderedMode == .week, let button = buttonByKey[key],
              button.dayValue?.isOffMonth == false else { return nil }
        return button.sharedDigit
    }
    private var returnTodayPending = false
    private weak var returnTodaySnapshot: UIView?
    /// 展开/收起钮（2026-12-08 Li 定：拖拽展开改按钮）：年月标题右侧小箭头，
    /// 周视图朝下（点开展开整月）、月视图朝上（点回收起回周条）；28×28 帧、
    /// Hit44 扩热区到 44；箭头方向由 render 的 updateToggleChevron 按模式刷。
    private let toggleButton = BearyHit44Button(type: .custom)
    /// 当前视图模式（render 时更新；展开/收起钮箭头按它指方向）。
    private(set) var currentMode: ViewMode = .week
    /// 跟手横滑识别器（只管横向切周/切月；纵向拖拽展开/收起已随按钮化去掉）。
    private lazy var calendarPan: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCalendarPan(_:)))
        pan.delegate = self
        return pan
    }()
    /// 跟手横滑阈值（28pt）：减动效时松手按它离散提交；列表滚动的小抖动不误触。
    private let calendarDragThreshold: CGFloat = 28
    /// 快速甩动的速度门（600pt/s）：横滑同向甩动即切页。
    private let calendarDragFlickVelocity: CGFloat = 600
    private let gridStack = UIStackView()
    /// 跟手横滑视口（clipsToBounds）：包 gridStack 与 incomingGridStack，
    /// 横滑时两栈只动 transform（新旧两月同时可见、像翻页）；视口替
    /// gridStack 挂进 outer，高度仍由 gridStack 内容定。
    private let gridViewport = UIView()
    /// 跟手横滑的 incoming 网格：与 gridStack 同尺寸，平时藏在视口外；
    /// 里面的按钮是全新实例（不进 buttonByKey、不挂点按），拖拽结束即丢——
    /// 月视图前后月有重叠格（如下月前导的上月末几天），复用同一个钮会
    /// 把当前网格的钮偷走。
    private let incomingGridStack = UIStackView()
    /// 跟手横滑预览回调（VC 注入）：按方向算邻周/邻月格子（不改状态、
    /// 不拉数，缓存未到按加载态画）；nil = 此方向不可翻（已到本周/本月）。
    var onPreviewStepDays: ((Int) -> [BearyCalendarDay]?)?
    /// 跟手横滑落点：滑过一半即切（与详情页右滑返回同款过半规则）。
    private let horizontalStepCommitProgress: CGFloat = 0.5
    /// 只有 dragging 持有已建好的预览。blocked 只记拒绝的方向，不持有网格或位移。
    private enum HorizontalDragState: Equatable {
        case idle
        case pending
        case dragging(Int)
        case blocked(Int)
        case reduceMotion
        case settling
    }
    private var horizontalDragState: HorizontalDragState = .idle
    private var horizontalDragWidth: CGFloat = 0
    private var horizontalDragOffset: CGFloat = 0
    /// 撤销活动手势或收尾动画时推进代次，旧 completion 不再提交翻页。
    private var horizontalDragGeneration = 0
    /// R15-L1：日历失败行（文案 + 文字重试钮），默认隐藏；失败时由 VC 经
    /// setLoadFailed 显隐。行内重试钮是 BearyHit44Button，视觉小、热区 44。
    private let calendarFailedLabel = UILabel()
    private let calendarFailedRetryButton = BearyButton.retryInline()
    private let calendarFailedRow = UIStackView()
    private var dayButtons: [BearyCalendarDayButton] = []
    /// 按日期 key 复用的日期按钮（网页 calReuseGrid 口径）：切换视图/数据刷新时
    /// 只移动/新建格子，不整表重建；复用节点不重播月格入场错峰。
    private var buttonByKey: [String: BearyCalendarDayButton] = [:]
    /// 审计-时间线：上次渲染的格子签名（月份回包增量用；签名不变时 render 直接返回，不重建网格行）。
    private var lastRenderedDaysSignature: String?
    /// 上次实际渲染的模式（补修组 D）：错峰只给首渲染与周/月模式
    /// 切换（展开/收起）；同模式切月/切周是高频翻页，新格直显，
    /// 不再每翻一页播一轮 0.03 步进封顶 0.24＋normal 的近 0.5s 错峰。
    private var lastRenderedMode: ViewMode?
    /// 卡内顶距约束：圣诞期间加大给积雪留头顶空间（见 init 积雪段）。
    private var outerTopConstraint: NSLayoutConstraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 周/月视图日历卡底色均与页面背景同色（见 render 处注释）。
        backgroundColor = BearyColors.bg
        layer.cornerRadius = BearyCorners.single
        layer.masksToBounds = true

        // 年月标题常驻：年份数字与月份数字是两个分开的把手（各管各的），
        // 其间“年”“月”两字是静态文本；标题行右侧是“回到今天”小药丸。
        yearNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        yearNumberLabel.font = BearyDynamicType.cardTitleFont()
        yearNumberLabel.adjustsFontForContentSizeCategory = true
        yearNumberLabel.textColor = BearyColors.ink
        yearNumberLabel.isAccessibilityElement = false
        monthNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        monthNumberLabel.font = BearyDynamicType.cardTitleFont()
        monthNumberLabel.adjustsFontForContentSizeCategory = true
        monthNumberLabel.textColor = BearyColors.ink
        monthNumberLabel.isAccessibilityElement = false
        let yearSuffixLabel = UILabel()
        yearSuffixLabel.translatesAutoresizingMaskIntoConstraints = false
        yearSuffixLabel.font = BearyDynamicType.cardTitleFont()
        yearSuffixLabel.adjustsFontForContentSizeCategory = true
        yearSuffixLabel.textColor = BearyColors.ink
        yearSuffixLabel.text = NSLocalizedString("timeline.title.year_suffix", comment: "")
        // 后缀字已并入把手的读屏名（「2026 年」），单独朗读是噪音。
        yearSuffixLabel.isAccessibilityElement = false
        let monthSuffixLabel = UILabel()
        monthSuffixLabel.translatesAutoresizingMaskIntoConstraints = false
        monthSuffixLabel.font = BearyDynamicType.cardTitleFont()
        monthSuffixLabel.adjustsFontForContentSizeCategory = true
        monthSuffixLabel.textColor = BearyColors.ink
        monthSuffixLabel.text = NSLocalizedString("timeline.title.month_suffix", comment: "")
        monthSuffixLabel.isAccessibilityElement = false
        titleTextStack.translatesAutoresizingMaskIntoConstraints = false
        titleTextStack.axis = .horizontal
        titleTextStack.alignment = .center
        titleTextStack.spacing = 2 // beary-lint: allow
        // 年月靠拢成一组（2026-12-17 Li 定）：标题栈与四段文字都抱紧内容宽，
        // 标题行多余宽度只给 spacer 吃——不抱紧时 fill 分布会拉伸后缀字，
        // 年与月被撑开老远（146 真机截图）。
        for label in [yearNumberLabel, yearSuffixLabel, monthNumberLabel, monthSuffixLabel] {
            label.setContentHuggingPriority(.required, for: .horizontal)
        }
        titleTextStack.setContentHuggingPriority(.required, for: .horizontal)
        titleTextStack.addArrangedSubview(yearNumberLabel)
        titleTextStack.addArrangedSubview(yearSuffixLabel)
        titleTextStack.addArrangedSubview(monthNumberLabel)
        titleTextStack.addArrangedSubview(monthSuffixLabel)
        // 点年月标题出选择日期弹窗（2026-12-13 Li 定）：整块标题一个点按
        // 入口（数字与后缀字都算），长按拖动改年月已去掉。读屏合并成一个
        // 按钮元素（年月文案在 setYearMonth 写），子 label 不单独朗读。
        // 热区由标题栈 point(inside:) 上下扩到 44，横向不扩免得抢展开钮。
        titleTextStack.isUserInteractionEnabled = true
        titleTextStack.isAccessibilityElement = true
        titleTextStack.accessibilityTraits = .button
        titleTextStack.accessibilityHint = NSLocalizedString("timeline.date_picker.hint", comment: "")
        titleTextStack.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapTitleDate)))
        titleTextStack.onActivate = { [weak self] in
            guard let self = self else { return false }
            self.didTapTitleDate()
            return true
        }

        // “回到今天”小药丸：surface2 底、圆角 14、高 28，默认隐藏；
        // 显隐只由 VC 的 setTodayButtonVisible 控制（选中日非今天时浮现）。
        let todayButtonHeight: CGFloat = 28
        todayButton.translatesAutoresizingMaskIntoConstraints = false
        todayButton.backgroundColor = BearyColors.surface2
        todayButton.layer.cornerRadius = todayButtonHeight / 2
        todayButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        todayButton.titleLabel?.adjustsFontForContentSizeCategory = true
        todayButton.setTitleColor(BearyColors.ink, for: .normal)
        todayButton.setTitle(NSLocalizedString("date.relative.today", comment: ""), for: .normal)
        todayButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.sm, bottom: 0, right: BearySpace.sm)
        todayButton.accessibilityLabel = NSLocalizedString("timeline.today_button", comment: "")
        todayButton.addTarget(self, action: #selector(didTapToday), for: .touchUpInside)
        todayButton.bearyAddPressFeedback()
        // 不切 isHidden：按钮透明时仍保留槽宽，显隐不重新分配标题行。
        todayButton.alpha = 0
        todayButton.isUserInteractionEnabled = false
        todayButton.isAccessibilityElement = false
        todayButton.accessibilityIdentifier = "calendar.returnToday"

        // 展开/收起钮：官方包 icon_chevron_down 16pt 灰（设置页同款），点按走
        // 已有的 onToggleView（VC 的 toggleCalendarView）；箭头初态朝下（周视图），
        // render 时按模式刷方向。
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.setImage(BearyIconImages.image(named: "icon_chevron_down", pointSize: 16), for: .normal)
        toggleButton.tintColor = BearyColors.gray
        toggleButton.imageView?.contentMode = .scaleAspectFit
        toggleButton.accessibilityLabel = NSLocalizedString("timeline.hint.expand_week", comment: "")
        toggleButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        toggleWidth.isActive = true
        toggleButton.addTarget(self, action: #selector(didTapToggle), for: .touchUpInside)
        toggleButton.bearyAddPressFeedback()

        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        let titleSpacer = UIView()
        titleSpacer.translatesAutoresizingMaskIntoConstraints = false
        // 标题行多余宽度全归 spacer（年月组抱紧、篇数靠右，见上）。
        titleSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        titleSpacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        // 年月标题左缘对齐时间线左侧 36pt：卡片在表头栈内左偏 16pt，
        // outer 内边距 lg=16pt，标题行再补 xs=4pt → 16+16+4=36，
        // 与日记卡左缘（36pt）与日分隔头（36pt）齐平；星期头行与
        // 日期网格不动。
        let titleLeadingSpacer = UIView()
        titleLeadingSpacer.translatesAutoresizingMaskIntoConstraints = false
        titleLeadingSpacer.widthAnchor.constraint(equalToConstant: BearySpace.xs).isActive = true
        titleRow.addArrangedSubview(titleLeadingSpacer)
        titleRow.addArrangedSubview(titleTextStack)
        titleRow.addArrangedSubview(toggleButton)
        paperOrder.tintColor = BearyColors.gray
        paperOrder.showsMenuAsPrimaryAction = true
        paperOrder.widthAnchor.constraint(equalToConstant: 44).isActive = true
        paperOrder.accessibilityIdentifier = "calendar.paperOrder"
        filterButton.isHidden = true
        filterButton.accessibilityIdentifier = "calendar.tagFilter"
        filterButton.accessibilityHint = NSLocalizedString("common.clear", comment: "")
        filterButton.titleLabel?.font = BearyDynamicType.captionFont()
        filterButton.titleLabel?.adjustsFontForContentSizeCategory = true
        filterButton.titleLabel?.numberOfLines = 0
        filterButton.titleLabel?.lineBreakMode = .byCharWrapping
        filterButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        filterButton.backgroundColor = BearyColors.orange.withAlphaComponent(0.18)
        filterButton.layer.cornerRadius = BearyCorners.single
        filterButton.setContentCompressionResistancePriority(.init(500), for: .horizontal)
        let minimumWidth = filterButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimumWidth.priority = UILayoutPriority(999)
        minimumWidth.isActive = true
        filterMinimumHeight.isActive = true
        narrowFilterRow.isHidden = true
        let trailingSpace = UIView()
        trailingSpace.setContentHuggingPriority(.init(1), for: .horizontal)
        narrowFilterRow.addArrangedSubview(trailingSpace)
        filterButton.bearyAddPressFeedback()
        todayButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleRow.addArrangedSubview(filterButton)
        titleRow.setCustomSpacing(BearySpace.xs, after: toggleButton)
        titleRow.addArrangedSubview(titleSpacer)
        // 日期按钮保留完整文字；窄屏篇数先让步，年月组也可适度压缩。
        titleTextStack.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        titleRow.addArrangedSubview(todayButton)
        titleRow.setCustomSpacing(BearySpace.sm, after: todayButton)
        titleRow.addArrangedSubview(paperOrder)

        // 星期头行走 App 语言统一入口（符号语言跟 App 语言档、首日跟系统地区，
        // 与月历格对齐同源；入口已含首日旋转）。

        // 星期头行只是视觉参照：日期格已有完整日期文案，单字逐个朗读
        // 是噪音，整行排除无障碍元素。
        weekdayRow.accessibilityElementsHidden = true
        weekdayRow.translatesAutoresizingMaskIntoConstraints = false
        weekdayRow.axis = .horizontal
        weekdayRow.distribution = .fillEqually
        for _ in 0..<7 {
            let label = UILabel()
            // N2/M5：星期单字改走语义入口、跟随系统字号（8-3 例外已废止）。
            label.font = BearyDynamicType.captionFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.textAlignment = .center
            label.isAccessibilityElement = false
            weekdayRow.addArrangedSubview(label)
        }
        refreshWeekdayOrder()

        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridStack.axis = .vertical
        // 跟手横滑视口：两栈同框、同尺寸叠放，横滑时各移动 transform；
        // 视口裁剪，滑出的一边不画到卡外。incoming 平时隐藏、不占位。
        gridViewport.translatesAutoresizingMaskIntoConstraints = false
        gridViewport.clipsToBounds = true
        incomingGridStack.translatesAutoresizingMaskIntoConstraints = false
        incomingGridStack.axis = .vertical
        incomingGridStack.isHidden = true
        incomingGridStack.isUserInteractionEnabled = false
        incomingGridStack.accessibilityElementsHidden = true
        gridViewport.addSubview(gridStack)
        gridViewport.addSubview(incomingGridStack)
        // 非 arrangedSubview：不参与网格尺寸、布局或读屏，随主网格跟手移动。
        selectionRing.isUserInteractionEnabled = false
        selectionRing.isAccessibilityElement = false
        selectionRing.backgroundColor = .clear
        selectionRing.layer.borderWidth = 1.5 // beary-lint: allow（日历既有选中环线宽）
        selectionRing.layer.bearyDynamicBorderColor = BearyColors.deepOrangeText
        selectionRing.isHidden = true
        gridStack.addSubview(selectionRing)
        NSLayoutConstraint.activate([
            gridStack.topAnchor.constraint(equalTo: gridViewport.topAnchor),
            gridStack.leadingAnchor.constraint(equalTo: gridViewport.leadingAnchor),
            gridStack.trailingAnchor.constraint(equalTo: gridViewport.trailingAnchor),
            gridStack.bottomAnchor.constraint(equalTo: gridViewport.bottomAnchor),
            incomingGridStack.topAnchor.constraint(equalTo: gridViewport.topAnchor),
            incomingGridStack.leadingAnchor.constraint(equalTo: gridViewport.leadingAnchor),
            incomingGridStack.trailingAnchor.constraint(equalTo: gridViewport.trailingAnchor),
            incomingGridStack.bottomAnchor.constraint(equalTo: gridViewport.bottomAnchor),
        ])

        let outer = UIStackView(arrangedSubviews: [titleRow, narrowFilterRow, weekdayRow, gridViewport])
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.axis = .vertical
        outer.spacing = 0
        outer.setCustomSpacing(BearySpace.xs, after: titleRow)
        outer.setCustomSpacing(BearySpace.xs, after: weekdayRow)
        addSubview(outer)
        // 日历上下空白收紧 v3（2026-12-17 Li 点头）：同步线到年月
        // 视觉空 38→26（表头栈顶 12→4＋卡内顶 8→4），日期行到
        // 日记日期 42→26（网格后距 8→0＋卡内底 8→0），共省 28；
        // 日历内部星期/日期行与热区不动，左右 16 不动。
        // 圣诞积雪头顶空间：本卡 layer.masksToBounds 裁剪，积雪
        // 探出卡顶的部分会被切掉（2026-12-18 Li 真机：顶部积雪
        // 截断）；节日期间卡内顶距加大一档，雪堆完整落在卡内，
        // 非节日期间保持收紧口径不变。
        let outerTop = outer.topAnchor.constraint(
            equalTo: topAnchor,
            constant: BearyChristmasHat.isChristmasPeriod
                ? BearySpace.xs + BearySpace.lg : BearySpace.xs)
        outerTopConstraint = outerTop
        NSLayoutConstraint.activate([
            outerTop,
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.lg),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor),
            todayButton.heightAnchor.constraint(greaterThanOrEqualToConstant: todayButtonHeight),
        ])
        // 圣诞积雪（2026-12-16 Li 定，2026-12-19 改实时计算）：
        // 只保留年月主标题的节日积雪；篇数回归普通次级文字。
        BearyChristmasSnowCapView.install(on: titleTextStack, in: self, height: 22, overlap: 8, style: .title)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshSnowHeadroom),
            name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshSnowHeadroom),
            name: UIApplication.significantTimeChangeNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(refreshSnowHeadroom),
            name: UserDefaults.didChangeNotification, object: nil)

        // 横滑切周/切月走跟手拖拽识别器（calendarPan，见 handleCalendarPan）：
        // 轻扫识别器是离散触发、手指离开后才换页；跟手要 1:1 全程驱动，
        // 不能再由轻扫认，故轻扫识别器不再装，只留 calendarPan 这一路。
        // 纵向拖拽展开/收起已随按钮化去掉（见 toggleButton），竖向拖动
        // 只算列表滚动。
        addGestureRecognizer(calendarPan)

        // R15-L1：失败行卡内覆盖式（布局跳动批 16）——浮在卡片底边之上，
        // 不进 outer 栈、不占卡高，出现时不顶表；默认隐藏，显隐只由
        // setLoadFailed 改，render 的格子签名不管它。不透明底盖住其下格子。
        calendarFailedLabel.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedLabel.font = BearyDynamicType.secondaryFont()
        calendarFailedLabel.adjustsFontForContentSizeCategory = true
        calendarFailedLabel.textColor = BearyColors.gray
        calendarFailedLabel.text = NSLocalizedString("timeline.calendar.load_failed", comment: "")
        calendarFailedLabel.setContentHuggingPriority(.required, for: .horizontal)
        calendarFailedRetryButton.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedRetryButton.addTarget(self, action: #selector(didTapCalendarRetry), for: .touchUpInside)
        calendarFailedRetryButton.bearyAddPressFeedback()
        calendarFailedRetryButton.accessibilityLabel = NSLocalizedString("timeline.calendar.load_failed_retry_accessibility", comment: "")
        calendarFailedRow.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedRow.axis = .horizontal
        calendarFailedRow.spacing = BearySpace.sm
        calendarFailedRow.alignment = .center
        calendarFailedRow.addArrangedSubview(calendarFailedLabel)
        calendarFailedRow.addArrangedSubview(calendarFailedRetryButton)
        calendarFailedRow.addArrangedSubview(UIView())
        calendarFailedRow.isHidden = true
        calendarFailedRow.backgroundColor = BearyColors.bg
        addSubview(calendarFailedRow)
        NSLayoutConstraint.activate([
            calendarFailedRow.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            calendarFailedRow.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.lg),
            calendarFailedRow.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// 节日期间进出时对齐卡内顶距（积雪头顶空间）；UserDefaults
    /// 通知在写入方线程同步回调，非主线程转投主线程（同积雪层口径）。
    @objc private func refreshSnowHeadroom() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refreshSnowHeadroom() }
            return
        }
        let target: CGFloat = BearyChristmasHat.isChristmasPeriod
            ? BearySpace.xs + BearySpace.lg : BearySpace.xs
        if outerTopConstraint?.constant != target {
            outerTopConstraint?.constant = target
        }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 年月标题只在值变化时更新：同月内切日期标题值不变时不重复赋值、
    /// 不重排；fadeTitleForDaySwitch 只在标题真变了时才淡入，同值切日期
    /// 不再先置 0 再淡回（即此前“标题闪一下”的来源）。
    private var titleChangedSinceSet = false

    /// 年月标题常驻（周/月视图同一块日历，标题只写年月）：年份与月份
    /// 数字分开设值，值不变时不重复赋值；读屏名随标题年月走。
    func setYearMonth(year: Int, month: Int) {
        let yearText = "\(year)"
        let monthText = "\(month)"
        guard yearNumberLabel.text != yearText || monthNumberLabel.text != monthText else {
            titleChangedSinceSet = false
            return
        }
        yearNumberLabel.text = yearText
        monthNumberLabel.text = monthText
        titleTextStack.accessibilityLabel = String(format: NSLocalizedString("timeline.date_picker.title_format", comment: ""), year, month)
        titleChangedSinceSet = true
    }

    /// N3：换日时日历标题淡入（0.18s、只动 alpha；减动效时调用方不调本方法）。
    /// 标题是卡内常驻节点，不重建、不重播其他元素；标题值未变时直接
    /// 返回，不播淡入。
    func fadeTitleForDaySwitch() {
        guard titleChangedSinceSet else { return }
        titleChangedSinceSet = false
        titleTextStack.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            self.titleTextStack.alpha = 1
        })
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { invalidateHorizontalDrag() }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden { invalidateHorizontalDrag() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if horizontalDragWidth != 0, gridViewport.bounds.width != horizontalDragWidth {
            invalidateHorizontalDrag()
        }
        todayButton.layer.cornerRadius = todayButton.bounds.height / 2
        gridStack.layoutIfNeeded()
        updateSelectionRing(animated: false)
    }

    /// 固定槽位、透明度切换。目标态守卫与 beginFromCurrentState 使连续切日
    /// 可以反向打断动画；无旧 completion 再把新状态隐藏。
    func setTodayButtonVisible(_ visible: Bool) {
        guard todayVisible != visible else { return }
        todayVisible = visible
        todayButton.isUserInteractionEnabled = visible
        todayButton.isAccessibilityElement = visible
        let apply = {
            self.todayButton.alpha = visible ? 1 : 0
            self.todayButton.transform = visible ? .identity : CGAffineTransform(scaleX: 0.97, y: 0.97)
        }
        guard window != nil, BearyMotion.animated(true) else {
            todayButton.layer.removeAllAnimations()
            apply()
            todayButton.transform = .identity
            return
        }
        if visible, todayButton.alpha == 0, todayButton.transform == .identity {
            todayButton.transform = CGAffineTransform(scaleX: 0.97, y: 0.97)
        }
        UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: apply)
    }

    /// 同周/月选中日期改变时，只移动主网格的一只橙圈。旧动画可从当前
    /// presentation 位置续跑；布局改变、跨网格或减动效则立即落位。
    private func updateSelectionRing(animated: Bool) {
        guard let key = selectedRingKey, let button = buttonByKey[key],
              button.dayValue?.isOffMonth == false else {
            selectionRing.layer.removeAllAnimations()
            selectionRing.isHidden = true
            return
        }
        let target = button.selectionFrame(in: gridStack)
        guard target.width > 0, target.height > 0 else {
            selectionRing.layer.removeAllAnimations()
            selectionRing.isHidden = true
            return
        }
        let filled = lastRenderedMode == .week && button.sharedDigit != nil
        selectionRing.backgroundColor = filled ? BearyColors.orange : .clear
        selectionRing.layer.borderWidth = filled ? 0 : 1.5 // 月视图及节日保留原描边
        gridStack.sendSubviewToBack(selectionRing)
        let wasHidden = selectionRing.isHidden
        selectionRing.isHidden = false
        guard wasHidden || selectionRing.frame != target else { return }
        let apply = {
            self.selectionRing.frame = target
            self.selectionRing.layer.cornerRadius = min(target.width, target.height) / 2
        }
        if animated, !wasHidden, window != nil, BearyMotion.animated(true) {
            UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: apply)
        } else {
            selectionRing.layer.removeAllAnimations()
            apply()
        }
    }

    /// 返回今天可能发生跨周/月：仅本次用户动作请求网格交叉淡化；
    /// 普通横滑仍使用现有跟手的双栈转场。
    func prepareReturnToToday() {
        // 作废尚未提交的横滑收尾，避免旧 completion 将日期切回历史月份。
        returnTodaySnapshot?.removeFromSuperview()
        invalidateHorizontalDrag()
        returnTodayPending = true
    }

    /// R15-L1：日历失败行显隐（任一可视月份失败即显，见 VC
    /// updateStatsLine；成功/切走即藏）。覆盖式不改卡高，恒返回 false
    /// （VC 不再为失败行重算表头高度，布局跳动批 16）。
    /// r17-C1：文案三态由调用方按失败/缓存组合传入（无数据「日历加载失败」、
    /// 有旧快照「显示的是上次的数据」、只到一部分「只加载了一部分」）；
    /// 文案只在显行时写，藏行时不动（下次显时再写）。
    @discardableResult
    func setLoadFailed(_ failed: Bool, text: String = NSLocalizedString("timeline.calendar.load_failed", comment: "")) -> Bool {
        let shouldHide = !failed
        if failed {
            calendarFailedLabel.text = text
            calendarFailedRetryButton.accessibilityLabel = text + NSLocalizedString("timeline.calendar.retry_suffix", comment: "")
        }
        if calendarFailedRow.isHidden != shouldHide {
            if !shouldHide { bringSubviewToFront(calendarFailedRow) }
            BearyMotion.setHidden(shouldHide, on: calendarFailedRow)
        }
        return false
    }

    @objc private func didTapCalendarRetry() {
        onRetry?()
    }

    /// weekKeys：月视图入场错峰时要跳过的本周日期 key（网页 calStaggerMonthCells
    /// 口径：本周格子不加 .cal-in）。周视图下本参数无用。
    func render(days: [BearyCalendarDay], mode: ViewMode, weekKeys: Set<String> = []) {
        let returnToday = returnTodayPending
        returnTodayPending = false
        currentMode = mode
        updateToggleChevron()
        // 审计-时间线：月份回包增量——格子签名不变时不重建网格行（复用格子不重播错峰）；
        // 签名含 key/跨月/未来/今天/选中/篇数/加载态/失败态，任一变化即重建。
        let daysSignature = "\(mode)|" + days.map { "\($0.key)|\($0.isOffMonth)|\($0.isFuture)|\($0.isToday)|\($0.isSelected)|\($0.published)|\($0.unpublished)|\($0.dataLoaded)|\($0.dataFailed)|\($0.mutedMark)" }.joined(separator: ";")
        if daysSignature == lastRenderedDaysSignature { return }
        // 首渲染或周/月模式切换才错峰入场（见 lastRenderedMode）；
        // 同模式切月/切周、数据增量重渲一律直显。
        let staggerEntrance = lastRenderedMode == nil || lastRenderedMode != mode
        let sameGrid = lastRenderedMode == mode && dayButtons.count == days.count && zip(dayButtons, days).allSatisfy { $0.0.dayValue?.key == $0.1.key }
        let oldSelection = selectedRingKey
        selectedRingKey = days.first { $0.isSelected && !$0.isOffMonth }?.key
        // 换周/月、切模式或另选日期均使预览失效；同网格篇数回包不打断跟手。
        if !sameGrid || oldSelection != selectedRingKey {
            dayButtons.compactMap { $0.selectedInkAnchor.flight }.first?.releaseInk()
            invalidateHorizontalDrag()
        }
        lastRenderedDaysSignature = daysSignature
        lastRenderedMode = mode
        if sameGrid {
            if oldSelection != selectedRingKey { returnTodaySnapshot?.removeFromSuperview() }
            // 日期、同步篇数回包都复用原有行；只配置确实变化的格子。
            for (button, day) in zip(dayButtons, days) where button.dayValue != day {
                button.configure(day: day)
                button.emphasize(filterDays)
            }
            gridStack.layoutIfNeeded()
            updateSelectionRing(animated: oldSelection != selectedRingKey)
            return
        }
        // 跨月/周时只淡化日期区；旧快照非交互、不盖住标题和按钮。
        returnTodaySnapshot?.removeFromSuperview()
        let snapshot = returnToday && !staggerEntrance && window != nil && BearyMotion.animated(true)
            ? gridStack.snapshotView(afterScreenUpdates: false) : nil
        selectionRing.layer.removeAllAnimations()
        selectionRing.isHidden = true
        // 日历卡底色与页面背景同色：周/月视图卡填充均走 BearyColors.bg（动态色，
        // 浅色白、深色纯黑，深浅自动跟随），与页面底无色差；卡片边线与圆角不动，
        // 日记卡等其他卡片一律不动。（#410 只改了月视图，周视图仍走 surface
        // 深灰，本支补齐周视图。）
        backgroundColor = BearyColors.bg
        let wantedKeys = Set(days.map { $0.key })
        for key in Array(buttonByKey.keys) {
            if !wantedKeys.contains(key) {
                if let stale = buttonByKey[key] {
                    stale.removeFromSuperview()
                }
                buttonByKey[key] = nil
            }
        }
        dayButtons = []
        // 6-5：快速连点翻页时先清掉在途错峰动画，再起新错峰，避免新旧格
        // 动画叠加残影（UIView 动画的模型值已是终值，清动画即落终值，
        // 复用格下方还会显式复位 alpha/transform）。
        for button in buttonByKey.values {
            button.layer.removeAllAnimations()
        }
        buildGridRows(days: days, mode: mode, weekKeys: weekKeys, into: gridStack, reuseButtons: true, staggerEntrance: staggerEntrance)
        gridStack.sendSubviewToBack(selectionRing)
        setNeedsLayout()
        if let snapshot {
            snapshot.frame = gridViewport.bounds
            snapshot.backgroundColor = BearyColors.bg
            snapshot.isUserInteractionEnabled = false
            snapshot.accessibilityElementsHidden = true
            gridViewport.addSubview(snapshot)
            returnTodaySnapshot = snapshot
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                snapshot.alpha = 0
            }, completion: { _ in snapshot.removeFromSuperview() })
        }
    }

    /// 网格行构建（render 与跟手横滑的 incoming 共用）：按 days 建 7 列行
    /// 挂进指定栈，先清掉该栈旧行。reuseButtons=true 时走复用＋错峰
    /// （render 本路，钮进 buttonByKey、挂点按、复用格不重播错峰）；
    /// false 时用全新按钮（incoming 路，不进 buttonByKey、不挂点按，
    /// 不播错峰，拖拽结束即丢）。
    private func buildGridRows(days: [BearyCalendarDay], mode: ViewMode, weekKeys: Set<String>, into stack: UIStackView, reuseButtons: Bool, staggerEntrance: Bool = false) {
        for row in stack.arrangedSubviews {
            stack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let staggerEnabled = reuseButtons && staggerEntrance && !UIAccessibility.isReduceMotionEnabled
        // 错峰收口（补修组 D，承 #3793 卡片口径）：只首渲染/展开收起
        // 播，按行序走 BearyEntranceConfig（只前 6 行、步进递减、
        // fast 时长、总封顶 0.25s）；同模式切月/切周 staggerEntrance
        // 为 false，新格直显。复用格子仍不重播（isNewButton 分支）。
        var rowIndex = 0
        var index = 0
        while index < days.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.distribution = .fillEqually
            for _ in 0..<7 {
                if index < days.count {
                    let day = days[index]
                    let isNewButton = buttonByKey[day.key] == nil
                    let button: BearyCalendarDayButton
                    if reuseButtons, let reused = buttonByKey[day.key] {
                        button = reused
                        button.alpha = 1
                        button.transform = .identity
                    } else if reuseButtons {
                        // 注意：不用 (type: .system)——UIButton 的 type 初始化会绕过子类的
                        // init(frame:) 自定义搭建（已知坑），frame 初始化才是 custom 型且必走搭建。
                        button = BearyCalendarDayButton(frame: .zero)
                        button.addTarget(self, action: #selector(didTapDay(_:)), for: .touchUpInside)
                        button.bearyAddPressFeedback()
                        buttonByKey[day.key] = button
                    } else {
                        button = BearyCalendarDayButton(frame: .zero)
                    }
                    button.usesWeekInk = mode == .week
                    button.drawsOwnSelectionRing = !reuseButtons
                    button.configure(day: day)
                    button.emphasize(filterDays)
                    button.removeFromSuperview()
                    row.addArrangedSubview(button)
                    if reuseButtons {
                        dayButtons.append(button)
                    }
                    if staggerEnabled && isNewButton && !weekKeys.contains(day.key),
                       BearyEntranceConfig.shouldStagger(for: .firstLoad, order: rowIndex) {
                        button.alpha = 0
                        button.transform = CGAffineTransform(translationX: 0, y: 6)
                        UIView.animate(withDuration: BearyEntranceConfig.duration,
                                       delay: BearyEntranceConfig.delay(for: .firstLoad, order: rowIndex),
                                       options: .curveEaseOut, animations: {
                            button.alpha = 1
                            button.transform = .identity
                        }, completion: nil)
                    }
                    index += 1
                } else {
                    let spacer = UIView()
                    row.addArrangedSubview(spacer)
                }
            }
            stack.addArrangedSubview(row)
            rowIndex += 1
        }
    }

    @objc private func didTapToggle() {
        onToggleView?()
    }

    /// 展开/收起钮箭头方向：周视图朝下（点开展开整月）、月视图朝上（点回收起回周条）。
    /// 资产库只有 icon_chevron_down，月视图用 180° 旋转指向上；读屏文案走既有的
    /// timeline.hint.* key（旧拖拽提示已无引用，值随本支改成按钮口径）。
    private func updateToggleChevron() {
        let expanded = currentMode == .month
        if BearyMotion.animated(true), toggleButton.window != nil {
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                self.toggleButton.imageView?.transform = expanded ? CGAffineTransform(rotationAngle: .pi) : .identity
            })
        } else {
            toggleButton.imageView?.transform = expanded ? CGAffineTransform(rotationAngle: .pi) : .identity
        }
        toggleButton.accessibilityLabel = NSLocalizedString(expanded ? "timeline.hint.collapse_month" : "timeline.hint.expand_week", comment: "")
    }

    @objc private func didTapToday() {
        onGoToday?()
    }

    /// 横滑切周/切月（跟手 1:1）。
    /// 手指横向拖动时新旧两月同时可见、像翻页；松手按进度（过半切、
    /// 没过弹回）或同向甩速（≥600pt/s）落点，与详情页右滑返回同款规则。
    /// 纵向拖拽展开/收起已随按钮化去掉（见 toggleButton）：竖向拖动
    /// 不再展开/收起，只算列表滚动。横竖方向在 .changed 里锁定，互不干扰。
    @objc private func handleCalendarPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            returnTodaySnapshot?.removeFromSuperview()
            invalidateHorizontalDrag()
            guard window != nil, !isHidden, !dayButtons.isEmpty, gridViewport.bounds.width > 0 else { return }
            horizontalDragWidth = gridViewport.bounds.width
            horizontalDragState = .pending
        case .changed:
            guard horizontalDragState != .idle, horizontalDragState != .settling else { return }
            let translation = gesture.translation(in: self)
            if horizontalDragState == .pending {
                guard abs(translation.x) > abs(translation.y) else { return }
                if UIAccessibility.isReduceMotionEnabled {
                    horizontalDragState = .reduceMotion
                }
            }
            updateHorizontalDrag(translationX: translation.x)
        case .ended:
            guard horizontalDragState != .idle, horizontalDragState != .settling else { return }
            endHorizontalDrag(translationX: gesture.translation(in: self).x, velocityX: gesture.velocity(in: self).x)
        case .cancelled, .failed:
            if case let .dragging(direction) = horizontalDragState, gridViewport.bounds.width == horizontalDragWidth {
                cancelHorizontalDrag(direction: direction)
            } else if horizontalDragState != .settling {
                invalidateHorizontalDrag()
            }
        default:
            break
        }
    }

    /// 首次横滑和越过原点共用准入。拒绝时同步撤下旧栈，反复同向移动不重建。
    private func updateHorizontalDrag(translationX: CGFloat) {
        let width = gridViewport.bounds.width
        guard width > 0, width == horizontalDragWidth else {
            invalidateHorizontalDrag()
            return
        }
        let dx = max(-width, min(width, translationX))
        if horizontalDragState == .reduceMotion {
            horizontalDragOffset = dx
            return
        }
        if dx != 0 {
            let direction = dx < 0 ? 1 : -1
            if horizontalDragState == .blocked(direction) { return }
            if horizontalDragState != .dragging(direction) {
                let generation = horizontalDragGeneration
                let days = onPreviewStepDays?(direction)
                guard generation == horizontalDragGeneration else { return }
                guard let days, !days.isEmpty else {
                    resetHorizontalDragVisuals()
                    horizontalDragState = .blocked(direction)
                    return
                }
                buildGridRows(days: days, mode: currentMode, weekKeys: [], into: incomingGridStack, reuseButtons: false)
                horizontalDragState = .dragging(direction)
                incomingGridStack.isHidden = false
            }
        }
        guard case let .dragging(direction) = horizontalDragState else { return }
        horizontalDragOffset = dx
        gridStack.transform = CGAffineTransform(translationX: dx, y: 0)
        incomingGridStack.transform = CGAffineTransform(translationX: dx + CGFloat(direction) * width, y: 0)
    }

    /// 末帧回零或跨向尚未准入的一侧，不用上一次 changed 的预览提交。
    private func endHorizontalDrag(translationX: CGFloat, velocityX: CGFloat) {
        let width = gridViewport.bounds.width
        let dx = horizontalDragOffset
        guard width > 0, width == horizontalDragWidth, dx != 0, translationX != 0, (dx < 0) == (translationX < 0) else {
            invalidateHorizontalDrag()
            return
        }
        if horizontalDragState == .reduceMotion {
            invalidateHorizontalDrag()
            if abs(dx) >= calendarDragThreshold {
                onStepCalendar?(dx < 0 ? 1 : -1)
            }
            return
        }
        guard case let .dragging(direction) = horizontalDragState else {
            invalidateHorizontalDrag()
            return
        }
        let progress = abs(dx) / width
        let flicked = abs(velocityX) >= calendarDragFlickVelocity && (velocityX < 0) == (direction > 0)
        if progress > horizontalStepCommitProgress || flicked {
            commitHorizontalDrag(direction: direction)
        } else {
            cancelHorizontalDrag(direction: direction)
        }
    }

    /// 只让当前代次的完整动画提交一次。先收回预览再同步翻页，避免覆盖回调里的新手势。
    private func commitHorizontalDrag(direction: Int) {
        let width = horizontalDragWidth
        horizontalDragState = .settling
        let generation = horizontalDragGeneration
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.gridStack.transform = CGAffineTransform(translationX: -CGFloat(direction) * width, y: 0)
            self.incomingGridStack.transform = .identity
        }, completion: { [weak self] finished in
            guard let self, self.horizontalDragGeneration == generation else { return }
            self.invalidateHorizontalDrag()
            guard finished, self.gridViewport.bounds.width == width else { return }
            self.onStepCalendar?(direction)
            // 提交后 VC 已同步重建网格，清掉滑入时可能起的错峰动画。
            for button in self.dayButtons {
                button.layer.removeAllAnimations()
                button.alpha = 1
                button.transform = .identity
            }
        })
    }

    private func cancelHorizontalDrag(direction: Int) {
        horizontalDragState = .settling
        let generation = horizontalDragGeneration
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.gridStack.transform = .identity
            self.incomingGridStack.transform = CGAffineTransform(translationX: CGFloat(direction) * self.horizontalDragWidth, y: 0)
        }, completion: { [weak self] _ in
            guard let self, self.horizontalDragGeneration == generation else { return }
            self.invalidateHorizontalDrag()
        })
    }

    /// 撤销手势及收尾动画。后续 changed / ended 必须等新的 began 才能生效。
    func invalidateHorizontalDrag() {
        guard horizontalDragState != .idle else { return }
        horizontalDragGeneration += 1
        horizontalDragState = .idle
        horizontalDragWidth = 0
        resetHorizontalDragVisuals()
    }

    /// 跟手视口复位：两栈回正、incoming 藏起并清行（临时按钮拖拽结束即丢）。
    /// 先清掉两栈在途的 transform 动画（新拖拽中途抓住收尾动画时，
    /// 直接改模型值会被在途动画的 presentation 层顶掉一帧）。
    private func resetHorizontalDragVisuals() {
        gridStack.layer.removeAllAnimations()
        incomingGridStack.layer.removeAllAnimations()
        gridStack.transform = .identity
        incomingGridStack.transform = .identity
        incomingGridStack.isHidden = true
        for row in incomingGridStack.arrangedSubviews {
            incomingGridStack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        horizontalDragOffset = 0
    }

    // MARK: - UIGestureRecognizerDelegate（日历拖拽）

    /// 拖拽开始守卫：标题行有点按入口（选日期/展开），横滑不从这里开始。
    /// 只认横向为主的拖动（切周/切月不依赖表位置，横向拖动也不滚动列表）；
    /// 纵向为主的拖动属于列表滚动，不从这里开始（展开/收起已走按钮）。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === calendarPan else { return true }
        let location = pan.location(in: self)
        let titleFrame = titleRow.convert(titleRow.bounds, to: self)
        if titleFrame.contains(location) { return false }
        if !narrowFilterRow.isHidden, narrowFilterRow.convert(narrowFilterRow.bounds, to: self).contains(location) { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    /// 与列表滚动并行：横滑跟踪不抢滚动。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return gestureRecognizer === calendarPan
    }

    /// 点年月标题：出选择日期弹窗（VC 呈现并处理落点）。
    @objc private func didTapTitleDate() {
        onTapTitleDate?()
    }

    @objc private func didTapDay(_ sender: BearyCalendarDayButton) {
        guard let day = sender.dayValue else { return }
        // 5-22 第二道守卫：跨月占位格即使上层 isEnabled 漏算仍不可点，
        // 此处直接返回，不进 selectDay。
        guard !day.isOffMonth else { return }
        returnTodaySnapshot?.removeFromSuperview()
        onSelectDay?(day)
    }
}
