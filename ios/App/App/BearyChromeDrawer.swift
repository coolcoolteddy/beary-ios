import UIKit

// O-2 拆分：时间线左滑抽屉（自 SceneDelegate.swift 纯搬移，零行为变化）
// 2026-12-11 新形态（Li 定，按预览 v5 第 2 项）：抽屉压在时间线下面，
// 时间线右滑露出抽屉、无遮罩；左滑或点时间线收回。抽屉视图沉在内容下面，
// 面板静止不动，进度由宿主把内容（顶栏＋各页）右移面板宽来呈现。

/// 抽屉新形态度量（与 BearyTimelineDrawerViewController 侧同值，见该文件）。
private enum BearyChromeDrawerMetrics {
    /// 首页左缘圆角（pt）：与屏幕圆角一致（Li 2026-12-16 定，
    /// 推翻 12-14 卡片档 28）；右移后首页左上／左下同半径同圆心，
    /// 页／顶栏／底栏／罩层走同一条轮廓遮罩（SE 方角屏为 0）。
    static var edgeRadius: CGFloat { BearyScreenCornerRadius.current }
    /// 交界柔影模糊半径（pt）：影子沿左缘圆角轮廓投，不再是直竖渐变带
    /// （旧版 16pt 直带＋竖直描线，Li 同报「还有这直线」）。
    static let edgeShadowRadius: CGFloat = 18
    /// 交界柔影全开时不透明度（随进度乘 alpha）。
    static let edgeShadowAlpha: Float = 0.16
    /// 抽屉全开时首页罩层 alpha（Li 2026-12-14 定 v6）：深色白层
    /// 0.05 提亮（旧 0.11 太白洗淡，底 #0B0B0D 约抬到 #171719、
    /// 卡片约 #232326，与负一屏仍差一档）；浅色黑层 0.10 压暗，
    /// 首页退后、负一屏浮前。alpha 随进度乘，深浅互斥。
    static let homeLightenAlphaDark: CGFloat = 0.01
    static let homeDimAlphaLight: CGFloat = 0.10
    /// 交界曲边描线宽（pt）：浅色抽屉与首页同为白底，圆角切口露出的
    /// 仍是同色，只靠裁切看不见曲线（Li 2026-12-13 真机「圆角还是
    /// 没有」）；沿首页左缘弯角描一根 line 色细线，深浅色都显形。
    static let edgeStrokeWidth: CGFloat = 1
    /// 首页统一轮廓遮罩的 layer 名（认领自有遮罩、与层自有遮罩区分）。
    static let homeMaskName = "bearyDrawerHomeMask"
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
        // 新形态圆角落在右移后首页的左缘两角（屏幕圆角 edgeRadius，见
        // 度量注释），页／顶栏／底栏／提亮层走同一条轮廓遮罩同框同心，
        // 抽屉从弯角处露出来（深浅色同口径）。
        if let top = topGlass {
            applyDrawerContentCorner(top, corners: [.layerMinXMinYCorner])
        }
        if let bottom = bottomSegmented {
            applyDrawerContentCorner(bottom, corners: [.layerMinXMaxYCorner])
        }
        // 底栏渐变模糊垫全宽贴底边，旧版只跟移不挂统一轮廓遮罩：
        // 抽屉打开时垫的左下仍是方角，灰色模糊填满下弯角外侧、
        // 左缘竖直贯穿到屏底（Li 2026-12-18 真机「下方圆角还有
        // 问题，还有竖线」）。同挂统一遮罩（渐变遮罩取交集，见
        // applyDrawerContentCorner），下角与页同弧。
        if let pad = bottomBlurPad {
            applyDrawerContentCorner(pad, corners: [.layerMinXMaxYCorner])
        }
        if let lighten = drawerHomeLightenView {
            applyDrawerContentCorner(lighten, corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        }
        // 底栏组跟首页同进度同位移（Li 2026-12-13 定），收起下移在
        // chromeBottomBarTransform 里叠加。
        let bottomTransform = chromeBottomBarTransform()
        bottomBlurPad?.transform = bottomTransform
        bottomSegmented?.transform = bottomTransform
        composeFabButton?.transform = bottomTransform
        // 圣诞积雪锚在底栏/＋的布局锚点上，锚点不随 transform 走：
        // 抽屉进度位移须同给积雪层，否则底栏移走积雪留原位
        // （148 真机）。显隐 alpha 仍由 setBarsVisible 管。
        for cap in christmasSnowCaps {
            cap.transform = bottomTransform
        }
        drawerEdgeShadowView?.transform = CGAffineTransform(translationX: dx, y: 0)
        drawerEdgeShadowView?.alpha = drawerSlideProgress
        // 罩层随内容右移（左缘贴内容左缘，不盖抽屉）、alpha 绑进度：
        // 深色白提亮 0.05、浅色黑压暗 0.10（Li 2026-12-14 定 v6）；
        // 跟手与动画都走 onProgressChanged，与位移同拍；关闭回 0 恢复。
        drawerHomeLightenView?.transform = CGAffineTransform(translationX: dx, y: 0)
        let veilAlpha = traitCollection.userInterfaceStyle == .dark
            ? BearyChromeDrawerMetrics.homeLightenAlphaDark
            : BearyChromeDrawerMetrics.homeDimAlphaLight
        drawerHomeLightenView?.alpha = drawerSlideProgress * veilAlpha
        // 曲边描线随内容同位移、alpha 绑进度；恒置最前（提亮层之上，
        // 免得深色提亮把线洗淡），关着 alpha 0 不显形。
        if let stroke = drawerEdgeStrokeView {
            stroke.transform = CGAffineTransform(translationX: dx, y: 0)
            stroke.alpha = drawerSlideProgress * 0.7
            if view.subviews.last !== stroke {
                view.bringSubviewToFront(stroke)
            }
        }
        // 横幅（开发者／离线）是全宽首页层，旧版不跟移、不裁角：抽屉开着
        // 时横幅仍贴屏左盖住负一屏顶部。同口径跟移＋统一轮廓遮罩。
        for banner in [devBannerView, offlineBannerView] {
            guard let banner else { continue }
            banner.transform = CGAffineTransform(translationX: dx, y: 0)
            applyDrawerContentCorner(banner, corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        }
        // 同步缝线钉内容展示区顶部（Li 2026-12-16 定）：抽屉推开
        // 内容时随内容同位移，不定死在顶栏下。位移经 seam 自身
        // 合成（与按压轻缩叠加，不互相盖）。
        if let seam = syncSeamView {
            seam.drawerOffsetX = dx
            applyDrawerContentCorner(seam, corners: [.layerMinXMinYCorner, .layerMinXMaxYCorner])
        }
        // 提亮层兼作右侧拦截层（Li 2026-12-13 真机：负一屏打开后右侧
        // 时间线还能互动滑动）：它随内容右移、只盖 x>=dx 的右侧内容、
        // 不盖抽屉面板，progress>0 时开触摸，hitTest 停在它上面，
        // 竖滑／按钮／卡片手势都落不到内容；宿主 view 的点按／左滑
        // 收抽屉手势仍能收到子视图上的触摸，点右侧关闭照常。
        // progress 回 0 自动关拦截，内容恢复互动。
        drawerHomeLightenView?.isUserInteractionEnabled = drawerSlideProgress > 0
    }

    /// 首页各层统一遮罩：同一条左缘圆角轮廓（宿主全屏矩形、左上／左下
    /// edgeRadius）换算到各层自身坐标后挂 mask，页／顶栏／底栏／提亮层
    /// 同框同轮廓。旧版逐层写 cornerRadius＋maskedCorners：顶栏帧顶边
    /// 推到屏外 12pt、弧圆心与页差 12pt 成双弧；底栏胶囊高 58 却被写
    /// 62 半径、关抽屉时又被清零毁掉自身胶囊圆角；clipsToBounds 还会
    /// 裁掉顶栏 hairline 阴影。mask 不动各层自身圆角与裁剪设置。
    /// corners 参数保留只为不动调用点（底栏拆自绘支同改此函数调用区），
    /// 轮廓恒为左缘两角，不再按层分角。
    /// 遮罩常驻不随进度摘除：落位动画在动画块内一次写终值进度，关闭时
    /// 若按 progress==0 摘遮罩，动画全程左缘变方角；常驻时关着的弧在
    /// 屏幕物理圆角之外（edgeRadius ≤ 屏幕圆角），不切可见像素。
    private func applyDrawerContentCorner(_ view: UIView, corners: CACornerMask) {
        _ = corners
        let host = self.view.bounds
        guard host.width > 0, host.height > 0 else { return }
        // view.center 是布局中心、不受 transform 影响，帧原点由此反推；
        // 宿主矩形换到该层坐标：顶栏等帧原点不在宿主原点的层，弧圆心
        // 仍落在宿主左上／左下，与页同心。
        let origin = CGPoint(x: view.center.x - view.bounds.width / 2,
                             y: view.center.y - view.bounds.height / 2)
        let rect = CGRect(x: -origin.x, y: -origin.y, width: host.width, height: host.height)
        let radius = BearyChromeDrawerMetrics.edgeRadius
        // 已有自有遮罩的层（如渐进模糊垫的渐变遮罩）不覆盖：把轮廓遮罩
        // 挂到其 mask 的 mask 上，两层遮罩取交集。
        let shape: CAShapeLayer
        if let existing = view.layer.mask, existing.name != BearyChromeDrawerMetrics.homeMaskName {
            shape = (existing.mask as? CAShapeLayer) ?? CAShapeLayer()
            if existing.mask !== shape { existing.mask = shape }
        } else {
            shape = (view.layer.mask as? CAShapeLayer) ?? CAShapeLayer()
            if view.layer.mask !== shape { view.layer.mask = shape }
        }
        shape.name = BearyChromeDrawerMetrics.homeMaskName
        // 缓存：轮廓只随宿主尺寸／半径／层原点变，跟手每帧值不变时
        // 不重建 path、不重赋 frame/path（重赋新 CGPath 会标脏 6+ 层
        // 全屏 mask、逐帧离屏重合成，是打开卡顿主因之一）。
        let cacheKey = "\(host.width)x\(host.height)r\(radius)"
        if shape.frame == rect,
           shape.value(forKey: "bearyDrawerMaskKey") as? String == cacheKey {
            return
        }
        shape.setValue(cacheKey, forKey: "bearyDrawerMaskKey")
        shape.frame = rect
        shape.path = UIBezierPath(roundedRect: CGRect(origin: .zero, size: host.size),
                                  byRoundingCorners: [.topLeft, .bottomLeft],
                                  cornerRadii: CGSize(width: radius, height: radius)).cgPath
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
        // 柔影层与宿主同尺寸：shadowPath 是首页左缘圆角轮廓，影子沿弧投；
        // 随内容右移（applyChromeContentTransforms），关着 alpha 0。
        NSLayoutConstraint.activate([
            shadow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            shadow.topAnchor.constraint(equalTo: view.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerEdgeShadowView = shadow
        // 首页罩层（深色提亮／浅色压暗）：全屏盖在内容（页＋顶/底栏＋FAB）之上，
        // 打开时兼作右侧拦截层挡内容触摸（见 applyChromeContentTransforms），
        // 随内容右移只盖首页不盖抽屉；动态色深色白、浅色黑，深浅切换
        // 颜色自动跟随（alpha 档位在 applyChromeContentTransforms 按
        // trait 取，切换后下一次进度／布局即对齐）。层序恒置最前
        // （veil 在其后添加、仍盖它）。alpha 由 applyChromeContentTransforms
        // 按进度设，关着时 0。
        let lighten = UIView()
        lighten.translatesAutoresizingMaskIntoConstraints = false
        lighten.isUserInteractionEnabled = false
        lighten.alpha = 0
        lighten.backgroundColor = UIColor { t in
            t.userInterfaceStyle == .dark ? .white : .black
        }
        view.addSubview(lighten)
        NSLayoutConstraint.activate([
            lighten.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lighten.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            lighten.topAnchor.constraint(equalTo: view.topAnchor),
            lighten.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerHomeLightenView = lighten
        // 交界曲边描线：全屏尺寸随内容右移，路径只描左缘两弯角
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
        // 首页统一轮廓遮罩常驻（见 applyDrawerContentCorner），装好先挂一次；
        // 此后进度／布局变化时 applyChromeContentTransforms 逐层刷新路径。
        applyChromeContentTransforms()
    }

    /// 交界柔影：沿首页左缘圆角轮廓投影（见 BearyDrawerEdgeShadowView）；alpha 0 起。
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

/// 抽屉交界描线：只描右移后首页左缘两道弯角弧，竖边不描
/// （Li 2026-12-18 真机「还有竖线」：整条轮廓描线在竖边读作
/// 一根硬直线；竖边分界靠交界柔影＋罩层压暗，弯角同色底下
/// 靠弧线显形）。1pt line 色克制，alpha 绑进度。
/// 半径与首页统一遮罩同值同圆心，描线贴遮罩边缘，内缩半线宽。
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
        let radius = min(BearyChromeDrawerMetrics.edgeRadius, bounds.height / 2)
        guard radius > inset, bounds.width > radius, bounds.height > radius * 2 else {
            strokeLayer.path = nil
            return
        }
        // 只描两道弯角弧，竖边留空（见类注释）：下弧起笔先 move
        // 到弧起点，免得 addArc 自动连出竖直线段。
        let path = UIBezierPath()
        path.addArc(withCenter: CGPoint(x: radius, y: radius),
                    radius: radius - inset,
                    startAngle: -.pi / 2, endAngle: .pi, clockwise: false)
        path.move(to: CGPoint(x: inset, y: bounds.height - radius))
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

/// 交界柔影视图：与宿主同尺寸，shadowPath 取首页左缘圆角轮廓（左上／
/// 左下 edgeRadius、其余方角），影子沿弧与竖边柔投到负一屏上，首页
/// 读作浮起的卡。旧版是 16pt 横向渐变直带＋纵向线性淡出近似弯角，
/// 直带右缘在弯角区仍竖直贯穿、与弧对不上（Li 2026-12-14 真机
/// 「上下圆角还没弄好，还有这直线」）。本层无填充，影子只由
/// shadowPath 产生；alpha 绑抽屉进度（applyChromeContentTransforms）。
private final class BearyDrawerEdgeShadowView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = BearyChromeDrawerMetrics.edgeShadowAlpha
        layer.shadowRadius = BearyChromeDrawerMetrics.edgeShadowRadius
        layer.shadowOffset = CGSize(width: -3, height: 0)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let radius = BearyChromeDrawerMetrics.edgeRadius
        layer.shadowPath = UIBezierPath(roundedRect: bounds,
                                        byRoundingCorners: [.topLeft, .bottomLeft],
                                        cornerRadii: CGSize(width: radius, height: radius)).cgPath
    }
}
