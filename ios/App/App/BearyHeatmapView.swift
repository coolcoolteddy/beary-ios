import UIKit

/// 写作热力模块：手绘铅笔／蜡笔感点阵（2026-12-13 Li 定版预览）。
///
/// 布局：12 行月份 × 31 列日期（今年 1–12 月），左侧月份名，
/// 底部标 1／10／20／31。点大小＝当天篇数（0 篇淡小点，1／2／3／4+ 篇
/// 逐档变大），连写的日子同行以手绘细线相连（跨月不连线、统计连算），
/// 今天橙色手绘圈。未来日与无效日（2 月 30 日等）不画。
/// 笔触（与 Muse 讨论定参）：点为确定性微抖闭合路径，铅笔主层
/// alpha 不满（铅笔灰感），蜡笔内层 clip 在主层内缩放错位叠加；
/// 连线微抖折线圆头；橙圈主副双层微抖。不是墨迹质感。
/// 标题行右侧今年篇数与最长连写；卡片 surface1 底、圆角与写作统计同款。
/// 点按按行列归格打开时间线该日；读屏整块一个元素、按月转子。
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
    /// 月行数与每月列数（31 列固定，无效日不画）。
    private static let months = 12
    private static let dayColumns = 31
    /// 行距与底部日期轴高。
    private static let rowPitch: CGFloat = 17
    private static let axisHeight: CGFloat = 16
    /// 左侧月份名宽与点阵最大列距（宽屏不无限拉开）。
    private static let monthLabelWidth: CGFloat = 32
    private static let maxColumnPitch: CGFloat = 13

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

    private let canvas = BearyHeatmapCanvasView()
    private var dayCounts: [String: Int] = [:]
    private var year = 0
    private var todayMonth = 0
    private var todayDay = 0
    /// 转子当前所指月（0 起）；未用转子时为 nil，摘要默认取本月。
    private var rotorMonth: Int?
    private var monthFormatter = BearyHeatmapView.makeDateFormatter(template: "MMM")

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
        addSubview(summaryLabel)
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
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            canvas.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            canvas.heightAnchor.constraint(
                equalToConstant: CGFloat(Self.months) * Self.rowPitch + Self.axisHeight),
        ])
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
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

    private func monthString(month: Int) -> String {
        guard year > 0, let date = Self.noonDate(year: year, month: month, day: 1) else { return "\(month)" }
        return monthFormatter.string(from: date)
    }

    private func countText(forCount count: Int) -> String {
        count == 0
            ? NSLocalizedString("profile.heatmap.no_entries", comment: "")
            : String(format: NSLocalizedString("profile.heatmap.day_count_format", comment: ""), count)
    }

    /// 全量按北京日计数：供统计卡快照与年度回顾小热力共用。
    static func allDayCounts(from entries: [Entry]) -> [String: Int] {
        var counts: [String: Int] = [:]
        for entry in entries {
            guard let createdAt = entry.createdAt,
                  let key = BearyBeijingDay.dayKey(ofMs: createdAt) else { continue }
            counts[key, default: 0] += 1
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
        configure(dayCounts: Self.allDayCounts(from: entries), earliestMs: nil)
    }

    /// 按日计数直接画今年 12 个月；earliestMs 为旧窗口口径参数，保留签名。
    func configure(dayCounts: [String: Int], earliestMs: Int?) {
        guard let today = BearyBeijingDay.todayComponents() else { return }
        self.dayCounts = dayCounts
        year = today.year
        todayMonth = today.month
        todayDay = today.day
        rotorMonth = nil
        monthFormatter = Self.makeDateFormatter(template: "MMM")
        summaryLabel.text = String(
            format: NSLocalizedString("profile.heatmap.summary_format", comment: ""),
            yearTotal(), longestStreak())
        updateCanvasAccessibilityLabel()
        canvas.setNeedsDisplay()
    }

    private func daysInMonth(_ month: Int) -> Int {
        switch month {
        case 1, 3, 5, 7, 8, 10, 12: return 31
        case 4, 6, 9, 11: return 30
        default:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        }
    }

    private func count(month: Int, day: Int) -> Int {
        dayCounts[BearyBeijingDay.dayKey(year: year, month: month, day: day)] ?? 0
    }

    private func isFuture(month: Int, day: Int) -> Bool {
        month > todayMonth || (month == todayMonth && day > todayDay)
    }

    private func yearTotal() -> Int {
        var total = 0
        for month in 1...Self.months {
            for day in 1...daysInMonth(month) where !isFuture(month: month, day: day) {
                total += count(month: month, day: day)
            }
        }
        return total
    }

    /// 最长连写（自然日连续，跨月不断；只算今年至今）。
    private func longestStreak() -> Int {
        var best = 0
        var run = 0
        for month in 1...Self.months {
            for day in 1...daysInMonth(month) where !isFuture(month: month, day: day) {
                if count(month: month, day: day) > 0 {
                    run += 1
                    best = max(best, run)
                } else {
                    run = 0
                }
            }
        }
        return best
    }

    // MARK: - 绘制（手绘铅笔／蜡笔笔触）

    private func gridGeometry(width: CGFloat) -> (originX: CGFloat, pitch: CGFloat) {
        let available = width - Self.monthLabelWidth - 8
        let pitch = min(Self.maxColumnPitch, available / CGFloat(Self.dayColumns - 1))
        return (Self.monthLabelWidth + 4, max(pitch, 1))
    }

    private func center(month: Int, day: Int, originX: CGFloat, pitch: CGFloat) -> CGPoint {
        CGPoint(x: originX + CGFloat(day - 1) * pitch,
                y: CGFloat(month - 1) * Self.rowPitch + Self.rowPitch / 2)
    }

    /// 确定性伪随机（splitmix64）：同日同层每次重绘抖动一致，不闪。
    private static func jitter(seed: UInt64) -> CGFloat {
        var z = seed &+ 0x9E3779B97F4A7C15
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        z = z ^ (z >> 31)
        return CGFloat(z % 2001) / 1000 - 1
    }

    private func seed(month: Int, day: Int, layer: Int, vertex: Int) -> UInt64 {
        UInt64(year) &* 1_000_003 &+ UInt64(month * 372 + day) &* 131
            &+ UInt64(layer) &* 17 &+ UInt64(vertex)
    }

    /// 微抖闭合路径：10 顶点半径抖动，二次曲线平滑闭合（手绘点，不完美圆）。
    private func handDotPath(center: CGPoint, radius: CGFloat, wobble: CGFloat,
                             month: Int, day: Int, layer: Int) -> CGPath {
        let vertices = 10
        var points: [CGPoint] = []
        for i in 0..<vertices {
            let angle = CGFloat(i) / CGFloat(vertices) * 2 * .pi
            let r = radius + Self.jitter(seed: seed(month: month, day: day, layer: layer, vertex: i)) * wobble
            points.append(CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r))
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
        guard year > 0 else { return }
        let (originX, pitch) = gridGeometry(width: rect.width)
        let ink = BearyColors.ink
        // 月份名（左侧，灰色小字）。
        let monthFont = BearyDynamicType.captionFont()
        for month in 1...Self.months {
            let text = monthString(month: month) as NSString
            let size = text.size(withAttributes: [.font: monthFont])
            let c = center(month: month, day: 1, originX: originX, pitch: pitch)
            text.draw(at: CGPoint(x: 0, y: c.y - size.height / 2),
                      withAttributes: [.font: monthFont, .foregroundColor: BearyColors.gray])
        }
        // 连写线先画、点后画（线不压点）：同行相邻两天都写了才连。
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for month in 1...Self.months {
            for day in 1..<daysInMonth(month) {
                guard !isFuture(month: month, day: day + 1),
                      count(month: month, day: day) > 0,
                      count(month: month, day: day + 1) > 0 else { continue }
                let a = center(month: month, day: day, originX: originX, pitch: pitch)
                let b = center(month: month, day: day + 1, originX: originX, pitch: pitch)
                let path = CGMutablePath()
                path.move(to: a)
                for step in 1...2 {
                    let t = CGFloat(step) / 3
                    let wobble = Self.jitter(seed: seed(month: month, day: day, layer: 7, vertex: step)) * 0.35
                    path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + wobble))
                }
                path.addLine(to: b)
                context.addPath(path)
                context.setStrokeColor(BearyColors.alpha(ink, 0.38).cgColor)
                context.setLineWidth(0.9)
                context.strokePath()
            }
        }
        // 点：半径随篇数，铅笔主层＋蜡笔内层（clip 内缩放错位）。
        for month in 1...Self.months {
            for day in 1...daysInMonth(month) where !isFuture(month: month, day: day) {
                let c = center(month: month, day: day, originX: originX, pitch: pitch)
                let n = count(month: month, day: day)
                if n == 0 {
                    let path = handDotPath(center: c, radius: 1.0, wobble: 0.15,
                                           month: month, day: day, layer: 0)
                    context.addPath(path)
                    context.setFillColor(BearyColors.alpha(ink, 0.18).cgColor)
                    context.fillPath()
                    continue
                }
                let radius: CGFloat = [2.2, 2.8, 3.4, 4.0][min(n, 4) - 1]
                let wobble: CGFloat = [0.35, 0.45, 0.5, 0.5][min(n, 4) - 1]
                let alpha: CGFloat = [0.55, 0.62, 0.70, 0.78][min(n, 4) - 1]
                let main = handDotPath(center: c, radius: radius, wobble: wobble,
                                       month: month, day: day, layer: 1)
                context.addPath(main)
                context.setFillColor(BearyColors.alpha(ink, alpha).cgColor)
                context.fillPath()
                context.saveGState()
                context.addPath(main)
                context.clip()
                let innerCenter = CGPoint(x: c.x + 0.25, y: c.y - 0.2)
                let inner = handDotPath(center: innerCenter, radius: radius * 0.88,
                                        wobble: wobble, month: month, day: day, layer: 2)
                context.addPath(inner)
                context.setFillColor(BearyColors.alpha(ink, alpha * 0.35).cgColor)
                context.fillPath()
                context.restoreGState()
            }
        }
        // 今天：橙色手绘圈（主副双层微抖，不像印刷圆）。
        if todayMonth >= 1 {
            let c = center(month: todayMonth, day: todayDay, originX: originX, pitch: pitch)
            let n = count(month: todayMonth, day: todayDay)
            let dotRadius: CGFloat = n == 0 ? 1.0 : [2.2, 2.8, 3.4, 4.0][min(n, 4) - 1]
            let ringRadius = min(max(dotRadius + 2.6, 5.4), 6.0)
            let main = handDotPath(center: c, radius: ringRadius, wobble: 0.5,
                                   month: todayMonth, day: todayDay, layer: 3)
            context.addPath(main)
            context.setStrokeColor(BearyColors.alpha(BearyColors.orange, 0.9).cgColor)
            context.setLineWidth(1.1)
            context.strokePath()
            let sub = handDotPath(center: CGPoint(x: c.x + 0.3, y: c.y + 0.2),
                                  radius: ringRadius, wobble: 0.5,
                                  month: todayMonth, day: todayDay, layer: 4)
            context.addPath(sub)
            context.setStrokeColor(BearyColors.alpha(BearyColors.orange, 0.3).cgColor)
            context.setLineWidth(0.6)
            context.strokePath()
        }
        // 底部日期轴：1／10／20／31。
        let axisFont = BearyDynamicType.captionFont()
        let axisY = CGFloat(Self.months) * Self.rowPitch + 2
        for day in [1, 10, 20, 31] {
            let text = "\(day)" as NSString
            let size = text.size(withAttributes: [.font: axisFont])
            let x = originX + CGFloat(day - 1) * pitch - size.width / 2
            text.draw(at: CGPoint(x: x, y: axisY),
                      withAttributes: [.font: axisFont, .foregroundColor: BearyColors.gray])
        }
    }

    // MARK: - 点按与读屏

    @objc private func canvasTapped(_ gesture: UITapGestureRecognizer) {
        guard year > 0 else { return }
        let point = gesture.location(in: canvas)
        let (originX, pitch) = gridGeometry(width: canvas.bounds.width)
        let month = Int((point.y / Self.rowPitch).rounded(.down)) + 1
        let day = Int(((point.x - originX) / pitch).rounded()) + 1
        guard (1...Self.months).contains(month),
              day >= 1, day <= daysInMonth(month),
              !isFuture(month: month, day: day) else { return }
        onSelectDay?(BearyBeijingDay.dayKey(year: year, month: month, day: day))
    }

    private func makeMonthRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: NSLocalizedString("profile.heatmap.month_rotor", comment: "")) { [weak self] predicate in
            guard let self else { return nil }
            let current = rotorMonth ?? (predicate.searchDirection == .next ? -1 : Self.months)
            let target: Int
            switch predicate.searchDirection {
            case .next: target = current + 1
            case .previous: target = current - 1
            @unknown default: return nil
            }
            guard (0..<Self.months).contains(target) else { return nil }
            rotorMonth = target
            updateCanvasAccessibilityLabel()
            return UIAccessibilityCustomRotorItemResult(targetElement: canvas, targetRange: nil)
        }
    }

    private func updateCanvasAccessibilityLabel() {
        canvas.accessibilityLabel = monthSummary(month: (rotorMonth ?? max(todayMonth - 1, 0)) + 1)
    }

    private func monthSummary(month: Int) -> String {
        var total = 0
        for day in 1...daysInMonth(month) where !isFuture(month: month, day: day) {
            total += count(month: month, day: day)
        }
        return String(
            format: NSLocalizedString("profile.heatmap.month_summary_format", comment: ""),
            monthString(month: month), countText(forCount: total))
    }

    private func openRotorMonthFirstWritingDay() {
        guard year > 0 else { return }
        let month = (rotorMonth ?? max(todayMonth - 1, 0)) + 1
        for day in 1...daysInMonth(month) where !isFuture(month: month, day: day) {
            if count(month: month, day: day) > 0 {
                onSelectDay?(BearyBeijingDay.dayKey(year: year, month: month, day: day))
                return
            }
        }
        onSelectDay?(BearyBeijingDay.dayKey(year: year, month: month, day: 1))
    }
}
