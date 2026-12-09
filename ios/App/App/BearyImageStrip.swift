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
/// 图片条槽宽 dims 版（与 CGSize 版同口径）：高按宽高比定宽，
/// 0.55–2.22 倍高夹取；无 dims／尺寸无效时回落 280 默认宽。
/// 卡片／详情／预热／时间线四处原私有同款合于此。
func bearyStripWidth(forKey key: String, dims: [String: [Int]]?, height: CGFloat) -> CGFloat {
    if let dims = dims, let d = dims[key], d.count >= 2, d[0] > 0, d[1] > 0 {
        let raw = height * CGFloat(d[0]) / CGFloat(d[1])
        let low = height * 0.55
        let high = height * 2.22
        return round(max(low, min(high, raw)))
    }
    return 280
}

/// 图片条高：卡片／详情／时间线主图条与骨架图片块共用。
enum BearyImageStrip {
    static let height: CGFloat = 216
}


/// 图片条捏合拼图共享状态机（卡片／详情／时间线三处共用）：
/// 双指捏合把间距 8 → 0、圆角 12 → 0（图贴在一起且无圆角），张开恢复 8 / 12。
/// 只动栈 spacing 与槽位圆角，不动槽宽/高，不缩放单张图；灯箱自带的单图捏合缩放不在此范围。
/// 容器（槽位／栈／滚动视图）与落点弹簧时长作参数：三处都走 BearyMotion.normal。
/// 单图（visibleCount < 2）不接管；落点 progress >= 0.5 拼合；落点弹簧走 BearyMotion.springDamping；减动效直接落终值。滚动视图本身未开 zoom（min/max 均为 1），
/// 其内置捏合手势不会抢占本手势。
final class BearyImageStripPinch {
    private var startProgress: CGFloat = 0
    private var joined = false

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
        // 单图时无间距可收，不接管手势（也不禁滚动）。
        guard visibleCount >= 2 else { return }
        switch gesture.state {
        case .began:
            // 以当前实际间距起算，防上一轮贴合动画中途被新一轮捏合打断时跳变。
            startProgress = max(0, min(1, 1 - stack.spacing / 8))
            scrollView.isScrollEnabled = false
        case .changed:
            // scale < 1 为捏合（progress 增大、间距收小），scale > 1 为张开（反向）；
            // 从贴合态起手张开同样走这条式子，不会出现“贴合后张开无效”。
            let progress = max(0, min(1, startProgress + (1 - gesture.scale)))
            stack.spacing = BearySpace.sm - BearySpace.sm * progress
            applyCornerRadius(slots, progress: progress)
            // 跟手过程只改值 + setNeedsLayout，不逐帧强制 layout；
            // 下一 runloop 布局即下一帧见效，跟手感不变；松手后的落点动画
            // （.ended 的 UIView.animate 内）仍用 layoutIfNeeded 做结算。
            scrollView.setNeedsLayout()
        case .ended, .cancelled, .failed:
            scrollView.isScrollEnabled = true
            let progress = max(0, min(1, startProgress + (1 - gesture.scale)))
            let wasJoined = joined
            joined = progress >= 0.5
            // 拼合/张开落点到位时各轻震一次：只在 .ended 且落点状态真的变化时震，
            // 跟手过程、取消/失败、原地未变都不震；震动走 BearyHaptics 口径，
            // 不拿减动效门控（两者不是一回事，见 BearyHaptics 头注释）。
            if gesture.state == .ended && wasJoined != joined {
                BearyHaptics.press()
            }
            // 落点弹簧走 BearyMotion.springDamping（落点动画属性是间距／圆角、非缩放量，捏合速度无直接映射，初速度取 0）；减动效直接落终值，不播弹簧。
            if UIAccessibility.isReduceMotionEnabled {
                stack.spacing = joined ? 0 : BearySpace.sm
                applyCornerRadius(slots, progress: joined ? 1 : 0)
                scrollView.layoutIfNeeded()
            } else {
                UIView.animate(withDuration: settleDuration, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [], animations: {
                    stack.spacing = self.joined ? 0 : BearySpace.sm
                    self.applyCornerRadius(slots, progress: self.joined ? 1 : 0)
                    scrollView.layoutIfNeeded()
                })
            }
        default:
            break
        }
    }

    func reset<S: UIView>(slots: [S], stack: UIStackView, scrollView: UIScrollView) {
        joined = false
        stack.spacing = BearySpace.sm
        applyCornerRadius(slots, progress: 0)
        scrollView.isScrollEnabled = true
    }
}

