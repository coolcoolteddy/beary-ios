import UIKit

/// 写作热力图模块：圆点阵（2026-12-04 Li 定：方格改圆点）。
///
/// 布局：列 = 周（最左为窗口首周的周首日，最右为本周）、行 = 周首日起的 7 天
///（地区首日：跟随系统地区，语言行「中国大陆」固定周一）；
/// 今天在最右列，未来的点不画、不可点。颜色墨色五档（0 篇为空点，
/// 1 / 2 / 3 / 4+ 篇逐档加深）；月份名在点阵上方、标题行右侧“少 → 多”
/// 图例（圆点）；模块内不写篇数/天数/连续天。
/// 圆点 16pt 固定：27 周总宽 536pt，超出卡宽时点阵区横向滚
///（月份名跟随圆点一起滚，图例固定在标题行不动）；
/// 首次露最近几周（含今天在最右列），往左滑看更早的周。
/// 模块本身 surface1 底、无描边，与同页其他模块（写作统计等）统一。
///
/// HorizonCalendar 核实结论（2026-11-06，见 PR 描述）：该库按月分块布局，
/// 行高 = 列宽 × 纵横比（下限 0.5，见其 FrameProvider.daySize），27 周会排成
/// 约 30 行、700pt+ 高的纵向日历，做不成横向长条，故本格用
/// UIKit 自画，不引入 HorizonCalendar 依赖。
/// 点阵无障碍容器（展示审计 G12-M20）：整块点阵对外只暴露这一个无障碍元素；
/// 双击打开当前周（转子所指周，未用转子时为本周）的第一天。
private final class BearyHeatmapGridView: UIView {
    var onActivate: (() -> Void)?
    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

final class BearyHeatmapView: UIView {

    /// 周数上限（列数）与每周天数（行数），27 列 × 7 行。
    /// 实际列数见 visibleWeeks：只显示有数据的范围，最少 12 周（不足向前补），
    /// 最多 27 周（早于 27 周前的数据只看最近 27 周）。
    static let weeks = 27
    /// 窗口最少周数。
    static let minWeeks = 12
    static let daysPerWeek = 7
    /// 圆点边长（固定，不随屏宽变）与圆点间距（横向与纵向同值）。
    /// 16pt 圆点＋4pt 间距：27 周总宽 536pt，393pt 屏上可见约 329pt，
    /// 超出部分在点阵区内横向滑动看（月份名跟随圆点一起滚）。
    private static let cellSize: CGFloat = 16
    /// 圆点间距（横向与纵向同值）。
    private static let gap: CGFloat = 4
    /// 月份名行高与格区间距。
    private static let monthRowHeight: CGFloat = 16
    private static let monthGridGap: CGFloat = 4
    /// 图例圆点边长。
    private static let legendSwatch: CGFloat = 10

    /// 点某天：传北京日 key（yyyy-MM-dd），容器接线到时间线该日。
    var onSelectDay: ((String) -> Void)?

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.sectionTitleFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.text = NSLocalizedString("profile.heatmap.title", comment: "")
        return label
    }()

    /// 点阵区横向滚动：月份名＋189 个圆点都在滚动内容里；
    /// 图例在点阵区外（标题行右侧），固定不动。卡片外宽不变，只点阵区内部滚。
    private let gridScrollView = UIScrollView()
    private let gridArea = BearyHeatmapGridView()
    private var gridAreaHeightConstraint: NSLayoutConstraint?
    /// 点阵区内容宽（随 visibleWeeks 变）：gridArea 在滚动视图里的定宽。
    private var gridAreaWidthConstraint: NSLayoutConstraint?
    /// 首次布局时把滚动位置放到最右端（最近几周，含今天）；
    /// 只设一次，之后不干预用户滚过的位置（旋转／字号变化也不拉回）。
    private var hasSetInitialContentOffset = false
    private var monthLabels: [UILabel] = []
    private var dayButtons: [UIButton] = []
    /// 与 dayButtons 一一对应：该点的北京日 key；未来格为空串（按钮隐藏、不可点）。
    private var buttonDayKeys: [String] = []
    /// 当前窗口实际列数（configure 按有数据的范围算出，最少 12、最多 27；
    /// layoutSubviews 与转子都按它排，setup 预建的 27 列是容量上限）。
    private var visibleWeeks = BearyHeatmapView.weeks
    /// layoutSubviews 算出的圆点直径（点按最近中心命中时算 pitch 用）。
    private var gridCellSize: CGFloat = 0
    /// configure 记下的窗口起点（周首日）与当日，供转子周摘要与月份名复用。
    private var lastWindowStart: (year: Int, month: Int, day: Int)?
    private var lastWindowStartNumber: Int = 0
    private var lastDayCounts: [String: Int] = [:]
    private var lastTodayNumber: Int = 0
    /// 转子当前所指周（列号）；未用转子时为 nil，摘要默认取本周（末列）。
    private var rotorWeek: Int?
    /// 读屏日期格式器（跟 App 语言；语言切换后 configure 重建）。
    private var shortDateFormatter = BearyHeatmapView.makeDateFormatter(template: "MMMd")
    private var monthFormatter = BearyHeatmapView.makeDateFormatter(template: "MMM")

