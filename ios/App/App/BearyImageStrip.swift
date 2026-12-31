import UIKit

// O-2 拆分：图片条：槽宽／捏合／轮播／加载与重试（自 BearyDiaryCardCell.swift 纯搬移，零行为变化）


/// 图片条槽宽（卡片／详情同款夹取口径）：高 216、宽按实测宽高比定，
/// 0.55–2.22 倍高夹取；尺寸无效（0 或 nil）时回落 280 默认宽。
/// 旧口径只认服务端 imgDims，而服务端现阶段恒不下发（恒 nil），
/// 槽宽恒为 280：竖图 3:4 在 280×216 框里 aspectFill 要裁掉约 42% 高、
/// 9:16 裁约 55%、截图上下文字同被裁掉；横图 16:9 也裁约 27% 高。
/// 调用方在图到后拿 UIImage.size 走本函数纠宽（见卡片／详情 renderImages），
/// 高 216、圆角 12、间距 8 一字不动，只纠被裁掉的部分。
func bearyStripWidth(forImageSize size: CGSize, height: CGFloat) -> CGFloat {
    guard size.width > 0, size.height > 0 else { return 280 }
    let raw = height * size.width / size.height
    return round(max(height * 0.55, min(height * 2.22, raw)))
}
/// 图片实测尺寸缓存（布局跳动批 12）：图到后只记尺寸、不改当前槽宽，
/// 下次 configure 首帧即按实测比定宽。卡片／详情／时间线三处共用，
/// 口径统一；内存缓存，进程内有效（dims 下发后以 dims 为准）。
enum BearyStripDimsCache {
    private static var sizes: [String: CGSize] = [:]
    static func record(key: String, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if sizes.count > 500 { sizes.removeAll() }
        sizes[key] = size
    }
    static func size(forKey key: String) -> CGSize? { sizes[key] }
}

/// 图片条槽宽 dims 版（与 CGSize 版同口径）：高按宽高比定宽，
/// 0.55–2.22 倍高夹取；无 dims／尺寸无效时回落 280 默认宽。
/// 卡片／详情／预热／时间线四处原私有同款合于此。
/// 首帧定宽顺序：入库 dims → 实测尺寸缓存 → 280；图到后不再纠宽横移。
func bearyStripWidth(forKey key: String, dims: [String: [Int]]?, height: CGFloat) -> CGFloat {
    if let dims = dims, let d = dims[key], d.count >= 2, d[0] > 0, d[1] > 0 {
        let raw = height * CGFloat(d[0]) / CGFloat(d[1])
        let low = height * 0.55
        let high = height * 2.22
        return round(max(low, min(high, raw)))
    }
    if let cached = BearyStripDimsCache.size(forKey: key) {
        return bearyStripWidth(forImageSize: cached, height: height)
    }
    return 280
}

/// 图片条高：卡片／详情／时间线主图条与骨架图片块共用。
enum BearyImageStrip {
    static let height: CGFloat = 216

    /// 轮播统一容器高（2026-12-15 Li 定完整显示不裁切）：宽边到边／
    /// 撑满列宽，高按页宽 3:4 统一（所有页同高，滑动切换不跳高），
    /// 夹在 [216, 340]——极端长图／宽图在上限内 aspect fit 完整放下，
    /// 空白走 carouselBackdrop 暖底。详情单图同走本公式。
    /// Full-width without cropping. Unknown sizes retain the existing placeholder;
    /// callers refresh the current page once real dimensions become available.
    static func fullWidthHeight(forKey key: String, dims: [String: [Int]]?, pageWidth: CGFloat) -> CGFloat {
        guard pageWidth > 0 else { return height }
        let size: CGSize?
        if let cached = BearyStripDimsCache.size(forKey: key) { size = cached }
        else if let pair = dims?[key], pair.count >= 2, pair[0] > 0, pair[1] > 0 {
            size = CGSize(width: CGFloat(pair[0]), height: CGFloat(pair[1]))
        } else { size = nil }
        guard let size, size.width > 0, size.height > 0 else { return carouselHeight(pageWidth: pageWidth) }
        let result = pageWidth * size.height / size.width
        return result.isFinite && result > 0 && result <= pageWidth * 24 ? result : carouselHeight(pageWidth: pageWidth)
    }

