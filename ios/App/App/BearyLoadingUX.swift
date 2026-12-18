import UIKit

/// 信息流加载体验三件套（2026-11-05 Li 新令）：骨架屏扫光＋图片模糊到清晰
/// （见 UIImageView.bearySetImageWithBlurUp）＋加载更多脚部。
/// 核心：提前占位固定布局，再加动画，不跳动。动效只走 transform/opacity；
/// 减动效开时全部瞬时、无动画。骨架只盖内容列表区，页面框架（顶栏/tab/
/// 分区）仍按框架先行先出；此前“不用骨架屏”口径由本批取代（骨架已删的
/// 旧注释见各页 updateOverlayState，本批已同步改掉）。

// MARK: - 骨架卡片

/// 与真实日记卡片匹配的骨架：头像圆、名字/时间行、标题/正文行、216 高图片块，
/// 按卡片布局占位（左右 16、头像 40、图片块圆角 12）。
final class BearySkeletonCardView: UIView {

    private static func skeletonBaseColor() -> UIColor {
        BearyColors.skeletonBlock
    }

    private var blocks: [UIView] = []
    private let imageBlock = UIView()
    private var imageHeightConstraint: NSLayoutConstraint?

    /// 无图款：图片块高置 0，骨架只剩头部＋标题＋正文（154pt），与无图真卡同高；
    /// 有图款 370pt。首页三行骨架高矮搭配，夹住真实卡片高度区间。
    var showsImage: Bool = true {
        didSet {
            guard showsImage != oldValue else { return }
            imageBlock.isHidden = !showsImage
            imageHeightConstraint?.constant = showsImage ? BearyImageStrip.height : 0
        }
    }