/// 轮播圆点行（图片排版第三档「轮播」）：直径 6pt、间距 6pt、行高 16pt
/// （圆点 6＋上下各 5），当前页墨色、其余灰；纯指示，不可点按、不进无障碍。
/// 调用方把它放进正文栈、紧贴图片条下方，隐藏时栈自动塌掉不占位。
/// App 内此前无分页圆点样式，本处即最简小圆点（无 UIPageControl 可复用）。
final class BearyImageCarouselDotsView: UIView {
    static let dotDiameter: CGFloat = 6
    static let dotSpacing: CGFloat = 6
    static let rowHeight: CGFloat = BearySpace.lg

    private let stack = UIStackView()
    private var dots: [UIView] = []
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
            dots = (0..<count).map { _ in
                let dot = UIView()
                dot.translatesAutoresizingMaskIntoConstraints = false
                dot.isAccessibilityElement = false
                NSLayoutConstraint.activate([
                    dot.widthAnchor.constraint(equalToConstant: Self.dotDiameter),
                    dot.heightAnchor.constraint(equalToConstant: Self.dotDiameter),
                ])
                stack.addArrangedSubview(dot)
                return dot
            }
        }
        for (index, dot) in dots.enumerated() {
            dot.backgroundColor = index == current ? BearyColors.ink : BearyColors.gray.withAlphaComponent(0.35)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for dot in dots { dot.layer.cornerRadius = dot.bounds.height / 2 }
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
    private var currentPage = 0
    private var panStartPage = 0
    private var lastPageWidth: CGFloat = 0
    private var applyPageWidth: ((CGFloat) -> Void)?
    private var reduceMotionPan: UIPanGestureRecognizer?

    /// 开启轮播：条改整页滚动、圆点显；同条同页数时保持当前页，其余置 0。
    func activate(scrollView: UIScrollView, pageCount: Int, dotsView: BearyImageCarouselDotsView, applyPageWidth: @escaping (CGFloat) -> Void) {
        let keepPage = isActive && self.scrollView === scrollView && self.pageCount == pageCount
        self.scrollView = scrollView
        self.dotsView = dotsView
        self.pageCount = pageCount
        self.applyPageWidth = applyPageWidth
        if !keepPage { currentPage = 0 }
        isActive = true
        scrollView.isPagingEnabled = true
        dotsView.isHidden = false
        dotsView.configure(count: pageCount, current: currentPage)
        installReduceMotionPan(on: scrollView)
        refreshMotionMode()
        syncLayout()
    }

    /// 关闭轮播：条回横向自由滚动、圆点藏、页码归零。
    func deactivate(scrollView: UIScrollView) {
        guard isActive, self.scrollView === scrollView else { return }
        isActive = false
        currentPage = 0
        lastPageWidth = 0
        scrollView.isPagingEnabled = false
        scrollView.isScrollEnabled = true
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
        guard isActive, scrollView === self.scrollView, scrollView.bounds.width > 0 else { return }
        let page = max(0, min(pageCount - 1, Int(round(scrollView.contentOffset.x / scrollView.bounds.width))))
        guard page != currentPage else { return }
        currentPage = page
        dotsView?.configure(count: pageCount, current: currentPage)
    }

    private func refreshMotionMode() {
        guard let scrollView = scrollView else { return }
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        scrollView.isScrollEnabled = !reduceMotion
        reduceMotionPan?.isEnabled = reduceMotion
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
        guard isActive, let scrollView = scrollView, scrollView.bounds.width > 0 else { return }
        switch pan.state {
        case .began:
            panStartPage = currentPage
        case .ended, .cancelled:
            let width = scrollView.bounds.width
            let delta = pan.translation(in: scrollView).x
            var target = panStartPage
            if delta <= -width / 2, panStartPage < pageCount - 1 { target = panStartPage + 1 }
            else if delta >= width / 2, panStartPage > 0 { target = panStartPage - 1 }
            goToPage(target, in: scrollView)
        default:
            break
        }
    }

    private func goToPage(_ page: Int, in scrollView: UIScrollView) {
        currentPage = page
        dotsView?.configure(count: pageCount, current: currentPage)
        scrollView.setContentOffset(CGPoint(x: scrollView.bounds.width * CGFloat(page), y: 0), animated: false)
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === reduceMotionPan, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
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
