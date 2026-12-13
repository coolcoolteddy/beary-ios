import UIKit

// O-2 拆分：时间线左滑抽屉（自 SceneDelegate.swift 纯搬移，零行为变化）
// 2026-12-11 新形态（Li 定，按预览 v5 第 2 项）：抽屉压在时间线下面，
// 时间线右滑露出抽屉、无遮罩；左滑或点时间线收回。抽屉视图沉在内容下面，
// 面板静止不动，进度由宿主把内容（顶栏＋各页）右移面板宽来呈现。

/// 抽屉新形态度量（与 BearyTimelineDrawerViewController 侧同值，见该文件）。
private enum BearyChromeDrawerMetrics {
    /// 抽屉与内容交界的柔影宽（pt）。
    static let edgeShadowWidth: CGFloat = 16
    /// 交界柔影最深 alpha（内容左缘处，向左淡出）。
    static let edgeShadowAlpha: CGFloat = 0.12
    /// 深色下抽屉全开时首页提亮层 alpha（Li 2026-12-13 定：负一屏与首页
    /// 同为 #0B0B0D 融在一起，打开时首页搞浅一点）。白层 0.11 盖在
    /// #0B0B0D 上约得 #262628（预览定版 #24242A 同档）；卡片 surface1
    /// 同步抬到约 #2F2F33、仍比底亮一档，层级不塌；次要灰字同被抬亮，
    /// 对比不降。浅色提亮层为 clear，不生效。
    static let homeLightenAlpha: CGFloat = 0.11
    /// 交界曲边描线宽（pt）：浅色抽屉与首页同为白底，圆角切口露出的
    /// 仍是同色，只靠裁切看不见曲线（Li 2026-12-13 真机「圆角还是
    /// 没有」）；沿首页左缘弯角描一根 line 色细线，深浅色都显形。
    static let edgeStrokeWidth: CGFloat = 1
}

extension BearyChromeViewController {

    /// 抽屉滑出的内容位移（面板宽 × 进度）。
    var drawerSlideOffsetX: CGFloat {
        (timelineDrawerVC?.drawerWidth ?? 0) * drawerSlideProgress
    }