    static func carouselHeight(pageWidth: CGFloat) -> CGFloat {
        guard pageWidth > 0 else { return height }
        return min(340, max(height, (pageWidth * 0.75).rounded()))
    }
}


/// 图片条捏合拼图共享状态机（卡片／详情／时间线三处共用）：
/// 双指捏合把间距 8 → 0、圆角 12 → 0（图贴在一起且无圆角），张开恢复 8 / 12。
/// 只动栈 spacing 与槽位圆角，不动槽宽/高，不缩放单张图；灯箱自带的单图捏合缩放不在此范围。
/// 容器（槽位／栈／滚动视图）与落点时长作参数：三处都走 BearyMotion.normal。
/// 单图（visibleCount < 2）不接管；落点 progress >= 0.5 拼合；落点先快后慢（Li 2026-12-13）；减动效直接落终值。滚动视图本身未开 zoom（min/max 均为 1），
/// 其内置捏合手势不会抢占本手势。
final class BearyImageStripPinch {
    private var startProgress: CGFloat = 0
    private var joined = false
    private var activeGesture: ObjectIdentifier?
    private var priorScrollEnabled = true
    private var settleAnimator: UIViewPropertyAnimator?
    private var presentationGeneration = UUID()

    var isTracking: Bool { activeGesture != nil }

    /// Only this strip's animator is cancelled; do not remove unrelated
    /// image/scroll animations. A blocked presentation owns scrolling policy.
    private func retirePresentation() {
        activeGesture = nil
        presentationGeneration = UUID()
        stopSettle()
    }

    func cancelForBlockedPresentation<S: UIView>(slots: [S], stack: UIStackView,
                                                  normalizeRow: Bool) {
        let needsSettlement = isTracking || settleAnimator != nil
        retirePresentation()
        // Locking during a gesture must not leave a half-joined row on reveal.
        // A carousel owns its own spacing/corners and must not be changed here.
        if needsSettlement, normalizeRow {
            applyCommittedRow(slots: slots, stack: stack)
        }
    }

    private func applyCommittedRow<S: UIView>(slots: [S], stack: UIStackView) {
        UIView.performWithoutAnimation {
            stack.spacing = joined ? 0 : BearySpace.sm
            applyCornerRadius(slots, progress: joined ? 1 : 0)
        }
    }

    private func normalizeSingle<S: UIView>(slots: [S], stack: UIStackView) {
        joined = false
        applyCommittedRow(slots: slots, stack: stack)
    }

    private func stopSettle() {
        if let animator = settleAnimator, animator.state == .active {
            animator.stopAnimation(true)
        }
        settleAnimator = nil
    }

    private func clampProgress(_ value: CGFloat) -> CGFloat {
        max(0, min(1, value))
    }

    func install(target: Any?, action: Selector?, delegate: UIGestureRecognizerDelegate?, on scrollView: UIScrollView) {
        let pinch = UIPinchGestureRecognizer(target: target, action: action)
        pinch.delegate = delegate
        scrollView.addGestureRecognizer(pinch)
    }

    /// 捏合跟手圆角：progress 0 → 圆角 12，progress 1（贴合）→ 圆角 0，与间距同一进度走，
    /// 不在松手瞬间跳变；只改槽位图层圆角，不动其他圆角。
    func applyCornerRadius<S: UIView>(_ slots: [S], progress: CGFloat) {
        let radius = 12 * (1 - max(0, min(1, progress)))
        for slot in slots { slot.layer.cornerRadius = radius }
    }

