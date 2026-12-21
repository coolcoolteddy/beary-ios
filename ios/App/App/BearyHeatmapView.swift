import UIKit

/// 写作热力模块：手绘铅笔／蜡笔感点阵（2026-12-13 Li 定版预览；
/// 2026-12-14 Li 再定：样式照现行 App 版，只改显示范围与铺满）。
///
/// 范围：首篇所在月 → 当前月，首篇之前的空月不画；超过 12 个月只显
/// 近 12 个月，跨年月份标年份。组件高度恒定，月数少时点放大、行距
/// 拉开在区域内尽量铺满：单月 8 列大点、行数按已过天数收高，2–5 个月每月
/// 16 列 × 2 排，6 个月起每月一行 31 列。零篇时整块静水涟漪、无文字。
/// 点大小＝当天篇数（0 篇淡小点，1／2／3／4+ 篇逐档变大），连写的日子
/// 同排以手绘细线相连（跨月、跨排不连线），今天橙色手绘圈。
/// 未来日与无效日（2 月 30 日等）不画。
/// 笔触：点为确定性微抖闭合路径（种子按日期固定，形状不跳），铅笔
/// 主层 alpha 不满，蜡笔内层 clip 在主层内缩放错位叠加；连线微抖
/// 折线圆头；橙圈主副双层微抖。不是墨迹质感。
/// 标题行右侧显示范围内篇数与最长连写；卡片 surface1 底、圆角 12、
/// 标题 15 bold，与写作统计同款。点按按格归位打开时间线该日；
/// 读屏整块一个元素、按月转子。
private final class BearyHeatmapCanvasView: UIView {
    var onActivate: (() -> Void)?
    var onDraw: ((CGContext, CGRect) -> Void)?
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        onDraw?(context, rect)
    }
    override func accessibilityActivate() -> Bool {
        onActivate?()
        return true
    }
}

final class BearyHeatmapView: UIView {

    /// 旧周窗口常量保留：年度回顾小热力等仍引用周口径。
    static let weeks = 27
    static let minWeeks = 12
    static let daysPerWeek = 7
    /// 显示月数上限；画布高按月数自适应（Li 2026-12-16：下部不空），
    /// 12 月仍为旧高 220。
    private static let maxMonths = 12

    /// 单月实际行数（Li 2026-12-17 定版）：8 列、未来日不画，行数按已过
    /// 天数收（12 月 17 日=3 行），行距恒 36。configure 时算好缓存，
    /// 算高/geometry/点按/字号回调共用同一值，不现取日期（防跨零点错位）。
    /// 零篇涟漪态恒 4 行铺满，不读今日。
    private var singleMonthRows = 4

    /// 自适应画布高（三方合版）：1 月月份名行 24＋实际行数×36；2–5 月每行
    /// 20、无日期轴不预留；6–12 月含日期轴，行距 19→17 平滑收。零篇
    /// 涟漪态同单月满行高。UI 审查二轮第 28 项：轴高/单月名行高按字号动态算，
    /// 画布高把超出默认值的部分补上，点阵行距不被大字号挤压；默认不变。
    private func adaptiveCanvasHeight(monthCount: Int) -> CGFloat {
        switch monthCount {
        case ...1: return singleLabelHeight + CGFloat(monthCount == 1 ? singleMonthRows : 4) * 36
        case 2...5: return CGFloat(monthCount) * 40
        default: return 40 + CGFloat(monthCount) * 15 + max(0, axisHeight - 16)
        }
    }
    /// 底部日期轴高：最小 16，caption 行高 + 2 更大时随字长。
    private var axisHeight: CGFloat {
        max(16, BearyDynamicType.captionFont().lineHeight.rounded(.up) + 2)
    }
    /// 单月档月份名行高：最小 24，caption 行高 + 8 更大时随字长。
    private var singleLabelHeight: CGFloat {
        max(24, BearyDynamicType.captionFont().lineHeight.rounded(.up) + 8)
    }

    private struct MonthRef: Equatable {
        var year: Int
        var month: Int
    }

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

