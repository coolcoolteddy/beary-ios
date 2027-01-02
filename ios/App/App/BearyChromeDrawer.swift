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
    // 交界描线已删（Li 2026-12-19「没裁干净」）：描线在弧外留浅色
    // 弧形残边。淡阴影按 Li 2026-12-19 17:50 定版另做（见下）：落在
    // 负一屏上、贴首页左缘、圆角跟上、极淡渐变消失，像 Threads。
    /// 首页左缘淡阴影：阴影层与首页同轮廓同圆心（shadowPath 即统一
    /// 遮罩那条左缘圆角轮廓）、零偏移，模糊向外衰减；层夹在负一屏
    /// 与首页之间，右半被首页盖住，只露左缘外由强到弱消失的那半，
    /// 上下随圆角弧走、不做直线条。峰值按 Threads 截图量得约 0.075、
    /// 向左约 40pt 消失（预览 v7），浅色取 0.10 抵模糊摊薄；深色底
    /// 暗、黑影近乎看不见，取 0.40 才有一档层级。alpha 随进度乘，
    /// 关着为 0。浓度与半径是定版局部例外（规范 §2 深色单层黑影
    /// 0.24 上限不管本渐变影，2026-12-22 UI 审计 UV-07 核定不封顶）；
    /// 影色按 §2 收口：浅色暖灰、深色黑。
    static let homeShadowRadius: CGFloat = 20
    static let homeShadowOpacityLight: Float = 0.10
    static let homeShadowOpacityDark: Float = 0.40
    /// 阴影子层名（认领自有子层、与宿主其他子层区分）。
    static let homeShadowLayerName = "bearyDrawerHomeShadow"
    /// 抽屉全开时首页罩层 alpha（Li 2026-12-14 定 v6）：深色白层
    /// 0.05 提亮（旧 0.11 太白洗淡，底 #0B0B0D 约抬到 #171719、
    /// 卡片约 #232326，与负一屏仍差一档）；浅色黑层 0.10 压暗，
    /// 首页退后、负一屏浮前。alpha 随进度乘，深浅互斥。
    static let homeDimAlphaDark: CGFloat = 0.12
    static let homeDimAlphaLight: CGFloat = 0.19
    /// 首页统一轮廓遮罩的 layer 名（认领自有遮罩、与层自有遮罩区分）。
    static let homeMaskName = "bearyDrawerHomeMask"
}

extension BearyChromeViewController {

    /// 抽屉滑出的内容位移（面板宽 × 进度）。分栏时抽屉宽跟随
    /// 左栏宽（2026-12-20 分栏收口）：位移宽取
    /// BearyDesktop.splitListWidth 常量而非抽屉自身定宽，左栏
    /// 宽变更（如在队 320→380）变基后自动跟随；单栏／iPhone
    /// 仍用抽屉自身宽，行为不变。
    var drawerSlideOffsetX: CGFloat {
        let width = splitActive
            ? BearyDesktop.splitListWidth
            : (timelineDrawerVC?.drawerWidth ?? 0)
        return width * drawerSlideProgress
    }

    /// 两栏分界线显隐（2026-12-20 分栏收口）：分栏且右栏有
    /// 内嵌内容（详情／编辑器）且抽屉关着才显——右栏空着不
    /// 画线、抽屉打开不留线。抽屉滑动中 alpha 随进度淡出
    /// （关着为 1、全开为 0），位移在 applyChromeContentTransforms
    /// 里与内容同 transform 同步带走，不定死在左栏右缘。
    /// 调用点：分栏开关（applySplitChromeLayout）、抽屉进度与
    /// 每次布局（applyChromeContentTransforms，右栏嵌／摘后
    /// 布局拍即刷新，不依赖内嵌侧另行通知）。
    func refreshSplitDivider() {
        // 右栏空态从简（2026-12-21 第16项）：分栏、时间线页、
        // 右栏无详情/编辑器时一行字；搜索/回顾占右栏时不显。
        let rightPageShowing = currentPage == .search || currentPage == .me
        splitEmptyLabel?.isHidden = !(splitActive
            && currentPage == .timeline
            && splitDetailVC == nil && splitComposerVC == nil)
        guard let divider = splitDividerView else { return }
        let hasSplitContent = (splitDetailVC != nil
                && splitDetailVC?.view.isHidden == false)
            || (splitComposerVC != nil
                && splitComposerVC?.view.isHidden == false)
            || rightPageShowing
        divider.isHidden = !(splitActive && hasSplitContent) || drawerSlideProgress >= 1
        divider.alpha = 1 - drawerSlideProgress
    }