    func handle<S: UIView>(_ gesture: UIPinchGestureRecognizer, slots: [S], stack: UIStackView, scrollView: UIScrollView, visibleCount: Int, settleDuration: TimeInterval) {
        let identity = ObjectIdentifier(gesture)
        switch gesture.state {
        case .began:
            // 单图不接管手势。新一轮从实际呈现的圆角计算同一进度；
            // layout animation 已把 model spacing 写到终值，不能拿它冒充中间值。
            guard visibleCount >= 2, activeGesture == nil else { return }
            let renderedRadius = settleAnimator?.state == .active
                ? slots.first(where: { !$0.isHidden })?.layer.presentation()?.cornerRadius
                : nil
            startProgress = renderedRadius.map { clampProgress(1 - $0 / 12) }
                ?? clampProgress(1 - stack.spacing / BearySpace.sm)
            stopSettle()
            presentationGeneration = UUID()
            priorScrollEnabled = scrollView.isScrollEnabled
            activeGesture = identity
            let generation = presentationGeneration
            UIView.performWithoutAnimation {
                stack.spacing = BearySpace.sm - BearySpace.sm * startProgress
                applyCornerRadius(slots, progress: startProgress)
                scrollView.layoutIfNeeded()
            }
            guard activeGesture == identity, presentationGeneration == generation else { return }
            scrollView.isScrollEnabled = false
        case .changed:
            guard activeGesture == identity else { return }
            guard visibleCount >= 2 else {
                activeGesture = nil
                scrollView.isScrollEnabled = priorScrollEnabled
                normalizeSingle(slots: slots, stack: stack)
                return
            }
            // scale < 1 为捏合，scale > 1 为张开。跟手不逐帧强制布局。
            let progress = clampProgress(startProgress + (1 - gesture.scale))
            stack.spacing = BearySpace.sm - BearySpace.sm * progress
            applyCornerRadius(slots, progress: progress)
            scrollView.setNeedsLayout()
        case .ended, .cancelled, .failed:
            // reset/reuse、被锁、未开始的失败手势都没有权限结算新卡片。
            guard activeGesture == identity else { return }
            activeGesture = nil
            scrollView.isScrollEnabled = priorScrollEnabled
            guard visibleCount >= 2 else {
                normalizeSingle(slots: slots, stack: stack)
                return
            }
            let progress = clampProgress(startProgress + (1 - gesture.scale))
            let wasJoined = joined
            if gesture.state == .ended { joined = progress >= 0.5 }
            if gesture.state == .ended && wasJoined != joined {
                BearyHaptics.press()
            }
            stopSettle()
            let target: CGFloat = joined ? 1 : 0
            let generation = presentationGeneration
            let settle = { [weak self] in
                guard let self, self.presentationGeneration == generation else { return }
                stack.spacing = BearySpace.sm - BearySpace.sm * target
                self.applyCornerRadius(slots, progress: target)
                scrollView.layoutIfNeeded()
            }
            // 保持定版落点、时长与 easeOut；减动效直接落终值。
            if UIAccessibility.isReduceMotionEnabled || settleDuration <= 0 {
                UIView.performWithoutAnimation(settle)
            } else {
                // Block captures only stable target and current strip views,
                // not mutable joined state. Retire this animator on reset.
                let animator = UIViewPropertyAnimator(duration: settleDuration, curve: .easeOut, animations: settle)
                settleAnimator = animator
                animator.addCompletion { [weak self, weak animator] _ in
                    guard let self, let animator, self.settleAnimator === animator else { return }
                    self.settleAnimator = nil
                }
                animator.startAnimation()
            }
        default:
            break
        }
    }

    func reset<S: UIView>(slots: [S], stack: UIStackView, scrollView: UIScrollView,
                          scrollEnabled: Bool = true) {
        retirePresentation()
        startProgress = 0
        normalizeSingle(slots: slots, stack: stack)
        scrollView.isScrollEnabled = scrollEnabled
    }
}