    private let legendStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 3
        stack.alignment = .center
        return stack
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { return nil }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true

        addSubview(titleLabel)
        gridScrollView.translatesAutoresizingMaskIntoConstraints = false
        // 横向滚动配置：不显示滚动条（右缘被截断的圆点本身就是可滑的信号），
        // 方向锁定防斜滑；点按立即反馈，不等滚动判定就下发触摸，
        // 拖动起手后滚动视图照常取消按钮触摸（圆点无 highlighted 样式，无闪烁）。
        gridScrollView.showsHorizontalScrollIndicator = false
        gridScrollView.showsVerticalScrollIndicator = false
        gridScrollView.isDirectionalLockEnabled = true
        gridScrollView.delaysContentTouches = false
        addSubview(gridScrollView)
        gridArea.translatesAutoresizingMaskIntoConstraints = false
        gridScrollView.addSubview(gridArea)
        // 图例按内容宽靠右：不设优先级时标题 trailing 链会把图例 stack
        // 拉宽、内部列被 fill 拉开（「少」与圆点散开、「多」被角裁掉）。
        legendStack.setContentHuggingPriority(.required, for: .horizontal)
        legendStack.setContentCompressionResistancePriority(.required, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        addSubview(legendStack)

        // 月份名（每列首日换月时一个，最多 7 个，位置在 layoutSubviews 里按列算）。
        for _ in 0..<8 {
            let label = UILabel()
            label.font = BearyDynamicType.captionFont()
            label.adjustsFontForContentSizeCategory = true
            // 大字号下月份名（30pt 宽框）可能溢出：允许缩到 0.8 倍兜底。
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.8
            label.textColor = BearyColors.gray
            label.isHidden = true
            gridArea.addSubview(label)
            monthLabels.append(label)
        }
        // 189 个圆点按钮一次建好复用（27 列容量，窗口缩小时多余列藏起；圆形、无文字），逐次 configure 只改
        // 颜色、显隐与无障碍文案，不重建视图。圆角在 layoutSubviews 里按直径一半算。
        for _ in 0..<(Self.weeks * Self.daysPerWeek) {
            let button = UIButton(type: .custom)
            button.clipsToBounds = true
            button.addTarget(self, action: #selector(dayButtonTapped(_:)), for: .touchUpInside)
            // 展示审计 G12-M20：圆点按钮不进读屏——整块点阵只暴露 gridArea 一个
            // 无障碍元素，读屏用户不用逐个滑过 189 个 10pt 格；按钮只接视觉点按。
            button.isAccessibilityElement = false
            dayButtons.append(button)
            buttonDayKeys.append("")
            gridArea.addSubview(button)
        }
        // 点按按最近圆点中心命中：圆点直径 16pt，手指点不准，落在点间
        // 缝隙也算最近那点；手势只接点阵上的轻点。读屏激活走 gridArea 的
        // accessibilityActivate（打开当前周的第一天），不经过按钮。
        let gridTap = UITapGestureRecognizer(target: self, action: #selector(gridTapped(_:)))
        gridArea.addGestureRecognizer(gridTap)
        // 展示审计 G12-M20：整块点阵对外只暴露一个无障碍元素（gridArea 本身），
        // 按周跳转走自定义转子（见 makeWeekRotor），双击打开当前周的第一天。
        gridArea.isAccessibilityElement = true
        gridArea.accessibilityTraits = .button
        gridArea.accessibilityLabel = NSLocalizedString("profile.heatmap.title", comment: "")
        gridArea.accessibilityCustomRotors = [makeWeekRotor()]
        gridArea.onActivate = { [weak self] in self?.openRotorWeekFirstDay() }
        // 图例：少 + 五档圆点（下标 0／1／2／3／4+ 篇）+ 多（标题行右侧）。
        let lessLabel = UILabel()
        lessLabel.font = BearyDynamicType.captionFont()
        lessLabel.adjustsFontForContentSizeCategory = true
        lessLabel.textColor = BearyColors.gray
        lessLabel.text = "少"
        legendStack.addArrangedSubview(lessLabel)
        for level in 0...4 {
            let column = UIStackView()
            column.translatesAutoresizingMaskIntoConstraints = false
            column.axis = .vertical
            column.alignment = .center
            column.spacing = BearySpace.xs
            let swatch = UIView()
            swatch.translatesAutoresizingMaskIntoConstraints = false
            swatch.backgroundColor = Self.color(forLevel: level)
            swatch.layer.cornerRadius = Self.legendSwatch / 2
            swatch.clipsToBounds = true
            NSLayoutConstraint.activate([
                swatch.widthAnchor.constraint(equalToConstant: Self.legendSwatch),
                swatch.heightAnchor.constraint(equalToConstant: Self.legendSwatch),
            ])
            column.addArrangedSubview(swatch)
            // 展示审计 G12-M21：五档只靠墨色透明度区分，图例下标每档篇数（4+ 档标 4+）。
            let countLabel = UILabel()
            countLabel.font = BearyDynamicType.captionFont()
            countLabel.adjustsFontForContentSizeCategory = true
            countLabel.textColor = BearyColors.gray
            countLabel.text = level == 4 ? "4+" : "\(level)"
            column.addArrangedSubview(countLabel)
            legendStack.addArrangedSubview(column)
        }
        let moreLabel = UILabel()
        moreLabel.font = BearyDynamicType.captionFont()
        moreLabel.adjustsFontForContentSizeCategory = true
        moreLabel.textColor = BearyColors.gray
        moreLabel.text = "多"
        legendStack.addArrangedSubview(moreLabel)

        // 点阵高是定值（月份行＋间距＋7 行圆点）：初始就给满，不等
        // layoutSubviews 才撑开，首帧卡高即定。
        let gridHeight = gridArea.heightAnchor.constraint(
            equalToConstant: Self.monthRowHeight + Self.monthGridGap
                + CGFloat(Self.daysPerWeek) * Self.cellSize
                + CGFloat(Self.daysPerWeek - 1) * Self.gap)
        gridAreaHeightConstraint = gridHeight
        let gridWidth = gridArea.widthAnchor.constraint(equalToConstant: 0)
        gridAreaWidthConstraint = gridWidth
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: legendStack.leadingAnchor, constant: -8),
            gridScrollView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            gridScrollView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            gridScrollView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            gridScrollView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            gridArea.topAnchor.constraint(equalTo: gridScrollView.topAnchor),
            gridArea.leadingAnchor.constraint(equalTo: gridScrollView.leadingAnchor),
            // 滚动区 frame 高＝点阵高：gridArea 在滚动内容里，它的高度
            // 只决定内容高，不系到 scrollView 上卡高就塌到只剩标题行、
            // 格子整块被裁（横滑改造时 gridArea.bottom 与卡脱钩所致）。
            gridScrollView.heightAnchor.constraint(equalTo: gridArea.heightAnchor),
            gridHeight,
            gridWidth,
            legendStack.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            legendStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
    }

    // MARK: - 数据

    /// 地区周首日（Calendar weekday 编号 1=周日…7=周六）：语言行「中国大陆」
    /// 固定周一，否则跟随系统地区（Calendar.current.firstWeekday），与周条／
    /// 月历同口径（v7 §五）。「今天」按哪篇时区算不归这里（时区总纲支范围）。
    private static func regionFirstWeekday() -> Int {
        if BearyAppLanguage.mode == .mainland { return 2 }
        return Calendar.current.firstWeekday
    }

    // MARK: - 读屏日期（展示审计 G12-L14）

    /// 跟 App 语言的 locale：跟随系统时走系统 locale，强制中文／英文时走对应 locale。
    private static func appLocale() -> Locale {
        switch BearyAppLanguage.mode {
        case .mainland: return Locale(identifier: "zh-Hans")
        case .english: return Locale(identifier: "en")
        case .system: return Locale.current
        }
    }

    /// 模板按 locale 展开的日期格式器（MMMd：中文「12月25日」／英文「Dec 25」；
    /// MMM：中文「12月」／英文「Dec」）。
    private static func makeDateFormatter(template: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = appLocale()
        if let format = DateFormatter.dateFormat(fromTemplate: template, options: 0, locale: formatter.locale) {
            formatter.dateFormat = format
        } else {
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
        }
        return formatter
    }

    /// 北京日（年／月／日）转 Date（正午，避开时区／夏令时边界），只供读屏日期格式化。
    private static func noonDate(year: Int, month: Int, day: Int) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return Calendar(identifier: .gregorian).date(from: components)
    }

