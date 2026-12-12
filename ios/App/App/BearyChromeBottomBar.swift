import UIKit

// O-2 拆分：底栏胶囊填色（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {

    /// 底栏选中格底色（原系统指示器值；自绘胶囊与 selectedSegmentTintColor 共用一处）。
    static var bottomSelectedTintColor: UIColor {
        UIColor { trait in
            if trait.userInterfaceStyle == .dark {
                return BearyColors.bg.withAlphaComponent(0.52).resolvedColor(with: trait)
            }
            return UIColor.black.withAlphaComponent(0.12)
        }
    }

    /// 1×1 全透明图：盖掉系统选中指示器（公开 API，不碰私有视图）。
    static func clearPixelImage() -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1))
        return renderer.image { _ in }
    }

    /// 底栏填色覆盖层搭建（只在 buildChrome 调一次）：三段常驻描边图，填色版另挂
    /// 三层覆盖（见 bottomFillOverlays），遮罩初始按当前滑块位置算。搭建后不再
    /// 调 setImage，内部重排不会再把段图标画到覆盖层之上。

    func setupBottomFillOverlays() {
        guard let seg = bottomSegmented else { return }
        for index in 0..<3 {
            let pair = tabOutlineIcons[index]
            seg.setImage(segmentIcon(named: pair.0, officialFallback: pair.1), forSegmentAt: index)
        }
        for index in 0..<3 {
            let overlay = UIImageView(image: segmentIcon(named: tabFilledIcons[index], officialFallback: tabFilledIcons[index]))
            // 填色跟主题：浅色黑、深色白（BearyColors.ink 为动态色，换主题自动跟）。
            overlay.tintColor = BearyColors.ink
            overlay.isUserInteractionEnabled = false
            overlay.isAccessibilityElement = false
            overlay.translatesAutoresizingMaskIntoConstraints = false
            seg.addSubview(overlay)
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

    /// 底栏选中胶囊与填色（Li 2026-11-22 定，2026-11-28 改跟滑块实时位置，
    /// 2026-11-30 再改按滑块边缘实时裁剪，2026-12-09 改 Threads 式胶囊与
    /// 填色一起跟手指）：三段描边图常驻，填色靠覆盖层＋遮罩（见
    /// bottomFillOverlays）；每帧按 capsuleSliderX 重算各段遮罩框：滑块矩形与
    /// 该段图标框的交集，同时把自绘胶囊（bottomCapsuleView）摆到同一位置——
    /// 胶囊与填色同一驱动值，拖动时一起跟手指。点按切换（valueChanged）、手指拖动
    /// （bottomSegmentTrackingChanged）、程序化同步（updateTabSelection）三路
    /// 都调这里；遮罩与胶囊改走 CATransaction 关隐式动画，否则 mask.frame 每帧
    /// 带 0.25s 默认动画、填色边缘会拖在滑块后面。选中底色、尺寸、位置与回顶／
    /// 刷新手势一律不动。
    func updateBottomFillMasks() {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        guard bottomFillOverlays.count == 3 else { return }
        let segmentWidth = seg.bounds.width / 3
        let pillRect: CGRect?
        if let sliderX = capsuleSliderX {
            pillRect = CGRect(x: sliderX - capsuleHalfWidth, y: 0, width: capsuleHalfWidth * 2, height: seg.bounds.height)
        } else {
            pillRect = nil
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
        // 自绘胶囊与填色同一驱动值：胶囊中心 = capsuleSliderX，几何与遮罩的
        // pillRect 一致（宽 93、纵向 inset 约 1.5、全圆角）；无滑块（noSegment）
        // 时胶囊与填色一起藏。位置每帧重算，与遮罩同在关隐式动画的事务里。
        if let capsule = bottomCapsuleView {
            if let sliderX = capsuleSliderX {
                capsule.isHidden = false
                capsule.bounds = CGRect(x: 0, y: 0, width: capsuleHalfWidth * 2, height: max(0, seg.bounds.height - 3))
                capsule.layer.cornerRadius = capsule.bounds.height / 2
                capsule.center = CGPoint(x: sliderX, y: seg.bounds.midY)
            } else {
                capsule.isHidden = true
            }
        }
        CATransaction.commit()
        // 填色提回最上层：分段器内部视图（段图标＋系统玻璃 pill）会在布局／切段时
        // 被系统重新排到自加子视图之上；
        // 不提回，填色覆盖层会被选中格底色（深色 bg 52%）盖住、白 0.96 被压暗一半
        // （Li 实测：深色房子填色内约 125 vs 描边 255）。
        for overlay in bottomFillOverlays {
            seg.bringSubviewToFront(overlay)
        }
    }

    /// 滑块滑动时让填色跟滑块走：滑块中心从当前位置向目标段中心插值，遮罩每帧
    /// 跟滑块中心重算（见 updateBottomFillMasks），填色边缘即滑块边缘。
    /// 点按／程序化切换都走这里；减动效或栏未布局时直接落到目标段（无滑动，填色也无延迟）。
    /// 连续点按会从滑块当前位置重开插值，不会跳回起点；to 为 nil 时滑块消失、
    /// 三段全描边（noSegment）。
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
        (CGFloat(index) + 0.5) * (seg.bounds.width / 3)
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

    /// 手指在底栏上拖动时胶囊与填色一起跟手指走（Threads 式，Li 2026-12-09 定）：
    /// 滑块中心即手指 x，胶囊与遮罩每帧重算，填色边缘与胶囊边缘一起贴着手指
    /// 扫过图标；手指离开后滑块滑向落点段——手指过段中点系统已提交新段
    /// （valueChanged 已发，跟新选段），没过则弹回旧段（取消时同样回旧段），
    /// 与右滑返回“过半完成”同口径。
    func bottomSegmentTrackingChanged(_ x: CGFloat?) {
        guard let seg = bottomSegmented, seg.bounds.width > 0 else { return }
        guard let x = x else {
            let committed: Int? = seg.selectedSegmentIndex == UISegmentedControl.noSegment ? nil : seg.selectedSegmentIndex
            // 若已有向同一目标的滑动在跑，不重开（valueChanged 刚发的滑动即此情形）。
            if capsuleDisplayLink != nil && capsuleAnimTo == (committed ?? -1) { return }
            animateCapsuleFill(to: committed)
            return
        }
        capsuleDisplayLink?.invalidate()
        capsuleDisplayLink = nil
        capsuleSliderX = min(max(x, 0), seg.bounds.width)
        updateBottomFillMasks()
    }

    /// 底栏选中态：分段器选段与 currentPage 双向同步。当前页不是 tab（搜索 /
    /// 个人主页）时选段置 noSegment，对应旧“全部灰色、无 pill”口径。
    /// 程序化设 selectedSegmentIndex 不发 valueChanged，不会与点按手势重入。
    func updateTabSelection() {
        guard let seg = bottomSegmented else { return }
        let index: Int
        switch currentPage {
        case .timeline: index = 0
        case .memory: index = 1
        case .me: index = 2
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