/// 轮播圆点行（2026-12-15 Li 定手绘感圆点，推翻小正方形黑白）：
/// 当前点深橙（deepOrangeText，浅底过非文字 3:1）、其余暖灰（BearyColors.carouselDotInactive），
/// 点形为手绘感微不规则圆（每点按下标定种子抖动半径、平滑曲线
/// 闭合，参考同步缝线／线笔触但保持圆点可辨识），带 0.75pt 轻
/// 描边，深浅色与图片下方都可读。尺寸：当前点直径 9、其余 7、
/// 间距 8（BearySpace.sm）、行高 16（BearySpace.lg，不变）。
/// 卡片／时间线／详情共用本组件一处，纯指示、不可点按、不进无障碍。
final class BearyImageCarouselDotsView: UIView {
    static let dotDiameter: CGFloat = 7
    static let currentDotDiameter: CGFloat = 9
    static let dotSpacing: CGFloat = BearySpace.sm
    static let rowHeight: CGFloat = BearySpace.lg

    private let stack = UIStackView()
    private var dots: [BearyCarouselDotView] = []
    private var dotCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isHidden = true
        isAccessibilityElement = false
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = Self.dotSpacing
        stack.alignment = .center
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Self.rowHeight),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(count: Int, current: Int) {
        if count != dotCount {
            dotCount = count
            for dot in dots { dot.removeFromSuperview() }
            dots = (0..<count).map { index in
                let dot = BearyCarouselDotView(seed: index)
                dot.translatesAutoresizingMaskIntoConstraints = false
                dot.isAccessibilityElement = false
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: Self.currentDotDiameter),
                    dot.heightAnchor.constraint(equalToConstant: Self.currentDotDiameter),
                ])
                stack.addArrangedSubview(dot)
                return dot
            }
        }
        for (index, dot) in dots.enumerated() {
            dot.isCurrent = index == current
        }
    }
}

/// 单个手绘感圆点：固定 9×9 框内画微不规则圆——当前点半径 4.5
/// 品牌橙实心，其余半径 3.5 暖灰实心；8 个方向半径按种子做
/// ±0.45pt 确定性抖动、二次曲线平滑闭合，描边为同色加深一档
/// （alpha 叠墨色，深浅都成立）。深浅切换时重绘（动态色现解）。
private final class BearyCarouselDotView: UIView {
    var isCurrent = false {
        didSet { if oldValue != isCurrent { setNeedsDisplay() } }
    }
    private let seed: Int

    init(seed: Int) {
        self.seed = seed
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let baseRadius = (isCurrent ? BearyImageCarouselDotsView.currentDotDiameter : BearyImageCarouselDotsView.dotDiameter) / 2
        // 确定性抖动：种子乘大质数取小数，避免每帧／复用时形状漂移。
        var points: [CGPoint] = []
        for step in 0..<8 {
            let angle = CGFloat(step) * .pi / 4
            let jitter = CGFloat(sin(Double(seed * 37 + step * 17) * 12.9898) * 0.45)
            let radius = baseRadius + jitter
            points.append(CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
        }
        let path = UIBezierPath()
        for (index, point) in points.enumerated() {
            let next = points[(index + 1) % points.count]
            let mid = CGPoint(x: (point.x + next.x) / 2, y: (point.y + next.y) / 2)
            if index == 0 {
                path.move(to: mid)
            } else {
                path.addQuadCurve(to: mid, controlPoint: point)
            }
            if index == points.count - 1 {
                let firstMid = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
                path.addQuadCurve(to: firstMid, controlPoint: next)
            }
        }
        path.close()
        let fill = isCurrent ? BearyColors.deepOrangeText : BearyColors.carouselDotInactive
        fill.setFill()
        path.fill()
        // 轻描边：墨色 18% 叠边，浅底／深底／贴图下方都勾得出轮廓。
        BearyColors.alpha(BearyColors.ink, 0.18).setStroke()
        path.lineWidth = 0.75
        path.stroke()
    }
}

/// 图片轮播控制器（图片排版第三档「轮播」，2026-12-07 Li 定）：多图日记
/// 一次只显示一张、撑满卡片宽，左右横滑切图，下方小圆点指示当前页。
/// 复用现有图片条（槽位池、加载／重试／实况／点按进灯箱一字不动）：
/// 轮播档只把条改成整页滚动（isPagingEnabled＋槽宽＝条宽＋间距 0）。
/// 跟手：正常走滚动视图原生 paging（1:1 跟手、松手过半切、没过弹回、
/// 同向快甩也切）；减动效时禁滚动、改平移手势离散切（拖动过程不动，
/// 松手过半页才切，直接落终值）。单图不进轮播（无圆点、不横滑）。
/// 卡片／详情／时间线三处同款。调用方在 render 时按档开关，
/// 在 layoutSubviews 里调 syncLayout 同步槽宽与偏移。
final class BearyImageCarousel: NSObject, UIGestureRecognizerDelegate {
    /// 图片条→圆点行间距。
    static let dotsTopSpacing: CGFloat = BearySpace.sm