    /// 微光引擎与行骨架共用 BearySkeletonShimmerView（渐变光带／周期／角度／
    /// 起停／尺寸变化重开只此一份实现）；本类只留 blocks 自建。块是本视图的
    /// 子视图，ShimmerView 内 convert(b.bounds, from: b) 换算结果与旧 b.frame 一致。
    private lazy var shimmerView = BearySkeletonShimmerView(blocks: blocks)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = BearyColors.bg
        // 头像圆 40
        let avatar = UIView()
        avatar.backgroundColor = Self.skeletonBaseColor()
        avatar.layer.cornerRadius = 20
        // 名字行 / 时间行
        let nameBar = bar(width: 120, height: 14)
        let timeBar = bar(width: 80, height: 12)
        // 标题行 / 正文行
        let titleBar = bar(height: 16)
        let bodyBar1 = bar(height: 12)
        let bodyBar2 = bar(height: 12)
        // 图片块 216 高（无图款把高置 0，骨架随之矮 228pt）
        imageBlock.backgroundColor = Self.skeletonBaseColor()
        imageBlock.layer.cornerRadius = BearyCorners.single
        blocks = [avatar, nameBar, timeBar, titleBar, bodyBar1, bodyBar2, imageBlock]
        for b in blocks {
            b.translatesAutoresizingMaskIntoConstraints = false
            addSubview(b)
        }
        // 微光层盖在块之上（与旧 shimmerContainer 同 z 序）；起停／遮罩／
        // 深浅切换由 BearySkeletonShimmerView 自理。
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(shimmerView)
        // 审计 ③-6：实时响应减动效切换——运行中开启减动效时，已加上的无限
        // 扫光动画无任何路径会被移除；关时若骨架仍在显示需恢复扫光
        //（与 BearyWebRingSpinnerView 同口径）。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        let imageHeight = imageBlock.heightAnchor.constraint(equalToConstant: BearyImageStrip.height)
        imageHeightConstraint = imageHeight
        NSLayoutConstraint.activate([
            avatar.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            avatar.widthAnchor.constraint(equalToConstant: 40),
            avatar.heightAnchor.constraint(equalToConstant: 40),
            nameBar.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            nameBar.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            nameBar.widthAnchor.constraint(equalToConstant: 120),
            nameBar.heightAnchor.constraint(equalToConstant: 14),
            timeBar.topAnchor.constraint(equalTo: nameBar.bottomAnchor, constant: BearySpace.tightGap),
            timeBar.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 12),
            timeBar.widthAnchor.constraint(equalToConstant: 80),
            timeBar.heightAnchor.constraint(equalToConstant: 12),
            titleBar.topAnchor.constraint(equalTo: avatar.bottomAnchor, constant: 12),
            titleBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            titleBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            titleBar.heightAnchor.constraint(equalToConstant: 16),
            bodyBar1.topAnchor.constraint(equalTo: titleBar.bottomAnchor, constant: BearySpace.compactInset),
            bodyBar1.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bodyBar1.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            bodyBar1.heightAnchor.constraint(equalToConstant: 12),
            bodyBar2.topAnchor.constraint(equalTo: bodyBar1.bottomAnchor, constant: 8),
            bodyBar2.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            bodyBar2.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.7, constant: -16),
            bodyBar2.heightAnchor.constraint(equalToConstant: 12),
            imageBlock.topAnchor.constraint(equalTo: bodyBar2.bottomAnchor, constant: 12),
            imageBlock.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            imageBlock.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            imageHeight,
            imageBlock.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            shimmerView.topAnchor.constraint(equalTo: topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func bar(width: CGFloat? = nil, height: CGFloat) -> UIView {
        let v = UIView()
        v.backgroundColor = Self.skeletonBaseColor()
        v.layer.cornerRadius = height / 2
        if let width = width {
            v.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    /// 减动效开关变化（审计 ③-6，与 BearyWebRingSpinnerView 同口径）：
    /// 开→停掉在扫的动画；关→仅仍在窗口内显示时恢复扫光
    ///（未进窗口时由 ShimmerView 的 didMoveToWindow／layoutSubviews 补起）。
    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled {
            shimmerView.stopShimmer()
        } else {
            guard window != nil else { return }
            shimmerView.startShimmer()
        }
    }
}

/// 骨架行：内容即 BearySkeletonCardView；复用时重开扫光。
final class BearySkeletonCell: UITableViewCell {

    static let reuseIdentifier = "BearySkeletonCell"

    /// 骨架行估算高度，与 BearySkeletonCardView 的约束链同源：
    /// 有图 138 + 216 + 16 = 370，无图 138 + 0 + 16 = 154。
    /// estimatedHeightForRowAt 与 configure(showsImage:) 共用，免得分叉。
    static let estimatedHeightWithImage: CGFloat = 370
    static let estimatedHeightWithoutImage: CGFloat = 154

    private let skeletonView = BearySkeletonCardView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        skeletonView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(skeletonView)
        NSLayoutConstraint.activate([
            skeletonView.topAnchor.constraint(equalTo: contentView.topAnchor),
            skeletonView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            skeletonView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            skeletonView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 首页骨架高矮搭配：带图 370pt、无图 154pt；默认带图，其他页用法不变。
    func configure(showsImage: Bool) {
        skeletonView.showsImage = showsImage
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
        transform = .identity
        skeletonView.showsImage = true
    }
}

// MARK: - 行骨架扫光与分结构骨架行（第十轮 #20）

/// 骨架扫光覆盖层：盖在骨架块之上，光带只在块上扫（遮罩取各块外框），
/// 1.5s 一次斜向扫过、只走 transform；减动效时不起扫光。
/// 骨架扫光唯一实现：卡片骨架（BearySkeletonCardView）与行骨架共用本视图；
/// 渐变光带／周期／角度／起停／尺寸变化重开只此一份。
/// 调用方把骨架块数组交给它；块是同级视图时按 convert 取框，布局
/// 变化时遮罩随块重算。
final class BearySkeletonShimmerView: UIView {

    static let shimmerDuration: TimeInterval = 1.5

    /// 骨架块底色（与 BearySkeletonCardView 同款深浅色）。
    static func baseColor() -> UIColor {
        BearyColors.skeletonBlock
    }

    private static func shimmerBandColor() -> UIColor {
        BearyColors.skeletonShimmerBand
    }

    /// 骨架条工厂：圆角取半高（规范 §1 半高类），宽固定或由调用方另钉。
    static func bar(width: CGFloat? = nil, height: CGFloat) -> UIView {
        let v = UIView()
        v.backgroundColor = baseColor()
        v.layer.cornerRadius = height / 2
        if let width = width {
            v.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        v.heightAnchor.constraint(equalToConstant: height).isActive = true
        return v
    }

    private let blocks: [UIView]
    private let shimmerContainer = UIView()
    private let gradientLayer = CAGradientLayer()
    private let maskLayer = CAShapeLayer()
    private var shimmering = false
    private var lastShimmerSize: CGSize = .zero

    init(blocks: [UIView]) {
        self.blocks = blocks
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        shimmerContainer.translatesAutoresizingMaskIntoConstraints = false
        shimmerContainer.isUserInteractionEnabled = false
        addSubview(shimmerContainer)
        shimmerContainer.layer.mask = maskLayer
        gradientLayer.colors = [UIColor.clear.cgColor, Self.shimmerBandColor().cgColor, UIColor.clear.cgColor]
        gradientLayer.locations = [0.42, 0.5, 0.58]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        gradientLayer.transform = CATransform3DMakeRotation(-0.35, 0, 0, 1)
        shimmerContainer.layer.addSublayer(gradientLayer)
        NSLayoutConstraint.activate([
            shimmerContainer.topAnchor.constraint(equalTo: topAnchor),
            shimmerContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
            shimmerContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
            shimmerContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let path = UIBezierPath()
        for b in blocks {
            let frame = convert(b.bounds, from: b)
            guard !frame.isNull, !frame.isEmpty else { continue }
            path.append(UIBezierPath(roundedRect: frame, cornerRadius: b.layer.cornerRadius))
        }
        maskLayer.path = path.cgPath
        maskLayer.frame = bounds
        let w = max(bounds.width, 1)
        let h = max(bounds.height, 1)
        gradientLayer.bounds = CGRect(x: 0, y: 0, width: w * 2, height: h * 2)
        gradientLayer.position = CGPoint(x: bounds.width * 0.5, y: bounds.height * 0.5)
        if shimmering, lastShimmerSize != bounds.size {
            lastShimmerSize = bounds.size
            restartShimmerAnimation()
        }
        if window != nil, bounds.width > 0 { startShimmer() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { startShimmer() } else { stopShimmer() }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            gradientLayer.colors = [UIColor.clear.cgColor, Self.shimmerBandColor().cgColor, UIColor.clear.cgColor]
        }
    }

    func startShimmer() {
        guard BearyMotion.animated(true) else { return }
        guard !shimmering, window != nil, bounds.width > 0 else { return }
        shimmering = true
        restartShimmerAnimation()
    }

    func stopShimmer() {
        shimmering = false
        gradientLayer.removeAnimation(forKey: "beary-shimmer-sweep")
    }

    private func restartShimmerAnimation() {
        gradientLayer.removeAnimation(forKey: "beary-shimmer-sweep")
        let w = max(bounds.width, 1)
        let anim = CABasicAnimation(keyPath: "transform.translation.x")
        anim.fromValue = -0.7 * w
        anim.toValue = 0.7 * w
        anim.duration = Self.shimmerDuration
        anim.repeatCount = .infinity
        anim.isRemovedOnCompletion = false
        gradientLayer.add(anim, forKey: "beary-shimmer-sweep")
    }
}

/// 通知行骨架：与 BearyNotificationCell 同结构——头像 42 圆＋右下角
/// 类型角标圆 19、标题条＋右端时间条、摘要条；无文字、不冒充用户内容。
/// 与私信骨架的区别正在结构上：通知行有角标圆与时间条，私信行没有——
/// 合并消息页首拉时两组骨架一眼可分。
final class BearyNotificationSkeletonCell: UITableViewCell {

    static let reuseIdentifier = "BearyNotificationSkeletonCell"

    private let avatarView = UIView()
    private let kindBadgeView = UIView()
    private let titleBar = BearySkeletonShimmerView.bar(width: 140, height: 14)
    private let timeBar = BearySkeletonShimmerView.bar(width: 36, height: 12)
    private let excerptBar = BearySkeletonShimmerView.bar(height: 12)
    private lazy var shimmerView = BearySkeletonShimmerView(blocks: [avatarView, kindBadgeView, titleBar, timeBar, excerptBar])

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        avatarView.backgroundColor = BearySkeletonShimmerView.baseColor()
        avatarView.layer.cornerRadius = 21
        kindBadgeView.backgroundColor = BearySkeletonShimmerView.baseColor()
        kindBadgeView.layer.cornerRadius = 9.5
        selectionStyle = .none
        backgroundColor = BearyColors.bg
        contentView.backgroundColor = BearyColors.bg
        isAccessibilityElement = false
        accessibilityElementsHidden = true
        avatarView.translatesAutoresizingMaskIntoConstraints = false
        kindBadgeView.translatesAutoresizingMaskIntoConstraints = false
        titleBar.translatesAutoresizingMaskIntoConstraints = false
        timeBar.translatesAutoresizingMaskIntoConstraints = false
        excerptBar.translatesAutoresizingMaskIntoConstraints = false
        shimmerView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(avatarView)
        contentView.addSubview(kindBadgeView)
        contentView.addSubview(titleBar)
        contentView.addSubview(timeBar)
        contentView.addSubview(excerptBar)
        contentView.addSubview(shimmerView)
        NSLayoutConstraint.activate([
            // 与真实行同几何：头像 42、左 16、顶 14；角标圆 19 压头像右下角；
            // 标题行左 70、摘要行同左，行高下限 72（与合并页统一后的真实行同高）。
            avatarView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.cardInset),
            avatarView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            avatarView.widthAnchor.constraint(equalToConstant: 42),
            avatarView.heightAnchor.constraint(equalToConstant: 42),
            kindBadgeView.widthAnchor.constraint(equalToConstant: 19),
            kindBadgeView.heightAnchor.constraint(equalToConstant: 19),
            kindBadgeView.trailingAnchor.constraint(equalTo: avatarView.trailingAnchor, constant: 4),
            kindBadgeView.bottomAnchor.constraint(equalTo: avatarView.bottomAnchor, constant: 4),
            titleBar.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 16),
            titleBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 70),
            timeBar.centerYAnchor.constraint(equalTo: titleBar.centerYAnchor),
            timeBar.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            excerptBar.topAnchor.constraint(equalTo: titleBar.bottomAnchor, constant: 8),
            excerptBar.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 70),
            excerptBar.widthAnchor.constraint(equalTo: contentView.widthAnchor, multiplier: 0.5),
            excerptBar.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -BearySpace.cardInset),
            contentView.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            shimmerView.topAnchor.constraint(equalTo: contentView.topAnchor),
            shimmerView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            shimmerView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            shimmerView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func prepareForReuse() {
        super.prepareForReuse()
        alpha = 1
        transform = .identity
    }
}

/// 加载更多预取阈值：滚动距底多少即预取下一页（消息容器与通知页共用）。
/// 900 与网页哨兵 IntersectionObserver rootMargin 900px 一致（通知页 C-G6）。
/// 脚部三页（Feed／Profile／Timeline）不是这口径：它们距底一屏高（bounds.height）
/// 触发，另有 willDisplay 兜底；不要把两处混成一个常量。
enum BearyLoadMorePrefetch {
    /// 距底预取阈值（pt）。
    static let threshold: CGFloat = 900

    /// 距底判定：视口底边距内容底不足 threshold 即近底；contentSize 高为 0 时不触发。
    static func isNearBottom(_ scrollView: UIScrollView, threshold: CGFloat = threshold) -> Bool {
        let contentHeight = scrollView.contentSize.height
        guard contentHeight > 0 else { return false }
        return scrollView.contentOffset.y + scrollView.bounds.height >= contentHeight - threshold
    }
}

// MARK: - 加载更多脚部

/// 三点加载（可见改动 B 组定版）：空态/加载/失败成套里的加载形，
/// 状态视图、许愿墙、快照列表与信息流脚部共用一份；减动效时静止。
final class BearyThreeDotsView: UIView {
    private var dots: [UIView] = []
    private var isAnimating = false
    private var pendingShow: DispatchWorkItem?
    init(color: UIColor = BearyColors.orange) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        isAccessibilityElement = false
        let stack = UIStackView()
        stack.axis = .horizontal
        stack.spacing = 10 // beary-lint: allow（三点加载原规格，与脚部同值）
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for _ in 0..<3 {
            let dot = UIView()
            dot.backgroundColor = color
            dot.layer.cornerRadius = 4 // beary-lint: allow（8pt 圆点半高圆）
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            dots.append(dot)
            stack.addArrangedSubview(dot)
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 8),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { NotificationCenter.default.removeObserver(self) }
    func startAnimating() {
        // 延迟约 300ms 才出现（2026-12-12 与 Muse 复核修订）：本地读盘
        // 多在 300ms 内完成，立刻上三点只会闪一下。
        pendingShow?.cancel()
        isAnimating = true
        isHidden = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isAnimating else { return }
            self.isHidden = false
            self.beginBounce()
        }
        pendingShow = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    private func beginBounce() {
        guard BearyMotion.animated(true) else { return }
        for (i, dot) in dots.enumerated() {
            dot.layer.removeAnimation(forKey: "beary-dot-bounce")
            let anim = CABasicAnimation(keyPath: "transform.translation.y")
            anim.fromValue = 0
            anim.toValue = -6
            anim.duration = 0.45
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.beginTime = CACurrentMediaTime() + Double(i) * 0.15
            dot.layer.add(anim, forKey: "beary-dot-bounce")
        }
    }
    func stopAnimating() {
        pendingShow?.cancel()
        pendingShow = nil
        isAnimating = false
        isHidden = true
        for dot in dots {
            dot.layer.removeAnimation(forKey: "beary-dot-bounce")
            dot.transform = .identity
        }
    }
    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled {
            let wasAnimating = isAnimating
            stopAnimating()
            isAnimating = wasAnimating
            isHidden = !wasAnimating
        } else if isAnimating, window != nil {
            startAnimating()
        }
    }
}

/// 信息流底部脚部：加载中 3 个跳动小圆点；到底只留小物件＋橙色
/// 手绘波浪线小记号（2026-12-17 Li 选 A，去文字）；分页失败显示
/// 可点重试。调用方按状态显隐（hidden 时高 0）。
final class BearyLoadMoreFooterView: UIView {

    enum State {
        case hidden
        case loading
        case end
        case failed
    }

    /// 2026-12-18 空距收紧 56 → 44（endMark 本高 44，脚部不再上下各留 6）。
    static let height: CGFloat = 44

    var onRetry: (() -> Void)?

    private let dotsStack = UIStackView()
    private var dots: [UIView] = []
    private let endMark = UIView()
    private var floatingViews: [UIImageView] = []
    private let retryButton = BearyHit44Button(type: .system)

    /// 到底小物件：星芒居中品牌橙，小星／铅笔中性灰半透明；
    /// 漂浮口径同空态规范（位移 ≤4pt、单程 1.6／1.8／2.0 秒
    /// 错相位往返，减动效／离窗／退后台冻结静态位）。
    private struct FloatingSpec {
        let iconName: String
        let size: CGFloat
        let centerX: CGFloat
        let centerY: CGFloat
        let isOrange: Bool
        let alpha: CGFloat
        let duration: TimeInterval
        let delay: TimeInterval
        let driftX: CGFloat
    }

    private static let floatingSpecs: [FloatingSpec] = [
        FloatingSpec(iconName: "icon_sparkles", size: 18, centerX: 0, centerY: -12,
                     isOrange: true, alpha: 0.9, duration: 1.6, delay: 0, driftX: 1.5),
        FloatingSpec(iconName: "icon_star_fill", size: 12, centerX: -30, centerY: -5,
                     isOrange: false, alpha: 0.45, duration: 1.8, delay: 0.45, driftX: -1.5),
        FloatingSpec(iconName: "icon_edit", size: 13, centerX: 31, centerY: -4,
                     isOrange: false, alpha: 0.38, duration: 2.0, delay: 0.9, driftX: 1),
    ]

    private(set) var state: State = .hidden

    override init(frame: CGRect) {
        super.init(frame: frame)
        // 透出承载面底色：页内是 bg、sheet 内是 surface3，
        // 写死 bg 会在 sheet 里成一条异色带（2026-12-13 地图 sheet 实证）。
        backgroundColor = .clear
        for _ in 0..<3 {
            let dot = UIView()
            dot.backgroundColor = BearyColors.gray
            dot.layer.cornerRadius = 4
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            dots.append(dot)
            dotsStack.addArrangedSubview(dot)
        }
        dotsStack.axis = .horizontal
        dotsStack.spacing = 10
        dotsStack.alignment = .center
        dotsStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dotsStack)
        buildEndMark()
        addSubview(endMark)
        retryButton.setTitle(NSLocalizedString("common.load_failed", comment: ""), for: .normal)
        retryButton.titleLabel?.font = BearyDynamicType.buttonRegularFont()
        retryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        retryButton.setTitleColor(BearyColors.gray, for: .normal)
        retryButton.translatesAutoresizingMaskIntoConstraints = false
        retryButton.addTarget(self, action: #selector(retryTapped), for: .touchUpInside)
        addSubview(retryButton)
        NSLayoutConstraint.activate([
            dotsStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            dotsStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            endMark.centerXAnchor.constraint(equalTo: centerXAnchor),
            endMark.centerYAnchor.constraint(equalTo: centerYAnchor),
            endMark.widthAnchor.constraint(equalToConstant: 96),
            endMark.heightAnchor.constraint(equalToConstant: 44),
            retryButton.centerXAnchor.constraint(equalTo: centerXAnchor),
            retryButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // 初始态 hidden：三个子视图先全部藏起（setState(.hidden) 在 state
        // 已是 .hidden 时直接返回，不会再藏一遍）。
        dotsStack.isHidden = true
        endMark.isHidden = true
        retryButton.isHidden = true
        setState(.hidden)
        // 审计 ③-6 同缺口：圆点跳动同样是无限循环＋一次性减动效快照，
        // 运行中开关减动效不会实时响应；与骨架扫光同支修（与
        // BearyWebRingSpinnerView 同口径）。
        NotificationCenter.default.addObserver(self, selector: #selector(reduceMotionChanged), name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(floatingEnvironmentChanged), name: UIApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(floatingEnvironmentChanged), name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopFloating()
        } else if state == .end {
            startFloatingIfNeeded()
        }
    }

    private func buildEndMark() {
        endMark.backgroundColor = .clear
        endMark.isUserInteractionEnabled = false
        endMark.translatesAutoresizingMaskIntoConstraints = false
        // 无可见文字，读屏仍报到底语义；小物件本身不停靠。
        endMark.isAccessibilityElement = true
        endMark.accessibilityLabel = NSLocalizedString("common.no_more", comment: "")
        for spec in Self.floatingSpecs {
            let floating = UIImageView(
                image: BearyIconImages.image(named: spec.iconName, pointSize: spec.size))
            floating.tintColor = spec.isOrange ? BearyColors.orange : BearyColors.gray
            floating.alpha = spec.alpha
            floating.contentMode = .scaleAspectFit
            floating.isUserInteractionEnabled = false
            floating.isAccessibilityElement = false
            floating.translatesAutoresizingMaskIntoConstraints = false
            endMark.addSubview(floating)
            floatingViews.append(floating)
            NSLayoutConstraint.activate([
                floating.centerXAnchor.constraint(
                    equalTo: endMark.centerXAnchor, constant: spec.centerX),
                floating.centerYAnchor.constraint(
                    equalTo: endMark.centerYAnchor, constant: spec.centerY),
                floating.widthAnchor.constraint(equalToConstant: spec.size),
                floating.heightAnchor.constraint(equalToConstant: spec.size),
            ])
        }
        let wavy = BearyEndWavyLineView()
        endMark.addSubview(wavy)
        NSLayoutConstraint.activate([
            wavy.centerXAnchor.constraint(equalTo: endMark.centerXAnchor),
            wavy.centerYAnchor.constraint(equalTo: endMark.centerYAnchor, constant: 12),
            wavy.widthAnchor.constraint(equalToConstant: 64),
            wavy.heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    @objc private func floatingEnvironmentChanged() {
        stopFloating()
        if state == .end { startFloatingIfNeeded() }
    }

    private func startFloatingIfNeeded() {
        stopFloating()
        guard state == .end, window != nil, !isHidden, !endMark.isHidden,
              UIApplication.shared.applicationState == .active,
              BearyMotion.animated(true) else { return }
        for (index, floating) in floatingViews.enumerated() {
            let spec = Self.floatingSpecs[index]
            UIView.animate(withDuration: spec.duration, delay: spec.delay,
                           options: [.curveEaseInOut, .autoreverse, .repeat,
                                     .allowUserInteraction],
                           animations: {
                floating.transform = CGAffineTransform(
                    translationX: spec.driftX, y: -3)
            })
        }
    }

    private func stopFloating() {
        for (index, floating) in floatingViews.enumerated() {
            floating.layer.removeAllAnimations()
            floating.transform = .identity
            floating.alpha = Self.floatingSpecs[index].alpha
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func retryTapped() { onRetry?() }

    func setState(_ newState: State) {
        guard newState != state else {
            if newState == .loading { startDots() }
            if newState == .end { startFloatingIfNeeded() }
            return
        }
        state = newState
        stopDots()
        stopFloating()
        BearyMotion.setHidden(newState != .loading, on: dotsStack)
        BearyMotion.setHidden(newState != .end, on: endMark)
        BearyMotion.setHidden(newState != .failed, on: retryButton)
        if newState == .loading { startDots() }
        if newState == .end { startFloatingIfNeeded() }
    }

    private func startDots() {
        guard BearyMotion.animated(true) else { return }
        for (i, dot) in dots.enumerated() {
            dot.layer.removeAnimation(forKey: "beary-dot-bounce")
            let anim = CABasicAnimation(keyPath: "transform.translation.y")
            anim.fromValue = 0
            anim.toValue = -6
            anim.duration = 0.45
            anim.autoreverses = true
            anim.repeatCount = .infinity
            anim.beginTime = CACurrentMediaTime() + Double(i) * 0.15
            dot.layer.add(anim, forKey: "beary-dot-bounce")
        }
    }

    private func stopDots() {
        for dot in dots {
            dot.layer.removeAnimation(forKey: "beary-dot-bounce")
            dot.transform = .identity
        }
    }

    /// 减动效开关变化（审计 ③-6 同缺口，与骨架扫光同口径）：
    /// 开→停掉在跳的圆点；关→仅仍在加载且在窗口内时恢复跳动。
    @objc private func reduceMotionChanged() {
        if UIAccessibility.isReduceMotionEnabled {
            stopDots()
            stopFloating()
        } else if window != nil {
            if state == .loading { startDots() }
            if state == .end { startFloatingIfNeeded() }
        }
    }
}

/// 到底橙色手绘波浪线：2.5 个缓波、逐段振幅微差（同抽屉选中
/// 下划线口径缩小），不做几何对称小碎波。装饰不交互不停靠。
private final class BearyEndWavyLineView: UIView {
    private let lineLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        lineLayer.fillColor = UIColor.clear.cgColor
        lineLayer.lineWidth = 2
        lineLayer.lineCap = .round
        lineLayer.lineJoin = .round
        updateLineColor()
        layer.addSublayer(lineLayer)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        lineLayer.frame = bounds
        lineLayer.path = wavyPath().cgPath
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.userInterfaceStyle != traitCollection.userInterfaceStyle {
            updateLineColor()
        }
    }

    private func updateLineColor() {
        lineLayer.strokeColor = BearyColors.orange
            .resolvedColor(with: traitCollection).cgColor
    }

    private func wavyPath() -> UIBezierPath {
        let path = UIBezierPath()
        let inset = lineLayer.lineWidth / 2
        let width = bounds.width - lineLayer.lineWidth
        guard width > 0 else { return path }
        let centerY = bounds.height / 2
        let fractions: [CGFloat] = [0, 0.18, 0.39, 0.58, 0.79, 1]
        let amplitudes: [CGFloat] = [0, -1, 0.85, -1.15, 0.7, -0.35]
        var points: [CGPoint] = []
        for index in fractions.indices {
            points.append(CGPoint(
                x: inset + width * fractions[index],
                y: centerY + amplitudes[index] * 1.4 - fractions[index]))
        }
        path.move(to: points[0])
        for index in 1..<points.count {
            let peak = points[index]
            if index == points.count - 1 {
                path.addQuadCurve(to: peak, controlPoint: peak)
            } else {
                let mid = CGPoint(x: (peak.x + points[index + 1].x) / 2,
                                  y: (peak.y + points[index + 1].y) / 2)
                path.addQuadCurve(to: mid, controlPoint: peak)
            }
        }
        return path
    }
}

// MARK: - 骨架屏接线模板

/// 骨架屏接线模板：Feed／Profile／DM 会话列表三处同形四件套的共用件。
/// 触发谓词由各页自供（条件不同应留），行数／出屏旗／首拉回包交叉溶解
/// 淡出由模板统一管（模板相同不应留）。
/// Timeline 用 backgroundView 骨架、Search 只剩关注钮高度占位，机制不同，不进本模板。
final class BearySkeletonState {

    /// 三处同款行数：3 行骨架卡夹住真实卡片高度区间。
    static let defaultRowCount = 3

    /// 各页的出骨架条件（Feed 首屏无缓存／Profile tab 加载中无行／
    /// DM 首拉未落定无会话）；只读谓词，模板不改各页状态。
    private let shouldShow: () -> Bool

    /// 骨架行数（默认 3）。
    let rowCount: Int

    /// 骨架是否实际出过屏：numberOfRows 出骨架行时置位，回包交接时消费。
    private(set) var didShow = false

    init(rowCount: Int = defaultRowCount, shouldShow: @escaping () -> Bool) {
        self.rowCount = rowCount
        self.shouldShow = shouldShow
    }

    /// 当前是否应出骨架行。
    var isShowing: Bool { shouldShow() }

    /// numberOfRows 用：应出骨架时返回行数并记出屏，否则返回 nil 走真实行数。
    func rowCountIfShowing() -> Int? {
        guard isShowing else { return nil }
        didShow = true
        return rowCount
    }

    /// 首拉回包交接：出过屏时只做一次 0.26s 交叉溶解换真实行（减动效
    /// 直接换行），否则不碰表；返回是否出过屏。
    /// completion 只在交叉溶解完成后跑（各页的首屏入场动画放这里；
    /// 减动效／未出过屏时不跑，与各页旧口径一致）。
    @discardableResult
    func finishIfShown(tableView: UITableView, completion: (() -> Void)? = nil) -> Bool {
        guard didShow else { return false }
        didShow = false
        if BearyMotion.animated(true) {
            UIView.transition(with: tableView, duration: BearyMotion.normal, options: [.transitionCrossDissolve, .allowUserInteraction], animations: {
                tableView.reloadData()
            }, completion: { _ in completion?() })
        } else {
            tableView.reloadData()
        }
        return true
    }

    /// 失败收尾：骨架随 reloadData 直接撤，不留出屏旗给下次回包。
    func discard() {
        didShow = false
    }
}

// MARK: - 共享入场错峰与 300px 预加载

enum BearyLoadingUX {

    /// 新内容入场：淡入 + 从下方 yOffset 处上移（transform + opacity）。
    /// 只前 6 行错峰（性能口径批 24，步进递减/总封顶见
    /// BearyEntranceConfig），其余行直设终值不播；减动效直接落终值。
    static func staggerIn(cells: [UIView], yOffset: CGFloat) {
        for (order, cell) in cells.enumerated() {
            staggerIn(cell, order: order, yOffset: yOffset, allowUserInteraction: true)
        }
    }

    /// 单个新行错峰入场：order 为本批序数，前 6 行按递减步进
    /// 错峰、单行 fast 时长，总封顶 0.25s；第 7 行起直设终值。
    /// allowUserInteraction 显式传，迁移处保持原动画 options 不变。
    static func staggerIn(_ cell: UIView, order: Int, yOffset: CGFloat, allowUserInteraction: Bool) {
        guard BearyMotion.animated(true),
              BearyEntranceConfig.shouldStagger(for: .firstLoad, order: order) else {
            cell.alpha = 1
            cell.transform = .identity
            return
        }
        cell.alpha = 0
        cell.transform = CGAffineTransform(translationX: 0, y: yOffset)
        let options: UIView.AnimationOptions = allowUserInteraction ? [.curveEaseOut, .allowUserInteraction] : .curveEaseOut
        UIView.animate(withDuration: BearyEntranceConfig.duration,
                       delay: BearyEntranceConfig.delay(for: .firstLoad, order: order),
                       options: options, animations: {
            cell.alpha = 1
            cell.transform = .identity
        }, completion: nil)
    }

    /// 离屏 300px 预加载：把 indexPaths 里行顶已进入“可视底 + 300px”
    /// 的条目图经 BearyImagePrefetcher 预热（预算与流量口径由预取器定）。
    static func prefetchNearViewport(tableView: UITableView, indexPaths: [IndexPath], entryForRow: (IndexPath) -> Entry?, viewerId: Int?) {
        let visibleBottom = tableView.contentOffset.y + tableView.bounds.height
        var entries: [Entry] = []
        for path in indexPaths {
            let rect = tableView.rectForRow(at: path)
            guard rect.minY < visibleBottom + 300 else { continue }
            if let entry = entryForRow(path) { entries.append(entry) }
        }
        guard !entries.isEmpty else { return }
        BearyImagePrefetcher.shared.prefetch(entries: entries, lastVisibleIndex: -1, viewerId: viewerId)
    }

    /// 追加插行守卫（首页 since 前插、标签页／个人页分页追加三处共用）：
    /// 表行数与追加前模型行数对得上才插新行，对不上走各页自己的回落动作
    /// （首页裸 reloadData、标签页保滚动重载、个人页骨架淡出）。
    /// 各页追加前置守卫（个人页的 appending／skeleton 分支）仍留在调用方。
    static func appendRowsIfConsistent(
        tableView: UITableView,
        oldCount: Int,
        insert: () -> Void,
        fallback: () -> Void
    ) {
        if tableView.numberOfRows(inSection: 0) == oldCount {
            insert()
        } else {
            fallback()
        }
    }
}

// MARK: - 左滑拖拽共享口径（批3 F组条91）

/// 回收站 / 草稿箱左滑拖拽共用口径：阈值、最大偏移、手势仲裁、跟手
/// 偏移、松手弹簧速度与复位只此一份；过阈值动作（出菜单 / 直接删）
/// 仍由各页自己处理。
enum BearySwipeDrag {
    /// 松手触发动作的左滑距离。
    static let threshold: CGFloat = 60
    /// 手指跟手的最大左移量（再往左拖也不跟，防卡片被拖出屏）。
    static let maxOffset: CGFloat = 140

    /// 手势仲裁：只有左横滑才让卡片拖动手势接管；竖滑（|vy| ≥ |vx|）
    /// 与右滑放行给滚动视图；滚动进行中（拖动/减速）不抢，避免手指刚
    /// 松开滚势未消时误触一张卡把它拖偏。
    static func shouldBegin(_ gestureRecognizer: UIGestureRecognizer, scrollView: UIScrollView, in view: UIView) -> Bool {
        guard gestureRecognizer is UIPanGestureRecognizer else { return true }
        if scrollView.isDragging || scrollView.isDecelerating { return false }
        let velocity = (gestureRecognizer as? UIPanGestureRecognizer)?.velocity(in: view) ?? .zero
        return velocity.x < 0 && abs(velocity.x) > abs(velocity.y)
    }

    /// 跟手偏移：只往左、封顶 maxOffset。
    static func clampedOffset(translationX: CGFloat) -> CGFloat {
        max(-maxOffset, min(0, translationX))
    }

    /// 松手弹簧初速：松手速度 ÷ 回程距离归一化；慢拖速度近 0 即约
    /// 等于 0，快甩则带上真实松手速度。
    static func springVelocity(offset: CGFloat, velocityX: CGFloat) -> CGFloat {
        let distance = abs(offset)
        return distance > 0 ? velocityX / distance : 0
    }

    /// 拖动结束/取消后卡片归位：减动效直设，其余先快后慢滑回（Li 2026-12-13）
    /// （只走 transform）。completion 在归位动画完成后调（减动效
    /// 直接调），供拒删摇头等接在归位后。
    static func reset(_ card: UIView, initialSpringVelocity: CGFloat = 0, completion: (() -> Void)? = nil) {
        if UIAccessibility.isReduceMotionEnabled {
            card.transform = .identity
            completion?()
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
            card.transform = .identity
        }, completion: { _ in completion?() })
    }
}