    private let summaryLabel: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .right
        return label
    }()

    /// 图例（5D）：少 → 多，点大小/透明度与画布点同档；零篇态藏起。
    private let legendStack: UIStackView = {
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = BearySpace.sm
        return stack
    }()
    private var legendHeightConstraint: NSLayoutConstraint?

    private let canvas = BearyHeatmapCanvasView()
    private var dayCounts: [String: Int] = [:]
    /// 显示月份（首篇月 → 当前月，至多近 12 个月）；空数组＝零篇涟漪态。
    private var monthsList: [MonthRef] = []
    private var todayYear = 0
    private var todayMonth = 0
    private var todayDay = 0
    /// 转子当前所指月下标；未用转子时为 nil，摘要默认取当前月。
    private var rotorIndex: Int?
    /// 入场连线描画进度（1＝画满）；只在模块入场时从 0 描一次。
    private var lineProgress: CGFloat = 1
    private var lineDisplayLink: CADisplayLink?
    private var lineAnimationStart: CFTimeInterval = 0
    /// 画布高约束：按月数自适应（见 adaptiveCanvasHeight），下部不留空。
    private var canvasHeightConstraint: NSLayoutConstraint?
    private var monthFormatter = BearyHeatmapView.makeDateFormatter(template: "MMM")

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { return nil }

    deinit { lineDisplayLink?.invalidate() }

    /// 连写线入场描一次（0.35s easeOut）；减动效直接画满。
    func playEntranceLineAnimation() {
        lineDisplayLink?.invalidate()
        guard BearyMotion.animated(true), !monthsList.isEmpty else {
            lineProgress = 1
            canvas.setNeedsDisplay()
            return
        }
        lineProgress = 0
        lineAnimationStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(lineAnimationTick(_:)))
        link.add(to: .main, forMode: .common)
        lineDisplayLink = link
        canvas.setNeedsDisplay()
    }

    @objc private func lineAnimationTick(_ link: CADisplayLink) {
        let elapsed = link.timestamp - lineAnimationStart
        let raw = (elapsed / BearyMotion.inkLineDraw).clampedToUnit
        lineProgress = CGFloat(1 - pow(1 - raw, 3))
        canvas.setNeedsDisplay()
        if raw >= 1 {
            lineProgress = 1
            link.invalidate()
            lineDisplayLink = nil
        }
    }

    private func setup() {
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.surface1
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true

        addSubview(titleLabel)
        addSubview(summaryLabel)
        // 图例行：少＋四档点＋多，靠右贴画布下方。
        let lessLabel = UILabel()
        lessLabel.translatesAutoresizingMaskIntoConstraints = false
        lessLabel.font = BearyDynamicType.captionFont()
        lessLabel.adjustsFontForContentSizeCategory = true
        lessLabel.textColor = BearyColors.gray
        lessLabel.text = NSLocalizedString("profile.heatmap.legend_less", comment: "")
        legendStack.addArrangedSubview(lessLabel)
        for (size, alpha) in [(CGFloat(4), CGFloat(0.18)), (6, 0.55), (8, 0.70), (10, 0.78)] {
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = BearyColors.alpha(BearyColors.ink, alpha)
            dot.layer.cornerRadius = size / 2
            dot.widthAnchor.constraint(equalToConstant: size).isActive = true
            dot.heightAnchor.constraint(equalToConstant: size).bearyPriority998().isActive = true
            legendStack.addArrangedSubview(dot)
        }
        let moreLabel = UILabel()
        moreLabel.translatesAutoresizingMaskIntoConstraints = false
        moreLabel.font = BearyDynamicType.captionFont()
        moreLabel.adjustsFontForContentSizeCategory = true
        moreLabel.textColor = BearyColors.gray
        moreLabel.text = NSLocalizedString("profile.heatmap.legend_more", comment: "")
        legendStack.addArrangedSubview(moreLabel)
        legendStack.isAccessibilityElement = true
        legendStack.accessibilityLabel = lessLabel.text.map { less in
            moreLabel.text.map { less + " – " + $0 } ?? less
        }
        addSubview(legendStack)
        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentMode = .redraw
        canvas.onDraw = { [weak self] context, rect in self?.drawGrid(context: context, rect: rect) }
        addSubview(canvas)
        let tap = UITapGestureRecognizer(target: self, action: #selector(canvasTapped(_:)))
        canvas.addGestureRecognizer(tap)
        canvas.isAccessibilityElement = true
        canvas.accessibilityTraits = .button
        canvas.accessibilityLabel = NSLocalizedString("profile.heatmap.title", comment: "")
        canvas.accessibilityCustomRotors = [makeMonthRotor()]
        canvas.onActivate = { [weak self] in self?.openRotorMonthFirstWritingDay() }

        titleLabel.numberOfLines = 0
        summaryLabel.numberOfLines = 0
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleLabel.trailingAnchor.constraint(equalTo: summaryLabel.leadingAnchor, constant: -8),
            summaryLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            canvas.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 8),
            canvas.topAnchor.constraint(greaterThanOrEqualTo: summaryLabel.bottomAnchor, constant: BearySpace.sm),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            canvas.bottomAnchor.constraint(equalTo: legendStack.topAnchor, constant: -BearySpace.sm),
            legendStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            legendStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ])
        legendHeightConstraint = legendStack.heightAnchor.constraint(equalToConstant: 20).bearyPriority998()
        legendHeightConstraint?.isActive = true
        canvasHeightConstraint = canvas.heightAnchor.constraint(
            equalToConstant: adaptiveCanvasHeight(monthCount: 0)).bearyPriority998()
        canvasHeightConstraint?.isActive = true
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            canvas.setNeedsDisplay()
        }
        // 第 28 项：字号档变了重算画布高（轴/月份名随字长）并重绘。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            canvasHeightConstraint?.constant = adaptiveCanvasHeight(monthCount: monthsList.count)
            canvas.setNeedsDisplay()
        }
    }

    // MARK: - 数据

    private static func appLocale() -> Locale {
        switch BearyAppLanguage.mode {
        case .mainland: return Locale(identifier: "zh-Hans")
        case .english: return Locale(identifier: "en")
        case .system: return Locale.current
        }
    }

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

    private static func noonDate(year: Int, month: Int, day: Int) -> Date? {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = 12
        return Calendar(identifier: .gregorian).date(from: components)
    }

    private func monthString(_ ref: MonthRef) -> String {
        guard let date = Self.noonDate(year: ref.year, month: ref.month, day: 1) else { return "\(ref.month)" }
        let name = monthFormatter.string(from: date)
        // 跨年月份标年份（26·1月），同年不标、少文字。
        return ref.year == todayYear ? name : "\(ref.year % 100)·\(name)"
    }

    private func countText(forCount count: Int) -> String {
        count == 0
            ? NSLocalizedString("profile.heatmap.no_entries", comment: "")
            : NSString.localizedStringWithFormat(NSLocalizedString("profile.heatmap.day_count_format", comment: "") as NSString, count) as String
    }

    /// 全量按各篇自身时区定日计数（与时间线日组同口径，08 R3）：
    /// 供统计卡快照与年度回顾小热力共用。
    static func allDayCounts(from entries: [Entry]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let createdAt = entry.createdAt else { continue }
            counts[BearyProfilePersonalLogic.dayKey(for: createdAt, calendar: entry.diaryCalendar), default: 0] += 1
        }
        return counts
    }

    /// 窗口内按北京日计数（旧周窗口口径保留，供存量调用）。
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

    /// 墨色五档保留：年度回顾小热力按 level 取色、旧图例口径。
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

    func configure(entries: [Entry]) {
        let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: entries)
        configure(dayCounts: Self.allDayCounts(from: entries), earliestMs: nil, timeZone: calendar.timeZone)
    }

    /// 按日计数画首篇月 → 当前月（至多近 12 个月）；零篇出涟漪态。
    /// earliestMs 为旧窗口口径参数，保留签名。
    func configure(dayCounts: [String: Int], earliestMs: Int?, timeZone: TimeZone = TimeZone.current) {
        guard let today = BearyBeijingDay.todayComponents(timeZone: timeZone) else { return }
        self.dayCounts = dayCounts
        todayYear = today.year
        todayMonth = today.month
        todayDay = today.day
        rotorIndex = nil
        monthFormatter = Self.makeDateFormatter(template: "MMM")
        monthsList = Self.displayMonths(dayCounts: dayCounts, todayYear: today.year, todayMonth: today.month)
        // 单月实际行数：显示月即当前月才按已过天数收；非当前月（历史月）
        // 按整月天数，不裁下半月。未来月 displayMonths 已钳到当前月，不入。
        if monthsList.count == 1, let ref = monthsList.first {
            let elapsedDays = (ref.year == today.year && ref.month == today.month) ? today.day : daysInMonth(ref)
            singleMonthRows = max(1, min(4, (elapsedDays + columnsPerRow - 1) / columnsPerRow))
        } else {
            singleMonthRows = 4
        }
        legendStack.isHidden = monthsList.isEmpty
        legendHeightConstraint?.constant = monthsList.isEmpty ? 0 : 20
        if monthsList.isEmpty {
            summaryLabel.text = nil
        } else {
            summaryLabel.text = String(
                format: NSLocalizedString("profile.heatmap.summary_format", comment: ""),
                rangeTotal(), longestStreak())
        }
        updateCanvasAccessibilityLabel()
        canvasHeightConstraint?.constant = adaptiveCanvasHeight(monthCount: monthsList.count)
        lineDisplayLink?.invalidate()
        lineDisplayLink = nil
        lineProgress = 1
        canvas.setNeedsDisplay()
    }

    /// 首篇月 → 当前月逐月列出，超 12 个月截近 12 个月；无篇返回空。
    private static func displayMonths(dayCounts: [String: Int], todayYear: Int, todayMonth: Int) -> [MonthRef] {
        var first: MonthRef?
        for (key, count) in dayCounts where count > 0 {
            let parts = key.split(separator: "-")
            guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
                  (1...12).contains(month) else { continue }
            let ref = MonthRef(year: year, month: month)
            if let current = first {
                if (ref.year, ref.month) < (current.year, current.month) { first = ref }
            } else {
                first = ref
            }
        }
        guard var start = first else { return [] }
        let today = MonthRef(year: todayYear, month: todayMonth)
        // 首篇在未来月（补写未来日）：只显当前月，不画未来空月。
        if (start.year, start.month) > (today.year, today.month) { start = today }
        var list: [MonthRef] = []
        var cursor = start
        while (cursor.year, cursor.month) <= (today.year, today.month) {
            list.append(cursor)
            cursor = cursor.month == 12
                ? MonthRef(year: cursor.year + 1, month: 1)
                : MonthRef(year: cursor.year, month: cursor.month + 1)
        }
        return Array(list.suffix(maxMonths))
    }

    private func daysInMonth(_ ref: MonthRef) -> Int {
        switch ref.month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = (ref.year % 4 == 0 && ref.year % 100 != 0) || ref.year % 400 == 0
            return leap ? 29 : 28
        }
    }

    private func count(_ ref: MonthRef, day: Int) -> Int {
        dayCounts[BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)] ?? 0
    }

    private func isFuture(_ ref: MonthRef, day: Int) -> Bool {
        (ref.year, ref.month) > (todayYear, todayMonth)
            || (ref.year == todayYear && ref.month == todayMonth && day > todayDay)
    }

    private func rangeTotal() -> Int {
        var total = 0
        for ref in monthsList {
            for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
                total += count(ref, day: day)
            }
        }
        return total
    }

    /// 最长连写（自然日连续，跨月不断；只算显示范围内至今）。
    private func longestStreak() -> Int {
        var best = 0
        var run = 0
        for ref in monthsList {
            for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
                if count(ref, day: day) > 0 {
                    run += 1
                    best = max(best, run)
                } else {
                    run = 0
                }
            }
        }
        return best
    }

    // MARK: - 几何（三档铺满，恒高）

    /// 每月排数：单月按实际行数（singleMonthRows）、2–5 月 2 排、6 月起 1 排。
    private var rowsPerMonth: Int {
        switch monthsList.count {
        case 1: return singleMonthRows
        case 2...5: return 2
        default: return 1
        }
    }

    /// 每排列数：单月 8 列、2–5 月 16 列、6 月起 31 列。
    private var columnsPerRow: Int {
        switch monthsList.count {
        case 1: return 8
        case 2...5: return 16
        default: return 31
        }
    }

    /// 左侧月份名宽（跨年标年份时放宽）；单月档月份名在顶部、不占左侧。
    /// 第 28 项：按月份名实测宽取大（默认下限 32/46 不变），大字号不与点阵重叠。
    private var monthLabelWidth: CGFloat {
        if monthsList.count <= 1 { return 0 }
        let base: CGFloat = monthsList.contains { $0.year != todayYear } ? 46 : 32
        let font = BearyDynamicType.captionFont()
        let measured = monthsList.map { (monthString($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(base, measured.rounded(.up) + 4)
    }

    private struct Geometry {
        var originX: CGFloat
        var pitchX: CGFloat
        var blockHeight: CGFloat
        var rowPitch: CGFloat
        var topInset: CGFloat
        var scale: CGFloat
    }

    private func geometry(width: CGFloat, height: CGFloat) -> Geometry {
        let count = max(monthsList.count, 1)
        if count == 1 {
            let pitchX = width / CGFloat(columnsPerRow)
            let rowPitch = (height - singleLabelHeight) / CGFloat(rowsPerMonth)
            return Geometry(originX: pitchX / 2, pitchX: pitchX,
                            blockHeight: height - singleLabelHeight,
                            rowPitch: rowPitch, topInset: singleLabelHeight,
                            scale: min(min(pitchX, rowPitch) / 17, 2.6))
        }
        let labelWidth = monthLabelWidth
        let available = width - labelWidth - 8
        let pitchX = available / CGFloat(columnsPerRow - 1)
        let blockHeight = (height - (count >= 6 ? axisHeight : 0)) / CGFloat(count)
        let rowPitch = blockHeight / CGFloat(rowsPerMonth)
        let scaleCap: CGFloat = count <= 5 ? 1.8 : 1.7
        return Geometry(originX: labelWidth + 4, pitchX: max(pitchX, 1),
                        blockHeight: blockHeight, rowPitch: rowPitch, topInset: 0,
                        scale: min(rowPitch / 17, scaleCap))
    }

    private func center(monthIndex: Int, day: Int, geo: Geometry) -> CGPoint {
        let row = (day - 1) / columnsPerRow
        let column = (day - 1) % columnsPerRow
        return CGPoint(
            x: geo.originX + CGFloat(column) * geo.pitchX,
            y: geo.topInset + CGFloat(monthIndex) * geo.blockHeight
                + CGFloat(row) * geo.rowPitch + geo.rowPitch / 2)
    }

    // MARK: - 绘制（手绘铅笔／蜡笔笔触）

    /// 确定性伪随机（splitmix64）：同日同层每次重绘抖动一致，不闪。
    private static func jitter(seed: UInt64) -> CGFloat {
        var z = seed &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return CGFloat(z % 2001) / 1000 - 1
    }

    private func seed(_ ref: MonthRef, day: Int, layer: Int, vertex: Int) -> UInt64 {
        UInt64(ref.year) &* 1_000_003 &+ UInt64(ref.month * 372 + day) &* 131
            &+ UInt64(layer) &* 17 &+ UInt64(vertex)
    }

    /// 微抖闭合路径：10 顶点半径抖动，二次曲线平滑闭合（手绘点，不完美圆）。
    private func handDotPath(center: CGPoint, radius: CGFloat, wobble: CGFloat,
                             ref: MonthRef, day: Int, layer: Int) -> CGPath {
        handEllipsePath(center: center, radiusX: radius, radiusY: radius, wobble: wobble,
                        seedBase: seed(ref, day: day, layer: layer, vertex: 0))
    }

    private func handEllipsePath(center: CGPoint, radiusX: CGFloat, radiusY: CGFloat,
                                 wobble: CGFloat, seedBase: UInt64) -> CGPath {
        let vertices = 10
        var points: [CGPoint] = []
        for i in 0..<vertices {
            let angle = CGFloat(i) / CGFloat(vertices) * 2 * .pi
            let jitter = Self.jitter(seed: seedBase &+ UInt64(i)) * wobble
            points.append(CGPoint(x: center.x + cos(angle) * (radiusX + jitter),
                                  y: center.y + sin(angle) * (radiusY + jitter)))
        }
        let path = CGMutablePath()
        let firstMid = CGPoint(x: (points[0].x + points[vertices - 1].x) / 2,
                               y: (points[0].y + points[vertices - 1].y) / 2)
        path.move(to: firstMid)
        for i in 0..<vertices {
            let next = points[(i + 1) % vertices]
            let mid = CGPoint(x: (points[i].x + next.x) / 2, y: (points[i].y + next.y) / 2)
            path.addQuadCurve(to: mid, control: points[i])
        }
        path.closeSubpath()
        return path
    }

    private func drawGrid(context: CGContext, rect: CGRect) {
        guard todayYear > 0 else { return }
        if monthsList.isEmpty {
            drawRipples(context: context, rect: rect)
            return
        }
        let geo = geometry(width: rect.width, height: rect.height)
        let ink = BearyColors.ink
        let monthFont = BearyDynamicType.captionFont()
        // 月份名：单月档在顶部左，其余在左侧逐月。
        if monthsList.count == 1, let ref = monthsList.first {
            let text = monthString(ref) as NSString
            text.draw(at: CGPoint(x: 0, y: 2),
                      withAttributes: [.font: monthFont, .foregroundColor: BearyColors.gray])
        } else {
            for (index, ref) in monthsList.enumerated() {
                let text = monthString(ref) as NSString
                let size = text.size(withAttributes: [.font: monthFont])
                let blockCenterY = CGFloat(index) * geo.blockHeight + geo.blockHeight / 2
                text.draw(at: CGPoint(x: 0, y: blockCenterY - size.height / 2),
                          withAttributes: [.font: monthFont, .foregroundColor: BearyColors.gray])
            }
        }
        // 连写线先画、点后画（线不压点）：同排相邻两天都写了才连。
        // 入场时按段序描画（lineProgress），平时恒为 1 全画。
        context.setLineCap(.round)
        context.setLineJoin(.round)
        var totalSegments = 0
        for ref in monthsList {
            for day in 1..<daysInMonth(ref)
            where (day - 1) % columnsPerRow != columnsPerRow - 1
                && !isFuture(ref, day: day + 1)
                && count(ref, day: day) > 0 && count(ref, day: day + 1) > 0 {
                totalSegments += 1
            }
        }
        var segmentIndex = 0
        for (index, ref) in monthsList.enumerated() {
            for day in 1..<daysInMonth(ref) {
                guard (day - 1) % columnsPerRow != columnsPerRow - 1,
                      !isFuture(ref, day: day + 1),
                      count(ref, day: day) > 0,
                      count(ref, day: day + 1) > 0 else { continue }
                defer { segmentIndex += 1 }
                let segmentStart = totalSegments > 0 ? CGFloat(segmentIndex) / CGFloat(totalSegments) : 0
                guard lineProgress > segmentStart else { continue }
                let segmentFraction = totalSegments > 0
                    ? ((lineProgress - segmentStart) * CGFloat(totalSegments)).clampedToUnit : 1
                let a = center(monthIndex: index, day: day, geo: geo)
                let b = center(monthIndex: index, day: day + 1, geo: geo)
                let end = CGPoint(x: a.x + (b.x - a.x) * segmentFraction, y: a.y + (b.y - a.y) * segmentFraction)
                let path = CGMutablePath()
                path.move(to: a)
                for step in 1...2 {
                    let t = CGFloat(step) / 3
                    guard t < segmentFraction else { break }
                    let wobble = Self.jitter(seed: seed(ref, day: day, layer: 7, vertex: step)) * 0.35 * geo.scale
                    path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + wobble))
                }
                path.addLine(to: end)
                context.addPath(path)
                context.setStrokeColor(BearyColors.alpha(ink, 0.38).cgColor)
                context.setLineWidth(0.9 * geo.scale)
                context.strokePath()
            }
        }
        // 点：半径随篇数与档位缩放，铅笔主层＋蜡笔内层（clip 内缩放错位）。
        for (index, ref) in monthsList.enumerated() {
            for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
                let c = center(monthIndex: index, day: day, geo: geo)
                let n = count(ref, day: day)
                if n == 0 {
                    let path = handDotPath(center: c, radius: 1.0 * geo.scale, wobble: 0.15 * geo.scale,
                                           ref: ref, day: day, layer: 0)
                    context.addPath(path)
                    context.setFillColor(BearyColors.alpha(ink, 0.18).cgColor)
                    context.fillPath()
                    continue
                }
                let radius: CGFloat = [2.2, 2.8, 3.4, 4.0][min(n, 4) - 1] * geo.scale
                let wobble: CGFloat = [0.35, 0.45, 0.5, 0.5][min(n, 4) - 1] * geo.scale
                let alpha: CGFloat = [0.55, 0.62, 0.70, 0.78][min(n, 4) - 1]
                let main = handDotPath(center: c, radius: radius, wobble: wobble,
                                       ref: ref, day: day, layer: 1)
                context.addPath(main)
                context.setFillColor(BearyColors.alpha(ink, alpha).cgColor)
                context.fillPath()
                context.saveGState()
                context.addPath(main)
                context.clip()
                let innerCenter = CGPoint(x: c.x + 0.25 * geo.scale, y: c.y - 0.2 * geo.scale)
                let inner = handDotPath(center: innerCenter, radius: radius * 0.88,
                                        wobble: wobble, ref: ref, day: day, layer: 2)
                context.addPath(inner)
                context.setFillColor(BearyColors.alpha(ink, alpha * 0.35).cgColor)
                context.fillPath()
                context.restoreGState()
            }
        }
        // 今天：橙色手绘圈（主副双层微抖，不像印刷圆）。
        if let todayIndex = monthsList.firstIndex(of: MonthRef(year: todayYear, month: todayMonth)) {
            let ref = monthsList[todayIndex]
            let c = center(monthIndex: todayIndex, day: todayDay, geo: geo)
            let n = count(ref, day: todayDay)
            let dotRadius: CGFloat = (n == 0 ? 1.0 : [2.2, 2.8, 3.4, 4.0][min(n, 4) - 1]) * geo.scale
            let ringRadius = min(max(dotRadius + 2.6 * geo.scale, 5.4 * geo.scale), 6.0 * geo.scale)
            let main = handDotPath(center: c, radius: ringRadius, wobble: 0.5 * geo.scale,
                                   ref: ref, day: todayDay, layer: 3)
            context.addPath(main)
            context.setStrokeColor(BearyColors.alpha(BearyColors.orange, 0.9).cgColor)
            context.setLineWidth(1.1 * geo.scale)
            context.strokePath()
            let sub = handDotPath(center: CGPoint(x: c.x + 0.3 * geo.scale, y: c.y + 0.2 * geo.scale),
                                  radius: ringRadius, wobble: 0.5 * geo.scale,
                                  ref: ref, day: todayDay, layer: 4)
            context.addPath(sub)
            context.setStrokeColor(BearyColors.alpha(BearyColors.orange, 0.3).cgColor)
            context.setLineWidth(0.6 * geo.scale)
            context.strokePath()
        }
        // 底部日期轴：6 月起 31 列档标 1／10／20／31；单月档只标 1／31。
        let axisFont = BearyDynamicType.captionFont()
        if monthsList.count >= 6 {
            let axisY = rect.height - axisHeight + 2
            for day in [1, 10, 20, 31] {
                let text = "\(day)" as NSString
                let size = text.size(withAttributes: [.font: axisFont])
                let x = geo.originX + CGFloat(day - 1) * geo.pitchX - size.width / 2
                text.draw(at: CGPoint(x: x, y: axisY),
                          withAttributes: [.font: axisFont, .foregroundColor: BearyColors.gray])
            }
        }
    }

    /// 零篇静水涟漪：三组错落手绘等高线圈铺满整块，无文字、无橙色。
    private func drawRipples(context: CGContext, rect: CGRect) {
        let ink = BearyColors.ink
        context.setLineCap(.round)
        let centers: [(x: CGFloat, y: CGFloat, seed: UInt64)] = [
            (0.30, 0.42, 11), (0.68, 0.62, 23), (0.52, 0.24, 37),
        ]
        for center in centers {
            let cx = rect.width * center.x
            let cy = rect.height * center.y
            for ring in 0..<5 {
                let radiusX = CGFloat(14 + ring * 16)
                let radiusY = radiusX * 0.42
                let path = handEllipsePath(
                    center: CGPoint(x: cx, y: cy),
                    radiusX: radiusX, radiusY: radiusY, wobble: 1.2,
                    seedBase: center.seed &* 131 &+ UInt64(ring) &* 17)
                context.addPath(path)
                context.setStrokeColor(BearyColors.alpha(ink, 0.20 - CGFloat(ring) * 0.03).cgColor)
                context.setLineWidth(1)
                context.strokePath()
            }
        }
    }

    // MARK: - 点按与读屏

    @objc private func canvasTapped(_ gesture: UITapGestureRecognizer) {
        guard !monthsList.isEmpty else { return }
        let point = gesture.location(in: canvas)
        let geo = geometry(width: canvas.bounds.width, height: canvas.bounds.height)
        let monthIndex: Int
        let day: Int
        if monthsList.count == 1 {
            let row = Int(((point.y - geo.topInset) / geo.rowPitch).rounded(.down))
            let column = Int((point.x / geo.pitchX).rounded(.down))
            guard (0..<rowsPerMonth).contains(row), (0..<columnsPerRow).contains(column) else { return }
            monthIndex = 0
            day = row * columnsPerRow + column + 1
        } else {
            monthIndex = Int((point.y / geo.blockHeight).rounded(.down))
            guard monthsList.indices.contains(monthIndex) else { return }
            // 5D 月首热区放大：月份名区（首列左侧）整块算月首，
            // 不再只有首点左侧半个 pitch；不向右/下扩，免抢邻日。
            if point.x < geo.originX {
                day = 1
            } else {
                let blockY = point.y - CGFloat(monthIndex) * geo.blockHeight
                let row = min(max(Int((blockY / geo.rowPitch).rounded(.down)), 0), rowsPerMonth - 1)
                let column = Int(((point.x - geo.originX) / geo.pitchX).rounded())
                guard (0..<columnsPerRow).contains(column) else { return }
                day = row * columnsPerRow + column + 1
            }
        }
        let ref = monthsList[monthIndex]
        guard day >= 1, day <= daysInMonth(ref), !isFuture(ref, day: day),
              count(ref, day: day) > 0 else { return }
        onSelectDay?(BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day))
    }

    private func makeMonthRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: NSLocalizedString("profile.heatmap.month_rotor", comment: "")) { [weak self] predicate in
            guard let self, !monthsList.isEmpty else { return nil }
            let current = rotorIndex ?? (predicate.searchDirection == .next ? -1 : monthsList.count)
            let target: Int
            switch predicate.searchDirection {
            case .next: target = current + 1
            case .previous: target = current - 1
            @unknown default: return nil
            }
            guard monthsList.indices.contains(target) else { return nil }
            rotorIndex = target
            updateCanvasAccessibilityLabel()
            return UIAccessibilityCustomRotorItemResult(targetElement: canvas, targetRange: nil)
        }
    }

    private func updateCanvasAccessibilityLabel() {
        guard !monthsList.isEmpty else {
            canvas.accessibilityLabel = NSLocalizedString("profile.heatmap.title", comment: "")
                + NSLocalizedString("profile.heatmap.no_entries_suffix", comment: "")
            return
        }
        let index = rotorIndex ?? (monthsList.count - 1)
        canvas.accessibilityLabel = monthSummary(monthsList[index])
    }

    private func monthSummary(_ ref: MonthRef) -> String {
        var total = 0
        for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
            total += count(ref, day: day)
        }
        return String(
            format: NSLocalizedString("profile.heatmap.month_summary_format", comment: ""),
            monthString(ref), countText(forCount: total))
    }

    private func openRotorMonthFirstWritingDay() {
        guard !monthsList.isEmpty else { return }
        let ref = monthsList[rotorIndex ?? (monthsList.count - 1)]
        for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
            if count(ref, day: day) > 0 {
                onSelectDay?(BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day))
                return
            }
        }
        // 该月无日记：转子点按留在原地，不跳进空时间线。
        return
    }
}
