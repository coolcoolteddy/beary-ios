import UIKit

// audit batch3 H: chrome geometry single source (unchanged values)
enum BearyChromeMetrics {
    static let bottomBarWidth: CGFloat = 252
    // Beary-Tabs: 48pt header below the actual status-bar safe area on phone.
    static func topHeaderHeight(for idiom: UIUserInterfaceIdiom) -> CGFloat { idiom == .phone ? 48 : 60 }
    /// 雪帽内缩：雪堆贴栏框（外框）顶（Li 2026-12-19 定雪在
    /// 外面那个框上），但雪宽须收进可见胶囊顶弧内——内缩 4
    /// 时雪宽 244、两端超出胶囊（约 200 宽）弧度悬空（Li
    /// 2026-12-19 指两边悬空）。内缩 36 后雪宽 180，两端在
    /// 胶囊中心 ±90，落在顶弧上段（弧半径约 29、该处弧面
    /// 下降约 7），垂边顺弧收尾贴合，不悬空不垂出。
    static let bottomBarSnowInset: CGFloat = 36
    /// 系统胶囊在栏框内的上下内缩约 11（2026-12-19 模拟器像素
    /// 量）：栏框比胶囊高 2×11，定位一律按胶囊算、框只作容器。
    static let bottomBarCapsuleInset: CGFloat = 11
    /// 栏框高 80：框高 58 时胶囊实测约 36 高（模拟器截图像素量
    /// 776.7→813，2026-12-19），比分段器时代 58 矮 22、读作太扁
    /// （Li 2026-12-19）；框高撑到 80，胶囊约 58 与现行同高。
    /// 栏框底锚按胶囊内缩下移（Li 2026-12-19 位置有点高），
    /// 胶囊底／顶与分段器时代一致（底距安全区 tightGap）；
    /// ＋钮锚胶囊顶相对位置恢复现行；雪帽改锚框顶（见上）。
    static let bottomBarHeight: CGFloat = 80
    /// 可见胶囊高：栏框高减上下内缩（80 - 2×11 = 58）。
    static var bottomBarCapsuleHeight: CGFloat {
        bottomBarHeight - bottomBarCapsuleInset * 2
    }
    /// 底部浮层（toast／发布 pill／删除撤销条）同族基线：胶囊顶
    /// 之上 12pt，即安全区底上 tightGap(6) + 胶囊高(58) + 12 = 76。
    /// 三处共用本值，底栏藏起时也不回落压胶囊的 -32（批3 1B）。
    static var bottomOverlayBottomConstant: CGFloat {
        -(BearySpace.tightGap + bottomBarCapsuleHeight + BearySpace.md)
    }
    static let fabSize: CGFloat = 56
    static let bannerHeight: CGFloat = 36
    /// 同步条最小高（Li 2026-12-21 改回不浮层：显时占位推开列表）；
    /// 实际高随字号长（见 BearySyncSeamView.intrinsicContentSize），
    /// 大字号下不低于此值，字与手绘线不被固定高挤压。
    static let syncSeamMinHeight: CGFloat = 36
    static let topIconButtonSize: CGFloat = 40
}

/// UI snapshot identity; does not resolve a transport, start sync or change permissions.
struct BearySyncSeamContext: Equatable {
    let accountId: Int?
    let authEpoch: Int
    let route: BearySyncTransportKind
    let routeEpoch: Int
    let iCloudEnabled: Bool
    let lanEnabled: Bool
    let networkBlocked: Bool
    let state: BearySyncState

    var enabled: Bool { iCloudEnabled || lanEnabled }

    func sameIdentity(as other: Self) -> Bool {
        accountId == other.accountId && authEpoch == other.authEpoch
            && route == other.route && routeEpoch == other.routeEpoch
            && iCloudEnabled == other.iCloudEnabled && lanEnabled == other.lanEnabled
    }
}

/// 同步条时长单一来源（Li 2026-12-21 连贯优化）：此前十几处
/// 字面量散在状态机与缝线视图里，调手感要满文件找；收成一表，
/// 数值除已同步停留（0.9→0.6）外与现行一致。
enum BearySyncSeamTiming {
    /// 显隐淡入淡出。
    static let fade: TimeInterval = 0.25
    /// 换字：字淡下／淡回。
    static let textMorphOut: TimeInterval = 0.08
    static let textMorphIn: TimeInterval = 0.14
    static let inkFold: TimeInterval = 0.22
    /// 同步中填色跟真实进度推进的动画（记录确认一档走一档）。
    static let inkProgress: TimeInterval = 0.35
    /// 失败首次出现轻抖。
    static let shake: TimeInterval = 0.4
    /// 待同步篇数字轻弹半程。
    static let labelBounceHalf: TimeInterval = 0.075
    /// 慢同步延迟浮现／冷却期内延长值。
    static let slowSyncDelay: TimeInterval = 2.5
    static let slowSyncDelayCooling: TimeInterval = 5
    /// 可见缝线淡出后的冷却窗。
    static let cooldown: TimeInterval = 3
    /// 「同步中」最短展示。
    static let minSyncingShow: TimeInterval = 0.8
    /// 「已同步」停留（Li 2026-12-21：0.9 太长，改 0.6）。
    static let syncedLinger: TimeInterval = 0.6
    /// 待同步／失败全显一阵后收小字。
    static let collapseDelay: TimeInterval = 6
    /// 下拉滞回解除线（满格=1）：拉满武装后回落至此线以下才解除，
    /// 约 25pt 滞回带，文案/虚线/松手触发三处同读武装态。
    static let pullDisarmProgress: CGFloat = 0.82
}

// O-2 拆分：顶栏／横幅／登录态／点按（自 SceneDelegate.swift 纯搬移，零行为变化）

extension BearyChromeViewController {
    // 栏内颜色一律走 BearyColors（§0 单一来源，顶栏不再自带旧的 blue/line 近似值）。
    var ink: UIColor { BearyColors.ink }
    var gray: UIColor { BearyColors.gray }

