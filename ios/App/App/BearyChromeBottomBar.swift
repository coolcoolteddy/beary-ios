import UIKit

// O-2 拆分：底栏胶囊填色（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    /// 底栏选中格底色（系统指示器的 selectedSegmentTintColor）。
    static var bottomSelectedTintColor: UIColor {
        UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return BearyColors.bg.withAlphaComponent(0.52).resolvedColor(with: trait)
            }
            return UIColor.black.withAlphaComponent(0.12)
        }
    }

    /// 底栏填色覆盖层搭建（只在 buildChrome 调一次）：两段常驻描边图，填色版另挂
    /// 三层覆盖（见 bottomFillOverlays），遮罩初始按当前滑块位置算。搭建后不再
    /// 调 setImage，内部重排不会再把段图标画到覆盖层之上。

    func setupBottomFillOverlays() {
        guard let seg = bottomSegmented, let host = seg.superview else { return }
        for index in 0..<2 {
            let pair = tabOutlineIcons[index]
            seg.setImage(segmentIcon(named: pair.0, officialFallback: pair.1), forSegmentAt: index)
        }
        for index in 0..<2 {
            let overlay = UIImageView(image: segmentIcon(named: tabFilledIcons[index], officialFallback: tabFilledIcons[index]))
            // 填色与选中描边同色同浓度：浅色黑、深色纯白（系统选中描边深色为
            // 255，ink 深色 0.96 会差一档）；不改全局 ink，只对齐底栏填色。
            overlay.tintColor = UIColor { trait in
                trait.userInterfaceStyle == .dark ? .white : .black
            }
            overlay.isUserInteractionEnabled = false
            overlay.isAccessibilityElement = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            // 填色层挂分段器同级、排在它之后，不进分段器内部：系统选中 pill
            // 是内部 backdrop 层，挂内部时 bringSubviewToFront 压不过它，深色
            // bg 52% pill 盖在白填色上把填色压淡一半（Li 2026-12-13 真机：
            // 深色两图标填色与外框不一样、较淡；浅色黑填色被黑 12% pill 盖
            // 住仍是黑，故只深色显形）。同级后整层在 pill 之上合成；显隐／
            // 位移由 syncBottomFillOverlaysWithSegmented 镜像分段器状态。
            host.addSubview(overlay)
            NSLayoutConstraint.activate([
                overlay.widthAnchor.constraint(equalToConstant: 24),
                overlay.heightAnchor.constraint(equalToConstant: 24),
                overlay.centerXAnchor.constraint(equalTo: seg.leadingAnchor, constant: (CGFloat(index) + 0.5) * BearyChromeMetrics.bottomSegmentWidth),
                overlay.centerYAnchor.constraint(equalTo: seg.centerYAnchor),
            ])
            let mask = CALayer()
            mask.backgroundColor = UIColor.black.cgColor
            overlay.layer.mask = mask
            bottomFillOverlays.append(overlay)
        }
        updateBottomFillMasks()
    }

    /// 底栏选中填色（Li 2026-11-22 定，2026-11-28 改跟滑块实时位置，
    /// 2026-11-30 再改按滑块边缘实时裁剪，2026-12-09 改 Threads 式胶囊与
    /// 填色一起跟手指）：两段描边图常驻，填色靠覆盖层＋遮罩（见
    /// bottomFillOverlays）；每帧按 capsuleSliderX 重算各段遮罩框：滑块矩形与
    /// 该段图标框的交集，拖动时填色跟手指走；选中指示器与阴影只用系统
    /// 自带的那一层（Li 2026-12-13 定）。点按切换（valueChanged）、手指拖动
    /// （bottomSegmentTrackingChanged）、程序化同步（updateTabSelection）三路
    /// 都调这里；遮罩与胶囊改走 CATransaction 关隐式动画，否则 mask.frame 每帧
    /// 带 0.25s 默认动画、填色边缘会拖在滑块后面。选中底色、尺寸、位置与回顶／
    /// 刷新手势一律不动。
    func updateBottomFillMasks() {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        guard bottomFillOverlays.count == 2 else { return }
        let segmentWidth = seg.bounds.width / 2
        // 填色区域 = 水珠当前覆盖范围（Li 2026-12-14 定）：遮罩矩形取
        // 边缘弹簧模型的水珠左右缘，不再用固定半宽——拖动拉伸时水珠
        // 盖到哪、填色到哪，逐帧同步。
        let pillRect: CGRect?
        if capsuleSliderX != nil {
            pillRect = capsuleDropletRect(in: seg)
        } else {
            pillRect = nil
            capsuleEdgeLeft = nil
            capsuleEdgeRight = nil
            capsuleEdgePrevCenterX = nil
            capsuleEdgeDisplayLink?.invalidate()
            capsuleEdgeDisplayLink = nil
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, overlay) in bottomFillOverlays.enumerated() {
            let iconFrame = CGRect(
                x: (CGFloat(index) + 0.5) * segmentWidth - 12,
                y: (seg.bounds.height - 24) / 2,
                width: 24, height: 24
            )
            if overlay.layer.mask == nil {
                let mask = CALayer()
                mask.backgroundColor = UIColor.black.cgColor
                overlay.layer.mask = mask
            }
            guard let pill = pillRect else {
                overlay.isHidden = true
                continue
            }
            let visible = pill.intersection(iconFrame)
            guard !visible.isNull, visible.width > 0 else {
                overlay.isHidden = true
                continue
            }
            overlay.isHidden = false
            overlay.layer.mask?.frame = overlay.convert(visible, from: seg)
        }
        CATransaction.commit()
    }

    /// 水珠当前覆盖矩形：左右边缘各一根二阶弹簧追目标边缘
    /// （中心±半宽）。移动方向上前缘 ω 大（追得快）、后缘 ω 小
    /// （滞后拉伸），方向用中心速度 tanh 平滑混合，反向不抖；
    /// 静止收敛回 93 宽与段对齐。减动效时边缘直达目标、不拉伸。
    /// 边缘未收敛时挂 displayLink 逐帧重算遮罩（手指停住不发
    /// tracking 回调，水珠回弹期间填色也要跟），收敛且不在拖动/
    /// 落稳动画中即停表。
    func capsuleDropletRect(in seg: UISegmentedControl) -> CGRect {
        let center = capsuleSliderX ?? segmentCenterX(0, in: seg)
        let targetLeft = center - capsuleHalfWidth
        let targetRight = center + capsuleHalfWidth
        let now = CACurrentMediaTime()
        if capsuleEdgeLeft == nil || capsuleEdgeRight == nil
            || UIAccessibility.isReduceMotionEnabled {
            capsuleEdgeLeft = targetLeft
            capsuleEdgeRight = targetRight
            capsuleEdgeLeftVelocity = 0
            capsuleEdgeRightVelocity = 0
            capsuleEdgeLastTime = now
            capsuleEdgePrevCenterX = center
            capsuleEdgeDisplayLink?.invalidate()
            capsuleEdgeDisplayLink = nil
            return CGRect(x: targetLeft, y: 0,
                          width: capsuleHalfWidth * 2, height: seg.bounds.height)
        }
        var left = capsuleEdgeLeft ?? targetLeft
        var right = capsuleEdgeRight ?? targetRight
        let dt = min(max(now - capsuleEdgeLastTime, 0), 1.0 / 30.0)
        if dt > 0 {
            let centerVelocity = (center - (capsuleEdgePrevCenterX ?? center)) / CGFloat(dt)
            // 方向混合：向右时右缘是前缘，向左时左缘是前缘。
            let blend = tanh(centerVelocity / 50)
            let frontOmega: CGFloat = 34
            let rearOmega: CGFloat = 13
            let leftOmega = (frontOmega + rearOmega) / 2 - (frontOmega - rearOmega) / 2 * blend
            let rightOmega = (frontOmega + rearOmega) / 2 + (frontOmega - rearOmega) / 2 * blend
            let zeta: CGFloat = 0.9
            let steps = max(1, Int((dt * 240).rounded(.up)))
            let h = CGFloat(dt) / CGFloat(steps)
            for _ in 0..<steps {
                capsuleEdgeLeftVelocity += (leftOmega * leftOmega * (targetLeft - left)
                    - 2 * zeta * leftOmega * capsuleEdgeLeftVelocity) * h
                left += capsuleEdgeLeftVelocity * h
                capsuleEdgeRightVelocity += (rightOmega * rightOmega * (targetRight - right)
                    - 2 * zeta * rightOmega * capsuleEdgeRightVelocity) * h
                right += capsuleEdgeRightVelocity * h
            }
            capsuleEdgeLastTime = now
            capsuleEdgePrevCenterX = center
        }
        capsuleEdgeLeft = left
        capsuleEdgeRight = right
        let settled = abs(left - targetLeft) < 0.05 && abs(right - targetRight) < 0.05
            && abs(capsuleEdgeLeftVelocity) < 1 && abs(capsuleEdgeRightVelocity) < 1
        if settled {
            capsuleEdgeLeft = targetLeft
            capsuleEdgeRight = targetRight
            capsuleEdgeLeftVelocity = 0
            capsuleEdgeRightVelocity = 0
            // 收敛即停表：再动时 tracking/落稳动画的逐帧更新会重挂。
            capsuleEdgeDisplayLink?.invalidate()
            capsuleEdgeDisplayLink = nil
        } else if capsuleEdgeDisplayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(capsuleEdgeDisplayLinkTick(_:)))
            link.add(to: .main, forMode: .common)
            capsuleEdgeDisplayLink = link
        }
        let x = capsuleEdgeLeft ?? targetLeft
        return CGRect(x: x, y: 0,
                      width: (capsuleEdgeRight ?? targetRight) - x,
                      height: seg.bounds.height)
    }

    @objc func capsuleEdgeDisplayLinkTick(_ link: CADisplayLink) {
        updateBottomFillMasks()
    }

    /// 填色层与分段器同级（见 setupBottomFillOverlays），分段器的 alpha／
    /// transform 不再自动带上填色层：栏显隐、抽屉跟移改分段器后调这里镜像
    /// （transform 恒为纯平移，镜像即同位移；动画块内调用则同拍动画）。
    /// 层序由 bringChromeToFront 排（分段器之后、提亮层之前），这里不重排。
    func syncBottomFillOverlaysWithSegmented() {
        guard let seg = bottomSegmented else { return }
        for overlay in bottomFillOverlays {
            overlay.alpha = seg.alpha
            overlay.transform = seg.transform
        }
    }

    /// 滑块滑动时让填色跟滑块走：滑块中心从当前位置向目标段中心插值，遮罩每帧
    /// 跟滑块中心重算（见 updateBottomFillMasks），填色边缘即滑块边缘。
    /// 点按／程序化切换都走这里；减动效或栏未布局时直接落到目标段（无滑动，填色也无延迟）。
    /// 连续点按会从滑块当前位置重开插值，不会跳回起点；to 为 nil 时滑块消失、
    /// 两段全描边（noSegment）。
    func animateCapsuleFill(to: Int?) {
        capsuleDisplayLink?.invalidate()
        capsuleDisplayLink = nil
        guard let to = to else {
            capsuleSliderX = nil
            updateBottomFillMasks()
            return
        }
        guard let seg = bottomSegmented, seg.bounds.width > 0,
              !UIAccessibility.isReduceMotionEnabled else {
            // 注意：guard else 里 seg 不在作用域内（Swift 规则），须重绑一次。
            if let seg = bottomSegmented {
                capsuleSliderX = segmentCenterX(to, in: seg)
            }
            updateBottomFillMasks()
            return
        }
        let toX = segmentCenterX(to, in: seg)
        let fromX = capsuleSliderX ?? toX
        guard fromX != toX else {
            capsuleSliderX = toX
            updateBottomFillMasks()
            return
        }
        capsuleAnimFromX = fromX
        capsuleAnimTo = to
        capsuleAnimStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(capsuleFillDisplayLinkTick(_:)))
        link.add(to: .main, forMode: .common)
        capsuleDisplayLink = link
    }

    /// 第 index 段的段中心 x（分段器坐标；四段等宽，栏宽 288 恒定）。
    func segmentCenterX(_ index: Int, in seg: UISegmentedControl) -> CGFloat {
        (CGFloat(index) + 0.5) * (seg.bounds.width / 2)
    }

    @objc func capsuleFillDisplayLinkTick(_ link: CADisplayLink) {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else {
            link.invalidate()
            capsuleDisplayLink = nil
            return
        }
        // 滑块滑动走 BearyMotion.normal（0.26s，与系统分段器指示器动画同量级，
        // 余弦 easeInOut）；每帧按插值出的滑块中心重算遮罩，填色边缘与滑块边缘
        // 同步移动。系统指示器本身不可探测（不碰私有视图），中心位置沿用 11-28
        // 支的模型（段中心间插值），与系统动画同量级。
        let duration: CFTimeInterval = BearyMotion.normal
        let progress = min(1, max(0, (CACurrentMediaTime() - capsuleAnimStart) / duration))
        let eased = 0.5 - 0.5 * cos(.pi * progress)
        let toX = segmentCenterX(capsuleAnimTo, in: seg)
        let x = capsuleAnimFromX + (toX - capsuleAnimFromX) * CGFloat(eased)
        capsuleSliderX = x
        updateBottomFillMasks()
        if progress >= 1 {
            link.invalidate()
            capsuleDisplayLink = nil
            capsuleSliderX = toX
            updateBottomFillMasks()
        }
    }

    /// 手指在底栏上拖动时填色跟手指走（Threads 式，Li 2026-12-09 定）：
    /// 滑块中心跟拖动位移 1:1 走，遮罩每帧重算，填色边缘贴着滑块
    /// 扫过图标；手指离开后滑块滑向落点段——手指过段中点系统已提交新段
    /// （valueChanged 已发，跟新选段），没过则弹回旧段（取消时同样回旧段），
    /// 与右滑返回“过半完成”同口径。
    /// 跟手进度（Li 2026-12-13 真机纠正）：按下点通常不在段中心，旧写法把
    /// 滑块中心直接设成手指 x，填色瞬间跳一个抓取偏移、之后全程与系统
    /// pill 差这一截，手指拖到边缘时中心还能跑到 0／栏宽，而 pill 行程
    /// 只在两段中心之间。改按下时记抓取偏移（capsuleDragOffset），拖动中
    /// 中心 = 手指 x + 偏移并钳在两段中心之间，与 pill 同行程同进度。
    func bottomSegmentTrackingChanged(_ x: CGFloat?) {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        bottomBaseTrackingChanged(x)
        guard let x = x else {
            capsuleDragOffset = nil
            let committed: Int? = seg.selectedSegmentIndex == UISegmentedControl.noSegment ? nil : seg.selectedSegmentIndex
            // 若已有向同一目标的滑动在跑，不重开（valueChanged 刚发的滑动即此情形）。
            if capsuleDisplayLink != nil && capsuleAnimTo == (committed ?? -1) { return }
            animateCapsuleFill(to: committed)
            return
        }
        capsuleDisplayLink?.invalidate()
        capsuleDisplayLink = nil
        let firstCenter = segmentCenterX(0, in: seg)
        let lastCenter = segmentCenterX(1, in: seg)
        if capsuleDragOffset == nil {
            // 按下首帧只记偏移、不挪滑块；无滑块（noSegment）时以手指位置
            // 钳进段中心行程作起点，之后同样跟位移走。
            let startX = capsuleSliderX ?? min(max(x, firstCenter), lastCenter)
            capsuleDragOffset = startX - x
        }
        capsuleSliderX = min(max(x + (capsuleDragOffset ?? 0), firstCenter), lastCenter)
        updateBottomFillMasks()
    }


    // MARK: - 底座交互形变（Li 2026-12-13 定）

    /// 底座高光层搭建（buildChrome 调一次）：径向白高光挂 blur.contentView，
    /// 随底座 transform 一起形变；alpha 由按压进度驱动，静止时全透明。
    /// 高光宽 110、中心钳在栏内，高光框永不伸出底座（blur 裁剪被抽屉
    /// 圆角逻辑开关过，不靠它兜底）。
    func setupBottomBaseHighlight() {
        guard let blur = bottomBlurView, bottomBaseHighlightView == nil else { return }
        let highlight = UIView()
        highlight.isUserInteractionEnabled = false
        highlight.isAccessibilityElement = false
        highlight.alpha = 0
        highlight.clipsToBounds = true
        highlight.layer.cornerRadius = BearyChromeMetrics.bottomBarCornerRadius
        let gradient = CAGradientLayer()
        gradient.type = .radial
        gradient.colors = [
            UIColor.white.withAlphaComponent(0.38).cgColor,
            UIColor.white.withAlphaComponent(0).cgColor,
        ]
        gradient.locations = [0, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        highlight.layer.addSublayer(gradient)
        blur.contentView.addSubview(highlight)
        bottomBaseHighlightView = highlight
        layoutBottomBaseHighlight()
    }

    /// 高光中心跟手指 x（Li 2026-12-13 真机：跟手进度与实际不一样）：
    /// 旧写法高光框宽 110、中心钳 55…栏宽-55，手指拖到两端时高光
    /// 中心离手指最远差 55pt、进度明显滞后。改高光层铺满底座、只挪
    /// 径向渐变中心到手指 x，半径仍横 55／纵半高，高光靠自身圆角
    /// 裁剪不伸出底座，中心全程与手指同位。
    func layoutBottomBaseHighlight() {
        guard let highlight = bottomBaseHighlightView else { return }
        let width = BearyChromeMetrics.bottomBarWidth
        let height = BearyChromeMetrics.bottomBarHeight
        highlight.frame = CGRect(x: 0, y: 0, width: width, height: height)
        guard let gradient = highlight.layer.sublayers?.first as? CAGradientLayer else { return }
        gradient.frame = highlight.bounds
        let centerX = min(max(bottomBasePressX, 0), width) / width
        gradient.startPoint = CGPoint(x: centerX, y: 0.5)
        gradient.endPoint = CGPoint(x: centerX + 55 / width, y: 1)
    }

    /// 底座最终 transform：chrome 位移（抽屉跟移＋收起下移）∘ 按压拉伸。
    /// 拉伸只动底座：横 1.025／纵 1.035（胶囊不缩放，胀幅压低防边缘错位；
    /// 官方 interactive 玻璃的局部膨胀另计，不全额叠加），并朝手指侧
    /// 微移至多 2.5pt，读作整条底座随手拉伸。减动效不形变。
    func chromeBottomBaseTransform() -> CGAffineTransform {
        let base = chromeBottomBarTransform()
        let progress = bottomBasePressProgress
        guard progress > 0, !UIAccessibility.isReduceMotionEnabled else { return base }
        let width = BearyChromeMetrics.bottomBarWidth
        let hinge = (bottomBasePressX - width / 2) / (width / 2)
        return CGAffineTransform(scaleX: 1 + 0.025 * progress, y: 1 + 0.035 * progress)
            .concatenating(CGAffineTransform(translationX: hinge * 2.5 * progress, y: 0))
            .concatenating(base)
    }

    /// 手指按住／拖动／松手驱动底座：按下进度→1（高光跟手指 x），
    /// 松手进度→0 恢复。只动底座 blur 与高光，分段器与选中胶囊不动。
    func bottomBaseTrackingChanged(_ x: CGFloat?) {
        if let x = x {
            bottomBasePressX = min(max(x, 0), BearyChromeMetrics.bottomBarWidth)
            layoutBottomBaseHighlight()
            if bottomBaseAnimTo != 1 || bottomBaseDisplayLink == nil {
                animateBottomBasePress(to: 1)
            }
        } else if bottomBaseAnimTo != 0 || bottomBaseDisplayLink == nil {
            animateBottomBasePress(to: 0)
        }
    }

    /// 按压进度插值（displayLink，与填色滑块同路）：松手／按下都从当前
    /// 进度重开，不跳变；每帧重算底座 transform 与高光 alpha。减透明度
    /// 时高光关闭（实色底座只留形变），减动效时直设终值不形变。
    func animateBottomBasePress(to target: CGFloat) {
        bottomBaseDisplayLink?.invalidate()
        bottomBaseDisplayLink = nil
        bottomBaseAnimTo = target
        if UIAccessibility.isReduceMotionEnabled {
            bottomBasePressProgress = target
            applyBottomBasePress()
            return
        }
        bottomBaseAnimFrom = bottomBasePressProgress
        bottomBaseAnimStart = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(bottomBaseDisplayLinkTick(_:)))
        link.add(to: .main, forMode: .common)
        bottomBaseDisplayLink = link
    }

    @objc func bottomBaseDisplayLinkTick(_ link: CADisplayLink) {
        let duration: CFTimeInterval = BearyMotion.micro
        let progress = min(1, max(0, (CACurrentMediaTime() - bottomBaseAnimStart) / duration))
        let eased = 1 - pow(1 - progress, 3)
        bottomBasePressProgress = bottomBaseAnimFrom
            + (bottomBaseAnimTo - bottomBaseAnimFrom) * CGFloat(eased)
        applyBottomBasePress()
        if progress >= 1 {
            link.invalidate()
            bottomBaseDisplayLink = nil
            bottomBasePressProgress = bottomBaseAnimTo
            applyBottomBasePress()
        }
    }

    func applyBottomBasePress() {
        bottomBlurView?.transform = chromeBottomBaseTransform()
        bottomBaseHighlightView?.alpha = UIAccessibility.isReduceTransparencyEnabled
            ? 0 : bottomBasePressProgress
    }

    /// 底栏选中态：分段器选段与 currentPage 双向同步。当前页不是 tab（搜索 /
    /// 个人主页）时选段置 noSegment，对应旧“全部灰色、无 pill”口径。
    /// 程序化设 selectedSegmentIndex 不发 valueChanged，不会与点按手势重入。
    func updateTabSelection() {
        guard let seg = bottomSegmented else { return }
        let index: Int
        switch currentPage {
        case .timeline: index = 0
        case .me: index = 1
        default: index = UISegmentedControl.noSegment
        }
        if seg.selectedSegmentIndex != index {
            seg.selectedSegmentIndex = index
            animateCapsuleFill(to: index == UISegmentedControl.noSegment ? nil : index)
        }
        // 时间线抽屉入口只在时间线页显示（其他页没有抽屉）；左边缘手势同口径开关。
        drawerMenuButton?.isHidden = currentPage != .timeline
        drawerEdgePan?.isEnabled = currentPage == .timeline
    }
}
