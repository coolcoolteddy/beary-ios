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
/// 读屏卡片进入全屏；全屏按真实写作日逐个聚焦、按月转子。
private final class BearyHeatmapCanvasView: UIView {
    var onActivate: (() -> Bool)?
    var onDraw: ((CGContext, CGRect) -> Void)?
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        onDraw?(context, rect)
    }
    override func accessibilityActivate() -> Bool {
        onActivate?() ?? false
    }
}

/// One stable accessibility element per actual writing day. It has no
/// diary body or additional data source, just the rendered grid key.
private final class BearyHeatmapDayAccessibilityElement: UIAccessibilityElement {
    let dayKey: String
    var onActivate: ((BearyHeatmapDayAccessibilityElement) -> Bool)?

    init(dayKey: String, container: Any) {
        self.dayKey = dayKey
        super.init(accessibilityContainer: container)
        accessibilityTraits = .button
    }

    override func accessibilityActivate() -> Bool {
        onActivate?(self) ?? false
    }
}

#if DEBUG
private final class BearyHeatmapProbeTitleLabel: UILabel {
    var readback: (() -> String?)?
    override var accessibilityValue: String? {
        get { readback?() ?? super.accessibilityValue }
        set { super.accessibilityValue = newValue }
    }
    override var accessibilityLabel: String? {
        get {
            let title = super.accessibilityLabel ?? text ?? ""
            guard let payload = readback?() else { return title }
            return title + "\n[HeatmapTrace]" + payload
        }
        set { super.accessibilityLabel = newValue }
    }
}
#endif

final class BearyHeatmapView: UIView, UIGestureRecognizerDelegate {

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
    private var configuredTimeZone = TimeZone.current
    /// V2 书页内的小热力图独立于全屏几何。
    private var isPaperEmbedded = false
    // A Review expansion uses the same E artwork, not the geometry of that smaller source.
    private var isReviewInkExpansion = false
    private var usesReviewInk: Bool { isPaperEmbedded || isReviewInkExpansion }
    private var reviewInkLegendMarks: [BearyHeatmapCanvasView] = []
    // The durable opening ticket cannot see optimistic in-memory edits yet.
    // Every actual opening also owns this source-local, monotonic authority.
    fileprivate private(set) var moodPresentationRevision: UInt64 = 0
    private weak var activeFullscreen: BearyHeatmapFullscreenViewController?
    fileprivate var fullscreenMoodReadIsCurrent: (() -> Bool)?
    private(set) var reviewRead: BearyProfilePhotoSource?
    private weak var reviewReadOrigin: BearyProfilePhotoSource?

    // Same retained source may retain its original current ticket. A new source
    // never grants an old displayed model a new read authority.
    func bindReviewRead(_ source: BearyProfilePhotoSource?) {
        if let source, reviewReadOrigin === source, source.isCurrent,
           reviewRead?.isCurrent == true { return }
        clearMoodTrail()
        reviewReadOrigin = source
        reviewRead = source?.ticketOnly
    }
    // An optimistic edit/delete can change the local projection BEFORE its
    // durable row stamp changes. Retire the transient mood read immediately;
    // the next actual render submits a new model, not a new stamp on the old.
    func invalidateMoodTraceForCorpusMutation() {
        guard isPaperEmbedded else { return }
        retireMoodPresentation()
        clearMoodTrail()
        reviewReadOrigin = nil
        reviewRead = nil
        pendingRead = nil
        configureGeneration += 1
        modelWork.cancel()
        admission.retire()
    }

    private var pendingRead: BearyProfilePhotoSource?
    fileprivate private(set) var modelRead: BearyProfilePhotoSource?

    /// A second, large-target representation of the same accessible days. No entry text or mood.
    fileprivate var dayCount: Int { orderedAccessibilityDays.count }
    fileprivate func reviewDay(at index: Int) -> (key: String, text: String)? {
        guard orderedAccessibilityDays.indices.contains(index) else { return nil }
        let day = orderedAccessibilityDays[dayCount - 1 - index]
        guard let title = day.accessibilityLabel else { return nil }
        return (day.dayKey, title)
    }

    fileprivate func selectReviewDay(_ key: String) {
        guard accessibilityDaysByKey[key] != nil else { return }
        _ = openWritingDay(key)
    }

    private var admission = BearyReviewHeatAdmission()

    func retirePaperHeatmap() {
        guard isPaperEmbedded else { return }
        configureGeneration += 1
        modelWork.cancel()
        admission.retire()
        pendingRead = nil
        reviewReadOrigin = nil
        reviewRead = nil
        modelRead = nil
        concealExpiredModel()
        isHidden = true
    }

    @objc private func hideExpiredRead() {
        guard isPaperEmbedded, modelRead?.isCurrent != true else { return }
        concealExpiredModel()
        isHidden = true
    }

    private func concealExpiredModel() {
        retireMoodPresentation()
        clearMoodTrail()
        canvas.isHidden = true
        summaryLabel.isHidden = true
        titleLabel.text = NSLocalizedString("profile.heatmap.title", comment: "")
        legendStack.isHidden = true
        setPaperLegendVisible(false)
        accessibilityElementsHidden = true
        isUserInteractionEnabled = false
    }

    /// 自适应画布高（三方合版）：1 月月份名行 24＋实际行数×36；2–5 月每行
    /// 20、无日期轴不预留；6–12 月含日期轴，行距 19→17 平滑收。零篇
    /// 涟漪态同单月满行高。UI 审查二轮第 28 项：轴高/单月名行高按字号动态算，
    /// 画布高把超出默认值的部分补上，点阵行距不被大字号挤压；默认不变。
    // The inline year overview is a month atlas, not a second full-screen heatmap.
    private var usesPaperAtlas: Bool {
        isPaperEmbedded && scope == .year && monthsList.count > 1
    }
    private var paperAtlasColumns: Int {
        traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 2 : 3
    }
    private var paperAtlasPitch: CGFloat {
        traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? 16 : 12
    }
    private var paperAtlasLabelHeight: CGFloat {
        BearyDynamicType.captionFont().lineHeight.rounded(.up) + 3
    }
    private var paperAtlasTileHeight: CGFloat { paperAtlasLabelHeight + 4 * paperAtlasPitch }