    /// 顶栏图标 imageView 显式 24×24（资产 1x 图 25×25，无约束会显示 25pt；网页 .icon 为 24）。
    func constrainButtonIcon(_ button: UIButton) {
        guard let imageView = button.imageView else { return }
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            imageView.widthAnchor.constraint(equalToConstant: 24),
            imageView.heightAnchor.constraint(equalToConstant: 24),
        ])
    }

    /// I17 改（视觉清单第 10 项）：顶栏图标资产缺失回退——资产图优先，缺失时
    /// 用同语义官方资源（小写 icon_*），不再用 SF Symbol 顶替；两源皆空时返回 nil，
    /// 不生成、不绘制任何替代图标（按钮热区与无障碍文案仍在，图标位留空，见 PR 残留风险）。
    /// 映射：icon_search→icon_search、emote_wish→emote_wish（官方手绘包，无小写 icon_* 同名资产）、
    /// IconHome→icon_home、IconUser→icon_user、IconPlus→icon_plus；
    /// IconTimeline 无小写同名资产，同语义取 icon_calendar（与旧 SF calendar 同义）。
    /// 开发环境下两源皆空记一行缺图告警（正式包无日志、无用户可见变化）。
    func topIconImage(named: String, officialFallback: String) -> UIImage? {
        if let img = UIImage(named: named)?.withRenderingMode(.alwaysTemplate) { return img }
        if let img = UIImage(named: officialFallback)?.withRenderingMode(.alwaysTemplate) { return img }
        #if DEBUG
        BearyLog.debug(tag: "BearyIconMissing", "top icon asset missing: %@ (official fallback %@ also missing)", named, officialFallback)
        #endif
        return nil
    }

    /// 底栏图标：与旧钮同源（资产优先、官方资源回退），统一缩到 24pt（旧钮图标尺寸），
    /// template 模式不变；两源皆空时返回空白图以保两 item 不断——空白只是空位，
    /// 不是绘制的替代图标（缺图时该 item 图标位留空，见 PR 残留风险）。
    func segmentIcon(named: String, officialFallback: String) -> UIImage {
        let src = topIconImage(named: named, officialFallback: officialFallback) ?? UIImage()
        let size = CGSize(width: 24, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = traitCollection.displayScale
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            src.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.withRenderingMode(.alwaysTemplate)
    }

    /// F24：顶栏头像回退——网页口径（beary.html:163 .avatar-btn；1909-1912）：
    /// 无头像图时显示首字母，不用用户图标。取 display_name，空则取 email，
    /// 皆空则取 '—'，首字符大写；字号 14、字重 semibold、颜色 ink，与网页一致。
    /// 画成 32×32 图（alwaysOriginal）走原有 setImage 路径：按钮 imageView 已钉
    /// 32×32 + scaleAspectFill，改 title 方案会被空 imageView 挤占，画图最稳。

    func makeTopIconButton(imageName: String, officialFallback: String, tint: UIColor, action: Selector) -> UIButton {
        // 顶栏三个钮去玻璃（Li 2026-10-27 令）：回 51a572d 原版 BearyHit44Button；登录 pill 不动。
        let b = BearyHit44Button(type: .custom)
        b.setImage(topIconImage(named: imageName, officialFallback: officialFallback), for: .normal)
        b.tintColor = tint
        b.layer.cornerRadius = BearyCorners.single
        b.addTarget(self, action: action, for: .touchUpInside)
        b.bearyAddPressFeedback()
        b.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            b.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.topIconButtonSize),
            b.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.topIconButtonSize),
        ])
        constrainButtonIcon(b)
        return b
    }

    @objc func refreshTopLogoChristmas() {
        // 圣诞活动入口随跨天／回前台刷新显隐（活动开始与撤下
        // 都不用重进 App）。
        if let christmasActivityButton {
            setTopButtonVisible(christmasActivityButton,
                                visible: BearyChristmasActivityStore.shouldShowEntry)
        }
    }

    func buildChrome() {
        // ---- 顶栏：整宽实色，logo 行 60pt 贴安全区下方（首页切换行已随广场页删除，
        // 顶栏总高 = 安全区顶 + 60）。
        // 首页顶栏同色（Li 2026-12-13 定）：底色与时间线页面同一 bg 实色
        // （浅色纯白／深色 #0B0B0D），不再走玻璃材质（bg 52% tint 的玻璃
        // 显灰、与页面颜色不一样）；下方阴影已按定版去掉。
        // 容器仍用 effectView 只为不改 topGlass 类型与显隐／位移路径，
        // effect 置 nil 后无 backdrop 合成，颜色只由 contentView 实色决定。
        let top = BearyGlass.effectView(tint: BearyGlass.neutralTint)
        top.effect = nil
        top.contentView.backgroundColor = BearyColors.bg
        top.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(top)
        topGlass = top
        top.alpha = 0
        top.isUserInteractionEnabled = false
        // 22(b) Plan A：顶栏高恒为安全区顶 + 60（viewDidLayoutSubviews 按真实安全区纠正），
        // 显隐不再塌高（收起只上移 + 淡出，见 setHeaderVisible）。
        // 顶边推出屏外 topGlassTopOvershoot：推出的量由高度同步补回，
        // 底边仍为安全区顶 + 60、内容栈锚底边不动。
        // 顶栏下阴影去掉（2026-12-15 Li 定，覆盖 2026-12-13 保留口径）：
        // 本顶栏只在时间线页显示（见 setChromeHidden 的 headerTarget），
        // 去阴影只影响时间线、不误伤其他页。clipsToBounds 保持关，
        // 内容栈按压反馈为缩小、无裁剪需求。
        top.clipsToBounds = false
        let headerHeight = BearyChromeMetrics.topHeaderHeight(for: traitCollection.userInterfaceIdiom)
        let topHeight = top.heightAnchor.constraint(equalToConstant: headerHeight)
        topHeightConstraint = topHeight
        let topTop = top.topAnchor.constraint(equalTo: view.topAnchor, constant: -topGlassTopOvershoot)
        topTopConstraint = topTop
        NSLayoutConstraint.activate([
            topTop,
            top.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topHeight,
        ])
        // 顶栏实色层右缘两态（2026-12-20 分栏收口）：常规整宽；
        // 分栏收进左栏贴左栏右缘，不再盖右栏顶部吞详情／编辑器
        // 顶行触摸。登记进分栏开关表统一驱动（见 SceneDelegate）。
        registerSplitChromeConstraints(
            regular: top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split: top.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth))
        // Today-Six-Wordmark: center relative to the active column, not the free space.
        let logo = BearyHit44Button(type: .custom)
        logo.setImage(UIImage(named: "DiaryWordmark")?.withRenderingMode(.alwaysTemplate), for: .normal)
        logo.tintColor = BearyColors.ink
        logo.imageView?.contentMode = .scaleAspectFit
        logo.addTarget(self, action: #selector(didTapLogo), for: .touchUpInside)
        logo.bearyAddPressFeedback()
        logo.accessibilityLabel = NSLocalizedString("topbar.home_accessibility", comment: "")
        logo.translatesAutoresizingMaskIntoConstraints = false
        topLogoButton = logo
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTopLogoChristmas), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTopLogoChristmas), name: UIApplication.significantTimeChangeNotification, object: nil)
        // 时间线抽屉入口（2026-12-07 Li 定做空壳子）：顶栏 logo 左侧菜单钮，与左边缘
        // 右滑双入口。图标走新画的纯三横线 icon_menu（2026-12-08 Li 定，2pt）。
        // 三条杠与搜索 tint 走 gray（gray，浅 #666／深自适应，2026-12-08 Li 定）；
        // 许愿墙星星仍走深橙，不动。只在时间线页显示（见 updateTabSelection）。
        let drawerMenu = makeTopIconButton(imageName: "icon_menu", officialFallback: "icon_menu", tint: gray, action: #selector(didTapDrawerMenu))
        drawerMenu.accessibilityLabel = NSLocalizedString("timeline.drawer.menu", comment: "")
        drawerMenuButton = drawerMenu
        drawerMenu.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("search.placeholder.diary_or_user", comment: "")) { [weak self] _ in
                self?.didTapSearch()
                return true
            }
        ]
        drawerMenu.menu = UIMenu(children: [
            UIAction(title: NSLocalizedString("search.placeholder.diary_or_user", comment: "")) { [weak self] _ in
                self?.didTapSearch()
            }
        ])
        let search = makeTopIconButton(imageName: "icon_search", officialFallback: "icon_search", tint: gray, action: #selector(didTapSearch))
        search.accessibilityLabel = NSLocalizedString("search.placeholder.diary_or_user", comment: "")
        searchButton = search
        search.isHidden = true
        // 圣诞活动入口（2026-12-22 Li 定）：原邀请好友礼盒位，
        // 官方 icon_gift，活动期（12月22–28日）才显，活动后
        // 已集齐未领保留至 1月4日，其余撤下。游客可点可参加，
        // 进页前不发任何请求（纯游客零外联不变）。
        let christmas = makeTopIconButton(imageName: "icon_gift", officialFallback: "icon_gift", tint: BearyColors.deepOrangeText, action: #selector(didTapChristmasActivity))
        christmas.accessibilityLabel = NSLocalizedString("christmas.entry", comment: "")
        christmas.isHidden = !BearyChristmasActivityStore.shouldShowEntry
        christmasActivityButton = christmas
        // 2026-11-03（Li 定）：首页顶栏铃铛已去除，消息入口只剩底栏消息段；
        // 顶栏右钮剩登录／搜索两钮，trailing 锚不变、两钮自动右移贴右边缘。
        let spacer = UIView()
        let actionsStack = UIStackView(arrangedSubviews: [christmas, search])
        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = BearySpace.sm
        let topStack = UIStackView(arrangedSubviews: [drawerMenu, spacer, actionsStack])
        topStack.setCustomSpacing(BearySpace.sm, after: drawerMenu)
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 0
        topStack.translatesAutoresizingMaskIntoConstraints = false
        top.contentView.addSubview(topStack)
        top.contentView.addSubview(logo)
        NSLayoutConstraint.activate([
            logo.centerXAnchor.constraint(equalTo: topStack.centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: topStack.centerYAnchor),
            logo.widthAnchor.constraint(equalToConstant: 62),
            logo.heightAnchor.constraint(equalToConstant: 29)
        ])
        // logo 行锚安全区顶（不再锚玻璃底边）：玻璃加高后 logo 行仍贴安全区顶，
        // 切换行落在其下方；旧底边锚在 60 高玻璃下与此等价。
        // V7：横向锚 view 水平 safeArea（非玻璃 contentView 边），横屏刘海/圆角侧
        // safeArea 不为 0 时内容仍留 16pt 内边距；纵向锚不动。
        // 顶栏栈右缘两态（2026-12-18 两栏）：常规贴安全区右缘；
        // 分栏收进左栏，贴左栏右缘（左栏宽 splitListWidth）留同边距。
        // 两条只活一条，开关随 updateDesktopLayout。
        registerSplitChromeConstraints(
            regular: topStack.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            split: topStack.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth - BearySpace.lg))
        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            topStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topStack.heightAnchor.constraint(equalToConstant: headerHeight),
        ])
        // ---- 底栏：官方 UITabBar 原型（Li 2026-12-19 同意原型）----
        // 独立 UITabBar（不用 UITabBarController）替换分段器：两 item
        // 等宽、纯图标 24pt 无标题；栏框 252×80，系统胶囊约
        // 200×58、底距安全区 tightGap，与分段器时代同位置（框底
        // 锚按胶囊内缩下移，见 BearyChromeMetrics）。外观全走系统默认底（iOS 26
        // 液态玻璃／低版本系统毛玻璃），选中水珠与阴影只用系统
        // 自带的那一层，不自绘、不设选中底色（Li 2026-12-16 定
        // 「底栏要苹果官方的」同口径）。图标双状态 template 与
        // appearance 双色见 BearyBottomTabBar；点按／重拍／选中
        // 同步见 BearyChromeBottomBar。读屏每 item 一名（时间线／
        // 回顾，选中态系统自带），不再需要自绘代理元素。
        let tabBar = buildBottomTabBar()
        // 渐变模糊垫（Li 2026-12-16 定全宽：整个屏幕底部都是，
        // + 号橙钮区域也在渐变内；2026-12-20 分栏收口：分栏时
        // 右缘贴左栏右缘，不再整条盖右栏底部，单栏仍全宽）：
        // 先于底栏入层级（垫在胶囊后方、页内容上方）；高
        // padHeight 贴屏幕底边、底边最强向上渐弱；初始 alpha 0
        // 随 setBarsVisible 翻转，不拦截触摸。
        let blurPad = BearyProgressiveBlur.pad(fade: .up)
        blurPad.alpha = 0
        blurPad.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blurPad)
        bottomBlurPad = blurPad
        NSLayoutConstraint.activate([
            blurPad.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            blurPad.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            blurPad.heightAnchor.constraint(equalToConstant: BearyProgressiveBlur.padHeight),
        ])
        registerSplitChromeConstraints(
            regular: blurPad.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split: blurPad.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth))
        tabBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(tabBar)
        bottomTabBar = tabBar
        let phoneDockUsesDraftGeometry: Bool = {
            if #available(iOS 26.0, *) { return traitCollection.userInterfaceIdiom == .phone }
            return false
        }()
        let regularDockWidth = phoneDockUsesDraftGeometry ? BearyChromeMetrics.bottomBarWidth - 8 : BearyChromeMetrics.bottomBarWidth
        let regularDockHeight = phoneDockUsesDraftGeometry ? BearyChromeMetrics.bottomBarHeight - 4 : BearyChromeMetrics.bottomBarHeight
        let regularDockBottom = -BearySpace.tightGap + BearyChromeMetrics.bottomBarCapsuleInset + (phoneDockUsesDraftGeometry ? 10 : 0)
        let dockWidth = tabBar.widthAnchor.constraint(equalToConstant: regularDockWidth)
        let dockHeight = tabBar.heightAnchor.constraint(equalToConstant: regularDockHeight)
        let dockBottom = tabBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: regularDockBottom)
        // 初始 alpha 0（栏藏起），读屏元素同步隐藏，随 setBarsVisible 翻转。
        tabBar.alpha = 0
        tabBar.isUserInteractionEnabled = false
        tabBar.accessibilityElementsHidden = true
        // 底栏居中两态（2026-12-18 两栏）：常规屏心；分栏左栏心
        // （左栏宽 splitListWidth 的一半）。两条只活一条。
        registerSplitChromeConstraints(
            regular: tabBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            split: tabBar.centerXAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth / 2))
        NSLayoutConstraint.activate([
            // 框底锚下移一个胶囊内缩：胶囊底距安全区 tightGap，
            // 与分段器时代一致（框底本身低于安全区底 5pt）。
            dockBottom, dockWidth, dockHeight,
        ])
        // 悬浮写日记钮（2026-12-09 Li 定：＋ 不占段，改回右下角圆形橙色悬浮钮，
        // 跟 X 的发帖钮一样；2026-12-14 Li 真机纠正：外层圆须是苹果官方
        // 液态玻璃）：56 圆走 BearyGlassButton 官方玻璃（iOS 26+
        // UIGlassEffect 橙 tint＋interactive 按压形变、capsule 定形，低版本
        // 降级系统毛玻璃，减透明度回退实色橙），与编辑器保存胶囊同配方；
        // 此前是实色橙底＋L1 三层影（深色另带 0.5pt 白边），读作套了一层
        // 玻璃壳——玻璃钮不叠多层影，L1 与白边一并去掉，分离感靠玻璃
        // 自身边缘。onBrand ＋ 不变（橙底前景走 onBrand，白字在橙底上
        // 对比不够）；位置在胶囊右上、距胶囊顶 lg，右缘锚点贴内容列（Li
        // 2026-12-17 定）：窄屏贴安全区右缘留 16 与内容边距对齐（不变），
        // 桌面式内容列 600 居中时贴列右缘留 16，不贴屏幕边；两条约束
        // 只活一条、随 updateDesktopLayout 开关，初始态对齐 desktopActive，
        // 首帧布局即纠正到当前宽窄。初始 alpha 0＋不可点，
        // 随 setBarsVisible 翻转（与底栏同口径）。
        let fab = BearyGlassButton(type: .custom)
        fab.glassTint = BearyColors.orange
        fab.glassInteractive = true
        fab.setImage(BearyIconImages.image(named: "icon_plus", pointSize: 28), for: .normal)
        fab.tintColor = BearyColors.onBrand
        fab.accessibilityLabel = NSLocalizedString("memory.compose", comment: "")
        fab.addTarget(self, action: #selector(didTapCompose), for: .touchUpInside)
        fab.bearyAddPressFeedback()
        fab.layer.cornerRadius = BearyChromeMetrics.fabSize / 2
        fab.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(fab)
        composeFabButton = fab
        fab.alpha = 0
        fab.isUserInteractionEnabled = false
        fab.isAccessibilityElement = false
        fab.accessibilityElementsHidden = true
        let fabEdgeTrailing = fab.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg)
        // 列右缘 = 屏心 + 内容列半宽，留既有边距 BearySpace.lg 后即
        // 卡片右缘，与窄屏贴边留 16 同一视觉对齐。
        let fabColumnTrailing = fab.trailingAnchor.constraint(
            equalTo: view.centerXAnchor, constant: BearyDesktop.columnWidth / 2 - BearySpace.lg)
        // 分栏态右缘贴左栏右缘留同边距（2026-12-18 两栏），
        // 优先于桌面列/贴边两态，开关随 updateDesktopLayout。
        let fabSplitTrailing = fab.trailingAnchor.constraint(
            equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth - BearySpace.lg)
        composeFabEdgeTrailingConstraint = fabEdgeTrailing
        composeFabColumnTrailingConstraint = fabColumnTrailing
        composeFabSplitTrailingConstraint = fabSplitTrailing
        fabEdgeTrailing.isActive = !desktopActive && !splitActive
        fabColumnTrailing.isActive = desktopActive && !splitActive
        fabSplitTrailing.isActive = splitActive
        let side = fab.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.fabSize)
        let regularFabGap = BearyChromeMetrics.bottomBarCapsuleInset - BearySpace.lg - (phoneDockUsesDraftGeometry ? 16 : 0)
        let vertical = fab.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: regularFabGap)
        NSLayoutConstraint.activate([
            // 锚胶囊顶（框顶＋内缩）上方 lg，与分段器时代一致。
            vertical, side, fab.heightAnchor.constraint(equalTo: fab.widthAnchor),
        ])
        updatePhoneDock = { [weak self, weak fab] in
            guard let self, let fab else { return }
            let inline = self.offersTodayCompose && BearyPhoneDock.inline(width: self.view.bounds.width,
                safeWidth: self.view.safeAreaLayoutGuide.layoutFrame.width,
                phone: self.traitCollection.userInterfaceIdiom == .phone)
            let size = inline ? BearyPhoneDock.button : BearyChromeMetrics.fabSize
            let width = inline ? BearyPhoneDock.bar : regularDockWidth
            let height = inline ? BearyChromeMetrics.bottomBarHeight : regularDockHeight
            let bottom = inline ? -BearySpace.tightGap + BearyChromeMetrics.bottomBarCapsuleInset : regularDockBottom
            guard side.constant != size || dockWidth.constant != width || dockHeight.constant != height || dockBottom.constant != bottom else { return }
            side.constant = size
            dockWidth.constant = width
            dockHeight.constant = height
            dockBottom.constant = bottom
            fabEdgeTrailing.constant = inline ? -BearyPhoneDock.trailing : -BearySpace.lg
            vertical.constant = inline ? (BearyChromeMetrics.bottomBarHeight + size) / 2
                : regularFabGap
            fab.layer.cornerRadius = size / 2
        }
        updatePhoneDock?()
        // 圣诞积雪（2026-12-16 Li 定，2026-12-19 改实时计算）：
        // 雪堆贴底栏外框顶一层薄雪（Li 2026-12-19 定在外面那个
        // 框上）、悬浮＋顶雪贴圆顶弧；初始 alpha 0 随
        // setBarsVisible 翻转，不挡触摸，节日期间判定在积雪层
        // 内。topOffset -2：雪底锚到栏框顶下 2、雪峰露出胶囊
        // 顶边约 9。旧口径按胶囊内缩 11 算（框顶＋11＋2），
        // 真机胶囊顶基本贴栏框顶、内缩约 0，雪被整体压低约
        // 13、整条躺进胶囊里（2026-12-21 Li 真机：积雪偏下）。
        // 只改雪的 topOffset，不动 bottomBarCapsuleInset 常量：
        // 它还参与栏框底锚与胶囊高计算，改它会带偏整个底栏。
        // 雪峰约 12 不对称、两端顺弧收尖（Li 2026-12-20 预览
        // 批准；旧高 26/overlap 21 把雪压成细线、两端垂线）。
        let tabSnow = BearyChristmasSnowCapView.install(on: tabBar, in: view, height: 36, overlap: 18, horizontalInset: BearyChromeMetrics.bottomBarSnowInset, topOffset: -2, style: .capsule)
        // 雪宽 64、底边弧覆盖 ±68° 两端收到钮肩，帽峰约 10
        // 贴圆顶（Li 2026-12-20 预览批准）；弧形由钮径现算。
        // 按下形变由积雪层挂 fab 触摸事件自己演（玻璃胀幅真机对）。
        let fabSnow = BearyChristmasSnowCapView.install(on: fab, in: view, height: 30, overlap: 14, style: .fab, fixedWidth: 64, targetDiameter: BearyChromeMetrics.fabSize)
        tabSnow.alpha = 0
        fabSnow.alpha = 0
        christmasSnowCaps = [tabSnow, fabSnow]
        // 顶部统一容器（同步条槽位／开发者横幅／离线横幅同栈排布，
        // 见 buildSyncSeam）：谁显谁占高、后者自动被推下去，不再各贴
        // 顶栏底靠手算偏移联动（旧版开发者横幅与同步条重叠、离线横幅
        // 按同步条恒显写死位置，同步条藏时留空）。建造序即栈序：
        // 同步条槽位在最上（贴顶栏底、与内容顶对齐），横幅依次在下。
        buildSyncSeam()
        buildDevBanner()
        buildOfflineBanner()
        // 两栏分界线（2026-12-18）：贴左栏右缘通高 1pt divider，
        // 不拦截触摸。显隐（2026-12-20 分栏收口）：分栏且右栏
        // 有内嵌内容且抽屉关着才显，见 refreshSplitDivider；
        // 首建右栏无内容，先藏。
        // 右栏空态（N26 整页空态统一形制）：BearyStateView 图标＋一行
        // 老文案，坐右区上三分之一，不拦截触摸，显隐见 refreshSplitDivider。
        let emptyState = BearyStateView()
        emptyState.configure(kind: .empty, title: NSLocalizedString("split.empty_hint", comment: ""), subtitle: nil, iconName: "icon_diary", actionTitle: nil)
        emptyState.isUserInteractionEnabled = false
        emptyState.isHidden = true
        emptyState.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyState)
        splitEmptyLabel = emptyState
        // 上三分之一锚右区：guide 顶贴 view 顶、高为 view 高三分之一，
        // 空态中心钉 guide 底（同 BearyStateView.upperThird 口径，
        // 横向只占左栏右缘以右的右区）。
        let emptyGuide = UILayoutGuide()
        view.addLayoutGuide(emptyGuide)
        NSLayoutConstraint.activate([
            emptyGuide.topAnchor.constraint(equalTo: view.topAnchor),
            emptyGuide.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth),
            emptyGuide.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyGuide.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 1.0 / 3.0),
            emptyState.centerXAnchor.constraint(equalTo: emptyGuide.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: emptyGuide.bottomAnchor),
            emptyState.leadingAnchor.constraint(greaterThanOrEqualTo: emptyGuide.leadingAnchor, constant: BearySpace.lg),
            emptyState.trailingAnchor.constraint(lessThanOrEqualTo: emptyGuide.trailingAnchor, constant: -BearySpace.lg),
        ])
        let divider = BearyDividerView.makeVertical()
        divider.isUserInteractionEnabled = false
        divider.isHidden = true
        view.addSubview(divider)
        splitDividerView = divider
        NSLayoutConstraint.activate([
            divider.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth),
            divider.topAnchor.constraint(equalTo: view.topAnchor),
            divider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 时间线抽屉（空壳子）：装 child VC 并挂左边缘手势，见 installTimelineDrawerIfNeeded。
        installTimelineDrawerIfNeeded()
    }

    // MARK: - 同步状态缝线（Li 2026-12-14 定 Gemini 手绘缝线版，
    // 2026-12-15 确认实施，替代顶栏云图标 #3526）

    /// 建缝线＋顶部统一容器：内容区最顶端（Li 2026-12-21 改回
    /// 不浮层）——顶边贴顶栏底边，显时时间线顶距多留缝线实际高
    /// 推开内容、藏时收回，长在内容里不覆盖（占位落位见时间线
    /// 侧）；左右各留 16pt 与内容列对齐，高随字号长（最小 36pt，
    /// 以线为中心），可读性靠缝线自带 bg 渐变衬底（见
    /// BearySyncSeamView）。缝线本体仍在裁剪容器里随内容滚动，
    /// 容器栈里只放等高槽位替它占位推挤横幅——槽位显隐与缝线
    /// 内容实际占位同拍（updateSyncSeamSlot），横幅位置全由栈排布，
    /// 不再手算联动偏移。
    /// 随日记滚动：位移由 updateSyncSeamScroll 按列表偏移驱动，
    /// 上滑跟着内容走、滑到顶栏下被顶栏盖住；下拉过顶时位置
    /// 锚定在内容区最顶端不跟手指走（Li 2026-12-18：同一个
    /// 组件原地变，不变位置）。不点按（Li 2026-12-21 去掉点按
    /// 立即同步）：触摸恒关，只下拉触发、只读屏播报。
    /// 首帧藏，状态广播／登录态确认后再按快照显隐，免冷启动闪现。
    func buildSyncSeam() {
        let seam = BearySyncSeamView()
        seam.isHidden = true
        seam.alpha = 0
        seam.isUserInteractionEnabled = false
        // Failure guidance remains noninteractive. The engine does not yet
        // publish the failed round's exact route/epoch/peer; a generic manual
        // retry could confirm a new LAN peer or change the sync route.
        // 高度只认 intrinsic（随字号长）：占位目标和裁剪容器的等高
        // 约束都从它派生，不许反过来把缝线拉长或压扁。
        seam.setContentHuggingPriority(.required, for: .vertical)
        seam.setContentCompressionResistancePriority(.required, for: .vertical)
        seam.accessibilityElementsHidden = true
        seam.translatesAutoresizingMaskIntoConstraints = false
        // 层级在顶栏之下＋裁剪容器（Li 2026-12-16 真机：顶栏透明，
        // 只靠层级缝线会上滑露到顶栏上方）：容器顶贴顶栏底边、
        // clipsToBounds，缝线随内容上滑在顶栏底边被裁，与日历区
        // 同层级；容器高留下拉行程，触摸只透传缝线本身。
        let clip = BearySyncSeamClipView()
        clip.clipsToBounds = true
        clip.backgroundColor = .clear
        clip.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(clip, belowSubview: topGlass)
        clip.addSubview(seam)
        syncSeamView = seam
        // 顶部统一容器栈：顶贴顶栏底边，槽位／开发者／离线依次
        // 排布（后两者在各自 build 里入栈）。层级在裁剪容器之上、
        // 顶栏之下：缝线衬底尾巴不盖横幅，横幅收起时随栈上移
        // 到安全区顶、顶栏淡出后仍可见可点（顶栏此时关触摸）。
        let stack = BearyTopBannerStackView()
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(stack, belowSubview: topGlass)
        topBannerStackView = stack
        // 同步条槽位：透明等高占位，intrinsic 高取列表当前占位
        // （随字号长），藏时栈自动塌高、横幅上移接上，不留空档。
        // 不用等高约束：藏着的 arranged 子视图被栈强制塌到 0，
        // 必满足等高约束会与之冲突报约束错误。
        let slot = BearySyncSeamSlotView()
        slot.isHidden = true
        slot.isUserInteractionEnabled = false
        slot.setContentHuggingPriority(UILayoutPriority(999), for: .vertical)
        slot.setContentCompressionResistancePriority(UILayoutPriority(999), for: .vertical)
        slot.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(slot)
        syncSeamSlotView = slot
        NSLayoutConstraint.activate([
            clip.topAnchor.constraint(equalTo: topGlass.bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            clip.heightAnchor.constraint(equalTo: seam.heightAnchor, constant: 160),
            seam.topAnchor.constraint(equalTo: clip.topAnchor),
            seam.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            seam.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyChromeMetrics.syncSeamMinHeight),
            stack.topAnchor.constraint(equalTo: topGlass.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        ])
        // 容器栈右缘两态（与顶栏同口径）：常规整宽；分栏收进
        // 左栏贴左栏右缘，横幅不横跨右栏。
        registerSplitChromeConstraints(
            regular: stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split: stack.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth))
        // 缝线右缘两态（2026-12-20 分栏收口）：常规贴安全区右缘
        // 留 lg；分栏收进左栏贴左栏右缘留同边距，不横跨右栏。
        // 裁剪容器透明且触摸只透传缝线本身，保持整宽，抽屉
        // 位移时缝线不被容器右缘裁掉。
        registerSplitChromeConstraints(
            regular: seam.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            split: seam.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth - BearySpace.lg))
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSyncSeamStatePublished(_:)),
            name: .bearySyncStateDidPublish, object: nil
        )
        refreshSyncSeam()
    }

    /// 同步条实际高（随字号长，最小 syncSeamMinHeight）：占位
    /// 顶距／槽位推挤／滑出判定全认此值，不再写死 36。首帧未
    /// 布局时以 intrinsic 兜底。
    var syncSeamCurrentHeight: CGFloat {
        guard let seam = syncSeamView else { return BearyChromeMetrics.syncSeamMinHeight }
        // 认 intrinsic 不认 bounds：字号档刚变、布局未落时 bounds
        // 还是旧高，intrinsic 已按新字算好。
        return max(BearyChromeMetrics.syncSeamMinHeight, seam.intrinsicContentSize.height)
    }

    /// 开发者横幅实际占高（关着为 0，开着为栈内实测高、最小
    /// bannerHeight）：各页顶距／吸顶顶边认此值，大字号横幅
    /// 长高后内容不被压住；首帧未布局时以最小高兜底，布局后
    /// viewDidLayoutSubviews 重发顶距自纠。
    var devBannerReservedHeight: CGFloat {
        guard BearyDeveloperMode.shared.isEnabled else { return 0 }
        return max(BearyChromeMetrics.bannerHeight, devBannerView?.bounds.height ?? 0)
    }

    /// 顶部容器统一落位：栈随抽屉 X 位移＋统一收起进度上移
    /// 60pt（顶栏行程）到安全区顶；横幅再叠一档同步条槽位高
    /// 的收回量——展开时横幅在槽位下方，收满时槽位空间让出、
    /// 横幅正好贴安全区顶（开发者）／其下（离线），与旧终态
    /// 一致。滚动逐帧与抽屉位移都走这里，不各写 transform。
    func applyTopBannerStackTransform() {
        let topProgress = chromeTopHideProgress
        topBannerStackView?.transform = CGAffineTransform(
            translationX: drawerSlideOffsetX, y: -BearyChromeMetrics.topHeaderHeight(for: traitCollection.userInterfaceIdiom) * topProgress)
        let slotTravel = syncSeamSlotHeight
        let bannerTransform = CGAffineTransform(
            translationX: 0, y: -slotTravel * topProgress)
        devBannerView?.transform = bannerTransform
        offlineBannerView?.transform = bannerTransform
    }

    // Pull supplies its own space. Otherwise banners and seam share exactly
    // the height already applied to the table, including interrupted fades.
    private var syncSeamSlotHeight: CGFloat {
        if !syncSeamPullActive, let timelineVC { return timelineVC.seamGeometry.height }
        return syncSeamWantsVisible ? syncSeamCurrentHeight : 0
    }

    func updateSyncSeamSlot() {
        guard let slot = syncSeamSlotView as? BearySyncSeamSlotView else { return }
        let height = syncSeamSlotHeight
        guard slot.height != height else { return }
        slot.height = height
        slot.invalidateIntrinsicContentSize()
        if slot.isHidden != (height == 0) { slot.isHidden = height == 0 }
        applyTopBannerStackTransform()
    }

    /// 缝线随内容滚动（Li 2026-12-16 定，12-18 改下拉锚定）：
    /// delta 为列表离开顶部的距离（contentOffset.y +
    /// contentInset.top，顶部为 0、下拉为负），上滑缝线同量上移
    /// 与日记同速，下拉过顶缝线锚定原位只原地形变（橙墨填充／
    /// 过拉线形），不变位置；滑出内容区
    /// 顶端（delta ≥ 缝线高）后关触摸与读屏，不留屏外热区，
    /// 滑回顶端自动恢复（只认展示目标态＋顶栏显隐）。
    func updateSyncSeamScroll(delta: CGFloat) {
        guard let seam = syncSeamView else { return }
        // Clip any part that has no space yet, even if the presenter has
        // already switched to pending/syncing. Pull keeps its own anchor.
        let height = syncSeamCurrentHeight
        let missing = syncSeamPullActive ? 0 : max(0, height - syncSeamSlotHeight)
        seam.contentScrollDelta = delta + missing
        let onContentTop = seam.contentScrollDelta < height
        let seamUsable = syncSeamWantsVisible && chromeTopHideProgress < 0.5 && onContentTop
        updateSyncSeamInteractivity()
        seam.accessibilityElementsHidden = !seamUsable
    }

    /// The seam never retries on tap without proven failed-round authority.
    /// Keep the underlying deliberate pull-to-sync gesture accessible.
    func updateSyncSeamInteractivity() {
        guard let seam = syncSeamView else { return }
        seam.isUserInteractionEnabled = false
        seam.accessibilityHint = nil
        if seam.currentKind == .failed {
            seam.accessibilityTraits = .staticText
        }
    }

    /// 同步态广播：只认当前展示账号（登录号或游客桶）那条，
    /// 旧账号在途轮次不刷缝线；身份未确认不冒充游客。
    @objc func handleSyncSeamStatePublished(_ note: Notification) {
        guard let accountId = note.userInfo?["accountId"] as? Int,
              accountId == BearyEntrySync.shared.displayAccountId else { return }
        refreshSyncSeam()
    }

    /// 久未同步小字（Li 2026-12-19 v5 定版）：上次成功同步
    /// 超过一天才显，只留灰色小字「上次同步 X 天前」、条不
    /// 显示；纯本地路不提示。待同步有篇数／失败／同步中时
    /// 那些态优先，本字只在已同步静默或待同步无篇数时露。
    /// 同步条总门（Li 2026-12-21）：iCloud 与局域网都没开启时
    /// 整个模块隐藏，下拉也不显示；任一开启才走状态机。
    private func staleSyncSeamText() -> String? {
        guard BearyEntrySync.shared.currentRoadKind != .local
                || BearyDevPreviewState.staleSyncPreview else { return nil }
        let last = BearyDevPreviewState.staleSyncPreview
            ? Calendar.current.date(byAdding: .day, value: -10, to: Date())
            : BearySyncPreferences.lastSyncAt
        guard let last else { return nil }
        let days = Calendar.current.dateComponents([.day], from: last, to: Date()).day ?? 0
        guard days >= 1 else { return nil }
        return String.localizedStringWithFormat(
            NSLocalizedString("settings.sync_seam.last_sync_days", comment: ""), days)
    }

    /// 无网络小字是否该露（Li 2026-12-19 预览定版）：已定真实
    /// 同步路且当前无网络时，代替待同步／久未同步只留灰字
    /// 「当前无网络」，不加线、不加胶囊（渲染同久未同步小字）；
    /// 纯本地不显，局域网路
    /// 同网同步不靠外网也不显；失败态优先不抢，同步中遇无
    /// 网络也回此字（轮次跑不动，不冒充同步中）。
    private var syncSeamOffline: Bool {
        !BearyReachability.shared.isOnline
            && BearyEntrySync.shared.currentRoadKind != .local
            && BearyEntrySync.shared.currentRoadKind != .lan
    }

    private func showSyncSeamOffline(_ seam: BearySyncSeamView) {
        showSyncSeam(seam, kind: .offline,
                     text: NSLocalizedString("settings.sync_seam.offline", comment: ""))
    }

    private func currentSyncSeamContext() -> BearySyncSeamContext {
        let sync = BearyEntrySync.shared
        let accountId = sync.displayAccountId
        let route = sync.currentRoadKind
        // publishedSyncStates is assigned before the notification is sent;
        // currentSyncState for logged-in users is assigned only afterwards.
        let state: BearySyncState
        if BearyDevPreviewState.syncFailedPreview || BearyDevPreviewState.staleSyncPreview {
            state = sync.displaySyncState
        } else {
            state = accountId.flatMap { sync.publishedSyncStates[$0] } ?? .usingLocal
        }
        return BearySyncSeamContext(accountId: accountId, authEpoch: BearyAPI.shared.authEpoch, // local-first: allow read-only identity epoch
                                    route: route, routeEpoch: BearySyncRouter.epoch(for: route),
                                    iCloudEnabled: BearyCloudKitSync.isEnabled,
                                    lanEnabled: BearyLANSyncEnabled.isEnabled,
                                    networkBlocked: !BearyReachability.shared.isOnline
                                        && route != .local && route != .lan, state: state)
    }

    /// Every delayed presentation callback must match the still-current identity and phase.
    private func syncSeamCallbackIsCurrent(_ generation: Int) -> Bool {
        let context = currentSyncSeamContext()
        return syncSeamGeneration == generation && context.enabled && context.accountId != nil
            && syncSeamContext == context
    }

    private func invalidateSyncSeamCallbacks() {
        syncSeamGeneration &+= 1
        syncSeamPendingRequest &+= 1
        cancelSyncSeamDelay()
        cancelSyncSeamLinger()
        cancelSyncSeamCollapse()
        syncSeamView?.cancelTextMorph()
    }

    @discardableResult
    private func updateSyncSeamContext() -> BearySyncSeamContext {
        let context = currentSyncSeamContext()
        guard syncSeamContext != context else { return context }
        let identityChanged = syncSeamContext.map { !$0.sameIdentity(as: context) } ?? true
        invalidateSyncSeamCallbacks()
        if identityChanged {
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            syncSeamPendingCount = 0
            syncSeamSyncingVisibleSince = nil
            syncSeamCooldownUntil = nil
            syncSeamPullActive = false
            syncSeamPullArmed = false
            syncSeamPullHapticStage = 0
            syncSeamOverpullSoundPlayed = false
        }
        syncSeamContext = context
        return context
    }

    /// 缝线显隐状态机（Gemini 规格）：已同步／纯本地不显示
    /// （游客同口径：仅纯本地路且无失败／待同步时藏）；同步中先
    /// 等 2.5 秒，慢同步才浮现「同步中…」（局域网轮次除外，
    /// 返回时间线当场显）。没有可核验的整轮回执，结束时沿用
    /// 待同步／久未同步提示，余下情况静默收起。
    /// 待同步（已定真实同步路却还没同步成功）只橙点＋文字、
    /// 失败砖红实线，显一阵收成小字（Li 2026-12-21），占位不收回；
    /// 虚线只在下拉手势时出现（Li 2026-12-22 纠正）；
    /// 失败直接呈现，引导用户下拉主动同步，不冒充原路重试。无网络时代替待同步／
    /// 久未同步只留灰字「当前无网络」（Li 2026-12-19），联网
    /// 恢复自动退回。不点按（Li 2026-12-21）；冲突副本入口仍
    /// 只在同步页（设置里进）。
    func refreshSyncSeam(morphText: Bool = true) {
        // 下拉进行中缝线归手势（「下拉同步／松手同步」），状态机
        // 广播不抢字；松手清 pullActive 后再刷，状态如实接管。
        guard let seam = syncSeamView else { return }
        let context = updateSyncSeamContext()
        guard !syncSeamPullActive else { return }
        guard context.enabled else {
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            hideSyncSeam(seam)
            return
        }
        let sync = BearyEntrySync.shared
        // 身份未确认不显示（不冒充游客）；游客与登录态同走下面
        // 状态机——纯本地路在 usingLocal 分支藏，已定同步路显待
        // 同步、失败显失败，不借缝线催注册、也不吞已开的同步。
        guard sync.displayAccountId != nil else {
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            hideSyncSeam(seam)
            return
        }
        switch context.state {
        case .syncing:
            if syncSeamOffline {
                // 无网络时同步轮次跑不动（下拉触发的 syncNow
                // 也一样）：松手回「当前无网络」，不冒充同步中
                // （Li 2026-12-19）；联网恢复后本分支照常接管，
                // 缝线原地切同步中不等 2.5 秒。
                cancelSyncSeamDelay()
                syncSeamShownSyncing = false
                // 中途断网清待震标记：联网后自动续跑完成不震。
                syncSeamManualPullHapticPending = false
                showSyncSeamOffline(seam)
                return
            }
            // 待同步本就显示时网络恢复开同步：原地切同步中，
            // 不先藏等 2.5 秒（Gemini 状态机边界 3）。
            if syncSeamManualPullHapticPending { syncSeamShownSyncing = true }
            if syncSeamWantsVisible, seam.currentKind == .pending || seam.currentKind == .stale
                || seam.currentKind == .offline {
                syncSeamShownSyncing = true
            }
            // 局域网轮次接进同一条同步条（Li 2026-12-19）：用户在
            // 局域网页点了同步再返回时间线，进度当场在条上看，
            // 不等慢同步 2.5 秒阈值；字与线形仍走现行同步中态，
            // 完成静默收起、失败走失败态，不另造组件。
            if sync.currentRoadKind == .lan {
                cancelSyncSeamDelay()
                syncSeamShownSyncing = true
            }
            // 现有上传回调只带记录名，无法区分同名新版本。
            // 沿用无分母分支，保留现有下载计数。
            let work = sync.displaySyncWorkProgress?.seamProgress
            seam.setSyncProgress(CGFloat(work?.uploadFraction ?? 0))
            let syncingText = (work?.processedCount ?? 0) > 0
                ? String(format: NSLocalizedString(
                    "settings.sync_seam.syncing_processed_count", comment: ""),
                    work?.processedCount ?? 0)
                : context.state.displayText
            if syncSeamShownSyncing {
                showSyncSeam(seam, kind: .syncing, text: syncingText)
            } else if syncSeamDelayWork == nil {
                let generation = syncSeamGeneration
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.syncSeamCallbackIsCurrent(generation) else { return }
                    self.syncSeamDelayWork = nil
                    // 下拉中旧回调不抢字（Li 2026-12-21）：松手后
                    // begin/finish 会按当时状态接管，不靠本回调。
                    guard !self.syncSeamPullActive,
                          self.currentSyncSeamContext().state == .syncing,
                          let seam = self.syncSeamView else { return }
                    self.syncSeamShownSyncing = true
                    self.showSyncSeam(seam, kind: .syncing, text: BearySyncState.syncing.displayText)
                }
                syncSeamDelayWork = work
                // 冷却期（流程规格）：可见同步刚淡出 3 秒内又触发，
                // 静默阈值延长到 5 秒，免得缝线反复冒头。
                let cooling = (syncSeamCooldownUntil ?? .distantPast) > Date()
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + (cooling ? BearySyncSeamTiming.slowSyncDelayCooling
                                               : BearySyncSeamTiming.slowSyncDelay),
                    execute: work)
            }
        case .synced:
            cancelSyncSeamDelay()
            // A published phase, name-based progress and a filtered empty queue
            // cannot attest to a specific task and version. No done transition,
            // success announcement or completion haptic without a receipt.
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            syncSeamSyncingVisibleSince = nil
            seam.setSyncProgress(0)
            if sync.currentRoadKind != .local, syncSeamPendingCount > 0 {
                // 有待同步就显示（2026-12-19 精简：未同步提示
                // 不再给关；同步成功过一次后新写的也显）。
                // 无网络时只留「当前无网络」灰字（Li 2026-12-19）。
                if syncSeamOffline {
                    showSyncSeamOffline(seam)
                } else {
                    showSyncSeam(seam, kind: .pending,
                                 text: String(format: NSLocalizedString("settings.sync_seam.pending_count", comment: ""), syncSeamPendingCount),
                                 showsDot: true)
                }
                refreshSyncSeamPendingCount()
            } else if let stale = staleSyncSeamText() {
                // 无网络取代「上次同步 X 天前」（Li 2026-12-19）。
                if syncSeamOffline {
                    showSyncSeamOffline(seam)
                } else {
                    showSyncSeam(seam, kind: .stale, text: stale)
                }
                if sync.currentRoadKind != .local { refreshSyncSeamPendingCount() }
            } else {
                hideSyncSeam(seam)
                if sync.currentRoadKind != .local { refreshSyncSeamPendingCount() }
            }
        case .failed:
            cancelSyncSeamDelay()
            syncSeamManualPullHapticPending = false
            // The failed round's route/epoch/peer proof is unavailable.
            // A tappable retry would falsely imply exact-route authorization.
            // Keep failure visible and guide the existing deliberate manual pull.
            syncSeamShownSyncing = false
            let failure = NSLocalizedString("settings.data_status.sync_failed", comment: "")
            let pull = NSLocalizedString("settings.sync_seam.pull", comment: "")
            showSyncSeam(seam, kind: .failed, text: "\(failure) · \(pull)")
        case .usingLocal:
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            // 非纯本地路落到待同步终态不算真完成，清标记；纯本地终态留给
            // finishPullSyncSeam 消费（下拉刷新本身已完成）。
            if sync.currentRoadKind != .local {
                syncSeamManualPullHapticPending = false
                if syncSeamOffline {
                    showSyncSeamOffline(seam)
                    refreshSyncSeamPendingCount()
                    return
                }
                if syncSeamPendingCount == 0, let stale = staleSyncSeamText() {
                    showSyncSeam(seam, kind: .stale, text: stale)
                    refreshSyncSeamPendingCount()
                    return
                }
                let text = syncSeamPendingCount > 0
                    ? String(format: NSLocalizedString("settings.sync_seam.pending_count", comment: ""), syncSeamPendingCount)
                    : NSLocalizedString("settings.sync_seam.pending", comment: "")
                showSyncSeam(seam, kind: .pending, text: text, showsDot: true,
                             morphText: morphText)
                refreshSyncSeamPendingCount()
            } else {
                hideSyncSeam(seam)
            }
        }
    }

    private func cancelSyncSeamDelay() {
        syncSeamDelayWork?.cancel()
        syncSeamDelayWork = nil
    }

    /// 待同步篇数后台数（outbox 待推 save），变了才重刷缝线字，
    /// 免得每次广播都触发一轮重绘。
    private func refreshSyncSeamPendingCount() {
        guard let accountId = currentSyncSeamContext().accountId else { return }
        let generation = syncSeamGeneration
        syncSeamPendingRequest &+= 1
        let request = syncSeamPendingRequest
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = BearySyncOutbox.load(accountId: accountId)
                .filter { $0.op == .save }.count
            DispatchQueue.main.async {
                guard let self, self.syncSeamCallbackIsCurrent(generation),
                      self.syncSeamPendingRequest == request,
                      self.currentSyncSeamContext().accountId == accountId,
                      self.syncSeamPendingCount != count else { return }
                let hadCount = self.syncSeamPendingCount > 0
                self.syncSeamPendingCount = count
                // 计数涨落只弹不 morph：同一 label 文案 morph 与弹跳
                // 必现叠加，二选一留弹跳，文案直换。首显（0→N）不弹，
                // 照常 morph；下拉中不弹，免得跟手形变打架。
                let willBounce = hadCount && !self.syncSeamPullActive
                    && self.syncSeamWantsVisible
                    && self.syncSeamView?.currentKind == .pending
                self.refreshSyncSeam(morphText: !willBounce)
                if willBounce, self.syncSeamCallbackIsCurrent(generation),
                   self.syncSeamView?.currentKind == .pending, self.syncSeamWantsVisible {
                    self.syncSeamView?.bounceLabel()
                }
            }
        }
    }

    /// 取消「已同步」停留计时（show/hide 入口统一调，旧计时
    /// 永不跨状态存活）。
    private func cancelSyncSeamLinger() {
        syncSeamLingerWork?.cancel()
        syncSeamLingerWork = nil
    }

    /// 待同步／失败收小字调度（Li 2026-12-21）：全显
    /// collapseDelay 后收成小字（去线去衬底，占位不收回、
    /// 内容不跳）；同态同文案重复广播不重置，文案变重新展开。
    /// 回调校验仍是同一态同一文案且不在下拉中才收，状态已变
    /// 自动作废。
    private func scheduleSyncSeamCollapse(kind: BearySyncSeamView.Kind,
                                          text: String, showsDot: Bool) {
        syncSeamCollapseWork?.cancel()
        let generation = syncSeamGeneration
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.syncSeamCallbackIsCurrent(generation), let seam = self.syncSeamView else { return }
            self.syncSeamCollapseWork = nil
            guard !self.syncSeamPullActive, self.syncSeamWantsVisible,
                  seam.currentKind == kind, !seam.isCompact,
                  self.syncSeamCollapseKey == "\(kind)|\(text)" else { return }
            self.syncSeamCollapsedKind = kind
            self.showSyncSeam(seam, kind: kind, text: text,
                              showsDot: showsDot, forceCompact: true)
        }
        syncSeamCollapseWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + BearySyncSeamTiming.collapseDelay, execute: work)
    }

    private func cancelSyncSeamCollapse() {
        syncSeamCollapseWork?.cancel()
        syncSeamCollapseWork = nil
        syncSeamCollapseKey = nil
        syncSeamCollapsedKind = nil
    }

    /// 显示缝线：显式目标态先落（syncSeamWantsVisible），触摸/
    /// 读屏只认目标态＋顶栏显隐，不认动画中途 alpha。已在展示
    /// 且文案未变时幂等不重播；状态切换同一组件原地过渡
    /// （Li 2026-12-18：不走整视图快照交叉淡化，字在组件内
    /// 淡下换字再淡回、线色同帧切），显隐淡入淡出走
    /// BearySyncSeamTiming.fade。顶栏收起时目标态仍为展示、alpha 0，
    /// 顶栏恢复时由 setHeaderVisible 按目标态淡回。
    private func showSyncSeam(_ seam: BearySyncSeamView, kind: BearySyncSeamView.Kind,
                              text: String, showsDot: Bool = false,
                              forceCompact: Bool = false,
                              morphText: Bool = true) {
        // The live presenter has no source of versioned round receipts.
        guard kind != .synced else { return }
        cancelSyncSeamLinger()
        // 收小字口径：待同步／失败先全显、到时收小字；已收且
        // 同文案保持小字；文案变重新展开并重计时；其余态清掉。
        let compact: Bool
        if kind == .pending || kind == .failed {
            let key = "\(kind)|\(text)"
            if forceCompact || (syncSeamCollapsedKind == kind && syncSeamCollapseKey == key) {
                compact = true
                syncSeamCollapsedKind = kind
                syncSeamCollapseKey = key
            } else {
                compact = false
                if syncSeamCollapseKey != key || syncSeamCollapseWork == nil {
                    syncSeamCollapsedKind = nil
                    syncSeamCollapseKey = key
                    scheduleSyncSeamCollapse(kind: kind, text: text, showsDot: showsDot)
                }
            }
        } else {
            compact = false
            cancelSyncSeamCollapse()
        }
        let wasVisible = syncSeamWantsVisible
        // 失败首次出现轻抖一次（Gemini 版）；已在失败态重复广播不抖。
        let wasFailed = wasVisible && seam.currentKind == .failed
        syncSeamWantsVisible = true
        if syncSeamPullActive {
            updateSyncSeamSlot()
        } else if !wasVisible || timelineVC?.seamGeometry.height != syncSeamCurrentHeight
                    || timelineVC?.seamGeometry.link != nil {
            timelineVC?.syncSeamVisibilityChanged()
            updateSyncSeamSlot()
        }
        // 无障碍分态：不点按（Li 2026-12-21）后全是静态文本，
        // 同步中常更新；不可见时 hide 侧整组隐藏。
        seam.accessibilityHint = nil
        switch kind {
        case .pull, .pending, .stale, .offline:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .staticText
        case .syncing:
            seam.accessibilityLabel = NSLocalizedString("settings.sync_seam.syncing_diary", comment: "")
            seam.accessibilityTraits = [.staticText, .updatesFrequently]
        case .synced:
            return
        case .failed:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .staticText
        }
        if kind == .failed, !wasFailed {
            UIAccessibility.post(notification: .announcement, argument: text)
        }
        seam.isHidden = false
        // 已随内容滑出顶端时只落目标态，不开屏外热区／读屏。
        let onContentTop = seam.contentScrollDelta < syncSeamCurrentHeight
        seam.accessibilityElementsHidden = !(chromeTopHideProgress < 0.5 && onContentTop)
        let target: CGFloat = 1 - chromeTopHideProgress
        if wasVisible, seam.matches(kind: kind, text: text, compact: compact),
           seam.alpha == target {
            updateSyncSeamInteractivity()
            return
        }
        if wasVisible, headerVisible, morphText, UIView.areAnimationsEnabled,
           !UIAccessibility.isReduceMotionEnabled {
            // 换字过渡：同一个组件自己变——字淡下、原地换字、
            // 淡回（morphConfigure），不生成快照视图冒充过渡；
            // alpha 本体不动（模型值已是 1）。计数弹跳时 morphText
            // 为 false 走下面直换字，只弹不 morph。
            let generation = syncSeamGeneration
            seam.morphConfigure(kind: kind, text: text, showsDot: showsDot, compact: compact) { [weak self, weak seam] in
                guard let self, self.syncSeamCallbackIsCurrent(generation) else { return false }
                return self.syncSeamView === seam && self.syncSeamWantsVisible
            }
            seam.isUserInteractionEnabled = false
            if kind == .failed, !wasFailed { seam.shake() }
            if seam.alpha != target {
                UIView.animate(withDuration: BearySyncSeamTiming.fade, delay: 0,
                               options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                    seam.alpha = target
                }
            }
            return
        }
        seam.configure(kind: kind, text: text, showsDot: showsDot, compact: compact)
        updateSyncSeamInteractivity()
        if kind == .failed, !wasFailed { seam.shake() }
        if UIAccessibility.isReduceMotionEnabled {
            seam.alpha = target
        } else {
            UIView.animate(withDuration: BearySyncSeamTiming.fade, delay: 0,
                           options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                seam.alpha = target
            }
        }
    }

    /// 隐藏缝线：目标态先落 hidden，触摸/读屏立即关（淡出中途
    /// 无隐形热区）；完成回调只认目标态仍为 hidden 才真正藏，
    /// 不查 alpha——被 show 打断或顶栏切换都不复活/误藏。
    private func hideSyncSeam(_ seam: BearySyncSeamView) {
        cancelSyncSeamLinger()
        cancelSyncSeamCollapse()
        if syncSeamWantsVisible {
            // 可见缝线淡出后进冷却窗（流程规格防闪烁）。
            syncSeamCooldownUntil = Date().addingTimeInterval(BearySyncSeamTiming.cooldown)
        }
        syncSeamWantsVisible = false
        timelineVC?.syncSeamVisibilityChanged()
        updateSyncSeamSlot()
        updateSyncSeamInteractivity()
        seam.accessibilityElementsHidden = true
        seam.cancelTextMorph()
        let generation = syncSeamGeneration
        if UIAccessibility.isReduceMotionEnabled || !UIView.areAnimationsEnabled || seam.isHidden
            || syncSeamContext?.enabled != true || syncSeamContext?.accountId == nil {
            seam.alpha = 0
            seam.isHidden = true
            return
        }
        UIView.animate(withDuration: BearySyncSeamTiming.fade, delay: 0,
                       options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { seam.alpha = 0 },
                       completion: { [weak self] finished in
                           guard finished, let self, self.syncSeamCallbackIsCurrent(generation),
                                 self.syncSeamView === seam, !self.syncSeamWantsVisible else { return }
                           seam.isHidden = true
                       })
    }

    /// 下拉进度驱动缝线（Li 2026-12-16 三方定版）：progress 为
    /// 手指行程/140pt，0…1 虚线两边往中间填、字「下拉同步」，
    /// 填满字变「松手同步」；填满松手后才变「正在同步」，橙线
    /// 这时才按真实进度填（Li 2026-12-21 纠正：下拉先填虚线，
    /// 不是填橙线）
    /// （beginPullSyncSeam），下拉中不冒充同步中。填满过程渐强
    /// 震动 60% selection／80% light／100% medium，一轮每档至多
    /// 一次（快拉跳档只震最高档，不叠震），遵守振动开关。
    /// 过拉（progress>1）再拉 40pt 缝线原地形变跟手：线变粗／
    /// 起伏变大／衬底延展，整条轻放大 3%＋新音效响一次（Li
    /// 2026-12-21，覆盖 12-18 不整体缩放口径），松手形变弹簧
    /// 收回（缝线侧 displayLink，与滚动位移互不打架）。
    /// nil＝未过阈值松手回弹，恢复状态机。同步成功反馈只认实际状态发布，
    /// 不能靠手势本身设置成功标记。同步中下拉只显「正在同步」、不重复显
    /// 下拉进度（Li 2026-12-21），不震不响。
    func updatePullSyncSeam(progress: CGFloat?) {
        guard let seam = syncSeamView else { return }
        let context = updateSyncSeamContext()
        if progress != nil, !context.enabled { return }
        if progress != nil, !syncSeamPullActive { invalidateSyncSeamCallbacks() }
        guard let progress else {
            guard syncSeamPullActive else { return }
            syncSeamPullActive = false
            syncSeamPullArmed = false
            syncSeamPullHapticStage = 0
            syncSeamOverpullSoundPlayed = false
            seam.springBackPullMorph()
            if context.state == .syncing {
                syncSeamShownSyncing = true
                refreshSyncSeam()
            } else {
                syncSeamShownSyncing = false
                refreshSyncSeam()
            }
            return
        }
        // 同步中下拉不重复进度：只显正在同步（橙色真实填色），手势
        // 仍占缝线防状态机抢字，松手走 nil／begin 收尾。
        if context.state == .syncing {
            syncSeamPullArmed = false
            syncSeamPullActive = true
            syncSeamShownSyncing = true
            cancelSyncSeamDelay()
            seam.springBackPullMorph()
            showSyncSeam(seam, kind: .syncing,
                         text: BearySyncState.syncing.displayText)
            return
        }
        syncSeamPullActive = true
        syncSeamShownSyncing = false
        cancelSyncSeamDelay()
        let stage = progress >= 1 ? 3 : progress >= 0.8 ? 2 : progress >= 0.6 ? 1 : 0
        if stage > syncSeamPullHapticStage {
            syncSeamPullHapticStage = stage
            switch stage {
            case 1: BearyHaptics.selection()
            case 2: BearyHaptics.press()
            default: BearyHaptics.medium()
            }
        }
        let overpull = max(0, progress - 1) * 140
        let morph = min(1, overpull / 40)
        seam.setPullMorph(morph)
        // 过拉新音效一轮只响一次（Li 2026-12-21）：跨进过拉区
        // 即响，与满格 medium 震同发不叠震；音效开关／静音键
        // 走 BearySoundPlayer 既有口径，减动效照常响。
        if morph > 0, !syncSeamOverpullSoundPlayed {
            syncSeamOverpullSoundPlayed = true
            BearySoundPlayer.play(.syncStretch)
        }
        if progress >= 1 {
            syncSeamPullArmed = true
        } else if progress < BearySyncSeamTiming.pullDisarmProgress {
            syncSeamPullArmed = false
        }
        let full = syncSeamPullArmed || progress >= 1
        let text = full
            ? NSLocalizedString("settings.sync_seam.pull_release", comment: "")
            : NSLocalizedString("settings.sync_seam.pull", comment: "")
        showSyncSeam(seam, kind: .pull, text: text)
        seam.setPullDashedProgress(full ? max(progress, 1) : progress)
    }

    /// 下拉过阈值松手：虚线退场、填色清零，之后跟真实
    /// 同步进度走（Li 2026-12-21），不假填、不抖动。
    /// willSync 为 false 是时间线节流假完成（未真发 syncNow），完成不震。
    func beginPullSyncSeam(willSync: Bool = true) {
        guard let seam = syncSeamView else { return }
        let context = updateSyncSeamContext()
        invalidateSyncSeamCallbacks()
        syncSeamPullActive = false
        syncSeamPullArmed = false
        syncSeamPullHapticStage = 0
        syncSeamOverpullSoundPlayed = false
        seam.springBackPullMorph()
        syncSeamManualPullHapticPending = false
        syncSeamShownSyncing = false
        guard context.enabled, context.accountId != nil else { hideSyncSeam(seam); return }
        guard willSync, !syncSeamOffline else {
            refreshSyncSeam()
            return
        }
        // The local timeline reload may finish before the real sync starts.
        // Wait for an actual .syncing publication instead of manufacturing an active/success state.
        syncSeamManualPullHapticPending = true
        hideSyncSeam(seam)
    }

    /// Local list reload completion is not proof of remote sync completion.
    func finishPullSyncSeam() {
        guard let seam = syncSeamView else { return }
        let context = updateSyncSeamContext()
        syncSeamPullActive = false
        syncSeamPullArmed = false
        syncSeamPullHapticStage = 0
        syncSeamOverpullSoundPlayed = false
        seam.springBackPullMorph()
        guard context.enabled, context.accountId != nil else { hideSyncSeam(seam); return }
        if context.state == .syncing {
            refreshSyncSeam()
        } else {
            // No active state from this pull was observed. Never carry a manual
            // completion haptic into a later unrelated automatic round.
            if !syncSeamShownSyncing { syncSeamManualPullHapticPending = false }
            if context.state != .synced || syncSeamShownSyncing { refreshSyncSeam() }
        }
        // A previously published .synced state is not this pull's success.
    }

    /// 离线横幅（P0-3）：最小 36pt 全宽轻条，文案“当前离线，显示缓存”，无按钮
    ///（联网后自动重拉一次，见 BearyFeedViewController 失败首拉重试，
    /// 不用人手点）。样式复用广场失败条（BearyFeedViewController
    /// refreshFailedBanner）：红底 12%＋墨字 14pt，非弹框、非 toast；
    /// 显隐只由 handleReachabilityChanged 按 isOnline 驱动，首报前不出现。
    /// 全屏 modal（如设置页）会盖住它，与开发者横幅同口径、可接受。
    func buildOfflineBanner() {
        let banner = UIView()
        banner.backgroundColor = BearyColors.alpha(BearyColors.red, 0.12)
        banner.isHidden = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        // 入顶部统一容器栈（同步条槽位／开发者横幅之下）：显隐
        // 塌高由栈排布，同步条与开发者横幅谁显谁把它推下去，
        // 藏时自动上移接上，不再手算 108pt 偏移留空／重叠。
        topBannerStackView?.addArrangedSubview(banner)
        offlineBannerView = banner

        let label = UILabel()
        label.text = NSLocalizedString("offline.banner_showing_cached", comment: "")
        label.font = BearyDynamicType.buttonRegularFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)
        banner.isAccessibilityElement = true
        banner.accessibilityLabel = NSLocalizedString("offline.banner_showing_cached", comment: "")

        // 最小高优先级 999：藏着时栈强制塌高到 0，必满足约束会冲突。
        let minHeight = banner.heightAnchor.constraint(
            greaterThanOrEqualToConstant: BearyChromeMetrics.bannerHeight)
        minHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            minHeight,
            // UI 审查二轮第 21 项：最小 36 + 右约束 + 多行，大字号随字长高。
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: banner.trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor, constant: BearySpace.sm),
            label.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor, constant: -BearySpace.sm),
        ])
        // 右缘随容器栈（分栏收进左栏，见 buildSyncSeam 栈约束），
        // 文案右约束锚横幅自身，随宽自适应。
    }

    /// 离线横幅显隐（P0-3）：只由 handleReachabilityChanged 按 isOnline 驱动。
    func setOfflineBannerVisible(_ visible: Bool) {
        // 硬蹦补：离线横幅成组渐显（只 opacity；同态 setHidden 内部不重播，
        // 减动效/未进窗口直达终值；网络抖动反复翻转以最后一次为准）。
        guard let banner = offlineBannerView else { return }
        BearyMotion.setHidden(!visible, on: banner)
    }

    /// P0-3：离线横幅跟 App 级 reachability 走；广播恒在主队列发出，
    /// 此处直接改显隐。首报前 isOnline 为 true，不误报。
    @objc func handleReachabilityChanged(_ note: Notification) {
        let online = note.userInfo?["isOnline"] as? Bool ?? BearyReachability.shared.isOnline
        setOfflineBannerVisible(!online)
        // 同步条无网络小字随网络走（Li 2026-12-19）：断网露
        // 「当前无网络」，联网恢复此字消失、退回待同步／久未
        // 同步；下拉进行中 refreshSyncSeam 自带守卫不抢字。
        refreshSyncSeam()
    }

    /// 开发者模式横幅：最小 36pt 全宽橙条，文案「开发者模式已开启」＋「进入」按钮＋关闭 ×。
    /// 「进入」打开开发者模式页；× 直接退出开发者模式（清模拟态、恢复外观）。
    /// 入顶部统一容器栈（同步条槽位之下、离线横幅之上），显隐由
    /// handleDevModeChanged 驱动、位置全由栈排布；
    /// 全屏 modal（如设置页）会盖住它，可接受（开发者模式页内自显开关态）。
    func buildDevBanner() {
        let banner = UIView()
        banner.backgroundColor = BearyColors.orange
        banner.isHidden = !BearyDeveloperMode.shared.isEnabled
        banner.translatesAutoresizingMaskIntoConstraints = false
        topBannerStackView?.addArrangedSubview(banner)
        devBannerView = banner

        let label = UILabel()
        label.text = NSLocalizedString("devmode.enabled_banner", comment: "")
        label.font = BearyDynamicType.buttonCompactFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.onBrand
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)

        let enterButton = BearyHit44Button(type: .system)
        enterButton.setTitle(NSLocalizedString("devmode.enter", comment: ""), for: .normal)
        enterButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        enterButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // 大字号下「进入」可换行长高，不截断（横幅高随之长）。
        enterButton.titleLabel?.numberOfLines = 0
        enterButton.setTitleColor(BearyColors.onBrand, for: .normal)
        enterButton.addTarget(self, action: #selector(devBannerEnterTapped), for: .touchUpInside)
        enterButton.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(enterButton)

        let closeButton = BearyHit44Button(type: .system)
        closeButton.setImage(BearyIconImages.image(named: "icon_close", pointSize: 16), for: .normal)
        closeButton.tintColor = BearyColors.onBrand
        closeButton.accessibilityLabel = NSLocalizedString("devmode.close_accessibility", comment: "")
        closeButton.addTarget(self, action: #selector(devBannerCloseTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(closeButton)

        // 最小高优先级 999：藏着时栈强制塌高到 0，必满足约束会冲突。
        let minHeight = banner.heightAnchor.constraint(
            greaterThanOrEqualToConstant: BearyChromeMetrics.bannerHeight)
        minHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            minHeight,
            // UI 审查二轮第 22 项：最小 36，文案右避让「进入」钮、多行随字长高。
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: enterButton.leadingAnchor, constant: -BearySpace.sm),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor, constant: BearySpace.sm),
            label.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor, constant: -BearySpace.sm),
            enterButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            enterButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            enterButton.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor),
            enterButton.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor),
            enterButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            closeButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
        ])
        // 右缘随容器栈（分栏收进左栏，见 buildSyncSeam 栈约束），
        // 进入／关闭钮右约束锚横幅自身，随宽自适应。
    }

    /// 开发者模式变化：横幅显隐（栈内塌高／展开，离线横幅自动
    /// 让位）＋各页内边距同步（认横幅实际高 devBannerReservedHeight）。
    @objc func handleDevModeChanged(_ note: Notification) {
        devBannerView?.isHidden = !BearyDeveloperMode.shared.isEnabled
        // 先落一拍布局拿到横幅实际高，顶距一次到位不跳两段。
        view.layoutIfNeeded()
        applyHeaderTopInsets()
    }

    @objc func devBannerEnterTapped() {
        let vc = BearyDeveloperModeViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全站返回手势补齐：dev banner 入口直 present、全屏 + fadeRise，
        // 没有左边缘右滑；改走 EdgeDismiss（slide 右滑入 + 跟手 dismiss；
        // 关闭即原路 dismiss）。对照：设置页内入口走 presentSettingsPage，
        // 已有手势。
        let developerModeEdgeDismiss = BearyEdgeDismissController()
        developerModeEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = developerModeEdgeDismiss
        self.developerModeEdgeDismiss = developerModeEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc func devBannerCloseTapped() {
        BearyDeveloperMode.shared.exit(window: view.window)
    }


    /// L3：挂页后把栏覆盖层一次提齐——页 view 在栏之后加入会盖住栏，
    /// 顺序须为：页 < 顶栏 < 模糊垫 < 底栏 < FAB < 提亮层。
    func bringChromeToFront() {
        // 缝线在裁剪容器内：提容器且恒在顶栏之下、页面之上；
        // 顶部容器栈（槽位／开发者／离线横幅）在裁剪容器之上、
        // 顶栏之下，整栈一次提齐，横幅不被后挂的页盖住。
        if let clip = syncSeamView?.superview { view.bringSubviewToFront(clip) }
        if let stack = topBannerStackView { view.bringSubviewToFront(stack) }
        if let top = topGlass { view.bringSubviewToFront(top) }
        if let pad = bottomBlurPad { view.bringSubviewToFront(pad) }
        if let tabBar = bottomTabBar { view.bringSubviewToFront(tabBar) }
        if let fab = composeFabButton { view.bringSubviewToFront(fab) }
        for cap in christmasSnowCaps { view.bringSubviewToFront(cap) }
        // 两栏分界线恒在页与 chrome 层之上、提亮层之下：层序
        // 不再靠内嵌右栏时单独提一次（底段时有时无的根源）。
        if let divider = splitDividerView { view.bringSubviewToFront(divider) }
        // 深色提亮层恒在内容最前（盖页＋栏＋FAB 统一提亮、无接缝；不挡触摸）。
        if let lighten = drawerHomeLightenView { view.bringSubviewToFront(lighten) }
        // 时间线抽屉在最下层（压在内容下面；关着时视图 hidden，不挡触摸）。
        if let drawerView = timelineDrawerVC?.view {
            view.sendSubviewToBack(drawerView)
            // 首页淡阴影恒贴负一屏之上、首页之下：阴影落在负一屏上，
            // 首页盖住阴影右半，只露左缘外渐隐的那半。
            if let shadow = drawerHomeShadowView {
                view.insertSubview(shadow, aboveSubview: drawerView)
            }
        }
    }

    /// M21：顶栏钮登录态显隐走 alpha 动画（减动效直设终值）；状态未变时不重播。
    func setTopButtonVisible(_ button: UIButton, visible: Bool) {
        if visible {
            let wasHidden = button.isHidden
            button.isHidden = false
            if UIAccessibility.isReduceMotionEnabled {
                button.alpha = 1
                return
            }
            if wasHidden { button.alpha = 0 }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: {
                button.alpha = 1
            })
        } else {
            if button.isHidden { return }
            if UIAccessibility.isReduceMotionEnabled {
                button.alpha = 0
                button.isHidden = true
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: {
                button.alpha = 0
            }) { _ in
                if button.alpha == 0 {
                    button.isHidden = true
                }
            }
        }
    }

    /// F5 回顶：我页/搜索页均无公开回顶方法（不编方法名），容器内 BFS 找页级滚动视图——
    /// 页级滚动视图（Profile 的 tableView、Search 的 scrollView）均为 view 的直接子视图，
    /// 嵌套的横向小滚动条在更深层，故 BFS 首个命中的即页级滚动视图。
    func scrollPageToTop(_ vc: UIViewController?) {
        guard let scrollView = pageScrollView(vc) else { return }
        scrollView.setContentOffset(CGPoint(x: 0, y: -scrollView.contentInset.top), animated: !UIAccessibility.isReduceMotionEnabled)
    }

    /// 再点当前 tab 口径：页级滚动视图 offset 是否已在顶部容差（1pt）内；
    /// 找不到滚动视图时返回 false（走回顶分支，无害 no-op）。
    func isPageAtTop(_ vc: UIViewController?) -> Bool {
        guard let scrollView = pageScrollView(vc) else { return false }
        return scrollView.contentOffset.y <= -scrollView.contentInset.top + 1 // beary-lint: allow
    }

    /// F5 回顶共用：BFS 找页级滚动视图（原 scrollPageToTop 内联逻辑抽出，行为不变）。
    func pageScrollView(_ vc: UIViewController?) -> UIScrollView? {
        guard let root = vc?.view else { return nil }
        var queue: [UIView] = [root]
        var index = 0
        while index < queue.count {
            let candidate = queue[index]
            index += 1
            if let scrollView = candidate as? UIScrollView, candidate !== root {
                return scrollView
            }
            queue.append(contentsOf: candidate.subviews)
        }
        return nil
    }

    /// 状态栏跟随系统深浅：深色 → 浅字，浅色 → 深字。
    func updateStatusBarFromTrait() {
        let style: UIStatusBarStyle = (traitCollection.userInterfaceStyle == .dark) ? .lightContent : .darkContent
        if currentStatusBarStyle != style {
            currentStatusBarStyle = style
            setNeedsStatusBarAppearanceUpdate()
        }
    }

    /// 顶栏有效收起进度：顶栏只在时间线出现，他页恒为全收起；
    /// 时间线内跟滚动进度走。吸顶条／横幅／缝线全认这一个值，
    /// 与顶栏同位移同淡出，中间无缝可裂（2026-12-21 根本修法）。
    var chromeTopHideProgress: CGFloat {
        headerVisible ? chromeHideProgress : 1
    }

    /// 顶栏最终 transform：抽屉滑出的 X 位移 ＋ 收起的 Y 上移。
    /// 上移只走吸顶行程 60pt（底边全程贴吸顶条顶边），其余靠
    /// alpha 淡出；旧版上移自身全高（安全区＋60＋12）与吸顶条
    /// 60pt 行程同速不同距，动画中途裂缝露内容，即本次根因。
    func chromeTopBarTransform() -> CGAffineTransform {
        CGAffineTransform(translationX: drawerSlideOffsetX,
                          y: -BearyChromeMetrics.topHeaderHeight(for: traitCollection.userInterfaceIdiom) * chromeTopHideProgress)
    }

    /// 底栏组（tab bar＋悬浮 +）最终 transform：抽屉 X 位移 ＋
    /// 收起 Y 下移（80pt 行程与顶栏 60pt 同进度比例走）。
    func chromeBottomBarTransform() -> CGAffineTransform {
        CGAffineTransform(translationX: drawerSlideOffsetX,
                          y: 80 * chromeHideProgress)
    }

    /// 统一进度落位（2026-12-21 根本修法）：顶栏、吸顶条、失败条、
    /// 开发者／离线横幅、同步缝线、底栏组全部由这一个进度在同一
    /// 拍内写 transform／alpha，不各跑动画、不改约束（滚动逐帧零
    /// 布局）。滚动时 animated=false 逐帧直写跟手；松手吸附与
    /// 程序化显隐 animated=true，整组同时长同曲线一起走。
    func applyChromeHideProgress(_ progress: CGFloat, animated: Bool = false,
                                 timelineSettlement: Bool = false) {
        if let animator = timelineChromeSettlement {
            timelineChromeSettlement = nil
            if animator.state == .active { animator.stopAnimation(true) }
        }
        chromeHideProgress = min(max(progress, 0), 1)
        let apply = {
            let topProgress = self.chromeTopHideProgress
            self.topGlass.transform = self.chromeTopBarTransform()
            self.topGlass.alpha = 1 - topProgress
            self.topGlass.isUserInteractionEnabled = topProgress < 0.5
            // R2 G-28：收起过半与底栏/缝线同拍退读屏树，alpha=0 不自动退树。
            self.topGlass.accessibilityElementsHidden = topProgress >= 0.5
            let bottomTransform = self.chromeBottomBarTransform()
            let bottomAlpha = 1 - self.chromeHideProgress
            self.bottomTabBar?.transform = bottomTransform
            self.bottomTabBar?.alpha = bottomAlpha
            self.bottomTabBar?.isUserInteractionEnabled = self.chromeHideProgress < 0.5
            self.bottomTabBar?.accessibilityElementsHidden = self.chromeHideProgress >= 0.5
            self.bottomBlurPad?.transform = bottomTransform
            self.bottomBlurPad?.alpha = bottomAlpha
            // Only Today owns the floating writing entry, including on iPad.
            let fabVisible = self.offersTodayCompose
            self.composeFabButton?.transform = bottomTransform
            self.composeFabButton?.alpha = fabVisible ? bottomAlpha : 0
            let fabAvailable = fabVisible && self.chromeHideProgress < 0.5
            self.composeFabButton?.isUserInteractionEnabled = fabAvailable
            self.composeFabButton?.isAccessibilityElement = fabAvailable
            self.composeFabButton?.accessibilityElementsHidden = !fabAvailable
            for (index, cap) in self.christmasSnowCaps.enumerated() {
                cap.transform = bottomTransform
                cap.alpha = index == 1 && !fabVisible ? 0 : bottomAlpha
            }
            // 顶部容器栈与顶栏同属顶部整体：栈同走 60pt 行程、
            // 横幅叠槽位收回量，终态与旧版一致（见
            // applyTopBannerStackTransform）。
            self.applyTopBannerStackTransform()
            if let seam = self.syncSeamView, self.syncSeamWantsVisible {
                seam.isHidden = false
                seam.alpha = 1 - topProgress
                let usable = topProgress < 0.5
                    && seam.contentScrollDelta < self.syncSeamCurrentHeight
                // 同步缝线始终只展示，手动下拉入口不受影响。
                self.updateSyncSeamInteractivity()
                seam.accessibilityElementsHidden = !usable
            }
            self.timelineVC?.applyStickyChromeProgress(topProgress)
        }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            if timelineSettlement {
                let animator = UIViewPropertyAnimator(duration: BearyMotion.normal, curve: .easeInOut, animations: apply)
                animator.isUserInteractionEnabled = true
                animator.addCompletion { [weak self, weak animator] _ in
                    guard let self, self.timelineChromeSettlement === animator else { return }
                    self.timelineChromeSettlement = nil
                }
                timelineChromeSettlement = animator
                animator.startAnimation()
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction],
                           animations: apply)
        } else {
            apply()
        }
    }

    /// 只接管时间线自己的吸附，避免反拖从已经写入的模型终点起步。
    func interruptTimelineChromeSettlement(distanceFromTop: CGFloat) {
        guard timelineChromeSettlement?.state == .active, headerVisible else { return }
        let visible = topGlass.layer.presentation().map { CGFloat($0.opacity) } ?? topGlass.alpha
        let cap = BearyChromeScrollTracker.cap(distance: distanceFromTop)
        applyChromeHideProgress(min(1 - visible, cap))
    }

    /// 松手只停在全显或全藏；不足一个行程时必须全显。
    /// 已在终态不动作。减动效直设终值（apply 内处理）。
    func settleChromeHideProgress(distanceFromTop: CGFloat = .infinity) {
        let target = BearyChromeScrollTracker.settle(progress: chromeHideProgress, distance: distanceFromTop)
        barsVisible = target == 0
        guard chromeHideProgress != target else { return }
        applyChromeHideProgress(target, animated: true, timelineSettlement: distanceFromTop.isFinite)
    }

    /// 顶栏是否允许出现（只在时间线）：只翻标志并按当前进度
    /// 重新落位，顶栏与吸顶条／横幅／缝线同拍，不再单独动画。
    func setHeaderVisible(_ visible: Bool, animated: Bool) {
        headerVisible = visible
        applyChromeHideProgress(chromeHideProgress, animated: animated)
    }

    /// 顶栏透度批：各页顶距只认各自的恒定态，与当前选中页无关——时间线恒显示态
    /// （内容区预留顶栏 60pt），他页恒收起态 0（顶栏只在时间线出现，从不盖在他页上）。
    /// 此前向所有已建页广播当前页的值（`visible: page == .timeline`），切页时会把正在
    /// 淡出的离场页顶距翻掉（消息页 0→60 瞬间下移，顶栏与列表一起跳；反向首页的
    /// contentInset 也会在淡出中塌掉 60pt）。故只在布局纠正点（旋转/分屏、开发者
    /// 横幅开关）把各页收敛到各自恒定态；切页时只准备入场页，见 applyHeaderTopInsetForPage。
    /// 只发已建页（常驻/已懒建），未建页在 ensure* 创建时按各自恒定态取初值。
    /// 占位页无滚动视图、内容居中，不发内边距（其居中偏移见 BearyPlaceholderViewController）。
    func applyHeaderTopInsets() {
        timelineVC?.applyHeaderTopInset(visible: true)
        memoryVC?.applyHeaderTopInset(visible: false)
        profileVC?.applyHeaderTopInset(visible: false)
        searchVC?.applyHeaderTopInset(visible: false)
    }

    /// 切页入场准备：只给入场页发一次顶距（首页显示态、他页收起态），在淡入开始前
    /// 把它的布局定好；离场页保持原样直到淡出结束，不碰。
    func applyHeaderTopInsetForPage(_ page: ContainerPage) {
        switch page {
        case .timeline: timelineVC?.applyHeaderTopInset(visible: true)
        case .today: break
        case .memory: memoryVC?.applyHeaderTopInset(visible: false)
        case .me: profileVC?.applyHeaderTopInset(visible: false)
        case .search: searchVC?.applyHeaderTopInset(visible: false)
        case .user: break // 占位页无滚动视图，不发内边距。
        }
    }


    /// 栏显隐：动画可中断、可交互，reduced-motion 下直接设终值（与原栏动画同口径）。
    func setBarsVisible(_ visible: Bool, animated: Bool) {
        // 多选态栏仲裁（2026-12-22 Li 真机：多选进详情返回后顶/底栏
        // 与多选条合并、计数全选被顶栏盖住）：多选激活期间一切恢复请求
        // 一律拦下，栏只由多选退出时统一恢复（deactivate 先清 isAnyActive
        // 再调本函数）。各页 viewWillAppear/切页不再互相覆盖。
        let visible = visible && !BearyBatchSelectController.isAnyActive
        barsVisible = visible
        // 52 批：header 只在时间线显示（他页 setChromeHidden(false)
        // 只恢复底栏，不恢复 header）。目标与当前 headerVisible
        // 一致时跳过，进度动画继续走完。
        let headerTarget = visible
            && (currentPage == .timeline || splitActive)
        if headerTarget != headerVisible {
            setHeaderVisible(headerTarget, animated: animated)
        }
        bottomTabBar?.accessibilityElementsHidden = !visible
        applyChromeHideProgress(visible ? 0 : 1, animated: animated)
    }


    /// 栏显隐容器 API：程序化显隐走统一进度（滚动跟手不走这里，
    /// 直接 applyChromeHideProgress 逐帧落位）。
    func setChromeHidden(_ hidden: Bool, animated: Bool) { setBarsVisible(!hidden, animated: animated) }

    /// 本地日记始终保留搜索，账号变化时刷新活动入口与同步状态。
    /// M21：显隐走 alpha 动画（setTopButtonVisible，减动效直设终值）。
    func applyLoginState(_ user: MeUser?) {
        // G26：登录态未知（网络失败）时保持旧顶栏，不按未登录渲染。
        // 401 与显式退出都会先清 authUnknown，故此守卫不影响真实登出/过期路径。
        if user == nil && SessionManager.shared.authUnknown { return }
        // 本地免登（2026-12-07 Li 定）：搜索搜自己的本地日记，不登录也能用，
        // 顶栏搜索入口常显；authUnknown 守卫在上方已拦住未证实态，冷启动不闪隐。
        searchButton.isHidden = true
        if let christmasActivityButton {
            setTopButtonVisible(christmasActivityButton,
                                visible: BearyChristmasActivityStore.shouldShowEntry)
        }
        // 登录／退出／切号后缝线按新账号快照重定显隐，不串旧号状态。
        refreshSyncSeam()
    }

    @objc func didTapLogo() { showPage(.timeline) }
    @objc func didTapSearch() { showPage(.search) }

    /// 圣诞活动页：全屏视差同设置页；点进活动页当天首次给 1 币
    /// 在活动页 viewDidLoad 落账，入口本身不发请求。
    @objc func didTapChristmasActivity() {
        let vc = BearyChristmasActivityViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.onRequireLogin = { [weak self] in self?.presentLogin() }
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        vc.edgeDismiss = edgeDismiss
        topmostViewController().present(vc, animated: BearyMotion.animated(true))
    }

    @objc func didTapTimeline() { navigator.goTab("timeline") }
    @objc func didTapMe() { navigator.goTab("me") }
    /// Today 的纸张入口与悬浮写日记钮共用同一个页面门。
    var offersTodayCompose: Bool { currentPage == .today }

    @objc func didTapCompose() {
        guard offersTodayCompose else { return }
        BearySoundPlayer.play(.fabPop)
        presentComposer(todayOrigin: true)
    }

    // F4 深链入口（SceneDelegate 调用）：BearyRoute.parse 命中则 navigator.open，
    // 未命中返回 false 由调用方走旧桥。parse 签名见 BearyNavigator.swift（static func parse(url: URL) -> BearyRoute?）。
    func handleDeepLink(url: URL) -> Bool {
        guard let route = BearyRoute.parse(url: url) else { return false }
        openRouteWhenReady(route)
        return true
    }

    /// Cold start may still be resolving a cached session. Wait briefly
    /// for the first owner rather than reading the guest/unknown bucket.
    func handleDraftHandoff(draftId: String) {
        guard (view.window?.windowScene?.delegate as? SceneDelegate)?.ownsHandoffRoute == true else { return }
        let session = SessionManager.shared
        if let target = BearyHandoffDraftTarget.current(draftId: draftId) {
            openRouteWhenReady(.handoffDraft(target))
            return
        }
        let scope = BearyHandoffOwnerResolution(token: session.currentSessionToken(),
            authEpoch: session.currentAuthEpoch, generation: session.currentSessionGeneration,
            clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch)
        resolveHandoffOwner(draftId: draftId, scope: scope, remaining: 16)
    }

    private func resolveHandoffOwner(draftId: String, scope: BearyHandoffOwnerResolution, remaining: Int) {
        let session = SessionManager.shared
        let confirmed = (session.currentUser?.id).map { accountId in
            session.hasCurrentConfirmedMeCredential(accountId: accountId, epoch: session.currentAuthEpoch)
        } ?? false
        guard (view.window?.windowScene?.delegate as? SceneDelegate)?.ownsHandoffRoute == true,
              view.window?.rootViewController === self,
              scope.admits(currentToken: session.currentSessionToken(), auth: session.currentAuthEpoch,
                           session: session.currentSessionGeneration,
                           clear: BearyCloudKitCheckpointStore.currentClearEpoch,
                           confirmedFirstOwner: confirmed) else { return }
        if let target = BearyHandoffDraftTarget.current(draftId: draftId) {
            openRouteWhenReady(.handoffDraft(target))
        } else if BearyAppLockManager.shared.isLocked {
            pendingUnresolvedHandoff = (draftId, scope)
        } else if remaining > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.resolveHandoffOwner(draftId: draftId, scope: scope, remaining: remaining - 1)
            }
        } else if !BearyAppLockManager.shared.isLocked {
            showToast(message: NSLocalizedString("draftbox.load_failed_title", comment: ""))
        }
    }

    /// One exact ID from strict local storage; a delayed sync may make it
    /// available. Never fall back to the latest draft or a blank composer.
    func openHandoffDraft(_ target: BearyHandoffDraftTarget, remaining: Int = 8) {
        guard (view.window?.windowScene?.delegate as? SceneDelegate)?.ownsHandoffRoute == true,
              target.isCurrent, view.window?.rootViewController === self else { return }
        if BearyAppLockManager.shared.isLocked || presentedViewController != nil || isComposerPresented() {
            openRouteWhenReady(.handoffDraft(target))
            return
        }
        if BearyPublishCenter.shared.isPublishing(draftId: target.draftId) {
            showToast(message: BearyRepeatedCopy.publishing)
            return
        }
        BearyDraftStore.ioQueue.async { [weak self] in
            guard target.isRevisionCurrent else { return }
            let before = BearyDraftStore.currentCommittedVersion()
            let rows = BearyDraftStore.completeExportDrafts(forAccount: target.accountId, requireOwnedFile: true)
            let matches = rows?.filter { $0.draftId == target.draftId }
            let exact = matches?.count == 1 ? matches?.first : nil
            let version = BearyDraftStore.currentCommittedVersion()
            DispatchQueue.main.async { [weak self] in
                guard let self, (self.view.window?.windowScene?.delegate as? SceneDelegate)?.ownsHandoffRoute == true,
                      target.isCurrent, self.view.window?.rootViewController === self else { return }
                if BearyAppLockManager.shared.isLocked || self.presentedViewController != nil || self.isComposerPresented() {
                    self.openRouteWhenReady(.handoffDraft(target))
                    return
                }
                if before == version, version == BearyDraftStore.currentCommittedVersion(),
                   let exact, exact.hasContent, !exact.deviceOnly, exact.committedReceipt == nil, !exact.sourcePublished,
                   !BearyPublishCenter.shared.isPublishing(draftId: target.draftId) {
                    self.presentComposer(openingDraft: exact, handoffTarget: target, handoffVersion: version)
                } else if remaining > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                        self?.openHandoffDraft(target, remaining: remaining - 1)
                    }
                } else {
                    self.showToast(message: NSLocalizedString("draftbox.load_failed_title", comment: ""))
                }
            }
        }
    }

    // D12 第一刀：外部打开 .zip／.md（SceneDelegate 分流 file URL）。
    // 直接进现有导入协调器（识别→预览→确认，不开选择器）；冷启动
    // 锁未解、modal／编辑器在栈、或已有导入在途时排队重试，
    // 不强关草稿、不叠页、不静默吞文件。系统只送声明过的类型，
    // 这里不再按扩展名过滤，认不出由导入链照常 toast。
    func handleOpenedFile(url: URL) -> Bool {
        guard url.isFileURL else { return false }
        // 冷启动锁与暖重锁都排队等解锁（与深链同口径）：暖重锁时
        // 直接开导入预览会把页面开在锁屏覆盖层下面。
        if BearyAppLockManager.shared.isLocked
            || presentedViewController != nil
            || isComposerPresented()
            || !BearyDiaryImportCoordinator.startImport(from: self, fileURL: url) {
            // 按到达顺序排队：多选打开的几份文件逐个导入，
            // 不再只留最新一份、把先到的静默删掉。同路径不重复排。
            if !pendingOpenedFileURLs.contains(where: { $0.path == url.path }) {
                pendingOpenedFileURLs.append(url)
            }
            schedulePendingOpenedFileRetry()
        }
        return true
    }

    /// 解锁后／栈空后执行排队打开文件的队首一份；仍被挡时
    /// handleOpenedFile 会把它重新排回队尾，轮询继续等。
    func flushPendingOpenedFile() {
        guard !pendingOpenedFileURLs.isEmpty else { return }
        let url = pendingOpenedFileURLs.removeFirst()
        _ = handleOpenedFile(url: url)
    }

    private func schedulePendingOpenedFileRetry() {
        guard !pendingOpenedFileRetryScheduled else { return }
        pendingOpenedFileRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self else { return }
            self.pendingOpenedFileRetryScheduled = false
            guard !self.pendingOpenedFileURLs.isEmpty else { return }
            if BearyAppLockManager.shared.isLocked
                || self.presentedViewController != nil
                || self.isComposerPresented() {
                self.schedulePendingOpenedFileRetry()
            } else {
                self.flushPendingOpenedFile()
                if !self.pendingOpenedFileURLs.isEmpty {
                    self.schedulePendingOpenedFileRetry()
                }
            }
        }
    }

    /// 深链／通知落点门：App 锁未解（冷启动／暖重锁）先排队、解锁后
    /// 执行（SceneDelegate onEveryUnlock 调 flushPendingDeepLink）。已有 modal 时一律排队等它
    /// 关闭再落点，不无确认收起任意 modal——导入预览／反馈／改资料／
    /// 配对等页的未保存进度不被深链静默丢弃（03 主要 1；编辑器原
    /// 已同款排队，现统一到全部 modal）。FIFO 排队上限 5 条。
    private func enqueuePendingDeepLink(_ route: BearyRoute) {
        pendingDeepLinkRoutes.discardStaleReminderRoutes(owner: BearyLocalNotifications.currentReminderRouteOwner())
        if case .handoffDraft(let target) = route {
            guard target.isCurrent else { return }
            pendingDeepLinkRoutes.append(route, owner: target.routeOwner)
        } else if case .reminderEditor(let intent) = route {
            guard intent.isCurrent else { return }
            pendingDeepLinkRoutes.append(route, owner: intent.routeOwner)
        } else {
            pendingDeepLinkRoutes.append(route)
        }
    }

    private func openRouteWhenReady(_ route: BearyRoute, fromQueue: Bool = false) {
        if case .handoffDraft(let target) = route {
            guard target.isCurrent else { return }
            // A matching already-open document needs no second editor.
            if !BearyAppLockManager.shared.isLocked,
               let current = splitComposerVC ?? presentedComposer(),
               current.satisfiesHandoffTarget(target) { return }
            if isComposerPresented() {
                enqueuePendingDeepLink(route)
                schedulePendingDeepLinkRetry()
                return
            }
        }
        if case .reminderEditor(let intent) = route {
            guard intent.isCurrent else { return }
            if isComposerPresented() {
                enqueuePendingDeepLink(route)
                schedulePendingDeepLinkRetry()
                return
            }
        }
        // 冷启动锁与暖重锁都排队等解锁，不开在锁屏覆盖层下面。
        if BearyAppLockManager.shared.isLocked {
            enqueuePendingDeepLink(route)
            return
        }
        if presentedViewController != nil {
            enqueuePendingDeepLink(route)
            schedulePendingDeepLinkRetry()
            return
        }
        pendingDeepLinkRoutes.discardStaleReminderRoutes(owner: BearyLocalNotifications.currentReminderRouteOwner())
        // A reserved reminder retains its arrival position while the small
        // disk read is running. Do not let a later ready route overtake it.
        if !fromQueue, !pendingDeepLinkRoutes.isEmpty {
            enqueuePendingDeepLink(route)
            flushPendingDeepLink()
            return
        }
        navigator.open(route)
    }

    /// 解锁后／modal 关闭后逐个执行排队的深链落点。尚未证明的每日
    /// 提醒占原FIFO槽，等后台完成触发续接，不循环轮询尚未完成的证明。
    func flushPendingDeepLink() {
        if !BearyAppLockManager.shared.isLocked, let unresolved = pendingUnresolvedHandoff {
            pendingUnresolvedHandoff = nil
            resolveHandoffOwner(draftId: unresolved.id, scope: unresolved.scope, remaining: 16)
        }
        let owner = BearyLocalNotifications.currentReminderRouteOwner()
        pendingDeepLinkRoutes.discardStaleReminderRoutes(owner: owner)
        guard !pendingDeepLinkRoutes.isEmpty, !pendingDeepLinkRoutes.firstIsPending,
              !BearyAppLockManager.shared.isLocked else { return }
        guard presentedViewController == nil else {
            schedulePendingDeepLinkRetry()
            return
        }
        if let next = pendingDeepLinkRoutes.firstReadyRoute, isComposerPresented() {
            switch next {
            case .handoffDraft, .reminderEditor:
                schedulePendingDeepLinkRetry()
                return
            default: break
            }
        }
        let today = BearyDailyReminderProjection.DayScope(now: Date(), calendar: .current)
        guard let route = pendingDeepLinkRoutes.popReady(owner: owner, today: today) else { return }
        openRouteWhenReady(route, fromQueue: true)
        if !pendingDeepLinkRoutes.isEmpty { schedulePendingDeepLinkRetry() }
    }

    private func schedulePendingDeepLinkRetry() {
        guard !pendingDeepLinkRoutes.isEmpty, !pendingDeepLinkRoutes.firstIsPending,
              !pendingDeepLinkRetryScheduled, !BearyAppLockManager.shared.isLocked else { return }
        pendingDeepLinkRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.pendingDeepLinkRetryScheduled = false
            self.flushPendingDeepLink()
        }
    }

    /// 第 25 轮 60：本地通知点按落点（BearyLocalNotifications 的 delegate 回调）。
    /// 账号已在 delegate 侧校验；单篇仍走 gotoEntry 的拉取＋可见性门。
    func openLocalNotificationTarget(_ target: BearyLocalNotifications.NotificationTarget,
                                     expectedReminderOwner: BearyReminderRouteQueue<BearyRoute>.Owner? = nil) {
        switch target {
        case .write:
            guard let intent = BearyReminderDraftIntent.current(),
                  expectedReminderOwner == nil || expectedReminderOwner == intent.routeOwner else { return }
            openRouteWhenReady(.reminderEditor(intent))
        case .dailyReminder:
            // 今天已写就落时间线今日，不再无条件进空白编辑器
            // （排程后在别处写了／锁屏迟点都覆盖）。
            openDailyReminder(expectedOwner: expectedReminderOwner)
        case .entry(let entryId):
            openRouteWhenReady(.entry(entryId))
        case .pastDay(let dayKey):
            openPastDayEntry(dayKey: dayKey)
        case .trash:
            // 回收站通知与深链同口径：暖重锁也排队，不开在覆盖层下。
            if BearyAppLockManager.shared.isLocked {
                enqueuePendingDeepLink(.trash)
            } else if presentedViewController == nil, pendingDeepLinkRoutes.isEmpty {
                presentTrash()
            } else if presentedViewController == nil {
                openRouteWhenReady(.trash)
            } else {
                enqueuePendingDeepLink(.trash)
                schedulePendingDeepLinkRetry()
            }
        }
    }

    /// Reserve the FIFO slot before the read. All file I/O and decoding run
    /// off-main, with no current identity read on the worker queue.
    private func openDailyReminder(expectedOwner: BearyReminderRouteQueue<BearyRoute>.Owner?) {
        let owner = BearyLocalNotifications.currentReminderRouteOwner()
        guard expectedOwner == nil || expectedOwner == owner,
              let intent = BearyReminderDraftIntent.current(), intent.routeOwner == owner,
              let ticket = pendingDeepLinkRoutes.reserve(owner: owner) else { return }
        // Reservation can prune an older stale head; honor an already-ready
        // predecessor rather than make it wait for this new proof.
        if !pendingDeepLinkRoutes.firstIsPending { flushPendingDeepLink() }
        let now = Date()
        let calendar = Calendar.current
        let capturedDay = BearyDailyReminderProjection.DayScope(now: now, calendar: calendar)
        // One maximum wait per ticket. Timeout consumes the same pending slot
        // with the conservative writing route; late disk receipts do nothing.
        DispatchQueue.main.asyncAfter(deadline: .now() + BearyDailyReminderProjection.routeProofTimeout) { [weak self] in
            self?.finishDailyReminder(ticket, written: false, capturedDay: capturedDay, intent: intent)
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let written = BearyDailyReminderProjection.hasWrittenToday(now: now, calendar: calendar) { key in
                BearyDailyReminderProjection.readPrimaryDay(at:
                    BearyEntrySyncStore.dayFileURL(accountId: owner.accountId, dayKey: key))
            }
            DispatchQueue.main.async { [weak self] in
                self?.finishDailyReminder(ticket, written: written, capturedDay: capturedDay, intent: intent)
            }
        }
    }

    private func finishDailyReminder(_ ticket: BearyReminderRouteQueue<BearyRoute>.Ticket,
                                     written: Bool, capturedDay: BearyDailyReminderProjection.DayScope,
                                     intent: BearyReminderDraftIntent) {
        guard UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).flatMap({ $0.windows })
            .contains(where: { $0.rootViewController === self }) else { return }
        let owner = BearyLocalNotifications.currentReminderRouteOwner()
        let today = BearyDailyReminderProjection.DayScope(now: Date(), calendar: .current)
        let positive = intent.isCurrent && written && capturedDay.dayKey != nil && capturedDay == today
        let route: BearyRoute = positive ? .timeline : .reminderEditor(intent)
        let proof: BearyReminderRouteQueue<BearyRoute>.DayProof? = positive
            ? .init(scope: capturedDay, fallback: .reminderEditor(intent)) : nil
        let resolution = pendingDeepLinkRoutes.resolve(ticket, owner: owner, route: route, dayProof: proof)
        // Removing a stale head may release the next valid ordinary route.
        // A proof's duplicate/late receipt never resolves or drains a slot.
        guard resolution != .ignored else { return }
        flushPendingDeepLink()
    }

    /// 那年今日通知落点：带 dayKey 直达往年同日最近一年首篇详情；
    /// 找不到（已删／暗格／上锁）回落回顾页，不丢弃通知承诺。
    private func openPastDayEntry(dayKey: String?) {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let isGuest = SessionManager.shared.currentUser == nil
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let corpus = isGuest
                ? Self.loadGuestBucketEntries(accountId: accountId)
                : (BearyEntrySyncStore.loadAllEntries(accountId: accountId) ?? [])
            let visible = corpus.filter { $0.isContentVisible }
            let anchor = Self.date(fromDayKey: dayKey) ?? Date()
            let entryId = BearyProfilePersonalLogic.thisDayInHistory(
                entries: visible, today: anchor, calendar: BearyBeijingDay.deviceCalendar
            )?.entries.first?.id
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let entryId = entryId, !entryId.isEmpty {
                    self.openRouteWhenReady(.entry(entryId))
                } else {
                    self.openRouteWhenReady(.profile)
                }
            }
        }
    }

    private static func date(fromDayKey dayKey: String?) -> Date? {
        guard let dayKey = dayKey,
              let (year, month, day) = BearyBeijingDay.parseDayKey(dayKey) else { return nil }
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return BearyBeijingDay.deviceCalendar.date(from: comps)
    }

    private static func loadGuestBucketEntries(accountId: Int) -> [Entry] {
        var dayKeys = Set<String>()
        for dir in [BearyEntrySyncStore.accountDir(accountId: accountId),
                    BearyEntrySyncStore.backupDir(accountId: accountId)] {
            guard let dir = dir else { continue }
            let names = FileManager.default.fileNames(in: dir)
            for name in names where name.hasSuffix(".json") {
                let dayKey = name.droppingJSONSuffix
                guard BearyBeijingDay.isDayKey(dayKey) else { continue }
                dayKeys.insert(dayKey)
            }
        }
        return dayKeys.flatMap { BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: $0) ?? [] }
    }
}