    /// 抽屉是否还占着画面、开 modal 时须处置：已打开（isOpen），或
    /// 交互打开中途（isOpen 尚未置真但进度已离 0）。关闭动画在跑时
    /// isOpen 已假、模型进度已写 0，不算——present 时不重复 close
    /// 打断正在跑的关闭弹簧。设置页凭它走冻结编排（盖满后盖下关），
    /// 其余 modal 在 present 覆写里动画关。
    var timelineDrawerNeedsClose: Bool {
        guard let drawer = timelineDrawerVC else { return false }
        return drawer.isOpen || drawerSlideProgress > 0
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
        if let bottom = bottomTabBar {
            applyDrawerContentCorner(bottom, corners: [.layerMinXMaxYCorner])
        }
        // 悬浮＋与积雪层此前只跟位移不挂统一轮廓遮罩：抽屉开合中途
        // 雪堆横跨首页左缘伸进负一屏（Li 2026-12-19 真机左下圆角
        // 没裁干净）。同挂统一遮罩，随首页一起裁、不越界。
        if let fab = composeFabButton {
            applyDrawerContentCorner(fab, corners: [.layerMinXMaxYCorner])
        }
        for cap in christmasSnowCaps {
            applyDrawerContentCorner(cap, corners: [.layerMinXMaxYCorner])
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
        bottomTabBar?.transform = bottomTransform
        composeFabButton?.transform = bottomTransform
        // 圣诞积雪锚在底栏/＋的布局锚点上，锚点不随 transform 走：
        // 抽屉进度位移须同给积雪层，否则底栏移走积雪留原位
        // （148 真机）。显隐 alpha 仍由 setBarsVisible 管。
        for cap in christmasSnowCaps {
            cap.transform = bottomTransform
        }
        // 罩层随内容右移（左缘贴内容左缘，不盖抽屉）、alpha 绑进度：
        // 深色白提亮 0.05、浅色黑压暗 0.10（Li 2026-12-14 定 v6）；
        // 跟手与动画都走 onProgressChanged，与位移同拍；关闭回 0 恢复。
        drawerHomeLightenView?.transform = CGAffineTransform(translationX: dx, y: 0)
        let veilAlpha = traitCollection.userInterfaceStyle == .dark
            ? BearyChromeDrawerMetrics.homeDimAlphaDark
            : BearyChromeDrawerMetrics.homeDimAlphaLight
        drawerHomeLightenView?.alpha = drawerSlideProgress * veilAlpha
        // 顶部容器栈（同步条槽位／开发者／离线横幅）是全宽首页层，
        // 旧版横幅不跟移、不裁角：抽屉开着时仍贴屏左盖住负一屏
        // 顶部。栈同口径跟移（X 抽屉位移＋Y 统一收起进度，见
        // applyTopBannerStackTransform），横幅挂统一轮廓遮罩。
        applyTopBannerStackTransform()
        for banner in [devBannerView, offlineBannerView] {
            guard let banner else { continue }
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
        // 两栏分界线随内容同位移（抽屉推开时线跟着内容走，
        // 不留在左栏右缘切抽屉）；显隐／alpha 同拍刷新。
        splitDividerView?.transform = CGAffineTransform(translationX: dx, y: 0)
        splitEmptyLabel?.transform = CGAffineTransform(translationX: dx, y: 0)
        refreshSplitDivider()
        updateDrawerHomeShadow(offsetX: dx)
    }

    /// 首页左缘淡阴影刷新：阴影视图全屏、随内容同位移，子层 shadowPath
    /// 与统一遮罩同轮廓同圆心（宿主矩形左上／左下 edgeRadius）、零偏移
    /// 模糊衰减。层序在 bringChromeToFront 里恒贴负一屏之上、首页之下，
    /// 阴影落在负一屏上，右半被首页盖住。路径只随宿主尺寸／半径变，
    /// 跟手每帧值不变时不重建（同遮罩缓存口径，防逐帧离屏重合成）。
    private func updateDrawerHomeShadow(offsetX: CGFloat) {
        guard let shadowView = drawerHomeShadowView else { return }
        let host = view.bounds
        guard host.width > 0, host.height > 0 else { return }
        shadowView.transform = CGAffineTransform(translationX: offsetX, y: 0)
        shadowView.alpha = drawerSlideProgress
        let layer = shadowView.layer.sublayers?
            .first { $0.name == BearyChromeDrawerMetrics.homeShadowLayerName }
            ?? {
                let created = CALayer()
                created.name = BearyChromeDrawerMetrics.homeShadowLayerName
                created.shadowColor = UIColor.black.cgColor
                created.shadowOffset = .zero
                created.shadowRadius = BearyChromeDrawerMetrics.homeShadowRadius
                shadowView.layer.addSublayer(created)
                return created
            }()
        let isDark = traitCollection.userInterfaceStyle == .dark
        layer.shadowColor = isDark ? UIColor.black.cgColor : BearyShadow.warmGrayColor
        layer.shadowOpacity = isDark
            ? BearyChromeDrawerMetrics.homeShadowOpacityDark
            : BearyChromeDrawerMetrics.homeShadowOpacityLight
        let radius = BearyChromeDrawerMetrics.edgeRadius
        let cacheKey = "\(host.width)x\(host.height)r\(radius)"
        if layer.frame == host,
           layer.value(forKey: "bearyDrawerShadowKey") as? String == cacheKey {
            return
        }
        layer.setValue(cacheKey, forKey: "bearyDrawerShadowKey")
        layer.frame = host
        layer.shadowPath = UIBezierPath(roundedRect: host,
                                        byRoundingCorners: [.topLeft, .bottomLeft],
                                        cornerRadii: CGSize(width: radius, height: radius)).cgPath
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
        // 渐进模糊垫不走遮罩套遮罩：毛玻璃 backdrop 不认子遮罩，
        // 左下弯角外仍填满黑色方角（Li 2026-12-19 真机）。弯角切口
        // 直接烘进垫自身渐变遮罩的 alpha（单层遮罩已实证能裁整棵
        // 子树），与页同弧同圆心。
        if let pad = view as? BearyProgressiveBlurView {
            pad.setDrawerCornerCut(radius: radius, hostSize: host.size, originInHost: origin)
            return
        }
        // 已有自有遮罩的层不覆盖：把轮廓遮罩挂到其 mask 的 mask 上，
        // 两层遮罩取交集。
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
        // 首页左缘淡阴影：全屏透明层夹在负一屏与首页之间（层序恒定见
        // bringChromeToFront），阴影落在负一屏上贴首页左缘、圆角跟上、
        // 极淡渐隐（参数见度量注释）；不挡触摸，alpha 绑进度关着为 0。
        let shadow = UIView()
        shadow.translatesAutoresizingMaskIntoConstraints = false
        shadow.isUserInteractionEnabled = false
        shadow.backgroundColor = .clear
        shadow.alpha = 0
        view.insertSubview(shadow, aboveSubview: drawer.view)
        NSLayoutConstraint.activate([
            shadow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            shadow.topAnchor.constraint(equalTo: view.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerHomeShadowView = shadow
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
            t.userInterfaceStyle == .dark ? .black : UIColor(red: 32 / 255, green: 25 / 255, blue: 9 / 255, alpha: 1)
        }
        view.addSubview(lighten)
        NSLayoutConstraint.activate([
            lighten.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            lighten.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            lighten.topAnchor.constraint(equalTo: view.topAnchor),
            lighten.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        drawerHomeLightenView = lighten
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
            // 选标签待落筛选兜底：关闭完成回调被抓取打断没跑时，
            // 下一次开/关落定在此消费（抽屉静止时内容更新一层）。
            self.applyPendingDrawerTagFilter()
        }
        drawer.onProgressChanged = { [weak self] progress in
            self?.drawerSlideProgress = progress
            self?.drawerCloseTap?.isEnabled = progress > 0
            self?.applyChromeContentTransforms()
        }
        drawer.onOpenTrash = { [weak self] in self?.presentTrash() }
        drawer.onOpenBook = { [weak self] filter, flight in self?.presentDiaryBook(filter: filter, flight: flight) }
        drawer.onSwitchBook = { [weak self, weak drawer] scope in
            guard let self = self else { return }
            self.ensureTimelineVC().setBookScope(scope)
            drawer?.selectedTagFilter = nil
        }
        drawer.onSelectTagFilter = { [weak self, weak drawer] tag in
            guard let self, let drawer, drawer.isOpen, self.currentPage == .timeline else { return }
            // Keep the drawer in place. The admitted tag changes the diary
            // scope behind its existing interaction veil; there is no concurrent
            // drawer-closing animation or touch penetration.
            self.pendingDrawerTagFilter = nil
            self.ensureTimelineVC().setTagFilter(tag)
        }
        drawer.onOpenFavorites = { [weak self] in self?.presentFavorites() }
        drawer.onOpenArchived = { [weak self] in self?.presentArchived() }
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

    /// 内容左滑收抽屉时，时间线表的竖滑手势须等收抽屉手势先败——否则表
    /// 先认出手势，内容上的左滑永远抢不过表。只在抽屉打开入口（左缘手势
    /// ／菜单钮）调一次即可；表重建后下一次打开入口再接一次。
    func wireDrawerClosePanPriority() {
        guard let closePan = drawerClosePan,
              let tablePan = timelineVC?.tableView.panGestureRecognizer else { return }
        tablePan.require(toFail: closePan)
    }

    /// 消费抽屉选标签待落筛选（只生效一次，见 pendingDrawerTagFilter）。
    func applyPendingDrawerTagFilter() {
        // 外层判有无待落，内层 nil 即「全部」，两层分开判。
        guard let outer = pendingDrawerTagFilter else { return }
        pendingDrawerTagFilter = nil
        let tag: String? = outer
        ensureTimelineVC().setTagFilter(tag)
    }

    /// 顶栏菜单钮：开／关抽屉（只在时间线页显示，见 updateTabSelection）。
    @objc func didTapDrawerMenu() {
        guard let drawer = timelineDrawerVC else { return }
        if drawer.isOpen {
            drawer.close(animated: true)
        } else {
            wireDrawerClosePanPriority()
            drawer.selectedTagFilter = timelineVC?.selectedTagFilter
            drawer.currentBookScope = timelineVC?.selectedBookScope ?? .uncategorized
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
            drawer.currentBookScope = timelineVC?.selectedBookScope ?? .uncategorized
            drawer.beginInteractiveOpen()
        case .changed:
            drawer.updateInteractiveOpen(translationX: pan.translation(in: view).x)
        case .ended:
            drawer.finishInteractiveOpen(velocity: pan.velocity(in: view).x)
        case .cancelled, .failed:
            drawer.cancelInteractiveOpen()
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
        case .ended:
            drawer.updateInteractiveClose(translationX: pan.translation(in: view).x)
            drawer.finishInteractiveClose(velocity: pan.velocity(in: view).x)
        case .cancelled, .failed:
            drawer.cancelInteractiveClose()
        default:
            break
        }
    }

    /// 点时间线收抽屉（点按不落到底层控件，见 closeTap 的放行条件）。
    @objc func didTapDrawerContent() {
        timelineDrawerVC?.close(animated: true)
    }
}