    private(set) var isActive = false
    private weak var scrollView: UIScrollView?
    private weak var dotsView: BearyImageCarouselDotsView?
    private var pageCount = 0
    private(set) var currentPage = 0
    private var panStartPage = 0
    private var lastPageWidth: CGFloat = 0
    private var applyPageWidth: ((CGFloat) -> Void)?
    private var reduceMotionPan: UIPanGestureRecognizer?
    private var interactionBlocked = false
    private var reduceMotionPanActive = false

    /// Current presentation owner supplies lock state independently of
    /// layout. Refreshing motion/accessibility cannot reopen a blocked strip.
    func setInteractionBlocked(_ blocked: Bool) {
        let changed = interactionBlocked != blocked
        interactionBlocked = blocked
        if blocked { reduceMotionPanActive = false }
        refreshMotionMode()
        if changed, blocked, let scrollView, isActive, scrollView.bounds.width > 0 {
            // Stop any in-flight paging at the current page behind the lock.
            scrollView.setContentOffset(CGPoint(x: scrollView.bounds.width * CGFloat(currentPage), y: 0), animated: false)
        }
    }

    /// Rendering/reuse retires a discrete pan even if the next row uses
    /// the same scroll view and page count. Only the current mode may reopen.
    func cancelInteractionForReset() {
        reduceMotionPanActive = false
        if reduceMotionPan?.isEnabled == true { reduceMotionPan?.isEnabled = false }
    }

    /// 开启轮播：条改整页滚动、圆点显；同条同页数时保持当前页，其余置 0。
    /// initialPage 非空时以它定页（时间线当前页传进详情，共享转场源／目标
    /// 同 key 才飞得起来）；条宽未落位时只记页码，syncLayout 宽落位后
    /// 按 currentPage 定偏移，不丢页。
    func activate(scrollView: UIScrollView, pageCount: Int, dotsView: BearyImageCarouselDotsView, showDots: Bool = true, initialPage: Int? = nil, applyPageWidth: @escaping (CGFloat) -> Void) {
        let keepPage = isActive && self.scrollView === scrollView && self.pageCount == pageCount
        self.scrollView = scrollView
        self.dotsView = dotsView
        self.pageCount = pageCount
        self.applyPageWidth = applyPageWidth
        if let initialPage = initialPage {
            currentPage = max(0, min(pageCount - 1, initialPage))
        } else if !keepPage {
            currentPage = 0
        }
        isActive = true
        scrollView.isPagingEnabled = pageCount > 1
        dotsView.isHidden = !showDots
        dotsView.configure(count: pageCount, current: currentPage)
        installReduceMotionPan(on: scrollView)
        refreshMotionMode()
        syncLayout()
        refreshCurrentPageGeometry()
        // 宽已落位且未变时 syncLayout 不动偏移，initialPage 定页须当场落偏移；
        // 无 initialPage 的重渲染不碰偏移，不与进行中的拖拽打架。
        if initialPage != nil, scrollView.bounds.width > 0 {
            scrollView.setContentOffset(CGPoint(x: scrollView.bounds.width * CGFloat(currentPage), y: 0), animated: false)
        }
    }