/// 同步状态缝线视图（Gemini 手绘缝线规格，2026-12-16 逐项落地）：
/// 最小 36pt 容器永不折叠、大字号随字长高，左线 — 8pt — 状态字 — 8pt — 右线，字两侧
/// 断开。左右线不对称三次贝塞尔（原型 SVG 120×6 换算，X 按宽
/// 等比、Y 起伏保绝对值），圆头；底线 2.0、橙墨 2.2 盖底不露边。
/// 色值全暖纸调（见下方常量，深浅两套），不用系统冷灰/纯红。
/// 缝线裁剪容器：只裁不挡——触摸只命中缝线子视图，其余透传给内容。
private final class BearySyncSeamClipView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// 顶部统一容器栈（同步条槽位／开发者横幅／离线横幅）：只排布
/// 不挡触摸——槽位与栈自身透传，横幅及其按钮照常命中，内容
/// 在槽位下方的滚动手势不受影响。
private final class BearyTopBannerStackView: UIStackView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// 顶部栈和内容共用已落位的高度，不另跑一轮塌高动画。
private final class BearySyncSeamSlotView: UIView {
    var height: CGFloat = 0
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: height)
    }
}

final class BearySyncSeamView: UIView {
    enum Kind { case pull, syncing, synced, pending, failed, stale, offline }

