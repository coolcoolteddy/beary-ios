import UIKit

// ===== beary 原生时间线页（含写作日历卡）=====
// 对照源（以 worker.js 为准，网页版 beary.html 与设计稿 layout_rest.html 为形态对照）：
// - 列表：GET /beary/api/entries?scope=timeline&limit=12（首屏；秒开批：
//   首拉改为 12 条，对齐广场 firstPageLimit=12；后续分页仍 limit=20），
//   游标 before=created_at（毫秒）+ before_id=entry.id；服务端排序 created_at DESC, id DESC；
//   响应含 entries、trash_count、tl_counts{total, priv, pub, next_pub}；单条 is_public = now >= publish_at。
//   首屏另带 slim=1（后端 patch 未上线前服务端忽略该参数、回包不变；上线后仅裁
//   卡片不渲染的死字段 author_cover/recipient_*/publish_pending_until，计数 likeCount、
//   回应 emotes、引用 quote、图片 images+imgDims 等卡片渲染字段一律保留，首帧不缺块、不补布局）。
// - 日历：GET /beary/api/calendar?month=YYYY-MM（仅本人、需登录），按 created_at 北京日界
//   聚合 days{日: {pub, priv}} + month_total + streak（今天没写则从昨天往前连续计数）。
// - 当日：GET /beary/api/entries?scope=timeline&date=YYYY-MM-DD（同为北京日界过滤），
//   请求 limit=200（网页 loadCalDay 口径）；服务端 worker.js 实测 clamp 到 50，
//   日限 10 篇/天，故 50 已兜底，传 200 只是与网页请求口径对齐。
// 约束：部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写；
// BearyAPI.swift 一律不动：日历与当日两个方法以 extension 形式放在本文件内，走既有的
// BearyAPI.request 通用请求（URLSession.shared 共享 cookie，401 走 onUnauthorized 通知，
// 回调不在主线程，碰 UI 一律 DispatchQueue.main.async）；颜色只用 BearyColors，
// 不新增玻璃效果，不用 SF Symbol（图标一律 BearyIconImages + 既有 icon_* 资产），
// 无 force unwrap、无裸 id 变量名。本文件不接线：容器（SceneDelegate 侧）负责实例化、
// 设三个回调、做 600 居中列（宽 >=821 时）与底栏分段器/FAB 的避让（表底 inset 已留 90）。

// MARK: - 日历接口模型（BearyAPI.request + convertFromSnakeCase 解码）

struct BearyCalendarDayCount: Codable {
    var pub: Int?
    var priv: Int?
}

struct BearyCalendarMonthResponse: Codable {
    var month: String?
    var days: [String: BearyCalendarDayCount]?
    var monthTotal: Int?
    var streak: Int?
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
        request("/beary/api/entries", query: query, completion: completion)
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
        request("/beary/api/entries", query: query, completion: completion)
    }
}

// MARK: - 日历几何标记（网页 calMarksHtml 口径，原样移植）

enum BearyCalendarMarkColor {
    case published
    case unpublished

    var uiColor: UIColor {
        switch self {
        case .published: return BearyColors.orange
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
    /// 时间线改版 v14：几何编码整段删除——圆点数与每天篇数一一对应，
    /// 两色：公开橙、私密蓝。
    /// 顺序：公开 → 私密；单日总共最多 5 点
    /// （格宽约 41pt，5 点 × 6pt + 间距刚好放下；超 5 篇的日子只画前 5 点，
    /// 篇数仍以当日面板标题为准）。
    static func marks(published: Int, unpublished: Int) -> [BearyCalendarMark] {
        var out: [BearyCalendarMark] = []
        for _ in 0..<max(published, 0) { out.append(BearyCalendarMark(kind: .dot, color: .published, size: 6)) }
        for _ in 0..<max(unpublished, 0) { out.append(BearyCalendarMark(kind: .dot, color: .unpublished, size: 6)) }
        return Array(out.prefix(5))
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

struct BearyCalendarDay {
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

// MARK: - 日历格子按钮（数字圆 30 + 标记行 13，格高 50，网页 .cal-d 口径）

final class BearyCalendarDayButton: UIButton {
    private let numberLabel = UILabel()
    private let markView = BearyCalendarMarkView()
    private(set) var dayValue: BearyCalendarDay?

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 黑圈根因之二：见 configure 注释。数字 label 同样显式非不透明，
        // 避免 nil/.clear 背景在不透明图层上被画成黑底。
        numberLabel.isOpaque = false
        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.textAlignment = .center
        // 8-3 例外：日历格数字钉在 30pt 圆 / 50pt 格里，缩放会撑破格几何，不缩放。
        numberLabel.font = UIFont.systemFont(ofSize: 15)
        markView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(numberLabel)
        addSubview(markView)
        NSLayoutConstraint.activate([
            numberLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            numberLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            numberLabel.widthAnchor.constraint(equalToConstant: 30),
            numberLabel.heightAnchor.constraint(equalToConstant: 30),
            markView.topAnchor.constraint(equalTo: numberLabel.bottomAnchor, constant: 1),
            markView.centerXAnchor.constraint(equalTo: centerXAnchor),
            markView.heightAnchor.constraint(equalToConstant: 13),
            // P1-9：标记行宽上限 = 本格宽（fillEqually 均分后的格宽，随屏宽走，
            // 不写死 pt 值，避免窄屏 320 下 37pt 格被 42pt+ 双状态标记撑出、
            // 宽屏下又无谓裁剪）；超宽部分由 markView 居中裁剪消化。
            markView.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
            // 审计-时间线：320pt 下格宽约 41.1pt（(320-32)/7），小于 44pt 热区标准，为已知局限；只加注释，不改数值。
            heightAnchor.constraint(equalToConstant: 50),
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

    func configure(day: BearyCalendarDay) {
        dayValue = day
        numberLabel.text = "\(day.day)"
        // F3：格子补网页 aria 口径无障碍文案（空日“无日记”）。
        // P2：跨月占位格文案与视觉一致——视觉侧占位格标记被清（marks=[],
        // 见下）、选中态被 isOffMonth 分支压掉、且 isEnabled=false，
        // 故文案不得报篇数（即使该日邻月本身有篇，当前占位格也未呈现）。
        // 审计-时间线：三态区分——未加载/失败不再谎报“无日记”（重试入口在失败悬浮条与统计行，不在本格）；
        // 占位格报“非本月”，不报篇数；今天/已选中补 trait 与 label 后缀。
        if day.isOffMonth {
            accessibilityLabel = "\(day.month)月\(day.day)日，非本月"
        } else if !day.dataLoaded {
            accessibilityLabel = day.dataFailed ? "\(day.month)月\(day.day)日，日历加载失败" : "\(day.month)月\(day.day)日，加载中"
        } else if day.published + day.unpublished > 0 {
            accessibilityLabel = String(format: NSLocalizedString("timeline.day.accessibility", comment: ""), day.month, day.day, day.published + day.unpublished)
        } else {
            accessibilityLabel = "\(day.month)月\(day.day)日，无日记"
        }
        var dayTraits: UIAccessibilityTraits = [.button]
        if day.isSelected { dayTraits.insert(.selected) }
        accessibilityTraits = dayTraits
        if day.isToday { accessibilityLabel = (accessibilityLabel ?? "") + "，今天" }
        if day.isSelected { accessibilityLabel = (accessibilityLabel ?? "") + "，已选中" }
        markView.marks = day.isOffMonth ? [] : BearyCalendarMarks.marks(published: day.published, unpublished: day.unpublished)
        // 标记行背景每格都显式清透明（init 已设，此处防复用残留）。
        markView.backgroundColor = .clear
        isEnabled = day.isEnabled
        numberLabel.layer.cornerRadius = 15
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
            numberLabel.font = UIFont.systemFont(ofSize: 15)
            numberLabel.backgroundColor = .clear
        } else if day.isSelected {
            // 时间线改版 v14：选中日改橙色描边圆圈（墨底白字废止）。
            numberLabel.textColor = BearyColors.deepOrangeText
            numberLabel.font = UIFont.boldSystemFont(ofSize: 15)
            numberLabel.backgroundColor = .clear
            numberLabel.layer.borderWidth = 1.5
            // H-02：选中环描边走 deepOrangeText（橙描边白底仅 2.2:1）。
            numberLabel.layer.bearyDynamicBorderColor = BearyColors.deepOrangeText
        } else if day.isToday {
            // 今天（未选中）只橙字、不描边，与选中日的橙圈区分。
            numberLabel.textColor = BearyColors.deepOrangeText
            numberLabel.font = BearyDynamicType.smallActionFont()
            numberLabel.backgroundColor = .clear
        } else if !day.isEnabled {
            numberLabel.textColor = BearyCalendarDayButton.disabledTextColor
            numberLabel.font = UIFont.systemFont(ofSize: 15)
            numberLabel.backgroundColor = .clear
        } else {
            numberLabel.textColor = BearyColors.ink
            numberLabel.font = UIFont.systemFont(ofSize: 15)
            numberLabel.backgroundColor = .clear
        }
    }
}

/// 年月标题里的数字把手（时间线改版 v14）：年份数字与月份数字各一个，
/// 点按聚焦（橙字）后按上下方向键调整（上 +1、下 -1）。长按拖动的
/// 手势由卡片挂在 label 上，不在本类里。
final class BearyCalendarTitleNumberLabel: UILabel {
    var onStep: ((Int) -> Void)?
    /// 聚焦/亮起态：橙字；平时墨字。长按 0.4 秒亮起与点按聚焦共用本态。
    var isTitleFocused: Bool = false {
        didSet {
            textColor = isTitleFocused ? BearyColors.deepOrangeText : BearyColors.ink
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        [
            UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(stepUp)),
            UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(stepDown)),
        ]
    }

    @objc private func stepUp() { onStep?(1) }
    @objc private func stepDown() { onStep?(-1) }
}

// MARK: - 日历卡（网页 .cal-card：边框 1 line、圆角 14、padding 16、底色 bg（与页面背景同色））

final class BearyCalendarCardView: UIView, UIGestureRecognizerDelegate {
    enum ViewMode {
        case week
        case month
    }

    var onSelectDay: ((BearyCalendarDay) -> Void)?
    var onToggleView: (() -> Void)?
    /// 周/月内前后步进（左滑 +1、右滑 -1；周模式 ±7 天、月模式 ±1 月，VC 内换算）。
    var onStepCalendar: ((Int) -> Void)?
    var onGoToday: (() -> Void)?
    /// 年月数字把手步进（VC 内换算：年 ±1 年、月 ±1 月跨年）。
    var onStepYear: ((Int) -> Void)?
    var onStepMonth: ((Int) -> Void)?
    /// R15-L1：日历失败重试入口（卡内行，见 setLoadFailed）。旧口径在统计行
    /// 与顶部悬浮条各放一处，本支收掉两处、只留卡内一处。
    var onRetry: (() -> Void)?

    private let yearNumberLabel = BearyCalendarTitleNumberLabel()
    private let monthNumberLabel = BearyCalendarTitleNumberLabel()
    private let titleTextStack = UIStackView()
    private let titleRow = UIStackView()
    private let todayButton = BearyHit44Button(type: .system)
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
    /// 本次拖拽是否已锁定为横向（横向即切周/切月的手势）。
    private var calendarPanLockedHorizontal = false
    /// 跟手横滑阈值（28pt）：减动效时松手按它离散提交；列表滚动的小抖动不误触。
    private let calendarDragThreshold: CGFloat = 28
    /// 快速甩动的速度门（600pt/s）：横滑同向甩动即切页。
    private let calendarDragFlickVelocity: CGFloat = 600
    /// 年月长按拖动的锚点 y（手势起始触点）与已消耗量（30pt 一步，步进后扣掉）。
    private var titleDragAnchorY: CGFloat = 0
    private var titleDragConsumedY: CGFloat = 0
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
    /// 跟手横滑状态：idle / 跟手中 / 此方向不可翻 / 减动效离散模式。
    private enum HorizontalDragState {
        case idle
        case dragging
        case blocked
        case reduceMotion
    }
    private var horizontalDragState: HorizontalDragState = .idle
    /// 跟手横滑方向（+1 下一周/月、-1 上一周/月）与当前位移（已夹取到一页宽内）。
    private var horizontalDragDirection: Int = 0
    private var horizontalDragOffset: CGFloat = 0
    /// 跟手收尾动画代次：新拖拽开始即 +1，在途收尾动画的 completion
    /// 代次对不上即作废，不再提交翻页。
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
        yearNumberLabel.isUserInteractionEnabled = true
        yearNumberLabel.accessibilityHint = NSLocalizedString("timeline.handle.adjust_hint", comment: "")
        monthNumberLabel.translatesAutoresizingMaskIntoConstraints = false
        monthNumberLabel.font = BearyDynamicType.cardTitleFont()
        monthNumberLabel.adjustsFontForContentSizeCategory = true
        monthNumberLabel.textColor = BearyColors.ink
        monthNumberLabel.isUserInteractionEnabled = true
        monthNumberLabel.accessibilityHint = NSLocalizedString("timeline.handle.adjust_hint", comment: "")
        let yearSuffixLabel = UILabel()
        yearSuffixLabel.translatesAutoresizingMaskIntoConstraints = false
        yearSuffixLabel.font = BearyDynamicType.cardTitleFont()
        yearSuffixLabel.adjustsFontForContentSizeCategory = true
        yearSuffixLabel.textColor = BearyColors.ink
        yearSuffixLabel.text = NSLocalizedString("timeline.title.year_suffix", comment: "")
        let monthSuffixLabel = UILabel()
        monthSuffixLabel.translatesAutoresizingMaskIntoConstraints = false
        monthSuffixLabel.font = BearyDynamicType.cardTitleFont()
        monthSuffixLabel.adjustsFontForContentSizeCategory = true
        monthSuffixLabel.textColor = BearyColors.ink
        monthSuffixLabel.text = NSLocalizedString("timeline.title.month_suffix", comment: "")
        titleTextStack.translatesAutoresizingMaskIntoConstraints = false
        titleTextStack.axis = .horizontal
        titleTextStack.alignment = .center
        titleTextStack.spacing = 2 // beary-lint: allow
        titleTextStack.addArrangedSubview(yearNumberLabel)
        titleTextStack.addArrangedSubview(yearSuffixLabel)
        titleTextStack.addArrangedSubview(monthNumberLabel)
        titleTextStack.addArrangedSubview(monthSuffixLabel)
        // 年月把手手势：点按聚焦（方向键调整）、长按 0.4 秒亮起后上下拖动
        // （30pt 一步）；点按须等长按失败，免得一次长按拖动又聚焦。
        let yearTap = UITapGestureRecognizer(target: self, action: #selector(didTapYearNumber))
        let yearLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleYearLongPress(_:)))
        yearLongPress.minimumPressDuration = 0.4
        yearLongPress.allowableMovement = .greatestFiniteMagnitude
        yearTap.require(toFail: yearLongPress)
        yearNumberLabel.addGestureRecognizer(yearTap)
        yearNumberLabel.addGestureRecognizer(yearLongPress)
        yearNumberLabel.onStep = { [weak self] delta in self?.onStepYear?(delta) }
        let monthTap = UITapGestureRecognizer(target: self, action: #selector(didTapMonthNumber))
        let monthLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleMonthLongPress(_:)))
        monthLongPress.minimumPressDuration = 0.4
        monthLongPress.allowableMovement = .greatestFiniteMagnitude
        monthTap.require(toFail: monthLongPress)
        monthNumberLabel.addGestureRecognizer(monthTap)
        monthNumberLabel.addGestureRecognizer(monthLongPress)
        monthNumberLabel.onStep = { [weak self] delta in self?.onStepMonth?(delta) }

        // “回到今天”小药丸：surface2 底、圆角 14、高 28，默认隐藏；
        // 显隐只由 VC 的 setTodayButtonVisible 控制（选中日非今天时浮现）。
        let todayButtonHeight: CGFloat = 28
        todayButton.translatesAutoresizingMaskIntoConstraints = false
        todayButton.backgroundColor = BearyColors.surface2
        todayButton.layer.cornerRadius = todayButtonHeight / 2
        todayButton.titleLabel?.font = BearyDynamicType.smallBoldFont()
        todayButton.titleLabel?.adjustsFontForContentSizeCategory = true
        todayButton.setTitleColor(BearyColors.ink, for: .normal)
        todayButton.setTitle(NSLocalizedString("timeline.today_button", comment: ""), for: .normal)
        todayButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: BearySpace.md)
        todayButton.accessibilityLabel = NSLocalizedString("timeline.today_button", comment: "")
        todayButton.addTarget(self, action: #selector(didTapToday), for: .touchUpInside)
        todayButton.bearyAddPressFeedback()
        todayButton.isHidden = true
        todayButton.alpha = 0

        // 展开/收起钮：官方包 icon_chevron_down 16pt 灰（设置页同款），点按走
        // 已有的 onToggleView（VC 的 toggleCalendarView）；箭头初态朝下（周视图），
        // render 时按模式刷方向。
        toggleButton.translatesAutoresizingMaskIntoConstraints = false
        toggleButton.setImage(BearyIconImages.image(named: "icon_chevron_down", pointSize: 16), for: .normal)
        toggleButton.tintColor = BearyColors.gray
        toggleButton.imageView?.contentMode = .scaleAspectFit
        toggleButton.accessibilityLabel = NSLocalizedString("timeline.hint.expand_week", comment: "")
        toggleButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        toggleButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        toggleButton.addTarget(self, action: #selector(didTapToggle), for: .touchUpInside)
        toggleButton.bearyAddPressFeedback()

        titleRow.translatesAutoresizingMaskIntoConstraints = false
        titleRow.axis = .horizontal
        titleRow.alignment = .center
        let titleSpacer = UIView()
        titleSpacer.translatesAutoresizingMaskIntoConstraints = false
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
        titleRow.addArrangedSubview(titleSpacer)
        titleRow.addArrangedSubview(todayButton)

        // 星期头行按 locale 取首日重排（#2092 同口径，不写死周一）：
        // veryShortWeekdaySymbols 本就是周日起排，按 firstWeekday 旋转；
        // 取不到 7 个符号时回落中文周一起始（不裸奔）。
        let weekdayRow = UIStackView()
        weekdayRow.translatesAutoresizingMaskIntoConstraints = false
        weekdayRow.axis = .horizontal
        weekdayRow.distribution = .fillEqually
        let symbols = Calendar.current.veryShortWeekdaySymbols
        let weekdayNames: [String] = symbols.count == 7 ? symbols : [NSLocalizedString("timeline.weekday.sun", comment: ""), NSLocalizedString("timeline.weekday.mon", comment: ""), NSLocalizedString("timeline.weekday.tue", comment: ""), NSLocalizedString("timeline.weekday.wed", comment: ""), NSLocalizedString("timeline.weekday.thu", comment: ""), NSLocalizedString("timeline.weekday.fri", comment: ""), NSLocalizedString("timeline.weekday.sat", comment: "")]
        let firstWeekday = BearyBeijingDay.localeFirstWeekday
        for offset in 0..<7 {
            let label = UILabel()
            label.text = weekdayNames[(firstWeekday - 1 + offset) % 7]
            // N2/M5：星期单字改走语义入口、跟随系统字号（8-3 例外已废止）。
            label.font = BearyDynamicType.captionFont()
            label.adjustsFontForContentSizeCategory = true
            label.textColor = BearyColors.gray
            label.textAlignment = .center
            weekdayRow.addArrangedSubview(label)
        }

        gridStack.translatesAutoresizingMaskIntoConstraints = false
        gridStack.axis = .vertical
        // 跟手横滑视口：两栈同框、同尺寸叠放，横滑时各移动 transform；
        // 视口裁剪，滑出的一边不画到卡外。incoming 平时隐藏、不占位。
        gridViewport.translatesAutoresizingMaskIntoConstraints = false
        gridViewport.clipsToBounds = true
        incomingGridStack.translatesAutoresizingMaskIntoConstraints = false
        incomingGridStack.axis = .vertical
        incomingGridStack.isHidden = true
        gridViewport.addSubview(gridStack)
        gridViewport.addSubview(incomingGridStack)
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

        let outer = UIStackView(arrangedSubviews: [titleRow, weekdayRow, gridViewport])
        outer.translatesAutoresizingMaskIntoConstraints = false
        outer.axis = .vertical
        outer.spacing = 0
        outer.setCustomSpacing(8, after: titleRow)
        outer.setCustomSpacing(BearySpace.sm, after: weekdayRow)
        outer.setCustomSpacing(8, after: gridViewport)
        addSubview(outer)
        NSLayoutConstraint.activate([
            outer.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.lg),
            outer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.lg),
            outer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.lg),
            outer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.lg),
            todayButton.heightAnchor.constraint(equalToConstant: todayButtonHeight),
        ])

        // 横滑切周/切月走跟手拖拽识别器（calendarPan，见 handleCalendarPan）：
        // 轻扫识别器是离散触发、手指离开后才换页；跟手要 1:1 全程驱动，
        // 不能再由轻扫认，故轻扫识别器不再装，只留 calendarPan 这一路。
        // 纵向拖拽展开/收起已随按钮化去掉（见 toggleButton），竖向拖动
        // 只算列表滚动。
        addGestureRecognizer(calendarPan)

        // R15-L1：失败行挂在网格下方（卡内最后一行），默认隐藏、不占位；
        // 显隐只由 setLoadFailed 改，render 的格子签名不管它。
        calendarFailedLabel.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedLabel.font = BearyDynamicType.secondaryFont()
        calendarFailedLabel.adjustsFontForContentSizeCategory = true
        calendarFailedLabel.textColor = BearyColors.gray
        calendarFailedLabel.text = "日历加载失败"
        calendarFailedLabel.setContentHuggingPriority(.required, for: .horizontal)
        calendarFailedRetryButton.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedRetryButton.addTarget(self, action: #selector(didTapCalendarRetry), for: .touchUpInside)
        calendarFailedRetryButton.bearyAddPressFeedback()
        calendarFailedRetryButton.accessibilityLabel = "日历加载失败，重试"
        calendarFailedRow.translatesAutoresizingMaskIntoConstraints = false
        calendarFailedRow.axis = .horizontal
        calendarFailedRow.spacing = 8
        calendarFailedRow.alignment = .center
        calendarFailedRow.addArrangedSubview(calendarFailedLabel)
        calendarFailedRow.addArrangedSubview(calendarFailedRetryButton)
        calendarFailedRow.addArrangedSubview(UIView())
        calendarFailedRow.isHidden = true
        outer.addArrangedSubview(calendarFailedRow)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 年月标题只在值变化时更新：同月内切日期标题值不变时不重复赋值、
    /// 不重排；fadeTitleForDaySwitch 只在标题真变了时才淡入，同值切日期
    /// 不再先置 0 再淡回（即此前“标题闪一下”的来源）。
    private var titleChangedSinceSet = false

    /// 年月标题常驻（周/月视图同一块日历，标题只写年月）：年份与月份
    /// 数字分开设值（各是独立的长按把手），值不变时不重复赋值。
    func setYearMonth(year: Int, month: Int) {
        let yearText = "\(year)"
        let monthText = "\(month)"
        guard yearNumberLabel.text != yearText || monthNumberLabel.text != monthText else {
            titleChangedSinceSet = false
            return
        }
        yearNumberLabel.text = yearText
        monthNumberLabel.text = monthText
        yearNumberLabel.accessibilityLabel = String(format: NSLocalizedString("timeline.handle.year_accessibility", comment: ""), year)
        monthNumberLabel.accessibilityLabel = String(format: NSLocalizedString("timeline.handle.month_accessibility", comment: ""), month)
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

    /// “回到今天”小药丸显隐（VC 在每次 renderCalendar 末尾重算）：
    /// 浮现淡入＋回弹缩放（0.35s、阻尼 0.7）、隐藏淡出后才 isHidden
    /// （栈内不占位）；减动效直设终值。重复调用同态时直接返回，不重播。
    func setTodayButtonVisible(_ visible: Bool) {
        if visible {
            guard todayButton.isHidden || todayButton.alpha < 1 else { return }
            todayButton.isHidden = false
            if UIAccessibility.isReduceMotionEnabled {
                todayButton.alpha = 1
                todayButton.transform = .identity
            } else {
                todayButton.alpha = 0
                todayButton.transform = CGAffineTransform(scaleX: 0.85, y: 0.85)
                UIView.animate(withDuration: BearyMotion.screen, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0.5, options: [.beginFromCurrentState], animations: {
                    self.todayButton.alpha = 1
                    self.todayButton.transform = .identity
                }, completion: nil)
            }
        } else {
            guard !todayButton.isHidden else { return }
            if UIAccessibility.isReduceMotionEnabled {
                todayButton.alpha = 0
                todayButton.isHidden = true
            } else {
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    self.todayButton.alpha = 0
                    self.todayButton.transform = CGAffineTransform(scaleX: 0.9, y: 0.9)
                }, completion: { _ in
                    self.todayButton.isHidden = true
                    self.todayButton.transform = .identity
                })
            }
        }
    }

    /// R15-L1：日历失败行显隐（任一可视月份失败即显，见 VC
    /// updateStatsLine；成功/切走即藏）。返回是否真的改了显隐——VC 据此
    /// 决定要不要重算表头高度（行高约 20pt，显隐即表头高度变化）。
    /// r17-C1：文案三态由调用方按失败/缓存组合传入（无数据「日历加载失败」、
    /// 有旧快照「显示的是上次的数据」、只到一部分「只加载了一部分」）；
    /// 文案只在显行时写，藏行时不动（下次显时再写）。
    @discardableResult
    func setLoadFailed(_ failed: Bool, text: String = "日历加载失败") -> Bool {
        let shouldHide = !failed
        if failed {
            calendarFailedLabel.text = text
            calendarFailedRetryButton.accessibilityLabel = text + "，重试"
        }
        guard calendarFailedRow.isHidden != shouldHide else { return false }
        calendarFailedRow.isHidden = shouldHide
        return true
    }

    @objc private func didTapCalendarRetry() {
        onRetry?()
    }

    /// weekKeys：月视图入场错峰时要跳过的本周日期 key（网页 calStaggerMonthCells
    /// 口径：本周格子不加 .cal-in）。周视图下本参数无用。
    func render(days: [BearyCalendarDay], mode: ViewMode, weekKeys: Set<String> = []) {
        currentMode = mode
        updateToggleChevron()
        // 审计-时间线：月份回包增量——格子签名不变时不重建网格行（复用格子不重播错峰）；
        // 签名含 key/跨月/未来/今天/选中/篇数/加载态/失败态，任一变化即重建。
        let daysSignature = "\(mode)|" + days.map { "\($0.key)|\($0.isOffMonth)|\($0.isFuture)|\($0.isToday)|\($0.isSelected)|\($0.published)|\($0.unpublished)|\($0.dataLoaded)|\($0.dataFailed)" }.joined(separator: ";")
        if daysSignature == lastRenderedDaysSignature { return }
        lastRenderedDaysSignature = daysSignature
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
        buildGridRows(days: days, mode: mode, weekKeys: weekKeys, into: gridStack, reuseButtons: true)
    }

    /// 网格行构建（render 与跟手横滑的 incoming 共用）：按 days 建 7 列行
    /// 挂进指定栈，先清掉该栈旧行。reuseButtons=true 时走复用＋错峰
    /// （render 本路，钮进 buttonByKey、挂点按、复用格不重播错峰）；
    /// false 时用全新按钮（incoming 路，不进 buttonByKey、不挂点按，
    /// 不播错峰，拖拽结束即丢）。
    private func buildGridRows(days: [BearyCalendarDay], mode: ViewMode, weekKeys: Set<String>, into stack: UIStackView, reuseButtons: Bool) {
        for row in stack.arrangedSubviews {
            stack.removeArrangedSubview(row)
            row.removeFromSuperview()
        }
        let staggerEnabled = reuseButtons && !UIAccessibility.isReduceMotionEnabled
        // 本批 4b：错峰不再只限月视图——周视图切周时新格子此前静默弹出，
        // 现与月视图同口径（0.26s、每格 0.03s 错峰、封顶 0.24s、curveEaseOut；
        // 复用格子仍不重播，见下方 isNewButton 分支）。
        var staggerIndex = 0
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
                    button.configure(day: day)
                    button.removeFromSuperview()
                    row.addArrangedSubview(button)
                    if reuseButtons {
                        dayButtons.append(button)
                    }
                    if staggerEnabled && isNewButton && !weekKeys.contains(day.key) {
                        let delay = min(Double(staggerIndex) * 0.03, 0.24)
                        staggerIndex += 1
                        button.alpha = 0
                        button.transform = CGAffineTransform(translationX: 0, y: 6)
                        UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: .curveEaseOut, animations: {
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
        }
    }

    @objc private func didTapToggle() {
        resignYearMonthFocus()
        onToggleView?()
    }

    /// 展开/收起钮箭头方向：周视图朝下（点开展开整月）、月视图朝上（点回收起回周条）。
    /// 资产库只有 icon_chevron_down，月视图用 180° 旋转指向上；读屏文案走既有的
    /// timeline.hint.* key（旧拖拽提示已无引用，值随本支改成按钮口径）。
    private func updateToggleChevron() {
        let expanded = currentMode == .month
        toggleButton.imageView?.transform = expanded ? CGAffineTransform(rotationAngle: .pi) : .identity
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
            // 新拖拽开始：作废在途的收尾动画（代次失效，其 completion 不再提交），
            // 视口复位到当前月——提交尚未发生，状态仍是旧月。
            horizontalDragGeneration += 1
            calendarPanLockedHorizontal = false
            resetHorizontalDragVisuals()
            horizontalDragState = .idle
        case .changed:
            let translation = gesture.translation(in: self)
            if !calendarPanLockedHorizontal, abs(translation.x) > abs(translation.y) {
                calendarPanLockedHorizontal = true
                beginHorizontalDrag(translationX: translation.x)
            }
            if calendarPanLockedHorizontal {
                updateHorizontalDrag(translationX: translation.x)
            }
        case .ended:
            if calendarPanLockedHorizontal {
                endHorizontalDrag(velocityX: gesture.velocity(in: self).x)
                return
            }
            // 未锁定横向即竖向为主的拖动：展开/收起已走按钮，竖向拖动
            // 不再触发任何事，只算列表滚动。
            return
        case .cancelled, .failed:
            if calendarPanLockedHorizontal, horizontalDragState == .dragging {
                cancelHorizontalDrag()
            }
            horizontalDragState = .idle
        default:
            break
        }
    }

    /// 横向锁定时进入跟手：方向由首个横向位移定（左滑 +1 下一周/月、
    /// 右滑 -1 上一周/月）；减动效时不做跟手，松手按阈值离散提交。
    private func beginHorizontalDrag(translationX: CGFloat) {
        resignYearMonthFocus()
        let direction = translationX < 0 ? 1 : -1
        horizontalDragDirection = direction
        if UIAccessibility.isReduceMotionEnabled {
            horizontalDragState = .reduceMotion
            return
        }
        guard let days = onPreviewStepDays?(direction) else {
            // 此方向不可翻（已到本周/本月）：横滑不做任何事，纵向判定也不管它。
            horizontalDragState = .blocked
            return
        }
        horizontalDragState = .dragging
        buildGridRows(days: days, mode: currentMode, weekKeys: [], into: incomingGridStack, reuseButtons: false)
        incomingGridStack.isHidden = false
    }

    /// 横向跟手驱动：只动 transform。方向中途反悔（越过 0 到另一边）时
    /// 为新方向重备 incoming；位移夹取到一页宽内，不滑出第二页。
    private func updateHorizontalDrag(translationX: CGFloat) {
        let width = gridViewport.bounds.width
        guard width > 0 else { return }
        let dx = max(-width, min(width, translationX))
        horizontalDragOffset = dx
        if horizontalDragState != .dragging {
            // 减动效时方向跟随最终位移，松手按它提交；此方向不可翻时
            // （blocked），方向中途反悔到另一边时再试一次。
            if translationX != 0 {
                horizontalDragDirection = translationX < 0 ? 1 : -1
                if horizontalDragState == .blocked {
                    beginHorizontalDrag(translationX: translationX)
                }
            }
            guard horizontalDragState == .dragging else { return }
        }
        let direction = translationX < 0 ? 1 : -1
        if direction != horizontalDragDirection, translationX != 0 {
            horizontalDragDirection = direction
            if let days = onPreviewStepDays?(direction) {
                buildGridRows(days: days, mode: currentMode, weekKeys: [], into: incomingGridStack, reuseButtons: false)
            } else {
                // 反向也不可翻：卡在 0，不跟过去。
                horizontalDragOffset = 0
                gridStack.transform = .identity
                incomingGridStack.transform = CGAffineTransform(translationX: CGFloat(direction) * width, y: 0)
                return
            }
        }
        gridStack.transform = CGAffineTransform(translationX: dx, y: 0)
        // incoming 跟着走：dir +1 时从 +width 滑向 0，-1 时从 -width 滑向 0。
        incomingGridStack.transform = CGAffineTransform(translationX: dx + CGFloat(horizontalDragDirection) * width, y: 0)
    }

    /// 横滑松手落点：过半切、没过弹回；同向甩速（方向与位移一致）也算切，
    /// 反向甩是刹车，不算。减动效时无跟手，松手过 28pt 即离散提交。
    private func endHorizontalDrag(velocityX: CGFloat) {
        let state = horizontalDragState
        horizontalDragState = .idle
        switch state {
        case .idle, .blocked:
            return
        case .reduceMotion:
            guard abs(horizontalDragOffset) >= calendarDragThreshold else { return }
            onStepCalendar?(horizontalDragDirection)
        case .dragging:
            let width = gridViewport.bounds.width
            guard width > 0 else { return }
            let progress = abs(horizontalDragOffset) / width
            let flicked = abs(velocityX) >= calendarDragFlickVelocity && (velocityX < 0) == (horizontalDragDirection > 0)
            if progress > horizontalStepCommitProgress || flicked {
                commitHorizontalDrag()
            } else {
                cancelHorizontalDrag()
            }
        }
    }

    /// 横滑提交：弹簧到终点（当前网格滑出、incoming 落位），再调
    /// onStepCalendar 提交翻页；VC 同步重建网格后复位视口。
    /// 代次守卫：中途新拖拽开始即作废本次提交。
    private func commitHorizontalDrag() {
        let direction = horizontalDragDirection
        let width = gridViewport.bounds.width
        guard width > 0 else { return }
        horizontalDragGeneration += 1
        let generation = horizontalDragGeneration
        BearyMotion.springAnimate(options: [.beginFromCurrentState], animations: {
            self.gridStack.transform = CGAffineTransform(translationX: -CGFloat(direction) * width, y: 0)
            self.incomingGridStack.transform = .identity
        }, completion: { [weak self] _ in
            guard let self, self.horizontalDragGeneration == generation else { return }
            self.onStepCalendar?(direction)
            // 提交后 VC 已同步重建网格（复用钮不重播错峰）；清掉滑入时
            // 可能起的错峰动画，免得新网格又淡入一次。
            for button in self.dayButtons {
                button.layer.removeAllAnimations()
                button.alpha = 1
                button.transform = .identity
            }
            self.resetHorizontalDragVisuals()
        })
    }

    /// 横滑取消：弹簧回位后复位视口。代次守卫同提交。
    private func cancelHorizontalDrag() {
        horizontalDragGeneration += 1
        let generation = horizontalDragGeneration
        BearyMotion.springAnimate(options: [.beginFromCurrentState], animations: {
            self.gridStack.transform = .identity
            self.incomingGridStack.transform = CGAffineTransform(translationX: CGFloat(self.horizontalDragDirection) * self.gridViewport.bounds.width, y: 0)
        }, completion: { [weak self] _ in
            guard let self, self.horizontalDragGeneration == generation else { return }
            self.resetHorizontalDragVisuals()
        })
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
        horizontalDragDirection = 0
    }

    // MARK: - UIGestureRecognizerDelegate（日历拖拽）

    /// 拖拽开始守卫：标题行（年月把手）已有自己的长按拖动手势，不从这里开始。
    /// 只认横向为主的拖动（切周/切月不依赖表位置，横向拖动也不滚动列表）；
    /// 纵向为主的拖动属于列表滚动，不从这里开始（展开/收起已走按钮）。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan === calendarPan else { return true }
        let location = pan.location(in: self)
        let titleFrame = titleRow.convert(titleRow.bounds, to: self)
        if titleFrame.contains(location) { return false }
        let velocity = pan.velocity(in: self)
        return abs(velocity.x) > abs(velocity.y)
    }

    /// 与列表滚动并行：横滑跟踪不抢滚动。
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return gestureRecognizer === calendarPan
    }

    /// 年月数字点按聚焦：成为第一响应者（方向键可用）并亮起；
    /// 另一数字聚焦时先收回。切日/切视图/翻页时收回（见 didTapDay 与横滑提交）。
    @objc private func didTapYearNumber() {
        focusYearMonthLabel(yearNumberLabel)
    }

    @objc private func didTapMonthNumber() {
        focusYearMonthLabel(monthNumberLabel)
    }

    private func focusYearMonthLabel(_ label: BearyCalendarTitleNumberLabel) {
        for other in [yearNumberLabel, monthNumberLabel] where other !== label {
            other.isTitleFocused = false
            other.resignFirstResponder()
        }
        label.isTitleFocused = true
        _ = label.becomeFirstResponder()
    }

    /// 收回年月聚焦（切日/切视图/翻页时调，不改标题值）。
    func resignYearMonthFocus() {
        for label in [yearNumberLabel, monthNumberLabel] {
            label.isTitleFocused = false
            label.resignFirstResponder()
        }
    }

    /// 年月长按拖动（0.4 秒亮起后上下拖，30pt 一步）：下拖 +1、上拖 -1；
    /// 年只换年、月只换月（拖过 12 月自动跨年由 VC 的 shiftedMonth 处理）。
    @objc private func handleYearLongPress(_ gesture: UILongPressGestureRecognizer) {
        handleTitleLongPress(gesture, isYear: true)
    }

    @objc private func handleMonthLongPress(_ gesture: UILongPressGestureRecognizer) {
        handleTitleLongPress(gesture, isYear: false)
    }

    private func handleTitleLongPress(_ gesture: UILongPressGestureRecognizer, isYear: Bool) {
        let label = isYear ? yearNumberLabel : monthNumberLabel
        switch gesture.state {
        case .began:
            label.isTitleFocused = true
            titleDragAnchorY = gesture.location(in: label).y
            titleDragConsumedY = 0
        case .changed:
            let deltaY = gesture.location(in: label).y - titleDragAnchorY - titleDragConsumedY
            let steps = Int(deltaY / 30)
            guard steps != 0 else { return }
            titleDragConsumedY += CGFloat(steps) * 30
            if isYear {
                onStepYear?(steps)
            } else {
                onStepMonth?(steps)
            }
        case .ended, .cancelled, .failed:
            label.isTitleFocused = false
            titleDragAnchorY = 0
            titleDragConsumedY = 0
        default:
            break
        }
    }

    @objc private func didTapDay(_ sender: BearyCalendarDayButton) {
        guard let day = sender.dayValue else { return }
        // 5-22 第二道守卫：跨月占位格即使上层 isEnabled 漏算仍不可点，
        // 此处直接返回，不进 selectDay。
        guard !day.isOffMonth else { return }
        resignYearMonthFocus()
        onSelectDay?(day)
    }
}

// MARK: - 时间线行（网页 .tl-card：边框 1 line、圆角 14、padding 12/14；正文 16.5/1.75）

final class BearyTimelineCell: UITableViewCell {
    static let reuseIdentifier = "BearyTimelineCell"

    private let cardView = UIView()
    /// 对称分割线式（2026-10-31 Li 点头预览后施工，取代 #254 卡片式与
    /// #251 非对称分割线）：cardView 只作内容列容器，不再有卡片外框
    /// （无边线、无阴影、无圆角、底色即页面底 bg）；行间分隔只靠底缘的
    /// dividerView 横线——左右留白各 36pt 对称：左起内容列左缘 36pt
    /// （竖线轨道留出，绝不碰竖线与圆点）、右沿屏边减 36pt。
    private let dividerView: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = BearyColors.line
        v.isUserInteractionEnabled = false
        return v
    }()
    private let metaStack = UIStackView()
    private let timeLabel = UILabel()
    private let weatherLabel = UILabel()
    /// E3：天气 Lottie 覆盖层的锚图标（锚点为底行天气图标 bottomWeatherIconView；
    /// 2026-12-08 Li 定全站统一彩色动图：configure 逐行播 Lottie，不再只落点行播）。
    private var weatherIconView: UIImageView?
    private var weatherEmoteView: BearyEmoteView?
    /// 底行天气图标（展示审计 G1-06：天气从 meta 行并回底行右端；底层静态图作 Lottie 回退，上面盖彩色 Lottie 层）。
    private let bottomWeatherIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.tintColor = BearyColors.gray
        v.contentMode = .scaleAspectFit
        v.isHidden = true
        v.setContentHuggingPriority(.required, for: .horizontal)
        v.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            v.widthAnchor.constraint(equalToConstant: 14),
            v.heightAnchor.constraint(equalToConstant: 14),
        ])
        return v
    }()
    /// 底行中段吸宽 spacer（位置左、天气右；无位置时同藏、天气顶左）。
    private let bottomWeatherSpacer: UIView = {
        let v = UIView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.setContentHuggingPriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return v
    }()
    private let recipientLabel = UILabel()
    private let contentLabel = UILabel()
    /// 审计 P2-12：时间线补标题行（卡片同款 16.5 粗体、空标题不占位）。
    /// 展示审计 G1-10：与卡片一致放宽到 2 行截断（规范 v28 §九表：时间线标题 2 行截断）。
    private let titleLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.cardTitleFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.ink
        lb.numberOfLines = 2
        lb.lineBreakMode = .byTruncatingTail
        lb.isHidden = true
        return lb
    }()
    private let thumbsScrollView = UIScrollView()
    private let thumbsStack = UIStackView()
    /// 批 E 补漏（2026-10-30 定位卡片 bug）：时间线卡片此前根本没有位置行，
    /// 批 E 只做了 BearyDiaryCardCell（首页/个人页）与详情，时间线漏网——
    /// 作者在时间线看自己带定位的日记时位置行恒不出现，与字段/脱敏无关。
    /// 本组与卡片同款：官方 icon_location 13 灰 + 13 灰文案；公开篇作者本人
    /// 也只看区级，不再另附提示行；文案与脱敏全走 BearyLocationDisplay。
    private let timelineLocationIconView: UIImageView =
        BearyIconImageView.make(image: BearyLocationIcon.image(pointSize: 13))
    private let timelineLocationLabel: UILabel = {
        let lb = UILabel()
        lb.translatesAutoresizingMaskIntoConstraints = false
        lb.font = BearyDynamicType.secondaryFont()
        lb.adjustsFontForContentSizeCategory = true
        lb.textColor = BearyColors.gray
        lb.numberOfLines = 1
        lb.lineBreakMode = .byTruncatingTail
        return lb
    }()
    private lazy var timelineLocationLineRow: UIStackView = {
        // 底行＝位置左＋天气右（2026-11-11 定版）；天气图标＋文案有天气才显，
        // 无地址时地址组同藏、天气顶到左边缘；显隐由 configure／refreshTimelineLocationRow 定。
        let st = UIStackView(arrangedSubviews: [timelineLocationIconView, timelineLocationLabel, bottomWeatherSpacer, bottomWeatherIconView, weatherLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = 4
        st.alignment = .center
        return st
    }()
    private lazy var timelineLocationStack: UIStackView = {
        let st = UIStackView(arrangedSubviews: [timelineLocationLineRow])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .vertical
        st.spacing = 2
        st.isHidden = true
        return st
    }()
    /// 标签行（卡片同款：chip 高 28、圆角 14、gray 字色、无底、13pt 字；
    /// 无标签时整行隐藏、不占位）。落点 = 位置行之后、足行之前，与卡片同序。
    private lazy var timelineTagsStack: UIStackView = {
        let st = UIStackView()
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.sm
        st.alignment = .center
        return st
    }()
    /// 标签行可视高度约束（28pt）：只在有标签时启用；无标签时停用，
    /// 让 cardStack 把隐藏的整行压为 0（与卡片同款口径）。
    private lazy var timelineTagsScrollViewHeightConstraint: NSLayoutConstraint = {
        timelineTagsScrollView.heightAnchor.constraint(equalToConstant: 28)
    }()
    private lazy var timelineTagsScrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.translatesAutoresizingMaskIntoConstraints = false
        sv.showsHorizontalScrollIndicator = false
        sv.isHidden = true
        sv.addSubview(timelineTagsStack)
        NSLayoutConstraint.activate([
            timelineTagsStack.topAnchor.constraint(equalTo: sv.contentLayoutGuide.topAnchor),
            timelineTagsStack.bottomAnchor.constraint(equalTo: sv.contentLayoutGuide.bottomAnchor),
            timelineTagsStack.leadingAnchor.constraint(equalTo: sv.contentLayoutGuide.leadingAnchor),
            timelineTagsStack.trailingAnchor.constraint(equalTo: sv.contentLayoutGuide.trailingAnchor),
            timelineTagsStack.heightAnchor.constraint(equalToConstant: 28),
        ])
        return sv
    }()
    /// 置顶标识行（卡片最上方，卡片同款）：官方 icon_pin 15（模板图＋deepOrangeText tint）
    /// ＋ 12 semibold 文案“置顶”；非置顶整组隐藏，不留空行（UIStackView 自动塌掉）。
    private let pinIconView: UIImageView = {
        let v = UIImageView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.image = BearyFeedIconCache.image(named: "icon_pin", pointSize: 15)
        v.tintColor = BearyColors.deepOrangeText
        v.contentMode = .scaleAspectFit
        return v
    }()

    private let pinLabel: UILabel = {
        let l = UILabel()
        l.translatesAutoresizingMaskIntoConstraints = false
        l.font = BearyDynamicType.captionSemiboldFont()
        l.adjustsFontForContentSizeCategory = true
        l.textColor = BearyColors.deepOrangeText
        l.text = "置顶"
        return l
    }()

    private lazy var pinRow: UIStackView = {
        let st = UIStackView(arrangedSubviews: [pinIconView, pinLabel])
        st.translatesAutoresizingMaskIntoConstraints = false
        st.axis = .horizontal
        st.spacing = BearySpace.xs
        st.alignment = .center
        st.isHidden = true
        return st
    }()

    private let footStack = UIStackView()
    private var thumbsHeightConstraint: NSLayoutConstraint?
    private weak var cardStackReference: UIStackView?
    private var thumbImageViews: [UIImageView] = []
    /// 轮播档槽宽约束（与 thumbImageViews 同下标；复用时随缩略图一并清空）。
    private var thumbWidthConstraints: [NSLayoutConstraint] = []

    /// 轮播圆点行（图片排版第三档）：放进 cardStack、紧贴图片条下方；
    /// 只在轮播档多图时显，隐藏时栈自动塌掉不占位。
    private lazy var carouselDotsView = BearyImageCarouselDotsView()

    /// 图片轮播控制器（卡片／详情／时间线同款，状态机见 BearyDiaryCardCell.swift 顶部）。
    private let imageCarousel = BearyImageCarousel()

    /// 内联九宫格（图片排版选九宫格时多图日记直接嵌 3×3 网格，不再走图片条；
    /// 单图不受影响；点格走 onTapImages，与图片条同款签名，VC 开灯箱）。
    /// 九宫格入口 pill 已随设置里的图片排版行删掉（2026-12-07 Li 定）。
    private lazy var inlineGridView: BearyInlineImageGridView = {
        let view = BearyInlineImageGridView()
        view.isHidden = true
        view.onCellTapped = { [weak self] index, frame, thumbnail in
            guard let self = self, let entry = self.currentEntry else { return }
            // 与 didTapThumb 同口径重算 keys（去空、去内联图），下标才对得上。
            let keys = (entry.images ?? []).filter { !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
            guard index >= 0 && index < keys.count else { return }
            self.onTapImages?(keys, index, frame, thumbnail)
        }
        return view
    }()

    // TL-1 竖线 + 圆点：线 x=11 宽 2（与 .tl:before 一致）；圆点中心 x=12 与线对齐，
    // 9pt 空心圆（configure 统一口径：公开橙边／私密蓝边，2.5pt 边、bg 填充）。
    // 第 14 项 B + 2026-10-31 Li 定（同日竖线不要断）：竖线按日通长连续
    // （网页 .tl:before 口径：每个日期组容器一条线，组头 .date-h 在组外、线不穿头）。
    // 原生无组容器，改为按行拼线：首行 top 0（线顶抵 cell 顶缘）、末行
    // bottom -8、中间行 top/bottom 均为 0——相邻行的线在 cell 交界处恰好
    // 相接，同日各篇之间连续贯通、不按行分段留缺口；末行 -8 只停在组头之前，
    // 跨日组间断开是分组本身（组头处不穿头），不是同日断线。
    // 边距由 VC 在 cellForRowAt 按行在组内的位置设定（setTimelineLineEdges），
    // 分页向同组追加行时旧末行由 updateChrome 的可见行重刷改回中间行边距。
    private let timelineLineView = UIView()
    private var timelineLineTopConstraint: NSLayoutConstraint?
    private var timelineLineBottomConstraint: NSLayoutConstraint?
    private let dotRingView = UIView()
    private let dotView = UIView()
    private var dotSizeConstraint: NSLayoutConstraint?
    private var dotRingSizeConstraint: NSLayoutConstraint?
    private var dotCenterYConstraint: NSLayoutConstraint?
    // TL-3 引用卡与私密操作行：C4 起复用公共 BearyQuoteCardView，
    // 自绘卡（标题 11.5 不缩放、正文限 2 行、每 configure 新建缩略图视图）已删。
    private let quoteCard = BearyQuoteCardView()
    private var currentEntry: Entry?
    /// 内联 GIF 覆盖层（正文＋标题各一）：按 label 实际排版贴动画 GIF，
    /// 只播可见的；长按 GIF 弹「添加表情」进我的库。
    private let bodyGIFOverlay = BearyInlineGIFOverlay()
    private let titleGIFOverlay = BearyInlineGIFOverlay()
    var onEditEntry: ((Entry) -> Void)?
    var onDeleteEntry: ((Entry) -> Void)?
    var onQuoteEntry: ((String) -> Void)?
    /// N7 时间线图片灯箱：主图条点按回调（keys=本条过滤后图 key，index=点按位置），
    /// VC 侧复用独立文件内的 BearyEntryImageViewerViewController 全屏弹出；
    /// 另传被点缩略图已显示的 UIImage，灯箱打开先显它。
    /// 引用卡小图不走此路（点按引用卡仍走 onQuoteEntry 打开被引用日记）。
    var onTapImages: (([String], Int, CGRect?, UIImage?) -> Void)?
    // 时间线卡片 ⋯ 菜单钮（2026-10-29 改版）：卡片顶行右端（meta 行末），
    // 官方 icon_more 横向三点 21pt 灰色，44pt 热区由 BearyHit44Button 的 28 帧扩后保证；
    // 点开菜单：编辑内容／修改权限／删除（原 meta 行末地球切换钮与右下角删除钮均已摘除，
    // 可见性切换走菜单“修改权限”，删除走菜单“删除”，回调与原按钮同一路）。
    private let moreButton = BearyHit44Button(type: .custom)
    var onMoreEntry: ((Entry, UIView) -> Void)?
    /// 标签 chip 点按：容器接线（统一标签路由 presentTagPage）。
    var onTagTapped: ((String) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg

        cardView.translatesAutoresizingMaskIntoConstraints = false
        // 2026-10-31 对称分割线式：#254 卡片外框整组去掉——无边线、无阴影、
        // 无圆角，底色即页面底（bg），行间分隔只靠底缘的 dividerView 横线
        // （线宽 0.5pt、线色 BearyColors.line 动态色，浅 #dbdbdb／深 #3a3a40，
        // 深浅切换自动跟随，无需手动重刷）。
        cardView.backgroundColor = BearyColors.bg
        cardView.layer.borderWidth = 0
        cardView.layer.cornerRadius = 0
        cardView.layer.masksToBounds = true

        // 8-3：meta 时间（正文类）走 scaledFont + adjusts。
        timeLabel.font = BearyDynamicType.secondaryFont()
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.textColor = BearyColors.gray
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        // 6A pill 左 packed：时间横向抗拉伸同样提到 required，否则时间会吸 slack。
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)

        // 8-3：天气（正文类）走 scaledFont + adjusts。
        weatherLabel.font = BearyDynamicType.secondaryFont()
        weatherLabel.adjustsFontForContentSizeCategory = true
        weatherLabel.textColor = BearyColors.gray
        // 2026-10-28 Li 定：天气文字一律单行（多行换行会把两字词挤成竖排）；空间不足时由写给（单行截断）承接挤压，时间不动。
        weatherLabel.numberOfLines = 1
        weatherLabel.lineBreakMode = .byTruncatingTail
        weatherLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        // 底行天气文案默认隐藏（configure 有天气时才显；见 G1-06）。
        weatherLabel.isHidden = true
        // 112 视觉扫查：同行时间/天气均已走 scaledFont（见上方 8-3），@ 行此前独漏；
        // 默认档仍为 12 粗体，仅跟随系统字号，170 上限与单行截断口径不动。
        recipientLabel.font = BearyDynamicType.smallBoldFont()
        recipientLabel.adjustsFontForContentSizeCategory = true
        recipientLabel.textColor = BearyColors.ink
        // B-G12 (web .tl-to): max-width 170 + single-line ellipsis, never wrap.
        recipientLabel.numberOfLines = 1
        recipientLabel.lineBreakMode = .byTruncatingTail
        recipientLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        recipientLabel.setContentHuggingPriority(.required, for: .horizontal)
        recipientLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 170).isActive = true

        metaStack.translatesAutoresizingMaskIntoConstraints = false
        metaStack.axis = .horizontal
        metaStack.spacing = 8
        metaStack.alignment = .center

        contentLabel.translatesAutoresizingMaskIntoConstraints = false
        contentLabel.font = BearyDynamicType.diaryBodyFont()
        contentLabel.adjustsFontForContentSizeCategory = true
        contentLabel.textColor = BearyColors.ink
        contentLabel.numberOfLines = 0
        contentLabel.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾——“。”等标点不再单独占一行成孤字（卡片同款）。
        contentLabel.lineBreakStrategy = .pushOut
        contentLabel.attributedText = nil

        thumbsScrollView.translatesAutoresizingMaskIntoConstraints = false
        thumbsScrollView.showsHorizontalScrollIndicator = false
        thumbsScrollView.delaysContentTouches = false
        thumbsScrollView.delegate = self
        thumbsStack.translatesAutoresizingMaskIntoConstraints = false
        thumbsStack.axis = .horizontal
        // 主图条：网页 tl-item grabrow / 广场卡口径——216 高、间距 8、圆角 12、
        // 按宽高比定宽（见 configure 内 timelineStripWidth），不再是 74 方块。
        thumbsStack.spacing = 8
        thumbsScrollView.addSubview(thumbsStack)
        NSLayoutConstraint.activate([
            thumbsStack.topAnchor.constraint(equalTo: thumbsScrollView.topAnchor),
            thumbsStack.leadingAnchor.constraint(equalTo: thumbsScrollView.leadingAnchor),
            thumbsStack.trailingAnchor.constraint(equalTo: thumbsScrollView.trailingAnchor),
            thumbsStack.bottomAnchor.constraint(equalTo: thumbsScrollView.bottomAnchor),
            thumbsStack.heightAnchor.constraint(equalToConstant: BearyImageStrip.height),
        ])

        footStack.translatesAutoresizingMaskIntoConstraints = false
        footStack.axis = .horizontal
        footStack.spacing = 16
        footStack.alignment = .center

        timelineLineView.translatesAutoresizingMaskIntoConstraints = false
        timelineLineView.backgroundColor = BearyColors.line
        dotRingView.translatesAutoresizingMaskIntoConstraints = false
        dotRingView.backgroundColor = BearyColors.line
        dotRingView.layer.masksToBounds = true
        dotView.translatesAutoresizingMaskIntoConstraints = false
        dotView.layer.masksToBounds = true

        quoteCard.translatesAutoresizingMaskIntoConstraints = false
        // 点按走共享卡 onTapped（卡片手势 + 来源行按钮同一路）；gone/locked
        // 不导航的守卫仍在 quoteTapped 内，不凭渲染快照放行。
        quoteCard.onTapped = { [weak self] in self?.quoteTapped() }
        quoteCard.onExpansionChanged = { [weak self] in self?.notifyQuoteExpanded() }
        moreButton.translatesAutoresizingMaskIntoConstraints = false
        // 2026-10-29 改版：⋯ 菜单钮接替原 meta 行末地球钮的位置，
        // 21pt 灰色图标、28×28 帧（BearyHit44Button 扩后热区仍 44）。
        if let moreImage = BearyIconImages.image(named: "icon_more", pointSize: 24) {
            moreButton.setImage(moreImage, for: .normal)
        }
        moreButton.tintColor = BearyColors.gray
        moreButton.imageView?.contentMode = .scaleAspectFit
        moreButton.accessibilityLabel = "更多操作"
        moreButton.heightAnchor.constraint(equalToConstant: 28).isActive = true
        moreButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        moreButton.addTarget(self, action: #selector(moreTapped), for: .touchUpInside)
        moreButton.bearyAddPressFeedback()

        // 批 E 补漏：位置行落点 = 图片条 → 引用卡 → 位置行 → 足行（操作行一带），与卡片
        // “图片条之后、操作行之前”同序；图片条后的动态间距（configure 内按有图
        // 9 / 无图 0）现为图片条→引用卡间距，位置行隐藏时栈自动塌掉不留空行。
        let cardStack = UIStackView(arrangedSubviews: [pinRow, metaStack, titleLabel, contentLabel, thumbsScrollView, carouselDotsView, inlineGridView, quoteCard, timelineLocationStack, timelineTagsScrollView, footStack])
        cardStack.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = 0
        // 时间行→正文 0：28pt 高的时间行已把 13pt 时间字垂直居中，时间字下方
        // 自带约 9pt 留白，这 9pt 即充当 meta→正文间距；再加 12pt 栈间距是
        // 时间行→正文空白三段之一。
        cardStack.setCustomSpacing(6, after: pinRow)
        cardStack.setCustomSpacing(0, after: metaStack)
        // 标题→正文 6（2026-11-05 ChatGPT 间距跟进，与卡片/详情一致，#904 为 4）。
        cardStack.setCustomSpacing(6, after: titleLabel)
        cardStack.setCustomSpacing(14, after: contentLabel)
        cardStack.setCustomSpacing(12, after: thumbsScrollView)
        cardStack.setCustomSpacing(12, after: carouselDotsView)
        // 九宫格档时内联网格占图片条的位置，图片区→引用卡同样取 12。
        cardStack.setCustomSpacing(12, after: inlineGridView)
        cardStack.setCustomSpacing(12, after: quoteCard)
        cardStack.setCustomSpacing(14, after: timelineLocationStack)
        cardStack.setCustomSpacing(12, after: footStack)
        cardStackReference = cardStack
        cardView.addSubview(cardStack)
        contentView.addSubview(cardView)
        contentView.addSubview(dividerView)
        contentView.addSubview(timelineLineView)
        contentView.addSubview(dotRingView)
        contentView.addSubview(dotView)
        dotSizeConstraint = dotView.widthAnchor.constraint(equalToConstant: 14)
        dotRingSizeConstraint = dotRingView.widthAnchor.constraint(equalToConstant: 17)
        dotCenterYConstraint = dotView.centerYAnchor.constraint(equalTo: metaStack.centerYAnchor)
        timelineLineTopConstraint = timelineLineView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 0)
        timelineLineBottomConstraint = timelineLineView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        NSLayoutConstraint.activate([
            timelineLineView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 11),
            timelineLineView.widthAnchor.constraint(equalToConstant: 2),
            dotRingView.centerXAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
            dotRingView.centerYAnchor.constraint(equalTo: dotView.centerYAnchor),
            dotView.centerXAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 12),
        ])
        // 可选约束逐条激活（不可直接放进 activate 数组，类型不匹配）。
        dotCenterYConstraint?.isActive = true
        timelineLineTopConstraint?.isActive = true
        timelineLineBottomConstraint?.isActive = true
        dotSizeConstraint?.isActive = true
        dotRingSizeConstraint?.isActive = true
        dotView.heightAnchor.constraint(equalTo: dotView.widthAnchor).isActive = true
        dotRingView.heightAnchor.constraint(equalTo: dotRingView.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            // 对称分割线式：内容列上下 6 / 8、左右 36 / 16 不动（现行时间线口径，
            // 115 批：内容到底线顶留白由 20pt 改 12pt（与首页 12pt 对齐），只改栈底
            // 14 → 6：内容到底线顶留白 = 栈底 6 + 列底 8 − 线高 1 = 13pt（线改细后 +1）；
            // 分割线钉 cell 底缘、
            // 只定左右与高，不参与行高计算（行高仍由内容列底缘 -8 定）。
            // 分割线左右留白各 36pt 对称：左 36 = 内容列左缘（竖线轨道留出，
            // 绝不碰竖线与圆点），右 -36（#251 右到屏边那支不再保留）；
            // 每行底缘都留线（含同日末行——组间分隔同样靠它，见预览 §2）。
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 6),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 36),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8),
            dividerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 36),
            dividerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -36),
            dividerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: 0.5),
            cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: 14),
            cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: 16),
            cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -16),
            cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -6),
        ])
        // 批 E 补漏：位置图标固定 13（详情同款），不靠图片固有尺寸撑行高。
        NSLayoutConstraint.activate([
            timelineLocationIconView.widthAnchor.constraint(equalToConstant: 13),
            timelineLocationIconView.heightAnchor.constraint(equalToConstant: 13),
        ])
        // 无图时把图片条高度约束压到 0（只靠 hidden 不够：显式高度约束仍会撑开 stack）。
        thumbsHeightConstraint = thumbsScrollView.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
        thumbsHeightConstraint?.isActive = true
        installImageStripPinch()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    /// 审计-时间线：320pt 下天气/心情行隐藏为已知取舍（有意降级，非 bug），不另做双行搬运。
    /// 2-1 降级（不折行）：metaStack 是单行横向 UIStackView，本身无换行
    /// 能力；改双行需按实测宽在布局时搬运天气/心情行，复用 + 旋转下
    /// 易震荡且本机无法验真机，故按简报降级为窄屏隐藏。窄屏判定用
    /// meta 实测宽 < 260（卡片左右各 16 内边距：320 屏 meta 约 236、
    /// 375 屏约 291，阈值卡在两者之间；iPad 600 居中列远高于阈值，
    /// 永不触发）。窄屏只藏天气/心情行，时间 + pill + 写给全保；
    /// 宽屏/旋转回宽时恢复显示。只改 isHidden（栈自动排除隐藏项），
    /// 不改约束、不碰滚动回调；isHidden 不变时不重复写，避免布局循环。
    override func layoutSubviews() {
        super.layoutSubviews()
        // 轮播档：条宽变了（旋转／iPad 居中切换）同步槽宽与偏移。
        imageCarousel.syncLayout()
        // 内联 GIF 覆盖层：label 宽变或文本重建后跟帧刷新（签名未变时内部短路，不重载）。
        refreshGIFOverlays()
        // 虚线边框不再在此手工重画 path：BearyDashedBorderView 自身按
        // 约束后的 cardView bounds 重画，引用卡进栈后框高自动跟上。
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // 离屏即停播（cell 复用池离树时动画不空转）；入窗后刷新（可见才播）。
        let visible = window != nil
        bodyGIFOverlay.setVisible(visible)
        titleGIFOverlay.setVisible(visible)
        if visible { refreshGIFOverlays() }
    }

    /// 内联 GIF 覆盖层刷新：正文/标题各配一个，label 宽变或文本重建后
    /// 跟帧刷新；长按回 fullKey（按 rand 在 entry.images 里找回）。
    private func refreshGIFOverlays() {
        let keys = currentEntry?.images ?? []
        bodyGIFOverlay.attach(
            to: contentLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.currentEntry?.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self, fullKey: fullKey)
            }
        )
        titleGIFOverlay.attach(
            to: titleLabel,
            gifKeys: keys,
            onLongPressGIF: { [weak self] rand in
                guard let self = self,
                      let fullKey = BearyGIF.fullKey(for: rand, in: self.currentEntry?.images ?? []) else { return }
                BearyGIFAddPresenter.presentAddGIF(from: self, fullKey: fullKey)
            }
        )
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 对称分割线式：内容列底色与分割线均走动态色（bg / line），
        // 深浅切换自动跟随，无外框 chrome 可刷。
        timelineLineView.backgroundColor = BearyColors.line
        dotRingView.backgroundColor = BearyColors.line
        // C1：圆点边框按当前态重设（私密蓝），
        // 不得无条件写 bg（否则主题切换后私密蓝圈变隐形）。
        if currentEntry != nil {
            dotView.backgroundColor = BearyColors.bg
            dotView.layer.bearyDynamicBorderColor = BearyColors.blue
        } else {
            dotView.layer.bearyDynamicBorderColor = BearyColors.bg
        }
    }

    /// 2026-11-14 Li 定：点按／长按不再给内容列变色——原 U14 的
    /// setHighlighted（高亮时 cardView 改 surface2）已删；点按仍进详情
    /// （didSelectRowAt 不动），定位落点闪一下走 flashHighlight（不动）。

    /// E3：天气标播 Lottie（共享 BearyWeatherLottie，卡片／详情同款；
    /// 映射走 BearyText.weatherLottieKey，night→moon）。
    /// 2026-12-08 Li 定全站统一彩色动图：configure 逐行调用，所有带天气的行都播；
    /// 落点时再调一次只重播（同 key 覆盖层不重建）。覆盖层贴在 14px 天气图标上，
    /// 停播摘层即回到底层静态图。
    func playWeatherLottie() {
        guard let iconView = weatherIconView else {
            stopWeatherLottie()
            return
        }
        BearyWeatherLottie.play(weatherKey: currentEntry?.weather, iconView: iconView, overlay: &weatherEmoteView)
    }

    /// E3：停播天气 Lottie 并摘掉覆盖层。复用、重配、滑出可视区
    /// （播放器离窗自停 + 复用/重配摘层）时均走此路。
    func stopWeatherLottie() {
        BearyWeatherLottie.stop(overlay: &weatherEmoteView)
    }

    /// 6A 定位高亮：内容列 surface2 闪一下再回 bg（减动效下只滚动不闪）。
    /// 复用安全：prepareForReuse 已复位 bg；完成时再核对仍是同一篇才复位。
    func flashHighlight() {
        guard UIAccessibility.isReduceMotionEnabled == false else { return }
        let flashedId = currentEntry?.id
        cardView.backgroundColor = BearyColors.surface2
        UIView.animate(withDuration: 0.6, delay: 0.5, options: [], animations: {
            self.cardView.backgroundColor = BearyColors.bg
        }, completion: { _ in
            if self.currentEntry?.id == flashedId {
                self.cardView.backgroundColor = BearyColors.bg
            }
        })
    }

    /// 第 14 项 B + 2026-10-31 Li 定（同日竖线不要断）：按行在日组内的位置
    /// 定竖线边距，同日各篇之间竖线连续贯通——首行 top 0（线顶抵 cell 顶缘，
    /// 组头与首行之间不留缺口）、中间行 top/bottom 均为 0（相邻行的线在
    /// cell 交界处恰好相接）、末行 bottom -8（线停在组头之前，跨日组间
    /// 断开是分组本身、组头处不穿头，不是同日断线）；单行组 top 0、bottom -8。
    /// VC 在 cellForRowAt 设定，复用前 prepareForReuse 复位为 0/-8，
    /// 防中间行状态漏到单行组；分页追加时 updateChrome 重刷可见行边距，
    /// 旧末行改回中间行 0/0，组内恢复通长。
    /// isFirstInDay 保留供调用方语义（顶边现已恒为 0，不再按首行区分）。
    func setTimelineLineEdges(isFirstInDay: Bool, isLastInDay: Bool) {
        timelineLineTopConstraint?.constant = 0
        timelineLineBottomConstraint?.constant = isLastInDay ? -8 : 0
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        // 审计-时间线：复用前清全部行回调，防旧回调串到下一行（间接持有链未证实，清回调本身是安全小修）；
        // VC 侧新回调在 cellForRowAt 重设，闭包本身已是 [weak self]（见 cellForRowAt 与日历卡接线）。
        onEditEntry = nil
        onDeleteEntry = nil
        onQuoteEntry = nil
        onMoreEntry = nil
        onTagTapped = nil
        onTapImages = nil
        inlineGridView.configure(imageKeys: [])
        inlineGridView.isHidden = true
        resetImageStripPinch()
        // 内联 GIF 覆盖层复用时清理（动画停播、图层摘掉，防串位到下一行）。
        bodyGIFOverlay.clear()
        titleGIFOverlay.clear()
        stopWeatherLottie()
        weatherIconView = nil
        // 80 包 A4/A2-3④：错峰改 cell.alpha/transform，对称复位，防复用残留。
        alpha = 1
        transform = .identity
        setTimelineLineEdges(isFirstInDay: true, isLastInDay: true)
        currentEntry = nil
        titleLabel.text = nil
        titleLabel.isHidden = true
        // 批 E 补漏：位置行复用复位，防上一行位置串到下一行无定位日记（#252 口径保留）。
        timelineLocationStack.isHidden = true
        timelineLocationLabel.text = nil
        // 标签行复用复位，防上一行标签串到下一行无标签日记（与位置行同款口径）。
        timelineTagsScrollView.isHidden = true
        timelineTagsScrollViewHeightConstraint.isActive = false
        for view in timelineTagsStack.arrangedSubviews {
            timelineTagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 对称分割线式复位：内容列回页面底 bg、无实线边；
        // 分割线是静态约束 + 动态线色，无需复位。
        cardView.backgroundColor = BearyColors.bg
        cardView.layer.borderWidth = 0
        quoteCard.clear()
        quoteCard.isHidden = true
        imageCarousel.deactivate(scrollView: thumbsScrollView)
        for imageView in thumbImageViews {
            imageView.bearySetImage(url: nil)
            imageView.removeFromSuperview()
        }
        thumbImageViews = []
        thumbWidthConstraints = []
        for arranged in footStack.arrangedSubviews {
            footStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        for arranged in metaStack.arrangedSubviews {
            metaStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        // 底行天气复位（G1-06）：图标＋文案默认藏，configure 有天气时才显。
        bottomWeatherIconView.isHidden = true
        bottomWeatherIconView.image = nil
        weatherLabel.isHidden = true
        weatherLabel.text = nil
    }

    /// 批 E 补漏：时间线位置行刷新，卡片 refreshLocationRow 同款口径
    /// （display 返回 nil 时整组隐藏，不留空行；公开篇作者本人也只看区级，不再附提示行；
    /// 非公开篇作者本人看精确名；他人只到区级、无区级不显示）。
    /// 位置行刷新走 BearyBottomRow 共享 helper（第十六批第 2 条，卡片／详情同款）；
    /// 时间线是简化变体：无 0.18s 局部过渡（applyResolvedLine 传 animateTransition: false）、
    /// 无底行显隐联动（updateVisibility 只做本行显隐＋间距 0／14 直设）。
    /// 底行（2026-11-11 定版）：位置左＋天气右；无地址时天气顶到左边缘
    /// （地址组同藏）；两者皆无才整组隐藏（间距归零），其一在即显示。
    private func refreshTimelineLocationRow(entry: Entry) {
        guard BearyBottomRow.refreshLocationRow(entry: entry, locationLabel: timelineLocationLabel, updateVisibility: { self.updateTimelineLocationVisibility() }) else { return }
        // 2026-11-14 存经纬度：有坐标时按当前语言重取地名；失败／无坐标时保留原存文本行。
        // 复用守卫以 currentEntry 为准（configure 已先赋值；复用后旧回调凭 id 不符丢弃）。
        let entryId = entry.id
        BearyLocationDisplayNames.displayLine(for: entry) { [weak self] resolved in
            guard let self = self, let resolved = resolved, self.currentEntry?.id == entryId else { return }
            BearyBottomRow.applyResolvedLine(resolved, locationLabel: self.timelineLocationLabel, locationLineRow: self.timelineLocationStack, updateVisibility: { self.updateTimelineLocationVisibility() }, animateTransition: false)
        }
    }

    /// 标签行刷新（卡片 refreshTagsRow 同款口径）：无标签（nil 或空组）时
    /// 整行隐藏、不占位；有标签时每枚 chip 显示“#标签”，点按走 onTagTapped。
    private func refreshTagsRow(entry: Entry) {
        for view in timelineTagsStack.arrangedSubviews {
            timelineTagsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        guard let tags = entry.tags, !tags.isEmpty else {
            timelineTagsScrollView.isHidden = true
            timelineTagsScrollViewHeightConstraint.isActive = false
            cardStackReference?.setCustomSpacing(0, after: timelineTagsScrollView)
            return
        }
        let chipHeight: CGFloat = 28
        for tag in tags {
            let chip = BearyTagChip.make(
                tag: tag,
                cornerRadius: 14, // beary-lint: allow
                contentInsets: UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10), // beary-lint: allow
                target: self,
                action: #selector(timelineTagChipTapped(_:))
            )
            chip.heightAnchor.constraint(equalToConstant: chipHeight).isActive = true
            chip.accessibilityLabel = String(format: NSLocalizedString("tag.chip.accessibility_label", comment: ""), tag)
            timelineTagsStack.addArrangedSubview(chip)
        }
        timelineTagsScrollView.isHidden = false
        timelineTagsScrollViewHeightConstraint.isActive = true
        cardStackReference?.setCustomSpacing(14, after: timelineTagsScrollView)
    }

    @objc private func timelineTagChipTapped(_ sender: UIButton) {
        guard let title = sender.title(for: .normal) else { return }
        let tag = title.hasPrefix("#") ? String(title.dropFirst()) : title
        onTagTapped?(tag)
    }

    /// 时间线位置行显隐（共享 helper 的 updateVisibility 闭包）：
    /// 有行文即显、无行文整组隐藏；隐藏时其后间距置 0、可见时恢复 14，直设无过渡。
    /// （与标题行同款口径；不归零会多 14pt，与 :1144 注释「栈自动塌掉不留空行」相左，
    /// 以卡片 126 真机实测为准；14 是 #1250 定版，与卡片/详情对齐。）
    /// 2026-11-11 定版：无地址时天气顶到左边缘——地址组（图标＋文案＋中段
    /// spacer）随无行文同藏，天气组贴左；有地址时位置左＋天气右。
    /// （2026-12-06 Li 报：无定位的日记底行只剩一个定位小图标、地址空白——
    ///  G1-06“天气无位置时仍顶右”口径下图标常驻，改回 11-11 口径。）
    private func updateTimelineLocationVisibility() {
        let hasLocation = !(timelineLocationLabel.text ?? "").isEmpty
        let hasWeather = !bottomWeatherIconView.isHidden
        timelineLocationIconView.isHidden = !hasLocation
        timelineLocationLabel.isHidden = !hasLocation
        bottomWeatherSpacer.isHidden = !hasLocation
        let hidden = !hasLocation && !hasWeather
        timelineLocationStack.isHidden = hidden
        cardStackReference?.setCustomSpacing(hidden ? 0 : 14, after: timelineLocationStack)
    }

    /// 主图条定宽：广场卡 stripWidth 同口径（网页 stripW）——0.55–2.22 倍高夹取，
    /// 无尺寸老图默认 280。仅时间线主图条用；引用卡 74 小图不走此路。
    private func timelineStripWidth(forKey key: String, dims: [String: [Int]]?, height: CGFloat) -> CGFloat {
        if let dims = dims, let d = dims[key], d.count >= 2, d[0] > 0, d[1] > 0 {
            let raw = height * CGFloat(d[0]) / CGFloat(d[1])
            let low = height * 0.55
            let high = height * 2.22
            return round(max(low, min(high, raw)))
        }
        return 280
    }

    /// 图片条捏合拼图（#429 卡片/详情同款口径）：双指捏合把间距 8 → 0、圆角 12 → 0
    /// （图贴在一起且无圆角），张开恢复 8 / 12。只动 thumbsStack.spacing 与缩略图圆角，
    /// 不动图宽/高，不缩放单张图。状态机见共享 BearyImageStripPinch（BearyDiaryCardCell.swift）。
    private let stripPinch = BearyImageStripPinch()

    private func installImageStripPinch() {
        stripPinch.install(target: self, action: #selector(imageStripPinched(_:)), delegate: self, on: thumbsScrollView)
    }

    /// 捏合跟手圆角（共享状态机入口）。
    private func applyImageStripCornerRadius(progress: CGFloat) {
        stripPinch.applyCornerRadius(thumbImageViews, progress: progress)
    }

    @objc private func imageStripPinched(_ gesture: UIPinchGestureRecognizer) {
        // 轮播档不捏合（整页滚动，间距恒 0；捏合只在横列档）。
        guard !imageCarousel.isActive else { return }
        stripPinch.handle(gesture, slots: thumbImageViews, stack: thumbsStack, scrollView: thumbsScrollView, visibleCount: thumbImageViews.count, settleDuration: BearyMotion.normal)
    }

    private func resetImageStripPinch() {
        stripPinch.reset(slots: thumbImageViews, stack: thumbsStack, scrollView: thumbsScrollView)
    }

    /// C4：时间线引用占位/来源行已并入公共 BearyQuoteCardView（showGone /
    /// configure 来源行）；自绘 timelineSourceTitle / applyTimelinePlaceholder
    /// 一并删除，不再另维护一套。

    func configure(entry: Entry) {
        stopWeatherLottie()
        weatherIconView = nil
        currentEntry = entry
        pinRow.isHidden = !entry.isPinned
        for arranged in metaStack.arrangedSubviews {
            metaStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        if let createdMs = entry.createdAt {
            // 日记时间（2026-12-06 Li 定，改 11-30 口径的单点）：时间线行内 meta 改显示
            // 创建时分（分区头已有日期，行内日期重复）；时区仍按日记 IANA 时区，
            // 格式走既有 timeStringPadded（中文 HH:mm、英文模板 jmm 如 9:20 PM）。
            // 时间线按日分组，meta 行以时间开头（13 号灰字）。
            timeLabel.text = BearyLocalizedDate.timeStringPadded(from: Date(millisecondsSince1970: createdMs), timeZone: entry.diaryTimeZone)
        } else {
            timeLabel.text = ""
        }
        metaStack.addArrangedSubview(timeLabel)
        // 竖线圆点统一口径（9pt 空心 + 12pt 环，蓝边）。
        dotSizeConstraint?.constant = 9
        dotRingSizeConstraint?.constant = 12
        dotView.backgroundColor = BearyColors.bg
        dotView.layer.borderWidth = 2.5
        dotView.layer.bearyDynamicBorderColor = BearyColors.blue
        dotView.layer.cornerRadius = 4.5 // beary-lint: allow — 圆点 9pt 直径的一半，几何必需值
        dotRingView.isHidden = true
        // 对称分割线式：内容列无实线边。
        cardView.layer.borderWidth = 0
        // 展示审计 G1-06（规范 v28 §九表）：meta 行只留时间＋•••；
        // 天气并回底行右端（位置左＋天气右）；底层静态 icon_wx_* 图作回退，
        // 上面盖彩色 Lottie 层（2026-12-08 Li 定全站统一彩色动图：逐行播，
        // 不再只落点行播）；心情行整段删除——心情只在正文内联出现，不再单独占一行。
        if let weatherKey = entry.weather, let weatherName = BearyText.weatherNames[weatherKey] {
            weatherLabel.text = weatherName
            if let weatherImage = BearyIconImages.image(named: "icon_wx_\(BearyText.weatherStaticKey(for: weatherKey))", pointSize: 14) {
                bottomWeatherIconView.image = weatherImage
                bottomWeatherIconView.isHidden = false
                weatherLabel.isHidden = false
                // 本图标即 Lottie 锚点：逐行播彩色动图（同 key 覆盖层只重播、不重建；
                // 解析中／失败时仍显底层静态图，不留空白）。
                self.weatherIconView = bottomWeatherIconView
                playWeatherLottie()
            } else {
                bottomWeatherIconView.isHidden = true
                weatherLabel.isHidden = true
            }
        } else {
            bottomWeatherIconView.isHidden = true
            weatherLabel.isHidden = true
        }
        if let mentionedName = entry.mentionedName, !mentionedName.isEmpty {
            // 32 注销口径：被 @ 者已注销时显“@已注销用户”。
            recipientLabel.text = "@\(bearyDeletedAuthorDisplayName(mentionedName) ?? mentionedName)"
            metaStack.addArrangedSubview(recipientLabel)
        }
        // 6A pill 左 packed：行末 defaultLow 吸宽 spacer（足行 footSpacer 同款口径），
        // 是 meta 行唯一低抗拉伸项，独吞全部 slack，整行左 packed、pill 永远紧贴时间。
        // configure 开头与 prepareForReuse 的全清循环会一并移除，不叠加。
        let metaSpacer = UIView()
        metaSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        metaSpacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        metaStack.addArrangedSubview(metaSpacer)
        // 2026-10-29 改版：⋯ 菜单钮在卡片顶行右端——meta 行末 spacer 之后追加，
        // 即顶到右端（原地球钮已摘除，位置由 ⋯ 接替；时间线行均为本人行，菜单常驻）。
        metaStack.addArrangedSubview(moreButton)
        // 8-13 保留 1.75（不统一 1.6）：网页版时间线正文 .tl-text 即
        // 16.5px/1.75（worker.js 前端快照 :435，2026-10-27 版，与本行
        // 16.5/1.75 同值；首页卡片 1.6 是另一口径，不混用）。
        // lineSpacing 代替 lineHeightMultiple：行距 pitch 与 1.75 倍同值
        // （19.1＋14.3＝33.4pt），但只加行间距离、不垫首行顶——
        // lineHeightMultiple 会在首行顶上垫约 17pt，是时间行→正文空白三段之一。
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = BearyDynamicType.diaryBodyFont().lineHeight * 0.75
        paragraph.lineBreakMode = .byCharWrapping
        // 2026-12-05 三套审查 L-02：标点避头尾（卡片 attributedBody 同款）。
        paragraph.lineBreakStrategy = .pushOut
        let body = entry.content ?? ""
        // 审计 P2-12：标题行（卡片同款，空标题不占位；stack 里隐藏行不占高）。
        let trimmedTitle = (entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        titleLabel.attributedText = trimmedTitle.isEmpty ? nil : BearyText.inlineAttributedText(from: trimmedTitle, font: BearyDynamicType.cardTitleFont(), color: BearyColors.ink, paragraphStyle: nil, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        titleLabel.isHidden = trimmedTitle.isEmpty
        // 标题隐藏时其后间距置 0，正文直接贴头行间距（卡片／详情同款口径；
        // UIStackView 会把 setCustomSpacing 的值算在隐藏行之后，不归零会多 6pt）。
        cardStackReference?.setCustomSpacing(trimmedTitle.isEmpty ? 0 : 6, after: titleLabel)
        // 正文仅表情放大（2026-11-18 Li 定）：1–3 个纯表情时字号 ×2，与卡片/详情同口径。
        contentLabel.attributedText = BearyText.inlineAttributedText(from: body, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: body), color: BearyColors.ink, paragraphStyle: paragraph, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images)
        // TL-3 引用卡（C4 起复用公共 BearyQuoteCardView，不再自绘）：
        // 引用日记在时间线里必须有痕迹，卡内附 42px 引用缩略图行，无图不占位。
        // B-G2 (privacy, server fields first): Quote.gone/locked ARE decoded
        // (BearyAPI.swift); read them before any heuristic - gone -> deleted state,
        // locked -> locked state, neither leaks body/images, neither is tappable.
        // Missing fields fall back to the old heuristic. A visibility gate also applies:
        // a non-public quote on someone else's entry never shows body, even if the
        // server passed body through (fail-closed, see below).
        // 判定顺序与旧自绘卡一字不动，只把渲染交给公共卡：占位一律 showGone
        // （点按由公共卡 isGoneState 拦住，allowGoneTap 保持 false，与旧禁用按钮
        // 等价）；正常态走 configure（来源行 12、正文 13.5 限 3 行可展开、图标 15、
        // 缩略图池化，均为公共卡口径）。占位文案一字不动。
        quoteCard.clear()
        quoteCard.isHidden = true
        if entry.quote == nil, entry.quoteId != nil {
            quoteCard.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
            quoteCard.isHidden = false
        } else if let quote = entry.quote {
            // 引用判定走 BearyQuoteGate 共享判定表（详情／卡片同一份顺序）；
            // 时间线不接异步互关补刷，friendsPending 即终态占位（与个人主页同口径）。
            let quoteBody = (quote.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            switch BearyQuoteGate.quoteVisibility(quote: quote) {
            case .deleted:
                quoteCard.showGone(message: BearyRepeatedCopy.quotedEntryDeleted, iconName: "icon_quote", sourceDeleted: true)
                quoteCard.isHidden = false
            case .lockedPlaceholder(let locked):
                let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quote.publishedAt, locked: locked, visibility: quote.visibility)
                quoteCard.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: quote.authorHandle, sourceDateMs: quote.createdAt)
                quoteCard.isHidden = false
            case .friendsPending:
                let placeholder = BearyQuoteGate.placeholderTextForQuote(publishedAt: quote.publishedAt, locked: false, visibility: quote.visibility)
                quoteCard.showGone(message: placeholder.main, iconName: "icon_lock", detail: placeholder.detail, sourceHandle: quote.authorHandle, sourceDateMs: quote.createdAt)
                quoteCard.isHidden = false
            case .full:
                // 正常态：缩略图门控与旧自绘卡 F2 一致——仅当前有效公开引用或 viewer
                // 是被引作者时出图（allowThumbs），无图不占位；池化由公共卡内做。
                quoteCard.configure(
                    authorName: quote.authorName ?? "",
                    authorAvatar: quote.authorAvatar,
                    content: quoteBody,
                    images: quote.images ?? [],
                    dims: quote.imgDims,
                    createdAt: quote.createdAt,
                    allowThumbs: quote.isEffectivelyPublic || BearyQuoteGate.sourceIsMine(quote: quote),
                    authorHandle: quote.authorHandle,
                    sourceTappable: true,
                    quoteId: quote.id
                )
                quoteCard.isHidden = false
            }
        }
        // 内联图不进缩略图条（与卡片/详情同款：已插进正文/标题里播，
        // 再进图条会同一张图出现两次）；图条只放照片。
        let imageKeys = (entry.images ?? []).filter { !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
        resetImageStripPinch()
        // 图片排版（2026-12-07 Li 定全局生效）：设置选九宫格时多图日记直接嵌
        // 3×3 网格，不走横向图片条；选轮播时多图日记一次只显示一张、撑满卡片宽，
        // 左右横滑切图、下方小圆点指示当前页；单图不受影响，仍走图片条。
        let useGrid = BearyImageLayout.current == .grid && imageKeys.count > 1
        let useCarousel = BearyImageLayout.current == .carousel && imageKeys.count > 1
        inlineGridView.isHidden = !useGrid
        thumbsScrollView.isHidden = useGrid || imageKeys.isEmpty
        thumbsHeightConstraint?.constant = (useGrid || imageKeys.isEmpty) ? 0 : BearyImageStrip.height
        // 轮播档：图片条→圆点行 8、圆点行→引用卡 12；其余档图片条→引用卡仍 12。
        cardStackReference?.setCustomSpacing((useGrid || imageKeys.isEmpty) ? 0 : (useCarousel ? BearyImageCarousel.dotsTopSpacing : 12), after: thumbsScrollView)
        cardStackReference?.setCustomSpacing(BearySpace.md, after: carouselDotsView)
        for (thumbIndex, key) in (useGrid ? [] : imageKeys).enumerated() {
            let imageView = UIImageView()
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            imageView.layer.cornerRadius = BearyCorners.single
            imageView.backgroundColor = BearyColors.surface2
            // N7：主图条点按接灯箱（UIImageView 默认不接收触摸，必须显式开启；
            // 手势会截获此次点按，行点按进详情不再触发）。tag 记下标，
            // didTapThumb 再从 currentEntry 重算 keys（与本循环同一过滤口径）。
            imageView.isUserInteractionEnabled = true
            imageView.tag = thumbIndex
            imageView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(didTapThumb(_:))))
            thumbsStack.addArrangedSubview(imageView)
            // 216 图片条：宽按原图宽高比定（广场 bearyStripWidth 同口径），高固定 216；
            // 轮播档槽宽＝条宽（未落位先按条宽估，layoutSubviews 里同步）。
            let strip = bearyStripWidth(forKey: key, dims: entry.imgDims, height: BearyImageStrip.height)
            let pageWidth = thumbsScrollView.bounds.width
            let slotWidth = useCarousel ? (pageWidth > 0 ? pageWidth : strip) : strip
            let widthConstraint = imageView.widthAnchor.constraint(equalToConstant: slotWidth)
            thumbWidthConstraints.append(widthConstraint)
            NSLayoutConstraint.activate([
                widthConstraint,
                imageView.heightAnchor.constraint(equalToConstant: BearyImageStrip.height),
            ])
            thumbImageViews.append(imageView)
            // 审计 P2-14：主图条补广场同款失败重试钮（居中 28pt 圆盘，失败时亮；
            // 复用时 imageView 连同重试钮一并移除，无残留）。
            let thumbRetry = bearyFeedRetryButton(target: self, action: #selector(timelineThumbRetryTapped(_:)))
            imageView.addSubview(thumbRetry)
            NSLayoutConstraint.activate([
                thumbRetry.centerXAnchor.constraint(equalTo: imageView.centerXAnchor),
                thumbRetry.centerYAnchor.constraint(equalTo: imageView.centerYAnchor),
                thumbRetry.widthAnchor.constraint(equalToConstant: 28),
                thumbRetry.heightAnchor.constraint(equalToConstant: 28),
            ])
            // 卡片糊同款：时间线条也是 216 高，直接走全尺寸图（缩略图 480px 在 3× 机上要拉大到 1438px）。
            // 流量节省程序开、或当前网络是弱网档、或高画质图片设置不允许
            // 在当前网络拉原图时只加载缩略图；blurUp 也随之关掉（否则
            // blurUp 会接着拉原图）；「关闭」档点开大图也不拉原图。
            if let url = BearyImageURLs.imageURL(key: key, thumb: BearyConnectivity.shouldLoadThumbnailOnly) {
                bearyFeedLoadImage(into: imageView, url: url, retryButton: thumbRetry, downsampleToWidth: slotWidth * UIScreen.main.scale, blurUp: !BearyConnectivity.shouldLoadThumbnailOnly)
            }
        }
        // 轮播档：条改整页滚动、槽间距 0；横列档：整页滚动关（间距 8 由顶部
        // resetImageStripPinch 恢复）。
        if useCarousel {
            thumbsScrollView.isPagingEnabled = true
            thumbsStack.spacing = 0
            imageCarousel.activate(scrollView: thumbsScrollView, pageCount: imageKeys.count, dotsView: carouselDotsView) { [weak self] width in
                guard let self = self else { return }
                for constraint in self.thumbWidthConstraints { constraint.constant = width }
            }
        } else {
            thumbsScrollView.isPagingEnabled = false
            imageCarousel.deactivate(scrollView: thumbsScrollView)
        }
        if useGrid {
            inlineGridView.configure(imageKeys: imageKeys)
        }
        // 批 E 补漏：位置行（图片条 → 引用卡 → 位置行 → 足行）；无位置、或他人视角下
        // 无区级时整组隐藏，不留空行（文案与脱敏走 BearyLocationDisplay，
        // 与首页/个人页卡片、详情同一函数，时间线本只列本人日记，故实效为
        // 私密精确、公开精确 + 橙色提示两态，他人态由 display 兜底）。
        refreshTimelineLocationRow(entry: entry)
        refreshTagsRow(entry: entry)
        footStack.isHidden = true
        // 与 metaStack 在 configure 开头先清后加一致：foot 行只靠
        // prepareForReuse 清理时，configure 重跑会把足行与 spacer 叠加。
        for arranged in footStack.arrangedSubviews {
            footStack.removeArrangedSubview(arranged)
            arranged.removeFromSuperview()
        }
        // 2026-12-06 本地优先收窄：点赞计数全删——足行三项（点赞／回应／收藏数）
        // 整个拿掉，不再渲染。footStack 保持隐藏、整行塌掉，不留空行。
    }

    /// 展示审计 G7-07：灯箱关场回当前图——按下标取缩略图在 window 下的矩形与焦点视图；
    /// 下标越界（格已复用）或被图片条横向滚出视口时返回 nil，走淡出兜底。
    func thumbOrigin(at index: Int) -> (frame: CGRect, element: UIView?)? {
        // 九宫格档：原处在内联网格里（图片条已隐藏），走网格的同款回位。
        if !inlineGridView.isHidden {
            return inlineGridView.origin(at: index)
        }
        guard index >= 0, index < thumbImageViews.count else { return nil }
        let thumb = thumbImageViews[index]
        guard !thumb.isHidden else { return nil }
        let frame = thumb.convert(thumb.bounds, to: nil)
        let visible = thumbsScrollView.convert(thumbsScrollView.bounds, to: nil)
        guard frame.intersects(visible) else { return nil }
        return (frame: frame, element: thumb)
    }

    /// N7 主图条点按：下标取自 imageView.tag，keys 从 currentEntry 按
    /// configure 同一过滤口径（去空）重算；复用后手势随旧 imageView 一并移除，
    /// configure 重建时重新挂接，不留跨条目残留回调。
    /// 审计 P2-14：主图条重试（广场同款 bearyFeedPerformRetry）。
    @objc private func timelineThumbRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    @objc private func didTapThumb(_ sender: UITapGestureRecognizer) {
        guard let entry = currentEntry else { return }
        // 与缩略图条同口径过滤（内联图不进图条，index 才对得上）。
        let keys = (entry.images ?? []).filter { !$0.isEmpty && BearyGIF.isInlineImageKey($0, content: entry.content ?? "", title: entry.title ?? "") == false }
        let index = sender.view?.tag ?? 0
        guard index >= 0 && index < keys.count else { return }
        onTapImages?(keys, index, sender.view.map { $0.convert($0.bounds, to: nil) }, (sender.view as? UIImageView)?.image)
    }

    @objc private func moreTapped() {
        guard let entry = currentEntry else { return }
        onMoreEntry?(entry, moreButton)
    }

    /// 可见性切换失败的拒绝动效：⋯ 钮摇头 + warning 震动（与卡片
    /// playDenyShake 同口径：减动效只跳视觉抖动，震动照常给；
    /// 原 globe 钮已摘除，摇头目标改为 ⋯ 菜单钮，调用点与音效/震动不变）。
    func playPublishDenyShake() {
        BearyIconMotion.playDenyShake(on: moreButton, key: "bearyDenyShake")
    }

    @objc private func quoteTapped() {
        guard let entry = currentEntry, let quoteId = entry.quote?.id else { return }
        // iCity：gone/locked 卡不导航；其余一律转发 id，容器先 fetchEntry 校验再放行。
        if entry.quote?.gone == true || entry.quote?.locked == true { return }
        onQuoteEntry?(quoteId)
    }

    /// 引用卡展开后通知表格重算行高（审计第十轮第 4 项）：卡片内部只改行数，
    /// 行高归表格所有；begin/end 更新走 motion.normal（0.26s）平滑过渡。
    /// 找不到表（卡未挂表）时不做事。
    private func notifyQuoteExpanded() {
        var tableView: UITableView?
        var view = superview
        while let current = view {
            if let table = current as? UITableView { tableView = table; break }
            view = current.superview
        }
        guard let tableView = tableView else { return }
        UIView.animate(withDuration: BearyMotion.normal) {
            tableView.beginUpdates()
            tableView.endUpdates()
        }
    }
}

// UITableViewCell 在新 SDK 下已自带 UIGestureRecognizerDelegate 遵循，
// 故此处不再重复声明协议、方法改 override；行为与卡片 #429 原意一致。
extension BearyTimelineCell {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行本图片条捏合与条自身滚动平移的共存：捏合 began 即禁了条的
        // 滚动，故自家平移本就滑不动；外层列表的竖滑若也放行，两指捏合时
        // 手指稍带竖向漂移就会一边捏合一边滚页。先识别意图者胜。
        return otherGestureRecognizer is UIPanGestureRecognizer
            && otherGestureRecognizer.view === thumbsScrollView
    }

    /// 时间线多图卡片捏合优先于外层列表竖滑：落在图片条上的双指捏合，
    /// 要求外层滚动视图的平移等它先失败——捏合一旦成立，外层平移随之失败；
    /// 单指滑动时捏合无从成立，直接放行，不拖慢列表滚动。只认外层滚动视图
    /// 的平移（UITableView 的竖滑），条自身平移仍走上面的共存口径；详情页
    /// 不走这条，不动。两指同向平移（双指滚页）时捏合始终不成立，外层竖滑
    /// 须等手指抬起、捏合失败后才认，是本修法的已知取舍。
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer.view === thumbsScrollView,
              otherGestureRecognizer is UIPanGestureRecognizer,
              let otherScrollView = otherGestureRecognizer.view as? UIScrollView,
              otherScrollView !== thumbsScrollView,
              gestureRecognizer.numberOfTouches >= 2,
              thumbImageViews.count >= 2 else { return false }
        return true
    }
}


extension BearyTimelineCell: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === thumbsScrollView else { return }
        imageCarousel.scrollViewDidScroll(scrollView)
    }
}

// MARK: - 时间线页

class BearyTimelineViewController: UIViewController {

    /// 时间线空态“写一篇”点按（容器接线：打开编辑器；本文件只定义回调，
    /// 不直接 present 编辑器——编辑器的 centered/sheet
    /// 呈现逻辑在容器侧，时间线侧直接 present 会走错呈现形态）。
    /// 注意：容器尚未接线本回调前，空态按钮点按无动作（见回执待办）。
    var onCompose: (() -> Void)?
    /// 当日/全部列表行点按，传整条 Entry（容器接线：打开详情）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 标签 chip 点按（容器接线：统一标签路由 presentTagPage）。
    var onOpenTag: ((String) -> Void)?
    /// 未登录：首拉 401 时调用一次（另附“请先登录”空态内的“去登录”按钮可再次触发）。
    var onRequireLogin: (() -> Void)?
    /// TL-3 私密行编辑/删除/引用卡点按（容器接线，未接线时点按无动作）：
    /// 编辑 → 打开编辑器；删除 → 先按网页 confirmDelete 文案弹确认再删；
    /// 引用卡 → 打开被引用的日记（gone/locked 卡不可点，不触发）。
    var onEditEntry: ((Entry) -> Void)?
    /// 右滑「引用」（容器接线：开新编辑器并预挂该日记为引用卡）。
    var onComposeQuoteEntry: ((Entry) -> Void)?
    var onDeleteEntry: ((Entry) -> Void)?
    var onQuoteEntry: ((String) -> Void)?
    /// TL-9 详情同款口径：时间线行互动字段在刷新后发生变化时通知容器
    /// （id、点赞数、是否已赞、小熊回应列表）。容器接线由总协调收尾。
    var onInteractionChanged: ((String, Int?, Bool?, [EmoteCount]?) -> Void)?

    private enum LoadState {
        case idle
        case loading
        case loaded
        case failed
    }

    private struct DaySection {
        var dayKey: String
        var title: String
        var entries: [Entry]
    }

    // 提速：翻页页大小 50 → 20（翻页 hasMore 判定 count >= pageLimit
    // 全走本常量；日历圆点走月份请求、当日面板走
    // fetchDayEntries 或首屏派生回落，均不依赖页大小，见派生注释）。
    private let pageLimit = 20
    /// 秒开·首屏再瘦：首屏只拉 12 条，对齐广场 firstPageLimit=12（屏上只看 5-8 条，
    /// 12 条已覆盖当日 10 篇/天上限 + 翻页余量）；后续分页仍用 pageLimit=20，不多发请求。
    private let firstPageLimit = 12
    /// E-P1-9 灰度开关：时间线行预取（prefetchRowsAt）默认开；关掉即回到
    /// 仅 prefetchNextScreen（滚动停稳预热下一屏）的旧行为。仓库暂无统一
    /// 远端开关基建，先用本文件内开关，待基建落地再接。
    static var isTimelineRowPrefetchEnabled = true

    /// R15 P2-8：分区快照——currentSections() 的构建结果缓存。
    /// 表格数据源（numberOfSections/rows/cellForRow、组头/高度/滑动操作/
    /// willDisplay 等约 20 处调用点）在一次数据不变的窗口内读同一份快照，
    /// 不再每次全量遍历 timelineEntries 按日分组重建；输入
    /// （dayEntries/timelineEntries/selectedDayKey）任一变化都经 didSet
    /// 同步清掉快照，下一次读取时重建一次——失效与改写同一步完成，
    /// 故任何一次读取都不可能读到过期快照。
    private var cachedSections: [DaySection]?

    /// 审计 r18 第 37 项：dayKey／组标题缓存——dayKey 只由 createdAt 决定
    /// (创建后不变)，按 entry id／dayKey 缓存后 buildSections 重建时
    /// 不再逐条跑 Date＋Calendar 换算；无 id 的条目仍现算。
    private var dayKeyCacheByEntryId: [String: String] = [:]
    private var dayTitleCacheByKey: [String: String] = [:]

    private var timelineEntries: [Entry] = [] { didSet { cachedSections = nil } }
    private var timelineHasMore = false
    private var timelineState = LoadState.idle
    /// 账号隔离：冷启动首帧因身份未确认跳过加载的标记（见 loadTimelineCachedOrRefresh）；
    /// 任何一次真实加载（本函数放行、loadTimelineFirstPage）即清掉；容器凭它在
    /// /me 回包后补调首帧。须为 internal（SceneDelegate 读它）。
    var identityPendingFirstLoad = false
    /// 80 包 B2：viewDidLoad 首拉已发起的标记（引导预加载步骤据此去重，不复发第二拉）。
    var initialLoadStarted = false
    private var timelineUnauthorized = false
    private var timelineLoadingMore = false
    /// 时间线可见性筛子（好友第一期 §八）：五档互斥，默认全部。
    /// 档位名不用 `private` 作 case 名（关键字），另取 privatePosts 等名、
    /// queryValue 映射回后端 vis 取值；全部档 queryValue 为 nil（不发参数）。
    /// 可见性筛选已整支撤掉（时间线改版 v14）：时间线恒出全部档，
    /// 筛子钮、底 sheet 与切档状态机一并删除，不留死状态。
    /// 冷启动框架先行：首个宽就绪布局时先画日历框（当日周/月格＋占位圆点），
    /// 月份圆点由随后回包异步填入；只 prime 一次，后续由月份回包驱动。
    private var calendarFramePrimed = false
    // 崩溃 1（21:33/21:50 两次 Invalid_Batch_Updates）：首屏加载此前无在途守卫，
    // 重拍 tab/下拉/登录翻转/发布都可重入 loadTimelineFirstPage；旧回包按陈旧
    // oldSections diff 时表早已不是旧快照即崩。seq 令牌：每次首屏加载 +1，
    // 回包 seq 不符直接丢弃（不碰模型、不 diff、不 reload、不调 completion，
    // 新加载的回包自会渲染）。当前无调用方传 completion（仅 reloadTimeline
    // 无参调用），故陈旧回包不调 completion 是安全的；日后若有调用方传
    // completion，需自行处理陈旧语义。
    private var timelineFirstPageSeq = 0
    /// 112 分段去重：首屏在途标记（seq 只丢弃旧回包，不阻止重复发请求；
    /// 下拉/重拍/详情回写/静默对齐重叠时曾并发多份同样的 12 条首拉）。
    /// 在途时新调用直接跳过（不 bump seq，否则在途回包会被 seq 守卫丢弃、
    /// 等于白白重拉一次）；在途回包自会结束下拉头并更新模型。
    /// force=true 的硬重载（reloadTimeline 非 keepDay：登录翻转/取消编辑等）
    /// 绕过此标记——旧身份在途请求绝不能吞掉新身份的硬刷新。
    private var timelineFirstPageInFlight = false
    /// 112：在途跳过时暂存的 completion（refreshAfterDetailChange 的互动
    /// 变化回调等），在途回包匹配完成时统一补调；陈旧丢弃分支不补调
    ///（新请求自会完成并补调，避免按过期快照发互动变化）。
    private var timelineFirstPagePendingCompletions: [() -> Void] = []
    /// 112 手势下拉节流时钟：最近一次首屏网络成功的时间。
    private var lastTimelineFirstPageSuccessAt: Date?
    private var navigationThrottle = TapThrottle()
    /// 112 增量当日面板：keepDay 刷新时暂存选中日，不立即另发当日请求；
    /// 首屏回包若已覆盖该日（页内出现更早日的篇），直接从首屏派生面板，
    /// 否则回落正向 fetchDayEntries；首屏失败时同样回落正向拉取。
    private var deferredDayKeyForFirstPage: String?
    /// 秒开-启动瘦身：时间线次级请求（日历月份、当日面板）不再与列表首拉并行，
    /// 改由首拉 completion 触发（见 flushDeferredTimelineSecondary）。与上行
    /// deferredDayKeyForFirstPage 分工不同：那是 keepDay 的“派生或回落”语义，
    /// 这里是“先列表、后次级”的纯时序延后；keepDay 时当日仍走上行机制，
    /// 本组只延后日历。首拉失败时 completion 同样跑（见 finishTimelineFirstPage），
    /// 故次级不会被首拉失败拖死；首拉迟迟不终结时 5 秒兜底同样放行。
    private var deferredCalendarFetch = false
    private var deferredDayKey: String?
    private var deferredDayClear = false
    private var deferredSecondaryFallback: DispatchWorkItem?
    // G15：分页失败标记——脚部保持“加载失败，重试”可重试。
    private var timelinePageFailed = false
    /// 审计 r16 第 17 项：分页失败退避——连续失败次数与下次可重试的最早时刻；
    /// 指数退避 2s 起、翻倍、上限 30s；分页成功或首拉重开即清零。拦在
    /// loadTimelineNextPage 入口，自动触发与手动重试同拦，防低速网络下
    /// 滑动中连续触发分页；手动点按被拦时给 toast 提示，自动触发被拦时静默。
    private var timelinePageFailureCount = 0
    /// 审计 r18 第 36 项：退避窗口锚单调时钟(ProcessInfo.systemUptime 秒数，
    /// 非 Date 墙钟)——改系统时间不再提前或推后窗口。
    private var timelinePageRetryNotBefore: TimeInterval?
    // M2：分页新增行的错峰滑入队列（willDisplay 时按原始序号起播，播过即摘；
    // 用序号字典而非数组，避免摘除后后续序号前移导致错峰失效）。
    private var staggerInsertOrder: [IndexPath: Int] = [:]
    /// 审计 r16 第 10 项：staggerInsertOrder 本次队列是首屏／筛子切换
    ///（60ms 步进、8pt 上移）还是分页追加（50ms 步进、24pt 下滑入），
    ///见 BearyEntranceConfig；减动效时队列为空，不播。
    private var staggerInsertFirstLoad = false
    /// 加载三件套·骨架屏：首屏加载（timelineState == .loading 且无行）时，
    /// 背景视图出 3 张骨架卡（与真实卡片同布局），取代中央转圈；下拉刷新
    /// 进行中（isCustomPullRefreshing）仍按现行口径不挂背景视图。
    private lazy var timelineSkeletonView: UIView = {
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
        ])
        for _ in 0..<3 {
            stack.addArrangedSubview(BearySkeletonCardView())
        }
        return container
    }()
    /// 骨架是否实际出过屏：首屏回包时内容按 60ms/8px 入场，骨架背景视图
    /// 0.26s 淡出再摘（见 updateChrome）。
    private var didShowTimelineSkeleton = false
    /// 本页是否已展示过日记行：首进冷启动的首屏直接落位，不播 60ms/8px
    /// 入场错峰（行先摆低 8pt 再上移即“往上移动一下”）；之后重载
    /// 仍按旧口径错峰入场。
    private var hasShownTimelineRows = false
    /// 加载三件套·底部脚部（加载中 3 个跳动圆点 / 没有更多了 / 失败重试）。
    private let timelineLoadMoreFooterView = BearyLoadMoreFooterView()
    private var lastTimelineFooterSignature = ""
    /// 80 包 A2-3②：错峰队列代际——切日/清选区时 +1，队列写入时记录当时
    /// 代际；willDisplay 发现代际不符即丢弃残留条目，不在新数据行上重播。
    private var staggerGeneration = 0
    private var staggerQueueGeneration = 0
    /// 切页/整表重载时清掉未播的错峰队列：分页追加后未显示的行若带着 stagger
    /// 条目切走 tab，切回时 willDisplay 会补播滑入——行已是既有内容，不得重播。
    /// 容器切离时间线页与 reloadTimeline 整表重载时调用；分页追加本身不调
    ///（新行首显仍需滑入；willDisplay 播过即摘，不影响正常路径）。
    func clearStaggerEntries() {
        staggerInsertOrder.removeAll()
        staggerInsertFirstLoad = false
        // N3：切日错峰队列与组头淡入标志同生命周期，一并清掉，
        // 防旧队列在新数据行上重播（已有元素不重播）。
        daySwitchStagger.removeAll()
        daySwitchTitleFade = false
        daySwitchArrivalKey = nil
        daySwitchSlideDirection = nil
    }
    private var trashCountValue = 0
    /// B5：回收站计数是否已知——首屏/增量刷新取到服务端值或缓存恢复后为真；
    /// 为假时彻底删除不做本地 -1，回落整页重拉校验，不谎报。
    private var trashCountKnown = false
    private var countsValue: TlCounts?
    private var loginNotified = false

    private var calendarCache: [String: BearyCalendarMonthResponse] = [:]
    private var calendarFetching: Set<String> = []
    private var calendarFailed: Set<String> = []
    /// r17-C1：跨日恢复的月份 key——落盘 streak 是服务端按落盘当天算的，
    /// 跨日后未重新确认，统计行不报该 streak（只报本月篇数），直至刷新到达。
    private var calendarStreakUnknownKeys: Set<String> = []
    /// r17-C1：已尝试过落盘恢复的月份 key（无文件时不再重复读盘；
    /// 账号切换清掉；invalidateStatsLine 不清——删缓存后走网络重拉，
    /// 不得用旧落盘把刚失效的缓存顶回去）。
    private var calendarSnapshotRestoreTried: Set<String> = []
    /// 64 包反馈修（第 3 项）+ 本批新规矩：统计行已渲染数值（streak|monthTotal，
    /// 失败/空态另计）。签名故意不含月份 key——切月时数值不变即一字不碰，
    /// 旧签名含月份 key 是闪的根因（数值未变仍整行重建）。
    /// 签名只在写新日记时由 invalidateStatsLine 清掉（删除/回收站恢复走
    /// refreshAfterDetailChange 强制重拉，值变了签名自然不同、无需另清）。
    private var calendarMode: BearyCalendarCardView.ViewMode = .week
    private var calendarAnchor: (year: Int, month: Int, day: Int)?
    private var calendarDisplayedMonth: (year: Int, month: Int)?
    private var selectedDayKey: String? { didSet { cachedSections = nil } }
    /// 第 3 项翻周/翻月选区跟随：新视图月份缓存未到齐时挂起，到达后在
    /// fetchCalendarMonth 回包里重试（tryStepFollowSelection）。
    private var pendingStepFollow = false
    /// 第 4 项 calFixSel 守卫：删除后（refreshAfterDetailChange 置位）或
    /// 月份补拉到达后复核选中日计数；2026-11-04 不跳日口径：计数为 null/0
    /// 也不跳转、不清选区，只清挂起、走正常空态（平时月份到达本就不触发）。
    private var pendingFixSelCheck = false
    /// 第 2 项 A 初次进入 / 下拉刷新守卫：只在 viewDidLoad 与自定义下拉刷新
    /// 两处设置；2026-11-04 不跳日口径：选中日无日记时不再跳最近有篇日，
    /// 只清挂起、走正常空态。故意不用 pendingFixSelCheck 承载，
    /// 避免守卫漏到翻页（tryStepFollowSelection）路径：翻页到全无有篇日时
    /// 必须保留原选区，本标志在当日/月份回包到达时即被消费或清掉。
    private var pendingEntryJumpCheck = false
    /// 6A gotoEntry 定位挂起：定位目标 id + 目标北京日；当日回包尾部消费一次。
    /// 用户手动切日（非定位触发的 selectDay）即作废，避免之后无故跳转。
    private var pendingLocateEntryId: String?
    private var pendingLocateDayKey: String?
    /// 6A：本次 selectDay 是否由定位触发（是则保留 pending，否则清掉）。
    private var locateDaySelection = false
    /// 第 5 项公开/取消在途去重（同篇重复点按只发一次请求）。
    private var publishBusyIds: Set<String> = []
    /// 归档在途去重（与 publishBusyIds 同口径：同篇重复点按只发一次请求）。
    private var archiveBusyIds: Set<String> = []

    private var dayEntries: [Entry] = [] { didSet { cachedSections = nil } }
    private var dayState = LoadState.idle
    private var dayKeyForLoad: String?
    /// 按日请求递增序号：快速切日 A→B→A 时，切回 A 的新请求会把 dayKeyForLoad
    /// 置回 A，旧 A 回包只验日期反而能通过；序号让旧回包一律作废（账号、
    /// 筛子档、dayKey 校验原样保留）。
    private var dayLoadSeq = 0
    private var dayEntriesKey: String?
    /// N2：已加载过的当日数据缓存（key=北京日，value=该日成功回包的条目）。
    /// 日历缓存（calendarCache）只含计数、不含条目，故切日此前必重拉；
    /// 本缓存只由 fetchDayEntries 成功回包写入，失败不写、不污染。
    /// 缓存是“先显示、后台再对齐”的底子，过期由每次切日的静默刷新纠正，
    /// 不设 TTL（当日数据变化只来自本人的写/删/公开操作，见删除时的清缓存）。
    private var dayEntriesCache: [String: [Entry]] = [:]
    /// 日缓存版本（key=北京日）：每次经 cacheDayEntries 的权威写缓存都 +1；
    /// 相邻日预取发出时捕获当时版本，回调写缓存前比对——期间主动加载已写过
    /// 该日缓存时版本已变，旧预取拒写，不覆盖新数据。预取写缓存本身也推进
    /// 版本，使更早的预取同样被拒；预取从不阻塞主动加载，只丢弃自己的写。
    private var dayCacheVersions: [String: Int] = [:]
    /// 全量同步落盘：落盘是 dayEntriesCache 的持久层，不是第二套真相——
    /// 读顺序永远是内存 → 落盘 → 网络；每次网络日成功都同时写内存与落盘。
    private func cacheDayEntries(key: String, entries: [Entry]) {
        dayCacheVersions[key, default: 0] += 1
        dayEntriesCache[key] = entries
        if let uid = SessionManager.shared.currentUser?.id {
            // 落盘写走同步队列（不卡主线程，同时记写盘代际供全量同步提交守卫判断）；
            // 内存态已同步更新，UI 不等落盘。
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyEntrySyncStore.saveDay(accountId: uid, dayKey: key, entries: entries)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "saveDay failed account=%d day=%@", uid, key) }
            }
        }
    }
    /// 审计四轮增量 06：切日落盘读专用串行队列——单日落盘文件通常不大，
    /// 但 Data(contentsOf:)＋JSON 解码仍在切日首帧上；内存未命中时读盘
    /// 改走这里，回主线程后按代次/选中日/账号复核再更新面板。
    private let dayDiskReadQueue = DispatchQueue(label: "beary.timeline.day-disk-read")
    /// R15 P2-7：切日磁盘预读在途集合（key=北京日；与正向单槽无关，
    /// 同日只读一次，读完即摘，失败不留痕）。
    private var dayDiskLoadInFlight: Set<String> = []
    /// R15 P2-7：点日期即准备数据——内存未命中时把落盘读 + 解码放到后台
    /// （BearyEntrySync.swift:78–81 的 loadDay 是纯同步实现，
    /// Data(contentsOf:) + JSONDecoder.decode，旧路在主线程调它会卡住切日），
    /// 与旧日退场动画并行；读到后回主线程回填内存缓存（与旧同步回填
    /// 同款语义），退场结束的提交只读内存，永不在主线程碰磁盘。
    /// 校验：日缓存是全部档行；回填前比对账号（uid 分桶，中途切号的旧账号
    /// 落盘绝不写进新账号缓存）与日期（按 key 回填），并复用日缓存版本
    /// 检查（与相邻日预取同款）：期间网络已写过该日则版本已变、或槽位
    /// 已被占，迟到的磁盘结果拒写，不覆盖新数据。
    private func prepareDayEntriesInBackground(key: String) {
        guard dayEntriesCache[key] == nil,
              !dayDiskLoadInFlight.contains(key),
              let uid = SessionManager.shared.currentUser?.id else { return }
        dayDiskLoadInFlight.insert(key)
        // 缓存版本快照：发出时记下该日版本，回调写缓存前比对——期间
        // 主动加载已写过该日时版本已变，旧预读直接拒写，不覆盖新缓存。
        let requestCacheVersion = dayCacheVersions[key] ?? 0
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let disk = BearyEntrySyncStore.loadDay(accountId: uid, dayKey: key)
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.dayDiskLoadInFlight.remove(key)
                guard SessionManager.shared.currentUser?.id == uid else { return }
                guard (self.dayCacheVersions[key] ?? 0) == requestCacheVersion else { return }
                guard self.dayEntriesCache[key] == nil else { return }
                if let disk = disk {
                    self.dayEntriesCache[key] = disk
                }
            }
        }
    }
    /// 账号切换时清日缓存：内存日缓存与预取在途集合都不跨账号（落盘已按 uid
    /// 分桶，不动）；由 SceneDelegate onUserChanged 的 userChanged 分支在
    /// reloadTimeline 之前调用，登录与退出两个方向都覆盖。时间线 VC 换账号
    /// 不重建，故必须显式清，否则新账号当日面板会先闪出旧账号的日缓存。
    func clearDayCacheForAccountChange() {
        dayEntriesCache.removeAll()
        dayCacheVersions.removeAll()
        dayPrefetchInFlight.removeAll()
        // R15 P2-7：磁盘预读在途集合同样清——旧账号的读在回填前有 uid 校验
        // 不会污染新账号，但不占位，新账号同日可立即重读。
        dayDiskLoadInFlight.removeAll()
        // r17-C1：内存月历缓存同样不跨账号（此前只清日缓存；旧号的圆点/
        // 统计会先闪在新号页上，直至网络回包纠正）。落盘按 uid 分桶不动，
        // 切号后恢复走新号自己的落盘（见 fetchCalendarMonthsForCurrentView）。
        calendarCache.removeAll()
        calendarFailed.removeAll()
        calendarStreakUnknownKeys.removeAll()
        calendarSnapshotRestoreTried.removeAll()
    }
    /// 相邻日预取在途集合（key=北京日）：独立通道专用，与正向单槽
    /// （dayKeyForLoad + dayState）完全分开；同日只发一次，失败不留痕。
    private var dayPrefetchInFlight: Set<String> = []
    /// 换日滑入方向：以新旧选中日（yyyy-MM-dd，可直接按字典序比）比较定——
    /// 新日更早往下翻、更晚往上翻。
    private enum DaySwitchSlideDirection {
        case earlier  // 新日更早：往下翻，新行自下方（+y）滑入
        case later    // 新日更晚：往上翻，新行自上方（−y）滑入
    }
    /// N3：切日入场错峰队列（willDisplay 起播，播过即摘；代际见
    /// daySwitchGeneration，与分页 staggerInsertOrder 同机制不同队列，
    /// 步进 0.03s、封顶 0.24s，下偏 6pt）。selectDay / 清选区 / 整表重载时清掉。
    /// 切日行仍走本口径（与月历一致），不套首屏入场配置。
    private var daySwitchStagger: [IndexPath: Int] = [:]
    private var daySwitchGeneration = 0
    /// 换日定向滑入方向：新日更早往下翻（行自下方滑入）、更晚往上翻（行自上方滑入），
    /// 以新旧选中日比较定（selectDay 里置位，提交与回包到达分支共用）。
    /// 置位时 willDisplay 不走逐行错峰，整版同向齐滑 0.26s；减动效时不置位；
    /// 与 daySwitchStagger 同生命周期（clearStaggerEntries 清掉）。
    private var daySwitchSlideDirection: DaySwitchSlideDirection?
    /// N3：切日组头淡入一次性标志（willDisplayHeaderView 消费一次，不重播）。
    private var daySwitchTitleFade = false
    /// N3：切日回包到达时的入场错峰归属（仅 clear:true 的换日回包设置，
    /// 回包消费后清掉；非换日回包不设，避免旧队列在刷新行上重播）。
    private var daySwitchArrivalKey: String?

    // MARK: - 视图

    private lazy var tableView: UITableView = {
        // 不吸顶（第 10 项）：grouped 风格的 section header 随内容滚动、不悬浮；
        // plain 的悬浮吸顶是问题根源。sectionHeaderTopPadding 置 0，避免 grouped
        // 默认的首组顶距改变原有纵向节奏；其余布局（自定义头视图、行高、表头）不变。
        let tv = UITableView(frame: .zero, style: .grouped)
        tv.sectionHeaderTopPadding = 0
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = BearyColors.bg
        tv.separatorStyle = .none
        tv.rowHeight = UITableView.automaticDimension
        tv.estimatedRowHeight = 180
        tv.estimatedSectionHeaderHeight = 40
        tv.contentInset = UIEdgeInsets(top: 0, left: 0, bottom: BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom), right: 0)
        tv.scrollIndicatorInsets = tv.contentInset
        // 顶栏透度批：与 Feed 同理，表框贴页顶（view.top），关自动调整使属性内边距即视觉顶距。
        tv.contentInsetAdjustmentBehavior = .never
        // 116 后扫查：与广场/个人页同口径——关掉 delaysContentTouches，滚动容器里的点按立即响应，不等滚动判定。
        tv.delaysContentTouches = false
        // 2026-11-14 Li 定：减速不设 .fast，与我的页一致走默认 .normal，
        // 一甩滑得远、手感统一（原跟手批 .fast 让时间线一甩就停）。
        tv.register(BearyTimelineCell.self, forCellReuseIdentifier: BearyTimelineCell.reuseIdentifier)
        tv.delegate = self
        tv.dataSource = self
        // E-P1-9：离屏 300px 预加载（见 tableView(_:prefetchRowsAt:)），
        // 与 BearyFeedViewController :678 同口径。
        tv.prefetchDataSource = self
        // 自定义下拉头（消息页同款，见 pullView）：表内子视图，平时藏在内容上方，
        // 不再用 UIRefreshControl——标准刷新头会把 32pt 图标钉在刷新头正中心，
        // 时间线表框贴页顶 + 收起顶距只有安全区本身时，小拉动图标中心落在
        // 安全区顶 -30pt 附近，正好被灵动岛遮挡。
        tv.addSubview(pullView)
        return tv
    }()

    /// 下拉刷新指示：官方刷新图标（32pt，全 App 统一 icon_refresh）。
    private let refreshIconView = BearyRefreshIconView()

    /// 已有内容刷新失败条（RefreshFailedBanner，四页共用）：已有内容时首拉失败不 toast、
    /// 不清列表，内容顶下方出“未能刷新 · 重试”常驻条；成功或下次刷新时收起。
    /// 显隐只切换表顶约束，不碰 contentOffset、不清列表。
    private let refreshFailedBanner = RefreshFailedBanner(retryAccessibilityHint: "重新拉取时间线列表，不改变当前列表位置")
    private var refreshFailedBannerTopConstraint: NSLayoutConstraint?
    private var tableViewTopToViewTopConstraint: NSLayoutConstraint?
    private var tableViewTopToBannerConstraint: NSLayoutConstraint?
    /// 自定义下拉刷新进行中标志（消息页 isCustomPullRefreshing 同款）。
    private var isCustomPullRefreshing: Bool { pullRefreshController.isRefreshing }
    /// 自定义下拉刷新接线共享件：四页 begin／endCustomPullRefresh 的同形骨架（见 CustomPullRefreshController）。
    private lazy var pullRefreshController = CustomPullRefreshController(endBehavior: .holdThroughRetract)
    private var pullEngageTranslation: CGFloat?

    /// 自定义下拉指示器（消息页 pullView 同款口径）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 图标底边 -14、不拦截触摸；刷新中改固定 84 高。
    /// 时间线与消息页的区别只在基线：本页表框贴页顶、contentInset.top 基线是
    /// 安全区顶（收起态），不是消息页的 0，所以指示器屏内底边 = 安全区顶 + 指示高，
    /// 满指示 80pt 时图标中心落在安全区顶 +50pt 左右，灵动岛下方。
    /// 另一区别在裁剪：消息页表框顶 = 安全区顶，早期图标被表框裁掉；本页
    /// 表框贴页顶裁不掉，故 updateCustomPullIndicator 里用 alpha 门模拟裁剪
    /// （指示高 ≤30 时图标 alpha 强制 0）。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.bg
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(refreshIconView)
        NSLayoutConstraint.activate([
            refreshIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            refreshIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            refreshIconView.widthAnchor.constraint(equalToConstant: 32),
            refreshIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    /// 表头容器：标题行 + 统计小字 + 连续写作行 + 日历卡 + 筛选行。
    /// 用 tableHeaderView 承载（随列表一起滚走，不常驻占位）；高度每次渲染后重算。
    /// 统计小字 + 连续写作行紧贴标题「时间线」下方（2026-11-12 Li 定位置）。
    /// TL-7：当日列表不替换整个时间线，而是表格的
    /// 第一个分区（当日面板），时间线分区紧随其后（与网页 #calDay + #tlBody 并存一致）。
    /// 顶栏透度批：容器最后一次发来的栏态（viewDidLayoutSubviews 安全区变化时按此重算）。
    private var headerTopInsetVisible = false
    /// 追加项二：悬浮日期头（标准 sticky section header）。表保持 grouped
    /// 不动（第 10 项红线：不得改回 plain 悬浮吸顶），悬浮视图是 VC view 上
    /// 的独立覆盖层，只跟随滚动偏移显隐与顶替，不参与表布局、不拦截触摸。
    /// 顶替裁剪容器：钉在安全区顶沿、clipsToBounds，吸顶条在容器内用
    /// transform 上移顶替，滑出安全区的部分被容器裁掉——旧日期是渐渐被裁没，
    /// 永不滑进状态栏区；换日时旧条已被全裁，位移归零无可见跳变。
    private let stickyHeaderContainer = UIView()
    private let stickyHeaderView = UIView()
    private let stickyHeaderLabel = UILabel()
    // 吸顶头状态栏区底色：只盖 view 顶到安全区顶沿这一段（吸顶头自身已盖安全区下方）。
    // 常驻不随吸顶头显隐：换日期头那一下吸顶头会先藏后显，若底色同显同隐，
    // 藏的那几帧里正在滑进状态栏区的日记内容就会从状态栏区透出来（本次根因）。
    // 底色与页面底同色，常驻在视觉上无变化，只堵透底。
    private let statusBarBgView = UIView()
    private var stickyHeaderCurrentSection: Int?
    private var stickyHeaderCurrentTitle: String?
    private let headerContainer = UIView()
    private let countsLabel = UILabel()
    /// 计数行最小高度约束（跳动修）：行高钉死一行，见 buildHeader 内注释；
    /// 字号变化时在 traitCollectionDidChange 里随新字号重算。
    private var countsLabelMinHeightConstraint: NSLayoutConstraint?
    private let calendarCard = BearyCalendarCardView()
    /// 写一笔速写器（v14 改版）：写选中那天的日记；2026-12-01 改版后
    /// 不再挂在表头，改为当日面板第 0 行（分组标题正下方）。
    private let inlineComposer = BearyInlineComposerView()
    /// 写一笔速写器是否聚焦（键盘处理与写一笔行高度重算用）。
    private var inlineComposerFocused = false
    /// 写一笔行显隐（2026-12-01 Li 定：游客态隐藏写日记入口）：
    /// 与 updateInlineComposerVisibility 同步；行号换算一律走本组 helper。
    private var composerRowVisible = true
    /// 当日面板的写一笔行数（显示 1、隐藏 0）；其余组恒为 0。
    private var composerRowCount: Int { composerRowVisible ? 1 : 0 }
    /// 置顶区分区标识：dayKey 哨兵（"__pinned__"），不与任何真实日期键
    /// "YYYY-MM-DD" 重叠。置顶区不另起 struct、不改 DaySection，沿现有分区
    /// 结构走；当日面板改按 dayKey 认（== selectedDayKey），不再按 section 0
    /// 认——置顶区在最前面时会把面板顶到第 1 组。
    private static let pinnedSectionDayKey = "__pinned__"

    /// 是否置顶区：按哨兵 dayKey 认；调用方传对应快照（新／旧）。
    private func isPinnedSection(_ section: Int, in sections: [DaySection]) -> Bool {
        sections.indices.contains(section) && sections[section].dayKey == Self.pinnedSectionDayKey
    }

    /// 是否当日面板：dayKey == selectedDayKey。日期组永不取该键（循环里
    /// 已跳过选中日），置顶区取哨兵键，故唯一；调用方传对应快照。
    private func isDayPanelSection(_ section: Int, in sections: [DaySection]) -> Bool {
        guard let key = selectedDayKey else { return false }
        return sections.indices.contains(section) && sections[section].dayKey == key
    }

    /// 当日面板在给定快照里的序号；无选中日时为 nil。
    private func dayPanelSectionIndex(in sections: [DaySection]) -> Int? {
        guard let key = selectedDayKey else { return nil }
        return sections.firstIndex { $0.dayKey == key }
    }

    /// 是否写一笔行：当日面板的第 0 行，且行未被游客态隐藏。
    private func isComposerRow(_ indexPath: IndexPath) -> Bool {
        isDayPanelSection(indexPath.section, in: currentSections()) && composerRowVisible && indexPath.row == 0
    }
    /// 条目序号 → 表行号：当日面板行号 = 序号 + 写一笔行（若有）；其余组行号即序号。
    private func tableRow(forEntryRow row: Int, section: Int) -> Int {
        isDayPanelSection(section, in: currentSections()) ? row + composerRowCount : row
    }
    private func tableIndexPath(forEntryRow row: Int, section: Int) -> IndexPath {
        IndexPath(row: tableRow(forEntryRow: row, section: section), section: section)
    }
    /// 表行号 → 条目序号：当日面板减去写一笔行；写一笔行本身返回 nil。
    private func entryRow(forTableRow row: Int, section: Int) -> Int? {
        if isDayPanelSection(section, in: currentSections()) {
            let entryRow = row - composerRowCount
            return entryRow >= 0 ? entryRow : nil
        }
        return row
    }
    /// 当日面板期望行数（条目数 + 写一笔行）；其余组即条目数。供 diff／删行
    /// 的“表已渲染行数与旧快照一致”校验用。
    private func expectedRowCount(for section: Int, entriesCount: Int) -> Int {
        isDayPanelSection(section, in: currentSections()) ? entriesCount + composerRowCount : entriesCount
    }
    /// 写一笔行宿主 cell：单例（不走 dequeue）——速写器是唯一实例，
    /// 若随 cell 复用反复移出/挂回，聚焦时移出 superview 会丢第一响应；
    /// 固定宿主后 reloadData 只复用同一 cell，输入态不受表重载影响。
    private lazy var composerHostCell: UITableViewCell = {
        let cell = UITableViewCell(style: .default, reuseIdentifier: "BearyComposerCell")
        cell.selectionStyle = .none
        cell.backgroundColor = .clear
        cell.contentView.backgroundColor = .clear
        inlineComposer.translatesAutoresizingMaskIntoConstraints = false
        cell.contentView.addSubview(inlineComposer)
        NSLayoutConstraint.activate([
            inlineComposer.topAnchor.constraint(equalTo: cell.contentView.topAnchor, constant: 12),
            inlineComposer.leadingAnchor.constraint(equalTo: cell.contentView.leadingAnchor, constant: 16),
            inlineComposer.trailingAnchor.constraint(equalTo: cell.contentView.trailingAnchor, constant: -16),
            inlineComposer.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor, constant: -12),
        ])
        return cell
    }()
    private var lastHeaderWidth: CGFloat = 0

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildHeader()
        view.addSubview(tableView)
        // 已有内容刷新失败条（RefreshFailedBanner，四页共用）：常驻于内容顶下方、列表上方
        //（非弹框、非 toast，失败不消失直至下次成功）；点“重试”走下拉同入口，
        // 只重拉，不改列表与滚动位置。
        refreshFailedBanner.onRetry = { [weak self] in self?.reloadTimeline(keepSelectedDay: true) }
        view.addSubview(refreshFailedBanner)
        refreshFailedBannerTopConstraint = refreshFailedBanner.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: (headerTopInsetVisible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset)
        refreshFailedBannerTopConstraint?.isActive = true
        tableViewTopToViewTopConstraint = tableView.topAnchor.constraint(equalTo: view.topAnchor)
        tableViewTopToBannerConstraint = tableView.topAnchor.constraint(equalTo: refreshFailedBanner.bottomAnchor)
        tableViewTopToViewTopConstraint?.isActive = true
        NSLayoutConstraint.activate([
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            refreshFailedBanner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            refreshFailedBanner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        setupStickyHeader()
        // R15-L1：悬浮日历失败横幅已由卡内重试行取代，不再建横幅；
        // 旧 loadMoreButton 已由 BearyLoadMoreFooterView 取代（#924），此处不再配按钮样式。
        // 审计 P2-20：时间线监听拉黑/举报即时清行并清 quoteCache。
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidBlockUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleBlockedUserNotification(_:)), name: .bearyDidReportUser, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleReportedEntryNotification(_:)), name: .bearyDidReportEntry, object: nil)
        // 开发者模式变化：日期 / 假日记 / 强制态 / 字号（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // 发布后补拉待办变迁（第三批体验检查第 1 项）：选中日有待办入队/落盘时刷新当日面板（表头“同步中”）。
        NotificationCenter.default.addObserver(self, selector: #selector(handlePendingRefetchChanged(_:)), name: .bearyPendingRefetchDidChange, object: nil)
        // 账号变化时重算写一笔速写器显隐（2026-12-01 Li 定：游客态隐藏写日记入口）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleUserChanged), name: .bearyUserDidChange, object: nil)
        // 图片排版切档时重刷各行（设置里改完当场生效，含老日记）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleImageLayoutChanged), name: BearyImageLayout.didChangeNotification, object: nil)
        // G15 toast 已委托 B 批统一 BearyToast（见 showTimelineToast），
        // 此处不再建常驻 toast 容器。
        // v14 改版：写一笔键盘处理——聚焦时底部内边距顶起键盘高、把速写器
        // 滚入可见区；收起时恢复（时间线此前无任何键盘监听）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleKeyboardWillShow(_:)), name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(handleKeyboardWillHide(_:)), name: UIResponder.keyboardWillHideNotification, object: nil)
        // 第 2 项 A 调用点 1/2（初次进入）：置守卫挂起；2026-11-04 不跳日口径：
        // 选中日（今天）无日记时不再跳最近有篇日，只清挂起、走正常空态；
        // 标志不放在 reloadTimeline 内，以免空态重试等其他 reloadTimeline
        // 调用点也被接上守卫。
        pendingEntryJumpCheck = true
        initialLoadStarted = true
        loadTimelineCachedOrRefresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 冷启动框架先行：宽一就绪即先画日历框、并行拉当月数据，不等时间线
        // 首拉完成（此前日历格要等首拉 completion 才出现、表头随之跳高，整页
        // 被拖后腿）。月份数据无落盘缓存（仅内存），故首屏格子先以加载占位
        // 画出、回包后填圆点；时间线快照的缓存先行已由审计 13 实现，本支不动。
        // 延后逻辑（deferredCalendarFetch）保留：已在途/已缓存时其后补调是
        // no-op，失败时仍由它重试，不改原有重试语义。
        if !calendarFramePrimed, tableView.bounds.width > 0 {
            calendarFramePrimed = true
            if calendarAnchor == nil {
                calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
            }
            if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
                calendarDisplayedMonth = (anchor.year, anchor.month)
            }
            if selectedDayKey == nil, let today = BearyBeijingDay.todayComponents(timeZone: .current) {
                selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            }
            renderCalendar()
            updateInlineComposerDay()
            fetchCalendarMonthsForCurrentView()
        }
        // 顶栏透度批：安全区变化时按已存栏态重算（容器 viewDidLayoutSubviews 也会重发，双重 no-op）。
        // 自定义下拉刷新进行中 applyHeaderTopInset 有守卫不改写内边距，但 pullView
        // 宽度仍需跟随旋转/分屏宽度（消息页同款宽度同步）。
        applyHeaderTopInset(visible: headerTopInsetVisible)
        if pullView.frame.width != tableView.bounds.width {
            pullView.frame.size.width = tableView.bounds.width
        }
        // 宽为 0 时丢弃的表头高度重算在此消费：宽一就绪即重算。
        if headerHeightNeedsRefresh, tableView.bounds.width > 0 {
            refreshHeaderHeight()
        }
        if abs(tableView.bounds.width - lastHeaderWidth) > 0.5 {
            refreshHeaderHeight()
            updateStickyHeader()
            return
        }
        // 表头拟合高度只在布局后才最终落定（随宽度走）。若拟合高度与当前
        // 表头高度不一致则刷新；若一致，只恢复 fittingHeaderHeight 临时
        // 清零的高度（不重赋值，不会循环：刷新后高度已一致）。
        let oldHeight = headerContainer.frame.height
        let fitting = fittingHeaderHeight()
        if abs(fitting - oldHeight) > 0.5 {
            refreshHeaderHeight()
        } else {
            headerContainer.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: oldHeight)
        }
        // 追加项二：布局落定后重算悬浮头（旋转/安全区变化/重载后跟随）。
        updateStickyHeader()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 游客态隐藏写一笔速写器（2026-12-01 Li 定）：回页时按当前登录态重算。
        updateInlineComposerVisibility()
        // 回到本页时栏恢复可见（不带动画，避免进页先闪一下栏）。
        // setChromeHidden 由容器 lane 在 SceneDelegate.swift 提供，本文件只调用。
        // 下滑藏栏已拆除（第 11 项）：底栏分段器与 FAB 常驻，不再按滚动方向藏栏。
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
    }


    /// 切页生命周期 7 号（最小化）：容器切页只改 isHidden，本回调不触发，
    /// 故容器 showPage 在离页/进页时显式调这两个钩子
    ///（栏恢复已有 showPage 的 setBarsVisible/setHeaderVisible 兜底，不重复）。
    func pageDidEnter() {
        // 80 包 A5：进页恢复可见行表情播放（与 stopVisibleEmotes 对称）。
        resumeVisibleEmotes()
        // 底栏复位：时间线页从不藏栏；首页/个人页下滚藏栏后，离场页减速尾巴
        // 的滚动回调可能在切页恢复之后又藏一次，而时间线滚动/筛子/跳转原先
        // 都不碰栏，栏一旦藏住便无恢复路径。进页、切档、跳转、刷新完成四处
        // 均显式亮回（animated:false，不与在途动画打架），不靠“再滚一下”。
        restoreChromeAfterTimelineAction()
    }


    func pageDidLeave() {
    }

    /// 底栏复位（时间线页从不藏栏，故任何时刻亮回都是正确态；animated:false
    /// 直达终值，不与在途 0.26s 栏动画打架）。
    /// 可见性守卫：本页被切走（isHidden）或不在窗内时不碰栏——否则后台
    /// 首拉回包会在首页下滚藏栏后又把栏亮出来，破坏首页滚动藏栏。
    private func restoreChromeAfterTimelineAction() {
        guard view.window != nil, !view.isHidden else { return }
        SceneDelegate.chrome?.setChromeHidden(false, animated: false)
    }

    /// 动画批 11 号：切 tab 离页时停掉本页可见行全部表情（容器只改 isHidden，
    /// 不触发 didEndDisplaying、不离窗，播放器侧无法自停）。
    func stopVisibleEmotes() {
        for cell in tableView.visibleCells {
            cell.stopAllBearyEmotes()
        }
        // 秒开批·图片预热：离页即停，不在后台页继续下缩略图。
        BearyImagePrefetcher.shared.cancel()
    }

    /// 80 包 A5：与 stopVisibleEmotes 对称的恢复入口：
    /// 只恢复可见行内 BearyEmoteView 的播放，不重播整页入场。
    /// 唯一进页入口是 pageDidEnter（其内调本方法）；容器切回时间线只调
    /// pageDidEnter，勿再另调本方法，否则可见行恢复跑两遍。
    func resumeVisibleEmotes() {
        func resume(_ view: UIView) {
            if let emote = view as? BearyEmoteView { emote.play() }
            for sub in view.subviews { resume(sub) }
        }
        for cell in tableView.visibleCells { resume(cell) }
        prefetchNextScreen()
    }

    /// 秒开批·图片预热：分区表先展平成顺序模型，再以最后可见行
    /// 的展平下标为锚点预热下一屏（切回本页时锚点即上次滑到的位置）。
    private func prefetchNextScreen() {
        let sections = currentSections()
        var flat: [Entry] = []
        var flatIndexByPath: [IndexPath: Int] = [:]
        for (section, sec) in sections.enumerated() {
            for (row, entry) in sec.entries.enumerated() {
                flatIndexByPath[tableIndexPath(forEntryRow: row, section: section)] = flat.count
                flat.append(entry)
            }
        }
        let last = (tableView.indexPathsForVisibleRows ?? []).compactMap { flatIndexByPath[$0] }.max() ?? -1
        BearyImagePrefetcher.shared.prefetch(entries: flat, lastVisibleIndex: last, viewerId: SessionManager.shared.currentUser?.id)
    }

    /// 动画批 11 号离屏停播：行离屏即停其全部表情（含心情位）。
    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        cell.stopAllBearyEmotes()
    }

    deinit {
        NotificationCenter.default.removeObserver(self, name: .bearyDidBlockUser, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyDidReportUser, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyDidReportEntry, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillShowNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: UIResponder.keyboardWillHideNotification, object: nil)
        NotificationCenter.default.removeObserver(self, name: .bearyUserDidChange, object: nil)
        NotificationCenter.default.removeObserver(self, name: BearyImageLayout.didChangeNotification, object: nil)
    }

    // MARK: - 写一笔键盘处理（v14 改版）

    /// 键盘升起：底部内边距顶起键盘高（减安全区底），速写器聚焦时把
    /// 写一笔行滚入可见区（速写器在当日面板首行，frame 经 convert
    /// 换算到表坐标后用 contentOffset 直设）；只在速写器聚焦时顶，
    /// 其他输入源（如搜索）不抢。
    @objc private func handleKeyboardWillShow(_ note: Notification) {
        guard inlineComposerFocused,
              let frameValue = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let keyboardHeight = frameValue.cgRectValue.height
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? Int(UIView.AnimationOptions.curveEaseOut.rawValue)
        let options = UIView.AnimationOptions(rawValue: UInt(curveRaw << 16))
        let bottomInset = max(keyboardHeight - view.safeAreaInsets.bottom, 0)
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: {
            self.tableView.contentInset.bottom = bottomInset
            self.tableView.scrollIndicatorInsets.bottom = bottomInset
        }, completion: nil)
        // 速写器在当日面板首行：键盘升起后把它滚到键盘上方可见区。
        let composerFrame = inlineComposer.convert(inlineComposer.bounds, to: tableView)
        let visibleBottom = tableView.bounds.height - bottomInset
        if composerFrame.maxY > visibleBottom {
            var offset = tableView.contentOffset
            offset.y += composerFrame.maxY - visibleBottom + 12
            tableView.setContentOffset(offset, animated: true)
        }
    }

    @objc private func handleKeyboardWillHide(_ note: Notification) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? BearyMotion.normal
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.intValue ?? Int(UIView.AnimationOptions.curveEaseOut.rawValue)
        let options = UIView.AnimationOptions(rawValue: UInt(curveRaw << 16))
        UIView.animate(withDuration: duration, delay: 0, options: options, animations: {
            self.tableView.contentInset.bottom = 0
            self.tableView.scrollIndicatorInsets.bottom = 0
        }, completion: nil)
    }

    // MARK: - 写一笔发布（v14 改版）

    /// 速写器日期同步：选中日、该天有无日记、是否未来日（锁输入）。
    /// 漏斗：selectDay（两处）＋fetchDayEntries 回包（成功/失败）＋首屏初建。
    private func updateInlineComposerDay() {
        let key = selectedDayKey
        var isFuture = false
        if let key = key {
            let parts = key.split(separator: "-")
            if parts.count == 3,
               let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
               let todayNumber = BearyBeijingDay.todayNumber(),
               let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) {
                isFuture = dayNumber > todayNumber
            }
        }
        inlineComposer.updateDay(selectedDayKey: key, hasEntries: !dayEntries.isEmpty, isFuture: isFuture)
    }

    /// 写一笔行显隐（2026-12-01 Li 定：游客态隐藏写日记入口）。
    /// 口径与容器 FAB 一致（isComposeEntryAllowedByLoginState 的同款判断，
    /// 本地免登（2026-12-07 Li 定）：写一笔行常显——未登录也能写日记，
    /// 草稿存本地 -1 桶；发布仍走服务端，编辑器内发布时未登录会走登录门。
    /// 写一笔行在当日面板占 1 行，显隐即增/删该行：分区已建起时
    /// 重载面板分区；分区尚未建起（未选日）时只改标志，后续建分区即按新态行数渲染。
    private func updateInlineComposerVisibility() {
        let shouldShow = true
        guard shouldShow != composerRowVisible else { return }
        // 行数快照：显隐翻转前当日面板分区的已渲染行数（条目数＋旧写一笔行），
        // 供分区重载核对——/me 回包等异步回调里翻转时，若当日回包／删帖批
        // 更新还没落定，直接 reloadSections(面板分区）会 Invalid number of rows。
        let oldPanelRowCount = dayEntries.count + composerRowCount
        composerRowVisible = shouldShow
        guard selectedDayKey != nil, tableView.numberOfSections > 0 else { return }
        if !reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .none) {
            tableView.reloadData()
        }
    }

    /// 写一笔行高度重算：速写器内容变高（多行文字／发布行展开）时，
    /// 以 begin/endUpdates 重算自动行高（旧口径 refreshHeaderHeight
    /// 随速写器移出表头而废止）。
    private func refreshComposerRowHeight() {
        guard composerRowVisible, selectedDayKey != nil, tableView.numberOfSections > 0 else { return }
        tableView.beginUpdates()
        tableView.endUpdates()
    }

    /// 账号变化（登录／退出／切号）时重算速写器显隐（见 updateInlineComposerVisibility）。
    @objc private func handleUserChanged() {
        updateInlineComposerVisibility()
    }

    /// 图片排版切档：重载各行，configure 按新档排版图片区（行高自动重算）。
    @objc private func handleImageLayoutChanged() {
        tableView.reloadData()
    }

    /// 写一笔发布：快照字段顺序照抄编辑器 makePublishSnapshot；date 只在
    /// 选中日非今天时填 YYYY-MM-DD，今天填 nil 走旧口径；visibility 私密；
    /// 标题/心情/天气不填（正文里的 [mood:]/[gif:] 内联记号由服务端渲染口径
    /// 处理）；发布中心 pill 负责失败重试；成功回包清空速写器并刷新当日
    /// 面板、日历圆点与统计行。
    private func publishInlineComposer(_ draft: BearyInlineComposerDraft) {
        let clientReq = BearyDraftStore.newClientReq()
        let accountId = SessionManager.shared.currentUser?.id ?? BearyDraftStore.currentAccountId
        var publishDate: String?
        if let key = selectedDayKey,
           let today = BearyBeijingDay.todayComponents(),
           key != BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day) {
            publishDate = key
        }
        let snapshot = PublishSnapshot(
            content: draft.text,
            weather: nil,
            temperature: nil,
            quoteId: draft.quoteId,
            published: 0,
            visibility: "private",
            title: nil,
            tags: draft.tags.isEmpty ? nil : draft.tags,
            date: publishDate,
            locationName: draft.location?.name,
            locationDistrict: draft.location?.district,
            locationLatitude: draft.location?.latitude,
            locationLongitude: draft.location?.longitude,
            locationCountry: draft.location?.country,
            locationRegion: draft.location?.region,
            locationCity: draft.location?.city,
            locationStreet: draft.location?.street,
            tzName: TimeZone.current.identifier,
            clientReq: clientReq,
            originAccountId: accountId,
            draftId: nil,
            accountId: accountId,
            imageLocalFiles: draft.imageLocalFiles,
            images: draft.images
        )
        let job = BearyPublishJob(
            snapshot: snapshot,
            images: draft.images,
            publishTogether: false,
            publishToken: UUID(),
            sourceAlreadyPublished: false,
            hostView: view,
            onPublished: { [weak self] _, _ in
                guard let self = self else { return }
                self.inlineComposer.reset()
                self.showTimelineToast(message: NSLocalizedString("timeline.toast.published", comment: ""))
                self.invalidateStatsLine()
                self.fetchCalendarMonthsForCurrentView()
                if let key = self.selectedDayKey {
                    self.fetchDayEntries(key: key, clear: false)
                }
                self.reloadTimeline()
            },
            onRequireLogin: { [weak self] in
                self?.onRequireLogin?()
            },
            onOpenDraft: nil
        )
        BearyPublishCenter.shared.start(job: job)
    }

    /// 审计 P2-20：拉黑/举报广播到后即时清行——内存三处（timelineEntries/dayEntries/
    /// dayEntriesCache）与落盘同清（不进回收站：这只是隐藏，不是删除），引用缓存同清。
    @objc private func handleBlockedUserNotification(_ note: Notification) {
        guard let userId = note.object as? Int else { return }
        var removedIds: [String] = []
        for list in dayEntriesCache.values {
            for e in list where e.authorId == userId {
                if let id = e.id { removedIds.append(id) }
            }
        }
        for e in timelineEntries where e.authorId == userId {
            if let id = e.id, !removedIds.contains(id) { removedIds.append(id) }
        }
        guard !removedIds.isEmpty else { return }
        for id in removedIds { purgeTimelineEntry(entryId: id) }
        tableView.reloadData()
    }

    @objc private func handleReportedEntryNotification(_ note: Notification) {
        guard let entryId = note.object as? String, !entryId.isEmpty else { return }
        purgeTimelineEntry(entryId: entryId)
        BearyDiaryCardCell.quoteCache.removeValue(forKey: entryId)
        tableView.reloadData()
    }

    private func purgeTimelineEntry(entryId: String) {
        timelineEntries.removeAll { $0.id == entryId }
        dayEntries.removeAll { $0.id == entryId }
        for key in dayEntriesCache.keys {
            dayEntriesCache[key]?.removeAll { $0.id == entryId }
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyEntrySyncStore.removeEntry(accountId: uid, entryId: entryId)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "removeEntry failed account=%d entry=%@", uid, entryId) }
            }
        }
    }

    // MARK: - 对外入口（容器在 tab 切入/重进时调用）

    /// 顶栏透度批（容器调用，见 SceneDelegate.applyHeaderTopInsets）：主滚动视图即 tableView，
    /// 表框贴页顶 + .never，故属性内边距即视觉顶距：显示 = 安全区顶 + 60，收起 = 安全区顶
    /// （本页在容器里恒收起，显示值只在首页当前、时间线已建未亮时经容器统一发一次，切页时即改回收起）。
    /// 底内边距同步补安全区底（.never 后旧视觉底 = 90 + 安全区底）。本页无公开回顶方法、
    /// 再点当前 tab 口径（容器重拍分支）：已在顶部才刷新，否则只回顶（见 scrollToTop/isAtTop）。
    func applyHeaderTopInset(visible: Bool) {
        headerTopInsetVisible = visible
        // 自定义下拉刷新进行中不改写（消息页同款守卫）：刷新中内边距是基线 +84，
        // 容器重发顶距会打断指示器。
        guard !isCustomPullRefreshing else { return }
        let top = view.safeAreaInsets.top + (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        refreshFailedBannerTopConstraint?.constant = (visible ? 60 : 0) + BearyDeveloperMode.shared.devBannerInset
        let bottom = BearyChrome.chromeBottomInset(includesFab: true, width: view.bounds.width, safeAreaBottom: view.safeAreaInsets.bottom)
        if tableView.contentInset.top != top || tableView.contentInset.bottom != bottom {
            // 冷启动/首进回顶：内边距变大时偏移不动，标题行会顶进状态栏区
            //（首建时 inset 0→安全区顶、偏移仍停 0）；仅当正停在旧顶（容差
            // 1pt，与 isAtTop 同口径）才跟到新顶，深处滚动位置不动。
            let wasAtTop = tableView.contentOffset.y <= -tableView.contentInset.top + 1
            tableView.contentInset.top = top
            tableView.contentInset.bottom = bottom
            tableView.scrollIndicatorInsets.top = top
            tableView.scrollIndicatorInsets.bottom = bottom
            if wasAtTop {
                tableView.contentOffset = CGPoint(x: 0, y: -top)
            }
        }
    }

    /// keepSelectedDay=true 时保留当前选中日：跳过“重置为今天 + 拉今天当日”，
    /// 只拉一次最终选中日（G16 下拉刷新口径；默认 false 保持原有进页行为）。
    /// 再点当前 tab：回顶（与首页 scrollToTop 同口径，减动效直达）。
    func scrollToTop() {
        tableView.setContentOffset(CGPoint(x: 0, y: -tableView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 再点当前 tab 口径：offset 是否已在顶部容差（1pt）内；在顶部才刷新，否则只回顶。
    var isAtTop: Bool {
        tableView.contentOffset.y <= -tableView.contentInset.top + 1
    }

    /// 同 tab 连点刷新在途锁：首屏加载或自定义下拉头在途时，重拍刷新一律不重复触发
    /// （loadTimelineFirstPage 自身的在途跳过守卫是第二道）。
    var isRefreshingForRetap: Bool {
        timelineState == .loading || isCustomPullRefreshing
    }

    /// 账号隔离 9 号：keepDay 时同时保留旧内容——不清时间线模型、不动
    /// timelineState、不清当日面板，首屏回包经行 diff 更新；失败时旧内容
    /// 原样保留（失败/加载态只在空表时渲染特殊态，见 3617 一带，故不闪白）。
    /// 110：冷启动缓存优先（SWR 口径：先画缓存、后台静默刷新）。
    /// 时间线此前无首屏磁盘缓存：每次冷启动都清表 + 全量重拉首屏 +
    /// 中央 spinner 等网络，即“冷启动后时间线慢”的主因（首屏 payload
    /// 仅约 60KB、解码可忽略，耗时在 TTFB 与无缓存上，见实测分解）。
    /// 有缓存：即时渲染缓存首屏（不转菊花、不清表），再走既有静默
    /// 路径对齐——首屏 loadTimelineFirstPage（有旧行时走 diff，不重建
    /// 节点；有行时 updateChrome 不挂背景 spinner）；秒开-启动瘦身后，
    /// 日历月份（内存缓存守门）与当日面板（clear:false 静默刷新）不再与
    /// 首拉并行，改由首拉 completion 放行（见 flushDeferredTimelineSecondary），
    /// 到达时仍走各自原有更新路径（日历只画卡片、当日只重载面板分区），
    /// 不重建时间线行、不重播已有元素。
    /// 无缓存：走旧 reloadTimeline 全量路径（空框架先立住，数据等网络，
    /// 不加骨架屏），次级同样延后到首拉 completion。
    /// 账号切换同样走本函数（秒开-本地持久化）：桶按切换后的 currentUser
    /// 现算，新号有快照即先画新号自己的快照 + 静默刷新，无快照才走
    /// reloadTimeline；旧号桶绝不被读到。时间线是本人全部日记（含私密），
    /// 缓存不做 Feed 的公开过滤，只按用户桶隔离（与日缓存落盘同款账号桶）。
    /// 注意：切号前容器已清当日内存缓存（clearDayCacheForAccountChange），
    /// 故当日面板的 clear:false 静默刷新仍走网络，不会吃旧号的日缓存。
    /// 秒开-启动瘦身：延后的次级请求放行点（首拉 completion 或 5 秒兜底共用）。
    /// 日历回包只画卡片、当日回包只重载面板分区（或数据未变时不动表），
    /// 均复用原有更新路径，不新增整表重建；当日放行时选区已切走即丢弃，
    /// 不把旧日的面板写到新选区上。
    private func flushDeferredTimelineSecondary() {
        deferredSecondaryFallback?.cancel()
        deferredSecondaryFallback = nil
        // 截图测试种子：日历／当日面板不发网络——离线必失败，当日面板会翻失败态；
        // 面板内容已由缓存快照派生（见 applyTimelineCacheSnapshot），种子态直接留着。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled {
            deferredCalendarFetch = false
            deferredDayKey = nil
            deferredDayClear = false
            return
        }
        if deferredCalendarFetch {
            deferredCalendarFetch = false
            fetchCalendarMonthsForCurrentView()
        }
        if let key = deferredDayKey {
            deferredDayKey = nil
            if selectedDayKey == key {
                let clear = deferredDayClear
                deferredDayClear = false
                fetchDayEntries(key: key, clear: clear)
            } else {
                deferredDayClear = false
            }
        }
    }

    /// 秒开-启动瘦身：首拉迟迟不终结（弱网挂起）时次级不被拖死——5 秒后
    /// 直接放行；首拉 completion 先到则取消本兜底。每次设延后标志时重排，
    /// 旧兜底作废，不叠加。
    private func scheduleDeferredSecondaryFallback() {
        deferredSecondaryFallback?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flushDeferredTimelineSecondary() }
        deferredSecondaryFallback = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: item)
    }

    // 注意：本函数保持 internal（非 private）——SceneDelegate 切号时直接调
    // 用它（秒开-本地持久化），#456 原支的 private 会断该调用，特此保留。
    /// 截图测试种子：导航进时间线页时补发快照（见 showPage 的 .timeline 分支）。
    /// 首载可能在种子文件落盘前读了空快照、走了网络失败路径，之后不再重读；
    /// 导航时文件已落盘（种子在导航前等了文件），日记为空时补发一次。
    /// 只在启动参数下生效。
    func screenshotSeedRetrySnapshotIfNeeded() {
        guard BearyScreenshotSeed.isSeedEnabled, timelineEntries.isEmpty else { return }
        loadTimelineCachedOrRefresh()
    }

    func loadTimelineCachedOrRefresh() {
        // 账号隔离：身份未确认时绝不渲染 lastKnownUserId 桶（冷启动登 demo 号
        // 却看到自己号数据的根因）；显骨架加载态，等 /me 回包后容器重调。
        guard let bucket = BearyLocalBucket.confirmedBucket() else {
            identityPendingFirstLoad = true
            updateChrome()
            // 截图测试诊断（种子模式才写，生产不动）：桶算不出时记一笔。
            if ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed") {
                view.accessibilityIdentifier = "timeline bucket=nil entries=\(timelineEntries.count) state=\(timelineState)"
            }
            return
        }
        identityPendingFirstLoad = false
        // 默认示例日记：首次打开的游客在读缓存前播种一次（幂等；
        // 已登录／已播种／−1 桶非空时直接返回），随后空快照分支落本地日记。
        BearySampleDiaries.ensureSeededIfNeeded()
        // 秒开-启动瘦身：自己的首载若与预取撞车，待发预取取消（自己的首拉
        // 已覆盖，不再重复发一份）；已发出的预取由首拉接手复用（见
        // fetchTimelineFirstPageFull 的 adoptFirstPageIfInFlight）。
        // 账号翻转/冷启动即 fresh entry：不另发请求（本函数随后即重拉）。
        BearyTimelinePrefetch.cancelPendingPrefetch()
        // 审计 13：读盘 + 解码在缓存 IO 队列，界面先不阻塞；回包到主线程
        // 后再应用。桶已换（账号切换）时旧回包直接丢弃，不覆盖新桶内容。
        BearyTimelineCache.load(bucket: bucket) { [weak self] snap in
            guard let self = self else { return }
            self.applyTimelineCacheSnapshot(snap, bucket: bucket)
        }
    }

    /// 审计 13：缓存快照应用体（loadTimelineCachedOrRefresh 的异步回包
    /// 在此落地；抽成方法只为避开逃逸闭包里的隐式 self，语义与原同步
    /// 版一致：桶已换时旧回包丢弃，空快照走 reloadTimeline 全量路径。
    private func applyTimelineCacheSnapshot(_ snap: (entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?, bucket: String) {
        // 账号隔离：回包时再凭确认后身份算桶——身份未确认时算不出（nil），
        // 旧回包直接丢弃，不覆盖新桶内容。
        let currentBucket = BearyLocalBucket.confirmedBucket()
        guard currentBucket == bucket else { return }
        guard let snap = snap, !snap.entries.isEmpty else {
            // 游客本地日记：从未登录过的游客空快照时直接落本地 −1 桶的日记（不走 reloadTimeline，
            // 否则首拉 401 会把空表判失败）；无本地日记时走旧全量路径。
            if SessionManager.shared.currentUser == nil,
               !SessionManager.shared.hasPriorSession,
               !BearySampleDiaries.localGuestEntries().isEmpty {
                self.applyGuestLocalTimeline()
            } else {
                self.reloadTimeline()
            }
            return
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        } else {
            selectedDayKey = nil
        }
        timelineEntries = snap.entries
        timelineHasMore = snap.hasMore
        trashCountValue = snap.trashCount
        trashCountKnown = true
        if let total = snap.total, let priv = snap.priv, let pub = snap.pub {
            countsValue = TlCounts(total: total, priv: priv, pub: pub, nextPub: nil)
        }
        timelineState = .loaded
        timelinePageFailed = false
        // 审计 r16 第 17 项：缓存快照落表即新一轮列表，清分页退避。
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        timelineUnauthorized = false
        loginNotified = false
        // 当日面板先用缓存首屏里今天的篇顶上（静默刷新随后对齐），
        // 避免面板空等网络；缓存里今天无篇时面板空态由静默刷新补，
        // 初次进入守卫挂起（viewDidLoad 已置位）照常消费，不再跳转。
        if let dayKey = selectedDayKey {
            dayEntries = snap.entries.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        } else {
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
        }
        clearStaggerEntries()
        tableView.reloadData()
        // 截图测试诊断（种子模式才写，生产不动）：快照落表时的篇数／状态。
        if ProcessInfo.processInfo.arguments.contains("-BearyScreenshotSeed") {
            view.accessibilityIdentifier = "timeline bucket=\(bucket) entries=\(timelineEntries.count) state=\(timelineState) dayEntries=\(dayEntries.count)"
        }
        // 缓存快照已落表：本页已有行，之后首屏回包的新行错峰口径不变。
        hasShownTimelineRows = true
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
        // 静默对齐（与下拉刷新/首屏 diff 同款，不清表、不转菊花）。
        // 秒开-启动瘦身：日历与当日静默刷新延后到首拉 completion（失败也放行，
        // 见 finishTimelineFirstPage），不再与首拉并行挤首屏窗口。
        deferredCalendarFetch = true
        deferredDayKey = selectedDayKey
        deferredDayClear = false
        scheduleDeferredSecondaryFallback()
        loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() })
    }

    /// 游客本地日记：把本地 −1 桶日记按缓存快照同款口径落表（当日面板顶上
    /// 今天的日记、其余按日分组见 buildSections），随后同样走静默首拉对齐——
    /// 游客首拉必 401，失败分支有游客守卫（见 fetchTimelineFirstPageFull），
    /// 本地行不被清掉、不亮失败条。
    private func applyGuestLocalTimeline() {
        let samples = BearySampleDiaries.localGuestEntries()
        guard !samples.isEmpty else {
            self.reloadTimeline()
            return
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        } else {
            selectedDayKey = nil
        }
        timelineEntries = samples
        timelineHasMore = false
        timelineState = .loaded
        timelinePageFailed = false
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        timelineUnauthorized = false
        loginNotified = false
        if let dayKey = selectedDayKey {
            dayEntries = samples.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        } else {
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
        }
        clearStaggerEntries()
        tableView.reloadData()
        hasShownTimelineRows = true
        updateCountsLabel()
        refreshHeaderHeight()
        updateChrome()
        deferredCalendarFetch = true
        deferredDayKey = selectedDayKey
        deferredDayClear = false
        scheduleDeferredSecondaryFallback()
        loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() })
    }

    /// 游客本地日记恢复：首拉失败时，若表已被 reloadTimeline 清空、
    /// 但本地 −1 桶仍有日记，从盘上恢复进时间线与当日面板（不重播种，
    /// seeded 标记不动；本地无日记时直接返回）。
    /// 只对从未登录过的游客生效，登录过的账号不恢复。
    private func restoreGuestLocalTimelineIfNeeded() {
        guard SessionManager.shared.currentUser == nil,
              !SessionManager.shared.hasPriorSession,
              timelineEntries.isEmpty else { return }
        let samples = BearySampleDiaries.localGuestEntries()
        guard !samples.isEmpty else { return }
        timelineEntries = samples
        timelineHasMore = false
        if let dayKey = selectedDayKey {
            dayEntries = samples.filter { entry in
                guard let created = entry.createdAt, let key = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
                return key == dayKey
            }
            dayEntriesKey = dayKey
            dayState = .loaded
        }
        tableView.reloadData()
    }

    func reloadTimeline(keepSelectedDay: Bool = false) {
        let keepDay = keepSelectedDay && selectedDayKey != nil
        if keepDay {
            // 只重置瞬时标记，不动模型与状态。
            timelinePageFailed = false
            timelineUnauthorized = false
        } else {
            timelineEntries = []
            timelineHasMore = false
            timelineState = .idle
            timelineUnauthorized = false
            timelinePageFailed = false
            loginNotified = false
            // 清表即无内容：失败条不留（后续首拉结果自会再定）。
            setRefreshFailedBannerVisible(false)
        }
        if calendarAnchor == nil {
            calendarAnchor = BearyBeijingDay.todayComponents(timeZone: .current)
        }
        if calendarDisplayedMonth == nil, let anchor = calendarAnchor {
            calendarDisplayedMonth = (anchor.year, anchor.month)
        }
        // TL-7 默认选中今天：进页即有当日面板（网页 loadCalendar 默认 calSel=今天）。
        // G16：保留选中日时不重置、不清当日面板。
        if keepDay {
            // 选中日与当日面板原样保留，只刷新时间线与日历。
        } else {
            if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
                selectedDayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
            } else {
                selectedDayKey = nil
            }
            dayEntries = []
            dayEntriesKey = nil
            dayState = .idle
            dayKeyForLoad = nil
        }
        clearStaggerEntries()
        tableView.reloadData()
        updateChrome()
        // 112：非 keepDay 硬重载 force=true（登录翻转/取消编辑等绝不能
        // 被旧身份在途首拉吞掉）；keepDay 刷新走在途跳过口径。
        // 秒开-启动瘦身：日历与当日不再与首拉并行，改由首拉 completion 放行
        // （失败也放行，见 finishTimelineFirstPage；5 秒兜底见
        // scheduleDeferredSecondaryFallback）。keepDay 时当日仍走
        // deferredDayKeyForFirstPage 派生/回落机制，本组只延后日历。
        BearyTimelinePrefetch.cancelPendingPrefetch()
        deferredCalendarFetch = true
        scheduleDeferredSecondaryFallback()
        if keepDay {
            // 112：当日面板暂存选中日、不立即另发当日请求——首屏回包
            // 派生或回落（见 deferredDayKeyForFirstPage）；面板与首屏同批
            // 到达，不再比首屏早到（换一次冗余请求为同批更新）。
            deferredDayKeyForFirstPage = selectedDayKey
            loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() }, force: false)
        } else {
            deferredDayKey = selectedDayKey
            deferredDayClear = true
            loadTimelineFirstPage(completion: { [weak self] in self?.flushDeferredTimelineSecondary() }, force: true)
        }
    }

    /// TL-9 供容器调用的刷新入口（详情改动、回收站恢复/删除后由容器调）：
    /// 首屏时间线 + 日历月份（强制重拉，日历圆点/统计重算）+ 当日面板重拉，
    /// 不重置选中日、不清当日面板；互动字段变化时按详情口径发 onInteractionChanged。
    /// 选中日由有篇变空时不再跳转（2026-11-04 不跳日口径），只显示该天空态。
    /// 88 包 M14：删帖行级退场——模型里删掉该篇后按旧分区定位做 deleteRows，
    /// 分区空了则 deleteSections，不再整页首拉重载。日历点与统计行仍走强制
    /// 月份重拉刷新（与 refreshAfterDetailChange 同口径），选中日空了由
    /// pendingFixSelCheck 走原有跳转/取消逻辑；总数行本地递减。
    /// P0-1 例外：当日面板分区（dayKey == 选中日）在 currentSections 里
    /// 恒存在（即使 dayEntries 为空也占一个分区），变空时绝不能 deleteSections——
    /// 那会与数据源分区数脱节、且 completion 的 reloadSections(面板分区）越界崩溃；
    /// 面板变空只 deleteRows，随后 pendingFixSelCheck + 强制月份重拉走既有
    /// 选区跳转/取消逻辑。P1-8：本方法仅由删帖成功分支调用（容器 API 成功后），
    /// 故此处即删帖成功点，回收站计数 +1。
    /// 乐观删除回滚位点（本批 ①）：remove 时记下的原位；失败时
    /// restoreDeletedEntry 按位插回。timelineIndex／dayIndex／日缓存位点
    /// 为 nil 表示当时不在该处；countsDecremented 记总数／公私计数是否
    /// -1 过；removedFromModel 为 false 时模型没动（只加了回收站计数），
    /// 回滚只复位计数与快照。
    struct TimelineDeleteRemoval {
        let timelineIndex: Int?
        let dayIndex: Int?
        let dayCacheKey: String?
        let dayCacheIndex: Int?
        let countsDecremented: Bool
        let removedFromModel: Bool
    }

    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(_ entry: Entry) -> TimelineDeleteRemoval {
        guard let entryId = entry.id else { return TimelineDeleteRemoval(timelineIndex: nil, dayIndex: nil, dayCacheKey: nil, dayCacheIndex: nil, countsDecremented: false, removedFromModel: false) }
        // 乐观回滚位点：摘行前先记原位（行在时间线／当日面板／日缓存各一处）。
        let timelineIndex = timelineEntries.firstIndex(where: { $0.id == entryId })
        let dayIndex = dayEntries.firstIndex(where: { $0.id == entryId })
        var dayCacheKey: String?
        var dayCacheIndex: Int?
        for (key, list) in dayEntriesCache {
            if let idx = list.firstIndex(where: { $0.id == entryId }) {
                dayCacheKey = key
                dayCacheIndex = idx
                break
            }
        }
        let countsDecremented = countsValue != nil
        // 连续删帖防撞：删帖即作废在途首屏回包——在途回包的 oldSections
        // 仍含本篇，其 diff 若在删帖批更新后到达，会对已删行再发
        // deleteRows（Invalid update 闪退）。seq 守卫会把这类旧回包
        // 丢弃（仅停菊花/收刷新头，不动模型与表）。
        timelineFirstPageSeq += 1
        // 删帖同时作废在途当日回包——删除前发出的 fetchDayEntries
        // 旧回包仍含本篇，到达后会整批替换当日面板并写回日缓存；
        // dayLoadSeq 守卫把它丢弃（回落分支的 refreshAfterDetailChange
        // 已间接推进序号，此处只覆盖常规路径）。
        dayLoadSeq += 1
        // P1-8：先于模型/分区处理加计数——即使模型里已无该篇而走下方
        // refreshAfterDetailChange 回落，删帖成功进回收站的事实不变；
        // 回落的首拉成功后 trashCountValue 会被服务端值覆盖校准，不会累加。
        trashCountValue += 1
        let oldSections = currentSections()
        var occurrences: [(section: Int, row: Int)] = []
        for (section, sec) in oldSections.enumerated() {
            for (row, e) in sec.entries.enumerated() where e.id == entryId {
                occurrences.append((section, row))
            }
        }
        guard !occurrences.isEmpty else {
            // 模型里没有（已被别处清掉），退回原有整页重拉保底；同时把
            // 快照同步写回（模型里已无本篇），免得重拉失败时快照复活它。
            // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
            refreshAfterDetailChange()
            return TimelineDeleteRemoval(timelineIndex: timelineIndex, dayIndex: dayIndex, dayCacheKey: dayCacheKey, dayCacheIndex: dayCacheIndex, countsDecremented: countsDecremented, removedFromModel: false)
        }
        timelineEntries.removeAll { $0.id == entryId }
        dayEntries.removeAll { $0.id == entryId }
        // N2：删除同步清日缓存，否则切回该日会先闪出已删的旧行
        // （后台刷新虽会纠正，但“先闪后纠”本身就是要修的闪烁）。
        for key in dayEntriesCache.keys {
            dayEntriesCache[key]?.removeAll { $0.id == entryId }
        }
        // 落盘同清：否则切回该日会先闪出已删的旧行（静默刷新虽会纠正，但先闪后纠同样要修）。
        // 删帖落盘写走同步队列（不卡主线程，同时记写盘代际）。
        if let uid = SessionManager.shared.currentUser?.id {
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyEntrySyncStore.removeEntry(accountId: uid, entryId: entryId)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "removeEntry failed account=%d entry=%@", uid, entryId) }
            }
            // 回收站桶同增：删帖即进回收站，下次进回收站页先读本地就能看到该条
            //（桶不存在时不建半截桶，进页走网络首拉；下次静默刷新用服务端值纠正残差）。
            // 26-25：进桶写走同步队列（不卡主线程删行）；进页读桶走同一队列
            //（loadFirstPage 经 runDiskWrite），先入队先执行，删完立刻进页仍能看到该条。
            // r17-C2：进桶写返回结果，失败记日志（无桶可写时返回 true，不记日志）。
            BearyEntrySync.shared.runTrashDiskWrite(accountId: uid) {
                if !BearyTrashSyncStore.prependDeleted(accountId: uid, entry: entry) {
                    BearyLog.debug(tag: "BearyEntrySync", "prependDeleted failed account=%d entry=%@", uid, entry.id ?? "-")
                }
            }
        }
        let newSections = currentSections()
        var rowDeletes: [IndexPath] = []
        var sectionDeletes = IndexSet()
        var panelAffected = false
        for occ in occurrences {
            let oldKey = oldSections[occ.section].dayKey
            // 置顶区在最前面时当日面板不在 0 组：按旧快照的 dayKey 认面板；
            // 置顶区删篇走 sectionDeletes（整区消失），不走行删。
            let isDayPanel = occ.section < oldSections.count && selectedDayKey != nil && oldSections[occ.section].dayKey == selectedDayKey
            if isDayPanel { panelAffected = true }
            if isDayPanel {
                // P0-1：只删行（见方法头注释）——旧 1 行 → 新 0 行，与
                // 数据源的空面板分区一致；completion 的 reloadSections(面板分区）
                // 因此仍在界内，可重建含计数的面板头。
                rowDeletes.append(tableIndexPath(forEntryRow: occ.row, section: occ.section))
            } else if occ.section < newSections.count && newSections[occ.section].dayKey == oldKey && !newSections[occ.section].entries.isEmpty {
                rowDeletes.append(tableIndexPath(forEntryRow: occ.row, section: occ.section))
            } else {
                sectionDeletes.insert(occ.section)
            }
        }
        if var counts = countsValue {
            counts.total = max(0, (counts.total ?? 0) - 1)
            if entry.isPublic == true {
                counts.pub = max(0, (counts.pub ?? 0) - 1)
            } else {
                counts.priv = max(0, (counts.priv ?? 0) - 1)
            }
            countsValue = counts
            updateCountsLabel()
            // 计数文案写入后表头高度必须重算（首屏 fitted 时计数为空，高度算短了，
            // 统计行会被 stack 压缩、上下裁剪；2423/3112 两路写入后都补）。
            refreshHeaderHeight()
        }
        // 删帖复活修：此前删帖只清了日落盘与内存模型，没写时间线首屏
        // 快照——冷启动先渲染快照，已删篇会先回来、要等一次静默刷新成功
        // 才纠掉，弱网/刷新失败时就一直复活。此处删帖即把快照同步写回。
        // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        // 连续删帖防撞：表当前已渲染行数须与 oldSections 一致才发批更新；
        // 若上一批动画/另一路更新还没落定（行数对不上），批更新必按旧
        // 下标删错行导致 Invalid update 闪退——此时模型已正确，整表重载
        // 即与模型对齐，不带病批更新。
        let renderedMatchesOld: Bool = {
            guard tableView.numberOfSections == oldSections.count else { return false }
            for section in 0..<oldSections.count {
                guard tableView.numberOfRows(inSection: section) == expectedRowCount(for: section, entriesCount: oldSections[section].entries.count) else { return false }
            }
            return true
        }()
        if renderedMatchesOld {
            tableView.performBatchUpdates({
                if !rowDeletes.isEmpty { self.tableView.deleteRows(at: rowDeletes, with: .fade) }
                if !sectionDeletes.isEmpty { self.tableView.deleteSections(sectionDeletes, with: .fade) }
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                // 面板头含计数（“N篇”），需重建头视图；日期组头无计数，不用动。
                // 批更新完成前用户若已切日/切页，面板序号可能已变——
                // 越界 reloadSections 同样会闪退，先守卫再重载。
                if panelAffected, self.selectedDayKey != nil, self.tableView.numberOfSections > 0 {
                    // 行数守卫：批更新完成前若当日回包已改写模型（切日／静默刷新），
                    // 表的已渲染行数与当前模型对不上，直接 reloadSections(面板分区）
                    // 会 Invalid number of rows——回落整表重载。
                    let panelIndex = self.dayPanelSectionIndex(in: self.currentSections()) ?? 0
                    if !self.reloadDayPanelSectionIfRenderedMatches(oldRowCount: self.expectedRowCount(for: panelIndex, entriesCount: self.dayEntries.count), with: .none) {
                        self.tableView.reloadData()
                    }
                }
            })
        } else {
            tableView.reloadData()
        }
        pendingFixSelCheck = true
        for key in monthKeysForCurrentView() {
            fetchCalendarMonth(key: key, force: true)
        }
        return TimelineDeleteRemoval(timelineIndex: timelineIndex, dayIndex: dayIndex, dayCacheKey: dayCacheKey, dayCacheIndex: dayCacheIndex, countsDecremented: countsDecremented, removedFromModel: true)
    }

    /// 乐观删除失败回滚（本批 ①）：把该篇按原位插回时间线／当日面板／
    /// 日缓存（已在时不动，防重复恢复）；落盘逆操作与 remove 的写走同一
    /// 同步队列，先删后补、顺序有保证；总数／公私计数与回收站计数按
    /// remove 的算术对称复位；快照重写回；表整表重载（失败路径正确性优先）。
    /// 注意：seq 守卫已作废的在途回包不恢复（下次刷新重拉）；月份重拉是
    /// 服务端计数、与回滚后的模型一致，不用撤回。
    func restoreDeletedEntry(_ entry: Entry, removal: TimelineDeleteRemoval) {
        guard let entryId = entry.id else { return }
        if removal.removedFromModel {
            if let idx = removal.timelineIndex, !timelineEntries.contains(where: { $0.id == entryId }) {
                timelineEntries.insert(entry, at: min(idx, timelineEntries.count))
            }
            if let idx = removal.dayIndex, !dayEntries.contains(where: { $0.id == entryId }) {
                dayEntries.insert(entry, at: min(idx, dayEntries.count))
            }
            if let key = removal.dayCacheKey, let idx = removal.dayCacheIndex,
               !(dayEntriesCache[key]?.contains(where: { $0.id == entryId }) ?? false),
               var cachedDay = dayEntriesCache[key] {
                cachedDay.insert(entry, at: min(idx, cachedDay.count))
                dayEntriesCache[key] = cachedDay
            }
            // 落盘逆操作：upsert 补回日文件、removeItem 撤出回收站桶。
            if let uid = SessionManager.shared.currentUser?.id {
                BearyEntrySync.shared.runDiaryDiskWrite(accountId: uid) {
                    _ = BearyEntrySyncStore.upsertEntry(accountId: uid, entry: entry)
                }
                BearyEntrySync.shared.runTrashDiskWrite(accountId: uid) {
                    _ = BearyTrashSyncStore.removeItem(accountId: uid, entryId: entryId)
                }
            }
            if removal.countsDecremented, var counts = countsValue {
                counts.total = (counts.total ?? 0) + 1
                if entry.isPublic == true {
                    counts.pub = (counts.pub ?? 0) + 1
                } else {
                    counts.priv = (counts.priv ?? 0) + 1
                }
                countsValue = counts
                updateCountsLabel()
                refreshHeaderHeight()
            }
        }
        // 回收站计数与 remove 的 +1 对称复位（模型在与不在都 + 过 1）。
        trashCountValue = max(0, trashCountValue - 1)
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        guard isViewLoaded else { return }
        tableView.reloadData()
    }

    /// B5：彻底删除成功后只更新回收站计数（与删帖进回收站的 +1 对称）：
    /// 被删篇早已不在时间线/个人页，彻底删除除计数外不改变任何模型，
    /// 故不再整页重拉时间线与个人页。计数已知时本地 -1、同步写回时间线快照
    /// （仅全部档写盘，快照只代表全部档）；
    /// 计数未知时返回 false，调用方回落原有整页重拉校验，不谎报。
    /// - Returns: 计数是否已本地更新。
    @discardableResult
    func applyTrashPurged() -> Bool {
        guard trashCountKnown else { return false }
        trashCountValue = max(0, trashCountValue - 1)
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        return true
    }

    /// 发布成功刷新入口（供容器 onPublished 调用，替代直接调 reloadTimeline）：
    /// 根因——reloadTimeline 先把 timelineEntries 清空再走网络首拉，updateChrome
    /// 在“loading＋空表”时必挂骨架屏；发布成功后本地必有缓存，骨架屏是硬重载
    /// 造出来的，不是没数据。本入口：① 先画本地缓存（无缓存的冷启动才回落
    /// reloadTimeline，骨架屏只允许在那里出现）；② 单篇拉取刚发布的那篇、到后
    /// 插到表顶并写回快照，新篇不靠首拉也进首屏；③ 静默首拉（since）随后对齐，
    /// 凭 knownIds／现模型去重，不会重复出现。
    func refreshAfterPublish(entryId: String) {
        loadTimelineCachedOrRefresh()
        guard !entryId.isEmpty else { return }
        BearyAPI.shared.fetchEntry(id: entryId) { [weak self] result in
            // 回调线程不固定，先回主线程再碰模型与表（upsertPublished 同款）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard case .success(let entry) = result else { return }
                self.prependPublishedEntry(entry)
            }
        }
    }

    /// 刚发布单篇插顶（refreshAfterPublish 的单篇回包落地）：
    /// 身份未确认时不渲染（账号隔离口径与 loadTimelineCachedOrRefresh 一致）；
    /// 已在表里时不动，防与静默 since 回包重复；按 createdAt 倒序找位插入；
    /// 当天条目同步进当日面板（buildSections 里当天条目只在面板里出现，不进
    /// 时间线组，不同步面板就看不见）；计数 +1、快照写回；表更新复用首屏
    /// diff（对不上即回落 reloadData，绝不带病插行）。
    private func prependPublishedEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyLocalBucket.confirmedBucket() != nil else { return }
        guard !timelineEntries.contains(where: { $0.id == entryId }) else { return }
        let oldSections = currentSections()
        let created = entry.createdAt ?? 0
        let timelineIndex = timelineEntries.firstIndex(where: { ($0.createdAt ?? 0) <= created }) ?? timelineEntries.count
        timelineEntries.insert(entry, at: timelineIndex)
        if let selectedKey = selectedDayKey,
           let entryDayKey = entry.createdAt.flatMap({ BearyBeijingDay.dayKey(ofMs: $0, tzName: entry.tzName) }),
           entryDayKey == selectedKey,
           !dayEntries.contains(where: { $0.id == entryId }) {
            let dayIndex = dayEntries.firstIndex(where: { ($0.createdAt ?? 0) <= created }) ?? dayEntries.count
            dayEntries.insert(entry, at: dayIndex)
            if let cachedDay = dayEntriesCache[selectedKey] {
                cacheDayEntries(key: selectedKey, entries: [entry] + cachedDay.filter { $0.id != entryId })
            }
        }
        if var counts = countsValue {
            counts.total = (counts.total ?? 0) + 1
            if entry.isPublic == true {
                counts.pub = (counts.pub ?? 0) + 1
            } else {
                counts.priv = (counts.priv ?? 0) + 1
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        hasShownTimelineRows = true
        if !applyFirstPageDiff(oldSections: oldSections) {
            tableView.reloadData()
        }
        updateChrome()
    }

    func refreshAfterDetailChange() {
        // 第 4 项删除后守卫：详情/回收站改动后，月份强制重拉到达时
        // 按日历计数复核选中日；2026-11-04 不跳日口径：空也不跳转/取消，
        // 只清挂起、走正常空态，不只靠当日面板变空。
        pendingFixSelCheck = true
        // 缓存优先第 14 项：内存空表时不直走全量首拉挂骨架屏，先走
        // loadTimelineCachedOrRefresh（有快照先落表再静默对齐，无快照
        // 走 reloadTimeline 全量路径；日历/当日由该入口延后放行）。
        // 空表无行可比互动变化，跳过 interactionSnapshot。
        if timelineEntries.isEmpty {
            loadTimelineCachedOrRefresh()
            return
        }
        let before = interactionSnapshot()
        loadTimelineFirstPage { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.fireInteractionChanges(before: before)
        }
        for key in monthKeysForCurrentView() {
            fetchCalendarMonth(key: key, force: true)
        }
        if let key = selectedDayKey {
            fetchDayEntries(key: key, clear: false)
        }
    }

    /// C4 详情往返只传变化：编辑/可见性变化按 id 原地更新，不重走首屏 +
    /// 月份 + 当日三路重拉（旧 refreshAfterDetailChange）。timelineEntries /
    /// dayEntries / 日缓存三处模型同改；可见行足数重渲，滚动位置不动。
    /// 可见性翻转不改日归属（createdAt 不动），公私计数按新旧 isPublic 调
    /// 整；日历月计数是月度聚合、篇数未变，不动。落盘由容器统一 upsert，
    /// 本方法另把首屏快照同步写回（与 removeDeletedEntry 同口径），免得
    /// 冷启动快照先复活旧字段。模型里没有本篇时只改命中处（日缓存）、不重拉。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
        func patched(_ old: Entry) -> Entry {
            var copy = old
            copy.title = entry.title
            copy.content = entry.content
            copy.images = entry.images
            copy.weather = entry.weather
            copy.locationName = entry.locationName
            copy.locationDistrict = entry.locationDistrict
            copy.locationLatitude = entry.locationLatitude
            copy.locationLongitude = entry.locationLongitude
            copy.quoteId = entry.quoteId
            copy.quote = entry.quote
            if let v = entry.publishedAt { copy.publishedAt = v }
            if let v = entry.editDeadline { copy.editDeadline = v }
            if let v = entry.isPublic { copy.isPublic = v }
            if let v = entry.visibility { copy.visibility = v }
            return copy
        }
        // 旧公开态取第一个命中模型的值（首屏 → 当日面板 → 日缓存）；
        // 三处都没有本篇时后面 guard 直接返回，不动计数。
        let oldEntry = timelineEntries.first(where: { $0.id == entryId })
            ?? dayEntries.first(where: { $0.id == entryId })
            ?? dayEntriesCache.values.flatMap({ $0 }).first(where: { $0.id == entryId })
        let oldPublic = oldEntry?.isPublic == true
        var updated = false
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index] = patched(timelineEntries[index])
            updated = true
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index] = patched(dayEntries[index])
            updated = true
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var listUpdated = false
            for index in list.indices where list[index].id == entryId {
                list[index] = patched(list[index])
                listUpdated = true
            }
            if listUpdated {
                dayEntriesCache[key] = list
                updated = true
            }
        }
        guard updated else { return }
        // 公开 ↔ 非公开翻转时公私计数 ±1（与 removeDeletedEntry 同口径，
        // isPublic==true 计公开、其余计私密；总量与月计数不变）。
        let newPublic = entry.isPublic == true
        if oldPublic != newPublic, var counts = countsValue {
            if newPublic {
                counts.pub = (counts.pub ?? 0) + 1
                counts.priv = max(0, (counts.priv ?? 0) - 1)
            } else {
                counts.pub = max(0, (counts.pub ?? 0) - 1)
                counts.priv = (counts.priv ?? 0) + 1
            }
            countsValue = counts
            updateCountsLabel()
            refreshHeaderHeight()
        }
        // 首屏快照同步写回（删帖同款）：冷启动先渲染快照，旧字段不得复活。
        // 筛子档不写盘：快照只代表全部档，筛后快照会污染下次冷启动。
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        // 可见行足数重渲（applyInteraction 同款）：模型已改，滑回显示时
        // configure 取新值，不整表重载、不动滚动位置。
        let sections = currentSections()
        for sectionIndex in sections.indices {
            for rowIndex in sections[sectionIndex].entries.indices where sections[sectionIndex].entries[rowIndex].id == entryId {
                if let cell = tableView.cellForRow(at: tableIndexPath(forEntryRow: rowIndex, section: sectionIndex)) as? BearyTimelineCell {
                    cell.configure(entry: sections[sectionIndex].entries[rowIndex])
                }
            }
        }
    }

    /// 113 详情互动同步：详情 onInteractionChanged 此前只推 feed，本方法补时间线一路——
    /// timelineEntries / dayEntries / 日缓存三处模型同改，可见行足数重渲；
    /// 详情侧失败回滚口径不动（本方法只写详情传来的确认值，不参与代次/回滚）。
    /// 点赞数/已赞态/回应行可即时同步。
    func applyInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, emotes: [EmoteCount]?) {
        func patched(_ entry: Entry) -> Entry {
            var copy = entry
            if let value = likeCount { copy.likeCount = value }
            if let value = likedByMe { copy.likedByMe = value }
            if let value = emotes { copy.emotes = BearyEmoteOrder.merged(previous: copy.emotes, server: value) }
            return copy
        }
        var updated = false
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index] = patched(timelineEntries[index])
            updated = true
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index] = patched(dayEntries[index])
            updated = true
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var listUpdated = false
            for index in list.indices where list[index].id == entryId {
                list[index] = patched(list[index])
                listUpdated = true
            }
            if listUpdated {
                dayEntriesCache[key] = list
                updated = true
            }
        }
        guard updated else { return }
        // 可见行足数重渲（详情模态仍在前台，行不可见时此循环自然为空；
        // 模型已改，滑回/关详情后 configure 取新值，不另整表重载）。
        let sections = currentSections()
        for sectionIndex in sections.indices {
            for rowIndex in sections[sectionIndex].entries.indices where sections[sectionIndex].entries[rowIndex].id == entryId {
                if let cell = tableView.cellForRow(at: tableIndexPath(forEntryRow: rowIndex, section: sectionIndex)) as? BearyTimelineCell {
                    cell.configure(entry: sections[sectionIndex].entries[rowIndex])
                }
            }
        }
    }

    /// B-G7 local sync patch: timeline and day panel are two independent decodes
    /// of the same entry (currentSections can show one id twice). After either
    /// source reloads, copy interaction/publication state into the other source so
    /// a copy whose own reload failed does not stay split from the fresh state.
    /// Only interaction + publication fields are patched (like/emotes/
    /// isPublic/publishAt/publishedAt); body and images still require a
    /// full reload. Calendar month counts are monthly aggregates that paginated
    /// lists cannot recompute, so they keep syncing via refreshAfterDetailChange's
    /// forced month refetch; this patch deliberately does not touch calendarCache.
    private func patchedEntries(_ target: [Entry], withFresh fresh: [Entry]) -> [Entry] {
        var freshById: [String: Entry] = [:]
        for entry in fresh {
            if let entryId = entry.id { freshById[entryId] = entry }
        }
        return target.map { old in
            guard let entryId = old.id, let freshEntry = freshById[entryId] else { return old }
            var merged = old
            merged.likeCount = freshEntry.likeCount
            merged.likedByMe = freshEntry.likedByMe
            // 表情排序批同款：重拉回包不直接覆盖已显示顺序（新贴追加末尾），
            // 否则顺序敏感的互动签名会误触发跨页同步、把刚贴的顶到前面；
            // 回包缺 emotes 字段时保留旧值，不清空。
            if let freshEmotes = freshEntry.emotes {
                merged.emotes = BearyEmoteOrder.merged(previous: old.emotes, server: freshEmotes)
            }
            merged.isPublic = freshEntry.isPublic
            // 审计-时间线：双副本补丁一并同步 visibility（仅好友切私密后图标不再残留仅好友态）。
            merged.visibility = freshEntry.visibility
            merged.publishAt = freshEntry.publishAt
            if let publishedAt = freshEntry.publishedAt { merged.publishedAt = publishedAt }
            // 批 E 补漏：双副本补丁此前不合并定位字段——日面板/时间线任一副本
            // 先拿到无定位旧值（落盘缓存、旧回包），另一副本重拉拿到定位后也
            // 同步不过去，位置行恒按旧值渲染。两路回包均来自同一列表接口、
            // 同为服务端权威行，故无条件跟随新值（含清定位时新值为 nil）。
            merged.locationName = freshEntry.locationName
            merged.locationDistrict = freshEntry.locationDistrict
            // 审计第 8 轮补正（时间线同款）：双副本补丁同步标签——日面板回包拿到新标签后时间线副本也要跟上，否则 timelinePatchChanged 判不出变化、时间线行恒显旧标签；回包缺 tags 字段时保留旧值，不清空（与 emotes 同口径；服务端富化恒给字段）。
            if let freshTags = freshEntry.tags { merged.tags = freshTags }
            return merged
        }
    }

    private func interactionSnapshot() -> [String: String] {
        var snapshot: [String: String] = [:]
        let allEntries = timelineEntries + dayEntries
        for entry in allEntries {
            guard let entryId = entry.id else { continue }
            var emoteParts: [String] = []
            for emote in entry.emotes ?? [] {
                emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
            }
            snapshot[entryId] = "\(entry.likeCount ?? 0)|\(entry.likedByMe ?? false)|\(emoteParts.joined(separator: ","))"
        }
        return snapshot
    }

    private func fireInteractionChanges(before: [String: String]) {
        var fired: Set<String> = []
        let allEntries = timelineEntries + dayEntries
        for entry in allEntries {
            guard let entryId = entry.id, !fired.contains(entryId) else { continue }
            var emoteParts: [String] = []
            for emote in entry.emotes ?? [] {
                emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
            }
            let signature = "\(entry.likeCount ?? 0)|\(entry.likedByMe ?? false)|\(emoteParts.joined(separator: ","))"
            if before[entryId] != signature {
                fired.insert(entryId)
                onInteractionChanged?(entryId, entry.likeCount, entry.likedByMe, entry.emotes)
            }
        }
    }

    /// 自定义下拉指示器跟随（消息页 updateCustomPullIndicator 同款）：
    /// 手指行程（pan 手势自顶部锚点起算）× 0.48 阻尼、上限 116；转满一圈在指示高 67.2（= 触发行程 140pt × 0.48），满格点即触发点；图标 alpha 在 30–67.2 间淡入至满。
    /// 指示器是表内子视图：屏内底边 = 安全区顶 + 指示高（基线内边距已计入 contentRaw），
    /// 顶边随表回弹裁剪；刷新中不跟随。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        // 双图标互斥（一向）：首屏/程序加载态（timelineState == .loading）由
        // 背景加载 spinner 独占指示，下拉跟随在此态一律不画——此前跟随无此
        // 守卫（触发侧 scrollViewDidEndDragging 有 .loading 守卫，跟随侧没有），
        // 空表加载中下拉会同时出现背景 spinner（20pt，顶 +40）与下拉图标
        // （32pt），即“有时候两个刷新图标”。这是状态级禁用（跟随直接返回，
        // 不计算指示高、不画图标），不是把图标移出可视区假装藏掉。
        if timelineState == .loading {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            refreshIconView.setPullProgress(0)
            refreshIconView.alpha = 0
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            refreshIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        // 锚点一次拖动只锁一次：中途不再凭 offset/inset 阈值清掉——
        // 顶栏显隐改 contentInset.top（60pt）或重载顶 offset，
        // 都会把阈值顶到手指下面，旧口径一清锚点 fingerRaw 即归零、
        // 指示高塌掉，图标还没触发就缩回去。锚点只在拖动结束清
        // （scrollViewDidEndDragging 与上方 !isDragging 分支）。
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            refreshIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            refreshIconView.setPullProgress(progress)
            // 时间线与消息页的关键差别：消息页表框顶 = 安全区顶，表框裁剪会把
            // 指示高 <30 时的图标（中心在安全区顶之上）裁掉；本页表框贴页顶，
            // 表框裁剪裁不掉它，早期图标会 faint 地出现在灵动岛带内。故用 alpha
            // 门模拟同一裁剪：图标中心在指示高 30 时才越过安全区顶，30 以下
            // alpha 强制 0，30–67.2 间按 (指示-30)/37.2 淡入至满 alpha；转满一圈在
            // 指示高 67.2（= 触发行程 140pt × 0.48），满格点即触发点。
            if indicatorHeight <= 30 {
                refreshIconView.alpha = 0
            } else {
                refreshIconView.alpha = min(1, (indicatorHeight - 30) / 37.2)
            }
        }
    }

    /// 自定义下拉刷新进入（消息页 beginCustomPullRefresh 同款，基线适配时间线）：
    /// 指示固定 84 高 + 转圈，回包到即收回（第 2 项后无 0.5 秒最低展示，见 loadTimelineFirstPage 完成分支），
    /// 刷新中内边距 = 基线（安全区顶 + 可见时 60）+ 84，屏内指示底边 = 基线 +84，
    /// 图标中心 = 基线 +54，灵动岛下方；减动效时直接落位，不播 0.38s 动画。
    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing || timelineState == .loading {
            return
        }
        pullRefreshController.begin(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: view.safeAreaInsets.top + (headerTopInsetVisible ? 60 : 0),
                            bottom: 90 + view.safeAreaInsets.bottom),
            killInertia: true,
            animation: .screen
        ) {
            // 112 刷新节流（仅手势下拉）：上次首屏网络成功 5 秒内且已有行时，
            // 不再发网络请求，指示头随 0.38s 收回动画收回（第 2 项后首屏完成
            // 分支也不再等 500ms）；程序侧刷新（重拍 tab/详情回写/
            // 登录翻转）不受此限。begin 顶部的
            // timelineState == .loading 守卫仍在：静默对齐在途时下拉直接忽略。
            if TapThrottle.isThrottled(since: lastTimelineFirstPageSuccessAt, interval: 5), !timelineEntries.isEmpty {
                endCustomPullRefresh()
                return
            }
            // 原 pullToRefresh 体（触觉改由 scrollViewDidEndDragging 给一次，见下）：
            // G16：刷新时先保存选中日（reloadTimeline keepDay 分支内保留），
            // 跳过当日拉取，只拉一次最终选中日；不再先拉今天再拉回原选中日。
            // 第 2 项 A 调用点 2/2（下拉刷新）：keepSelectedDay 下守卫接在刷新
            // 完成后——当日/月份回包到达时消费本标志；2026-11-04 不跳日口径：
            // 选中日已空也不跳转，只清挂起、走正常空态。
            pendingEntryJumpCheck = true
            reloadTimeline(keepSelectedDay: true)
            // fixall-sync 5-27 集成接线：被守卫挡下的同步在下拉刷新时重跑（内部去重已覆盖已同步/在途）。
            BearyEntrySync.shared.kickForCurrentUser()
            refreshHeaderHeight()
        }
    }

    private func endCustomPullRefresh() {
        pullRefreshController.end(
            scrollView: tableView,
            pullView: pullView,
            icon: refreshIconView,
            baseline: .init(top: view.safeAreaInsets.top + (headerTopInsetVisible ? 60 : 0),
                            bottom: 90 + view.safeAreaInsets.bottom),
            animation: .screen
        )
    }

    /// 发布后补拉待办变迁（第三批体验检查第 1 项）：只处理选中日——先清
    /// 分区快照再重载面板分区，刷新表头“同步中”后缀；待办已落盘
    /// （resolved）时再静默重拉该日，把新篇接进面板（未变时回包不碰表）。
    @objc private func handlePendingRefetchChanged(_ note: Notification) {
        guard let dayKey = note.userInfo?["dayKey"] as? String, dayKey == selectedDayKey else { return }
        cachedSections = nil
        updateChrome()
        if !reloadDayPanelSectionIfStable() { tableView.reloadData() }
        if note.userInfo?["resolved"] as? Bool == true {
            fetchDayEntries(key: dayKey, clear: false)
        }
    }

    // MARK: - 表头搭建

    /// 追加项二：悬浮日期头搭建。样式与现有时间线组头一致（13 粗体灰、
    /// 左缩进 36、上下边距 18/8）；不透明底（BearyColors.bg 动态色）；
    /// 落在安全区下方（top 锚 safeAreaLayoutGuide）；本身不拦截触摸。
    private func setupStickyHeader() {
        // 容器钉在安全区顶沿、裁掉上滑出界的部分；显隐统一走容器，
        // 吸顶条自身不再单独 isHidden（容器藏即全藏）。
        stickyHeaderContainer.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderContainer.backgroundColor = .clear
        stickyHeaderContainer.isUserInteractionEnabled = false
        stickyHeaderContainer.clipsToBounds = true
        stickyHeaderContainer.isHidden = true
        view.addSubview(stickyHeaderContainer)
        NSLayoutConstraint.activate([
            stickyHeaderContainer.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stickyHeaderContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stickyHeaderContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        stickyHeaderView.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderView.backgroundColor = BearyColors.bg
        stickyHeaderView.isUserInteractionEnabled = false
        stickyHeaderLabel.translatesAutoresizingMaskIntoConstraints = false
        stickyHeaderLabel.font = BearyDynamicType.scaledFont(for: UIFont.boldSystemFont(ofSize: 13))
        stickyHeaderLabel.adjustsFontForContentSizeCategory = true
        stickyHeaderLabel.textColor = BearyColors.gray
        stickyHeaderLabel.numberOfLines = 1
        stickyHeaderLabel.isUserInteractionEnabled = false
        stickyHeaderView.addSubview(stickyHeaderLabel)
        stickyHeaderContainer.addSubview(stickyHeaderView)
        NSLayoutConstraint.activate([
            stickyHeaderView.topAnchor.constraint(equalTo: stickyHeaderContainer.topAnchor),
            stickyHeaderView.leadingAnchor.constraint(equalTo: stickyHeaderContainer.leadingAnchor),
            stickyHeaderView.trailingAnchor.constraint(equalTo: stickyHeaderContainer.trailingAnchor),
            stickyHeaderView.bottomAnchor.constraint(equalTo: stickyHeaderContainer.bottomAnchor),
            stickyHeaderLabel.topAnchor.constraint(equalTo: stickyHeaderView.topAnchor, constant: 18),
            stickyHeaderLabel.leadingAnchor.constraint(equalTo: stickyHeaderView.leadingAnchor, constant: 36),
            stickyHeaderLabel.trailingAnchor.constraint(equalTo: stickyHeaderView.trailingAnchor, constant: -16),
            stickyHeaderLabel.bottomAnchor.constraint(equalTo: stickyHeaderView.bottomAnchor, constant: -8),
        ])
        statusBarBgView.translatesAutoresizingMaskIntoConstraints = false
        statusBarBgView.backgroundColor = BearyColors.bg
        statusBarBgView.isUserInteractionEnabled = false
        statusBarBgView.isHidden = false
        view.insertSubview(statusBarBgView, belowSubview: stickyHeaderContainer)
        // 层级钉死：底色恒在表之上、吸顶容器之下，后续再加覆盖层也不至于把它压到表后。
        view.bringSubviewToFront(statusBarBgView)
        view.bringSubviewToFront(stickyHeaderContainer)
        NSLayoutConstraint.activate([
            statusBarBgView.topAnchor.constraint(equalTo: view.topAnchor),
            statusBarBgView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            statusBarBgView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            statusBarBgView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        ])
    }

    /// 追加项二：悬浮日期头跟随。位置跟随只走 transform、不做 UIView 动画
    /// （减动效下同样是跟随，无需分支）；日期变化时的新旧交替走
    /// animateStickyDateChange（同一 label 两段衔接，只动 transform/opacity，
    /// 减动效下直接换字）。顶替位移同样只动 transform，滚动回调不改约束、
    /// 不调 layoutIfNeeded，滑出部分由容器裁掉。
    /// 当前分区 = 组头已越过悬浮区顶沿、且分区底仍在顶沿下方的最末分区；
    /// 当日面板分区是当前分区时悬浮头全程不出现（面板组头可见时不重复，
    /// 面板行仍占顶时也不抢；面板整体滚出、后续分区接管时才出现）。
    /// 112：组头可见时悬浮头不叠加——current 只看组头顶沿是否越过悬浮区
    /// 顶沿，但组头本身仍占悬浮区时（组头正滑出悬浮区，或 rectForHeader
    /// 估算位置与实测位置有差、悬浮头提前亮起），悬浮头与组头会同屏显示
    /// 同一日期（如顶部悬浮“10 月 31 日”下方组头又显一次“10 月 31 日”）。
    /// 故加实测门控：能拿到 headerView 时用其 frame，否则回落
    /// rectForHeader；组头底沿仍在悬浮区顶沿下方（即组头仍与悬浮区重叠）
    /// 时隐藏悬浮头，组头底沿滑出悬浮区顶沿后悬浮头再接替显示（组头残影
    /// 若落在状态栏区，由随悬浮头同显的状态栏底色盖住）。日期文案与
    /// 分组/排序/分页逻辑不动，悬浮头本身不删。
    /// 下一分区组头顶进悬浮区时，吸顶条 transform.ty 随之变负、被顶上去
    /// （标准顶替；滑出容器顶沿的部分被裁掉，不改高度、不改约束）。
    private func updateStickyHeader() {
        // 刷新失败条在屏时吸顶日期头让位：两者同占内容顶区，叠加会重叠且错位；
        // 条收起后 updateStickyHeader 重入即恢复。
        if refreshFailedBanner.isBannerVisible { hideStickyHeader(); return }
        guard tableView.window != nil else { hideStickyHeader(); return }
        let sections = currentSections()
        let count = min(tableView.numberOfSections, sections.count)
        guard count > 0 else { hideStickyHeader(); return }
        let top = tableView.contentOffset.y + view.safeAreaInsets.top
        // 顶替贴合点取吸顶条实测高度（布局后即准），未布局时回落字体算式。
        let headerHeight = stickyHeaderView.bounds.height > 0
            ? stickyHeaderView.bounds.height
            : 18 + ceil(stickyHeaderLabel.font.lineHeight) + 8
        let bottom = top + headerHeight
        var current: Int?
        for index in 0..<count {
            let headerTop = tableView.rectForHeader(inSection: index).minY
            let sectionBottom = tableView.rect(forSection: index).maxY
            if headerTop <= top && sectionBottom > top {
                current = index
            }
        }
        guard let current = current, current < sections.count else { hideStickyHeader(); return }
        // 当日面板分区永不进悬浮头；置顶区无标题，也不进悬浮头。
        if isDayPanelSection(current, in: sections) || isPinnedSection(current, in: sections) { hideStickyHeader(); return }
        // 112 组头可见门控：当前分区自己的组头仍与悬浮区重叠时不亮悬浮头，
        // 组头底沿滑出悬浮区顶沿后才接替。实测 frame 优先（headerView 仅在
        // 组头真实显示时返回，不受估算行高影响）；取不到时回落 rectForHeader。
        // 坐标均为表内容坐标：top 即悬浮区顶沿对应的内容坐标。
        let currentHeaderRect: CGRect
        if let headerView = tableView.headerView(forSection: current) {
            currentHeaderRect = headerView.frame
        } else {
            currentHeaderRect = tableView.rectForHeader(inSection: current)
        }
        if currentHeaderRect.maxY > top {
            hideStickyHeader()
            return
        }
        let title = sections[current].title
        if stickyHeaderCurrentSection != current || stickyHeaderCurrentTitle != title {
            animateStickyDateChange(to: title)
            stickyHeaderCurrentSection = current
            stickyHeaderCurrentTitle = title
        }
        var offset: CGFloat = 0
        let next = current + 1
        if next < count {
            let nextHeaderTop = tableView.rectForHeader(inSection: next).minY
            if nextHeaderTop < bottom {
                offset = nextHeaderTop - bottom
            }
        }
        // 顶替只动 transform：立即生效、不触发布局，滚动回调不改约束；
        // 滑出容器顶沿的部分由容器裁掉，不进状态栏区。换日时旧条已被全裁
        // （不可见），位移归零无可见跳变。
        if stickyHeaderView.transform.ty != offset {
            stickyHeaderView.transform = CGAffineTransform(translationX: 0, y: offset)
        }
        if stickyHeaderContainer.isHidden {
            stickyHeaderContainer.isHidden = false
        }
    }

    /// 吸顶日期换日动效：旧日期上滑淡出、新日期从下方滑入淡入，同时走、
    /// 吸顶日期换日动效：同一 label 两段衔接、只动 transform/opacity。
    /// 旧日期上滑淡出（motion.micro 0.18s easeIn）→ 在 alpha=0 时换字 → 新日期从下方
    /// 滑入淡入（motion.micro 0.18s easeOut），总时长 0.36s；任何时刻只显示一个日期，
    /// 相邻日期文案仅差一字时也不再出现双字重影。快速连续换日时新退场以
    /// beginFromCurrentState 从当前呈现态平滑反向（不 snap）；只有最后一段
    /// 退场完成时才换字，中途被取代的退场 completion 以 finished=false 回调、
    /// 跳过换字，不闪中间日期。减动效下直接换字。
    private func animateStickyDateChange(to title: String) {
        let wasHidden = stickyHeaderContainer.isHidden
        if UIAccessibility.isReduceMotionEnabled {
            stickyHeaderLabel.layer.removeAllAnimations()
            stickyHeaderLabel.transform = .identity
            stickyHeaderLabel.alpha = 1
            stickyHeaderLabel.text = title
            return
        }
        if wasHidden {
            // 首次出现（刚从隐藏恢复）：容器尚不可见，打断复位无可见 snap；
            // 只有出场（从下方滑入淡入），无旧日期可退。
            stickyHeaderLabel.layer.removeAllAnimations()
            stickyHeaderLabel.transform = .identity
            stickyHeaderLabel.alpha = 1
            stickyHeaderLabel.text = title
            stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: 8)
            stickyHeaderLabel.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut]) {
                self.stickyHeaderLabel.transform = .identity
                self.stickyHeaderLabel.alpha = 1
            }
            return
        }
        // 可见态换日：不 removeAllAnimations（那会把呈现态 snap 回模型态），
        // 新退场直接从当前呈现态起手；被取代的旧退场 completion 以
        // finished=false 回调、跳过换字。
        UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
            self.stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: -8)
            self.stickyHeaderLabel.alpha = 0
        } completion: { finished in
            guard finished else { return }
            // 此时 alpha=0：换字与 transform 复位（上滑终态 -8 → 下方 +8）
            // 均不可见，入场从 +8 滑回静止态，静止 frame 与基线与换日前一致。
            self.stickyHeaderLabel.text = title
            self.stickyHeaderLabel.transform = CGAffineTransform(translationX: 0, y: 8)
            UIView.animate(withDuration: BearyMotion.micro, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
                self.stickyHeaderLabel.transform = .identity
                self.stickyHeaderLabel.alpha = 1
            }
        }
    }

    private func hideStickyHeader() {
        if stickyHeaderContainer.isHidden == false {
            stickyHeaderContainer.isHidden = true
        }
        // 注意：此处不再藏 statusBarBgView——换日交接时吸顶头藏起的那几帧，
        // 正是真实组头滑进状态栏区的时刻，底色必须留着盖住它。
        stickyHeaderCurrentSection = nil
        stickyHeaderCurrentTitle = nil
        // 隐藏时在途动效一律打断并复位（此时容器不可见，无 snap 可见），
        // 顶替位移同步归零，不留残影与残位移给下次出现。
        stickyHeaderLabel.layer.removeAllAnimations()
        stickyHeaderLabel.transform = .identity
        stickyHeaderLabel.alpha = 1
        stickyHeaderView.transform = .identity
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        updateCustomPullIndicator()
        updateStickyHeader()
        // 加载三件套·加载更多：滑到离底部一屏时预加载下一页（复用现有
        // loadTimelineNextPage；loading/失败/无更多时守卫拦住）。
        if !timelineLoadingMore, timelineHasMore, !timelinePageFailed, !timelineEntries.isEmpty {
            let y = scrollView.contentOffset.y
            let remaining = scrollView.contentSize.height - (y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom)
            if remaining <= scrollView.bounds.height {
                loadTimelineNextPage()
            }
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === tableView else { return }
        // 自定义下拉触发（消息页同款）：手指原始行程满 140pt 松手才刷新。
        // M12（91 包）：触发给一次轻触觉；程序触发的刷新不走这里。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && timelineState != .loading && !isCustomPullRefreshing {
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
        // 秒开批·图片预热：不减速即已停稳，直接预热下一屏。
        if !decelerate { prefetchNextScreen() }
    }

    /// 秒开批·图片预热：滚动停稳时预热下一屏；滚动开始时取消在途预热，
    /// 不与当前屏抢连接。
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        prefetchNextScreen()
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        BearyImagePrefetcher.shared.cancel()
    }

    private func buildHeader() {
        headerContainer.backgroundColor = BearyColors.bg


        countsLabel.translatesAutoresizingMaskIntoConstraints = false
        // R8：统计行文字（正文类）走 scaledFont + adjusts。
        countsLabel.font = BearyDynamicType.captionFont()
        countsLabel.adjustsFontForContentSizeCategory = true
        countsLabel.textColor = BearyColors.gray
        // 跳动修：计数行恒占一行高。首屏 fitted 时计数为空，空文本 label 在
        // fitting 下高度塌掉，表头算短；计数写入后重算长出一行，整列瞬间下跳。
        // 行高钉死一行（≥ 行高：有文案时内在高度若略大仍以其为准，不裁剪），
        // 首帧即按有计数的高度搭，计数写入不再改表头高。字号变化时约束常量
        // 在 traitCollectionDidChange 里随新字号重算。
        let countsMinHeight = countsLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: countsLabel.font.lineHeight)
        countsMinHeight.isActive = true
        countsLabelMinHeightConstraint = countsMinHeight

        calendarCard.translatesAutoresizingMaskIntoConstraints = false
        calendarCard.onSelectDay = { [weak self] day in
            self?.didSelectCalendarDay(day)
        }
        calendarCard.onToggleView = { [weak self] in
            self?.toggleCalendarView()
        }
        // 横滑切周/切月、年月长按/方向键步进：步长由 VC 按模式换算。
        calendarCard.onStepCalendar = { [weak self] delta in
            self?.stepCalendar(delta: delta)
        }
        // 跟手横滑预览：卡片横滑锁定时问 VC 要邻周/邻月格子（不改状态、不拉数）。
        calendarCard.onPreviewStepDays = { [weak self] delta in
            self?.calendarDaysPreviewingStep(delta: delta)
        }
        calendarCard.onStepYear = { [weak self] delta in
            self?.stepCalendarYear(delta: delta)
        }
        calendarCard.onStepMonth = { [weak self] delta in
            self?.stepCalendarMonth(delta: delta)
        }
        calendarCard.onGoToday = { [weak self] in
            self?.goToToday()
        }
        // R15-L1：日历失败重试只留卡内一处（didTapStats 重拉全部可视失败月份）。
        calendarCard.onRetry = { [weak self] in
            self?.didTapStats()
        }

        // 写一笔速写器：写选中那天的日记，见 BearyInlineComposerView；
        // 发布回调走 publishInlineComposer。
        inlineComposer.translatesAutoresizingMaskIntoConstraints = false
        inlineComposer.presenter = self
        inlineComposer.onToast = { [weak self] message in
            self?.showTimelineToast(message: message)
        }
        inlineComposer.onHeightChanged = { [weak self] in
            self?.refreshComposerRowHeight()
        }
        inlineComposer.onPublish = { [weak self] snapshot in
            self?.publishInlineComposer(snapshot)
        }
        inlineComposer.onFocusChanged = { [weak self] focused in
            self?.inlineComposerFocused = focused
        }
        inlineComposer.onRequireLogin = { [weak self] in
            self?.onRequireLogin?()
        }

        // 表头顺序（v14 改版；标题 2026-12-07 Li 定摘掉，pill 组随 #3090
        // 撤掉、整行消失）：合并统计行（共 X 篇／
        // 私密／公开／连续天数／本月，本月计数只在统计行留）→ 日历
        // → 日记；写一笔速写器 2026-12-01 改版后不再挂表头，改为当日
        // 面板第 0 行（分组标题正下方）。≥821pt 居中列 / ≤820pt 全宽列
        // 与左右各 16 边距一律不动（见下方约束与 SceneDelegate 宽度口径）。
        let stack = UIStackView(arrangedSubviews: [countsLabel, calendarCard])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.setCustomSpacing(2, after: countsLabel)
        headerContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: headerContainer.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: headerContainer.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: headerContainer.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: headerContainer.bottomAnchor),
        ])
        tableView.tableHeaderView = headerContainer
        // 游客态隐藏写一笔速写器（2026-12-01 Li 定）：表头初建即按当前登录态算一次。
        updateInlineComposerVisibility()
    }

    /// 表头高度待重算：refreshHeaderHeight 在表宽为 0 时置位，
    /// 宽一就绪即由 viewDidLayoutSubviews 消费重算，不静默丢弃。
    private var headerHeightNeedsRefresh = false

    private func refreshHeaderHeight() {
        let width = tableView.bounds.width
        guard width > 0 else {
            headerHeightNeedsRefresh = true
            return
        }
        headerHeightNeedsRefresh = false
        lastHeaderWidth = width
        headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        let size = headerContainer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        if headerContainer.frame.height != size.height {
            headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: size.height)
            tableView.tableHeaderView = headerContainer
        }
    }

    private func fittingHeaderHeight() -> CGFloat {
        let width = tableView.bounds.width
        guard width > 0 else { return headerContainer.frame.height }
        headerContainer.frame = CGRect(x: 0, y: 0, width: width, height: 0)
        let size = headerContainer.systemLayoutSizeFitting(
            CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        return size.height
    }

    /// TL-4 翻页/切换动效（审计 14 重构）：目标切换与补拉请求先行——
    /// mutate（含 renderCalendar 与 fetchCalendarMonthsForCurrentView）
    /// 在动画开始前同步执行，请求不再等 0.18s 淡出才发起；视觉只剩
    /// 一次 0.22s 交接（淡入 + 表头高度 FLIP），合计约 0.22s（原 0.18 淡出
    /// + 0.24 淡回 ≈ 0.42s）。同一 runloop 内先 mutate 再把卡片置为淡出初态，
    /// 下一帧才开始呈现，故用户看不到未过动画的新内容闪现；减动效时仍直接
    /// 变更、无动效。
    /// 周/月切换卡片不再横移：旧口径淡入 + 横移 8pt 回位，切换时卡片先偏右
    /// 8pt 再滑回原位，观感即“左右漂移”；现只剩淡入，卡片位置与宽度纹丝
    /// 不动，只有里面的日期内容变。翻页（stepCalendar）早已不走本过渡。
    /// 6-3 例外（日历高度部分，定版不改 transform）：表头高度本身就是
    /// tableHeaderView 的布局高度，表体各行必须随高度差整体平移——只对
    /// calendarCard 做 scaleY 会把格子/日期圆压扁（30pt 圆、50pt 行高失真），
    /// 只做平移 + 裁剪则新月多出的行会被裁掉、或与表体行重叠；高度差只能
    /// 由 frame + layoutIfNeeded 带过去。卡片自身的淡入仍只动 alpha，不在此例外内。删行高度收起不在本文件（回收站
    /// 文件，#5 批已定例外），此处不动。
    private func performCalendarTransition(mutate: @escaping () -> Void) {
        if UIAccessibility.isReduceMotionEnabled {
            mutate()
            refreshHeaderHeight()
            return
        }
        let oldHeight = headerContainer.frame.height
        mutate()
        let newHeight = fittingHeaderHeight()
        calendarCard.alpha = 0
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .curveEaseOut], animations: {
            self.calendarCard.alpha = 1
            if abs(newHeight - oldHeight) >= 1 {
                self.headerContainer.frame = CGRect(x: 0, y: 0, width: self.tableView.bounds.width, height: newHeight)
                self.tableView.tableHeaderView = self.headerContainer
                self.tableView.layoutIfNeeded()
            }
        }, completion: { [weak self] _ in self?.refreshHeaderHeight() })
    }


    /// 月视图错峰时要跳过的本周日期 key（网页 calStaggerMonthCells 口径）。
    private func currentWeekKeys() -> Set<String> {
        guard let anchor = calendarAnchor else { return [] }
        guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return [] }
        var keys: Set<String> = []
        for offset in 0..<7 {
            guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
            keys.insert(BearyBeijingDay.dayKey(year: day.year, month: day.month, day: day.day))
        }
        return keys
    }


    /// 116 数据填入动效：文案／数字变化时只淡入该元素本身（alpha 0→1、
    /// 0.26s，不动 transform／布局、不重建节点、不缩放弹一下）；同值不赋值
    /// 不重播；减动效或未进窗口时直设终值。按钮只淡入 titleLabel，图标
    /// （火苗／回收站图标）不动，符合“数字只动数字本身”。
    private func setLabelTextFaded(_ label: UILabel, _ text: String) {
        BearyLabelFade.setText(text, on: label, duration: BearyMotion.normal)
    }

    /// 计数行入口（v14 改版）：统计已并入标题下方一行小字，统一走
    /// updateMergedStatsLine（116：文案不变时不重写、不重播淡入）。
    private func updateCountsLabel() {
        updateMergedStatsLine()
    }

    /// 64 包反馈修（第 3 项）：写新日记后统计行失效——清已渲染签名并丢掉当前视图月份缓存，
    /// 使随后 reloadTimeline 的非强制月份拉取真正走网络（否则缓存命中、统计恒旧）。
    /// 切日期、翻页、删除、恢复均不调本方法（删除/恢复走强制重拉 + 签名比对）。
    func invalidateStatsLine() {
        lastStatsLineSignature = nil
        lastStatsStreak = nil
        lastStatsMonthTotal = nil
        for key in monthKeysForCurrentView() {
            calendarCache.removeValue(forKey: key)
            // r17-C1：落盘恢复的旧数据标记随缓存一起摘（统计不再认旧）；
            // calendarSnapshotRestoreTried 故意不清——删缓存后走网络重拉，
            // 不得用旧落盘把刚失效的缓存顶回去。
            calendarStreakUnknownKeys.remove(key)
        }
    }
    private var lastStatsLineSignature: String?
    /// 统计行上次渲染的数值（与签名分离：数值段替换时也要同步，供下次比对）。
    private var lastStatsStreak: Int?
    private var lastStatsMonthTotal: Int?

    // MARK: - 统计行与日历失败态（R15-L1：悬浮条已收掉，重试只留卡内）
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            // 跳动修：计数行最小高度随新字号重算（否则大字号下行高钉死旧值、文案被裁）。
            countsLabelMinHeightConstraint?.constant = countsLabel.font.lineHeight
        }
    }

    /// 连续写作行：网页 .cal-stats（13.5 灰、数字墨色加粗、16pt 橙色火苗图标）。
    /// 火苗图为本批新建的 icon_fire 资产（beary.html #beary-fire sprite 路径渲染）。
    /// R15-L1：日历失败重试只留卡内一处（BearyCalendarCardView.setLoadFailed，
    /// 重试走 didTapStats）；统计行失败时只留空、不再变重试入口（旧 G14
    /// 统计行重试与 113 顶部悬浮条随本支一并收掉）。在途/缺失月份不出加载态
    ///（无“日历加载中…”）。
    /// 合并统计行（v14 改版：statsButton 已删，统计退到标题下方一行小字）：
    /// “共 X 篇 · 私密 X · 公开 X”＋streak>0 时“ · 已连续写 X 天”＋
    /// “ · 本月共 X 篇”；streak 0 天整项不显示；日历失败/未知态时只出
    /// counts 部分。updateCountsLabel 与 updateStatsLine 都走本函数；
    /// 文案不变时不重写（签名守卫）。
    private func updateMergedStatsLine() {
        // 卡内失败行先于签名守卫更新——切月/重试后失败态可能已变，显隐每次重算
        //（不靠签名守卫）；显隐真变时重算表头高度（失败行约 20pt）。
        let visibleKeys = monthKeysForCurrentView()
        let failedUncached = visibleKeys.filter { calendarFailed.contains($0) && calendarCache[$0] == nil }
        let failedStale = visibleKeys.filter { calendarFailed.contains($0) && calendarCache[$0] != nil }
        let anyVisibleCached = visibleKeys.contains { calendarCache[$0] != nil }
        let failedText: String
        if !failedUncached.isEmpty, anyVisibleCached {
            failedText = "只加载了一部分"
        } else if !failedStale.isEmpty, failedUncached.isEmpty {
            failedText = NSLocalizedString("common.showing_previous_content", comment: "")
        } else {
            failedText = "日历加载失败"
        }
        if calendarCard.setLoadFailed(!failedUncached.isEmpty || !failedStale.isEmpty, text: failedText) {
            refreshHeaderHeight()
        }
        var parts: [String] = []
        // 2026-12-06 本地优先收窄：篇数统计行不再分私密／公开（全部日记
        // 均为私密，timeline.stats.summary 的「公开 %d」恒为 0、已过期）；
        // 总篇数显示待后续 xcstrings 支补一个「共 %d 篇」单 key 再恢复，
        // 本支先去掉整段计数，只留连续天数与本月篇数。
        let anyVisibleFailed = visibleKeys.contains { calendarFailed.contains($0) && calendarCache[$0] == nil }
        if !anyVisibleFailed, let primaryKey = primaryStatsMonthKey(), let data = calendarCache[primaryKey] {
            let monthTotal = data.monthTotal ?? 0
            if data.streak == nil, calendarStreakUnknownKeys.contains(primaryKey) {
                // r17-C1：跨日恢复的 streak 未重新确认（nil）时不报连续天数，
                // 只报本月篇数；刷新到达后恢复完整行。
                parts.append(String(format: NSLocalizedString("timeline.stats.month_total", comment: ""), monthTotal))
            } else {
                let streak = data.streak ?? 0
                if streak > 0 {
                    parts.append(String(format: NSLocalizedString("timeline.stats.streak", comment: ""), streak))
                }
                parts.append(String(format: NSLocalizedString("timeline.stats.month_total", comment: ""), monthTotal))
            }
        }
        let text = parts.joined(separator: " · ")
        guard text != lastStatsLineSignature else { return }
        lastStatsLineSignature = text
        setLabelTextFaded(countsLabel, text)
    }

    /// 旧统计行入口（statsButton 已删）：统一走合并统计行。
    private func updateStatsLine() {
        updateMergedStatsLine()
    }

    private func primaryStatsMonthKey() -> String? {
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return nil }
            return BearyBeijingDay.monthKey(year: anchor.year, month: anchor.month)
        case .month:
            guard let displayed = calendarDisplayedMonth else { return nil }
            return BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)
        }
    }

    // MARK: - 时间线拉取

    /// 开发者模式变化：日期 / 假日记改动走整页重拉（锚点按假日重算）；
    /// 强制态直接置态渲染；字号只重载表（字号在 configure 时重算）。
    @objc private func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "date", "fakeEntries":
            reloadTimeline(keepSelectedDay: false)
        case "forcedTimeline":
            applyDevForcedTimeline()
        case "font":
            tableView.reloadData()
        default:
            break
        }
    }

    /// 开发者模式时间线强制态（仅内存）：error / empty / loading 直接置态渲染，不发请求；
    /// 清除后走一次正常重拉。
    private func applyDevForcedTimeline() {
        switch BearyDevPreviewState.forcedTimeline {
        case .none:
            reloadTimeline(keepSelectedDay: false)
        case .error:
            timelineState = .failed
            timelineUnauthorized = false
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        case .empty:
            timelineState = .loaded
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        case .loading:
            timelineState = .loading
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        }
    }

    private func loadTimelineFirstPage(completion: (() -> Void)? = nil, force: Bool = false) {
        // 截图测试种子：只画缓存快照，不发首拉——种子态网络模拟为离线，首拉必失败，
        // 失败态会顶掉已落表的种子内容；静默对齐／下拉／重载都走这里，种子态一律跳过。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled {
            completion?()
            return
        }
        // 账号隔离：任何一次真实取数即结束首帧身份待确认态（见 identityPendingFirstLoad）。
        identityPendingFirstLoad = false
        // 112：在途跳过（force 除外）——跳过时不 bump seq、不改状态，
        // 在途回包自会渲染；completion 暂存、在途匹配完成时补调。
        if timelineFirstPageInFlight && force == false {
            if let completion = completion {
                timelineFirstPagePendingCompletions.append(completion)
            }
            return
        }
        // 本次刷新真正启动：旧失败条收起，本次结果自会再定。
        setRefreshFailedBannerVisible(false)
        // 开发者模式强制态（仅内存）：不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedTimeline != .none {
            applyDevForcedTimeline()
            completion?()
            return
        }
        timelineFirstPageSeq += 1
        // 审计 r16 第 17 项：首拉重开即清分页退避（新一轮分页从头计）。
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        let seq = timelineFirstPageSeq
        timelineFirstPageInFlight = true
        timelineState = .loading
        updateChrome()
        // M2：已有行只更新变化行——刷新前记下旧分区，成功后若分区结构（日期键序列）
        // 不变则按行 diff 插删改，否则回落整表 reloadData（首屏旧表为空时同样 reloadData）。
        let oldSections = currentSections()
        let hadOldRows = timelineEntries.isEmpty == false
        // 113：常规刷新（force 除外、已有行）先走 since 增量——新篇前插、
        // 旧篇不动、不跳顶；空表、force、游标取不到时走全量。
        if force == false,
           let head = timelineEntries.first,
           let cursor = head.createdAt,
           let headId = head.id, !headId.isEmpty {
            loadTimelineSince(
                seq: seq, oldSections: oldSections, hadOldRows: hadOldRows,
                cursor: cursor, headId: headId, completion: completion
            )
        } else {
            fetchTimelineFirstPageFull(
                seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
            )
        }
    }

    /// 113：首屏全量取数（原 loadTimelineFirstPage 的取数体，不动口径；
    /// since 失败/无新条目时同一 seq/在途标记内续发本函数，不再过在途守卫）。
    private func fetchTimelineFirstPageFull(seq: Int, oldSections: [DaySection], hadOldRows: Bool, completion: (() -> Void)? = nil) {
        // A4：回包处理（自发请求与接手预取共用；BearyAPI 回调不在主线程，
        // 先回主线程；旧回包凭 seq 丢弃，丢弃时仍结束刷新指示）。
        let handleResult: (Result<EntryList, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 旧回包直接丢弃（见 timelineFirstPageSeq 注释）：表与模型均已由新加载接管。
                // 卡死路径修法：丢弃时仍结束刷新指示（只跳过模型更新），不让
                // “旧请求被取代”等于“刷新头永不结束”；后续新加载的完成分支
                // 因旗标已清而 no-op，不会二次复位。
                // 112：在途标记归新请求所有，丢弃分支不动标记（新请求完成时清）；
                // 暂存的 completion 同样归新请求完成时补调，此处不补调。
                guard seq == strongSelf.timelineFirstPageSeq else {
                    strongSelf.refreshIconView.stopSpinning()
                    strongSelf.endCustomPullRefresh()
                    return
                }
                strongSelf.timelineFirstPageInFlight = false
                // 开发者模式强制态（仅内存）：真实回包（成功或失败）一律不接受，按强制态渲染。
                if BearyDevPreviewState.forcedTimeline != .none {
                    strongSelf.applyDevForcedTimeline()
                    strongSelf.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
                    return
                }
                switch result {
                case .success(let list):
                    strongSelf.timelineEntries = list.entries ?? []
                    // B-G7: patch the day-panel copy from the fresh timeline copy
                    // before diff/reload, so both copies render the same state.
                    strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                    strongSelf.trashCountValue = list.trashCount ?? 0
                    strongSelf.trashCountKnown = true
                    strongSelf.countsValue = list.tlCounts
                    strongSelf.timelineHasMore = (list.entries ?? []).count >= strongSelf.firstPageLimit
                    // 110：首屏成功即写时间线缓存（下次冷启动缓存优先；
                    // 只在已登录时写，避免游客态写 guest 桶；失败不写）。
                    if let uid = SessionManager.shared.currentUser?.id {
                        BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: strongSelf.timelineEntries, hasMore: strongSelf.timelineHasMore, trashCount: strongSelf.trashCountValue, counts: strongSelf.countsValue)
                    }
                    // 开发者模式 1000 篇假日记（仅内存）：快照已存真实首屏，
                    // 此处再替换内存模型、停分页；当日面板随假模型派生（不写日缓存，见 derive 内守卫）。
                    if BearyDevPreviewState.fakeEntriesEnabled {
                        strongSelf.timelineEntries = BearyDeveloperMode.shared.makeFakeEntries(count: 1000)
                        strongSelf.timelineHasMore = false
                        if let key = strongSelf.selectedDayKey {
                            strongSelf.deriveDayPanelFromFirstPageIfCovered(key: key)
                        }
                    }
                    strongSelf.lastTimelineFirstPageSuccessAt = Date()
                    // 112：keepDay 刷新的增量当日面板——首屏已覆盖选中日时
                    // 直接派生，不再另发当日请求；未覆盖或失败时回落正向拉取。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        strongSelf.deriveDayPanelFromFirstPageIfCovered(key: deferredKey)
                    }
                    strongSelf.timelineState = .loaded
                    strongSelf.timelinePageFailed = false
                    strongSelf.updateCountsLabel()
                    // 同上：计数写入后重算表头高度，防统计行被压缩裁剪。
                    strongSelf.refreshHeaderHeight()
                case .failure(let error):
                    // 游客本地日记：从未登录过的游客首拉 401 不算失败——本地行
                    // 已在表里（见 applyGuestLocalTimeline），或 reloadTimeline 清表
                    // 后可从本地 −1 桶恢复（见 restoreGuestLocalTimelineIfNeeded），
                    // 不亮失败条、不置失败态、不清已有行（与 fetchDayEntries
                    // 的游客口径一致）；无本地日记的游客仍走旧失败态。
                    if SessionManager.shared.currentUser == nil,
                       !SessionManager.shared.hasPriorSession {
                        strongSelf.restoreGuestLocalTimelineIfNeeded()
                    }
                    if SessionManager.shared.currentUser == nil,
                       !SessionManager.shared.hasPriorSession,
                       !strongSelf.timelineEntries.isEmpty {
                        strongSelf.timelineState = .loaded
                        strongSelf.timelinePageFailed = false
                        strongSelf.refreshHeaderHeight()
                    } else {
                        strongSelf.timelineState = .failed
                        // 已有内容时首拉失败不 toast、不清列表，改由列表顶的原位失败条提示
                        //（私信会话列表／广场同款）；空表仍走 updateChrome 的居中失败态。
                        if hadOldRows {
                            strongSelf.setRefreshFailedBannerVisible(true)
                        }
                    }
                    if case .unauthorized = error {
                        strongSelf.timelineUnauthorized = true
                    }
                    // 112：首屏失败时暂存的当日面板仍需刷新——回落正向拉取，
                    // 面板失败态与旧口径一致（面板不被首屏失败拖空）。
                    // 选区已切走时不回落（新日的正向拉取自有面板归属）。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        if strongSelf.selectedDayKey == deferredKey {
                            strongSelf.fetchDayEntries(key: deferredKey, clear: false)
                        }
                    }
                }
                let diffEligible: Bool
                if case .success = result { diffEligible = true } else { diffEligible = false }
                strongSelf.finishTimelineFirstPage(
                    diffEligible: diffEligible, oldSections: oldSections,
                    hadOldRows: hadOldRows, completion: completion
                )
            }
        }
        // A4：接手在途预取——同账号的首屏请求已在途时
        // 不再另发一份，复用同一份回包走同一套首拉渲染；seq 与在途标记
        // 归本函数所有，预取回包到时按首拉口径渲染并清标记。
        if let uid = SessionManager.shared.currentUser?.id,
           BearyTimelinePrefetch.adoptFirstPageIfInFlight(userId: uid, vis: nil, completion: handleResult) {
            return
        }
        BearyAPI.shared.fetchTimelineFirstPage(completion: handleResult)
    }

    /// 113：首屏收尾（原 loadTimelineFirstPage 的尾巴，全量与 since 共用）——
    /// diff 成功即插删改、否则整表重载；结束下拉头/菊花；补调 completion
    /// 与在途暂存的 completion。
    private func finishTimelineFirstPage(diffEligible: Bool, oldSections: [DaySection], hadOldRows: Bool, completion: (() -> Void)?) {
        if diffEligible, hadOldRows, tableView.window != nil,
           applyFirstPageDiff(oldSections: oldSections) {
            // diff 已插删改，跳过整表重载。
        } else {
            tableView.reloadData()
            if didShowTimelineSkeleton && hasShownTimelineRows {
                // 加载三件套·骨架淡出后内容入场：首屏行从上到下每块错开 60ms、
                // 依次淡入并上移 8px（骨架背景视图由 updateChrome 0.26s 淡出）。
                tableView.layoutIfNeeded()
                let cells = (tableView.indexPathsForVisibleRows ?? []).sorted().compactMap { tableView.cellForRow(at: $0) }
                BearyLoadingUX.staggerIn(cells: cells, delayStep: 0.06, yOffset: 8)
            }
        }
        // 首屏已落表：之后重载恢复 60ms/8px 入场错峰；本次是否错峰
        // 由上面分支在置位前判定，故首进直接落位、之后仍错峰。
        if !timelineEntries.isEmpty || !dayEntries.isEmpty {
            hasShownTimelineRows = true
        }
        updateChrome()
        if isCustomPullRefreshing {
            // 自定义下拉回包到即收回（第 2 项后无 0.5 秒最低展示，消息页同款已同步去掉）。
            self.endCustomPullRefresh()
        } else {
            refreshIconView.stopSpinning()
        }
        completion?()
        // 112：在途跳过时暂存的 completion 在此补调（匹配完成才调；
        // 失败同样补调——调用方按失败快照处理，不静默吞掉）。
        let pendingFirstPageCompletions = timelineFirstPagePendingCompletions
        timelineFirstPagePendingCompletions.removeAll()
        for pendingCompletion in pendingFirstPageCompletions {
            pendingCompletion()
        }
        // 刷新跑完后栏回到可见（下拉刷新/首拉均经此收口）。
        restoreChromeAfterTimelineAction()
    }

    /// 113 since 增量刷新：只拉比首条新的时间线条目，前插合并，不动
    /// hasMore、不重置滚动位置（diff 插行在顶部，旧行下推不跳顶）。
    /// 失败或无新条目时同一 seq/在途标记内回落全量；计数只在回包带值时
    /// 更新（since 回包不含 recent_published，计数仍在）。
    private func loadTimelineSince(seq: Int, oldSections: [DaySection], hadOldRows: Bool, cursor: Int, headId: String, completion: (() -> Void)? = nil) {
        let knownIds = Set(timelineEntries.compactMap { $0.id })
        BearyAPI.shared.fetchEntriesSince(
            scope: .timeline, since: cursor, sinceId: headId,
            sortKey: { $0.createdAt }, knownIds: knownIds,
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 旧回包直接丢弃（全量同款）：只结束刷新指示，不动模型。
                guard seq == strongSelf.timelineFirstPageSeq else {
                    strongSelf.refreshIconView.stopSpinning()
                    strongSelf.endCustomPullRefresh()
                    return
                }
                // 开发者模式强制态（仅内存）：在途增量回包不接受，按强制态渲染。
                if BearyDevPreviewState.forcedTimeline != .none {
                    strongSelf.timelineFirstPageInFlight = false
                    strongSelf.applyDevForcedTimeline()
                    strongSelf.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
                    return
                }
                switch result {
                case .failure:
                    strongSelf.fetchTimelineFirstPageFull(
                        seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                    )
                case .success(let result):
                    // 补拉带缺口：不谎报成功，走失败同款回落全量首拉。
                    if result.hasGap {
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    let fresh = result.entries
                    let firstList = result.firstList
                    // 开发者模式 1000 篇假日记：增量前插不混入假模型，走全量由注入点统一处理。
                    if BearyDevPreviewState.fakeEntriesEnabled {
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    // 发布后插顶竞态：静默 since 请求发出后、回包前，refreshAfterPublish
                    // 的单篇回包可能已把新篇插进模型；knownIds 是请求发出时拍的，不含它，
                    // 服务端会把它再吐回来——此处凭当前模型二次去重，否则模型里出现重复行
                    //（diff 的 newIndexById 守卫会回落 reloadData，但重复行本身已进模型）。
                    let currentIds = Set(strongSelf.timelineEntries.compactMap { $0.id })
                    let newItems = fresh.filter { entry in
                        guard let entryId = entry.id else { return false }
                        return !knownIds.contains(entryId) && !currentIds.contains(entryId)
                    }
                    if newItems.isEmpty {
                        // 无新条目：仍走全量 diff 口径对齐一次互动态等字段，
                        // 模型与表结构不变（diff 无变化即不动表），故不闪、不丢。
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    strongSelf.timelineFirstPageInFlight = false
                    strongSelf.timelineEntries = newItems + strongSelf.timelineEntries
                    // B-G7 同款：先 patch 当日面板的旧行互动态，再前插选中日新篇。
                    strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                    if let selectedKey = strongSelf.selectedDayKey, strongSelf.dayEntriesKey == selectedKey {
                        let dayNew = newItems.filter { entry in
                            guard let created = entry.createdAt else { return false }
                            return BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) == selectedKey
                        }
                        if !dayNew.isEmpty {
                            let dayKnown = Set(strongSelf.dayEntries.compactMap { $0.id })
                            let dayFresh = dayNew.filter { entry in
                                guard let entryId = entry.id else { return false }
                                return !dayKnown.contains(entryId)
                            }
                            if !dayFresh.isEmpty {
                                strongSelf.dayEntries = dayFresh + strongSelf.dayEntries
                                if let cachedDay = strongSelf.dayEntriesCache[selectedKey] {
                                    strongSelf.cacheDayEntries(key: selectedKey, entries: dayFresh + cachedDay)
                                }
                            }
                        }
                    }
                    if let trashCount = firstList.trashCount {
                        strongSelf.trashCountValue = trashCount
                        strongSelf.trashCountKnown = true
                    }
                    if let counts = firstList.tlCounts { strongSelf.countsValue = counts }
                    // hasMore 不动：since 只补头部，旧页分页游标不受影响。
                    if let uid = SessionManager.shared.currentUser?.id {
                        BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: strongSelf.timelineEntries, hasMore: strongSelf.timelineHasMore, trashCount: strongSelf.trashCountValue, counts: strongSelf.countsValue)
                    }
                    strongSelf.lastTimelineFirstPageSuccessAt = Date()
                    // 112 keepDay 同款：首屏已覆盖选中日时直接派生当日面板。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        strongSelf.deriveDayPanelFromFirstPageIfCovered(key: deferredKey)
                    }
                    strongSelf.timelineState = .loaded
                    strongSelf.timelinePageFailed = false
                    strongSelf.updateCountsLabel()
                    strongSelf.refreshHeaderHeight()
                    strongSelf.finishTimelineFirstPage(
                        diffEligible: true, oldSections: oldSections,
                        hadOldRows: hadOldRows, completion: completion
                    )
                }
            }
        }
    }

    /// 首屏刷新行 diff：分区键序列必须全等、每行必须有唯一 id，
    /// 任一异常即返回 false 由调用方回落 reloadData，绝不带病插删。
    private func applyFirstPageDiff(oldSections: [DaySection]) -> Bool {
        // 纵深校验：diff 的前提是表当前仍显示 oldSections。首屏加载与分页追加/
        // 选日重载交错时，模型新旧快照可能一致但表已被改写（计数对不上即
        // Invalid_Batch_Updates）；计数不符一律回落 reloadData，绝不带病批更新。
        // numberOfSections/numberOfRows 取表当前已渲染态（非数据源实时查询），
        // 故能反映 reloadData/批更新后的表状态。
        guard tableView.numberOfSections == oldSections.count else { return false }
        for section in 0..<oldSections.count {
            guard tableView.numberOfRows(inSection: section) == expectedRowCount(for: section, entriesCount: oldSections[section].entries.count) else { return false }
        }
        let newSections = currentSections()
        guard newSections.count == oldSections.count else { return false }
        for index in 0..<oldSections.count {
            guard oldSections[index].dayKey == newSections[index].dayKey else { return false }
        }
        var deletes: [IndexPath] = []
        var inserts: [IndexPath] = []
        var reloads: [IndexPath] = []
        for section in 0..<oldSections.count {
            let oldRows = oldSections[section].entries
            let newRows = newSections[section].entries
            var oldIndexById: [String: Int] = [:]
            var newIndexById: [String: Int] = [:]
            for (row, entry) in oldRows.enumerated() {
                guard let entryId = entry.id, oldIndexById[entryId] == nil else { return false }
                oldIndexById[entryId] = row
            }
            for (row, entry) in newRows.enumerated() {
                guard let entryId = entry.id, newIndexById[entryId] == nil else { return false }
                newIndexById[entryId] = row
            }
            for (entryId, oldRow) in oldIndexById {
                if newIndexById[entryId] == nil {
                    deletes.append(tableIndexPath(forEntryRow: oldRow, section: section))
                }
            }
            for (entryId, newRow) in newIndexById {
                if let oldRow = oldIndexById[entryId] {
                    if entrySignature(oldRows[oldRow]) != entrySignature(newRows[newRow]) {
                        reloads.append(tableIndexPath(forEntryRow: oldRow, section: section))
                    }
                } else {
                    inserts.append(tableIndexPath(forEntryRow: newRow, section: section))
                }
            }
        }
        if deletes.isEmpty && inserts.isEmpty && reloads.isEmpty { return true }
        // 80 包 A2-3①：首屏 diff 新增行同样走错峰队列（willDisplay 起播），故插行
        // 动画用 .none、由 willDisplay 统一入场；减动效时保持 .fade。
        let staggerFirstPage = UIAccessibility.isReduceMotionEnabled == false && !inserts.isEmpty
        if staggerFirstPage {
            staggerInsertOrder = Dictionary(uniqueKeysWithValues: inserts.enumerated().map { ($0.element, $0.offset) })
            // 审计 r16 第 10 项：首屏 diff 新增行按首屏档入场（60ms／8pt）。
            staggerInsertFirstLoad = true
            staggerQueueGeneration = staggerGeneration
        }
        tableView.performBatchUpdates({
            if !deletes.isEmpty { self.tableView.deleteRows(at: deletes, with: .fade) }
            if !inserts.isEmpty { self.tableView.insertRows(at: inserts, with: staggerFirstPage ? .none : .fade) }
            if !reloads.isEmpty { self.tableView.reloadRows(at: reloads, with: .fade) }
        }, completion: nil)
        return true
    }

    /// 行内容签名：用于 diff 判定“变化行”。须覆盖行实际绘制的全部字段，
    /// 审计 5：此前只含正文/公开态/互动/定位——只改图片/尺寸/天气/气温/
    /// 心情/标题/引用/作者时会被判“无变化”而跳过重载，行恒显旧值。
    /// 变化行的更新仍走既有批更新（delete/insert/reloadRows）：未变化
    /// 的行不动表、不整表 reloadData，滚动位置不受影响；本函数只修
    /// “判不判得出变化”这一环，不另起更新机制。
    // 审计-时间线：签名计入 visibility（仅好友与私密的 isPublic 同为 false，缺它则切换后 diff 判无变化）。
    private func entrySignature(_ entry: Entry) -> String {
        var emoteParts: [String] = []
        for emote in entry.emotes ?? [] {
            emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
        }
        let images = (entry.images ?? []).joined(separator: ",")
        // 审计第 8 轮补正（时间线同款）：标签参与卡片绘制（BearyDiaryCardCell 按 entry.tags 出标签行），仅标签变化时签名必须变化，否则 applyFirstPageDiff / dayUnchanged / timelinePatchChanged 均判无变化、卡片恒显旧标签。顺序即服务端顺序，换序亦判为变化（与个人页 #1955 同口径）。
        let tagsPart = (entry.tags ?? []).joined(separator: ",")
        let dims = (entry.imgDims ?? [:]).map { "\($0.key):\($0.value.map(String.init).joined(separator: "x"))" }.sorted().joined(separator: ",")
        let live = (entry.liveVideos ?? [:]).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        let quote = entry.quote
        // 引用签名须覆盖全部参与引用卡绘制的字段：只比 id/正文/删除/锁定/
        // 公开时，引用只换图片、作者信息或可见性会被 dayUnchanged 误判为没变
        // （与详情页、个人页回填的签名覆盖口径一致；imgDims 现阶段服务端
        // 恒为 nil，仍先行纳入，透传后直接生效）。
        let quoteImages = (quote?.images ?? []).joined(separator: ",")
        let quoteDims = (quote?.imgDims ?? [:]).map { "\($0.key):\($0.value.map(String.init).joined(separator: "x"))" }.sorted().joined(separator: ",")
        let quotePart = "\(entry.quoteId ?? "")|\(quote?.id ?? "")|\(quote?.content ?? "")|\(quote?.gone ?? false)|\(quote?.locked ?? false)|\(quote?.isPublic ?? false)|\(quoteImages)|\(quoteDims)|\(quote?.authorName ?? "")|\(quote?.authorAvatar ?? "")|\(quote?.authorHandle ?? "")|\(quote?.visibility ?? "")|\(quote?.publishedAt ?? 0)"
        return "\(entry.content ?? "")|\(entry.isPublic ?? false)|\(entry.visibility ?? "")|\(entry.likeCount ?? 0)|\(entry.likedByMe ?? false)|\(emoteParts.joined(separator: ","))|\(entry.locationName ?? "")|\(entry.locationDistrict ?? "")|\(images)|\(tagsPart)|\(dims)|\(live)|\(entry.weather ?? "")|\(entry.temperatureC.map(String.init) ?? "")|\(entry.title ?? "")|\(quotePart)|\(entry.authorName ?? "")|\(entry.authorAvatar ?? "")|\(entry.authorPlus ?? 0)|\(entry.mentionedName ?? "")|\(entry.createdAt ?? 0)|\(entry.publishedAt ?? 0)"
    }

    private func loadTimelineNextPage(manual: Bool = false) {
        if timelineLoadingMore || !timelineHasMore { return }
        // 审计 r16 第 17 项：失败退避窗口内不发新请求（自动触发与手动重试同拦，
        // 防低速网络下滑动中连续触发分页；窗口到时自动恢复）。
        if let notBefore = timelinePageRetryNotBefore, ProcessInfo.processInfo.systemUptime < notBefore {
            // 手动点按被拦时给一句提示；自动触发被拦时静默，不刷 toast。
            if manual { showTimelineToast(message: NSLocalizedString("common.network_seems_slow", comment: "")) }
            return
        }
        guard let last = timelineEntries.last else { return }
        guard let lastEntryIdValue = last.id, let lastCreated = last.createdAt else { return }
        timelineLoadingMore = true
        timelinePageFailed = false
        updateChrome()
        // M2：分页新增行走 insertRows + 错峰滑入（willDisplay 起播），不再整表 reloadData。
        let oldSections = currentSections()
        // 80 包 A3：分页代际（首屏 timelineFirstPageSeq 同口径）——首屏重拉即作废在途分页。
        let nextPageSeq = timelineFirstPageSeq
        BearyAPI.shared.fetchEntries(scope: .timeline, limit: pageLimit, before: lastCreated, beforeId: lastEntryIdValue) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.timelineLoadingMore = false
                // 80 包 A3：离页（容器切页改 isHidden）或首屏已重拉时丢弃分页回包，
                // 只复位 loading 标记，不动模型与表。
                guard strongSelf.view.window != nil, strongSelf.view.isHidden == false,
                      nextPageSeq == strongSelf.timelineFirstPageSeq else { return }
                switch result {
                case .success(let list):
                    let fresh = list.entries ?? []
                    var known: Set<String> = []
                    for entry in strongSelf.timelineEntries {
                        if let entryIdValue = entry.id { known.insert(entryIdValue) }
                    }
                    for entry in fresh {
                        guard let entryIdValue = entry.id, !known.contains(entryIdValue) else { continue }
                        strongSelf.timelineEntries.append(entry)
                        known.insert(entryIdValue)
                    }
                    strongSelf.timelineHasMore = fresh.count >= strongSelf.pageLimit
                    strongSelf.timelinePageFailed = false
                    // 审计 r16 第 17 项：分页成功即清退避计数与窗口。
                    strongSelf.timelinePageFailureCount = 0
                    strongSelf.timelinePageRetryNotBefore = nil
                    if let diff = strongSelf.appendedPageDiff(oldSections: oldSections),
                       strongSelf.tableView.window != nil {
                        // 减动效时不排错峰队列，直接插行终值。
                        if UIAccessibility.isReduceMotionEnabled == false {
                            strongSelf.staggerInsertOrder = Dictionary(uniqueKeysWithValues: diff.stagger.enumerated().map { ($0.element, $0.offset) })
                            // 审计 r16 第 10 项：分页追加行按分页档入场（50ms／24pt）。
                            strongSelf.staggerInsertFirstLoad = false
                            strongSelf.staggerQueueGeneration = strongSelf.staggerGeneration
                        }
                        strongSelf.tableView.performBatchUpdates({
                            if !diff.sections.isEmpty { strongSelf.tableView.insertSections(diff.sections, with: .none) }
                            if !diff.rows.isEmpty { strongSelf.tableView.insertRows(at: diff.rows, with: .none) }
                        }, completion: nil)
                    } else {
                        strongSelf.tableView.reloadData()
                    }
                case .failure:
                    // G15：分页失败 toast，并保持脚部可重试（hasMore 不动、
                    // updateFooter 出“加载失败，重试”）。
                    strongSelf.timelinePageFailed = true
                    // 审计 r16 第 17 项：指数退避 2s 起、翻倍、上限 30s。
                    strongSelf.timelinePageFailureCount += 1
                    let backoff = min(2.0 * pow(2.0, Double(strongSelf.timelinePageFailureCount - 1)), 30.0)
                    strongSelf.timelinePageRetryNotBefore = ProcessInfo.processInfo.systemUptime + backoff
                    strongSelf.showTimelineToast(message: "加载失败")
                }
                strongSelf.updateChrome()
            }
        }
    }

    /// 分页追加的行 diff：追加页只能出现在尾部分区（旧分区键序列必须是新分区的前缀，
    /// 旧分区内旧行 id 顺序不变且新增行只在分区尾部），否则返回 nil 回落 reloadData。
    /// 分页追加 diff：返回旧分区尾部追加行 + 新增分区 + 全部新增行（供错峰映射）。
    /// 88 包 H3：新分区必须先插区、其行随区而来，不再单独插行——只插行属非法更新。
    private func appendedPageDiff(oldSections: [DaySection]) -> (rows: [IndexPath], sections: IndexSet, stagger: [IndexPath])? {
        let newSections = currentSections()
        guard newSections.count >= oldSections.count else { return nil }
        var rows: [IndexPath] = []
        var stagger: [IndexPath] = []
        for section in 0..<oldSections.count {
            guard oldSections[section].dayKey == newSections[section].dayKey else { return nil }
            let oldRows = oldSections[section].entries
            let newRows = newSections[section].entries
            guard newRows.count >= oldRows.count else { return nil }
            for row in 0..<oldRows.count {
                guard oldRows[row].id != nil, oldRows[row].id == newRows[row].id else { return nil }
            }
            for row in oldRows.count..<newRows.count {
                let ip = tableIndexPath(forEntryRow: row, section: section)
                rows.append(ip)
                stagger.append(ip)
            }
        }
        var sections = IndexSet()
        for section in oldSections.count..<newSections.count {
            sections.insert(section)
            for row in 0..<newSections[section].entries.count {
                stagger.append(tableIndexPath(forEntryRow: row, section: section))
            }
        }
        return (rows, sections, stagger)
    }

    // MARK: - 日历拉取与渲染

    private func fetchCalendarMonthsForCurrentView() {
        // 截图测试种子：日历只画本地周格，不发网络——种子态离线必失败，失败
        // 行「日历加载失败」会挂在日历卡里；周格由 renderCalendar 本地算。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled { return }
        let keys = monthKeysForCurrentView()
        // r17-C1：进页先恢复落盘圆点、再刷新当前月——内存未命中且未尝试过
        // 恢复的月份先走落盘（恢复体里按需强制刷新，见 restoreCalendarSnapshots）。
        restoreCalendarSnapshots(keys: keys)
        for key in keys {
            fetchCalendarMonth(key: key)
        }
        renderCalendar()
    }

    private func monthKeysForCurrentView() -> [String] {
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return [] }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return [] }
            var keys: [String] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                let key = BearyBeijingDay.monthKey(year: day.year, month: day.month)
                if !keys.contains(key) { keys.append(key) }
            }
            return keys
        case .month:
            guard let displayed = calendarDisplayedMonth else { return [] }
            return [BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)]
        }
    }

    /// r17-C1 月历落盘恢复：对未命中内存且未尝试过的月份读落盘（见
    /// BearyCalendarSnapshotStore）。恢复只填内存空缺——网络已先到时不覆盖；
    /// 恢复当月（savedDayKey == 今天）原样用服务端响应；跨日恢复只用日计数
    /// 与月总数，streak 丢掉待刷新确认（服务端 streak 按当天算，本地不重算）。
    /// 恢复后立即强制刷新该月（SWR：先画上次的圆点，再用网络确认），刷新
    /// 在途时 fetchCalendarMonth 的 calendarFetching 守卫会挡下重复请求。
    /// 账号/会话代次校验在 store 的回包处做（见 load 的 completion 守卫），
    /// 这里再验一次 uid 与代次——恢复期间切号则丢弃，不把旧号圆点画到新号页上。
    private func restoreCalendarSnapshots(keys: [String]) {
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        let generation = SessionManager.shared.currentSessionGeneration
        for key in keys {
            guard calendarCache[key] == nil, !calendarSnapshotRestoreTried.contains(key) else { continue }
            calendarSnapshotRestoreTried.insert(key)
            BearyCalendarSnapshotStore.load(accountId: uid, monthKey: key, sessionGeneration: generation) { [weak self] snapshot in
                guard let self = self else { return }
                guard let snapshot = snapshot else { return }
                guard SessionManager.shared.currentUser?.id == uid,
                      SessionManager.shared.currentSessionGeneration == generation else { return }
                guard self.calendarCache[key] == nil else { return }
                let todayKey = BearyBeijingDay.todayComponents().map { BearyBeijingDay.dayKey(year: $0.year, month: $0.month, day: $0.day) }
                var response = snapshot.response
                if snapshot.savedDayKey != todayKey {
                    // 跨日：streak 未重新确认，丢掉（统计行只报本月篇数）；
                    // 日计数与月总数是历史事实，保留。
                    response.streak = nil
                    self.calendarStreakUnknownKeys.insert(key)
                }
                self.calendarCache[key] = response
                self.renderCalendar()
                self.updateStatsLine()
                // 恢复即强制刷新确认（失败则留旧圆点 + 卡内失败行写上次的数据）。
                self.fetchCalendarMonth(key: key, force: true)
            }
        }
    }

    private func fetchCalendarMonth(key: String, force: Bool = false) {
        if !force && calendarCache[key] != nil { return }
        if calendarFetching.contains(key) { return }
        calendarFetching.insert(key)
        let requestUid = SessionManager.shared.currentUser?.id
        BearyAPI.shared.fetchCalendar(month: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.calendarFetching.remove(key)
                // r17-C1：回包时账号已变（切号/登出）即丢弃——旧号月历不得写进
                // 新号内存缓存，更不得落进新号的盘（落盘按 uid 分桶，见成功分支）。
                guard SessionManager.shared.currentUser?.id == requestUid else { return }
                switch result {
                case .success(let data):
                    strongSelf.calendarCache[key] = data
                    strongSelf.calendarFailed.remove(key)
                    // r17-C1：成功即落盘（原样存服务端响应，streak 不重算）；
                    // 刷新到达后该月不再是「上次的数据」，streak 未知态一并摘掉。
                    strongSelf.calendarStreakUnknownKeys.remove(key)
                    if let uid = requestUid {
                        BearyCalendarSnapshotStore.save(accountId: uid, monthKey: key, response: data)
                    }
                case .failure(let error):
                    strongSelf.calendarFailed.insert(key)
                    // 翻页失败清挂起：残留 pendingStepFollow 不得在之后某次
                    // 月份到达时把用户新点选的日子意外移走（网页失败恢复原选区
                    // 同口径；App 选区在跟随落定前本就未动，故只清挂起、不动选区）。
                    strongSelf.pendingStepFollow = false
                }
                strongSelf.updateStatsLine()
                // 审计-时间线：月份回包只重建该月网格——到达月不在当前视图内时不重渲日历、不重算表头高度（统计行自身有签名守卫，不受影响）。
                if strongSelf.monthKeysForCurrentView().contains(key) {
                    strongSelf.renderCalendar()
                    strongSelf.refreshHeaderHeight()
                }
                // 第 3/4 项：月份到达后先解翻页跟随（若仍挂起则跳过守卫，
                // 避免守卫动选区），跟随落定后再跑 calFixSel 守卫。
                if strongSelf.pendingStepFollow {
                    if strongSelf.tryStepFollowSelection() && strongSelf.pendingFixSelCheck {
                        _ = strongSelf.checkFixSelForSelectedDay()
                    }
                } else if strongSelf.pendingFixSelCheck {
                    _ = strongSelf.checkFixSelForSelectedDay()
                } else if strongSelf.pendingEntryJumpCheck {
                    // 第 2 项 A：初次进入 / 下拉刷新守卫在月份回包处消费。
                    // 翻页跟随挂起时走上一分支，本分支不抢翻页选区。
                    _ = strongSelf.checkEntryJumpForSelectedDay()
                }
            }
        }
    }

    private func calendarDayCounts(year: Int, month: Int, day: Int) -> (published: Int, unpublished: Int, loaded: Bool) {
        let key = BearyBeijingDay.monthKey(year: year, month: month)
        guard let data = calendarCache[key] else { return (0, 0, false) }
        let info = data.days?["\(day)"]
        let published = info?.pub ?? 0
        let unpublished = info?.priv ?? 0
        return (published, unpublished, true)
    }

    private func makeCalendarDay(year: Int, month: Int, day: Int, isOffMonth: Bool) -> BearyCalendarDay {
        let counts = calendarDayCounts(year: year, month: month, day: day)
        let todayNumber = BearyBeijingDay.todayNumber()
        let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day)
        let isFuture: Bool
        if let todayNumber = todayNumber, let dayNumber = dayNumber {
            isFuture = dayNumber > todayNumber
        } else {
            isFuture = false
        }
        var isToday = false
        if let today = BearyBeijingDay.todayComponents(timeZone: .current) {
            isToday = (today.year == year && today.month == month && today.day == day)
        }
        let key = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        let monthFailed = calendarFailed.contains(monthKey) && calendarCache[monthKey] == nil
        return BearyCalendarDay(
            year: year, month: month, day: day,
            isOffMonth: isOffMonth, isFuture: isFuture, isToday: isToday,
            isSelected: (selectedDayKey == key),
            published: counts.published, unpublished: counts.unpublished,
            dataLoaded: counts.loaded, dataFailed: monthFailed
        )
    }

    private func renderCalendar() {
        guard let days = buildCalendarDays(mode: calendarMode, anchor: calendarAnchor, displayed: calendarDisplayedMonth) else { return }
        switch calendarMode {
        case .week:
            // v14 改版：周/月同一块日历，标题只写年月（周模式用锚点所在年月，
            // 不再写“x月x日 – x月x日”周范围标题）；年月数字是两个分开的把手。
            guard let anchor = calendarAnchor else { return }
            calendarCard.setYearMonth(year: anchor.year, month: anchor.month)
            calendarCard.render(days: days, mode: .week)
        case .month:
            // v14 改版：标题只写年月（周/月同一块日历）。
            guard let displayed = calendarDisplayedMonth else { return }
            calendarCard.setYearMonth(year: displayed.year, month: displayed.month)
            calendarCard.render(days: days, mode: .month, weekKeys: currentWeekKeys())
        }
        updateStatsLine()
        updateCalendarTodayButton()
    }

    /// 日历格子纯构建：按给定锚点/月份与模式算出格子数组（不改状态、不拉数）。
    /// renderCalendar 与跟手横滑预览共用；缓存未到的月份按加载态画。
    private func buildCalendarDays(mode: BearyCalendarCardView.ViewMode, anchor: (year: Int, month: Int, day: Int)?, displayed: (year: Int, month: Int)?) -> [BearyCalendarDay]? {
        switch mode {
        case .week:
            guard let anchor = anchor else { return nil }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { return nil }
            var days: [BearyCalendarDay] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                days.append(makeCalendarDay(year: day.year, month: day.month, day: day.day, isOffMonth: false))
            }
            guard days.first != nil else { return nil }
            return days
        case .month:
            guard let displayed = displayed else { return nil }
            guard let dim = BearyBeijingDay.daysInMonth(year: displayed.year, month: displayed.month) else { return nil }
            guard let firstDate = BearyBeijingDay.date(year: displayed.year, month: displayed.month, day: 1) else { return nil }
            let firstWeekday = BearyBeijingDay.calendar.component(.weekday, from: firstDate)
            // 月视图前导空格按 locale 首日算（周一基 (firstWeekday + 5) % 7 已废）。
            let leading = (firstWeekday - BearyBeijingDay.localeFirstWeekday + 7) % 7
            var days: [BearyCalendarDay] = []
            if leading > 0 {
                guard let prevMonth = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: -1) else { return nil }
                guard let prevDim = BearyBeijingDay.daysInMonth(year: prevMonth.year, month: prevMonth.month) else { return nil }
                for day in (prevDim - leading + 1)...prevDim {
                    days.append(makeCalendarDay(year: prevMonth.year, month: prevMonth.month, day: day, isOffMonth: true))
                }
            }
            for day in 1...dim {
                days.append(makeCalendarDay(year: displayed.year, month: displayed.month, day: day, isOffMonth: false))
            }
            // 月视图恒占 6 行（42 格）：此前按当月周数补齐，4/5/6 行的月份
            // 卡片高度各差一整行；回到今天切到行数不同的月份时图框高度
            // 跟着跳。补齐后月视图高度恒定，回到今天只切选中日、不动图框
            // 高度；多出的尾格均为跨月占位（灰色、不可点）。
            let trailing = 42 - days.count
            if trailing > 0 {
                guard let nextMonth = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: 1) else { return nil }
                for day in 1...trailing {
                    days.append(makeCalendarDay(year: nextMonth.year, month: nextMonth.month, day: day, isOffMonth: true))
                }
            }
            return days
        }
    }

    /// 跟手横滑预览：算出往 delta 方向切一步后的日历格子（不改状态、
    /// 不拉数）；nil = 此方向不可翻。卡片在横滑锁定时调。
    private func calendarDaysPreviewingStep(delta: Int) -> [BearyCalendarDay]? {
        guard let target = steppedCalendarTarget(delta: delta) else { return nil }
        return buildCalendarDays(mode: calendarMode, anchor: target.anchor, displayed: target.displayed)
    }

    private func isCurrentWeek(weekStart: (year: Int, month: Int, day: Int)) -> Bool {
        guard let today = BearyBeijingDay.todayComponents() else { return false }
        guard let currentWeekStart = BearyBeijingDay.weekStartOf(year: today.year, month: today.month, day: today.day) else { return false }
        return currentWeekStart.year == weekStart.year && currentWeekStart.month == weekStart.month && currentWeekStart.day == weekStart.day
    }

    private func isCurrentMonth(displayed: (year: Int, month: Int)) -> Bool {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else { return false }
        return today.year == displayed.year && today.month == displayed.month
    }

    private func toggleCalendarView() {
        // G9：切换视图后对缺失月份补拉一次（fetchCalendarMonthsForCurrentView
        // 只发未缓存/未在途的月份）；在途时统计行不出加载态。
        // 不再长期停留在“全灰假装无日记”。此前严格零请求的注释已作废。
        var targetMode = calendarMode
        var targetDisplayed = calendarDisplayedMonth
        var targetAnchor = calendarAnchor
        switch calendarMode {
        case .week:
            targetMode = .month
            if let selected = selectedDayKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]) {
                    targetDisplayed = (year, month)
                }
            } else if let anchor = calendarAnchor {
                targetDisplayed = (anchor.year, anchor.month)
            }
        case .month:
            targetMode = .week
            if let selected = selectedDayKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
                    targetAnchor = (year, month, day)
                }
            } else if let displayed = calendarDisplayedMonth, let today = BearyBeijingDay.todayComponents(timeZone: .current), today.year == displayed.year && today.month == displayed.month {
                targetAnchor = today
            }
        }
        performCalendarTransition { [weak self] in
            guard let strongSelf = self else { return }
            strongSelf.calendarMode = targetMode
            strongSelf.calendarDisplayedMonth = targetDisplayed
            strongSelf.calendarAnchor = targetAnchor
            strongSelf.renderCalendar()
            // G9：目标视图的缺失月份在此补拉（renderCalendar 先出加载态）。
            strongSelf.fetchCalendarMonthsForCurrentView()
        }
    }

    /// 第 3 项翻周/翻月选区跟随（网页 calFlipPending 口径）：
    /// 在新周/月内先找锚点日，再全部往前、再全部往后（与 calFixSel 的
    /// 先往前再往后一致，不按距离交替）找最近有篇日，找到即重定选区并
    /// 重拉当日面板；新视图月份缓存未到齐时返回 false、挂起待月份到达后重试；
    /// 新视图内全无有篇日时返回 true（落定、保留原选区，不清选区）。
    /// 锚点：周模式 = 新锚点日；月模式 = 原选中日的“日号”落到新月（超月长则截断）。
    private func tryStepFollowSelection() -> Bool {
        guard selectedDayKey != nil else {
            pendingStepFollow = false
            return true
        }
        var candidateDays: [(year: Int, month: Int, day: Int)] = []
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { pendingStepFollow = false; return true }
            guard let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) else { pendingStepFollow = false; return true }
            var weekDays: [(year: Int, month: Int, day: Int)] = []
            for offset in 0..<7 {
                guard let day = BearyBeijingDay.shifted(year: weekStart.year, month: weekStart.month, day: weekStart.day, byDays: offset) else { continue }
                weekDays.append(day)
            }
            // 缓存未到齐（周跨两月时两月都要有）则挂起。
            for day in weekDays {
                if calendarCache[BearyBeijingDay.monthKey(year: day.year, month: day.month)] == nil { return false }
            }
            guard let anchorIndex = weekDays.firstIndex(where: { $0.year == anchor.year && $0.month == anchor.month && $0.day == anchor.day }) else { pendingStepFollow = false; return true }
            candidateDays.append(weekDays[anchorIndex])
            // 网页口径：先全部往前（锚点前一日 → 周首日），再全部往后
            // （锚点后一日 → 周末日），不按距离交替。
            var backwardIndex = anchorIndex - 1
            while backwardIndex >= 0 {
                candidateDays.append(weekDays[backwardIndex])
                backwardIndex -= 1
            }
            var forwardIndex = anchorIndex + 1
            while forwardIndex < weekDays.count {
                candidateDays.append(weekDays[forwardIndex])
                forwardIndex += 1
            }
        case .month:
            guard let displayed = calendarDisplayedMonth else { pendingStepFollow = false; return true }
            guard calendarCache[BearyBeijingDay.monthKey(year: displayed.year, month: displayed.month)] != nil else { return false }
            guard let dim = BearyBeijingDay.daysInMonth(year: displayed.year, month: displayed.month) else { pendingStepFollow = false; return true }
            var anchorDay = calendarAnchor?.day ?? 1
            if let selected = selectedDayKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let day = Int(parts[2]) { anchorDay = day }
            }
            anchorDay = min(max(anchorDay, 1), dim)
            candidateDays.append((displayed.year, displayed.month, anchorDay))
            // 网页口径：先全部往前（锚点日前一日 → 1 日），再全部往后
            // （锚点日后一日 → 月末日），不按距离交替。
            var backwardDay = anchorDay - 1
            while backwardDay >= 1 {
                candidateDays.append((displayed.year, displayed.month, backwardDay))
                backwardDay -= 1
            }
            var forwardDay = anchorDay + 1
            while forwardDay <= dim {
                candidateDays.append((displayed.year, displayed.month, forwardDay))
                forwardDay += 1
            }
        }
        for day in candidateDays {
            let counts = calendarDayCounts(year: day.year, month: day.month, day: day.day)
            if counts.published + counts.unpublished > 0 {
                pendingStepFollow = false
                selectDay(key: BearyBeijingDay.dayKey(year: day.year, month: day.month, day: day.day))
                return true
            }
        }
        pendingStepFollow = false
        return true
    }

    /// 第 4 项 calFixSel 通用守卫：选中日当月计数为 null（days 缺该日）
    /// 或 0 时不再触发跳转/取消（2026-11-04 不跳日口径：只清挂起、返回 false，
    /// 调用方走正常重载，面板显示该天空态）；计数 > 0 时不触发并清挂起。
    /// 月份缓存缺失时挂起并补拉，到达后由 fetchCalendarMonth 回包重试。
    /// 返回值现恒为 false（历史跳转/取消语义已随不跳日口径删除）。
    @discardableResult
    private func checkFixSelForSelectedDay() -> Bool {
        guard let key = selectedDayKey else {
            pendingFixSelCheck = false
            return false
        }
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            pendingFixSelCheck = false
            return false
        }
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        guard calendarCache[monthKey] != nil else {
            // 月份已失败则不再补拉（避免失败回包 → 守卫 → 再补拉的死循环）：
            // 挂起清掉、保留选区，统计行重试入口会重新拉取该月。
            if calendarFailed.contains(monthKey) {
                pendingFixSelCheck = false
                return false
            }
            pendingFixSelCheck = true
            fetchCalendarMonth(key: monthKey)
            return false
        }
        let counts = calendarDayCounts(year: year, month: month, day: day)
        if counts.published + counts.unpublished > 0 {
            pendingFixSelCheck = false
            return false
        }
        // 2026-11-04 不跳日口径：空日不跳转、不清选区，只清挂起、返回 false。
        pendingFixSelCheck = false
        return false
    }

    /// 第 2 项 A 初次进入 / 下拉刷新守卫（checkFixSel 的同月口径、
    /// 但走独立挂起标志 pendingEntryJumpCheck，不碰 pendingFixSelCheck）：
    /// 2026-11-04 不跳日口径：选中日当月计数 0 时不再跳转/取消，只清挂起、
    /// 返回 false（调用方走正常重载，面板显示该天空态）；计数 > 0 不动。
    /// 缓存缺失时挂起并补拉该月，到达后由 fetchCalendarMonth 回包的本守卫
    /// 分支重试；月份已失败时清挂起、保留选区（与 checkFixSel 同口径，
    /// 防失败回包 → 守卫 → 再补拉死循环）。返回值现恒为 false。
    /// 翻页路径永不调用本函数（翻页全空保留原选区）。
    @discardableResult
    private func checkEntryJumpForSelectedDay() -> Bool {
        guard let key = selectedDayKey else {
            pendingEntryJumpCheck = false
            return false
        }
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else {
            pendingEntryJumpCheck = false
            return false
        }
        let monthKey = BearyBeijingDay.monthKey(year: year, month: month)
        guard calendarCache[monthKey] != nil else {
            if calendarFailed.contains(monthKey) {
                pendingEntryJumpCheck = false
                return false
            }
            pendingEntryJumpCheck = true
            fetchCalendarMonth(key: monthKey)
            return false
        }
        let counts = calendarDayCounts(year: year, month: month, day: day)
        if counts.published + counts.unpublished > 0 {
            pendingEntryJumpCheck = false
            return false
        }
        // 2026-11-04 不跳日口径：空日不跳转、不清选区，只清挂起、返回 false。
        pendingEntryJumpCheck = false
        return false
    }

    /// 翻页目标：按模式与步长算出目标锚点/月份（含不翻进未来的守卫），
    /// 不改状态；stepCalendar 与跟手横滑预览共用。nil = 此方向不可翻。
    private func steppedCalendarTarget(delta: Int) -> (anchor: (year: Int, month: Int, day: Int)?, displayed: (year: Int, month: Int)?)? {
        var targetAnchor = calendarAnchor
        var targetDisplayed = calendarDisplayedMonth
        switch calendarMode {
        case .week:
            // 翻周锚点 = 点选日 + 7 天（网页 calFlip 以 calAnchor 为基；
            // 点选已同步 calendarAnchor，见 selectDay，但直接赋值选区/
            // 守卫路径可能让两者脱节，故翻周以点选日为准，点选缺失
            // 时才回落 calendarAnchor）。
            var base = calendarAnchor
            if let selected = selectedDayKey {
                let parts = selected.split(separator: "-")
                if parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) {
                    base = (year, month, day)
                }
            }
            guard let base = base else { return nil }
            // 下一周不许翻进未来：已是本周时 next 按钮本身已禁用，此处再拦一道。
            if delta > 0 {
                guard let weekStart = BearyBeijingDay.weekStartOf(year: base.year, month: base.month, day: base.day) else { return nil }
                if isCurrentWeek(weekStart: weekStart) { return nil }
            }
            guard let moved = BearyBeijingDay.shifted(year: base.year, month: base.month, day: base.day, byDays: delta * 7) else { return nil }
            targetAnchor = moved
        case .month:
            guard let displayed = calendarDisplayedMonth else { return nil }
            if delta > 0 && isCurrentMonth(displayed: displayed) { return nil }
            guard let moved = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: delta) else { return nil }
            targetDisplayed = moved
        }
        return (targetAnchor, targetDisplayed)
    }

    private func stepCalendar(delta: Int) {
        guard let target = steppedCalendarTarget(delta: delta) else { return }
        // 64 包反馈修（第 7 项）：翻页不再走 performCalendarTransition——旧路径先整卡
        // 淡出 + 横移、再淡回并重挂 tableHeaderView，表头整块（时间线顶部到日历图底部）
        // 肉眼可见闪一下；翻页只外科更新日历网格内容：锚点/月份直改、网格重渲（复用
        // 的日期钮不重播动效）、表头高度同步直设（refreshHeaderHeight 本就无动画），
        // 头部、统计、日历容器节点不重建、不重播动效。视图切换（周/月）仍走过渡动画。
        calendarAnchor = target.anchor
        calendarDisplayedMonth = target.displayed
        // 第 3 项：锚点改完即挂起跟随；缓存已齐时当场跟随，
        // 未齐时月份到达后在 fetchCalendarMonth 回包里跟随。
        if selectedDayKey != nil {
            pendingStepFollow = true
        }
        fetchCalendarMonthsForCurrentView()
        if pendingStepFollow {
            _ = tryStepFollowSelection()
        }
        refreshHeaderHeight()
    }

    /// 年月把手步进（v14 改版）：长按年份数字拖动／方向键只换年，
    /// 月份和号数不动（选中日与锚点只改年份）。
    private func stepCalendarYear(delta: Int) {
        guard delta != 0 else { return }
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return }
            let targetYear = anchor.year + delta
            let dim = BearyBeijingDay.daysInMonth(year: targetYear, month: anchor.month) ?? 28
            calendarAnchor = (year: targetYear, month: anchor.month, day: min(anchor.day, dim))
        case .month:
            guard let displayed = calendarDisplayedMonth else { return }
            calendarDisplayedMonth = (year: displayed.year + delta, month: displayed.month)
        }
        fetchCalendarMonthsForCurrentView()
        refreshHeaderHeight()
    }

    /// 年月把手步进（v14 改版）：长按月份数字拖动／方向键只换月，
    /// 拖过 12 月自动跨年（shiftedMonth 处理）；选中日保留号数，
    /// 超月长时截断到月末（同月模式翻页口径）。
    private func stepCalendarMonth(delta: Int) {
        guard delta != 0 else { return }
        switch calendarMode {
        case .week:
            guard let anchor = calendarAnchor else { return }
            guard let moved = BearyBeijingDay.shiftedMonth(year: anchor.year, month: anchor.month, byMonths: delta) else { return }
            let dim = BearyBeijingDay.daysInMonth(year: moved.year, month: moved.month) ?? 28
            calendarAnchor = (year: moved.year, month: moved.month, day: min(anchor.day, dim))
        case .month:
            guard let displayed = calendarDisplayedMonth else { return }
            guard let moved = BearyBeijingDay.shiftedMonth(year: displayed.year, month: displayed.month, byMonths: delta) else { return }
            calendarDisplayedMonth = moved
        }
        fetchCalendarMonthsForCurrentView()
        refreshHeaderHeight()
    }

    /// C10 “今”钮显隐：显示月份/周不含今天，或选中日不是今天时浮现；
    /// 回到今天后 renderCalendar 重算即隐藏。只读 anchor/displayed/
    /// selected，不改任何已有状态；renderCalendar 是唯一漏斗（翻页、
    /// 切换视图、月份回包、点选日全经此），故挂在末尾即全覆盖。
    private func updateCalendarTodayButton() {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else {
            calendarCard.setTodayButtonVisible(false)
            return
        }
        let todayKey = BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day)
        let containsToday: Bool
        switch calendarMode {
        case .week:
            if let anchor = calendarAnchor,
               let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day) {
                containsToday = isCurrentWeek(weekStart: weekStart)
            } else {
                containsToday = false
            }
        case .month:
            if let displayed = calendarDisplayedMonth {
                containsToday = isCurrentMonth(displayed: displayed)
            } else {
                containsToday = false
            }
        }
        calendarCard.setTodayButtonVisible(!containsToday || selectedDayKey != todayKey)
    }

    /// C10 回到今天：先把锚点与显示月归到今天（月视图下 selectDay
    /// 的同日分支不碰 displayed 月，光调它回不到当月；周视图下
    /// selectDay 本就同步锚点，此处同值无害），再复用 selectDay 切日
    /// + 补拉当月圆点，不另写切日路径。切日动效即现有口径：网格复用
    /// 钮不重播错峰、新格子走既有 0.26s / 0.03 步进错峰，不另加转场动画（翻页
    /// 64 包反馈修已定“只外科更新网格、不整卡转场”）。
    /// 手动点“今”作废翻页跟随挂起（与手动点选日作废定位挂起同口径），
    /// 防在途月份回包把选区跟回旧视图；reload 守卫挂起不动，与点选
    /// 当日格子同语义（见未决风险）。
    private func goToToday() {
        guard let today = BearyBeijingDay.todayComponents(timeZone: .current) else { return }
        pendingStepFollow = false
        calendarAnchor = (year: today.year, month: today.month, day: today.day)
        calendarDisplayedMonth = (year: today.year, month: today.month)
        selectDay(key: BearyBeijingDay.dayKey(year: today.year, month: today.month, day: today.day))
        fetchCalendarMonthsForCurrentView()
        restoreChromeAfterTimelineAction()
    }

    // MARK: - 当日面板（TL-7/TL-8）

    /// 审计四轮增量 06：缓存命中面板（内存命中与落盘回填后共用）——
    /// 整表重载仍保留：换日整表重载是 66 包闪退修法，缓存使重载直接渲染
    /// 出数据，不再有“空面板等网络”的白屏，时间线行因数据未变不闪
    /// （reloadData 本身不播入场动效；新面板行走 N3 错峰）。
    /// 后台静默刷新：不清面板、不闪，数据变了才对齐（见回包分支）。
    private func showCachedDayPanel(entries: [Entry], key: String, reduceMotion: Bool) {
        dayEntries = entries
        dayEntriesKey = key
        dayState = .loaded
        tableView.reloadData()
        updateChrome()
        refreshHeaderHeight()
        if reduceMotion == false {
            daySwitchStagger = Dictionary(uniqueKeysWithValues: entries.indices.map { (tableIndexPath(forEntryRow: $0, section: 0), $0) })
            daySwitchGeneration = staggerGeneration
            daySwitchTitleFade = true
        }
        fetchDayEntries(key: key, clear: false)
    }

    /// 审计四轮增量 06：缓存未命中面板（与缓存命中分支对称抽出）——
    /// 切日闪退修：换日分支不再走 reloadSections——点按驱动的更新
    /// 上下文里分段数守卫也挡不住 UIKit Invalid Batch Updates，改整表重载。
    /// N3：换日回包到达时给新行错峰（见 fetchDayEntries 回包分支）。
    private func showNetworkDayPanel(key: String, reduceMotion: Bool) {
        tableView.reloadData()
        updateChrome()
        refreshHeaderHeight()
        if reduceMotion == false {
            daySwitchTitleFade = true
        }
        daySwitchArrivalKey = key
        fetchDayEntries(key: key, clear: true)
    }

    private func didSelectCalendarDay(_ day: BearyCalendarDay) {
        selectDay(key: day.key)
    }

    /// 热力图点某天 → 时间线跳到该日（公开入口，容器在切页之后调；视图已加载）。
    func openDay(key: String) {
        selectDay(key: key)
    }

    /// TL-8：点已选中日不取消筛选，只重渲 + 重拉当日；
    /// E4-5：同日在途拉取未完成时不重复发请求。
    private func selectDay(key: String) {
        // 80 包 A2-3③：切日先清错峰队列并 +1 代际，旧队列条目不得在新日数据行上重播。
        staggerGeneration += 1
        clearStaggerEntries()
        // R15 P2-7：点日期即准备数据——动画开始前同步发起后台磁盘预读
        // （内存命中 / 已在途 / 非全部档时内部直接返回），退场动画与取数
        // 并行，不再等 0.18s 退场完成才在提交里碰磁盘；减动效 / 无可见旧行 /
        // 无旧面板时直接提交的路径同样先预读，无等待。
        prepareDayEntriesInBackground(key: key)
        // 6A 定位守卫：定位触发的切日保留 pending；用户手动切日即作废 pending。
        if locateDaySelection {
            locateDaySelection = false
        } else {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
        }
        // 点选同步 calendarAnchor（网页周视图点选口径；此前点选不更新
        // 锚点是 bug：翻周基点会落在旧锚点而非点选日）。解析失败时不动锚点。
        // 重复点选同日也同步（修锚点漂移后重拍即回正）。
        let keyParts = key.split(separator: "-")
        if keyParts.count == 3, let year = Int(keyParts[0]), let month = Int(keyParts[1]), let day = Int(keyParts[2]) {
            calendarAnchor = (year, month, day)
        }
        if key == selectedDayKey {
            renderCalendar()
            // 本批 4b：打开当天面板不再整表 reloadData（已有时间线行会跟着重播/闪）——
            // 分区结构不变时只以 .fade 重载当日面板分区，守卫失败才回落整表。
            if !reloadDayPanelSectionIfStable() {
                tableView.reloadData()
            }
            fetchDayEntries(key: key, clear: false)
            updateInlineComposerDay()
            return
        }
        let hadPanel = selectedDayKey != nil
        // 换日定向滑入：以新旧选中日比较定方向——新日更早往下翻、更晚往上翻；
        // 无旧面板（首次）或减动效时不滑，沿用旧错峰入场。方向存在本轮 selectDay
        // 的状态里，提交（缓存／落盘／网络）与回包到达分支共用；下一轮 selectDay
        // 开头经 clearStaggerEntries 清掉。
        daySwitchSlideDirection = {
            guard UIAccessibility.isReduceMotionEnabled == false,
                  hadPanel, let oldKey = selectedDayKey, key != oldKey else { return nil }
            return key < oldKey ? .earlier : .later
        }()
        selectedDayKey = key
        updateInlineComposerDay()
        renderCalendar()
        // N3：换日时日历标题淡入（仅非减动效；只动标题 alpha，不动高度）。
        if UIAccessibility.isReduceMotionEnabled == false && tableView.window != nil {
            calendarCard.fadeTitleForDaySwitch()
        }
        // N2+N3 换日提交：缓存命中即时显示 + 后台静默刷新；未命中走旧路
        // （先整表重载空面板、再等网络回包）。提交只执行一次：退场动画
        // 完成时若代际已变（用户又切了新日 / 清了选区），本次提交作废，
        // 由更新的 selectDay / 清选区流程接管，避免旧日数据盖掉新日。
        let switchGeneration = staggerGeneration
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let commitDaySwitch = { [weak self] in
            guard let self = self, self.staggerGeneration == switchGeneration, self.selectedDayKey == key else { return }
            // 缓存分两层：内存命中即时显示；点按时 prepareDayEntriesInBackground
            //（R15 P2-7）已在后台预读落盘，退场动画期间回填内存，提交时多半
            // 已命中；仍未命中时落盘读改异步（审计四轮增量 06 的 dayDiskReadQueue），
            // 回主线程复核通过才回填内存并按命中同款处理 + 静默刷新。
            // 提交处永不在主线程碰磁盘。
            if let cached = self.dayEntriesCache[key] {
                self.showCachedDayPanel(entries: cached, key: key, reduceMotion: reduceMotion)
            } else {
                // 审计四轮增量 06：内存未命中时落盘读改异步——Data(contentsOf:)
                // ＋JSON 解码不再占切日首帧。面板先不动（旧日行已退场淡出），
                // 读完回主线程复核代次/选中日/账号，通过才回填内存并按命中/
                // 未命中分流；期间用户又切日/清选区/切号（同样 +1 代际），
                // 过期结果直接丢弃，由新的 selectDay 流程接管。
                let requestAccountId = SessionManager.shared.currentUser?.id
                self.dayDiskReadQueue.async { [weak self] in
                    let disk: [Entry]? = {
                        guard let uid = requestAccountId else { return nil }
                        return BearyEntrySyncStore.loadDay(accountId: uid, dayKey: key)
                    }()
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self,
                              self.staggerGeneration == switchGeneration,
                              self.selectedDayKey == key,
                              SessionManager.shared.currentUser?.id == requestAccountId else { return }
                        if let disk = disk {
                            self.dayEntriesCache[key] = disk
                            self.showCachedDayPanel(entries: disk, key: key, reduceMotion: reduceMotion)
                        } else {
                            self.showNetworkDayPanel(key: key, reduceMotion: reduceMotion)
                        }
                    }
                }
            }
        }
        // N3：旧日卡片退场（仅非减动效、表已入窗、旧面板存在且有可见行时）：
        // 只动面板分区可见行（alpha 淡出 + 沿滑入方向滑出，transform/opacity，
        // 严禁逐帧改 height）；退场与滑入同向：更早的日子往下翻，旧行向上滑出；
        // 更晚的日子往上翻，旧行向下滑出。退场完成才提交新日，
        // 减动效 / 无可见旧行时直接提交、无动画。
        if reduceMotion == false, tableView.window != nil, hadPanel {
            let exitingCells = tableView.visibleCells.filter { cell in
                guard let path = tableView.indexPath(for: cell) else { return false }
                return isDayPanelSection(path.section, in: currentSections())
            }
            if exitingCells.isEmpty == false {
                let exitY: CGFloat = daySwitchSlideDirection == .later ? 8 : -8
                UIView.animate(withDuration: BearyMotion.micro, animations: {
                    for cell in exitingCells {
                        cell.alpha = 0
                        cell.transform = CGAffineTransform(translationX: 0, y: exitY)
                    }
                }, completion: { _ in commitDaySwitch() })
                return
            }
        }
        commitDaySwitch()
    }

    /// 6A gotoEntry 落点（自己篇）：按 createdAt 日切到当日面板并滚动高亮。
    /// 已在当日面板里时直接滚，不重拉；无 createdAt 时只在已加载分区里找。
    /// tzName：有则按篇时区定日（日记时区口径），缺省回落 Asia/Shanghai（旧调用方）。
    func locateEntry(entryId: String, createdAt: Int?, tzName: String? = nil) {
        guard let ms = createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: ms, tzName: tzName) else {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            tryLocateInLoadedSections(entryId: entryId)
            return
        }
        if dayEntriesKey == dayKey, dayEntries.contains(where: { $0.id == entryId }) {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            scrollToEntryRow(section: 0, row: dayEntries.firstIndex(where: { $0.id == entryId }) ?? 0, entryId: entryId)
            return
        }
        // 引用点按快路径：已加载时间线分区里已有该篇时直接滚，不再切日重拉；
        // 切日才走 selectDay → fetchDayEntries（1 次往返）。日历选区保持原选区不变，
        // 落点行与高亮与旧路径一致；同时清掉旧定位挂起，避免前一次切日请求的回包
        // 把用户拽回旧目标（快速连点两篇引用时）。
        if tryLocateInLoadedSections(entryId: entryId) {
            pendingLocateEntryId = nil
            pendingLocateDayKey = nil
            return
        }
        pendingLocateEntryId = entryId
        pendingLocateDayKey = dayKey
        locateDaySelection = true
        selectDay(key: dayKey)
    }

    /// 6A：当日回包尾部消费定位挂起（只消费一次；找不到时静默停在当日）。
    private func consumePendingLocate() {
        guard let target = pendingLocateEntryId else { return }
        pendingLocateEntryId = nil
        pendingLocateDayKey = nil
        if let row = dayEntries.firstIndex(where: { $0.id == target }) {
            scrollToEntryRow(section: 0, row: row, entryId: target)
            return
        }
        tryLocateInLoadedSections(entryId: target)
    }

    /// 6A：在已加载全部分区里找目标行（时间线分区兜底），找到即滚动高亮并返回 true。
    private func tryLocateInLoadedSections(entryId: String) -> Bool {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            if let row = section.entries.firstIndex(where: { $0.id == entryId }) {
                scrollToEntryRow(section: sectionIndex, row: row, entryId: entryId)
                return true
            }
        }
        return false
    }

    /// 详情打开时记下该篇相对视口的位置（行顶相对可见区顶）；不在已加载分区里时返回 nil。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            tableView.layoutIfNeeded()
            return tableView.rectForRow(at: tableIndexPath(forEntryRow: row, section: sectionIndex)).origin.y - tableView.contentOffset.y
        }
        return nil
    }


    /// 详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或不在已加载分区里时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            tableView.layoutIfNeeded()
            BearyScrollAnchor.restoreDetailReturn(in: tableView, rowTop: tableView.rectForRow(at: tableIndexPath(forEntryRow: row, section: sectionIndex)).origin.y, viewportOffset: viewportOffset)
            return
        }
    }

    /// 6A：滚动到指定行并闪一下（两段 async：先等重载落定，再等滚动落定取 cell）。
    private func scrollToEntryRow(section: Int, row: Int, entryId: String) {
        let sections = currentSections()
        guard section < sections.count, row < sections[section].entries.count else { return }
        let path = tableIndexPath(forEntryRow: row, section: section)
        let animated = UIAccessibility.isReduceMotionEnabled == false
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let fresh = self.currentSections()
            guard section < fresh.count, row < fresh[section].entries.count else { return }
            self.tableView.scrollToRow(at: path, at: .middle, animated: animated)
            DispatchQueue.main.async { [weak self] in
                guard let cell = self?.tableView.cellForRow(at: path) as? BearyTimelineCell else { return }
                cell.flashHighlight()
                // E3：定位落定后，目标行天气标重播 Lottie（同 key 覆盖层只重播、不重建）。
                // 全站统一彩色动图后各行 configure 已逐行播，不再停其他可见行。
                cell.playWeatherLottie()
            }
        }
    }

    /// 当日面板分区安全重载（行数版）：在分区数守卫之外，再核对表当前已渲染
    /// 的当日面板分区行数与调用方传入的更新前快照一致——日历滑动时当日回包与
    /// 删帖批更新／首屏 diff／换日 reloadData 可能交错，另一路更新还没落定时
    /// 表的已渲染行数与旧快照对不上，此时 reloadSections(面板分区）会触发
    /// Invalid number of rows 闪退（build 137 实测）；行数对不上返回 false，
    /// 调用方回落整表重载。返回 true 表示已分区重载。
    /// - Parameter oldRowCount: 更新前当日面板分区已渲染的行数（条目数＋写一笔行）。
    private func reloadDayPanelSectionIfRenderedMatches(oldRowCount: Int, with animation: UITableView.RowAnimation) -> Bool {
        guard tableView.window != nil, selectedDayKey != nil else { return false }
        let sections = currentSections()
        guard !sections.isEmpty, tableView.numberOfSections == sections.count else { return false }
        guard let panelIndex = dayPanelSectionIndex(in: sections) else { return false }
        guard tableView.numberOfRows(inSection: panelIndex) == oldRowCount else { return false }
        tableView.reloadSections(IndexSet(integer: panelIndex), with: animation)
        return true
    }

    /// 当日面板分区安全重载：表已入窗、选中日存在、分区数与当前分区数一致
    /// 时才 reloadSections（面板头 + 面板行走 .fade 入场，时间线行不动、
    /// 不重播）；任一条件不满足返回 false，调用方回落 reloadData。
    private func reloadDayPanelSectionIfStable() -> Bool {
        guard tableView.window != nil, selectedDayKey != nil else { return false }
        let sections = currentSections()
        guard !sections.isEmpty, tableView.numberOfSections == sections.count else { return false }
        guard let panelIndex = dayPanelSectionIndex(in: sections) else { return false }
        // 行数守卫（与 reloadDayPanelSectionIfRenderedMatches 同理）：表当前
        // 已渲染的当日面板分区行数须与模型一致，否则另一路更新还没落定，
        // 分区重载会 Invalid number of rows——回落整表重载。
        guard tableView.numberOfRows(inSection: panelIndex) == expectedRowCount(for: panelIndex, entriesCount: dayEntries.count) else { return false }
        tableView.reloadSections(IndexSet(integer: panelIndex), with: .fade)
        return true
    }

    /// 112 增量当日面板：首屏已覆盖选中日时直接从首屏派生面板，
    /// 不再另发当日请求；未覆盖时回落正向 fetchDayEntries。
    /// 覆盖判定：首屏是 created DESC 前缀——页内一旦出现早于选中日的篇，
    /// 即证明选中日的全部篇都在页内（当日上限 10 篇/天；判定只看页内
    /// 是否出现早于选中日的篇，与页大小无关，未覆盖时回落正向拉取；
    /// 页空、页尾仍在选中日、或时间戳缺失时一律判未覆盖、走正向拉取）。
    /// 渲染不单独重载：调用点在首屏完成分支内，随后 diff/reloadData
    /// 统一覆盖面板分区（section 0），避免与首屏批更新交错。
    /// 跳转守卫与 fetchDayEntries 回包同口径：非空即清挂起；空且守卫
    /// 接管时不写面板（跳转路径自拉正确日），否则写派生面板。
    private func deriveDayPanelFromFirstPageIfCovered(key: String) {
        // 选区一致守卫：首屏在途期间用户已切到别的日时，旧选中日的
        // 面板绝不能写回（新日的正向拉取自有 dayKeyForLoad 归属守卫；
        // 无此守卫时派生会覆盖新日面板、失败回落还会抢走 dayKeyForLoad
        // 导致新日回包被丢弃）。
        guard selectedDayKey == key else { return }
        let covered = firstPageCoversDay(key: key)
        guard covered else {
            fetchDayEntries(key: key, clear: false)
            return
        }
        let derived = timelineEntries.filter { entry in
            guard let created = entry.createdAt else { return false }
            return BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) == key
        }
        if pendingEntryJumpCheck {
            pendingEntryJumpCheck = false
            if derived.isEmpty, checkEntryJumpForSelectedDay() {
                return
            }
        }
        dayEntries = derived
        dayEntriesKey = key
        dayState = .loaded
        // 筛子档派生不写日缓存：派生行已按 vis 过滤，写盘会污染全部档日缓存。
        // 开发者模式假日记同样不写盘（假数据只放内存）。
        if !BearyDevPreviewState.fakeEntriesEnabled {
            cacheDayEntries(key: key, entries: derived)
        }
        prefetchAdjacentDays(for: key)
    }

    /// 首屏是否已覆盖选中日：页内一旦出现早于选中日的篇，即证明选中日
    /// 的全部篇都在页内（判定口径见 deriveDayPanelFromFirstPageIfCovered
    /// 注释）。审计四轮第 8 项抽出共用：切档命中缓存时先判覆盖，再决定
    /// 立即派生面板还是先清面板等首屏回包。
    private func firstPageCoversDay(key: String) -> Bool {
        timelineEntries.contains { entry in
            guard let created = entry.createdAt, let dayKey = BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) else { return false }
            return dayKey < key
        }
    }

    private func fetchDayEntries(key: String, clear: Bool) {
        // 在途守卫：同一天的拉取还在飞，不再发第二份（只靠回包归属丢弃不够）。
        if dayKeyForLoad == key && dayState == .loading { return }
        // 游客本地日记：从未登录过的游客当日面板直接读本地 −1 桶，不发网络
        // 请求——避免 401 失败分支把盘上本地日记清空（与首屏失败分支同款口径）。
        if SessionManager.shared.currentUser == nil, !SessionManager.shared.hasPriorSession {
            let local = BearyEntrySyncStore.loadDay(accountId: BearySampleDiaries.guestAccountId, dayKey: key) ?? []
            dayEntries = local
            dayEntriesKey = key
            dayEntriesCache[key] = local
            dayState = .loaded
            tableView.reloadData()
            updateChrome()
            refreshHeaderHeight()
            return
        }
        dayKeyForLoad = key
        dayState = .loading
        if clear {
            dayEntries = []
            dayEntriesKey = nil
            tableView.reloadData()
        }
        // 账号代际：请求时捕获 uid，回包写缓存/落盘前比对——中途切号到达的
        // 旧账号回包直接丢弃（新账号的 reloadTimeline 会重拉，不靠旧回包对齐）。
        let requestUid = SessionManager.shared.currentUser?.id
        // 按日请求序号：每次发出即 +1，回调先比序号——切回同日的旧回包
        // 即使日期、账号、筛子档全对上，也因序号过期而丢弃，不动面板与缓存。
        dayLoadSeq += 1
        let requestDaySeq = dayLoadSeq
        BearyAPI.shared.fetchTimelineDay(date: key) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard requestDaySeq == strongSelf.dayLoadSeq else { return }
                if strongSelf.dayKeyForLoad != key { return }
                if SessionManager.shared.currentUser?.id != requestUid { return }
                // N2/N3 回包快照：静默刷新比对用旧签名；换日到达标志在此消费
                // （早退分支如 fixSel 跳转也不留残标志，避免后一次回包误错峰）。
                let oldDaySignatures = strongSelf.dayEntries.map { strongSelf.entrySignature($0) }
                let isDaySwitchArrival = clear && strongSelf.daySwitchArrivalKey == key
                if isDaySwitchArrival { strongSelf.daySwitchArrivalKey = nil }
                var dayUnchanged = false
                // 本批 4b 用：B-G7 补丁是否改动了时间线侧行（改动则当日面板
                // 分区重载会丢时间线侧同步，必须回落整表重载；未改动则可分区重载）。
                var timelinePatchChanged = false
                // R15 P1-2：更新前分区身份快照（dayKey 序列）——当日面板由空变
                // 非空时，普通列表里同日分区消失（currentSections :5770 continue），
                // 分区总数减 1、其后分区序号前移，分区身份与数量同时变化；
                // reloadSections(面板分区）只在快照一致时安全，否则回落整表重载。
                let sectionsSnapshotBeforeUpdate = strongSelf.currentSections()
                let sectionsBeforeUpdate = sectionsSnapshotBeforeUpdate.map { $0.dayKey }
                // 行数快照（与分区身份快照同批取）：当日面板更新前面板分区的
                // 已渲染行数（条目数＋写一笔行），供回包分区重载核对表当前
                // 已渲染行数（见 reloadDayPanelSectionIfRenderedMatches）。
                // 面板序号按快照取（置顶区在时面板不在 0 组，.first 是置顶区）。
                let panelIndexBeforeUpdate = strongSelf.dayPanelSectionIndex(in: sectionsSnapshotBeforeUpdate) ?? 0
                let oldPanelRowCount = strongSelf.expectedRowCount(for: panelIndexBeforeUpdate, entriesCount: panelIndexBeforeUpdate < sectionsSnapshotBeforeUpdate.count ? sectionsSnapshotBeforeUpdate[panelIndexBeforeUpdate].entries.count : 0)
                switch result {
                case .success(let list):
                    strongSelf.dayEntries = list.entries ?? []
                    // N2：成功回包写入日缓存（失败不写）；静默刷新比对签名。
                    // 写透：内存与落盘同写（见 cacheDayEntries）。
                    strongSelf.cacheDayEntries(key: key, entries: strongSelf.dayEntries)
                    dayUnchanged = (clear == false && oldDaySignatures == strongSelf.dayEntries.map { strongSelf.entrySignature($0) })
                    // B-G7: patch the timeline copy from the fresh day-panel copy
                    // before reload, so both copies render the same state.
                    let timelineBefore = strongSelf.timelineEntries.map { strongSelf.entrySignature($0) }
                    strongSelf.timelineEntries = strongSelf.patchedEntries(strongSelf.timelineEntries, withFresh: strongSelf.dayEntries)
                    timelinePatchChanged = timelineBefore != strongSelf.timelineEntries.map { strongSelf.entrySignature($0) }
                    strongSelf.dayEntriesKey = key
                    strongSelf.dayState = .loaded
                    strongSelf.updateInlineComposerDay()
                    // 相邻日预取触发点：正向加载成功后才触发（失败不触发）；
                    // 预取只写日缓存，不动面板与时间线行（见 prefetchAdjacentDays）。
                    strongSelf.prefetchAdjacentDays(for: key)
                    // 第 4 项：删除后挂起的守卫在当日面板已空时也跑一次
                    // （以日历计数为准；守卫现不跳转，恒返回 false、走正常重载）。
                    if strongSelf.pendingFixSelCheck && strongSelf.dayEntries.isEmpty {
                        if strongSelf.checkFixSelForSelectedDay() {
                            strongSelf.pendingEntryJumpCheck = false
                            return
                        }
                    }
                    // 第 2 项 A：初次进入 / 下拉刷新守卫在当日回包处消费。
                    // 当日已空才跑（非空即清挂起、不跳转）；缓存未到时
                    // checkEntryJumpForSelectedDay 会重新挂起并补拉该月，
                    // 到达后由月份回包分支重试，本处先按空面板正常重载。
                    if strongSelf.pendingEntryJumpCheck {
                        strongSelf.pendingEntryJumpCheck = false
                        if strongSelf.dayEntries.isEmpty {
                            if strongSelf.checkEntryJumpForSelectedDay() {
                                return
                            }
                        }
                    }
                case .failure(let error):
                    // 本地免登：从未登录过时当日拉取 401 只是无会话——不显“加载失败”，
                    // 按空日正常渲染（写一笔行仍在）；会话过期时保留 .failed。
                    if !SessionManager.shared.isLoggedIn && !SessionManager.shared.hasPriorSession {
                        strongSelf.dayEntries = []
                        strongSelf.dayState = .loaded
                    } else {
                        strongSelf.dayState = .failed
                    }
                    strongSelf.updateInlineComposerDay()
                }
                // M2：同日刷新（clear:false）只重载当日面板分区，不整表 reloadData。
                // 本批 4b：换日（clear:true）回包也不再一律整表——分区数稳定且
                // B-G7 未改动时间线侧行时，面板分区走 .automatic 入场（与 M2 同口径，
                // 时间线已有行不重播）；任一条件不满足才回落整表重载；表未入窗时仍整表。
                // N2：后台静默刷新数据一字未变且时间线侧未动时，不碰表——
                // 可见行瞬态（展开/高亮/滚动位置）全保留，无闪烁。
                if dayUnchanged && !timelinePatchChanged {
                    // 不重载，只走下方 updateChrome / consumePendingLocate。
                } else if isDaySwitchArrival && UIAccessibility.isReduceMotionEnabled == false
                            && strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && !timelinePatchChanged
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    // N3：换日回包到达——分区走 .none（不动效），入场错峰
                    // 全权交给 willDisplay（与首屏 insertRows .none 同口径，
                    // 避免 .automatic 淡入与错峰叠播）；分区数守卫仍在，
                    // 守卫失败回落整表重载并清错峰队列（防旧队列日后重播）。
                    strongSelf.daySwitchStagger = Dictionary(uniqueKeysWithValues: strongSelf.dayEntries.indices.map { (strongSelf.tableIndexPath(forEntryRow: $0, section: 0), $0) })
                    strongSelf.daySwitchGeneration = strongSelf.staggerGeneration
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .none) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else if clear == false && strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    // R15 P1-2：此前本分支是唯一无守卫的 reloadSections——当日面板
                    // 空变非空时分区总数减 1、序号前移，直接 reloadSections(面板分区）即
                    // Invalid update。现与相邻分支同口径：分区数与分区身份
                    // （dayKey 序列）双双一致才分区重载，否则回落整表。
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .automatic) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else if strongSelf.tableView.window != nil && strongSelf.selectedDayKey != nil
                            && !timelinePatchChanged
                            && strongSelf.tableView.numberOfSections == strongSelf.currentSections().count
                            && strongSelf.currentSections().map({ $0.dayKey }) == sectionsBeforeUpdate {
                    if !strongSelf.reloadDayPanelSectionIfRenderedMatches(oldRowCount: oldPanelRowCount, with: .automatic) {
                        strongSelf.daySwitchStagger.removeAll()
                        strongSelf.tableView.reloadData()
                    }
                } else {
                    strongSelf.daySwitchStagger.removeAll()
                    strongSelf.tableView.reloadData()
                }
                strongSelf.updateChrome()
                // 6A：当日回包尾部消费定位挂起（成功与失败都走：失败时 dayEntries
                // 不变，若目标仍在已加载行里照常滚到，找不到则静默清掉）。
                strongSelf.consumePendingLocate()
            }
        }
    }

    /// 相邻日预取：选中日 ±1 天（独立通道，不抢正向单槽）。
    /// 隔离方式：不碰 dayKeyForLoad / dayState / dayEntries / dayEntriesKey，
    /// 只读写 dayPrefetchInFlight 与 dayEntriesCache；回包只写缓存，不 reload、
    /// 不 updateChrome、不弹 toast、不影响当前日显示。
    /// 让路规则：触发时正向加载在途（dayState == .loading）则整体跳过，
    /// 等下次正向成功再触发；单日回包时若正向后来居上（同日正向在途），
    /// 本次预取不写缓存，正向成功回包自会写。
    /// 去重规则：已缓存的日、已在途的日一律跳过；失败静默（不记失败态、
    /// 不写缓存），下次切日走正常正向路径。
    /// 缓存语义与 #116 日缓存一致：先显示、切日静默刷新再对齐。
    private func adjacentDayKeys(for key: String) -> [String] {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let base = BearyBeijingDay.date(year: year, month: month, day: day) else { return [] }
        var keys: [String] = []
        for delta in [-1, 1] {
            guard let shifted = BearyBeijingDay.calendar.date(byAdding: .day, value: delta, to: base) else { continue }
            let comps = BearyBeijingDay.calendar.dateComponents([.year, .month, .day], from: shifted)
            guard let yy = comps.year, let mm = comps.month, let dd = comps.day else { continue }
            keys.append(BearyBeijingDay.dayKey(year: yy, month: mm, day: dd))
        }
        return keys
    }

    private func prefetchAdjacentDays(for key: String) {
        guard tableView.window != nil else { return }
        guard dayState != .loading else { return }
        // 账号代际：与正向加载同款，请求时捕获 uid，回包写缓存前比对。
        let requestUid = SessionManager.shared.currentUser?.id
        for next in adjacentDayKeys(for: key) {
            guard dayEntriesCache[next] == nil, !dayPrefetchInFlight.contains(next) else { continue }
            if dayKeyForLoad == next && dayState == .loading { continue }
            dayPrefetchInFlight.insert(next)
            // 缓存版本快照：发出时记下该日版本，回调写缓存前比对——期间
            // 主动加载已写过该日时版本已变，旧预取直接拒写，不覆盖新缓存。
            let requestCacheVersion = dayCacheVersions[next] ?? 0
            BearyAPI.shared.fetchTimelineDay(date: next) { [weak self] result in
                DispatchQueue.main.async {
                    guard let strongSelf = self else { return }
                    strongSelf.dayPrefetchInFlight.remove(next)
                    if SessionManager.shared.currentUser?.id != requestUid { return }
                    switch result {
                    case .success(let list):
                        if strongSelf.dayKeyForLoad == next && strongSelf.dayState == .loading { return }
                        guard (strongSelf.dayCacheVersions[next] ?? 0) == requestCacheVersion else { return }
                        strongSelf.cacheDayEntries(key: next, entries: list.entries ?? [])
                    case .failure:
                        break
                    }
                }
            }
        }
    }

    /// 选中日是否落在日历当前显示的视图之外：月视图比显示月，周视图比
    /// 锚点所在周（首日至末日，首日跟 region 走）。日历状态未就绪时按在视图内算（短式不变）。
    private func isSelectedDayOutsideCalendarView(year: Int, month: Int, day: Int) -> Bool {
        switch calendarMode {
        case .month:
            guard let displayed = calendarDisplayedMonth else { return false }
            return displayed.year != year || displayed.month != month
        case .week:
            guard let anchor = calendarAnchor,
                  let weekStart = BearyBeijingDay.weekStartOf(year: anchor.year, month: anchor.month, day: anchor.day),
                  let weekStartNumber = BearyBeijingDay.dayNumber(year: weekStart.year, month: weekStart.month, day: weekStart.day),
                  let dayNumber = BearyBeijingDay.dayNumber(year: year, month: month, day: day) else { return false }
            return dayNumber < weekStartNumber || dayNumber > weekStartNumber + 6
        }
    }

    /// TL-7 当日面板表头（第 7 项两段式 + 第 15 项网页口径）：
    /// 日期一段（15pt 加粗墨色，如“10 月 25 日”，星期不在此段）；
    /// 星期·篇数·状态一段（12pt 灰色，如“周日 · 1 篇 · 都私密”，篇数带空格）。
    /// R15-L1：失败时日期段保留、后缀只写“ · 加载失败”，重试钮由组头在日期
    /// 旁另出（见 viewForHeaderInSection）；旧口径整段替换日期（B-G8 注释
    /// “日期段不保留”）已废止——失败文案本身不再兼重试入口。
    /// head/suffix 分段供表头富文本使用（日期加粗 15 + 后段灰色 12）；
    /// failed 供组头决定是否出日期旁重试钮。
    /// 日期去重：日期只在此处出现，不在表头重复。日历标题是“日历翻到了哪月／哪周”，此处是“下面正在看
    /// 哪天”——翻到无记录的月／周时选区保留原日（见 tryStepFollowSelection），
    /// 两处所指可能不同月；此时 head 带年份写全（“2026 年 11 月 18 日”），
    /// 让正在看的那天自带年月，与日历标题一眼分清；在当前日历视图内时仍
    /// 写短式（“11 月 18 日”），不加噪音。
    private func dayPanelTitleParts(key: String) -> (head: String, suffix: String, failed: Bool) {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return (key, "", false) }
        var weekdayText = ""
        if let date = BearyBeijingDay.date(year: year, month: month, day: day) {
            let weekday = BearyBeijingDay.calendar.component(.weekday, from: date)
            let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
            if weekday >= 1 && weekday <= names.count {
                weekdayText = names[weekday - 1]
            }
        }
        let head = isSelectedDayOutsideCalendarView(year: year, month: month, day: day)
            ? "\(year) 年 \(month) 月 \(day) 日"
            : "\(month) 月 \(day) 日"
        if dayState == .failed {
            return (head, " · 加载失败", true)
        }
        if dayState != .loaded {
            return (head, "", false)
        }
        var suffix = ""
        if weekdayText.isEmpty {
            suffix = " · \(dayEntries.count) 篇"
        } else {
            suffix = " · \(weekdayText) · \(dayEntries.count) 篇"
        }
        if !dayEntries.isEmpty {
            // 审计-时间线：后缀改用公开态——私密篇不再算公开（旧口径标“都已公开”）。
            let allPublic = dayEntries.allSatisfy { $0.isPublic == true }
            let allPrivate = dayEntries.allSatisfy { $0.isPublic != true }
            if allPublic {
                suffix += " · 都已公开"
            } else if allPrivate {
                suffix += " · 都私密"
            }
        }
        // 第三批体验检查第 1 项：该日有已发布但未落盘的待补拉篇——篇数是
        // 落盘前的旧数，不按“空日/已齐”显示，缀“同步中”表明还有篇在路上。
        if BearyEntrySync.shared.hasPendingRefetch(dayKey: key) {
            suffix += " · 同步中"
        }
        return (head, suffix, false)
    }

    private func dayPanelTitle(key: String) -> String {
        let parts = dayPanelTitleParts(key: key)
        return parts.head + parts.suffix
    }

    // MARK: - 列表分区与空态/脚部

    /// R15 P2-8：分区快照读取点——有缓存直接返回同一份 [DaySection]，
    /// 无缓存（输入刚变、快照已被 didSet 清掉）时重建一次并缓存。
    /// 数据、选中日期或当日状态改变时快照即失效，下一次读取即新快照；
    /// 同一窗口内的所有读取点（数据源、组头、高度、滑动操作、willDisplay、
    /// diff 新旧快照等）读的是同一份结果。
    private func currentSections() -> [DaySection] {
        if let cached = cachedSections { return cached }
        let built = buildSections()
        cachedSections = built
        return built
    }

    /// 置顶区数据源（与 #3099 的 allPinEntries 同款三处、新鲜优先）：
    /// 当日面板 → 时间线 → 日缓存，取第一个 isPinned。日缓存兜底让已看过
    /// 的旧置顶篇在打开时即出现，不必等分页翻到它那天。三处都没有时不建
    /// 置顶区（等分页加载到它那天再出现）。注意：归档（#3103）合入后，
    /// 此处须再跳过已归档篇（Entry 尚无 archived 字段，本基底写不了该判断）。
    private func pinnedEntryForTimelineSection() -> Entry? {
        if let entry = dayEntries.first(where: { $0.isPinned }) { return entry }
        if let entry = timelineEntries.first(where: { $0.isPinned }) { return entry }
        for entries in dayEntriesCache.values {
            if let entry = entries.first(where: { $0.isPinned }) { return entry }
        }
        return nil
    }

    private func buildSections() -> [DaySection] {
        var sections: [DaySection] = []
        // 置顶区（2026-12-07 Li 定）：置顶篇排在时间线最前面，日历卡下方、
        // 日期分区上方；沿现有分区结构走，不另起布局。无置顶篇时不建分区、
        // 不占位置；只有一篇也不加标题（前端第一原则，布局自己解释）。
        let pinned = pinnedEntryForTimelineSection()
        if let pinned = pinned {
            sections.append(DaySection(dayKey: Self.pinnedSectionDayKey, title: "", entries: [pinned]))
        }
        // TL-7：当日面板是第一个分区，时间线分区紧随其后，不替换时间线。
        // 归档只藏时间线：已归档的篇不进当日面板与时间线分区；搜索／日历／
        // 热力／那年今日各走自己的数据源，不在此过滤。
        if let key = selectedDayKey {
            sections.append(DaySection(dayKey: key, title: dayPanelTitle(key: key), entries: dayEntries.filter { !$0.isArchived }))
        }
        var indexByKey: [String: Int] = [:]
        for entry in timelineEntries {
            guard !entry.isArchived else { continue }
            guard let createdMs = entry.createdAt else { continue }
            // 日记时区（2026-11-21 v20 §二）：每篇按其自身时区定日组（cachedDayKey 内按 entry 时区换算）。
            guard let key = cachedDayKey(for: entry, createdMs: createdMs) else { continue }
            // 84 包：当日面板已展示该天条目时，时间线不再重复建组；dayEntries 为空时保留时间线组，避免取数失败藏条目。非今天的选中日同样适用。
            if key == selectedDayKey, !dayEntries.isEmpty { continue }
            if let existing = indexByKey[key] {
                sections[existing].entries.append(entry)
            } else {
                indexByKey[key] = sections.count
                sections.append(DaySection(dayKey: key, title: cachedDayTitle(for: key, ms: createdMs, tzName: entry.tzName), entries: [entry]))
            }
        }
        // 置顶篇只在置顶区出现：从当日面板／日期分区里摘掉；摘空的日期组
        // 整个去掉（当日面板恒留位，写一笔行住在里面）。后置摘除不改上方
        // 追加行与循环内 guard 的原文，与归档（#3103）的同函数改动零重叠。
        if let pinnedId = pinned?.id, !pinnedId.isEmpty {
            for index in sections.indices where sections[index].dayKey != Self.pinnedSectionDayKey {
                sections[index].entries.removeAll { $0.id == pinnedId }
            }
            sections.removeAll { $0.entries.isEmpty && $0.dayKey != Self.pinnedSectionDayKey && $0.dayKey != selectedDayKey }
        }
        return sections
    }

    /// 审计 r18 第 37 项：按 entry id 取 dayKey——命中缓存即不跑日历换算；
    /// 未命中时现算并记入缓存；无 id 的条目不缓存、每次现算。
    /// 日记时区：按 entry 自身时区换算（entry 时区固定，按 id 缓存安全）。
    private func cachedDayKey(for entry: Entry, createdMs: Int) -> String? {
        if let entryId = entry.id, let cached = dayKeyCacheByEntryId[entryId] { return cached }
        guard let key = BearyBeijingDay.dayKey(ofMs: createdMs, tzName: entry.tzName) else { return nil }
        if let entryId = entry.id { dayKeyCacheByEntryId[entryId] = key }
        return key
    }

    /// 审计 r18 第 37 项：按 dayKey 取组标题——同 key 的标题只算一次。
    private func cachedDayTitle(for key: String, ms: Int, tzName: String? = nil) -> String {
        if let cached = dayTitleCacheByKey[key] { return cached }
        let title = dayTitleForMs(ms, tzName: tzName)
        dayTitleCacheByKey[key] = title
        return title
    }

    /// 追加 6①：日组标题统一格式——此前今天/昨天带“今天 · / 昨天 · ”前缀、
    /// 更早的日期没有前缀，同页内格式不统一；统一为一律“X月X日”
    /// （当日面板表头是另一组件，口径不动）。
    /// 2026-11-21 日期完全本地化：走共享 helper（中文 M月d日，与卡片同口径）。
    private func dayTitleForMs(_ ms: Int, tzName: String? = nil) -> String {
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000.0)
        return BearyLocalizedDate.monthDayString(from: date, timeZone: BearyBeijingDay.timeZone(tzName: tzName))
    }

    /// 展示审计 G1-12／G1-13／G1-14：副标题可选（nil 即隐藏，见 BearyStateView.configure）。
    private func emptyView(title: String, subtitle: String?, actionTitle: String?, action: (() -> Void)?, iconName: String = "icon_tray", kind: BearyStateKind = .empty) -> UIView {
        // 空／失败／登录态统一走 BearyStateView（54 圆图标＋15 粗标题＋12.5 副文案＋常规描边动作钮）；
        // 背景视图居中承载（此前 bespoke 栈顶距 40，统一后居中；动作闭包直通 onAction，不再经 emptyActionHandler 中转）。
        let container = UIView()
        container.backgroundColor = BearyColors.bg
        let stateView = BearyStateView()
        stateView.translatesAutoresizingMaskIntoConstraints = false
        stateView.configure(kind: kind, title: title, subtitle: subtitle, iconName: iconName, actionTitle: actionTitle, onAction: action)
        container.addSubview(stateView)
        NSLayoutConstraint.activate([
            stateView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stateView.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stateView.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            stateView.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -20),
        ])
        return container
    }

    /// 空态/背景视图上次种类（本批 4b：种类切换时新背景视图 0.26s 淡入，
    /// 同种类重复调用不重播；减动效时直显）。
    private var lastChromeBackgroundKind: String?

    private func updateChrome() {
        // TL-7：当日面板的加载/失败/空态只反映在面板表头里，不再用整表背景空态
        // 覆盖时间线；背景空态只在时间线与当日面板双双无行时出现。
        let sections = currentSections()
        let hasRows = sections.contains { !$0.entries.isEmpty }
        // 本地免登：从未登录过时 401 不是登录墙——不显登录空态；会话过期
        //（保管库仍有账号）时保留登录空态。
        let isLoginEmpty = (timelineState == .failed && timelineUnauthorized && timelineEntries.isEmpty && SessionManager.shared.hasPriorSession)
        var newBackgroundKind = "none"
        if (timelineState == .loading || identityPendingFirstLoad) && timelineEntries.isEmpty && !hasRows {
            // 双图标互斥（另一向）：自定义下拉刷新进行中由 pullView 图标独占
            // 指示，此时即使另有重载把表行清掉、首屏加载分支成立，背景加载
            // spinner 也不得再挂——否则刷新中同时出现下拉图标与背景 spinner
            // （空表下拉刷新必复现：下拉进入后 loadTimelineFirstPage 置
            // .loading 即走本分支）。这是挂载级禁用（backgroundView 置 nil），
            // 不是把背景 spinner 移出可视区。
            if isCustomPullRefreshing {
                tableView.backgroundView = nil
                newBackgroundKind = "none"
            } else {
                // 加载三件套·骨架屏：首屏加载出 3 张骨架卡（减动效静态、不扫光）。
                tableView.backgroundView = timelineSkeletonView
                didShowTimelineSkeleton = true
                newBackgroundKind = "loading-skeleton"
            }
        } else if timelineState == .failed && timelineEntries.isEmpty && !hasRows {
            if isLoginEmpty {
                tableView.backgroundView = emptyView(title: BearyRepeatedCopy.loginRequired, subtitle: NSLocalizedString("timeline.empty.login_subtitle", comment: ""), actionTitle: NSLocalizedString("common.login_action", comment: ""), action: { [weak self] in
                    self?.onRequireLogin?()
                }, iconName: "icon_calendar", kind: .login)
                newBackgroundKind = "login"
            } else if !SessionManager.shared.isLoggedIn && !SessionManager.shared.hasPriorSession {
                // 本地免登：从未登录过时首屏 401 只是无会话——不显“加载失败”，
                // 走正常空态（写一篇），与 .loaded 空态同款。
                tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.empty.title", comment: ""), subtitle: nil, actionTitle: NSLocalizedString("timeline.empty.action", comment: ""), action: { [weak self] in
                    self?.onCompose?()
                }, iconName: "icon_diary")
                newBackgroundKind = "empty"
            } else {
                // W10：加载失败空态副标题为「检查网络连接后重试」（G1-12：标题已说“加载失败”，副标题不再逐字重复）。
                tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.load_failed_title", comment: ""), subtitle: NSLocalizedString("timeline.load_failed_retry", comment: ""), actionTitle: NSLocalizedString("common.retry", comment: ""), action: { [weak self] in
                    self?.reloadTimeline()
                }, iconName: "icon_wifi_off", kind: .error)
                newBackgroundKind = "failed"
            }
        } else if timelineState == .loaded && !hasRows {
            // B-G9: web renderTimeline empty state uses beary-diary, not tray.
            // Q5：时间线空态加“写一篇”按钮（走 onCompose 回调，容器接线打开编辑器；
            // 回收站空态不在本文件，不动）。
            // 展示审计 G1-14：删副标题，标题「把日子留在这里」＋「写一篇」按钮已够。
            tableView.backgroundView = emptyView(title: NSLocalizedString("timeline.empty.title", comment: ""), subtitle: nil, actionTitle: NSLocalizedString("timeline.empty.action", comment: ""), action: { [weak self] in
                self?.onCompose?()
            }, iconName: "icon_diary")
            newBackgroundKind = "empty"
        } else {
            // 加载三件套·骨架淡出：首屏骨架出过屏时，背景视图 0.26s 淡出再摘；
            // 减动效或非骨架背景时直接摘（骨架淡出与内容 60ms/8px 入场同步）。
            if didShowTimelineSkeleton, let oldBackground = tableView.backgroundView, BearyMotion.animated(true) {
                didShowTimelineSkeleton = false
                UIView.animate(withDuration: BearyMotion.normal, animations: {
                    oldBackground.alpha = 0
                }, completion: { [weak self] _ in
                    guard let self = self, self.tableView.backgroundView === oldBackground else { return }
                    self.tableView.backgroundView = nil
                    oldBackground.alpha = 1
                })
            } else if let bg = tableView.backgroundView, bg === timelineSkeletonView, bg.alpha < 1 {
                // 骨架正在淡出中（0.26s 内 updateChrome 重入）：不动，等淡出完成自摘。
            } else {
                didShowTimelineSkeleton = false
                tableView.backgroundView = nil
            }
        }
        // 本批 4b：空态切换补入场动效——种类变化且新背景非空时淡入
        // （6-7 收敛到 0.26s alpha 过渡；只动 backgroundView 的 alpha，
        // 已有表行不重播、不重载）。
        if let backgroundView = tableView.backgroundView,
           newBackgroundKind != "none",
           newBackgroundKind != lastChromeBackgroundKind,
           UIAccessibility.isReduceMotionEnabled == false {
            backgroundView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                backgroundView.alpha = 1
            }, completion: nil)
        }
        lastChromeBackgroundKind = newBackgroundKind
        // 第 14 项 B：分页向同组追加行时，旧末行不会重走 cellForRowAt，
        // 其 bottom -8 会在新行（top 0）上方留 8px 断口；此处按当前分区
        // 重刷可见行的线边距，旧末行改回中间行 0/0，组内恢复通长。
        // updateChrome 在首屏/分页/当日回包后均被调用，且只碰可见行、无重载。
        for visibleCell in tableView.visibleCells {
            guard let timelineCell = visibleCell as? BearyTimelineCell else { continue }
            guard let indexPath = tableView.indexPath(for: timelineCell) else { continue }
            guard indexPath.section < sections.count,
                  let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
                  entryRow < sections[indexPath.section].entries.count else { continue }
            timelineCell.setTimelineLineEdges(
                isFirstInDay: entryRow == 0,
                isLastInDay: entryRow == sections[indexPath.section].entries.count - 1
            )
        }
        // 追加项二：数据重载后重算悬浮头（滚动事件未必触发时仍跟随）。
        updateStickyHeader()
        updateFooter()
    }

    /// G15 分页失败 toast：委托统一 BearyToast。时间线是 Chrome 主 tab，
    /// FAB 常驻（下滑藏栏已拆除；搜索藏栏只针对搜索页），落点由组件按
    /// Chrome 实际 chrome 态算；展示时长由旧 1.6s 统一为 2.0s，
    /// 调用签名与文案、触发时机不变。
    private func showTimelineToast(message: String) {
        BearyToast.show(in: view, message: message)
    }

    /// 已有内容刷新失败条显隐（RefreshFailedBanner，四页共用）：只换表顶约束，不碰
    /// contentOffset、不清列表，滚动位置不动；显隐变化后吸顶日期头重算（条在屏时让位）。
    private func setRefreshFailedBannerVisible(_ visible: Bool) {
        refreshFailedBanner.setVisible(visible, animated: false)
        tableViewTopToViewTopConstraint?.isActive = !visible
        tableViewTopToBannerConstraint?.isActive = visible
        updateStickyHeader()
    }

    private func updateFooter() {
        // 脚部只属于时间线翻页；当日面板的加载/失败态在面板表头里。
        // 加载三件套·底部脚部：加载中 3 个跳动圆点、末页“没有更多了”、
        // 分页失败重试；手动“加载更多”按钮已由离底部一屏自动预加载取代。
        let state: BearyLoadMoreFooterView.State = {
            if timelineLoadingMore { return .loading }
            if timelinePageFailed && timelineHasMore { return .failed }
            if !timelineHasMore && !timelineEntries.isEmpty { return .end }
            return .hidden
        }()
        timelineLoadMoreFooterView.setState(state)
        // 审计 r16 第 17 项：脚部“重试”是手动点按，退避窗口内被拦时给 toast
        // 提示（原 didTapFooter 的 manual: true 口径，主线脚部已改走
        // BearyLoadMoreFooterView 的 onRetry，语义随之搬过来）。
        timelineLoadMoreFooterView.onRetry = { [weak self] in self?.loadTimelineNextPage(manual: true) }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        let signature = "\(state)-\(Int(width))"
        if signature == lastTimelineFooterSignature, tableView.tableFooterView != nil { return }
        lastTimelineFooterSignature = signature
        guard state != .hidden else {
            tableView.tableFooterView = nil
            return
        }
        timelineLoadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        tableView.tableFooterView = timelineLoadMoreFooterView
    }


    /// iCity：操作行双向切换钮——显式目标态，无确认框；
    /// publishBusyIds 复用防重入；成功先就地同步缓存（timeline/day/
    /// 日缓存/落盘 + 引用缓存清理），再整页重拉以服务端为准。
    /// 目标态按公开态算（2026-10-29 第 18 项根因修法，与详情页对齐）。
    /// 即时反馈（2026-10-29 定版）：点按瞬间先按目标态就地同步并只刷可见行
    /// （图标立即变，不整页重拉、不重播动效），回包成功再整页对齐；
    /// 失败回滚原态 + 拒绝动效。
    private func handlePublishEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 审计 P2-23：可见性切换是作者动作——非作者不执行（时间线本只列本人日记，此为纵深门控）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        if publishBusyIds.contains(entryId) { return }
        // 审计 2026-11-02 第十节：三档选择器（私密/仅好友/公开），选同档即无变化；
        // 引用规则简化（2026-10-31）：切公开先过引用门禁、改私密先查引用数提醒、
        // 改仅好友为收紧方向直接放行；门禁/提醒期间占 busy 位，放弃时清位、
        // 原态未动（乐观落地只在 perform 里做）。
        BearyVisibility.presentPicker(from: self, entry: entry) { [weak self] targetVisibility in
            guard let strongSelf = self else { return }
            if BearyVisibility.isNoChange(target: targetVisibility, for: entry) { return }
            strongSelf.publishBusyIds.insert(entryId)
            if BearyVisibility.isPublicValue(targetVisibility) {
                BearyQuoteGate.gatePublicToggle(from: strongSelf, entry: entry) { [weak self] result in
                    guard let strongSelf = self else { return }
                    switch result {
                    case .proceed:
                        strongSelf.performPublishEntry(entry, targetVisibility: targetVisibility)
                    case .publishTogether(let sourceId):
                        BearyAPI.shared.setVisibility(id: sourceId, visibility: "public") { setResult in
                            DispatchQueue.main.async {
                                switch setResult {
                                case .success:
                                    strongSelf.performPublishEntry(entry, targetVisibility: targetVisibility, publishTogetherSourceId: sourceId)
                                case .failure:
                                    strongSelf.publishBusyIds.remove(entryId)
                                    strongSelf.showTimelineToast(message: BearyRepeatedCopy.originalPublishFailedRetry)
                                }
                            }
                        }
                    case .aborted:
                        strongSelf.publishBusyIds.remove(entryId)
                    }
                }
            } else if targetVisibility == "private" {
                // 本地优先：引用计数接口已删，改私密不再弹被引用提醒，直接执行。
                strongSelf.performPublishEntry(entry, targetVisibility: targetVisibility)
            } else {
                strongSelf.performPublishEntry(entry, targetVisibility: targetVisibility)
            }
        }
    }

    private func performPublishEntry(_ entry: Entry, targetVisibility: String, publishTogetherSourceId: String? = nil) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        let originalPublic = entry.isPublic ?? false
        let originalPublishedAt = entry.publishedAt
        let originalVisibility = entry.visibility
        // 先行：目标态立即落地（模型 + 可见行，不整页重拉）。
        applyVisibilityLocally(entryId: entryId, isPublic: BearyVisibility.isPublicValue(targetVisibility), publishedAt: nil, visibility: targetVisibility)
        BearySoundPlayer.play(.visibilityClick)
        // 审计动效组：可见性翻转统一为“图标＋pill 文案”。（2026-11-19 震动精简：轻震去掉）
        reloadVisibleTimelineRow(entryId: entryId)
        BearyAPI.shared.setVisibility(id: entryId, visibility: targetVisibility) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.publishBusyIds.remove(entryId)
                switch result {
                case .success(let resp):
                    let isPublic = resp.visibility.map { BearyVisibility.isPublicValue($0) }
                        ?? resp.published.map { $0 == 1 }
                        ?? BearyVisibility.isPublicValue(targetVisibility)
                    // 秒开-网络层：转非公开成功即逐出本篇图片的本机缓存；失败
                    // 回滚分支不逐出（原态未变）。
                    if !isPublic {
                        BearyImageLoader.shared.evictEntryImages(keys: entry.images ?? [])
                    }
                    strongSelf.applyVisibilityLocally(entryId: entryId, isPublic: isPublic, publishedAt: resp.publishedAt, visibility: resp.visibility ?? targetVisibility)
                    strongSelf.refreshAfterDetailChange()
                case .failure(let err):
                    strongSelf.applyVisibilityLocally(entryId: entryId, isPublic: originalPublic, publishedAt: originalPublishedAt, visibility: originalVisibility)
                    strongSelf.reloadVisibleTimelineRow(entryId: entryId)
                    // r29-2：一并公开第二步失败时源篇已公开，尝试恢复回私密；
                    // toast 按恢复结果区分，不用泛化“切换失败”。
                    if let sourceId = publishTogetherSourceId {
                        BearyAPI.shared.setVisibility(id: sourceId, visibility: "private") { [weak self] restoreResult in
                            DispatchQueue.main.async {
                                guard let strongSelf = self else { return }
                                switch restoreResult {
                                case .success:
                                    strongSelf.showTimelineToast(message: "公开失败，原日记已恢复私密")
                                case .failure:
                                    strongSelf.showTimelineToast(message: BearyRepeatedCopy.publishFailedRestoreFailed)
                                }
                            }
                        }
                    } else {
                        let message: String
                        if case .server(let code, _) = err, code == "rate_limited" { message = BearyRepeatedCopy.tooFrequentRetryLater }
                        else if case .http(let status, _) = err, status == 429 { message = BearyRepeatedCopy.tooFrequentRetryLater }
                        else { message = "切换失败，请重试" }
                        strongSelf.showTimelineToast(message: message)
                    }
                    strongSelf.shakeVisibleTimelinePublishButton(entryId: entryId)
                }
            }
        }
    }

    /// 归档（2026-12-07）：时间线卡片 ••• 菜单「归档」，只藏时间线、不删除。
    /// 乐观更新仿 performPublishEntry：先就地改 archived 字段、行即从时间线
    /// 消失（buildSections 滤掉已归档篇），成功后以服务端回包为准再对一次；
    /// 失败回滚原态 + toast。统计计数不变（归档不改公私、不改总量）。
    private func handleArchiveEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 审计 P2-23 同款纵深门控：归档是作者动作——非作者不执行（时间线本只列
        // 本人日记，此为纵深门控，与 handlePublishEntry 同口径）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        if archiveBusyIds.contains(entryId) { return }
        archiveBusyIds.insert(entryId)
        let originalArchived = entry.archived
        let originalArchivedAt = entry.archivedAt
        // 先行：目标态立即落地（模型 + 整表重刷，行即消失）。
        applyArchiveLocally(entryId: entryId, archived: 1, archivedAt: Date.nowMs)
        cachedSections = nil
        tableView.reloadData()
        BearyAPI.shared.archiveEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.archiveBusyIds.remove(entryId)
                switch result {
                case .success(let resp):
                    strongSelf.applyArchiveLocally(entryId: entryId, archived: resp.archived == true ? 1 : 0, archivedAt: resp.archivedAt)
                    strongSelf.cachedSections = nil
                    strongSelf.tableView.reloadData()
                case .failure(let err):
                    strongSelf.applyArchiveLocally(entryId: entryId, archived: originalArchived, archivedAt: originalArchivedAt)
                    strongSelf.cachedSections = nil
                    strongSelf.tableView.reloadData()
                    strongSelf.showTimelineToast(message: Self.archiveErrorMessage(for: err))
                }
            }
        }
    }

    /// 归档失败 toast 文案（仿 BearyDiaryPin.errorMessage 口径）：未登录走
    /// 登录提示，其余走通用失败文案，不编造服务端码。
    private static func archiveErrorMessage(for error: APIError) -> String {
        if case .unauthorized = error {
            return BearyRepeatedCopy.loginRequired
        }
        return NSLocalizedString("diary.archive.failed", comment: "")
    }

    /// 归档本地同步（applyVisibilityLocally 同款三副本口径，改的是归档字段
    /// 不是可见性）：timeline/day 列表与日缓存里的副本就地改 archived／
    /// archivedAt；改动的日缓存同步写落盘，冷启动快照不复活旧态。
    private func applyArchiveLocally(entryId: String, archived: Int?, archivedAt: Int?) {
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].archived = archived
            timelineEntries[index].archivedAt = archivedAt
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].archived = archived
            dayEntries[index].archivedAt = archivedAt
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].archived = archived
                list[index].archivedAt = archivedAt
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
                cacheDayEntries(key: key, entries: list)
            }
        }
    }

    /// 2026-11-11 改版：卡片右上角 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原文案/
    /// 顺序/语义全保留）——编辑内容／修改权限／删除。编辑永久可改，不再按
    /// 15 分钟门控（冲突清单第 4 条）。
    /// 修改权限走原地球钮同一 handlePublishEntry 路径（含乐观落地、失败回滚、拒绝动效）；
    /// 删除走原删除回调同一路（容器确认流程不变）；iPad popover 锚点随迁移删去。
    private func presentTimelineMoreMenu(entry: Entry) {
        var actions: [BearyConfirmSheet.Action] = []
        // 置顶行（2026-12-07 头全撤：置顶入口由个人页卡片菜单搬来此处；
        // 时间线行均为本人行；菜单行一律纯文字，图钉只出现在卡片置顶标识上）：
        // 未置顶显“置顶”，已置顶显“取消置顶”。
        actions.append(BearyConfirmSheet.Action(title: entry.isPinned ? "取消置顶" : "置顶", style: .default) { [weak self] in
            self?.handlePinToggle(entry: entry)
        })
        actions.append(BearyConfirmSheet.Action(title: "编辑内容", style: .default) { [weak self] in
            self?.onEditEntry?(entry)
        })
        actions.append(BearyConfirmSheet.Action(title: "修改权限", style: .default) { [weak self] in
            self?.handlePublishEntry(entry)
        })
        actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.archive", comment: ""), style: .default) { [weak self] in
            self?.handleArchiveEntry(entry)
        })
        actions.append(BearyConfirmSheet.Action(title: "删除", style: .destructive) { [weak self] in
            self?.onDeleteEntry?(entry)
        })
        // 审计-时间线：present 前统一守卫，已有弹窗时不叠页（筛子呈现留给 11b 气泡，本支不动）。
        guard presentedViewController == nil else { return }
        BearyConfirmSheet.show(from: self, title: "", message: nil, actions: actions)
    }


    // MARK: - 日记置顶（单槽位，乐观更新总口径；2026-12-07 由个人页卡片菜单搬来）

    /// 置顶在途锁：一次只发一个置顶请求，防连点。
    private var pinBusy = false

    /// 时间线三处模型里的全部副本（首屏／当日面板／日缓存）——置顶记忆
    /// （existingPinnedId / 旧置顶篇查找）以它为准。
    private var allPinEntries: [Entry] {
        timelineEntries + dayEntries + dayEntriesCache.values.flatMap { $0 }
    }

    /// 菜单置顶入口：只对本人篇；已有另一置顶篇时先弹替换确认，取消则什么都不做、
    /// 不调接口、不改本地态；无旧置顶时直接置顶；已置顶篇点按即取消置顶（不弹确认）。
    /// 1.0 上线期第二篇起点按只弹 coming-soon toast（见 BearyPlusGate.requirePlus）。
    private func handlePinToggle(entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyDiaryPin.isOwn(entry) else { return }
        guard !pinBusy else { return }
        if entry.isPinned {
            performPinToggle(entry: entry, pinning: false, previousPinnedId: nil)
        } else if let oldId = BearyDiaryPin.existingPinnedId(excluding: entryId, in: allPinEntries) {
            // 第二篇起是 Plus 档。1.0 上线期默认非 Plus，点按只弹 coming-soon
            // toast；Plus 上线后走原替换确认（真实 Plus／非 Plus 确认后服务端兜底）。
            let confirmAndPin = { [weak self] in
                guard let self = self else { return }
                BearyDiaryPin.confirmReplacement(from: self) { [weak self] confirmed in
                    guard confirmed else { return }
                    self?.performPinToggle(entry: entry, pinning: true, previousPinnedId: oldId)
                }
            }
            if BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: confirmAndPin) {
                confirmAndPin()
            }
        } else {
            performPinToggle(entry: entry, pinning: true, previousPinnedId: nil)
        }
    }

    private func performPinToggle(entry: Entry, pinning: Bool, previousPinnedId: String?) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 第九轮 01：发起时捕获账号，回包先复核仍是同一账号——切号后旧号的
        // 置顶回包不得改新号页面的列表与置顶记忆。
        let requestAccountId = SessionManager.shared.currentUser?.id
        pinBusy = true
        let originalTarget = entry
        let originalPrevious = previousPinnedId.flatMap { id in allPinEntries.first(where: { $0.id == id }) }
        var optimistic = entry
        optimistic.pinned = pinning ? 1 : 0
        optimistic.pinnedAt = pinning ? Date.nowMs : nil
        updatePinInModels(entry: optimistic)
        if let prev = originalPrevious {
            var cleared = prev
            cleared.pinned = 0
            cleared.pinnedAt = nil
            updatePinInModels(entry: cleared)
        }
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // pinBusy 复位，否则置顶钮永久卡住。旧置顶篇的清除由服务端
            // 单槽位语义兜底（新置顶成功即旧篇失置顶），不另排一条。
            pinBusy = false
            BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        let completion: (Result<BearyAPI.PinResponse, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.pinBusy = false
                guard SessionManager.shared.currentUser?.id == requestAccountId else { return }
                switch result {
                case .success(let resp):
                    var updated = optimistic
                    if let pinned = resp.pinned { updated.pinned = pinned ? 1 : 0 }
                    if let pinnedAt = resp.pinnedAt { updated.pinnedAt = pinnedAt } else if !pinning { updated.pinnedAt = nil }
                    if updated.isPinned {
                        // 第九轮 06：成功后以本次置顶为准统一整页状态——服务端单槽位，
                        // 本次置顶成功即表示目标篇是唯一置顶篇，把列表里其他残留的
                        // 置顶标识一并清掉（旧记忆缺失／并发残留都收敛到这里）。
                        strongSelf.clearOtherPinnedEntries(except: entryId)
                    }
                    strongSelf.updatePinInModels(entry: updated)
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                    } else {
                        strongSelf.updatePinInModels(entry: originalTarget)
                        if let prev = originalPrevious {
                            strongSelf.updatePinInModels(entry: prev)
                        }
                        if case .unauthorized = err {
                            // 401 对齐通用规则（数据同步审阅 c）：只回滚，不弹 toast、
                            // 不摇头——全局 onUnauthorized 已清态并走统一登录门。
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.isPinned == pinning }
                            ) { [weak strongSelf] server in
                                guard let strongSelf = strongSelf,
                                      SessionManager.shared.currentUser?.id == requestAccountId else { return }
                                if let server = server {
                                    var updated = optimistic
                                    updated.pinned = server.isPinned ? 1 : 0
                                    updated.pinnedAt = server.pinnedAt
                                    if updated.isPinned {
                                        strongSelf.clearOtherPinnedEntries(except: entryId)
                                    }
                                    strongSelf.updatePinInModels(entry: updated)
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                                    // 复核成功即静默保留成功态（审阅 #6「不提示」）：
                                    // 成功 toast 是正常回包路径的反馈，复核路径不补。
                                } else {
                                    strongSelf.updatePinInModels(entry: originalTarget)
                                    if let prev = originalPrevious {
                                        strongSelf.updatePinInModels(entry: prev)
                                    }
                                    BearyToast.show(in: strongSelf.view, message: BearyDiaryPin.errorMessage(for: err, pinning: pinning))
                                    // 可见行摇头（下一 runloop 再取，布局落定后才找得到行）。
                                    DispatchQueue.main.async {
                                        strongSelf.shakeVisibleTimelinePublishButton(entryId: entryId)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if pinning {
            BearyAPI.shared.pinEntry(id: entryId, completion: completion)
        } else {
            BearyAPI.shared.unpinEntry(id: entryId, completion: completion)
        }
    }

    /// 第九轮 06：清掉除目标篇外所有列表里的置顶标识。服务端单槽位，
    /// 一次置顶成功即表示目标篇是唯一置顶篇；旧记忆缺失或并发残留导致的
    /// 多置顶显示都收敛到这里。先快照再清（updatePinInModels 会改三处模型，
    /// 循环内不直接改正在遍历的表）；同一篇出现在多处时重复清是等值操作，无害。
    private func clearOtherPinnedEntries(except entryId: String) {
        let snapshot = allPinEntries
        for entry in snapshot where entry.id != entryId && entry.isPinned {
            var cleared = entry
            cleared.pinned = 0
            cleared.pinnedAt = nil
            updatePinInModels(entry: cleared)
        }
    }

    /// 只改置顶两字段（pinned / pinnedAt）：三处模型同改、首屏快照写回、
    /// 可见行重刷（不整表重载、不动滚动位置）。
    private func updatePinInModels(entry: Entry) {
        guard let entryId = entry.id else { return }
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].pinned = entry.pinned
            timelineEntries[index].pinnedAt = entry.pinnedAt
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].pinned = entry.pinned
            dayEntries[index].pinnedAt = entry.pinnedAt
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].pinned = entry.pinned
                list[index].pinnedAt = entry.pinnedAt
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
            }
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        reloadVisibleTimelineRow(entryId: entryId)
    }

    /// 可见行单行重刷（.none，不播行动画、不重播已有元素动效）：按 currentSections
    /// 定位该篇所在组行，仅行在视野内时刷。置顶切换会让该篇换分区（置顶区 ↔
    /// 日期分区）：表当前已渲染的分区数／行数与新快照对不上时，单行重刷会拿错
    /// 下标——回落整表重载。点赞／可见性等不换分区的调用，计数一致，仍走单行重刷。
    private func reloadVisibleTimelineRow(entryId: String) {
        let sections = currentSections()
        guard tableView.numberOfSections == sections.count,
              (0..<sections.count).allSatisfy({ tableView.numberOfRows(inSection: $0) == expectedRowCount(for: $0, entriesCount: sections[$0].entries.count) }) else {
            tableView.reloadData()
            return
        }
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: sectionIndex)
            if tableView.indexPathsForVisibleRows?.contains(path) == true {
                tableView.reloadRows(at: [path], with: .none)
            }
            return
        }
    }

    /// 可见行 ⋯ 钮拒绝动效：摇头 + warning 震动（与卡片 playDenyShake 同口径）。
    private func shakeVisibleTimelinePublishButton(entryId: String) {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: sectionIndex)
            guard let cell = tableView.cellForRow(at: path) as? BearyTimelineCell else { return }
            cell.playPublishDenyShake()
            return
        }
    }

    /// 翻转本地同步（removeDeletedEntry 式清理口径，改的是可见性不是删除）：
    /// timeline/day 列表与日缓存里的副本就地改 isPublic/visibility/publishedAt；
    /// visibility 未传时按 isPublic 派生 public/private。
    /// 改动的日缓存同步写落盘；引用缓存清掉该篇（旧引用卡不按旧可见性渲染）。
    private func applyVisibilityLocally(entryId: String, isPublic: Bool, publishedAt: Int?, visibility: String? = nil) {
        // 审计 2026-11-02 第十节：成功回写 visibility。
        // （行签名与 patchedEntries 的 visibility 补齐归时间线组，
        // 本函数只保证三副本的可见性字段同步写回。）
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].isPublic = isPublic
            timelineEntries[index].visibility = visibility ?? (isPublic ? "public" : "private")
            if let publishedAt = publishedAt { timelineEntries[index].publishedAt = publishedAt }
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].isPublic = isPublic
            dayEntries[index].visibility = visibility ?? (isPublic ? "public" : "private")
            if let publishedAt = publishedAt { dayEntries[index].publishedAt = publishedAt }
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].isPublic = isPublic
                list[index].visibility = visibility ?? (isPublic ? "public" : "private")
                if let publishedAt = publishedAt { list[index].publishedAt = publishedAt }
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
                cacheDayEntries(key: key, entries: list)
            }
        }
        if isPublic == false {
            BearyDiaryCardCell.invalidateQuote(id: entryId)
        }
    }

    @objc private func didTapStats() {
        // G14：重试全部可视失败月份（周视图跨月时次要月份也有入口，不只主月份）。
        // r17-C1：失败月即使已有落盘旧数据也要强制重拉——旧圆点只是上次的，
        // 卡内失败行「显示的是上次的数据」的重试必须真发请求，否则点按无反应。
        for key in monthKeysForCurrentView() {
            if calendarFailed.contains(key) {
                fetchCalendarMonth(key: key, force: true)
            }
        }
    }

    /// R15-L1：当日面板组头日期旁重试——重拉选中日（clear:false，不清行；
    /// 在途守卫在 fetchDayEntries 内，重复点按不重复发请求）。
    @objc private func retryDayPanel() {
        guard let key = selectedDayKey else { return }
        fetchDayEntries(key: key, clear: false)
    }


}

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearyTimelineViewController: UITableViewDataSource, UITableViewDelegate, UITableViewDataSourcePrefetching {
    func numberOfSections(in tableView: UITableView) -> Int {
        return currentSections().count
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        let sections = currentSections()
        guard section < sections.count else { return 0 }
        // 2026-12-01 改版：当日面板首行是写一笔行（分组标题正下方），
        // 选中日为空时它代替「这天没有日记」占位行；游客态隐藏时无此行。
        if isDayPanelSection(section, in: sections) { return sections[section].entries.count + composerRowCount }
        return sections[section].entries.count
    }

    /// 时间线行高估算（正文行距与 1.75 倍同值、lineSpacing 口径，不折叠，与卡片
    /// 1.6/6 行封顶不同口径，见 configure 内 8-13 注释）。正文列宽按约束取：内容列左 36 + 栈左右各 16，
    /// 右 16，共 84。引用卡/足行等可变行取固定近似值，允许几十 pt 误差。
    private func estimatedTimelineRowHeight(for entry: Entry, tableWidth: CGFloat) -> CGFloat {
        let contentWidth = max(0, tableWidth - 84)
        let text = entry.content ?? ""
        let textHeight = BearyDiaryCardCell.estimatedTextHeight(text, width: contentWidth, lineSpacing: BearyDynamicType.diaryBodyFont().lineHeight * 0.75, font: BearyText.effectiveBodyFont(BearyDynamicType.diaryBodyFont(), for: text))
        let imageKeys = (entry.images ?? []).filter { !$0.isEmpty && !BearyGIF.isInlineImageKey($0, content: text, title: entry.title ?? "") }
        let hasImages = !imageKeys.isEmpty
        let hasTitle = !(entry.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasQuote = entry.quote != nil || entry.quoteId != nil
        let hasLocation = !(entry.locationName ?? "").isEmpty || !(entry.locationDistrict ?? "").isEmpty
        let hasWeather = (entry.weather).flatMap { BearyText.weatherNames[$0] } != nil

        var height: CGFloat = 6 + 14  // 列顶 + 栈顶
        height += 28   // meta 行（⋯钮 28）
        height += 12   // meta→正文
        if hasTitle { height += 40 + 6 }                          // 标题行（最多 2 行，G1-10）+ 间距
        height += textHeight
        height += 14   // 正文→下行
        if hasImages {
            if BearyImageLayout.current == .grid && imageKeys.count > 1 {
                // 九宫格档：网格高（与内联视图同一公式，宽取内容列宽）+ 间距；单图仍走图片条。
                height += BearyInlineImageGridView.height(forWidth: contentWidth, count: imageKeys.count) + 12
            } else if BearyImageLayout.current == .carousel && imageKeys.count > 1 {
                // 轮播档：图片条 216＋条→圆点 8＋圆点行 16＋圆点→下行 12；单图仍走图片条。
                height += BearyImageStrip.height + BearyImageCarousel.dotsTopSpacing + BearyImageCarouselDotsView.rowHeight + BearySpace.md
            } else {
                height += BearyImageStrip.height + 12                           // 图片条 + 间距
            }
        }
        if hasQuote { height += 72 + 12 }                             // 引用卡（近似）+ 间距
        if hasLocation || hasWeather { height += 18 + 14 }             // 底行（位置左＋天气右，G1-06）+ 间距
        if entry.isMine == true { height += 17 }                      // 编辑行
        if entry.isPinned { height += 17 + 6 }                       // 置顶标识行 + 间距
        height += 6 + 8  // 栈底 + 列底
        return height
    }

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按窗口宽／trait 默认列宽回落。
    private func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return bearyFallbackWidth(for: view)
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        // 写一笔行：估算 84pt（输入框 48 + 上下各 12 + 间距），自动行高随后按实际纠正。
        // 2026-12-06 起发布钮与输入框同行、不另占一行，估算不变。
        if isComposerRow(indexPath) { return 84 }
        // 固定 estimatedRowHeight 180 与真实行高（纯文字约 170、有图 400+）差近
        // 200pt，滚动中 contentSize 不断修正会漂移；按模型逐行估算。
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return 180 }
        return estimatedTimelineRowHeight(for: sections[indexPath.section].entries[entryRow], tableWidth: estimationTableWidth(using: tableView))
    }

    // MARK: - E-P1-9·离屏 300px 预加载（与 BearyFeedViewController :3356 同口径）

    func tableView(_ tableView: UITableView, prefetchRowsAt indexPaths: [IndexPath]) {
        guard BearyTimelineViewController.isTimelineRowPrefetchEnabled else { return }
        let sections = currentSections()
        guard sections.isEmpty == false else { return }
        // 行图预热：只暖行顶已进入“可视底 + 300px”的行（窗口与流量口径
        // 由 BearyLoadingUX / BearyImagePrefetcher 定，与广场一致）。
        BearyLoadingUX.prefetchNearViewport(tableView: tableView, indexPaths: indexPaths, entryForRow: { path in
            guard path.section < sections.count, path.row < sections[path.section].entries.count else { return nil }
            return sections[path.section].entries[path.row]
        }, viewerId: SessionManager.shared.currentUser?.id)
        // 邻近页数据：预取行所在日 ±1 天的日数据（只写日缓存，不动面板
        // 与时间线行；去重、让路与失败静默均由 prefetchAdjacentDays 定）。
        var seenDayKeys = Set<String>()
        for path in indexPaths {
            guard path.section < sections.count else { continue }
            let key = sections[path.section].dayKey
            guard seenDayKeys.contains(key) == false else { continue }
            seenDayKeys.insert(key)
            prefetchAdjacentDays(for: key)
        }
    }

    func tableView(_ tableView: UITableView, cancelPrefetchingForRowsAt indexPaths: [IndexPath]) {
        // 预取只暖缓存、无取消语义（在途预取由 BearyImagePrefetcher 预算管理），与广场 :3366 同口径。
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // 2026-12-01 改版：写一笔行——当日面板第 0 行（分组标题正下方）；
        // 选中日为空时它代替「这天没有日记」占位行（占位行已删），
        // 有日记时它在标题下方、日记条目上方。
        if isComposerRow(indexPath) {
            return composerHostCell
        }
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else {
            return UITableViewCell()
        }
        guard let cell = tableView.dequeueReusableCell(withIdentifier: BearyTimelineCell.reuseIdentifier, for: indexPath) as? BearyTimelineCell else {
            return UITableViewCell()
        }
        cell.configure(entry: sections[indexPath.section].entries[entryRow])
        // 第 14 项 B + 2026-10-31 同日竖线不断：首行 top 0、末行 bottom -8、
        // 中间行 0/0——同日各篇的线在 cell 交界处相接、连续贯通。
        cell.setTimelineLineEdges(
            isFirstInDay: entryRow == 0,
            isLastInDay: entryRow == sections[indexPath.section].entries.count - 1
        )
        cell.onEditEntry = onEditEntry
        cell.onDeleteEntry = onDeleteEntry
        cell.onQuoteEntry = onQuoteEntry
        cell.onTagTapped = { [weak self] tag in self?.onOpenTag?(tag) }
        cell.onMoreEntry = { [weak self] entry, _ in self?.presentTimelineMoreMenu(entry: entry) }
        // N7：复用独立文件内的查看器，全屏模态弹出（已弹出时不叠加、减动效直显）。
        let viewerEntry = sections[indexPath.section].entries[entryRow]
        cell.onTapImages = { [weak self] keys, index, originFrame, thumbnail in
            guard let self = self, self.presentedViewController == nil else { return }
            // 默认示例日记：bundle: 图走本地图模式直显，不拼服务端 URL。
            if index >= 0, index < keys.count, let localImage = BearySampleDiaries.bundledImage(forKey: keys[index]) {
                self.presentImageViewer(startIndex: 0, localImages: [localImage], thumbnail: thumbnail, originFrame: originFrame) { viewer in
                    viewer.dismissOriginProvider = { [weak self] index in
                        guard let self = self else { return nil }
                        let sections = self.currentSections()
                        for (sectionIndex, section) in sections.enumerated() {
                            if let row = section.entries.firstIndex(where: { $0.id == viewerEntry.id }),
                               let cell = self.tableView.cellForRow(at: IndexPath(row: row, section: sectionIndex)) as? BearyTimelineCell {
                                return cell.thumbOrigin(at: index)
                            }
                        }
                        return nil
                    }
                }
                return
            }
            self.presentImageViewer(imageKeys: keys, liveVideos: viewerEntry.liveVideos, startIndex: index, thumbnail: thumbnail, originFrame: originFrame) { viewer in
                // 展示审计 G7-07：关场回当前图——实时取可见行缩略图的原处（按 entryId 定位行、按下标取格）；
                // 行已滚出视口或被复用时返回 nil、走淡出兜底。
                viewer.dismissOriginProvider = { [weak self] index in
                    guard let self = self else { return nil }
                    let sections = self.currentSections()
                    for (sectionIndex, section) in sections.enumerated() {
                        if let row = section.entries.firstIndex(where: { $0.id == viewerEntry.id }),
                           let cell = self.tableView.cellForRow(at: IndexPath(row: row, section: sectionIndex)) as? BearyTimelineCell {
                            return cell.thumbOrigin(at: index)
                        }
                    }
                    return nil
                }
            }
        }
        return cell
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let sections = currentSections()
        guard section < sections.count else { return nil }
        // 置顶区无组头（只有一篇也不加标题说明）。
        if isPinnedSection(section, in: sections) { return nil }
        let isDayPanel = isDayPanelSection(section, in: sections)
        let label = UILabel()
        // R15-L1：当日面板失败时组头出日期旁重试钮（见下方约束分支）。
        var dayPanelFailed = false
        // 2026-12-06 Li 定：当日面板头与时间线分区头同一套字——粗体 13 灰，
        // 整行同款（日期＋“· 周日 · 0 篇”后缀不再分两段大小；L13 两段富文本
        // 口径作废）。只统一字形字号，行文信息与上下边距（16／-4）不动。
        if isDayPanel, let dayKey = selectedDayKey {
            let parts = dayPanelTitleParts(key: dayKey)
            dayPanelFailed = parts.failed
            // R8：日组标题（正文类）走 scaledFont + adjusts。
            label.text = parts.head + parts.suffix
        } else {
            label.text = sections[section].title
        }
        label.font = BearyDynamicType.daySectionHeaderFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        let holder = UIView()
        holder.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        // TL-1：时间线日期头与行左缩进对齐（网页 .date-h padding-left 36px）；
        // 当日面板头按网页 .cal-day-t 取 16。
        let leading: CGFloat = isDayPanel ? 16 : 36
        var bottomView: UIView = label
        // B-G8: day header uses web .cal-day-t (top 16, bottom 4); timeline section
        // headers keep .date-h (top 18, bottom 8). They previously shared 18/8,
        // so the day header was 2/4pt too tall.
        var bottomConstant: CGFloat = isDayPanel ? -4 : -8
        // R15-L1：当日失败时日期保留、日期旁出文字重试钮（重拉当日，
        // 不清行）；第 15 项“失败文案本身即重试入口（再点日期）”已废止。
        if isDayPanel && dayPanelFailed {
            label.setContentCompressionResistancePriority(.init(749), for: .horizontal)
            let retryButton = BearyButton.retryInline()
            retryButton.translatesAutoresizingMaskIntoConstraints = false
            retryButton.addTarget(self, action: #selector(retryDayPanel), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            retryButton.accessibilityLabel = "当日列表加载失败，重试"
            holder.addSubview(retryButton)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: holder.topAnchor, constant: 16),
                label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: leading),
                label.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -16),
                retryButton.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
                retryButton.centerYAnchor.constraint(equalTo: label.centerYAnchor),
                retryButton.trailingAnchor.constraint(lessThanOrEqualTo: holder.trailingAnchor, constant: -16),
                bottomView.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: bottomConstant),
            ])
        } else {
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: holder.topAnchor, constant: isDayPanel ? 16 : 18),
                label.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: leading),
                label.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -16),
                bottomView.bottomAnchor.constraint(equalTo: holder.bottomAnchor, constant: bottomConstant),
            ])
        }
        // 第 9 项：组头处无圆点、竖线不穿头——R1 补段已拆除，组头不再补
        // 14px 墨圆 + 17px line 色外环与满高竖线（网页 .date-h 在 .tl 组外同口径）。
        // 第 14 项 B：竖线按日通长连续——组内行按首/中/末拼线（见 TL-1 注释），
        // 组与组之间由组头隔开，线自然断开，不再是每行各 inset 8px 的分段。
        // 第 10 项：表已改 grouped，头不吸顶，仍需不透明底防透字。
        holder.backgroundColor = BearyColors.bg
        return holder
    }

    func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        // 置顶区无组头、不占高度。
        if isPinnedSection(section, in: currentSections()) { return .leastNonzeroMagnitude }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        // 写一笔行不参与按压动效。
        guard !isComposerRow(indexPath) else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return }
        guard navigationThrottle.tryFire(interval: 0.8) else { return }
        onOpenEntry?(sections[indexPath.section].entries[entryRow])
    }

    /// 左滑只剩删除（公开／私密均可，容器确认流程不变）。
    /// 右滑「编辑」2026-11-30 恢复（Li 定）：#2358 删掉的 leading 动作加回来，
    /// 见 leadingSwipeActionsConfigurationForRowAt。
    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return nil }
        let entry = sections[indexPath.section].entries[entryRow]
        let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
            self?.onDeleteEntry?(entry)
            completion(true)
        }
        return UISwipeActionsConfiguration(actions: [delete])
    }

    /// 右滑「编辑」恢复（2026-11-30 Li 定）：#2358（展示审计 G1-02）删掉的
    /// leading 动作加回来；触发后只复用 onEditEntry（SceneDelegate 的
    /// presentComposerForEdit，含登录门与非 Plus 超 1 小时门），不另写逻辑。
    /// 右滑「引用」（2026-12-07 Li 定）：排编辑之后，点按只复用 onComposeQuoteEntry
    /// （SceneDelegate 的 presentComposerForQuote，开新编辑器并预挂引用卡）。
    /// 只认自己的日记（与 ••• 菜单编辑入口同一作者口径），别人的卡片右滑
    /// 无动作；写一笔行同样返回 nil。
    func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        let sections = currentSections()
        guard indexPath.section < sections.count,
              let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
              entryRow < sections[indexPath.section].entries.count else { return nil }
        let entry = sections[indexPath.section].entries[entryRow]
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return nil }
        let edit = UIContextualAction(style: .normal, title: NSLocalizedString("common.edit", comment: "")) { [weak self] _, _, completion in
            self?.onEditEntry?(entry)
            completion(true)
        }
        // P3-30 修正（2026-11-14，132 真机）：编辑钮底色不能直接走 ink——
        // ink 深色下是近白 #F5F5F5，而 UIContextualAction 的标题字固定白色，
        // 深色下白底白字（对比约 1.1:1）完全看不清（截图实测）。按 trait 分流：
        // 浅色仍走 ink 黑底（白字对比约 21:1）；深色走 surface3 #18181C 深灰
        //（白字对比约 17.7:1；与页底 #0B0B0D 只差一档，靠白字认出按钮）。删除钮（destructive
        // 系统红）本身可读，不动。
        edit.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? BearyColors.surface3.resolvedColor(with: trait)
                : BearyColors.ink.resolvedColor(with: trait)
        }
        // 右滑「引用」：与编辑同底色口径（见上 P3-30，深色下白字可读）；
        // 排第二——右滑到底仍先触发编辑（系统默认 full swipe 触发首个动作），
        // 现有手感不变。文案走 common.quote（“引用”；工具栏的
        // timeline.composer.quote 是“引用一篇日记”，放右滑太长）。
        let quote = UIContextualAction(style: .normal, title: NSLocalizedString("common.quote", comment: "")) { [weak self] _, _, completion in
            self?.onComposeQuoteEntry?(entry)
            completion(true)
        }
        quote.backgroundColor = UIColor { trait in
            trait.userInterfaceStyle == .dark
                ? BearyColors.surface3.resolvedColor(with: trait)
                : BearyColors.ink.resolvedColor(with: trait)
        }
        return UISwipeActionsConfiguration(actions: [edit, quote])
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        // 110：相邻项图片预取——行将上屏时，把同组下一行与下一组首行
        // 的头像/首张正文图经 BearyImageLoader 预热（内存 + 磁盘命中后
        // 主图秒出；只发加载请求，不改布局、不加骨架、不碰错峰队列，
        // 放在错峰逻辑之前、且不早退，保证每行都触发）。
        do {
            let sections = currentSections()
            if indexPath.section < sections.count,
               let entryRow = entryRow(forTableRow: indexPath.row, section: indexPath.section),
               entryRow < sections[indexPath.section].entries.count {
                var upcoming: [Entry] = []
                let sectionEntries = sections[indexPath.section].entries
                if entryRow + 1 < sectionEntries.count {
                    upcoming.append(sectionEntries[entryRow + 1])
                }
                if indexPath.section + 1 < sections.count, let first = sections[indexPath.section + 1].entries.first {
                    upcoming.append(first)
                }
                for entry in upcoming {
                    if let avatarURL = BearyImageURLs.avatarURL(entry.authorAvatar) {
                        _ = BearyImageLoader.shared.load(url: avatarURL, downsampleToWidth: 40 * UIScreen.main.scale) { _ in }
                    }
                    // 卡片糊同款：首图预热与时间线条同口径的全尺寸图。
                    if let firstKey = entry.images?.first, let imageURL = BearyImageURLs.imageURL(key: firstKey, thumb: false) {
                        // 112：预取与卡片展示同宽下采样（卡片 bearyStripWidth 同公式，
                        // 见 BearyTimelinePrefetchStrip）——旧口径不带宽度时内存键
                        // 与展示键不一致，预取只暖磁盘、展示仍需解码一遍
                        //（灯箱 111 同款问题）。
                        _ = BearyImageLoader.shared.load(url: imageURL, downsampleToWidth: BearyTimelinePrefetchStrip.width(for: entry) * UIScreen.main.scale) { _ in }
                    }
                }
            }
        }
        // N3：切日新行错峰滑入——cell 即将上屏时从透明 + 下偏 6 起播，
        // 按面板行序号错峰（步进 0.03s、封顶 0.24s，下偏 6pt，与月历一致；减动效时队列为空，不播）。
        // 与 M2 同机制：播过即摘、代际不符即弃；仅新日行播，已有行不重播。
        // 只动 transform/opacity，严禁逐帧改 height。
        if let dayOrder = daySwitchStagger[indexPath] {
            daySwitchStagger[indexPath] = nil
            if daySwitchGeneration == staggerGeneration {
                if let slide = daySwitchSlideDirection {
                    // 换日定向滑入：整版同向齐滑 0.26s，不逐行错峰（两种动效不打架）。
                    // 更早的日子往下翻，行自下方滑入；更晚的往上翻，行自上方滑入；
                    // 入场位移 24pt（与分页追加同口径）。队列播完即清方向。
                    let entryY: CGFloat = slide == .earlier ? 24 : -24
                    cell.alpha = 0
                    cell.transform = CGAffineTransform(translationX: 0, y: entryY)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .allowUserInteraction], animations: {
                        cell.alpha = 1
                        cell.transform = .identity
                    }, completion: nil)
                    if daySwitchStagger.isEmpty { daySwitchSlideDirection = nil }
                    return
                }
                cell.alpha = 0
                cell.transform = CGAffineTransform(translationX: 0, y: 6)
                let delay = min(Double(dayOrder) * 0.03, 0.24)
                UIView.animate(withDuration: BearyMotion.normal, delay: delay, options: [.curveEaseOut, .allowUserInteraction], animations: {
                    cell.alpha = 1
                    cell.transform = .identity
                }, completion: nil)
                return
            }
        }
        // M2：分页新增行错峰滑入——cell 即将上屏时从透明 + 下偏起播，
        // 按原始序号错峰（减动效时队列为空，不播）。
        guard let order = staggerInsertOrder[indexPath] else { return }
        staggerInsertOrder[indexPath] = nil
        // 80 包 A2-3②：队列代际不符时丢弃残留条目，不在新数据行上重播旧错峰。
        guard staggerQueueGeneration == staggerGeneration else { return }
        // 审计 r16 第 10 项：步进／位移走 BearyEntranceConfig（首屏／筛子切换
        // 60ms／8pt、分页追加 30ms／8pt），与广场共用一套配置；0.26s、
        // 封顶 0.24s、可交互。减动效时队列为空，不播。
        let entranceKind: BearyEntranceConfig.Kind = staggerInsertFirstLoad ? .firstLoad : .pagination
        cell.alpha = 0
        cell.transform = CGAffineTransform(translationX: 0, y: BearyEntranceConfig.yOffset(for: entranceKind))
        let delay = BearyEntranceConfig.delay(for: entranceKind, order: order)
        UIView.animate(withDuration: BearyEntranceConfig.duration, delay: delay, options: [.curveEaseOut, .allowUserInteraction], animations: {
            cell.alpha = 1
            cell.transform = .identity
        }, completion: nil)
    }

    // N3：切日组头淡入（一次性：标志消费后不再重播；减动效时标志不置位）。
    // 只动组头 holder 的 alpha，组头节点本身由 viewForHeaderInSection 新建，
    // 不重建已有行、不碰高度。
    func tableView(_ tableView: UITableView, willDisplayHeaderView view: UIView, forSection section: Int) {
        guard daySwitchTitleFade, isDayPanelSection(section, in: currentSections()) else { return }
        daySwitchTitleFade = false
        view.alpha = 0
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            view.alpha = 1
        })
    }

    // 下滑藏栏已拆除（第 11 项）：底栏分段器与 FAB 常驻，scrollViewDidScroll
    // 只做追加项二的悬浮日期头跟随，不做藏栏。
}

/// 112：时间线 willDisplay 预取的卡片首图下采样宽度（pt）——与卡片
/// bearyStripWidth(forKey:dims:height:) 同公式：
/// 216 × 宽高比，夹在 216×0.55…216×2.22，无 dims 时 280；调用方再 × scale。
enum BearyTimelinePrefetchStrip {
    static func width(for entry: Entry) -> CGFloat {
        let height: CGFloat = BearyImageStrip.height
        if let dims = entry.imgDims, let firstKey = entry.images?.first,
           let d = dims[firstKey], d.count >= 2, d[0] > 0, d[1] > 0 {
            let raw = height * CGFloat(d[0]) / CGFloat(d[1])
            return round(max(height * 0.55, min(height * 2.22, raw)))
        }
        return 280
    }
}

/// 110：时间线首屏磁盘缓存（与原首页缓存同款结构与桶口径）。时间线是本人全部日记，
/// 快照不做公开过滤；桶按用户隔离，游客不写盘（首屏成功写盘处
/// 只在已登录时调用）。快照字段：savedAt、entries、hasMore、
/// trashCount、计数 total/priv/pub（TlCounts 仅 Decodable，故拆存）。
enum BearyTimelineCache {
    /// 审计 13：与原首页缓存同款——读写与编解码走独立串行队列，
    /// 不占主线程；读写同队列保证同一会话内写后读顺序。快照只存窗口
    /// （snapshotEntryLimit 条，随翻页增长的整表不再落盘）；窗口外还有
    /// 篇时 hasMore 强制为真，截断后的分页游标是窗口末条，before 续拉
    /// 恰好取回被截掉的旧篇，续接不断。
    private static let ioQueue = DispatchQueue(label: "beary.timelineCache.io", qos: .utility)
    static let snapshotEntryLimit = 60

    /// 审计 22 项：按桶的失效代次——purge
    /// 同步推进代次、删除进 ioQueue；save/load 调用时固定代次、队列内
    /// 执行时再次校验。purge 前已排队的写被弃写，purge 前排队的读在
    /// 代次已变时改发 nil，删除后旧任务不能重新落盘、旧快照不能递给
    /// 退出后的界面。代次只由 purge 推进，退出后重登同一桶读写正常。
    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    private struct Snapshot: Codable {
        var savedAt: TimeInterval
        var entries: [Entry]
        var hasMore: Bool
        var trashCount: Int
        var total: Int?
        var priv: Int?
        var pub: Int?
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("beary_timeline_cache_\(bucket).json")
    }

    static func load(bucket: String, completion: @escaping ((entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var result: (entries: [Entry], hasMore: Bool, trashCount: Int, total: Int?, priv: Int?, pub: Int?, savedAt: TimeInterval)?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                result = (snap.entries, snap.hasMore, snap.trashCount, snap.total, snap.priv, snap.pub, snap.savedAt)
            }
            // 代次已变（期间 purge 过）：旧快照不再递出，改发 nil。
            let captured = capturedGeneration == generation(for: bucket) ? result : nil
            DispatchQueue.main.async { completion(captured) }
        }
    }

    static func save(bucket: String, entries: [Entry], hasMore: Bool, trashCount: Int, counts: TlCounts?) {
        let capped = Array(entries.prefix(snapshotEntryLimit))
        let storedHasMore = hasMore || entries.count > snapshotEntryLimit
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, entries: capped, hasMore: storedHasMore, trashCount: trashCount, total: counts?.total, priv: counts?.priv, pub: counts?.pub)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            guard let data = try? JSONEncoder().encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 秒开-本地持久化：登出 / 会话失效时清当前账号的时间线快照。
    /// 时间线含私密日记，此前无 purge 入口、登出后文件仍留盘，是本批
    /// 补的缺口（广场 / 图片 / 日落盘此前已有清理，见 SessionManager）。
    /// 只删传入的桶，不碰其他账号的桶；账号切换（不退出）绝不调这里，
    /// 旧号快照保留、切回可复用。
    /// 审计 22 项：删除进入 ioQueue，不再同步删文件（同步删与异步写
    /// 不在同一队列时，删后仍在途的写会重新创建文件）；删除块排在此前
    /// 所有读写块之后，且代次屏障已先弃写 purge 前排队的写。
    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// 110：首页加载时的时间线首屏预取（一次/启动，见任务“首页加载时
/// 预取时间线首屏”）。触发点在首页首屏成功回包后（缓存命中走静默
/// 刷新时同样触发）；只在已登录时跑（游客时间线 401，不发无用请求）；
/// 只写时间线缓存，绝不碰时间线 VC 状态（VC 未创建时尤其不能碰）；
/// 预取失败静默丢弃（下次首页首屏成功再试，标志只在成功存盘后置位）；
/// 缓存已有且 10 分钟内新鲜时不重复拉（时间线 VC 每次打开仍静默
/// 刷新对齐，预取只负责冷启动前置，不替代刷新）。
/// 秒开·首屏再瘦：预取与时间线首屏同口径，只拉 12 条（原 50 条），
/// 否则预取本身就是一份 50 条首屏成本，瘦身白做。
enum BearyTimelinePrefetch {
    private static var didPrefetch = false
    /// 秒开-启动瘦身：待发的空闲预取（首屏回包后 2 秒才真正发请求，见 maybePrefetch；
    /// 时间线自己开页时取消——自己的首拉已覆盖，不再重复发一份）。
    private static var pendingWorkItem: DispatchWorkItem?
    /// 审计 13：异步新鲜度检查在途标志 + 代际——检查在途时被取消，
    /// 回包不再排队新任务（见 cancelPendingPrefetch）。
    private static var freshnessCheckInFlight = false
    private static var prefetchGeneration = 0
    /// A4：在途首屏请求（预取发出）：同账号、同筛选的时间线首拉可接手，
    /// 不再另发一份；预取自己的回包处理（写缓存）也挂在这里，与接手方
    /// 共享同一份回包。锁只护注册表读写，回包分发在锁外。
    private final class InFlightFirstPage {
        let userId: Int
        let vis: String?
        var handlers: [(Result<EntryList, APIError>) -> Void] = []
        init(userId: Int, vis: String?) {
            self.userId = userId
            self.vis = vis
        }
    }
    private static var inFlightFirstPage: InFlightFirstPage?
    private static let inFlightLock = NSLock()

    /// C2：didPrefetch 跨线程读写（主线程读、API 回包与缓存 IO 回调写），
    /// 用 inFlightLock 保护每一次读与写，只补同步，不改预热逻辑。
    private static func isPrefetched() -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        return didPrefetch
    }
    private static func markPrefetched() {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        didPrefetch = true
    }

    /// A4：预取发首屏请求——与时间线首屏统一走轻量入口
    /// fetchTimelineFirstPage（scope=timeline + limit=12 + slim=1），
    /// 两条路径请求同一份首屏；发出前先登记在途，同账号、同筛选的
    /// 首拉可接手，不再另发。
    private static func fetchFirstPageForPrefetch(userId: Int, bucket: String) {
        let flight = InFlightFirstPage(userId: userId, vis: nil)
        // 预取自己的回包处理：成功写缓存、置 didPrefetch；失败不置位，
        // 下次广场首拉成功时可再排队；接手方各按首拉口径自行处理成败。
        flight.handlers.append { result in
            guard case .success(let list) = result, let entries = list.entries, !entries.isEmpty else { return }
            BearyTimelineCache.save(bucket: bucket, entries: entries, hasMore: BearyPagination.hasMoreByPage(count: entries.count, pageSize: 12), trashCount: list.trashCount ?? 0, counts: list.tlCounts)
            markPrefetched()
        }
        inFlightLock.lock()
        inFlightFirstPage = flight
        inFlightLock.unlock()
        BearyAPI.shared.fetchTimelineFirstPage(vis: nil) { result in
            inFlightLock.lock()
            if inFlightFirstPage === flight { inFlightFirstPage = nil }
            let handlers = flight.handlers
            inFlightLock.unlock()
            for handler in handlers { handler(result) }
        }
    }

    /// A4：时间线首拉接手在途预取——同账号、同筛选（vis 相等，全部档为
    /// nil）且预取首屏请求已在途时，把首拉回包处理挂上去，不再另发请
    /// 求；返回 false 时调用方照常自发请求。
    static func adoptFirstPageIfInFlight(userId: Int, vis: String?, completion: @escaping (Result<EntryList, APIError>) -> Void) -> Bool {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        guard let flight = inFlightFirstPage, flight.userId == userId, flight.vis == vis else { return false }
        flight.handlers.append(completion)
        return true
    }

    static func maybePrefetch() {
        guard isPrefetched() == false, pendingWorkItem == nil, freshnessCheckInFlight == false,
              let uid = SessionManager.shared.currentUser?.id else { return }
        let bucket = BearyLocalBucket.bucket(userId: uid)
        // 审计 13：新鲜度检查的读盘 + 解码走缓存 IO 队列，不占主线程；
        // 检查在途时被取消（时间线自己开页）须让回包不再排队，用代际守卫。
        let generation = prefetchGeneration
        freshnessCheckInFlight = true
        BearyTimelineCache.load(bucket: bucket) { snap in
            freshnessCheckInFlight = false
            guard generation == prefetchGeneration, isPrefetched() == false, pendingWorkItem == nil else { return }
            if let snap = snap, !snap.entries.isEmpty,
               Date().timeIntervalSince1970 - snap.savedAt < 600 {
                markPrefetched()
                return
            }
            // 秒开-启动瘦身：此前在广场首拉成功当刻立即发时间线首拉，仍挤在
            // 首屏窗口里；现改为空闲 2 秒后再发——首屏图片/动效已让出窗口，且
            // 触发点仍在首屏回包之后。触发时重查登录态与缓存新鲜度：期间用户
            // 已开时间线（取消）或缓存已新（命中）时不再发；失败不置 didPrefetch，
            // 下次广场首拉成功时可再排队。取数口径跟随秒开·首屏再瘦（只拉 12 条，
            // #456 原文 50 已过期，不跟），与时间线首屏同一轻量入口（slim=1），
            // hasMore 阈值同步 12。
            let item = DispatchWorkItem {
                pendingWorkItem = nil
                guard isPrefetched() == false, let uid = SessionManager.shared.currentUser?.id else { return }
                // A4：第二次查缓存后、发请求前也复核代次——查盘期间时间线
                // 自己开页（cancelPendingPrefetch 代次 +1）时不再发请求。
                let generation = prefetchGeneration
                let bucket = BearyLocalBucket.bucket(userId: uid)
                BearyTimelineCache.load(bucket: bucket) { snap in
                    guard generation == prefetchGeneration, isPrefetched() == false else { return }
                    if let snap = snap, !snap.entries.isEmpty,
                       Date().timeIntervalSince1970 - snap.savedAt < 600 {
                        markPrefetched()
                        return
                    }
                    fetchFirstPageForPrefetch(userId: uid, bucket: bucket)
                }
            }
            pendingWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: item)
        }
    }

    /// 秒开-启动瘦身：时间线自己的首载接管时取消待发预取（在途请求不取消，
    /// 只写缓存、无界面副作用；时间线首拉会接手在途请求，不再另发一份，
    /// 见 adoptFirstPageIfInFlight）。审计 13：同时代际 +1，
    /// 让在途新鲜度检查的回包不再排队新任务。
    static func cancelPendingPrefetch() {
        prefetchGeneration += 1
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
    }
}

/// r17-C1 月历快照落盘：按「账号 + 北京时间年月」存服务端月历响应原样
/// （days 日计数 + monthTotal + streak，streak 是服务端算的、本地不重算）。
/// 目录：Application Support / beary_calendar_snapshot_<uid>/，文件 <YYYY-MM>.json。
/// 存在即「该月已确认」（days 为空/全 0 就是确认当月为空），缺失/损坏才是
/// 「这个月没缓存」——圆点层用 calendarCache 有无区分，落盘层用文件有无区分。
/// 退出/401 清理走 SessionManager.purgeLocalSnapshotsForCurrentAccount。
enum BearyCalendarSnapshotStore {
    static let directoryPrefix = "beary_calendar_snapshot"

    private static let ioQueue = DispatchQueue(label: "beary.calendarSnapshot.io", qos: .utility)
    /// 审计 22 项同款代次（见 BearyTimelineCache）：purge 推进代次、删除进
    /// ioQueue；purge 前排队的写被弃写、读改发 nil。另有 SessionManager 的
    /// 会话代次（load completion 处验），两者各司其职：本地代次拦 purge
    /// 前的旧任务，会话代次拦跨会话（登出/切号/401）的旧回包。
    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    /// 快照体：服务端响应原样 + 落盘时的北京日（跨日恢复时 streak 作废的依据）
    /// + 落盘时间戳。
    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var savedDayKey: String
        var response: BearyCalendarMonthResponse
    }

    private static func fileURL(accountId: Int, monthKey: String) -> URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        return dir.appendingPathComponent("\(directoryPrefix)_\(accountId)").appendingPathComponent("\(monthKey).json")
    }

    /// 读盘（异步，ioQueue 上读 + 解码，主线程回包）：文件缺失/损坏发 nil；
    /// 回包前验两道——本地 purge 代次（期间 purge 过即 nil）与调用方传入的
    /// 会话代次（SessionManager.currentSessionGeneration，期间登出/切号/
    /// 401 即 nil）。
    static func load(accountId: Int, monthKey: String, sessionGeneration: Int, completion: @escaping (Snapshot?) -> Void) {
        let bucket = "\(accountId)"
        let capturedLocal = generation(for: bucket)
        ioQueue.async {
            var result: Snapshot?
            if let url = fileURL(accountId: accountId, monthKey: monthKey),
               let data = try? Data(contentsOf: url),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                result = snap
            }
            if capturedLocal != generation(for: bucket) { result = nil }
            let captured = result
            DispatchQueue.main.async {
                // 会话代次是真凭据：读盘期间登出/切号/401 都会 +1，旧回包一律丢弃。
                guard SessionManager.shared.currentUser?.id == accountId,
                      SessionManager.shared.currentSessionGeneration == sessionGeneration else {
                    completion(nil)
                    return
                }
                completion(captured)
            }
        }
    }

    /// 写盘（异步，不卡主线程）：编码/建目录/原子写任一步失败记一条日志
    /// （调用方在 fetch 成功处调，失败不影响内存态，下次成功再写）。
    /// purge 前已排队的写被代次屏障弃写。
    static func save(accountId: Int, monthKey: String, response: BearyCalendarMonthResponse) {
        let bucket = "\(accountId)"
        let capturedLocal = generation(for: bucket)
        let dayKey = BearyBeijingDay.todayComponents().map { BearyBeijingDay.dayKey(year: $0.year, month: $0.month, day: $0.day) } ?? ""
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, savedDayKey: dayKey, response: response)
        ioQueue.async {
            guard capturedLocal == generation(for: bucket) else { return }
            guard let url = fileURL(accountId: accountId, monthKey: monthKey),
                  let data = try? JSONEncoder().encode(snap) else {
                BearyLog.debug(tag: "BearyCalendarSnapshot", "encode failed month=%@", monthKey)
                return
            }
            do {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: url, options: .atomic)
            } catch {
                BearyLog.debug(tag: "BearyCalendarSnapshot", "write failed month=%@ error=%@", monthKey, error as NSError)
            }
        }
    }

    /// 退出/401 清理：只删传入账号的桶，不碰其他账号；删除进 ioQueue，
    /// 代次屏障先弃写 purge 前排队的读写。
    static func purge(accountId: Int) {
        let bucket = "\(accountId)"
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("\(directoryPrefix)_\(accountId)", isDirectory: true) else { return }
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

// MARK: - 写一笔速写器（v14 改版）

/// 写一笔交 VC 的草稿（点发布瞬间定格）：正文、图片、引用、标签、位置。
/// 选中日期由 VC 在 publishInlineComposer 里按 selectedDayKey 填（nil = 今天）。
struct BearyInlineComposerDraft {
    var text: String
    var images: [BearyPublishImage]
    var imageLocalFiles: [String]
    var quoteId: String?
    var tags: [String]
    var location: DiaryLocation?
}

/// 写一笔速写器：写选中那天的日记（今天 nil 日期走旧口径，过去某天带 date）。
/// 2026-12-01 改版后放在当日面板第 0 行（分组标题正下方）；编辑器页不动。
/// 轻量化（2026-11-30）：只留输入框＋发布钮，不带工具；要发图、定位、
/// 表情、标签的去完整编辑器里做；粘贴图片拦截同 #2090 口径，toast 指去写日记页。
/// 2026-12-06 Li 定：发布钮改图标（icon_send 纸飞机，跟 #3061 评论发送钮
/// 同一个），默认不显示；有字才在输入框右侧出现、挤占输入框，字删光即消失、
/// 输入框恢复满宽（搜索框清空钮同款做法）。
/// 2026-12-06 22:32 Li 发 Threads 录屏定：输入框多行自动长高（字少 48 高
/// 一行，约 5 行封顶、再多框内滚动），钮贴输入框底部右边对齐，不跟着跑。
final class BearyInlineComposerView: UIView, UITextViewDelegate {

    weak var presenter: UIViewController?
    var onPublish: ((BearyInlineComposerDraft) -> Void)?
    var onFocusChanged: ((Bool) -> Void)?
    var onHeightChanged: (() -> Void)?
    var onRequireLogin: (() -> Void)?
    var onToast: ((String) -> Void)?

    /// 正文长到约 120pt 后内部滚动（与编辑器同口径的上限感）。
    private static let maxTextHeight: CGFloat = 120
    private static let minTextHeight: CGFloat = 48

    private let boxView = UIView()
    private let focusedBackgroundView = UIView()
    private let dashedBorderView = BearyDashedBorderView()
    private let textView = UITextView()
    private let placeholderLabel = UILabel()
    private let chipsScrollView = UIScrollView()
    private let chipsStack = UIStackView()
    private let publishButton = BearyHit44Button(type: .custom)
    private var textViewHeightConstraint: NSLayoutConstraint?
    private var lastTextViewWidth: CGFloat = 0

    private var composerFocused = false
    /// 发布在途（发布中心 pill 负责失败重试；成功回包后 VC 调 reset 清掉）。
    var isPublishing = false { didSet { updatePublishButton() } }

    // 选中日状态（VC 每次选日／当日回包后调 updateDay 同步）。
    private(set) var selectedDayKey: String?
    private var dayHasEntries = false
    private var isFutureDay = false

    // 内容
    private var imageItems: [(localFile: String, image: UIImage)] = []
    private var gifKeys: [String] = []
    private var selectedLocation: DiaryLocation?
    private var selectedTags: [String] = []
    private var selectedQuote: Entry?

    override init(frame: CGRect) {
        super.init(frame: frame)
        buildUI()
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if abs(textView.bounds.width - lastTextViewWidth) > 0.5 {
            lastTextViewWidth = textView.bounds.width
            updateTextViewHeight()
        }
    }

    // MARK: - 搭建

    private func buildUI() {
        // 闲置态虚线框（现成 BearyDashedBorderView：1.5pt、[4,3]、圆角 16、line 色）；
        // 聚焦时切微明度底（surface 系），虚线框不动。
        focusedBackgroundView.translatesAutoresizingMaskIntoConstraints = false
        focusedBackgroundView.backgroundColor = BearyColors.surface1
        focusedBackgroundView.layer.cornerRadius = BearyCorners.single
        focusedBackgroundView.alpha = 0
        dashedBorderView.translatesAutoresizingMaskIntoConstraints = false
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.delegate = self
        textView.font = BearyDynamicType.smallBodyFont()
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: BearySpace.md, left: BearySpace.md, bottom: BearySpace.md, right: BearySpace.md)
        textView.textContainer.lineFragmentPadding = 0
        textView.isScrollEnabled = false
        textView.returnKeyType = .default
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = BearyDynamicType.smallBodyFont()
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.isUserInteractionEnabled = false
        boxView.translatesAutoresizingMaskIntoConstraints = false
        boxView.addSubview(focusedBackgroundView)
        boxView.addSubview(dashedBorderView)
        boxView.addSubview(textView)
        boxView.addSubview(placeholderLabel)
        let heightConstraint = textView.heightAnchor.constraint(equalToConstant: Self.minTextHeight)
        heightConstraint.isActive = true
        textViewHeightConstraint = heightConstraint
        NSLayoutConstraint.activate([
            focusedBackgroundView.topAnchor.constraint(equalTo: boxView.topAnchor),
            focusedBackgroundView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            focusedBackgroundView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            focusedBackgroundView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            dashedBorderView.topAnchor.constraint(equalTo: boxView.topAnchor),
            dashedBorderView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            dashedBorderView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            dashedBorderView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            textView.topAnchor.constraint(equalTo: boxView.topAnchor),
            textView.leadingAnchor.constraint(equalTo: boxView.leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: boxView.trailingAnchor),
            textView.bottomAnchor.constraint(equalTo: boxView.bottomAnchor),
            placeholderLabel.leadingAnchor.constraint(equalTo: boxView.leadingAnchor, constant: 12),
            placeholderLabel.topAnchor.constraint(equalTo: boxView.topAnchor, constant: 12),
            placeholderLabel.trailingAnchor.constraint(lessThanOrEqualTo: boxView.trailingAnchor, constant: -12),
        ])

        chipsScrollView.translatesAutoresizingMaskIntoConstraints = false
        chipsScrollView.showsHorizontalScrollIndicator = false
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsStack.axis = .horizontal
        chipsStack.spacing = BearySpace.sm
        chipsStack.alignment = .center
        chipsScrollView.addSubview(chipsStack)
        NSLayoutConstraint.activate([
            chipsStack.topAnchor.constraint(equalTo: chipsScrollView.topAnchor),
            chipsStack.leadingAnchor.constraint(equalTo: chipsScrollView.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsScrollView.trailingAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsScrollView.bottomAnchor),
            chipsStack.heightAnchor.constraint(equalToConstant: 48),
        ])
        chipsScrollView.isHidden = true

        // 2026-12-06 Li 定：发布钮改图标（icon_send 纸飞机，跟 #3061 评论
        // 发送钮同一个），默认不显示；有字才在输入框右侧出现、挤占输入框，
        // 字删光即消失、输入框恢复满宽（搜索框清空钮同款做法）。
        // 顶行横栈：输入框伸缩、发布钮定宽；UIStackView 会把 isHidden 的
        // 子视图移出布局，输入框自动占满整行。钮框 44×48（图标 24 居中），
        // 底对齐（2026-12-06 22:32 Li 定，Threads 回复框同款）：图标中心
        // 落在末行文字附近，输入框长高时钮贴着底边走，不跟着跑。
        publishButton.translatesAutoresizingMaskIntoConstraints = false
        publishButton.setImage(BearyFeedIconCache.image(named: "icon_send", pointSize: 24), for: .normal)
        publishButton.tintColor = BearyColors.ink
        publishButton.accessibilityLabel = NSLocalizedString("timeline.composer.publish", comment: "")
        publishButton.addTarget(self, action: #selector(didTapPublish), for: .touchUpInside)
        publishButton.bearyAddPressFeedback()
        publishButton.isHidden = true
        let topRow = UIStackView(arrangedSubviews: [boxView, publishButton])
        topRow.translatesAutoresizingMaskIntoConstraints = false
        topRow.axis = .horizontal
        topRow.spacing = BearySpace.sm
        topRow.alignment = .bottom
        NSLayoutConstraint.activate([
            publishButton.widthAnchor.constraint(equalToConstant: 44),
            publishButton.heightAnchor.constraint(equalToConstant: Self.minTextHeight),
        ])
        updatePublishButton()

        let stack = UIStackView(arrangedSubviews: [topRow, chipsScrollView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        updatePlaceholder()
    }

    // MARK: - 选中日同步（VC 调）

    /// 选中日变化时同步提示语与可写态（未来日锁住写不了）；日期行已删，
    /// 日期只在当日面板组头出现。
    func updateDay(selectedDayKey: String?, hasEntries: Bool, isFuture: Bool) {
        self.selectedDayKey = selectedDayKey
        self.dayHasEntries = hasEntries
        self.isFutureDay = isFuture
        textView.isEditable = !isFuture
        if isFuture {
            textView.resignFirstResponder()
        }
        updatePlaceholder()
    }

    private func parsedSelectedDay() -> (year: Int, month: Int, day: Int)? {
        guard let key = selectedDayKey else { return nil }
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        return (year, month, day)
    }

    /// 提示语随那天变：未来日锁住；那天已有日记提示再补一笔；今天没写
    /// 「今天还没写日记哦」；过去某天没写「这天还没写，补一篇日记？」。
    private func updatePlaceholder() {
        if isFutureDay {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_future", comment: "")
        } else if dayHasEntries {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_add", comment: "")
        } else if let today = BearyBeijingDay.todayComponents(),
                  let day = parsedSelectedDay(),
                  today.year == day.year && today.month == day.month && today.day == day.day {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_empty_today", comment: "")
        } else {
            placeholderLabel.text = NSLocalizedString("timeline.composer.placeholder_empty_day", comment: "")
        }
        placeholderLabel.isHidden = !textView.text.isEmpty
    }

    // MARK: - 发布

    /// 有可发布内容（字／图）：显隐发布钮的依据，与发布在途无关——
    /// 发布中文字仍在，钮留着（灰色、点按由 canPublish 守门）。
    private var hasPublishableContent: Bool {
        if !textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
        return !imageItems.isEmpty
    }

    private var canPublish: Bool {
        if isPublishing { return false }
        return hasPublishableContent
    }

    private func updatePublishButton() {
        let enabled = canPublish
        publishButton.isEnabled = enabled
        // 图标钮：平时墨色，发布在途灰色（点按由 canPublish 守门）。
        publishButton.tintColor = enabled ? BearyColors.ink : BearyColors.gray
        // 2026-12-06 Li 定：发布钮默认不显示；有内容（字／图）才在输入框
        // 右侧出现、挤占输入框，内容清空即消失、输入框恢复满宽。UIStackView
        // 把 isHidden 的子视图移出布局，与 #3061 评论发送钮同款。
        let shouldShow = hasPublishableContent
        guard publishButton.isHidden == shouldShow else { return }
        publishButton.isHidden = !shouldShow
        // HIG：减弱动效开启时不做位置过渡，直接落位（本文件多处同款口径）。
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.micro, animations: {
            self.layoutIfNeeded()
        }) { [weak self] _ in
            self?.updateTextViewHeight()
            self?.onHeightChanged?()
        }
        // 布局已在动画块里跑完，输入框已是新宽，先同步量一次高
        // （多行文字收窄后可能多折一行），动画收尾再量一次。
        updateTextViewHeight()
    }

    @objc private func didTapPublish() {
        guard canPublish else { return }
        let text = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = BearyInlineComposerDraft(
            text: text,
            images: imageItems.map { BearyPublishImage(localFile: $0.localFile, serverKey: nil, liveVideoKey: nil, liveVideoFile: nil, liveVideoData: nil) },
            imageLocalFiles: imageItems.map { $0.localFile },
            quoteId: selectedQuote?.id,
            tags: selectedTags,
            location: selectedLocation
        )
        isPublishing = true
        onPublish?(draft)
    }

    /// 发布成功后 VC 调：清空全部内容，恢复闲置态。
    func reset() {
        textView.text = ""
        imageItems = []
        gifKeys = []
        selectedLocation = nil
        selectedTags = []
        selectedQuote = nil
        isPublishing = false
        textView.resignFirstResponder()
        focusedBackgroundView.alpha = 0
        rebuildChips()
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
        onHeightChanged?()
    }

    // MARK: - UITextViewDelegate

    func textViewShouldBeginEditing(_ textView: UITextView) -> Bool {
        // 游客点速写器走登录页（不进输入态）。
        if SessionManager.shared.currentUser == nil {
            onRequireLogin?()
            return false
        }
        return true
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        composerFocused = true
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            self.focusedBackgroundView.alpha = 1
        })
        onFocusChanged?(true)
        onHeightChanged?()
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        composerFocused = false
        // 发布钮显隐由内容驱动（updatePublishButton），失焦不另行收起。
        UIView.animate(withDuration: BearyMotion.micro, animations: {
            self.focusedBackgroundView.alpha = 0
        })
        onFocusChanged?(false)
        onHeightChanged?()
    }

    func textViewDidChange(_ textView: UITextView) {
        updatePlaceholder()
        updatePublishButton()
        updateTextViewHeight()
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // 粘贴图片拦截（同 #2090 口径）："图片请用图片按钮添加"。
        // 图片粘贴以附件字符 U+FFFC 进来；纯文字粘贴不受影响。
        if text.contains("\u{FFFC}") {
            onToast?(NSLocalizedString("composer.paste_image_use_button", comment: ""))
            return false
        }
        return true
    }

    private func updateTextViewHeight() {
        guard textView.bounds.width > 0 else { return }
        textView.isScrollEnabled = false
        let fitting = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude))
        let target = min(max(fitting.height, Self.minTextHeight), Self.maxTextHeight)
        textView.isScrollEnabled = fitting.height > Self.maxTextHeight
        guard let constraint = textViewHeightConstraint, abs(constraint.constant - target) > 0.5 else { return }
        constraint.constant = target
        onHeightChanged?()
    }

    private func insertTextAtCursor(_ text: String) {
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.insertText(text)
    }


    // MARK: - chips 行

    private func rebuildChips() {
        for view in chipsStack.arrangedSubviews {
            chipsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        for (index, item) in imageItems.enumerated() {
            chipsStack.addArrangedSubview(makeImageChip(item: item, index: index))
        }
        if let location = selectedLocation, !(location.name ?? "").isEmpty {
            chipsStack.addArrangedSubview(makeTextChip(title: location.name ?? "", action: #selector(didTapClearLocationChip)))
        }
        for (index, tag) in selectedTags.enumerated() {
            let chip = makeTextChip(title: "#\(tag)", action: #selector(didTapRemoveTagChip(_:)))
            chip.tag = index
            chipsStack.addArrangedSubview(chip)
        }
        if let quote = selectedQuote {
            let title = (quote.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let label = title.isEmpty ? NSLocalizedString("timeline.quote.quoted", comment: "") : String(format: NSLocalizedString("timeline.quote.with_title", comment: ""), title)
            chipsStack.addArrangedSubview(makeTextChip(title: label, action: #selector(didTapClearQuoteChip)))
        }
        chipsScrollView.isHidden = chipsStack.arrangedSubviews.isEmpty
    }

    private func makeImageChip(item: (localFile: String, image: UIImage), index: Int) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        let imageView = UIImageView(image: item.image)
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = 8
        container.addSubview(imageView)
        let deleteButton = UIButton(type: .system)
        let deleteButtonHeight: CGFloat = 20
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 12), for: .normal)
        deleteButton.tintColor = BearyColors.gray
        deleteButton.backgroundColor = BearyColors.surface1
        deleteButton.layer.cornerRadius = deleteButtonHeight / 2
        deleteButton.accessibilityLabel = NSLocalizedString("timeline.image.delete", comment: "")
        deleteButton.tag = index
        deleteButton.addTarget(self, action: #selector(didTapRemoveImageChip(_:)), for: .touchUpInside)
        container.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 48),
            container.heightAnchor.constraint(equalToConstant: 48),
            imageView.topAnchor.constraint(equalTo: container.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 20),
            deleteButton.heightAnchor.constraint(equalToConstant: deleteButtonHeight),
            deleteButton.topAnchor.constraint(equalTo: container.topAnchor, constant: -4),
            deleteButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: 4),
        ])
        return container
    }

    private func makeTextChip(title: String, action: Selector) -> UIButton {
        let chip = UIButton(type: .system)
        chip.translatesAutoresizingMaskIntoConstraints = false
        chip.setTitle(String(format: NSLocalizedString("timeline.chip.title_format", comment: ""), title), for: .normal)
        chip.titleLabel?.font = BearyDynamicType.secondaryFont()
        chip.titleLabel?.adjustsFontForContentSizeCategory = true
        chip.setTitleColor(BearyColors.ink, for: .normal)
        chip.backgroundColor = BearyColors.surface2
        chip.layer.cornerRadius = BearyCorners.single
        chip.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10) // beary-lint: allow
        chip.addTarget(self, action: action, for: .touchUpInside)
        NSLayoutConstraint.activate([
            chip.heightAnchor.constraint(equalToConstant: 24),
        ])
        return chip
    }

    @objc private func didTapRemoveImageChip(_ sender: UIButton) {
        guard sender.tag < imageItems.count else { return }
        imageItems.remove(at: sender.tag)
        rebuildChips()
        updatePublishButton()
        onHeightChanged?()
    }

    @objc private func didTapClearLocationChip() {
        selectedLocation = nil
        rebuildChips()
        onHeightChanged?()
    }

    @objc private func didTapRemoveTagChip(_ sender: UIButton) {
        guard sender.tag < selectedTags.count else { return }
        selectedTags.remove(at: sender.tag)
        rebuildChips()
        onHeightChanged?()
    }


    @objc private func didTapClearQuoteChip() {
        selectedQuote = nil
        rebuildChips()
        onHeightChanged?()
    }
}