    /// 外部定页（详情当前页同步回时间线卡）：页码、圆点、偏移同帧落位；
    /// 条宽未落位时只记页码，syncLayout 宽落位后按页定偏移。
    func setPage(_ page: Int) {
        guard isActive, !interactionBlocked, pageCount > 0 else { return }
        currentPage = max(0, min(pageCount - 1, page))
        refreshCurrentPageGeometry()
        dotsView?.configure(count: pageCount, current: currentPage)
        if let scrollView = scrollView, scrollView.bounds.width > 0 {
            scrollView.setContentOffset(CGPoint(x: scrollView.bounds.width * CGFloat(currentPage), y: 0), animated: false)
        }
    }

    /// 关闭轮播：条回横向自由滚动、圆点藏、页码归零。
    func deactivate(scrollView: UIScrollView) {
        guard isActive, self.scrollView === scrollView else { return }
        isActive = false
        currentPage = 0
        lastPageWidth = 0
        scrollView.isPagingEnabled = false
        reduceMotionPanActive = false
        scrollView.isScrollEnabled = !interactionBlocked
        reduceMotionPan?.isEnabled = false
        dotsView?.isHidden = true
        self.scrollView = nil
        self.dotsView = nil
        self.applyPageWidth = nil
    }

    /// 布局落位／旋转后同步：条宽变了才重设槽宽与偏移（宽不变不动，
    /// 避免与进行中的拖拽打架）。
    func syncLayout() {
        guard isActive, let scrollView = scrollView, scrollView.bounds.width > 0 else { return }
        refreshMotionMode()
        let width = scrollView.bounds.width
        guard width != lastPageWidth else { return }
        lastPageWidth = width
        applyPageWidth?(width)
        scrollView.layoutIfNeeded()
        scrollView.setContentOffset(CGPoint(x: width * CGFloat(currentPage), y: 0), animated: false)
    }

    /// 滚动回调：按偏移更新当前页与圆点（调用方须把图片条的 delegate 指过来）。
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard isActive, !interactionBlocked, scrollView === self.scrollView, scrollView.bounds.width > 0 else { return }
        let page = max(0, min(pageCount - 1, Int(round(scrollView.contentOffset.x / scrollView.bounds.width))))
        guard page != currentPage else { return }
        currentPage = page
        refreshCurrentPageGeometry()
        dotsView?.configure(count: pageCount, current: currentPage)
    }

    func refreshCurrentPageGeometry() {
        guard isActive, !interactionBlocked, let scrollView, scrollView.bounds.width > 0 else { return }
        applyPageWidth?(scrollView.bounds.width)
    }

    private var awaitingHeightPass = false

    /// The parent table owns row heights. Coalesce height corrections and preserve
    /// its scroll anchor; never disturb the separate selection-paper stack.
    @MainActor func scheduleHeightPass(for cell: UITableViewCell) {
        guard !awaitingHeightPass, cell.window != nil, !BearyBatchSelectController.isAnyActive else { return }
        awaitingHeightPass = true
        DispatchQueue.main.async { [weak self, weak cell] in
            guard let self else { return }
            self.awaitingHeightPass = false
            guard let cell, cell.window != nil, self.isActive, !self.interactionBlocked,
                  !BearyBatchSelectController.isAnyActive else { return }
            var parent = cell.superview
            while let view = parent, !(view is UITableView) { parent = view.superview }
            guard let table = parent as? UITableView, table.indexPath(for: cell) != nil else { return }
            BearyLockRowUpdate.remeasure(table, cell: cell)
        }
    }

    private func refreshMotionMode() {
        guard let scrollView = scrollView else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        let allowsPan = isActive && !interactionBlocked && reduceMotion
        let allowsScroll = isActive && !interactionBlocked && !reduceMotion
        if !allowsPan { reduceMotionPanActive = false }
        if scrollView.isScrollEnabled != allowsScroll { scrollView.isScrollEnabled = allowsScroll }
        if reduceMotionPan?.isEnabled != allowsPan { reduceMotionPan?.isEnabled = allowsPan }
    }