    private var kind: Kind = .pending
    var currentKind: Kind { kind }
    private var foldInk = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window == nil else { return }
        cancelTextMorph()
        setPullMorph(0)
        cancelFold()
        if kind == .synced {
            isHidden = true
            accessibilityElementsHidden = true
            configure(kind: .pending, text: "")
        }
    }

    private func cancelFold() {
        foldInk = false
        leftInk.removeAnimation(forKey: "seamFold")
        rightInk.removeAnimation(forKey: "seamFold")
    }

    @objc private func motionPreferenceChanged(_ notification: Notification) {
        guard UIAccessibility.isReduceMotionEnabled else { return }
        setPullMorph(0)
        cancelFold()
        for ink in [leftInk, rightInk] { ink.removeAnimation(forKey: "inkDraw") }
    }

    /// 收小字形态（Li 2026-12-21）：待同步／失败显一阵后
    /// 去线去衬底只留小字，占位不变。
    private(set) var isCompact = false
    private let label = UILabel()
    /// 衬底渐变：占位区内衬底，字线不叠
    /// 在图片／卡片上（Li 2026-12-16 深色截图：橙线压图、
    /// 「正在同步」被盖住）。BearyColors.bg 上浓下淡，底边向下
    /// 多延一个间距档融进内容，不成一条实色带。
    private let backdrop = CAGradientLayer()
    private let leftBase = CAShapeLayer()
    private let rightBase = CAShapeLayer()
    private let leftInk = CAShapeLayer()
    private let rightInk = CAShapeLayer()
    /// 同步中真实进度填色（0…1，宿主按上传记录真完成率
    /// 驱动）：无待发恒 0 只显文字；完成切已同步填满。
    private(set) var syncProgress: CGFloat = 0
    /// 抽屉推开内容的位移（宿主 applyChromeContentTransforms 驱动）：
    /// 缝线钉内容区顶部随内容走，与按压轻缩合成同一 transform。
    var drawerOffsetX: CGFloat = 0 {
        didSet { applyCombinedTransform() }
    }
    /// 列表离开顶部的距离（宿主 updateSyncSeamScroll 驱动）：
    /// 缝线在内容区最顶端，随日记同速上滑；下拉过顶（负值）
    /// 位置锚定不下移（Li 2026-12-18），只原地形变。与抽屉
    /// X 位移、按压轻缩合成同一 transform。
    var contentScrollDelta: CGFloat = 0 {
        didSet { applyCombinedTransform() }
    }
    /// 下拉过拉形变量：0…1 跟手，驱动同一组件原地形变——
    /// 线变粗、手绘起伏变大、衬底向下延展，整条轻放大 3%
    /// （Li 2026-12-21，合成进 applyCombinedTransform）。
    /// 松手 displayLink 弹簧收回 0，收回期间滚动照常跟内容。
    private var pullMorph: CGFloat = 0
    private var pullMorphLink: CADisplayLink?
    private var pullMorphVelocity: CGFloat = 0
    private var pullMorphLastTime: CFTimeInterval = 0
    /// 换字形变代次：连换字时旧 completion 不把字换回旧文案。
    private var textMorphGeneration = 0

    /// 过拉跟手形变：取消在途收回，直接落形变量。减动效不变形。
    func setPullMorph(_ morph: CGFloat) {
        pullMorphLink?.invalidate()
        pullMorphLink = nil
        pullMorphVelocity = 0
        pullMorph = UIAccessibility.isReduceMotionEnabled ? 0 : min(1, max(0, morph))
        applyPullMorph()
        applyCombinedTransform()
    }

    /// 松手收回：欠阻尼弹簧约 0.3 秒回 0（轻微过冲读作弹
    /// 一下），逐帧改 pullMorph 再落线形，不与滚动位移打架。
    /// 减动效直落。
    func springBackPullMorph() {
        pullMorphLink?.invalidate()
        pullMorphLink = nil
        pullMorphVelocity = 0
        guard pullMorph != 0, !UIAccessibility.isReduceMotionEnabled else {
            pullMorph = 0
            applyPullMorph()
            applyCombinedTransform()
            return
        }
        pullMorphLastTime = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(stepPullMorphSpring))
        link.add(to: .main, forMode: .common)
        pullMorphLink = link
    }

    @objc private func stepPullMorphSpring() {
        let now = CACurrentMediaTime()
        let dt = min(1.0 / 30.0, max(0, now - pullMorphLastTime))
        pullMorphLastTime = now
        // 刚度/阻尼取约 0.3 秒收敛、过冲约一成（形变满格时
        // 过冲不足 0.1 格，读作弹一下不晃）；过冲负值在
        // applyPullMorph 里夹到 0，不反向变形。
        let stiffness: CGFloat = 320
        let damping: CGFloat = 22
        let accel = -stiffness * pullMorph - damping * pullMorphVelocity
        pullMorphVelocity += accel * CGFloat(dt)
        pullMorph += pullMorphVelocity * CGFloat(dt)
        if abs(pullMorph) < 0.005, abs(pullMorphVelocity) < 0.05 {
            pullMorph = 0
            pullMorphVelocity = 0
            pullMorphLink?.invalidate()
            pullMorphLink = nil
        }
        applyPullMorph()
        applyCombinedTransform()
    }

    /// 形变量落到组件自身几何：底线 2.0→2.7、橙墨 2.2→3.1
    /// 变粗，起伏与衬底延展在 layoutSubviews 按同一量算；
    /// 整条放大走 transform（applyCombinedTransform）。
    private func applyPullMorph() {
        let m = min(1, max(0, pullMorph))
        // 关隐式动画：线宽逐帧跟手，不被 CA 默认 0.25 秒拖尾。
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for line in [leftBase, rightBase] { line.lineWidth = 2.0 + 0.7 * m }
        for ink in [leftInk, rightInk] { ink.lineWidth = 2.2 + 0.9 * m }
        CATransaction.commit()
        setNeedsLayout()
    }

    /// 同一组件换字（Li 2026-12-18）：字淡下、原地换字、
    /// 淡回，线色/线型随 configure 同帧切；不生成快照视图。
    /// 连换字只认最后一代，旧 completion 不回滚文案。
    func cancelTextMorph() {
        textMorphGeneration &+= 1
        label.layer.removeAllAnimations()
        label.alpha = 1
        label.transform = .identity
    }

    func morphConfigure(kind: Kind, text: String, showsDot: Bool = false,
                        compact: Bool = false, isCurrent: @escaping () -> Bool) {
        textMorphGeneration += 1
        let generation = textMorphGeneration
        UIView.animate(withDuration: BearySyncSeamTiming.textMorphOut, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.label.alpha = 0.2 },
                       completion: { _ in
                           guard generation == self.textMorphGeneration else { return }
                           guard isCurrent() else {
                               self.cancelTextMorph()
                               return
                           }
                           self.configure(kind: kind, text: text, showsDot: showsDot,
                                          compact: compact, morphing: true)
                           UIView.animate(withDuration: BearySyncSeamTiming.textMorphIn, delay: 0,
                                          options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                               self.label.alpha = 1
                           }
                       })
    }

    private func applyCombinedTransform() {
        // 下拉过顶位置锚定（Li 2026-12-18）：负 delta 不下移，
        // 缝线钉在内容区最顶端原地形变；上滑照常跟内容走。
        // 过拉整条轻放大 3%（Li 2026-12-21）：与线形形变同一
        // 量、同一弹簧收回；减动效时 pullMorph 恒 0 不放大。
        let scale = 1 + 0.03 * min(1, max(0, pullMorph))
        let target = CGAffineTransform(translationX: drawerOffsetX,
                                       y: -max(0, contentScrollDelta))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        transform = target
    }

    // 线段和橙点保留缝线专色，状态小字单独使用文字色。
    private static var baseColor: UIColor { BearyColors.seamBase }
    private static var inkColor: UIColor { BearyColors.seamInk }
    private static var dotColor: UIColor { BearyColors.seamDot }
    private static var failColor: UIColor { BearyColors.seamFail }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        backdrop.locations = [0, 0.72, 1]
        layer.addSublayer(backdrop)
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        // 11pt semibold scaled 跟系统字号（批3 1F）、字距 .02em、单行。
        label.font = BearyDynamicType.syncSeamFont()
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 1
        // 大字号窄屏字宽超容器时截断收尾，不溢出裁剪容器硬切。
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        for line in [leftBase, rightBase] {
            line.fillColor = nil
            line.lineWidth = 2.0
            line.lineCap = .round
            layer.addSublayer(line)
        }
        for ink in [leftInk, rightInk] {
            ink.fillColor = nil
            ink.lineWidth = 2.2
            ink.lineCap = .round
            ink.strokeEnd = 0
            layer.addSublayer(ink)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(motionPreferenceChanged(_:)),
                                                name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
        ])
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 当前是否已是该状态字（同文案重复广播幂等判断）。
    func matches(kind: Kind, text: String, compact: Bool = false) -> Bool {
        self.kind == kind && label.text == text && isCompact == compact
    }

    /// 配置状态：字（待同步带橙点前缀）、线色/
    /// 线型、橙墨填色。返回是否真变了。
    @discardableResult
    func configure(kind: Kind, text: String, showsDot: Bool = false,
                   compact: Bool = false, morphing: Bool = false) -> Bool {
        if !morphing {
            // 直换字作废在途 morph：旧完成回调代次失效不回滚文案，
            // 摘掉在途 opacity 动画并落终值，不让 label 先沉到 0.2 再跳回。
            // morph 完成路径传 morphing:true，alpha 留给随后的淡回动画。
            textMorphGeneration += 1
            BearyMotion.cancelAnimations(on: label, keyPaths: ["opacity"])
            label.alpha = 1
        }
        if self.kind == .synced && kind != .synced { cancelFold() }
        let changed = self.kind != kind || label.text != text || isCompact != compact
        self.kind = kind
        isCompact = compact
        let textColor = kind == .failed ? BearyColors.destructiveText : BearyColors.gray
        let attributed = NSMutableAttributedString()
        if showsDot {
            attributed.append(NSAttributedString(
                string: "● ",
                attributes: [.foregroundColor: Self.dotColor, .kern: 0.22]))
        }
        attributed.append(NSAttributedString(
            string: text,
            attributes: [.foregroundColor: textColor, .kern: 0.22]))
        label.attributedText = attributed
        switch kind {
        case .pull:
            // 下拉中：虚线进度由 setPullDashedProgress 跟手，
            // 橙线恒 0 藏起（圆头在 0 处会留残点），松手切
            // 同步中才按真实进度填。
            setInkStrokeEnd(0)
            break
        case .syncing:
            // 只橙线填色跟上传真完成率（Li 2026-12-21），无虚线
            // 底轨（Li 2026-12-22）；下载计数在文案里跳。
            setInkStrokeEnd(syncProgress)
        case .synced:
            setInkStrokeEnd(1)
        case .pending, .failed, .stale, .offline:
            setInkStrokeEnd(0)
        }
        if kind != .pull {
            // 非下拉态底线只失败态砖红实线满格，其余藏起（见下
            // isHidden）；下拉未满松手／填满松手切过来都复位满格，
            // 不留跟手残段；关隐式动画直落。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            leftBase.strokeEnd = 1
            rightBase.strokeEnd = 1
            CATransaction.commit()
        } else {
            // 进下拉先藏虚线并清零，等 setPullDashedProgress 按
            // 当前行程落位，免上一态满格残段闪现整条虚线。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            leftBase.strokeEnd = 0
            rightBase.strokeEnd = 0
            CATransaction.commit()
        }
        // 久未同步／无网络只留小字（Li 2026-12-19），待同步／
        // 失败收小字同形（Li 2026-12-21）：线与衬底全藏。
        let textOnly = kind == .stale || kind == .offline || compact
        // 虚线只在下拉时渐填（Li 2026-12-22）：底线仅下拉
        // （setPullDashedProgress 按行程显隐）与失败砖红实线
        // 露面；待同步／同步中／已同步无底线，橙线下拉藏起、
        // 松手后才显真实进度。
        leftBase.isHidden = textOnly || kind != .failed
        rightBase.isHidden = textOnly || kind != .failed
        leftInk.isHidden = textOnly || kind == .pull
        rightInk.isHidden = textOnly || kind == .pull
        backdrop.isHidden = textOnly
        refreshLineColors()
        setNeedsLayout()
        return changed
    }

    private func setInkStrokeEnd(_ value: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftInk.strokeEnd = value
        rightInk.strokeEnd = value
        CATransaction.commit()
        leftInk.removeAnimation(forKey: "inkDraw")
        rightInk.removeAnimation(forKey: "inkDraw")
    }

    /// 下拉进度：虚线 strokeEnd 直接跟手（0…1，两边往中间
    /// 填），橙线保持 0；填满松手切同步中后橙线才按真实
    /// 进度填（Li 2026-12-21）。进度 0 时虚线藏起，免圆头
    /// 残点；跟手关隐式动画，不拖尾。
    func setPullDashedProgress(_ progress: CGFloat) {
        // 迟到的下拉回调不复活虚线：已切非下拉态直接忽略，
        // 不冲掉同步中真实进度（Li 2026-12-22 虚线只归下拉）。
        guard kind == .pull, !isCompact else { return }
        leftInk.removeAnimation(forKey: "inkDraw")
        rightInk.removeAnimation(forKey: "inkDraw")
        let value = min(1, max(0, progress))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftBase.strokeEnd = value
        rightBase.strokeEnd = value
        leftBase.isHidden = value <= 0
        rightBase.isHidden = value <= 0
        leftInk.strokeEnd = 0
        rightInk.strokeEnd = 0
        CATransaction.commit()
    }

    /// 同步中真实进度填色：宿主按上传记录真完成率喂进来，
    /// 橙墨平滑推进（新待发登记可回退，如实）；不在同步中
    /// 态只记值，configure 切同步中时落位。减动效直落。
    func setSyncProgress(_ fraction: CGFloat) {
        syncProgress = min(1, max(0, fraction))
        guard kind == .syncing else { return }
        let current = leftInk.presentation()?.strokeEnd ?? leftInk.strokeEnd
        setInkStrokeEnd(syncProgress)
        guard UIView.areAnimationsEnabled, !UIAccessibility.isReduceMotionEnabled,
              syncProgress > 0, current != syncProgress else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = current
        draw.toValue = syncProgress
        draw.duration = BearySyncSeamTiming.inkProgress
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        leftInk.add(draw, forKey: "inkDraw")
        rightInk.add(draw, forKey: "inkDraw")
    }

    /// 待同步计数变化时字（含橙点）轻弹一次（放大回弹）。
    func bounceLabel() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: BearySyncSeamTiming.labelBounceHalf, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction],
                       animations: { self.label.transform = CGAffineTransform(scaleX: 1.12, y: 1.12) },
                       completion: { _ in
                           UIView.animate(withDuration: BearySyncSeamTiming.labelBounceHalf, delay: 0,
                                          options: [.curveEaseIn, .allowUserInteraction]) {
                               self.label.transform = .identity
                           }
                       })
    }

    /// Presentation only. No live caller until the engine can attest a whole round.
    /// The isolated renderer fixture supplies the transition, never a sync event.
    func finishInkAnimation(completion: () -> Void) {
        guard kind == .syncing, !isHidden, alpha > 0, !bounds.isEmpty,
              contentScrollDelta < bounds.height else { return }
        foldInk = UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled
        setInkStrokeEnd(1)
        completion()
        if kind != .synced {
            cancelFold()
            if kind == .syncing { setInkStrokeEnd(syncProgress) }
        }
        layoutIfNeeded()
    }

    /// 轻抖一次（±3pt，keyTimes 0/.25/.75/1 easeInOut）：
    /// 失败首次出现；减动效不抖。
    func shake() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0.0, -3.0, 3.0, 0.0]
        anim.keyTimes = [0.0, 0.25, 0.75, 1.0]
        anim.duration = BearySyncSeamTiming.shake
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // additive：叠在抽屉位移上抖，不把缝线拽回原位。
        anim.isAdditive = true
        layer.add(anim, forKey: "seamShake")
    }

    private func refreshBackdropColors() {
        let bg = BearyColors.bg.resolvedColor(with: traitCollection)
        backdrop.colors = [
            bg.withAlphaComponent(0.94).cgColor,
            bg.withAlphaComponent(0.82).cgColor,
            bg.withAlphaComponent(0).cgColor,
        ]
    }

    private func refreshLineColors() {
        // CGColor 不随外观自动切换，按当前 trait 解析后赋值；
        // traitCollectionDidChange 时重调。
        let trait = traitCollection
        let base = (kind == .failed ? Self.failColor : Self.baseColor).resolvedColor(with: trait)
        leftBase.strokeColor = base.cgColor
        rightBase.strokeColor = base.cgColor
        let dashed = kind == .pull
        leftBase.lineDashPattern = dashed ? [5, 5] : nil
        rightBase.lineDashPattern = dashed ? [5, 5] : nil
        let ink = Self.inkColor.resolvedColor(with: trait)
        leftInk.strokeColor = ink.cgColor
        rightInk.strokeColor = ink.cgColor
    }

    /// 实际高随字号长：字行高＋上下各一档 sm 留白，最小
    /// syncSeamMinHeight（默认字号下仍为 36，定版不变）；AX
    /// 大字号下容器与字一起长，线在新中线重画不压字。
    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric,
               height: max(BearyChromeMetrics.syncSeamMinHeight,
                           ceil(label.font.lineHeight) + BearySpace.sm * 2))
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory
            != previousTraitCollection?.preferredContentSizeCategory {
            // 字号档变化：label 字已自动缩放，高与线形按新字重算；
            // 占位顶距由宿主布局拍 applyHeaderTopInsets 同步。
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            refreshLineColors()
            refreshBackdropColors()
            // 字色在 attributedText 里烘的动态色随 trait 自动解析，
            // 无须重设；线层 CGColor 已在上方刷新。
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        var backdropFrame = bounds.insetBy(dx: -BearySpace.lg, dy: 0)
        // 过拉形变：衬底随形变量多延展一截，帧本身不动。
        backdropFrame.size.height += BearySpace.md + BearySpace.sm * min(1, max(0, pullMorph))
        backdrop.frame = backdropFrame
        refreshBackdropColors()
        // 字两侧各断开 8pt；线宽随字宽弹性等分。
        let textWidth = label.intrinsicContentSize.width
        let gap: CGFloat = 8
        let leftWidth = max(0, bounds.midX - textWidth / 2 - gap)
        let rightX = bounds.midX + textWidth / 2 + gap
        let rightWidth = max(0, bounds.maxX - rightX)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let resized = kind == .synced && leftInk.bounds.size != bounds.size
        for line in [leftBase, leftInk] { line.frame = bounds }
        for line in [rightBase, rightInk] { line.frame = bounds }
        // 过拉形变：手绘起伏随形变量放大，线在原地变活泼，
        // 组件位置与尺寸不变。
        let amplitude = 1 + 0.6 * min(1, max(0, pullMorph))
        leftBase.path = Self.leftPath(width: leftWidth, midY: bounds.midY, amplitude: amplitude).cgPath
        let done = kind == .synced
        let fits = leftWidth >= 16 && bounds.height >= 14
        if done && (!fits || resized) {
            leftInk.removeAnimation(forKey: "seamFold")
            rightInk.removeAnimation(forKey: "seamFold")
        }
        leftInk.path = done ? (fits ? Self.checkPath(end: leftWidth - 2, midY: bounds.midY) : nil) : leftBase.path
        // 右虚线与右橙线同路同向（右外侧往中间）：下拉虚线
        // strokeEnd 跟手时左右对称往中间填，松手橙线沿同一
        // 条轨推进，不错位。
        rightBase.path = Self.rightInkPath(width: rightWidth, midY: bounds.midY, originX: rightX, amplitude: amplitude).cgPath
        rightInk.path = rightBase.path
        if done || rightInk.strokeStart != 0 {
            rightInk.strokeStart = done ? 1 : 0
            rightInk.lineCap = done ? .butt : .round
        }
        if done && foldInk && fits && UIView.areAnimationsEnabled && !UIAccessibility.isReduceMotionEnabled {
            // Both left paths have exactly two cubic segments, so Core Animation
            // interpolates the existing stroke without a display link or snapshot.
            let fold = CABasicAnimation(keyPath: "path")
            fold.fromValue = leftBase.path
            fold.toValue = leftInk.path
            fold.duration = BearySyncSeamTiming.inkFold
            fold.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            leftInk.add(fold, forKey: "seamFold")
            let retract = CABasicAnimation(keyPath: "strokeStart")
            retract.fromValue = 0
            retract.toValue = 1
            retract.duration = fold.duration
            retract.timingFunction = fold.timingFunction
            rightInk.add(retract, forKey: "seamFold")
        }
        if done { foldInk = false }
        CATransaction.commit()
    }

    private static func checkPath(end x: CGFloat, midY y: CGFloat) -> CGPath {
        let p = UIBezierPath()
        p.move(to: CGPoint(x: x - 12, y: y))
        p.addCurve(to: CGPoint(x: x - 8, y: y + 4),
                   controlPoint1: CGPoint(x: x - 11, y: y + 1),
                   controlPoint2: CGPoint(x: x - 9, y: y + 3))
        p.addCurve(to: CGPoint(x: x, y: y - 5),
                   controlPoint1: CGPoint(x: x - 6, y: y + 2),
                   controlPoint2: CGPoint(x: x - 2, y: y - 3))
        return p.cgPath
    }

    // 原型 SVG viewBox 120×6 换算：X 按线宽等比，Y 起伏保绝对值。
    private static func leftPath(width w: CGFloat, midY: CGFloat, amplitude: CGFloat = 1) -> UIBezierPath {
        let p = UIBezierPath()
        guard w > 4 else { return p }
        let x: (CGFloat) -> CGFloat = { ($0 / 120.0) * w }
        let y: (CGFloat) -> CGFloat = { midY + ($0 - 3.0) * amplitude }
        p.move(to: CGPoint(x: x(1), y: y(3.4)))
        p.addCurve(to: CGPoint(x: x(90), y: y(2.8)),
                   controlPoint1: CGPoint(x: x(30), y: y(2.2)),
                   controlPoint2: CGPoint(x: x(60), y: y(4.4)))
        p.addCurve(to: CGPoint(x: x(119), y: y(3.0)),
                   controlPoint1: CGPoint(x: x(120), y: y(1.2)),
                   controlPoint2: CGPoint(x: x(115), y: y(3.6)))
        return p
    }

    /// 右段方向（起点右外侧、终点中间），虚线与橙线共用：
    /// strokeEnd 0→1 即从右往中间画，与左段对称。
    private static func rightInkPath(width w: CGFloat, midY: CGFloat, originX: CGFloat, amplitude: CGFloat = 1) -> UIBezierPath {
        let p = UIBezierPath()
        guard w > 4 else { return p }
        let x: (CGFloat) -> CGFloat = { originX + ($0 / 120.0) * w }
        let y: (CGFloat) -> CGFloat = { midY + ($0 - 3.0) * amplitude }
        p.move(to: CGPoint(x: x(119), y: y(3.4)))
        p.addCurve(to: CGPoint(x: x(1), y: y(3.0)),
                   controlPoint1: CGPoint(x: x(85), y: y(2.6)),
                   controlPoint2: CGPoint(x: x(45), y: y(4.4)))
        return p
    }
}