    /// 本地化短日期（中文「12月25日」／英文「Dec 25」）。
    private func shortDateString(year: Int, month: Int, day: Int) -> String {
        guard let date = Self.noonDate(year: year, month: month, day: day) else { return "\(month)/\(day)" }
        return shortDateFormatter.string(from: date)
    }

    /// 本地化月份名（中文「12月」／英文「Dec」）。
    private func monthString(year: Int, month: Int, day: Int) -> String {
        guard let date = Self.noonDate(year: year, month: month, day: day) else { return "\(month)" }
        return monthFormatter.string(from: date)
    }

    /// 某天篇数的读屏文案（中文「3篇日记」／「无日记」，英文同口径）。
    private func countText(forCount count: Int) -> String {
        count == 0
            ? NSLocalizedString("profile.heatmap.no_entries", comment: "")
            : String(format: NSLocalizedString("profile.heatmap.day_count_format", comment: ""), count)
    }

    /// 全量按北京日计数（不设窗口）：供统计卡快照存按日计数，渲染时再按
    /// 窗口过滤；键与 counts(from:) 同款 dayKey。
    static func allDayCounts(from entries: [Entry]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let createdAt = entry.createdAt,
                  let key = BearyBeijingDay.dayKey(ofMs: createdAt) else { continue }
            counts[key, default: 0] += 1
        }
        return counts
    }

    /// 窗口内可见日记按北京日计数（createdAt 缺失的篇跳过，与 BearyEntrySyncStore.groupByDay 同口径）。
    /// 窗口外的篇先按北京日序号（纯算术，不建 Date/Calendar）滤掉，不换算日期、不入表。
    static func counts(from entries: [Entry], windowStartNumber: Int, windowEndNumber: Int) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let createdAt = entry.createdAt else { continue }
            let number = BearyBeijingDay.dayNumber(ofMs: createdAt)
            guard number >= windowStartNumber, number <= windowEndNumber,
                  let key = BearyBeijingDay.dayKey(ofMs: createdAt) else { continue }
            counts[key, default: 0] += 1
        }
        return counts
    }

    /// 墨色五档：0 篇为空点（surface2，与 surface1 卡底以微明度区分），1 / 2 / 3 / 4+ 篇逐档加深（墨色）。
    static func color(forLevel level: Int) -> UIColor {
        switch level {
        case 0: return BearyColors.surface2
        case 1: return BearyColors.alpha(BearyColors.ink, 0.3)
        case 2: return BearyColors.alpha(BearyColors.ink, 0.55)
        case 3: return BearyColors.alpha(BearyColors.ink, 0.8)
        default: return BearyColors.ink
        }
    }

    static func level(forCount count: Int) -> Int {
        switch count {
        case 0: return 0
        case 1: return 1
        case 2: return 2
        case 3: return 3
        default: return 4
        }
    }

    /// 按可见日记重算每点颜色与文案；visible 为空时调用方直接藏卡，不调这里。
    /// 窗口：终点仍为本周，起点取最早有数据的那一周；总周数不少于 12 周
    ///（不足向前补到 12 周），最多 27 周。首列是完整一周（即使其中几天在
    /// 账号首篇之前，也画 surface2 空点，不截掉）。
    func configure(entries: [Entry]) {
        configure(dayCounts: Self.allDayCounts(from: entries), earliestMs: entries.compactMap({ $0.createdAt }).min())
    }

    /// 快照渲染：按日计数与最早一篇时间戳直接画；窗口算法与 entries 路
    /// 同款（只查窗口内点的 key，窗口外的计数不画）。
    func configure(dayCounts: [String: Int], earliestMs: Int?) {
        guard let today = BearyBeijingDay.todayComponents(),
              let todayNumber = BearyBeijingDay.todayNumber(),
              let weekStart = BearyBeijingDay.weekStartOf(year: today.year, month: today.month, day: today.day, firstWeekday: Self.regionFirstWeekday()),
              let weekStartNumber = BearyBeijingDay.dayNumber(year: weekStart.0, month: weekStart.1, day: weekStart.2) else { return }
        // 最早有数据的那一周：最早一篇的北京日所在周的周首日；无 dated 篇时
        // 回落到 12 周窗口。
        var visibleWeeks = Self.minWeeks
        if let earliestMs = earliestMs,
           let earliest = BearyBeijingDay.components(ofMs: earliestMs),
           let earliestWeekStart = BearyBeijingDay.weekStartOf(year: earliest.year, month: earliest.month, day: earliest.day, firstWeekday: Self.regionFirstWeekday()),
           let earliestWeekStartNumber = BearyBeijingDay.dayNumber(year: earliestWeekStart.0, month: earliestWeekStart.1, day: earliestWeekStart.2) {
            let spanWeeks = (weekStartNumber - earliestWeekStartNumber) / Self.daysPerWeek + 1
            visibleWeeks = min(Self.weeks, max(Self.minWeeks, spanWeeks))
        }
        self.visibleWeeks = visibleWeeks
        guard let windowStart = BearyBeijingDay.shifted(year: weekStart.0, month: weekStart.1, day: weekStart.2, byDays: -(visibleWeeks - 1) * Self.daysPerWeek) else { return }
        // 展示审计 G12-M20／L14：记下窗口起点与当日，供转子周摘要与月份名复用；
        // 语言切换后格式器重建（跟 App 语言），转子回到本周。
        lastWindowStart = (windowStart.0, windowStart.1, windowStart.2)
        lastWindowStartNumber = weekStartNumber - (visibleWeeks - 1) * Self.daysPerWeek
        lastDayCounts = dayCounts
        lastTodayNumber = todayNumber
        rotorWeek = nil
        shortDateFormatter = Self.makeDateFormatter(template: "MMMd")
        monthFormatter = Self.makeDateFormatter(template: "MMM")
        for col in 0..<Self.weeks {
            for row in 0..<Self.daysPerWeek {
                let index = col * Self.daysPerWeek + row
                let button = dayButtons[index]
                guard col < visibleWeeks else {
                    // 窗口外的列不画、不可点（列数缩小时多余的预建格藏起）。
                    button.isHidden = true
                    buttonDayKeys[index] = ""
                    continue
                }
                guard let cell = BearyBeijingDay.shifted(year: windowStart.0, month: windowStart.1, day: windowStart.2, byDays: col * 7 + row),
                      let cellNumber = BearyBeijingDay.dayNumber(year: cell.0, month: cell.1, day: cell.2) else { continue }
                if cellNumber > todayNumber {
                    // 未来的点不画、不可点。
                    button.isHidden = true
                    buttonDayKeys[index] = ""
                    continue
                }
                button.isHidden = false
                let key = BearyBeijingDay.dayKey(year: cell.0, month: cell.1, day: cell.2)
                let count = dayCounts[key] ?? 0
                button.backgroundColor = Self.color(forLevel: Self.level(forCount: count))
                // 展示审计 G12-L14：读屏文案跟 App 语言的 DateFormatter 生成，
                // 英文语言下不再读中文月／日。
                button.accessibilityLabel = String(
                    format: NSLocalizedString("profile.heatmap.day_label_format", comment: ""),
                    shortDateString(year: cell.0, month: cell.1, day: cell.2), countText(forCount: count))
                buttonDayKeys[index] = key
            }
        }
        updateGridAccessibilityLabel()
        setNeedsLayout()
    }

    // MARK: - 布局与点按

    override func layoutSubviews() {
        super.layoutSubviews()
        let areaWidth = bounds.width - 28
        guard areaWidth > 0 else { return }
        // 圆点固定 16pt，不随屏宽算；内容总宽 536pt（27 周），
        // 393pt 屏上可见约 329pt，超出部分横向滚。
        let cell = Self.cellSize
        gridCellSize = cell
        let contentWidth = CGFloat(visibleWeeks) * cell + CGFloat(visibleWeeks - 1) * Self.gap
        let gridHeight = Self.monthRowHeight + Self.monthGridGap + CGFloat(Self.daysPerWeek) * cell + CGFloat(Self.daysPerWeek - 1) * Self.gap
        if gridAreaHeightConstraint?.constant != gridHeight {
            gridAreaHeightConstraint?.constant = gridHeight
        }
        if gridAreaWidthConstraint?.constant != contentWidth {
            gridAreaWidthConstraint?.constant = contentWidth
        }
        let contentSize = CGSize(width: contentWidth, height: gridHeight)
        if gridScrollView.contentSize != contentSize {
            gridScrollView.contentSize = contentSize
        }
        if !hasSetInitialContentOffset {
            hasSetInitialContentOffset = true
            // 首次只露最近几周（含今天在最右列），往左滑看更早的周。
            // 视口宽直接按自身 bounds 算（滚动视图左右各 16）：layoutSubviews
            // 里自身 bounds 已定，子视图的 frame 此时还未必排好。
            let viewportWidth = bounds.width - 32
            gridScrollView.contentOffset = CGPoint(x: max(0, contentWidth - viewportWidth), y: 0)
        }
        let gridX: CGFloat = 0
        let gridTop = Self.monthRowHeight + Self.monthGridGap
        guard let today = BearyBeijingDay.todayComponents(),
              let weekStart = BearyBeijingDay.weekStartOf(year: today.year, month: today.month, day: today.day, firstWeekday: Self.regionFirstWeekday()),
              let windowStart = BearyBeijingDay.shifted(year: weekStart.0, month: weekStart.1, day: weekStart.2, byDays: -(visibleWeeks - 1) * Self.daysPerWeek) else { return }
        // 月份名：每列首日换月时一个，标在该列 x 上；超出右缘的不标（不裁字）。
        var monthLabelIndex = 0
        var previousMonth: Int?
        for col in 0..<visibleWeeks {
            guard let cellDate = BearyBeijingDay.shifted(year: windowStart.0, month: windowStart.1, day: windowStart.2, byDays: col * 7) else { continue }
            if previousMonth == cellDate.1 { continue }
            previousMonth = cellDate.1
            let x = gridX + CGFloat(col) * (cell + Self.gap)
            if x + 30 > contentWidth { continue }
            guard monthLabelIndex < monthLabels.count else { continue }
            let label = monthLabels[monthLabelIndex]
            monthLabelIndex += 1
            label.isHidden = false
            // 展示审计 G12-L14：月份名跟 App 语言的 DateFormatter 生成。
            label.text = monthString(year: cellDate.0, month: cellDate.1, day: cellDate.2)
            label.frame = CGRect(x: x, y: 0, width: 30, height: Self.monthRowHeight)
        }
        for i in monthLabelIndex..<monthLabels.count {
            monthLabels[i].isHidden = true
        }
        // 圆点：行高 = 点直径，逐行对齐；圆角取直径一半。
        for row in 0..<Self.daysPerWeek {
            let y = gridTop + CGFloat(row) * (cell + Self.gap)
            for col in 0..<visibleWeeks {
                let button = dayButtons[col * Self.daysPerWeek + row]
                button.frame = CGRect(x: gridX + CGFloat(col) * (cell + Self.gap), y: y, width: cell, height: cell)
                button.layer.cornerRadius = cell / 2
            }
        }
    }

    @objc private func dayButtonTapped(_ sender: UIButton) {
        guard let index = dayButtons.firstIndex(of: sender) else { return }
        selectDay(at: index)
    }

    /// 点阵轻点：取离触点最近的可见圆点中心。阈值 0.75 个 pitch：点阵内任意点
    /// 到最近中心的距离上限是半条对角线（≈0.71 pitch），阈值刚好盖住整个
    /// 点阵、再带一点点 fat-finger 余量；点到月份名区的按压离各点
    /// 中心都超过阈值，不触发。触点按滚动内容坐标算（location(in:) 已含
    /// contentOffset），与圆点 frame 同一坐标系。
    @objc private func gridTapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: gridArea)
        let pitch = gridCellSize + Self.gap
        guard pitch > 0 else { return }
        var bestIndex: Int?
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for (index, button) in dayButtons.enumerated() {
            guard !button.isHidden, !buttonDayKeys[index].isEmpty else { continue }
            let dx = point.x - button.frame.midX
            let dy = point.y - button.frame.midY
            let distance = dx * dx + dy * dy
            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
            }
        }
        guard let index = bestIndex,
              bestDistance <= (0.75 * pitch) * (0.75 * pitch) else { return }
        selectDay(at: index)
    }

    private func selectDay(at index: Int) {
        guard index < buttonDayKeys.count else { return }
        let key = buttonDayKeys[index]
        guard !key.isEmpty else { return }
        onSelectDay?(key)
    }

    /// VoiceOver 转子“周”：双指旋转切到“周”后上下滑，逐周跳到每周首日；
    /// 焦点落在点阵容器（gridArea）上，读出该周的日期范围与篇数（见 weekSummary），
    /// 不用逐个滑过 189 个格。
    private func makeWeekRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: NSLocalizedString("profile.heatmap.week_rotor", comment: "")) { [weak self] predicate in
            guard let self else { return nil }
            // 当前所指周；转子刚打开尚无当前项时，按方向从一端起跳。
            let currentWeek = rotorWeek ?? (predicate.searchDirection == .next ? -1 : visibleWeeks)
            let targetWeek: Int
            switch predicate.searchDirection {
            case .next: targetWeek = currentWeek + 1
            case .previous: targetWeek = currentWeek - 1
            @unknown default: return nil
            }
            guard (0..<visibleWeeks).contains(targetWeek) else { return nil }
            rotorWeek = targetWeek
            updateGridAccessibilityLabel()
            return UIAccessibilityCustomRotorItemResult(targetElement: gridArea, targetRange: nil)
        }
    }

    /// 点阵容器的读屏文案：当前周（转子所指周，未用转子时为本周）的日期范围与篇数。
    private func updateGridAccessibilityLabel() {
        gridArea.accessibilityLabel = weekSummary(week: rotorWeek ?? (visibleWeeks - 1))
    }

    /// 某一周的读屏摘要（中文「第 3 周，12月1日至12月7日，5篇日记」，英文同口径）；
    /// 周末超过今天的按今天截断。
    private func weekSummary(week: Int) -> String {
        guard let windowStart = lastWindowStart,
              let start = BearyBeijingDay.shifted(year: windowStart.0, month: windowStart.1, day: windowStart.2, byDays: week * Self.daysPerWeek) else {
            return NSLocalizedString("profile.heatmap.title", comment: "")
        }
        let weekStartNumber = lastWindowStartNumber + week * Self.daysPerWeek
        let endOffset = max(0, min(Self.daysPerWeek - 1, lastTodayNumber - weekStartNumber))
        let end = BearyBeijingDay.shifted(year: start.0, month: start.1, day: start.2, byDays: endOffset) ?? start
        var total = 0
        for offset in 0...endOffset {
            guard let cell = BearyBeijingDay.shifted(year: start.0, month: start.1, day: start.2, byDays: offset) else { continue }
            total += lastDayCounts[BearyBeijingDay.dayKey(year: cell.0, month: cell.1, day: cell.2)] ?? 0
        }
        return String(
            format: NSLocalizedString("profile.heatmap.week_summary_format", comment: ""),
            week + 1,
            shortDateString(year: start.0, month: start.1, day: start.2),
            shortDateString(year: end.0, month: end.1, day: end.2),
            countText(forCount: total))
    }

    /// 读屏激活点阵：打开当前周（转子所指周，未用转子时为本周）的第一天。
    private func openRotorWeekFirstDay() {
        guard let windowStart = lastWindowStart else { return }
        let week = rotorWeek ?? (visibleWeeks - 1)
        guard let firstDay = BearyBeijingDay.shifted(year: windowStart.0, month: windowStart.1, day: windowStart.2, byDays: week * Self.daysPerWeek) else { return }
        onSelectDay?(BearyBeijingDay.dayKey(year: firstDay.0, month: firstDay.1, day: firstDay.2))
    }
}