    /// 内容 transform：抽屉进度（X）与顶栏显隐（Y）叠加。setHeaderVisible
    /// 与抽屉进度都走这里，免得各自直写 transform 互相盖掉。
    func applyChromeContentTransforms() {
        let dx = drawerSlideOffsetX
        if let top = topGlass {
            top.transform = chromeTopBarTransform()
        }
        for child in children where child !== timelineDrawerVC {
            child.view.transform = CGAffineTransform(translationX: dx, y: 0)
            applyDrawerContentCorner(child.view, corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        }
        // 交界圆角恢复（Li 2026-12-13 问「之前的圆角怎么没了」）：旧形态
        // 面板右缘 20pt 圆角，2026-12-11 #3221 改抽屉沉底新形态时去掉；
        // 新形态圆角落在右移后首页的左缘两角，跟屏幕角同心，顶／底栏与
        // 提亮层同步裁，抽屉从弯角处露出来（深浅色同口径）。
        if let top = topGlass {
            applyDrawerContentCorner(top, corners: [.layerMinXMinYCorner])
        }
        if let bottom = bottomSegmented {
            applyDrawerContentCorner(bottom, corners: [.layerMinXMaxYCorner])
        }
        if let blur = bottomBlurView {
            applyDrawerContentCorner(blur, corners: [.layerMinXMaxYCorner])
        }
        // 底部渐进模糊垫全宽贴底，漏裁会填平首页左下弯角一截，同口径补裁。
        if let pad = bottomFadePad {
            applyDrawerContentCorner(pad, corners: [.layerMinXMaxYCorner])
        }
        if let lighten = drawerHomeLightenView {
            applyDrawerContentCorner(lighten, corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        }
        // 底栏组跟首页同进度同位移（Li 2026-12-13 定），收起下移在
        // chromeBottomBarTransform 里叠加。
        let bottomTransform = chromeBottomBarTransform()
        bottomSegmented?.transform = bottomTransform
        syncBottomFillOverlaysWithSegmented()
        bottomBlurView?.transform = chromeBottomBaseTransform()
        bottomFadePad?.transform = bottomTransform
        composeFabButton?.transform = bottomTransform
        drawerEdgeShadowView?.transform = CGAffineTransform(translationX: dx, y: 0)
        drawerEdgeShadowView?.alpha = drawerSlideProgress
        // 深色提亮层随内容右移（左缘贴内容左缘，不盖抽屉）、alpha 绑进度：
        // 跟手与动画都走 onProgressChanged，与位移同拍；关闭回 0 即恢复。
        drawerHomeLightenView?.transform = CGAffineTransform(translationX: dx, y: 0)
        drawerHomeLightenView?.alpha = drawerSlideProgress * BearyChromeDrawerMetrics.homeLightenAlpha
        // 曲边描线随内容同位移、alpha 绑进度；恒置最前（提亮层之上，
        // 免得深色提亮把线洗淡），关着 alpha 0 不显形。
        if let stroke = drawerEdgeStrokeView {
            stroke.transform = CGAffineTransform(translationX: dx, y: 0)
            stroke.alpha = drawerSlideProgress
            view.bringSubviewToFront(stroke)
        }
        // 提亮层兼作右侧拦截层（Li 2026-12-13 真机：负一屏打开后右侧
        // 时间线还能互动滑动）：它随内容右移、只盖 x>=dx 的右侧内容、
        // 不盖抽屉面板，progress>0 时开触摸，hitTest 停在它上面，
        // 竖滑／按钮／卡片手势都落不到内容；宿主 view 的点按／左滑
        // 收抽屉手势仍能收到子视图上的触摸，点右侧关闭照常。
        // progress 回 0 自动关拦截，内容恢复互动。
        drawerHomeLightenView?.isUserInteractionEnabled = drawerSlideProgress > 0
    }

    /// 抽屉打开时给右移内容左缘裁屏幕圆角；关着恢复方角不裁剪。
    private func applyDrawerContentCorner(_ view: UIView, corners: CACornerMask) {
        if drawerSlideProgress > 0 {
            view.layer.cornerRadius = BearyScreenCornerRadius.current
            view.layer.maskedCorners = corners
            view.layer.cornerCurve = .continuous
            view.clipsToBounds = true
        } else if view.layer.cornerRadius != 0 {
            view.layer.cornerRadius = 0
            view.clipsToBounds = false
        }
    }

    /// 装抽屉 child VC 并挂左边缘手势（buildChrome 末尾调一次）。
    /// 抽屉视图沉在内容下面（见 bringChromeToFront）；关着时视图 hidden，不挡触摸。
    func installTimelineDrawerIfNeeded() {
        guard timelineDrawerVC == nil else { return }
        let drawer = BearyTimelineDrawerViewController()
        addChild(drawer)
        drawer.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(drawer.view)
        NSLayoutConstraint.activate([
            drawer.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            drawer.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            drawer.view.topAnchor.constraint(equalTo: view.topAnchor),
            drawer.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawer.didMove(toParent: self)
        // 抽屉在内容下面：视图沉底（bringChromeToFront 里同样沉底，页切换不翻上来）。
        view.sendSubviewToBack(drawer.view)
        // 抽屉与内容交界的柔影：贴内容左缘，随内容平移；关着时 alpha 0。
        let shadow = makeDrawerEdgeShadowView()
        view.insertSubview(shadow, aboveSubview: drawer.view)
        // 约束必须在入层级后激活：未入层级就激活与宿主 view 的锚点约束，
        // Auto Layout 找不到共同祖先会抛异常（139 启动即崩，iOS 27.3 实证）。
        NSLayoutConstraint.activate([
            shadow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: -BearyChromeDrawerMetrics.edgeShadowWidth),
            shadow.widthAnchor.constraint(equalToConstant: BearyChromeDrawerMetrics.edgeShadowWidth),
            shadow.topAnchor.constraint(equalTo: view.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerEdgeShadowView = shadow
        // 深色首页提亮层：全屏盖在内容（页＋顶/底栏＋FAB）之上，
        // 打开时兼作右侧拦截层挡内容触摸（见 applyChromeContentTransforms），
        // 随内容右移只盖首页不盖抽屉；动态色深色白、浅色 clear，深浅切换
        // 自动跟随、无需 trait 回调。层序由 bringChromeToFront 恒置最前
        // （veil 在其后添加、仍盖它）。alpha 由 applyChromeContentTransforms
        // 按进度设，关着时 0。
        let lighten = UIView()
        lighten.translatesAutoresizingMaskIntoConstraints = false
        lighten.isUserInteractionEnabled = false
        lighten.alpha = 0
        lighten.backgroundColor = UIColor { t in
            t.userInterfaceStyle == .dark ? .white : .clear
        }
        view.addSubview(lighten)
        NSLayoutConstraint.activate([
            lighten.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lighten.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            lighten.topAnchor.constraint(equalTo: view.topAnchor),
            lighten.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerHomeLightenView = lighten
        // 交界曲边描线：全屏尺寸随内容右移，路径只描左缘两弯角＋竖边
        // （见 BearyDrawerEdgeStrokeView）；不挡触摸，alpha 由
        // applyChromeContentTransforms 按进度设，关着时 0。
        let stroke = BearyDrawerEdgeStrokeView()
        stroke.translatesAutoresizingMaskIntoConstraints = false
        stroke.isUserInteractionEnabled = false
        stroke.alpha = 0
        view.addSubview(stroke)
        NSLayoutConstraint.activate([
            stroke.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stroke.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stroke.topAnchor.constraint(equalTo: view.topAnchor),
            stroke.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerEdgeStrokeView = stroke
        var drawerWasOpen = false
        drawer.onOpenStateChanged = { [weak self] isOpen in
            guard let self = self else { return }
            self.updateTabSelection()
            // 读屏：抽屉真关上后焦点回顶栏菜单钮（打开时焦点进抽屉
            // 标题，见抽屉 open）；有 modal 正盖着时不抢 modal 的焦点。
            if drawerWasOpen, isOpen == false, self.presentedViewController == nil {
                UIAccessibility.post(notification: .screenChanged, argument: self.drawerMenuButton)
            }
            drawerWasOpen = isOpen
        }
        drawer.onProgressChanged = { [weak self] progress in
            self?.drawerSlideProgress = progress
            self?.drawerCloseTap?.isEnabled = progress > 0
            self?.applyChromeContentTransforms()
        }
        drawer.onOpenTrash = { [weak self] in self?.presentTrash() }
        drawer.onOpenBook = { [weak self] filter, flight in self?.presentDiaryBook(filter: filter, flight: flight) }
        drawer.onSwitchBook = { [weak self, weak drawer] bookId in
            guard let self = self else { return }
            self.ensureTimelineVC().setBookScope(bookId)
            drawer?.selectedTagFilter = nil
        }
        drawer.onSelectTagFilter = { [weak self, weak drawer] tag in
            guard let self = self else { return }
            self.ensureTimelineVC().setTagFilter(tag)
            drawer?.close(animated: true)
        }
        drawer.onOpenFavorites = { [weak self] in self?.presentFavorites() }
        drawer.onOpenArchived = { [weak self] in self?.presentArchived() }
        drawer.onOpenSettings = { [weak self] in self?.presentSettings() }
        timelineDrawerVC = drawer
        let edgePan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleDrawerEdgePan(_:)))
        edgePan.edges = .left
        edgePan.delegate = self
        view.addGestureRecognizer(edgePan)
        drawerEdgePan = edgePan
        // 内容左滑收抽屉（抽屉开着时才放行；与时间线表竖滑的仲裁见
        // wireDrawerClosePanPriority，表竖滑时收抽屉手势先败）。
        let closePan = UIPanGestureRecognizer(target: self, action: #selector(handleDrawerClosePan(_:)))
        closePan.delegate = self
        view.addGestureRecognizer(closePan)
        drawerClosePan = closePan
        // 点时间线收抽屉（只在抽屉开着时启用，点按不落到底层控件）。
        let closeTap = UITapGestureRecognizer(target: self, action: #selector(didTapDrawerContent))
        closeTap.delegate = self
        closeTap.isEnabled = false
        view.addGestureRecognizer(closeTap)
        drawerCloseTap = closeTap
        updateTabSelection()
    }

    /// 交界柔影：左清右深的横向渐变，贴内容左缘；平时藏在屏左外、alpha 0。
    private func makeDrawerEdgeShadowView() -> UIView {
        let shadow = BearyDrawerEdgeShadowView()
        shadow.translatesAutoresizingMaskIntoConstraints = false
        shadow.isUserInteractionEnabled = false
        shadow.alpha = 0
        // 约束不在此处激活：shadow 尚未入层级，见 installTimelineDrawerIfNeeded。
        return shadow
    }

    /// 内容左滑收抽屉时，时间线表的竖滑手势须等收抽屉手势先败——否则表
    /// 先认出手势，内容上的左滑永远抢不过表。只在抽屉打开入口（左缘手势
    /// ／菜单钮）调一次即可；表重建后下一次打开入口再接一次。
    func wireDrawerClosePanPriority() {
        guard let closePan = drawerClosePan,
              let tablePan = timelineVC?.tableView.panGestureRecognizer else { return }
        tablePan.require(toFail: closePan)
    }

    /// 顶栏菜单钮：开／关抽屉（只在时间线页显示，见 updateTabSelection）。
    @objc func didTapDrawerMenu() {
        guard let drawer = timelineDrawerVC else { return }
        if drawer.isOpen {
            drawer.close(animated: true)
        } else {
            wireDrawerClosePanPriority()
            drawer.selectedTagFilter = timelineVC?.selectedTagFilter
            drawer.currentBookId = timelineVC?.selectedBookId
            drawer.open(animated: true)
        }
    }

    /// 左边缘右滑开抽屉（只认左缘起手：edges = .left，手指从屏外起步才触发，
    /// 卡片右滑与日历手势都在屏内起手、不抢；同时 edgeDismiss 的 present 手势
    /// 只在 modal 里起手，两边不同时生效）。打开中途：模态页已开时
    /// drawerEdgePan 仍在，但 present 覆写已在开页前收抽屉，抽屉此刻是关的；
    /// modal 盖在上面时手指碰不到 Chrome 的左缘，手势实收不到事件。
    /// 另有兜底：手势 delegate 只放行时间线页。
    @objc func handleDrawerEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard let drawer = timelineDrawerVC else { return }
        switch pan.state {
        case .began:
            wireDrawerClosePanPriority()
            drawer.selectedTagFilter = timelineVC?.selectedTagFilter
            drawer.currentBookId = timelineVC?.selectedBookId
            drawer.beginInteractiveOpen()
        case .changed:
            drawer.updateInteractiveOpen(translationX: pan.translation(in: view).x)
        case .ended, .cancelled, .failed:
            drawer.finishInteractiveOpen(velocity: pan.velocity(in: view).x)
        default:
            break
        }
    }

    /// 内容左滑收抽屉（1:1 跟手；滑回超 1/3 或向左一甩即关，不够弹回打开态）。
    /// 位移取 Chrome view 坐标系，与抽屉视图同尺寸同原点，数值可直接用。
    @objc func handleDrawerClosePan(_ pan: UIPanGestureRecognizer) {
        guard let drawer = timelineDrawerVC else { return }
        switch pan.state {
        case .began:
            drawer.beginInteractiveClose()
        case .changed:
            drawer.updateInteractiveClose(translationX: pan.translation(in: view).x)
        case .ended, .cancelled, .failed:
            drawer.updateInteractiveClose(translationX: pan.translation(in: view).x)
            drawer.finishInteractiveClose(velocity: pan.velocity(in: view).x)
        default:
            break
        }
    }

    /// 点时间线收抽屉（点按不落到底层控件，见 closeTap 的放行条件）。
    @objc func didTapDrawerContent() {
        timelineDrawerVC?.close(animated: true)
    }
}

/// 抽屉交界曲边描线：沿右移后首页左缘描屏幕圆角弯角＋竖边。
/// 浅色抽屉与首页同为白底，圆角切口同色不可见，靠这根 line 色细线
/// 显形；深色已有提亮色差，描线只补轮廓。路径内缩半线宽，免得
/// 竖边描线被自身 bounds 裁掉一半。
private final class BearyDrawerEdgeStrokeView: UIView {
    private let strokeLayer = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        strokeLayer.fillColor = UIColor.clear.cgColor
        strokeLayer.lineWidth = BearyChromeDrawerMetrics.edgeStrokeWidth
        layer.addSublayer(strokeLayer)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        strokeLayer.frame = bounds
        let inset = BearyChromeDrawerMetrics.edgeStrokeWidth / 2
        let radius = min(BearyScreenCornerRadius.current, bounds.height / 2)
        guard radius > inset, bounds.width > radius, bounds.height > radius * 2 else {
            strokeLayer.path = nil
            return
        }
        let path = UIBezierPath()
        path.addArc(withCenter: CGPoint(x: radius, y: radius),
                    radius: radius - inset,
                    startAngle: -.pi / 2, endAngle: .pi, clockwise: false)
        path.addLine(to: CGPoint(x: inset, y: bounds.height - radius))
        path.addArc(withCenter: CGPoint(x: radius, y: bounds.height - radius),
                    radius: radius - inset,
                    startAngle: .pi, endAngle: .pi / 2, clockwise: false)
        strokeLayer.path = path.cgPath
        updateStrokeColor()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateStrokeColor()
        }
    }

    private func updateStrokeColor() {
        strokeLayer.strokeColor = BearyColors.line.resolvedColor(with: traitCollection).cgColor
    }
}

/// 交界柔影视图：横向渐变贴内容左缘（左清右深），纵向两端按屏幕圆角
/// 半径淡出。柔影本体是全高直矩形，不淡出时其右缘最深处在上下弯角
/// 切口区仍直竖贯穿——浅色抽屉白底上会留一条直边，与底部渐进模糊垫
/// 填弯角同类（Li 2026-12-13 深色真机报底部弯角直竖线时同查）。纵向
/// 线性淡出近似弯角曲线离直边的距离，弯角区柔影自然收掉、不硬切；
/// 直边段（两弯角之间）满强度不变。
private final class BearyDrawerEdgeShadowView: UIView {
    private let gradientLayer = CAGradientLayer()
    private let fadeMaskLayer = CAGradientLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradientLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(BearyChromeDrawerMetrics.edgeShadowAlpha).cgColor,
        ]
        gradientLayer.startPoint = CGPoint(x: 0, y: 0.5)
        gradientLayer.endPoint = CGPoint(x: 1, y: 0.5)
        layer.addSublayer(gradientLayer)
        fadeMaskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.white.cgColor,
            UIColor.white.cgColor,
            UIColor.clear.cgColor,
        ]
        fadeMaskLayer.startPoint = CGPoint(x: 0.5, y: 0)
        fadeMaskLayer.endPoint = CGPoint(x: 0.5, y: 1)
        layer.mask = fadeMaskLayer
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        gradientLayer.frame = bounds
        fadeMaskLayer.frame = bounds
        let radius = min(BearyScreenCornerRadius.current, bounds.height / 2)
        let fade = bounds.height > 0 ? radius / bounds.height : 0
        fadeMaskLayer.locations = [
            NSNumber(value: 0),
            NSNumber(value: Double(fade)),
            NSNumber(value: Double(1 - fade)),
            NSNumber(value: 1),
        ]
    }
}