    private func installReduceMotionPan(on scrollView: UIScrollView) {
        if reduceMotionPan == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(reduceMotionPanChanged(_:)))
            pan.delegate = self
            reduceMotionPan = pan
            scrollView.addGestureRecognizer(pan)
        }
        refreshMotionMode()
    }

    @objc private func reduceMotionPanChanged(_ pan: UIPanGestureRecognizer) {
        guard isActive, !interactionBlocked, UIAccessibility.isReduceMotionEnabled,
              pan === reduceMotionPan, let scrollView = scrollView, scrollView.bounds.width > 0 else { return }
        switch pan.state {
        case .began:
            reduceMotionPanActive = true
            panStartPage = currentPage
        case .ended:
            guard reduceMotionPanActive else { return }
            reduceMotionPanActive = false
            let width = scrollView.bounds.width
            let delta = pan.translation(in: scrollView).x
            var target = panStartPage
            if delta <= -width / 2, panStartPage < pageCount - 1 { target = panStartPage + 1 }
            else if delta >= width / 2, panStartPage > 0 { target = panStartPage - 1 }
            goToPage(target, in: scrollView)
        case .cancelled, .failed:
            guard reduceMotionPanActive else { return }
            reduceMotionPanActive = false
            goToPage(panStartPage, in: scrollView)
        default:
            break
        }
    }

    private func goToPage(_ page: Int, in scrollView: UIScrollView) {
        setPage(page)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === reduceMotionPan, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        guard isActive, !interactionBlocked, UIAccessibility.isReduceMotionEnabled else { return false }
        let velocity = pan.velocity(in: pan.view)
        return abs(velocity.x) > abs(velocity.y)
    }
}


/// 经 bearySetImage 的 onFailure 钩子加载：失败（取消除外，复用取消不算失败）时亮重试图标。
/// blurUp=true 时走模糊到清晰（32px 小图占位 → 原图 1.04→1 缩放淡入），
/// 只用于卡片/详情图片槽与盲盒收到的日记图；头像等传 false，走原口径。
/// onSuccess：图到后回调（小图与原图各一次，宽高比一致），图片条用它按
/// 实测尺寸纠槽宽；不传时行为与原来一致。
func bearyFeedLoadImage(into imageView: UIImageView, url: URL?, retryButton: BearyFeedRetryButton, downsampleToWidth: CGFloat? = nil, blurUp: Bool = false, onSuccess: ((UIImage) -> Void)? = nil) {
    retryButton.targetImageView = imageView
    retryButton.retryURL = url
    retryButton.retryBlurUp = blurUp
    retryButton.retryOnSuccess = onSuccess
    retryButton.isHidden = true
    if blurUp {
        imageView.bearySetImageWithBlurUp(url: url, downsampleToWidth: downsampleToWidth, onSuccess: onSuccess, onFailure: { [weak retryButton] _ in
            retryButton?.isHidden = false
        })
        return
    }
    imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: downsampleToWidth, onSuccess: onSuccess, onFailure: { [weak retryButton] _ in
        retryButton?.isHidden = false
    })
}

func bearyFeedPerformRetry(_ button: BearyFeedRetryButton) {
    guard let imageView = button.targetImageView, let url = button.retryURL else { return }
    // 80 包 B3-2：重试时图框已布局，按实测框宽下采样（未布局时传 nil 走原路）。
    let retryDownsample = imageView.bounds.width > 0 ? imageView.bounds.width * UIScreen.main.scale : nil
    if button.retryBlurUp {
        // forceRetry 绕过“同 URL＋image 非空”守卫：缩略图已显示时也一定重发完整图请求。
        imageView.bearySetImageWithBlurUp(url: url, downsampleToWidth: retryDownsample, onSuccess: button.retryOnSuccess, onFailure: { [weak button] _ in
            button?.isHidden = false
        }, forceRetry: true)
    } else {
        imageView.bearySetImage(url: url, placeholder: nil, downsampleToWidth: retryDownsample, onSuccess: button.retryOnSuccess, onFailure: { [weak button] _ in
            button?.isHidden = false
        })
    }
    // 请求已启动（url 非空时上述调用一定建了新任务）再藏按钮；失败时 onFailure 重亮。
    button.isHidden = true
}