    private func adaptiveCanvasHeight(monthCount: Int) -> CGFloat {
        if isPaperEmbedded && scope == .year && monthCount > 1 {
            let rows = (monthCount + paperAtlasColumns - 1) / paperAtlasColumns
            return CGFloat(rows) * paperAtlasTileHeight + CGFloat(rows - 1) * 15
        }
        if isFullscreen {
            let monthPitch = usesReviewInk ? max(64, axisHeight + 32) : 64
            return scope == .month
                ? singleLabelHeight + CGFloat(singleMonthRows) * monthPitch
                : CGFloat(max(monthCount, 1)) * 52 + axisHeight
        }
        switch monthCount {
        case ...1:
            if isPaperEmbedded && monthCount == 1 {
                return CGFloat(singleMonthRows) * max(57, axisHeight + 32)
            }
            return singleLabelHeight + CGFloat(monthCount == 1 ? singleMonthRows : 4) * 44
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
        // 本月小热力的摘要已经包含月份，不重复画第二个月份名。
        if isPaperEmbedded && monthsList.count == 1 { return 0 }
        return max(24, BearyDynamicType.captionFont().lineHeight.rounded(.up) + 8)
    }

    private struct MonthRef: Equatable {
        var year: Int
        var month: Int
    }

    /// 点某天：传北京日 key（yyyy-MM-dd），容器接线到时间线该日。
    var onSelectDay: ((String) -> Void)?
    /// 范围：卡片默认本月（格子放大表情可读），可切换成年（近 12 个月）。
    enum Scope { case month, year }
    private(set) var scope: Scope = .month
    var onScopeChange: ((Scope) -> Void)?
    /// 全屏态：点格跳当天；卡片态点卡展开全屏。
    var isFullscreen = false

    private let calendarMark = BearyReviewPaper.glyph("icon_calendar")
    private var paperLegendFooter: UIStackView?
    private let titleLabel: UILabel = {
        #if DEBUG
        let label: UILabel = BearyScreenshotSeed.isHeatmapTraceProbe ? BearyHeatmapProbeTitleLabel() : UILabel()
        #else
        let label = UILabel()
        #endif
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
        label.textAlignment = .left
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

    private let scopeControl: BearyHit44SegmentedControl = {
        let control = BearyHit44SegmentedControl(items: [
            NSLocalizedString("profile.heatmap.scope_month", comment: ""),
            NSLocalizedString("profile.heatmap.scope_year", comment: ""),
        ])
        control.translatesAutoresizingMaskIntoConstraints = false
        control.selectedSegmentIndex = 0
        return control
    }()
    private let canvas = BearyHeatmapCanvasView()
    /// 建模代次：快速切换年份／数据时，旧后台结果不得覆盖新结果。
    private var configureGeneration = 0
    private let modelWork = BearyHeatmapWorkGate()
    private static let heatmapModelQueue = DispatchQueue(label: "beary.heatmap.model", qos: .userInitiated)
    private var preparedModel: BearyHeatmapPreparedModel?
    /// 入场描线若赶在建模完成前被调用，模型落地后再播，避免空月直接画满。
    private var pendingEntranceAfterModel = false
    /// 模型落地后通知容器重算脚部高度；configure 改为异步后，卡高要等模型才定。
    var onPreparedModelApplied: (() -> Void)?
    private var cachedBitmap: UIImage?
    private var cachedBitmapKey: BearyHeatmapBitmapCacheKey?
    private var dayCounts: [String: Int] = [:]
    /// 心情图：当天最后一篇的小熊回应 key（没选回应不入表，画原点）。
    private var dayEmoteKeys: [String: String] = [:]
    // Static grid stays cached. Only the active day and its fading trail are views.
    /// 心情划过走长按拖动：静止按住才进划过态，立即拖动仍归页面滚动。
    /// 原 UIPan 与滚动 simultaneous 在长按后慢拖时被滚动取消，真机从不出现。
    private lazy var moodLongPress = UILongPressGestureRecognizer(target: self, action: #selector(traceMood(_:)))
    private weak var moodLockedPan: UIPanGestureRecognizer?
    private var moodGeometry: Geometry?
    private var previousMoodPoint: CGPoint?
    private var activeMoodDay: String?
    private var moodTrail: [(key: String, view: UIImageView)] = []
    private var moodCanvasSize: CGSize = .zero
    #if DEBUG
    // Read actual mounted UIImageViews and recognizer/scroll events, not a
    // synthetic recognition success flag. No diagnostics in production.
    var onHeatmapTraceProbeAction: (() -> Bool)?
    private var traceProbeBegan = 0
    private var traceProbeChanged = 0
    private var traceProbeEnded = 0
    private var traceProbeImages = Set<String>()
    private var traceProbeAcceptedDuringTouch = 0
    private var traceProbeActionRan = false
    private var traceProbeActionSucceeded = false
    private var traceProbeInitialOffset: CGFloat = 0
    private var traceProbeMaxOffsetDelta: CGFloat = 0
    private var traceProbeFullscreenRetirement: [String: Any]?

    fileprivate func heatmapProbeMountedImages() -> Int {
        moodTrail.filter { $0.view.superview === canvas && $0.view.image != nil }.count
    }

    fileprivate func heatmapProbeOwnsPan() -> Bool { moodLockedPan != nil }

    fileprivate func noteProbeFullscreenRetirement(beforeImages: Int, afterImages: Int, wasPanLocked: Bool,
                                                   panRestored: Bool, axHidden: Bool, tableHidden: Bool,
                                                   durableStillCurrent: Bool) {
        guard heatmapTraceProbeEnabled else { return }
        traceProbeFullscreenRetirement = [
            "beforeImages": beforeImages, "afterImages": afterImages,
            "wasPanLocked": wasPanLocked, "panRestored": panRestored,
            "axHidden": axHidden, "tableHidden": tableHidden,
            "durableStillCurrent": durableStillCurrent
        ]
    }

    private var heatmapTraceProbeEnabled: Bool {
        BearyScreenshotSeed.isHeatmapTraceProbe
            && SessionManager.shared.currentUser?.id == BearyScreenshotSeed.seedUserId
    }

    private func installHeatmapTraceProbe() {
        guard let label = titleLabel as? BearyHeatmapProbeTitleLabel else { return }
        label.accessibilityIdentifier = isFullscreen ? "beary.heatmapTrace.fullscreen" : "beary.heatmapTrace.embedded"
        scopeControl.accessibilityIdentifier = isFullscreen ? "beary.heatmapTrace.scope.fullscreen" : "beary.heatmapTrace.scope.embedded"
        label.readback = { [weak self] in self?.heatmapTraceProbeReadback() }
    }

    private func heatmapTraceProbeReadback() -> String? {
        guard Thread.isMainThread, heatmapTraceProbeEnabled, let window,
              let scroll = ancestorScrollView() else { return nil }
        var cells: [[String: Any]] = []
        if hasCurrentMoodRead(), !canvas.isHidden {
            let geo = geometry(width: canvas.bounds.width, height: canvas.bounds.height)
            for (index, month) in monthsList.enumerated() {
                for day in 1...daysInMonth(month) {
                    guard let key = writingDayKey(month, day: day), dayEmoteKeys[key] != nil else { continue }
                    let point = canvas.convert(center(monthIndex: index, day: day, geo: geo), to: window)
                    let hit = window.hitTest(point, with: nil)
                    cells.append(["key": key, "x": Double(point.x), "y": Double(point.y),
                                  "hit": hit === canvas || hit?.isDescendant(of: canvas) == true])
                }
            }
        }
        let frame = canvas.convert(canvas.bounds, to: window)
        let mounted = moodTrail.filter { $0.view.superview === canvas && $0.view.image != nil }.count
        var values: [String: Any] = [
            "ready": preparedModel != nil && hasCurrentMoodRead() && !canvas.isHidden,
            "cells": cells, "x": Double(frame.minX), "y": Double(frame.minY),
            "width": Double(frame.width), "height": Double(frame.height),
            "offsetY": Double(scroll.contentOffset.y),
            "maxOffsetY": Double(max(-scroll.adjustedContentInset.top, scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)),
            "minOffsetY": Double(-scroll.adjustedContentInset.top), "scrollEnabled": scroll.isScrollEnabled,
            "panEnabled": scroll.panGestureRecognizer.isEnabled,
            "began": traceProbeBegan, "changed": traceProbeChanged, "ended": traceProbeEnded,
            "images": Array(traceProbeImages).sorted(), "mounted": mounted,
            "acceptedDuringTouch": traceProbeAcceptedDuringTouch,
            "actionRan": traceProbeActionRan, "actionSucceeded": traceProbeActionSucceeded,
            "maxOffsetDelta": Double(traceProbeMaxOffsetDelta),
            "reduceMotion": UIAccessibility.isReduceMotionEnabled
        ]
        if let traceProbeFullscreenRetirement { values["fullscreenRetirement"] = traceProbeFullscreenRetirement }
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func noteProbeMountedImage(key: String, image: UIImageView) {
        guard heatmapTraceProbeEnabled, image.superview === canvas, image.image != nil else { return }
        traceProbeImages.insert(key)
        guard !traceProbeActionRan, onHeatmapTraceProbeAction != nil else { return }
        traceProbeActionRan = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.heatmapTraceProbeEnabled, self.moodGeometry != nil else { return }
            self.traceProbeActionSucceeded = self.onHeatmapTraceProbeAction?() == true
        }
    }

    private func noteProbeScrollDuringTouch() {
        guard heatmapTraceProbeEnabled, let scroll = ancestorScrollView() else { return }
        traceProbeMaxOffsetDelta = max(traceProbeMaxOffsetDelta,
                                       abs(scroll.contentOffset.y - traceProbeInitialOffset))
    }
    #endif
    /// 显示月份（首篇月 → 当前月，至多近 12 个月）；空数组＝零篇涟漪态。
    private var monthsList: [MonthRef] = []
    private var allMonthsList: [MonthRef] = []
    private var todayYear = 0
    private var todayMonth = 0
    private var todayDay = 0
    /// Stable element identity by actual grid key; layout changes only move frames.
    private var accessibilityDaysByKey: [String: BearyHeatmapDayAccessibilityElement] = [:]
    private var orderedAccessibilityDays: [BearyHeatmapDayAccessibilityElement] = []
    private lazy var monthRotor = makeMonthRotor()
    /// 入场连线描画进度（1＝画满）；只在模块入场时从 0 描一次。
    private var lineProgress: CGFloat = 1
    private var lineDisplayLink: CADisplayLink?
    private var lineAnimationStart: CFTimeInterval = 0
    /// 画布高约束：按月数自适应（见 adaptiveCanvasHeight），下部不留空。
    private var canvasHeightConstraint: NSLayoutConstraint?
    /// 卡内边距约束（嵌入统计卡时清零，见 setEmbeddedInCard）。
    private var cardInsetConstraints: [NSLayoutConstraint] = []
    private var monthFormatter = BearyHeatmapView.makeDateFormatter(template: "MMM")

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) { return nil }

    deinit {
        modelWork.cancel()
        lineDisplayLink?.invalidate()
    }

    /// 连写线入场描一次（0.35s easeOut）；减动效直接画满。
    func playEntranceLineAnimation() {
        lineDisplayLink?.invalidate()
        if monthsList.isEmpty, preparedModel == nil, todayYear == 0 {
            pendingEntranceAfterModel = true
            return
        }
        // E uses stationery rules rather than an animated streak graph; cache the completed ink once.
        guard !usesReviewInk, BearyMotion.animated(true), !monthsList.isEmpty else {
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
        addSubview(scopeControl)
        scopeControl.addTarget(self, action: #selector(scopeChanged), for: .valueChanged)
        let cardTap = UITapGestureRecognizer(target: self, action: #selector(cardTapped))
        cardTap.delegate = self
        addGestureRecognizer(cardTap)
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
        canvas.onDraw = { [weak self] context, rect in self?.drawCachedGrid(context: context, rect: rect) }
        addSubview(canvas)
        let tap = UITapGestureRecognizer(target: self, action: #selector(canvasTapped(_:)))
        canvas.addGestureRecognizer(tap)
        moodLongPress.minimumPressDuration = 0.35
        moodLongPress.allowableMovement = 24
        moodLongPress.numberOfTouchesRequired = 1
        moodLongPress.cancelsTouchesInView = false
        moodLongPress.delegate = self
        canvas.addGestureRecognizer(moodLongPress)
        tap.require(toFail: moodLongPress)
        cardTap.require(toFail: moodLongPress)
        canvas.isAccessibilityElement = true
        canvas.accessibilityTraits = .button
        canvas.accessibilityLabel = NSLocalizedString("profile.heatmap.title", comment: "")
        canvas.onActivate = { [weak self] in
            guard let self, !self.isFullscreen, !self.monthsList.isEmpty else { return false }
            return self.presentFullscreen()
        }

        titleLabel.numberOfLines = 0
        summaryLabel.numberOfLines = 0
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summaryLabel.setContentHuggingPriority(.required, for: .horizontal)
        summaryLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(calendarMark)
        let insetConstraints = [
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            calendarMark.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            scopeControl.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            summaryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            summaryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            canvas.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            legendStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            legendStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
        ]
        cardInsetConstraints = insetConstraints
        NSLayoutConstraint.activate(insetConstraints + [
            calendarMark.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: calendarMark.trailingAnchor, constant: BearySpace.sm),
            titleLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).bearyPriority998(),
            titleLabel.trailingAnchor.constraint(equalTo: scopeControl.leadingAnchor, constant: -8),
            scopeControl.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            scopeControl.widthAnchor.constraint(equalToConstant: 104),
            summaryLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            canvas.topAnchor.constraint(equalTo: summaryLabel.bottomAnchor, constant: 8),
            canvas.topAnchor.constraint(greaterThanOrEqualTo: summaryLabel.bottomAnchor, constant: BearySpace.sm),
            canvas.bottomAnchor.constraint(equalTo: legendStack.topAnchor, constant: -BearySpace.sm),
        ])
        legendHeightConstraint = legendStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 20).bearyPriority998()
        legendHeightConstraint?.isActive = true
        canvasHeightConstraint = canvas.heightAnchor.constraint(
            equalToConstant: adaptiveCanvasHeight(monthCount: 0)).bearyPriority998()
        canvasHeightConstraint?.isActive = true
    }

    /// 嵌入统计卡内（2026-12-23 排版审计）：自带卡底/圆角/16 内边距
    /// 与外卡叠成卡中卡、标题错位 16——嵌入时全清，内边距由外卡统一给。
    /// 全屏副本是新实例，不受影响。
    func setEmbeddedInCard() {
        isPaperEmbedded = true
        #if DEBUG
        installHeatmapTraceProbe()
        #endif
        calendarMark.image = BearyReviewPaper.TitleGlyph.heat.image
        calendarMark.contentMode = .scaleAspectFit
        for name in BearyProfilePhotoSource.invalidations {
            NotificationCenter.default.addObserver(self, selector: #selector(hideExpiredRead), name: name, object: nil)
        }
        titleLabel.font = BearyDynamicType.titleBoldFont()
        titleLabel.accessibilityTraits = .header
        summaryLabel.font = BearyDynamicType.cardTitleFont()
        // E 行间：范围摘要单独用暖棕，其余页面仍沿用原有颜色。
        summaryLabel.textColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 255 / 255, green: 185 / 255, blue: 133 / 255, alpha: 1)
                : UIColor(red: 166 / 255, green: 70 / 255, blue: 37 / 255, alpha: 1)
        }
        backgroundColor = .clear
        layer.cornerRadius = 0
        clipsToBounds = false
        cardInsetConstraints.forEach { $0.constant = 0 }
    }

    @objc private func openPaperHeatmap() {
        guard !monthsList.isEmpty, !isHidden, !canvas.isHidden else { return }
        _ = presentFullscreen()
    }

    /// Only the inline Review places its legend and expand action alongside
    /// the lifetime counts. The footer retains the current guarded opening route.
    func takePaperLegend() -> UIStackView {
        if let paperLegendFooter { return paperLegendFooter }
        legendStack.removeFromSuperview()
        legendStack.setContentHuggingPriority(.required, for: .horizontal)
        legendStack.spacing = BearySpace.xs
        legendStack.isHidden = monthsList.isEmpty
        canvas.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true

        let button = BearyHit44Button(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        let expandImage = BearyIconImages.image(named: "icon_expand", pointSize: 17)
            ?? UIImage(systemName: "arrow.up.right.and.arrow.down.left",
                       withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .medium))
        button.setImage(expandImage?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.tintColor = BearyColors.gray
        button.accessibilityLabel = NSLocalizedString("profile.heatmap.title", comment: "")
        button.accessibilityIdentifier = "review.heatmap.expand"
        button.addTarget(self, action: #selector(openPaperHeatmap), for: .touchUpInside)
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let footer = UIStackView(arrangedSubviews: [spacer, legendStack, button])
        footer.axis = .horizontal
        footer.alignment = .center
        paperLegendFooter = footer
        setPaperLegendVisible(!monthsList.isEmpty)
        return footer
    }

    private func setPaperLegendVisible(_ visible: Bool) {
        // The footer belongs to the parent stats stack. Do not collapse its
        // fixed-size 44pt button with a second hidden-arranged-view constraint.
        paperLegendFooter?.alpha = visible ? 1 : 0
        paperLegendFooter?.isUserInteractionEnabled = visible
        paperLegendFooter?.accessibilityElementsHidden = !visible
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            invalidateBitmapCache()
            canvas.setNeedsDisplay()
            reviewInkLegendMarks.forEach { $0.setNeedsDisplay() }
        }
        // 第 28 项：字号档变了重算画布高（轴/月份名随字长）并重绘。
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            canvasHeightConstraint?.constant = adaptiveCanvasHeight(monthCount: monthsList.count)
            invalidateBitmapCache()
            canvas.setNeedsDisplay()
        }
    }

    // MARK: - 数据

    private static func appLocale() -> Locale {
        // 跟 App 内语言（2026-12-21 第18项）：系统档也走
        // BearyLocalizedDate 的中文／英文兜底，不用 Locale.current。
        BearyLocalizedDate.locale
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

    // The rolling review year contains at most twelve distinct months.
    // Its title supplies the interval; each visual month cell need only the
    // localized month name. Keep historical single-month and AX labels intact.
    private var usesCompactReviewMonthLabels: Bool {
        usesReviewInk && scope == .year && monthsList.count > 1
    }

    private func monthGridLabel(_ ref: MonthRef) -> String {
        guard usesCompactReviewMonthLabels,
              let date = Self.noonDate(year: ref.year, month: ref.month, day: 1) else {
            return monthString(ref)
        }
        return monthFormatter.string(from: date)
    }

    private func countText(forCount count: Int) -> String {
        count == 0
            ? NSLocalizedString("profile.heatmap.no_entries", comment: "")
            : NSString.localizedStringWithFormat(NSLocalizedString("profile.heatmap.day_count_format", comment: "") as NSString, count) as String
    }

    /// 全量按各篇自身时区定日计数（与时间线日组同口径，08 R3）：
    /// 供统计卡快照与年度回顾小热力共用。
    static func allDayCounts(from entries: [Entry]) -> [String: Int] {
        BearyHeatmapProjection.make(from: entries).dayCounts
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
        let generation = beginConfigure(visible: !entries.isEmpty)
        let captured = entries
        let work = modelWork
        Self.heatmapModelQueue.async { [weak self, work] in
            guard work.isLatest(generation) else { return }
            let calendar = BearyProfilePersonalLogic.reviewCalendar(entries: captured)
            guard work.isLatest(generation) else { return }
            let projection = BearyHeatmapProjection.make(from: captured, responseKey: BearyBearResponse.currentKey(entry:))
            guard work.isLatest(generation) else { return }
            let timeZone = calendar.timeZone
            guard let today = BearyBeijingDay.todayComponents(timeZone: timeZone) else { return }
            let model = BearyHeatmapGridModel.prepare(
                dayCounts: projection.dayCounts, dayEmoteKeys: projection.dayEmoteKeys,
                todayYear: today.year, todayMonth: today.month, todayDay: today.day)
            guard work.isLatest(generation) else { return }
            DispatchQueue.main.async {
                self?.applyPreparedModel(model, generation: generation, timeZone: timeZone)
            }
        }
    }

    /// 按日计数画首篇月 → 当前月（至多近 12 个月）；零篇出涟漪态。
    /// earliestMs 为旧窗口口径参数，保留签名。
    /// 逐月逐日建模在后台完成；建模期间保留上一份画面与文案，不先清空。
    func configure(dayCounts: [String: Int], earliestMs: Int?, timeZone: TimeZone = TimeZone.current,
                   dayEmoteKeys: [String: String] = [:]) {
        let generation = beginConfigure(visible: !dayCounts.isEmpty)
        let counts = dayCounts
        let emotes = dayEmoteKeys
        let work = modelWork
        Self.heatmapModelQueue.async { [weak self, work] in
            guard work.isLatest(generation) else { return }
            guard let today = BearyBeijingDay.todayComponents(timeZone: timeZone) else { return }
            let model = BearyHeatmapGridModel.prepare(
                dayCounts: counts, dayEmoteKeys: emotes,
                todayYear: today.year, todayMonth: today.month, todayDay: today.day)
            guard work.isLatest(generation) else { return }
            DispatchQueue.main.async {
                self?.applyPreparedModel(model, generation: generation, timeZone: timeZone)
            }
        }
    }

    private func beginConfigure(visible: Bool) -> Int {
        pendingRead = reviewRead
        configureGeneration += 1
        modelWork.replace(with: configureGeneration)
        if isPaperEmbedded {
            admission.begin(generation: configureGeneration, visible: visible)
            if !visible || modelRead?.isCurrent != true {
                concealExpiredModel()
                isHidden = true
            }
        }
        return configureGeneration
    }

    /// 主线程只接收已建好的模型。代次不符则丢弃，旧内容继续显示。
    private func applyPreparedModel(_ model: BearyHeatmapPreparedModel, generation: Int, timeZone: TimeZone) {
        guard BearyHeatmapGridModel.accepts(resultGeneration: generation, currentGeneration: configureGeneration) else { return }
        if isPaperEmbedded {
            guard let pendingRead, pendingRead.isCurrent,
                  admission.mayShow(generation: generation, current: reviewRead === pendingRead,
                                    nonempty: !model.allMonths.isEmpty) else {
                retirePaperHeatmap()
                onPreparedModelApplied?()
                return
            }
            // A refresh of the identical admitted model is not a new gesture.
            // Do not run bitmap invalidation (which also retires the trail) or
            // re-layout the same visible grid while the finger is tracing it.
            if modelRead === pendingRead,
               preserveActiveMoodTrace(model, timeZone: timeZone) {
                #if DEBUG
                if heatmapTraceProbeEnabled, moodGeometry != nil { traceProbeAcceptedDuringTouch += 1 }
                #endif
                return
            }
            modelRead = pendingRead
        }
        preparedModel = model
        dayEmoteKeys = model.dayEmoteKeys
        configuredTimeZone = timeZone
        dayCounts = model.dayCounts
        todayYear = model.todayYear
        todayMonth = model.todayMonth
        todayDay = model.todayDay
        monthFormatter = Self.makeDateFormatter(template: "MMM")
        allMonthsList = model.allMonths.map { MonthRef(year: $0.year, month: $0.month) }
        invalidateBitmapCache()
        applyScopeState()
        lineDisplayLink?.invalidate()
        lineDisplayLink = nil
        lineProgress = 1
        canvas.setNeedsDisplay()
        if isPaperEmbedded {
            guard modelRead?.isCurrent == true else { hideExpiredRead(); return }
            canvas.isHidden = false
            summaryLabel.isHidden = false
            accessibilityElementsHidden = false
            isUserInteractionEnabled = true
            isHidden = false
        }
        onPreparedModelApplied?()
        if pendingEntranceAfterModel {
            pendingEntranceAfterModel = false
            playEntranceLineAnimation()
        }
    }

    /// 首篇月 → 当前月逐月列出，超 12 个月截近 12 个月；无篇返回空。
    private static func displayMonths(dayCounts: [String: Int], todayYear: Int, todayMonth: Int) -> [MonthRef] {
        BearyHeatmapGridModel.displayMonths(dayCounts: dayCounts, todayYear: todayYear, todayMonth: todayMonth)
            .map { MonthRef(year: $0.year, month: $0.month) }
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

    /// 最长连写（自然日连续，跨月不断；按全量 dayCounts 算，与统计卡
    /// 全历史口径一致，不只算近 12 月显示窗，R3-05-02）。dayCounts 键
    /// 为各篇自身时区定日的 yyyy-MM-dd；未来日不计。
    private func longestStreak() -> Int {
        let todayKey = BearyBeijingDay.dayKey(year: todayYear, month: todayMonth, day: todayDay)
        var best = 0
        var run = 0
        var previous: Int?
        for key in dayCounts.keys.sorted() where key <= todayKey && (dayCounts[key] ?? 0) > 0 {
            guard let (y, m, d) = BearyBeijingDay.parseDayKey(key),
                  let number = BearyBeijingDay.dayNumber(year: y, month: m, day: d) else { continue }
            run = (previous == number - 1) ? run + 1 : 1
            best = max(best, run)
            previous = number
        }
        return best
    }

    // MARK: - 几何（三档铺满，恒高）

    /// 每月排数：单月按实际行数（singleMonthRows）、2–5 月 2 排、6 月起 1 排。
    private var rowsPerMonth: Int {
        if usesPaperAtlas { return 4 }
        switch monthsList.count {
        case 1: return singleMonthRows
        case 2...5: return 2
        default: return 1
        }
    }

    /// 每排列数：单月 8 列、2–5 月 16 列、6 月起 31 列。
    private var columnsPerRow: Int {
        if usesPaperAtlas { return 8 }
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
        let needsYearPrefix = !usesCompactReviewMonthLabels && monthsList.contains { $0.year != todayYear }
        let base: CGFloat = needsYearPrefix ? 46 : 32
        let font = BearyDynamicType.captionFont()
        let measured = monthsList.map { (monthGridLabel($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(base, measured.rounded(.up) + 4)
    }

    private struct Geometry {
        var originX: CGFloat
        var pitchX: CGFloat
        var blockHeight: CGFloat
        var rowPitch: CGFloat
        var topInset: CGFloat
        var scale: CGFloat
        var atlas: AtlasGeometry? = nil
    }

    private struct AtlasGeometry {
        let columns: Int
        let tileWidth: CGFloat
        let tileHeight: CGFloat
        let labelHeight: CGFloat
        let gapX: CGFloat
        let gapY: CGFloat
        var strideX: CGFloat { tileWidth + gapX }
        var strideY: CGFloat { tileHeight + gapY }
        func origin(_ index: Int) -> CGPoint {
            CGPoint(x: CGFloat(index % columns) * strideX, y: CGFloat(index / columns) * strideY)
        }
    }

    private func geometry(width: CGFloat, height: CGFloat) -> Geometry {
        let count = max(monthsList.count, 1)
        if usesPaperAtlas {
            let columns = paperAtlasColumns
            let gapX: CGFloat = 17
            let tileWidth = max(8, (width - CGFloat(columns - 1) * gapX) / CGFloat(columns))
            let pitchX = tileWidth / 8
            let atlas = AtlasGeometry(columns: columns, tileWidth: tileWidth,
                tileHeight: paperAtlasTileHeight, labelHeight: paperAtlasLabelHeight, gapX: gapX, gapY: 15)
            return Geometry(originX: pitchX / 2, pitchX: pitchX, blockHeight: atlas.tileHeight,
                rowPitch: paperAtlasPitch, topInset: atlas.labelHeight,
                scale: min(pitchX, paperAtlasPitch) / 17, atlas: atlas)
        }
        if count == 1 {
            let pitchX = width / CGFloat(columnsPerRow)
            let rowPitch = (height - singleLabelHeight) / CGFloat(rowsPerMonth)
            return Geometry(originX: pitchX / 2, pitchX: pitchX,
                            blockHeight: height - singleLabelHeight,
                            rowPitch: rowPitch, topInset: singleLabelHeight,
                            scale: isPaperEmbedded ? 1.4 : min(min(pitchX, rowPitch) / 17, 2.6))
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
        if let atlas = geo.atlas {
            let origin = atlas.origin(monthIndex)
            return CGPoint(x: origin.x + (CGFloat(column) + 0.5) * geo.pitchX,
                           y: origin.y + atlas.labelHeight + (CGFloat(row) + 0.5) * geo.rowPitch)
        }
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

    private func invalidateBitmapCache() {
        clearMoodTrail()
        cachedBitmap = nil
        cachedBitmapKey = nil
    }

    private func bitmapCacheKey(rect: CGRect) -> BearyHeatmapBitmapCacheKey {
        BearyHeatmapBitmapCacheKey(
            width: rect.width,
            height: rect.height,
            scale: traitCollection.displayScale,
            userInterfaceStyle: traitCollection.userInterfaceStyle.rawValue,
            accessibilityContrast: traitCollection.accessibilityContrast.rawValue,
            contentSizeCategory: traitCollection.preferredContentSizeCategory.rawValue,
            localeIdentifier: Self.appLocale().identifier,
            scopeIsMonth: scope == .month,
            isFullscreen: isFullscreen,
            isPaperEmbedded: isPaperEmbedded,
            singleMonthRows: singleMonthRows,
            todayYear: todayYear,
            todayMonth: todayMonth,
            todayDay: todayDay,
            months: monthsList.map { BearyHeatmapMonth(year: $0.year, month: $0.month) },
            dayCounts: dayCounts,
            dayEmoteKeys: dayEmoteKeys)
    }

    /// 相同尺寸／数据／主题复用已渲染位图；入场描线期间仍逐帧直绘。
    private func drawCachedGrid(context: CGContext, rect: CGRect) {
        let key = bitmapCacheKey(rect: rect)
        if BearyHeatmapBitmapCacheKey.shouldReuse(cached: cachedBitmapKey, incoming: key, lineProgress: lineProgress),
           let image = cachedBitmap {
            image.draw(in: rect)
            return
        }
        if BearyHeatmapBitmapCacheKey.canStore(lineProgress: lineProgress), rect.width > 1, rect.height > 1 {
            let format = UIGraphicsImageRendererFormat()
            format.scale = traitCollection.displayScale
            format.opaque = false
            let image = UIGraphicsImageRenderer(size: rect.size, format: format).image { renderer in
                drawGrid(context: renderer.cgContext, rect: CGRect(origin: .zero, size: rect.size))
            }
            cachedBitmap = image
            cachedBitmapKey = key
            image.draw(in: rect)
            return
        }
        drawGrid(context: context, rect: rect)
    }

    // MARK: - Review E (行间)

    private func reviewInkColor(_ level: Int) -> UIColor {
        let dark = traitCollection.userInterfaceStyle == .dark
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch min(max(level, 1), 4) {
        case 1: rgb = dark ? (0.84, 0.59, 0.28) : (0.91, 0.65, 0.30)
        case 2: rgb = dark ? (0.94, 0.55, 0.38) : (0.85, 0.45, 0.32)
        case 3: rgb = dark ? (0.97, 0.74, 0.56) : (0.65, 0.30, 0.18)
        default: return BearyColors.ink.resolvedColor(with: traitCollection)
        }
        return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    private func reviewInkBaseline(_ index: Int, _ day: Int, geo: Geometry) -> CGFloat {
        let mid = center(monthIndex: index, day: day, geo: geo).y
        return min(mid + geo.rowPitch * 0.06, mid + geo.rowPitch / 2 - BearyDynamicType.captionFont().lineHeight - 5)
    }

    private func reviewInkBrushHeight(_ count: Int, geo: Geometry) -> CGFloat {
        let levels: [CGFloat] = [0, 10, 17, 24, 30]
        let base = min(geo.rowPitch * 0.56, geo.rowPitch - BearyDynamicType.captionFont().lineHeight - 5)
        return min(levels[min(max(count, 0), 4)] * min(1.15, geo.pitchX / 38),
                   max(0, base - 3))
    }

    /// One irregular silhouette, with three clipped strokes; stable date seeds.
    private func drawReviewInkMark(_ context: CGContext, at point: CGPoint, width: CGFloat,
                                   height: CGFloat, level: Int, slanted: Bool, seed: UInt64) {
        guard width > 0, height > 0 else { return }
        let color = reviewInkColor(level), rx = width / 2, ry = height / 2
        context.saveGState()
        context.translateBy(x: point.x, y: point.y)
        if slanted { context.concatenate(CGAffineTransform(a: 1, b: 0, c: -0.22, d: 1, tx: 0, ty: 0)) }
        let outline: CGPath
        if slanted {
            let path = CGMutablePath()
            let edge = Self.jitter(seed: seed) * rx * 0.12
            path.move(to: CGPoint(x: -rx + edge, y: ry))
            path.addLine(to: CGPoint(x: -rx, y: -ry * 0.55))
            path.addQuadCurve(to: CGPoint(x: -rx * 0.1, y: -ry), control: CGPoint(x: -rx, y: -ry))
            path.addQuadCurve(to: CGPoint(x: rx, y: -ry * 0.43), control: CGPoint(x: rx, y: -ry))
            path.addLine(to: CGPoint(x: rx * 0.88, y: ry + edge * 0.2))
            path.addLine(to: CGPoint(x: -rx * 0.25, y: ry - abs(edge) * 0.5))
            path.closeSubpath()
            outline = path
        } else {
            outline = handEllipsePath(center: .zero, radiusX: rx, radiusY: ry,
                                      wobble: min(rx, ry) * 0.12, seedBase: seed)
        }
        context.addPath(outline)
        context.setFillColor(color.withAlphaComponent(0.86).cgColor)
        context.fillPath()
        context.addPath(outline)
        context.clip()
        context.setLineCap(.round)
        let ink = BearyColors.ink.resolvedColor(with: traitCollection)
        for i in 0..<3 {
            let x = -rx + width * CGFloat(i + 1) / 4
                + Self.jitter(seed: seed &+ UInt64(i + 20)) * rx * 0.12
            context.move(to: CGPoint(x: x, y: -ry))
            context.addLine(to: CGPoint(x: x + rx * 0.08, y: ry))
            context.setLineWidth(max(0.3, width * 0.08))
            context.setStrokeColor((i == 1 ? ink : color).withAlphaComponent(i == 1 ? 0.17 : 0.48).cgColor)
            context.strokePath()
        }
        context.restoreGState()
    }

    private func drawReviewInkGrid(_ context: CGContext, geometry geo: Geometry,
                                   gridDays: [[(count: Int, future: Bool)]]) {
        let month = scope == .month
        let ink = BearyColors.ink.resolvedColor(with: traitCollection)
        let font = BearyDynamicType.captionFont()
        context.setLineCap(.round)
        for (index, ref) in monthsList.enumerated() {
            if month {
                // Rule ends at the last elapsed date; never draw future cells.
                for start in stride(from: 1, through: daysInMonth(ref), by: columnsPerRow) {
                    guard !gridDays[index][start - 1].future else { break }
                    let end = min(start + columnsPerRow - 1, daysInMonth(ref))
                    guard let last = (start...end).last(where: { !gridDays[index][$0 - 1].future }) else { continue }
                    let a = center(monthIndex: index, day: start, geo: geo)
                    let b = center(monthIndex: index, day: last, geo: geo)
                    let y = reviewInkBaseline(index, start, geo: geo)
                    context.move(to: CGPoint(x: a.x - geo.pitchX / 2, y: y))
                    context.addLine(to: CGPoint(x: b.x + geo.pitchX / 2, y: y))
                    context.setStrokeColor(ink.withAlphaComponent(0.14).cgColor)
                    context.setLineWidth(0.8)
                    context.strokePath()
                }
            }
            for day in 1...daysInMonth(ref) where !gridDays[index][day - 1].future {
                let n = gridDays[index][day - 1].count
                let point = inkPoint(index, day, geo: geo)
                let current = ref.year == todayYear && ref.month == todayMonth && day == todayDay
                if month {
                    let base = reviewInkBaseline(index, day, geo: geo)
                    if n == 0 {
                        context.move(to: CGPoint(x: point.x - 2, y: base - 0.7))
                        context.addLine(to: CGPoint(x: point.x + 2, y: base - 0.7))
                        context.setLineWidth(1.4)
                        context.setStrokeColor(ink.withAlphaComponent(0.36).cgColor)
                        context.strokePath()
                    } else {
                        drawReviewInkMark(context, at: point, width: min(geo.pitchX * 0.38, 15),
                                          height: reviewInkBrushHeight(n, geo: geo), level: n, slanted: true,
                                          seed: seed(ref, day: day, layer: 1, vertex: 0))
                    }
                    let number = String(day) as NSString
                    let size = number.size(withAttributes: [.font: font])
                    let scale = min(1, max(1, geo.pitchX - 6) / max(1, size.width))
                    let textCenter = CGPoint(x: point.x, y: base + 4 + size.height / 2)
                    context.saveGState()
                    context.translateBy(x: textCenter.x, y: textCenter.y)
                    context.scaleBy(x: scale, y: 1)
                    number.draw(at: CGPoint(x: -size.width / 2, y: -size.height / 2),
                                withAttributes: [.font: font, .foregroundColor: n == 0 && !current ? BearyColors.gray : ink])
                    context.restoreGState()
                    if current {
                        let circle = handEllipsePath(center: textCenter,
                                                     radiusX: max(1, min(geo.pitchX / 2 - 1, size.width * scale / 2 + 4)),
                                                     radiusY: size.height / 2 + 2,
                                                     wobble: 0.5, seedBase: seed(ref, day: day, layer: 3, vertex: 0))
                        context.addPath(circle)
                        context.setStrokeColor(BearyColors.orange.cgColor)
                        context.setLineWidth(1.5)
                        context.strokePath()
                    }
                } else {
                    let levels: [CGFloat] = [0, 6, 7, 8, 9]
                    let width = min(geo.pitchX * 0.58, (n == 0 ? 2.5 : levels[min(n, 4)]) * geo.scale)
                    if n == 0 {
                        context.addPath(handDotPath(center: point, radius: width / 2, wobble: 0.1,
                                                    ref: ref, day: day, layer: 0))
                        context.setFillColor(ink.withAlphaComponent(0.30).cgColor)
                        context.fillPath()
                    } else {
                        drawReviewInkMark(context, at: point, width: width, height: width * 0.75,
                                          level: n, slanted: false,
                                          seed: seed(ref, day: day, layer: 1, vertex: 0))
                    }
                    if current {
                        let ring = handEllipsePath(center: point,
                                                   radiusX: min(geo.pitchX * 0.48, width / 2 + 2),
                                                   radiusY: min(geo.rowPitch * 0.47, width / 2 + 1.5),
                                                   wobble: 0.25, seedBase: seed(ref, day: day, layer: 3, vertex: 0))
                        context.addPath(ring)
                        context.setStrokeColor(BearyColors.orange.cgColor)
                        context.setLineWidth(1)
                        context.strokePath()
                    }
                }
            }
        }
    }

    /// Only the four marks change; keep the actual shared legend stack and labels.
    private func updateReviewInkLegend() {
        guard usesReviewInk else { return }
        if reviewInkLegendMarks.isEmpty {
            let oldMarks = Array(legendStack.arrangedSubviews.dropFirst().dropLast())
            for mark in oldMarks {
                legendStack.removeArrangedSubview(mark)
                mark.removeFromSuperview()
            }
            for level in 1...4 {
                let mark = BearyHeatmapCanvasView()
                mark.translatesAutoresizingMaskIntoConstraints = false
                mark.backgroundColor = .clear
                mark.isOpaque = false
                mark.isAccessibilityElement = false
                mark.isUserInteractionEnabled = false
                mark.onDraw = { [weak self] context, rect in
                    guard let self else { return }
                    let month = self.scope == .month
                    let height: CGFloat = month ? [5, 9, 13, 17][level - 1] : [5, 6, 7, 8][level - 1]
                    let width: CGFloat = month ? 7 : height + 1
                    self.drawReviewInkMark(context, at: CGPoint(x: rect.midX, y: rect.maxY - height / 2 - 1),
                                           width: width, height: height, level: level,
                                           slanted: true, seed: UInt64(level * 67))
                }
                legendStack.insertArrangedSubview(mark, at: level)
                NSLayoutConstraint.activate([
                    mark.widthAnchor.constraint(equalToConstant: 11),
                    mark.heightAnchor.constraint(equalToConstant: 19),
                ])
                reviewInkLegendMarks.append(mark)
            }
        }
        reviewInkLegendMarks.forEach { $0.setNeedsDisplay() }
    }

    private func inkPoint(_ index: Int, _ day: Int, geo: Geometry) -> CGPoint {
        var point = center(monthIndex: index, day: day, geo: geo)
        if usesReviewInk {
            if scope == .month {
                let base = reviewInkBaseline(index, day, geo: geo)
                point.y = base - reviewInkBrushHeight(count(monthsList[index], day: day), geo: geo) / 2
            }
            return point
        }
        if isPaperEmbedded && monthsList.count == 1 {
            point.y -= geo.rowPitch / 2 - 12
            point.y += Self.jitter(seed: seed(monthsList[index], day: day, layer: 7, vertex: 0)) * 3
        }
        return point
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
        if let atlas = geo.atlas {
            for (index, ref) in monthsList.enumerated() {
                let origin = atlas.origin(index)
                let text = monthGridLabel(ref) as NSString
                let size = text.size(withAttributes: [.font: monthFont])
                let scale = min(1, atlas.tileWidth / max(1, size.width))
                context.saveGState()
                context.translateBy(x: origin.x, y: origin.y)
                context.scaleBy(x: scale, y: scale)
                text.draw(at: .zero, withAttributes: [.font: monthFont, .foregroundColor: BearyColors.gray])
                context.restoreGState()
            }
        } else if monthsList.count == 1, let ref = monthsList.first {
            if singleLabelHeight > 0 {
                let text = monthString(ref) as NSString
                text.draw(at: CGPoint(x: 0, y: 2),
                          withAttributes: [.font: monthFont, .foregroundColor: BearyColors.gray])
            }
        } else {
            for (index, ref) in monthsList.enumerated() {
                let text = monthGridLabel(ref) as NSString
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
        // Resolve date keys and counts once per draw, rather than formatting the
        // same dates again for both line passes and every point.
        // 建模已在后台完成时直接用预建格；否则保持旧的逐日回落，绘制结果相同。
        let gridDays: [[(count: Int, future: Bool)]]
        if let preparedModel {
            let cells = scope == .month ? preparedModel.monthGrid : preparedModel.yearGrid
            if cells.count == monthsList.count {
                gridDays = cells.map { row in row.map { (count: $0.count, future: $0.future) } }
            } else {
                gridDays = monthsList.map { ref in
                    (1...daysInMonth(ref)).map { day in
                        let key = BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)
                        return (count: dayCounts[key] ?? 0, future: isFuture(ref, day: day))
                    }
                }
            }
        } else {
            gridDays = monthsList.map { ref in
                (1...daysInMonth(ref)).map { day in
                    let key = BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)
                    return (count: dayCounts[key] ?? 0, future: isFuture(ref, day: day))
                }
            }
        }
        let dated = isPaperEmbedded && monthsList.count == 1
        if usesReviewInk {
            drawReviewInkGrid(context, geometry: geo, gridDays: gridDays)
        } else {
        let paper = dated || geo.atlas != nil
        func hasSegment(monthIndex: Int, day: Int) -> Bool {
            if isPaperEmbedded && scope == .year { return false }
            let days = gridDays[monthIndex]
            return (day - 1) % columnsPerRow != columnsPerRow - 1
                && !days[day].future && days[day - 1].count > 0 && days[day].count > 0
        }
        var totalSegments = 0
        for (index, ref) in monthsList.enumerated() {
            for day in 1..<daysInMonth(ref) where hasSegment(monthIndex: index, day: day) {
                totalSegments += 1
            }
        }
        var segmentIndex = 0
        for (index, ref) in monthsList.enumerated() {
            for day in 1..<daysInMonth(ref) {
                guard hasSegment(monthIndex: index, day: day) else { continue }
                defer { segmentIndex += 1 }
                let segmentStart = totalSegments > 0 ? CGFloat(segmentIndex) / CGFloat(totalSegments) : 0
                guard lineProgress > segmentStart else { continue }
                let segmentFraction = totalSegments > 0
                    ? ((lineProgress - segmentStart) * CGFloat(totalSegments)).clampedToUnit : 1
                let a = inkPoint(index, day, geo: geo)
                let b = inkPoint(index, day + 1, geo: geo)
                let end = CGPoint(x: a.x + (b.x - a.x) * segmentFraction, y: a.y + (b.y - a.y) * segmentFraction)
                let path = CGMutablePath()
                path.move(to: a)
                for step in 1...2 {
                    let t = CGFloat(step) / 3
                    guard t < segmentFraction else { break }
                    let wobble = Self.jitter(seed: seed(ref, day: day, layer: 7, vertex: step)) * 0.35 * geo.scale
                    path.addLine(to: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + wobble))
                }
                path.addLine(to: end)
                context.addPath(path)
                context.setStrokeColor(BearyColors.alpha(ink, dated ? 0.8 : 0.38).cgColor)
                context.setLineWidth(dated ? 1.8 : 0.9 * geo.scale)
                context.strokePath()
            }
        }
        // 点：半径随篇数与档位缩放，铅笔主层＋蜡笔内层（clip 内缩放错位）。
        for (index, ref) in monthsList.enumerated() {
            for day in 1...daysInMonth(ref) where !gridDays[index][day - 1].future {
                let c = inkPoint(index, day, geo: geo)
                let n = gridDays[index][day - 1].count
                if dated {
                    let current = day == todayDay && ref.year == todayYear && ref.month == todayMonth
                    let font = current ? BearyDynamicType.sectionTitleFont() : monthFont
                    let number = String(day) as NSString
                    let width = number.size(withAttributes: [.font: font]).width
                    let scale = min(1, (geo.pitchX - 2) / max(1, width))
                    context.saveGState()
                    context.translateBy(x: c.x, y: CGFloat((day - 1) / columnsPerRow) * geo.rowPitch + 21)
                    context.scaleBy(x: scale, y: scale)
                    number.draw(at: CGPoint(x: -width / 2, y: 0), withAttributes: [
                        .font: font, .foregroundColor: n == 0 && !current ? BearyColors.gray : ink,
                    ])
                    context.restoreGState()
                }
                if n == 0 {
                    let path = handDotPath(center: c, radius: dated ? 1.75 : (geo.atlas != nil ? 1.8 : 1.0 * geo.scale), wobble: 0.15 * geo.scale,
                                           ref: ref, day: day, layer: 0)
                    context.addPath(path)
                    context.setFillColor(BearyColors.alpha(ink, paper ? 0.26 : 0.18).cgColor)
                    context.fillPath()
                    continue
                }
                let radius: CGFloat = [2.2, 2.8, 3.4, 4.0][min(n, 4) - 1] * geo.scale
                let wobble: CGFloat = [0.35, 0.45, 0.5, 0.5][min(n, 4) - 1] * geo.scale
                let alpha: CGFloat = paper ? 0.94 : [0.55, 0.62, 0.70, 0.78][min(n, 4) - 1]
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
        if !dated, let todayIndex = monthsList.firstIndex(of: MonthRef(year: todayYear, month: todayMonth)) {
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
        }
        // 底部日期轴：6 月起 31 列档标 1／10／20／31；单月档只标 1／31。
        let axisFont = BearyDynamicType.captionFont()
        if geo.atlas == nil && monthsList.count >= 6 {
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

    @objc private func scopeChanged() {
        clearMoodTrail()
        scope = scopeControl.selectedSegmentIndex == 0 ? .month : .year
        guard todayYear > 0 else { notifyScopeChangeDeferred(); return }
        applyScopeState()
        invalidateBitmapCache()
        canvas.setNeedsDisplay()
        notifyScopeChangeDeferred()
    }

    /// 容器刷新（refreshFooter 重排祖先 frame）延到下一 runloop：
    /// valueChanged 同步重排发生在分段器 tracking 收尾期，会取消触摸或
    /// 把已切换的选中态打回；默认本月时点本月无状态变化看不出来，
    /// 只有切全年需要完整提交，故表现为只有全年切不动。
    /// 延后读当前 scope，快速连切只落最终档。
    private func notifyScopeChangeDeferred() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onScopeChange?(self.scope)
            UIView.animate(withDuration: BearyMotion.animated(true) ? BearyMotion.normal : 0) {
                self.superview?.layoutIfNeeded()
            }
        }
    }

    func setScope(_ newScope: Scope) {
        scope = newScope
        scopeControl.selectedSegmentIndex = newScope == .month ? 0 : 1
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldReceive touch: UITouch) -> Bool {
        // 分段器内部段视图不是 UIControl 本身，只查 touch.view 会漏：
        // 整卡 tap 抢走触摸、取消分段器 tracking，本月/全年切不动
        // （2026-12-23 真机）。沿祖先链查到本卡为止。
        var view = touch.view
        while let current = view, current !== self {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    /// 已开滚的立即拖动不抢；静止按住时允许滚动 pan 已失败的状态。
    /// 仅长按真正开始后锁定最近的滚动 pan。
    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === moodLongPress else { return true }
        return traceMoodMayBegin()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // Only the native ancestor pan may coexist, so a stationary hold is
        // not disqualified just because its scroll recognizer failed.
        guard let pan = ancestorScrollView()?.panGestureRecognizer else { return false }
        return (gestureRecognizer === moodLongPress && otherGestureRecognizer === pan)
            || (gestureRecognizer === pan && otherGestureRecognizer === moodLongPress)
    }

    private func hasCurrentMoodRead() -> Bool {
        if isFullscreen, let fullscreenMoodReadIsCurrent { return fullscreenMoodReadIsCurrent() }
        return !isPaperEmbedded || (reviewRead === modelRead && modelRead?.isCurrent == true)
    }

    private func traceMoodMayBegin() -> Bool {
        guard hasCurrentMoodRead(), !isHidden, !canvas.isHidden,
              canvas.bounds.width > 0, canvas.bounds.height > 0,
              preparedModel?.hasTraceableMood(inYear: scope == .year) == true
        else { return false }
        if let scroll = ancestorScrollView() {
            // Never hijack an already moving scroller. Do not use isTracking:
            // a stationary finger belongs to the hold recognizer.
            let pan = scroll.panGestureRecognizer
            if scroll.isDragging || scroll.isDecelerating || pan.state == .began || pan.state == .changed { return false }
        }
        return true
    }

    private func preserveActiveMoodTrace(_ model: BearyHeatmapPreparedModel, timeZone: TimeZone) -> Bool {
        // This runs only after current-generation admission and exact original
        // model/pending ticket identity. Changed geometry or data still retire.
        (moodGeometry != nil || !moodTrail.isEmpty)
            && !pendingEntranceAfterModel && !isHidden && !canvas.isHidden
            && isUserInteractionEnabled && !accessibilityElementsHidden
            && moodCanvasSize == canvas.bounds.size
            && configuredTimeZone == timeZone && monthFormatter.locale == Self.appLocale()
            && preparedModel == model
    }

    private func lockMoodScroll() {
        guard let scroll = ancestorScrollView(), scroll.isScrollEnabled,
              scroll.panGestureRecognizer.isEnabled else { return }
        // Disable only this pan after the long press wins; do not toggle the
        // entire scroll view or revive an already-disabled scroller.
        let pan = scroll.panGestureRecognizer
        moodLockedPan = pan
        pan.isEnabled = false
    }

    private func unlockMoodScroll() {
        let pan = moodLockedPan
        moodLockedPan = nil
        pan?.isEnabled = true
    }

    private func ancestorScrollView() -> UIScrollView? {
        var view = superview
        while let current = view {
            if let scroll = current as? UIScrollView { return scroll }
            view = current.superview
        }
        return nil
    }

    @objc private func traceMood(_ press: UILongPressGestureRecognizer) {
        guard hasCurrentMoodRead() else { clearMoodTrail(); return }
        let point = press.location(in: canvas)
        switch press.state {
        case .began:
            guard traceMoodMayBegin() else { return }
            // began 即锁滚动：划过期间画布不动，采样坐标与几何一致；
            // ended/cancelled/failed 与离窗统一在 clearMoodTrail 解锁。
            let geo = geometry(width: canvas.bounds.width, height: canvas.bounds.height)
            guard geo.pitchX > 0, geo.rowPitch > 0 else { return }
            moodCanvasSize = canvas.bounds.size
            moodGeometry = geo
            previousMoodPoint = point
            lockMoodScroll()
            #if DEBUG
            if heatmapTraceProbeEnabled {
                traceProbeBegan += 1
                traceProbeInitialOffset = ancestorScrollView()?.contentOffset.y ?? 0
                traceProbeMaxOffsetDelta = 0
            }
            #endif
        case .changed, .ended:
            #if DEBUG
            if heatmapTraceProbeEnabled, moodGeometry != nil {
                if press.state == .changed { traceProbeChanged += 1 }
                noteProbeScrollDuringTouch()
            }
            #endif
            break
        default:
            clearMoodTrail()
            return
        }
        guard let geo = moodGeometry, geo.pitchX > 0, geo.rowPitch > 0 else { return }
        // Sample between callbacks so a quick sweep still visits narrow year cells.
        let start = previousMoodPoint ?? point
        let dx = point.x - start.x, dy = point.y - start.y
        let steps = min(80, max(1, Int(ceil(2 * max(abs(dx) / geo.pitchX, abs(dy) / geo.rowPitch)))))
        for step in 0...steps {
            let t = CGFloat(step) / CGFloat(steps)
            visitMood(at: CGPoint(x: start.x + dx * t, y: start.y + dy * t), geo: geo)
        }
        previousMoodPoint = canvas.bounds.contains(point) ? point : nil
        if press.state == .ended {
            #if DEBUG
            if heatmapTraceProbeEnabled { traceProbeEnded += 1 }
            #endif
            leaveMood()
            moodGeometry = nil
            previousMoodPoint = nil
            unlockMoodScroll()
        }
    }

    private func visitMood(at point: CGPoint, geo: Geometry) {
        guard canvas.bounds.contains(point) else { leaveMood(); return }
        let index: Int, day: Int
        if let atlas = geo.atlas {
            let tileX = Int(floor(point.x / atlas.strideX))
            let tileY = Int(floor(point.y / atlas.strideY))
            guard (0..<atlas.columns).contains(tileX), tileY >= 0 else { leaveMood(); return }
            index = tileY * atlas.columns + tileX
            let origin = atlas.origin(index)
            let x = point.x - origin.x, y = point.y - origin.y - atlas.labelHeight
            guard x >= 0, x < atlas.tileWidth, y >= 0, y < geo.rowPitch * 4 else {
                leaveMood(); return
            }
            day = Int(y / geo.rowPitch) * 8 + Int(x / geo.pitchX) + 1
        } else {
            let row = Int(floor((point.y - geo.topInset) / geo.rowPitch))
            let column = Int(floor((point.x - geo.originX) / geo.pitchX + 0.5))
            guard row >= 0, (0..<columnsPerRow).contains(column) else { leaveMood(); return }
            index = row / rowsPerMonth
            day = row % rowsPerMonth * columnsPerRow + column + 1
        }
        guard monthsList.indices.contains(index),
              let key = writingDayKey(monthsList[index], day: day), let mood = dayEmoteKeys[key] else {
            leaveMood()
            return
        }
        guard key != activeMoodDay else { return }
        leaveMood()
        let side = min(max(geo.pitchX, geo.rowPitch) * 0.92, isPaperEmbedded && scope == .month ? 20 : 22 * geo.scale)
        let size = CGSize(width: side, height: side)
        let dark = traitCollection.userInterfaceStyle == .dark
        guard let image = BearyEmoteImages.image(for: mood, dark: dark)
            ?? BearyEmoteView.renderedStaticImage(for: mood, dark: dark, size: size) else { return }
        if let old = moodTrail.firstIndex(where: { $0.key == key }) {
            moodTrail.remove(at: old).view.removeFromSuperview()
        }
        if moodTrail.count >= 12 { moodTrail.removeFirst().view.removeFromSuperview() }
        let icon = UIImageView(image: image)
        icon.isAccessibilityElement = false
        icon.contentMode = .scaleAspectFit
        icon.bounds = CGRect(origin: .zero, size: size)
        icon.center = inkPoint(index, day, geo: geo)
        canvas.addSubview(icon)
        moodTrail.append((key, icon))
        activeMoodDay = key
        #if DEBUG
        noteProbeMountedImage(key: key, image: icon)
        #endif
    }

    private func leaveMood() {
        guard let key = activeMoodDay, let icon = moodTrail.last?.view else { return }
        activeMoodDay = nil
        guard BearyMotion.animated(true) else {
            moodTrail.removeLast().view.removeFromSuperview()
            return
        }
        UIView.animate(withDuration: BearyMotion.screen, delay: 0.08, options: [.allowUserInteraction, .curveEaseIn]) {
            icon.alpha = 0
        } completion: { [weak self] _ in
            icon.removeFromSuperview()
            self?.moodTrail.removeAll { $0.key == key && $0.view === icon }
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clearMoodTrail() }
    }

    fileprivate func clearMoodTrailForPresentationRetirement() { clearMoodTrail() }

    private func clearMoodTrail() {
        unlockMoodScroll()
        activeMoodDay = nil
        previousMoodPoint = nil
        moodGeometry = nil
        moodTrail.forEach { $0.view.removeFromSuperview() }
        moodTrail.removeAll()
    }

    private var presentingFullscreen = false

    fileprivate func isCurrentMoodPresentation(_ revision: UInt64) -> Bool {
        moodPresentationRevision == revision
    }

    fileprivate func releaseFullscreen(_ controller: BearyHeatmapFullscreenViewController) {
        if activeFullscreen === controller { activeFullscreen = nil }
    }

    private func retireMoodPresentation() {
        moodPresentationRevision &+= 1
        // Keep the weak registration until actual dismissal, so a second tap
        // cannot present over a retiring controller. Retirement is synchronous
        // and idempotent even when both source and durable observers fire.
        activeFullscreen?.retireFromSource()
    }

    @objc private func cardTapped() {
        guard !isFullscreen, !monthsList.isEmpty else { return }
        presentFullscreen()
    }

    @discardableResult
    private func presentFullscreen() -> Bool {
        guard !presentingFullscreen, hasCurrentMoodRead(), activeFullscreen == nil else { return false }
        presentingFullscreen = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.presentingFullscreen = false
        }
        var responder: UIResponder? = self
        while let next = responder?.next {
            if let vc = next as? UIViewController {
                moodPresentationRevision &+= 1
                let full = BearyHeatmapFullscreenViewController(source: self)
                activeFullscreen = full
                full.modalPresentationStyle = isPaperEmbedded ? .overFullScreen : .fullScreen
                vc.present(full, animated: false)
                return true
            }
            responder = next
        }
        return false
    }

    /// 全屏副本：同数据同范围，点格回调先关全屏再跳当天。
    func makeFullscreenCopy(onSelect: @escaping (String) -> Void) -> BearyHeatmapView {
        let copy = BearyHeatmapView()
        copy.isFullscreen = true
        copy.isReviewInkExpansion = usesReviewInk
        #if DEBUG
        copy.installHeatmapTraceProbe()
        copy.onHeatmapTraceProbeAction = onHeatmapTraceProbeAction
        #endif
        copy.titleLabel.font = BearyDynamicType.titleBoldFont()
        copy.titleLabel.accessibilityTraits = .header
        copy.layer.cornerRadius = 0
        copy.setScope(scope)
        copy.onScopeChange = { [weak self, read = modelRead] newScope in
            guard read?.isCurrent != false else { return }
            self?.setScope(newScope)
            self?.scopeChangedFromFullscreen()
            // 回顾页脚部高度是 frame 现算：全屏里切了范围，源卡高度已变，
            // 通知容器重算，免得关全屏后模块重叠/点按错位。
            self?.onScopeChange?(newScope)
        }
        copy.onSelectDay = onSelect
        // 源卡模型已建好时直接落到全屏副本，避免再等一轮后台建模闪空。
        if let preparedModel {
            copy.configureGeneration = 1
            copy.applyPreparedModel(preparedModel, generation: 1, timeZone: configuredTimeZone)
        } else {
            copy.configure(dayCounts: dayCounts, earliestMs: nil, timeZone: configuredTimeZone,
                           dayEmoteKeys: dayEmoteKeys)
        }
        return copy
    }

    private func scopeChangedFromFullscreen() {
        guard todayYear > 0 else { return }
        applyScopeState()
        invalidateBitmapCache()
        canvas.setNeedsDisplay()
    }

    /// Configure and either scope control must commit the same geometry and accessibility state.
    private func applyScopeState() {
        // 选中态与 scope 幂等对齐：后台建模/容器刷新后重走本函数时，
        // 分段器不得停在旧档与画面范围不一致。程序化赋值不发 valueChanged。
        let segmentIndex = scope == .month ? 0 : 1
        if scopeControl.selectedSegmentIndex != segmentIndex {
            scopeControl.selectedSegmentIndex = segmentIndex
        }
        monthsList = scope == .month && !allMonthsList.isEmpty
            ? [MonthRef(year: todayYear, month: todayMonth)] : allMonthsList
        if monthsList.count == 1, let ref = monthsList.first {
            let elapsedDays = (ref.year == todayYear && ref.month == todayMonth) ? todayDay : daysInMonth(ref)
            singleMonthRows = max(1, min(4, (elapsedDays + columnsPerRow - 1) / columnsPerRow))
        } else {
            singleMonthRows = 4
        }
        updateReviewInkLegend()
        legendStack.isHidden = monthsList.isEmpty
        legendHeightConstraint?.constant = monthsList.isEmpty ? 0 : 20
        let summary: String? = monthsList.isEmpty ? nil : (scope == .month
            ? monthSummary(monthsList[0])
            : String(format: NSLocalizedString("profile.heatmap.summary_format", comment: ""),
                     NSString.localizedStringWithFormat(
                        NSLocalizedString("profile.stats.total_value", comment: "") as NSString, rangeTotal()) as String,
                     NSString.localizedStringWithFormat(
                        NSLocalizedString("profile.stats.longest_streak_value", comment: "") as NSString, longestStreak()) as String))
        if isPaperEmbedded {
            titleLabel.text = NSLocalizedString("profile.heatmap.title", comment: "")
            if scope == .month {
                summaryLabel.text = monthsList.first.map { paperMonthSummary($0) }
            } else if let first = monthsList.first {
                let total = NSString.localizedStringWithFormat(
                    NSLocalizedString("profile.stats.total_value", comment: "") as NSString, rangeTotal()) as String
                if monthsList.count == 1 {
                    summaryLabel.text = monthString(first) + " · " + total
                } else {
                    summaryLabel.text = String(
                        format: NSLocalizedString("profile.heatmap.paper_recent_months_summary", comment: ""),
                        monthsList.count, total)
                }
            } else {
                summaryLabel.text = nil
            }
            setPaperLegendVisible(!monthsList.isEmpty)
        } else {
            titleLabel.text = NSLocalizedString("profile.heatmap.title", comment: "")
            summaryLabel.text = summary
        }
        canvasHeightConstraint?.constant = adaptiveCanvasHeight(monthCount: monthsList.count)
        rebuildCanvasAccessibility()
    }

    @objc private func canvasTapped(_ gesture: UITapGestureRecognizer) {
        guard !monthsList.isEmpty else { return }
        if !isFullscreen { presentFullscreen(); return }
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
        if let key = writingDayKey(ref, day: day) { _ = openWritingDay(key) }
    }

    private func writingDayKey(_ ref: MonthRef, day: Int) -> String? {
        guard (1...daysInMonth(ref)).contains(day), !isFuture(ref, day: day),
              count(ref, day: day) > 0 else { return nil }
        return BearyBeijingDay.dayKey(year: ref.year, month: ref.month, day: day)
    }

    @discardableResult
    private func openWritingDay(_ key: String) -> Bool {
        guard isFullscreen, let (year, month, day) = BearyBeijingDay.parseDayKey(key),
              let ref = monthsList.first(where: { $0.year == year && $0.month == month }),
              writingDayKey(ref, day: day) == key, let onSelectDay else { return false }
        onSelectDay(key)
        return true
    }

    private func makeMonthRotor() -> UIAccessibilityCustomRotor {
        UIAccessibilityCustomRotor(name: NSLocalizedString("profile.heatmap.month_rotor", comment: "")) { [weak self] predicate in
            guard let self, self.isFullscreen, !self.orderedAccessibilityDays.isEmpty else { return nil }
            let current = (predicate.currentItem.targetElement as? BearyHeatmapDayAccessibilityElement)
                .flatMap { element in self.monthIndex(forDayKey: element.dayKey) }
            let step: Int
            switch predicate.searchDirection {
            case .next: step = 1
            case .previous: step = -1
            @unknown default: return nil
            }
            var target = (current ?? (step == 1 ? -1 : self.monthsList.count)) + step
            while self.monthsList.indices.contains(target) {
                if let first = self.orderedAccessibilityDays.first(where: { self.monthIndex(forDayKey: $0.dayKey) == target }) {
                    return UIAccessibilityCustomRotorItemResult(targetElement: first, targetRange: nil)
                }
                target += step
            }
            return nil
        }
    }

    private func monthIndex(forDayKey key: String) -> Int? {
        guard let (year, month, _) = BearyBeijingDay.parseDayKey(key) else { return nil }
        return monthsList.firstIndex(where: { $0.year == year && $0.month == month })
    }

    private func rebuildCanvasAccessibility() {
        if !isFullscreen || monthsList.isEmpty {
            accessibilityDaysByKey = [:]
            orderedAccessibilityDays = []
            canvas.accessibilityElements = nil
            canvas.accessibilityCustomRotors = nil
            canvas.isAccessibilityElement = true
            canvas.accessibilityTraits = isFullscreen || monthsList.isEmpty ? .staticText : .button
            canvas.accessibilityLabel = monthsList.last.map { monthSummary($0) }
                ?? (NSLocalizedString("profile.heatmap.title", comment: "")
                    + NSLocalizedString("profile.heatmap.no_entries_suffix", comment: ""))
            return
        }
        var next: [BearyHeatmapDayAccessibilityElement] = []
        var nextByKey: [String: BearyHeatmapDayAccessibilityElement] = [:]
        for ref in monthsList {
            for day in 1...daysInMonth(ref) {
                guard let key = writingDayKey(ref, day: day) else { continue }
                let element = accessibilityDaysByKey[key] ?? BearyHeatmapDayAccessibilityElement(dayKey: key, container: canvas)
                // Use the named diary day, not a formatted absolute timestamp
                // that might shift when the viewing timezone changes.
                guard let date = BearyLocalizedDate.dateFromComponents(year: ref.year, month: ref.month, day: day, timeZone: BearyLocalizedDate.gmt8) else { continue }
                let dayText = BearyLocalizedDate.yearMonthDayString(from: date, timeZone: BearyLocalizedDate.gmt8)
                element.accessibilityLabel = String(format: NSLocalizedString("profile.heatmap.month_summary_format", comment: ""),
                                                    dayText, countText(forCount: count(ref, day: day)))
                // The existing projection includes responses only when allowed.
                // Unknown keys remain unspoken, never leak a raw identifier.
                element.accessibilityValue = dayEmoteKeys[key].flatMap { BearyText.moodNames[$0] }
                element.accessibilityCustomRotors = [monthRotor]
                element.onActivate = { [weak self] item in
                    guard let self, self.accessibilityDaysByKey[item.dayKey] === item else { return false }
                    return self.openWritingDay(item.dayKey)
                }
                next.append(element)
                nextByKey[key] = element
            }
        }
        let changed = next.map(\.dayKey) != orderedAccessibilityDays.map(\.dayKey)
        accessibilityDaysByKey = nextByKey
        orderedAccessibilityDays = next
        canvas.isAccessibilityElement = next.isEmpty
        canvas.accessibilityTraits = .staticText
        canvas.accessibilityLabel = next.isEmpty ? monthsList.last.map { monthSummary($0) } : nil
        canvas.accessibilityCustomRotors = next.isEmpty ? nil : [monthRotor]
        if changed || (next.isEmpty && canvas.accessibilityElements != nil) {
            canvas.accessibilityElements = next.isEmpty ? nil : next
        }
        updateAccessibilityDayFrames()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if moodCanvasSize != canvas.bounds.size {
            clearMoodTrail()
            moodCanvasSize = canvas.bounds.size
        }
        updateAccessibilityDayFrames()
    }

    private func updateAccessibilityDayFrames() {
        guard isFullscreen, !orderedAccessibilityDays.isEmpty,
              canvas.bounds.width > 0, canvas.bounds.height > 0 else { return }
        let geo = geometry(width: canvas.bounds.width, height: canvas.bounds.height)
        guard geo.pitchX > 0, geo.rowPitch > 0 else { return }
        for element in orderedAccessibilityDays {
            guard let monthIndex = monthIndex(forDayKey: element.dayKey),
                  let (_, _, day) = BearyBeijingDay.parseDayKey(element.dayKey) else { continue }
            let point = center(monthIndex: monthIndex, day: day, geo: geo)
            // The custom grid draws in the same coordinates even with RTL;
            // don't mirror the AX frames independently of the rendered dates.
            let frame = CGRect(x: point.x - geo.pitchX / 2, y: point.y - geo.rowPitch / 2,
                               width: geo.pitchX, height: geo.rowPitch).intersection(canvas.bounds)
            element.accessibilityFrameInContainerSpace = frame
        }
    }

    private func paperMonthSummary(_ ref: MonthRef) -> String {
        let total = (1...daysInMonth(ref)).reduce(0) { sum, day in
            sum + (isFuture(ref, day: day) ? 0 : count(ref, day: day))
        }
        return String(format: NSLocalizedString("profile.heatmap.paper_month_summary", comment: ""),
                      monthString(ref), NSString.localizedStringWithFormat(
                          NSLocalizedString("profile.stats.total_value", comment: "") as NSString, total) as String)
    }

    private func monthSummary(_ ref: MonthRef) -> String {
        var total = 0
        for day in 1...daysInMonth(ref) where !isFuture(ref, day: day) {
            total += count(ref, day: day)
        }
        // 转子朗读用完整年份，不读视觉缩写「26·1月」（R3-02-2）。
        let spokenMonth = ref.year == todayYear ? monthString(ref)
            : "\(ref.year)·\(monthFormatter.string(from: Self.noonDate(year: ref.year, month: ref.month, day: 1) ?? Date()))"
        return String(
            format: NSLocalizedString("profile.heatmap.month_summary_format", comment: ""),
            spokenMonth, countText(forCount: total))
    }


}


/// 原生全屏热力。画布和日期目录同一滚动面，按写作日打开原时间线。
final class BearyHeatmapFullscreenViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private weak var source: BearyHeatmapView?
    private var heatmap: BearyHeatmapView?
    private let table = UITableView(frame: .zero, style: .plain)
    private let header = UIView()
    private var read: BearyReviewPresentation?
    private var ending = false
    private var laidOutWidth: CGFloat = 0
    private var started = false
    private let openingRevision: UInt64
    private var sourceRetired = false
    private var sourceDismissalRequested = false
    private var canRead: Bool {
        guard !sourceRetired, let source, source.isCurrentMoodPresentation(openingRevision) else { return false }
        return read?.current ?? (source.modelRead == nil)
    }

    init(source: BearyHeatmapView) {
        self.source = source
        openingRevision = source.moodPresentationRevision
        super.init(nibName: nil, bundle: nil)
        if let ticket = source.modelRead {
            read = BearyReviewPresentation(self, source: ticket)
            read?.onRetire = { [weak self] in self?.withdrawPresentation() }
        }
    }

    // Separate synchronous revocation from UIKit dismissal; a transition may
    // still be in progress, but its sensitive descendants must already be gone.
    fileprivate func retireFromSource() {
        withdrawPresentation()
        if !sourceDismissalRequested, !isBeingPresented, !isBeingDismissed, presentingViewController != nil {
            sourceDismissalRequested = true
            dismiss(animated: false)
        }
    }

    private func withdrawPresentation() {
        guard !sourceRetired else { return }
        sourceRetired = true
        let copy = heatmap
        #if DEBUG
        let beforeImages = copy?.heatmapProbeMountedImages() ?? 0
        let wasPanLocked = copy?.heatmapProbeOwnsPan() == true
        let durableStillCurrent = read?.current == true
        #endif
        header.layer.removeAllAnimations()
        table.layer.removeAllAnimations()
        table.isHidden = true
        table.isUserInteractionEnabled = false
        table.accessibilityElementsHidden = true
        viewIfLoaded?.accessibilityElementsHidden = true
        copy?.clearMoodTrailForPresentationRetirement()
        #if DEBUG
        source?.noteProbeFullscreenRetirement(beforeImages: beforeImages,
            afterImages: copy?.heatmapProbeMountedImages() ?? 0, wasPanLocked: wasPanLocked,
            panRestored: table.panGestureRecognizer.isEnabled,
            axHidden: table.accessibilityElementsHidden,
            tableHidden: table.isHidden, durableStillCurrent: durableStillCurrent)
        #endif
        table.tableHeaderView = nil
        copy?.removeFromSuperview()
        heatmap = nil
        table.reloadData()
    }

    required init?(coder: NSCoder) { return nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyReviewPaper.page
        guard canRead, let source else { withdrawPresentation(); return }
        let heatmap = source.makeFullscreenCopy { [weak self] key in self?.finish(day: key) }
        // Check the actual presentation proof at every touch, even before its
        // invalidation observer has synchronously removed the copy.
        heatmap.fullscreenMoodReadIsCurrent = { [weak self] in self?.canRead == true }
        self.heatmap = heatmap
        let relay = heatmap.onScopeChange
        heatmap.onScopeChange = { [weak self] scope in
            guard let self, self.canRead else { return }
            relay?(scope)
            self.resize(force: true)
        }
        heatmap.onPreparedModelApplied = { [weak self] in self?.resize(force: true) }
        heatmap.backgroundColor = .clear
        header.addSubview(heatmap)
        table.translatesAutoresizingMaskIntoConstraints = false
        table.separatorStyle = .none
        table.backgroundColor = BearyReviewPaper.page
        table.estimatedRowHeight = 56
        table.rowHeight = UITableView.automaticDimension
        table.contentInsetAdjustmentBehavior = .never
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "writing-day")
        BearyReviewPaper.keepTopClear(table)
        view.addSubview(table)
        let close = BearyGlassButton.navCircle(type: .system)
        close.translatesAutoresizingMaskIntoConstraints = false
        close.setImage(BearyIconImages.image(named: "icon_close", pointSize: 24), for: .normal)
        close.tintColor = BearyColors.ink
        close.accessibilityLabel = NSLocalizedString("common.close", comment: "")
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        view.addSubview(close)
        let safe = view.safeAreaLayoutGuide
        let width = table.widthAnchor.constraint(equalTo: safe.widthAnchor)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: close.bottomAnchor, constant: BearySpace.xs),
            table.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor),
            table.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth),
            table.centerXAnchor.constraint(equalTo: safe.centerXAnchor), width,
            table.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            heatmap.topAnchor.constraint(equalTo: header.topAnchor),
            heatmap.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            heatmap.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            heatmap.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -BearySpace.md),
            close.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 4),
            close.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            close.widthAnchor.constraint(equalToConstant: 44),
            close.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        resize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else { return }
        laidOutWidth = 0
        viewIfLoaded?.setNeedsLayout()
    }

    private func resize(force: Bool = false) {
        let width = table.bounds.width
        guard width > 0, (force || width != laidOutWidth), heatmap != nil, canRead else { return }
        laidOutWidth = width
        let fit = header.systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                                 withHorizontalFittingPriority: .required,
                                                 verticalFittingPriority: .fittingSizeLevel)
        header.frame = CGRect(x: 0, y: 0, width: width, height: ceil(fit.height))
        table.tableHeaderView = header
        table.reloadData()
        if force { table.setContentOffset(.zero, animated: false) }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        canRead ? heatmap?.dayCount ?? 0 : 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "writing-day", for: indexPath)
        cell.backgroundColor = .clear
        cell.selectionStyle = .none
        cell.accessibilityTraits = .button
        var content = cell.defaultContentConfiguration()
        content.textProperties.font = BearyDynamicType.secondaryFont()
        content.textProperties.color = BearyColors.ink
        content.textProperties.numberOfLines = 0
        content.directionalLayoutMargins = NSDirectionalEdgeInsets(top: BearySpace.lg, leading: BearySpace.lg,
                                                                  bottom: BearySpace.lg, trailing: BearySpace.lg)
        if canRead, let row = heatmap?.reviewDay(at: indexPath.row) {
            content.text = row.text
            cell.accessibilityIdentifier = row.key
            cell.accessibilityLabel = row.text
            cell.accessoryType = .disclosureIndicator
        } else {
            cell.accessibilityIdentifier = nil
            cell.accessibilityLabel = nil
            cell.accessoryType = .none
        }
        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard canRead, let row = heatmap?.reviewDay(at: indexPath.row),
              tableView.cellForRow(at: indexPath)?.accessibilityIdentifier == row.key else { return }
        heatmap?.selectReviewDay(row.key)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // A transient retirement may precede attachment; retry dismissal
        // now without asking the still-current durable ticket to revoke it.
        guard !sourceRetired, source?.isCurrentMoodPresentation(openingRevision) == true
        else { retireFromSource(); return }
        read?.check()
        guard !started, canRead else { return }
        started = true
        guard BearyMotion.animated(true), let source else { return }
        let target = header.convert(header.bounds, to: view)
        let origin = source.convert(source.bounds, to: view)
        guard target.width > 0, origin.width > 0, view.bounds.intersects(origin) else { return }
        header.transform = CGAffineTransform(translationX: origin.midX - target.midX,
                                              y: origin.midY - target.midY)
            .scaledBy(x: origin.width / target.width, y: origin.width / target.width)
        table.alpha = 0
        UIView.animate(withDuration: BearyMotion.screen, delay: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState, .curveEaseOut]) {
            self.header.transform = .identity
            self.table.alpha = 1
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil { source?.releaseFullscreen(self) }
    }

    override func accessibilityPerformEscape() -> Bool { closeTapped(); return true }
    @objc private func closeTapped() { finish(day: nil) }

    private func finish(day: String?) {
        guard !ending else { return }
        guard canRead else { retireFromSource(); return }
        ending = true
        let source = self.source
        let read = self.read
        let revision = openingRevision
        let complete: () -> Void = { [weak self] in
            guard let self, !self.isBeingDismissed else { return }
            guard self.canRead else { self.retireFromSource(); return }
            self.dismiss(animated: false) {
                guard let day, let source, source.isCurrentMoodPresentation(revision),
                      read?.current != false, source.modelRead?.isCurrent != false else { return }
                source.onSelectDay?(day)
            }
        }
        guard day == nil, let source, !source.isHidden, source.window != nil, source.window === view.window,
              let transform = BearyReviewHeatAdmission.reverse(
                from: header.convert(header.bounds, to: view), to: source.convert(source.bounds, to: view),
                viewport: view.bounds, current: source.modelRead?.isCurrent != false,
                motion: BearyMotion.animated(true))
        else { complete(); return }
        table.isUserInteractionEnabled = false
        UIView.animate(withDuration: BearyMotion.screen, delay: 0,
                       options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.header.transform = transform
            self.view.alpha = 0
        } completion: { _ in complete() }
    }
}
