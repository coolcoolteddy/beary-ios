import UIKit

// audit batch3 H: chrome geometry single source (unchanged values)
enum BearyChromeMetrics {
    static let bottomBarWidth: CGFloat = 252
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
    /// 同步缝线覆盖浮层高（Li 2026-12-18 覆盖式：不占位、不推列表）。
    static let syncSeamHeight: CGFloat = 36
    static let topIconButtonSize: CGFloat = 40
}

/// 滚动收栏方向跟踪（Li 2026-12-13 定：上滑收起顶栏、底栏与悬浮 +，
/// 下滑恢复；覆盖此前「下滑藏栏已拆除、栏常驻」口径）。
/// 锚点累积防抖：上滑累积过阈值且已离开顶部一段才藏，下滑累积过
/// 较小阈值即恢复（回程更跟手），近顶恒恢复；方向反转重置锚点，
/// 小幅来回不反复翻转。返回 true=藏、false=显、nil=不变。
struct BearyChromeScrollTracker {
    private var anchor: CGFloat?
    private var lastOffset: CGFloat?
    /// 本跟踪器已发出的藏显态，只在翻转时返回，避免每帧重启动画。
    private var isHidden = false

    mutating func reset() {
        anchor = nil
        lastOffset = nil
        isHidden = false
    }

    /// userScrolling=false（程序化跳位/布局纠正）只认近顶恢复，
    /// 不按方向藏显，免得切日/回顶动画误藏。
    mutating func update(offsetY: CGFloat, topInset: CGFloat,
                         userScrolling: Bool) -> Bool? {
        defer { lastOffset = offsetY }
        if offsetY <= -topInset + 1 { // beary-lint: allow
            anchor = offsetY
            if isHidden {
                isHidden = false
                return false
            }
            return nil
        }
        guard userScrolling else {
            anchor = offsetY
            return nil
        }
        guard let last = lastOffset, let start = anchor else {
            anchor = offsetY
            return nil
        }
        // 方向反转：锚点移到反转点，累积重新起算。
        if (offsetY - last) * (last - start) < 0 {
            anchor = last
        }
        let travelled = offsetY - (anchor ?? offsetY)
        if !isHidden, travelled > BearySpace.xxl, offsetY > -topInset + 80 {
            anchor = offsetY
            isHidden = true
            return true
        }
        if isHidden, travelled < -BearySpace.md {
            anchor = offsetY
            isHidden = false
            return false
        }
        return nil
    }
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
    /// 映射：IconSearch→icon_search、emote_wish→emote_wish（官方手绘包，无小写 icon_* 同名资产）、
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

    /// 回前台／跨天刷新顶栏 logo 戴帽态（开发者开关切换、跨到
    /// 12 月 24 日都不用重进 App）：图与按钮高一起换。
    @objc func refreshTopLogoChristmas() {
        guard let logo = topLogoButton else { return }
        logo.setImage(UIImage(named: BearyAssets.logoHorizontal), for: .normal)
        let height: CGFloat = BearyChristmasHat.isChristmasPeriod ? 34.7 : 28
        logo.constraints.first { $0.firstAttribute == .height }?.constant = height
    }

    func buildChrome() {
        // ---- 顶栏：整宽实色，logo 行 60pt 贴安全区下方（首页切换行已随广场页删除，
        // 顶栏总高 = 安全区顶 + 60）。
        // 首页顶栏同色（Li 2026-12-13 定）：底色与时间线页面同一 bg 实色
        // （浅色纯白／深色 #0B0B0D），不再走玻璃材质（bg 52% tint 的玻璃
        // 显灰、与页面颜色不一样）；下方阴影已去掉（2026-12-15 Li 定，
        // 节日飘落从顶栏底部出来、光整幅洒下，不被阴影切开）。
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
        let topHeight = top.heightAnchor.constraint(equalToConstant: 60)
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
        // R9-A：logo 图-only、高仅 28（宽 79 已超 44，只扩竖向）：换 Hit44 后
        // 热区竖向扩到 44（上下各 8pt），仍落在 60 高顶栏栈内、不被裁剪；
        // 右侧为弹性 spacer，无邻钮重叠；视觉帧 79×28 不动。
        let logo = BearyHit44Button(type: .custom)
        logo.setImage(UIImage(named: BearyAssets.logoHorizontal), for: .normal)
        logo.imageView?.contentMode = .scaleAspectFit
        logo.addTarget(self, action: #selector(didTapLogo), for: .touchUpInside)
        logo.bearyAddPressFeedback()
        logo.accessibilityLabel = NSLocalizedString("topbar.home_accessibility", comment: "")
        logo.translatesAutoresizingMaskIntoConstraints = false
        topLogoButton = logo
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTopLogoChristmas), name: UIApplication.willEnterForegroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshTopLogoChristmas), name: UIApplication.significantTimeChangeNotification, object: nil)
        // 圣诞戴帽版画布更高（620×272，熊字与普通版同比例、帽子
        // 往上溢出留白）：按钮高按画布比例给足，aspectFit 才不会
        // 把熊字整体缩小（2026-12-17 Li 定）。60 高顶栏栈居中，
        // 34.7 仍在栏内。
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 79),
            logo.heightAnchor.constraint(equalToConstant: BearyChristmasHat.isChristmasPeriod ? 34.7 : 28),
        ])
        // 时间线抽屉入口（2026-12-07 Li 定做空壳子）：顶栏 logo 左侧菜单钮，与左边缘
        // 右滑双入口。图标走新画的纯三横线 icon_menu（2026-12-08 Li 定，2pt）。
        // 三条杠与搜索 tint 走 gray（gray，浅 #666／深自适应，2026-12-08 Li 定）；
        // 许愿墙星星仍走深橙，不动。只在时间线页显示（见 updateTabSelection）。
        let drawerMenu = makeTopIconButton(imageName: "icon_menu", officialFallback: "icon_menu", tint: gray, action: #selector(didTapDrawerMenu))
        drawerMenu.accessibilityLabel = NSLocalizedString("timeline.drawer.menu", comment: "")
        drawerMenuButton = drawerMenu
        // 栏内按钮：顶栏登录 pill，玻璃范围 Token 允许（栏内），点亮橙色与功能不动。
        let login = BearyGlassButton(type: .custom)
        login.glassTint = BearyColors.ink
        login.setTitle(NSLocalizedString("login.email.login", comment: ""), for: .normal)
        // 网页登录 pill：14 semibold，走 buttonCompactFont，跟随系统字号缩放（L7/N4）。
        login.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        login.titleLabel?.adjustsFontForContentSizeCategory = true
        login.titleLabel?.numberOfLines = 1
        login.titleLabel?.lineBreakMode = .byTruncatingTail
        login.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        login.setTitleColor(BearyColors.bg, for: .normal)
        login.backgroundColor = .clear
        login.layer.cornerRadius = BearyCorners.single
        login.addTarget(self, action: #selector(didTapLogin), for: .touchUpInside)
        login.bearyAddPressFeedback()
        login.translatesAutoresizingMaskIntoConstraints = false
        login.sizeToFit()
        // 高度扫查：登录 pill 与同行许愿墙／搜索图标钮（makeTopIconButton，40×40）
        // 同处 actionsStack，旧 32 比邻钮矮 8pt、一边高一边矮；改 40 与邻钮等高
        //（个人页头行编辑 pill／齿轮钮同为 40 的同款口径）；字号／圆角／宽度不动。
        // 宽下限降 defaultHigh：窄屏／大字号时胶囊可收窄、文字截断，不挤 logo 与搜索钮。
        let loginMinWidth = login.widthAnchor.constraint(greaterThanOrEqualToConstant: login.bounds.width + 30)
        loginMinWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            login.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
            loginMinWidth,
        ])
        loginButton = login
        let search = makeTopIconButton(imageName: "IconSearch", officialFallback: "icon_search", tint: gray, action: #selector(didTapSearch))
        search.accessibilityLabel = NSLocalizedString("search.placeholder.diary_or_user", comment: "")
        searchButton = search
        // 2026-11-03（Li 定）：首页顶栏铃铛已去除，消息入口只剩底栏消息段；
        // 顶栏右钮剩登录／搜索两钮，trailing 锚不变、两钮自动右移贴右边缘。
        let spacer = UIView()
        // 顶栏钮间距 8（规范 §3）：右侧登录／搜索两钮另建 8pt 水平栈；
        // logo 与操作组之间只留弹性 spacer 吸宽，不再按屏宽改写整条栈间距。
        // 320pt 宽核算：安全区内宽 288，固定项 logo 79＋登录约 60＋搜索 40
        // ＝约 179，组内一档 8pt，合计约 187 ≤ 288，spacer 吸约 101，不溢出。
        let actionsStack = UIStackView(arrangedSubviews: [login, search])
        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = BearySpace.sm
        topActionsStack = actionsStack
        let topStack = UIStackView(arrangedSubviews: [drawerMenu, logo, spacer, actionsStack])
        topStack.setCustomSpacing(BearySpace.sm, after: drawerMenu)
        topStack.axis = .horizontal
        topStack.alignment = .center
        topStack.spacing = 0
        topStack.translatesAutoresizingMaskIntoConstraints = false
        top.contentView.addSubview(topStack)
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
            topStack.heightAnchor.constraint(equalToConstant: 60),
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
            tabBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.tightGap + BearyChromeMetrics.bottomBarCapsuleInset),
            tabBar.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.bottomBarWidth),
            tabBar.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.bottomBarHeight),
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
        let fabEdgeTrailing = fab.trailingAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg)
        // 列右缘 = 屏心 + 600 列半宽，留既有边距 BearySpace.lg 后即
        // 卡片右缘，与窄屏贴边留 16 同一视觉对齐。
        let fabColumnTrailing = fab.trailingAnchor.constraint(
            equalTo: view.centerXAnchor, constant: 600 / 2 - BearySpace.lg)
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
        NSLayoutConstraint.activate([
            // 锚胶囊顶（框顶＋内缩）上方 lg，与分段器时代一致。
            fab.bottomAnchor.constraint(equalTo: tabBar.topAnchor, constant: BearyChromeMetrics.bottomBarCapsuleInset - BearySpace.lg),
            fab.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.fabSize),
            fab.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.fabSize),
        ])
        // 圣诞积雪（2026-12-16 Li 定，2026-12-19 改实时计算）：
        // 雪堆贴底栏外框顶一层薄雪（Li 2026-12-19 定在外面那个
        // 框上）、悬浮＋顶雪贴圆顶弧；初始 alpha 0 随
        // setBarsVisible 翻转，不挡触摸，节日期间判定在积雪层
        // 内。topOffset 把雪底锚到胶囊顶（框顶＋内缩）下 2，
        // 雪峰约 12 不对称、两端顺弧收尖（Li 2026-12-20 预览
        // 批准；旧高 26/overlap 21 把雪压成细线、两端垂线）。
        let tabSnow = BearyChristmasSnowCapView.install(on: tabBar, in: view, height: 36, overlap: 18, horizontalInset: BearyChromeMetrics.bottomBarSnowInset, topOffset: BearyChromeMetrics.bottomBarCapsuleInset + 2, style: .capsule)
        // 雪宽 64、底边弧覆盖 ±68° 两端收到钮肩，帽峰约 10
        // 贴圆顶（Li 2026-12-20 预览批准）；弧形由钮径现算。
        // 按下形变由积雪层挂 fab 触摸事件自己演（玻璃胀幅真机对）。
        let fabSnow = BearyChristmasSnowCapView.install(on: fab, in: view, height: 30, overlap: 14, style: .fab, fixedWidth: 64, targetDiameter: BearyChromeMetrics.fabSize)
        tabSnow.alpha = 0
        fabSnow.alpha = 0
        christmasSnowCaps = [tabSnow, fabSnow]
        // 同步状态缝线（Li 2026-12-14 定 Gemini 手绘缝线版）：顶栏下方
        // 手绘横线嵌状态字，慢同步／待同步／失败才浮现，见 buildSyncSeam。
        buildSyncSeam()
        // 开发者模式横幅（2026-11-08 新增）：36pt 橙条，平时隐藏；见 buildDevBanner。
        buildDevBanner()
        // P0-3：离线横幅与开发者横幅同挂点，见 buildOfflineBanner。
        buildOfflineBanner()
        // 两栏分界线（2026-12-18）：贴左栏右缘通高 1pt divider，
        // 不拦截触摸。显隐（2026-12-20 分栏收口）：分栏且右栏
        // 有内嵌内容且抽屉关着才显，见 refreshSplitDivider；
        // 首建右栏无内容，先藏。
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

    /// 建缝线：内容区最顶端覆盖浮层（Li 2026-12-18 定，覆盖
    /// 12-17 不恒占推挤口径）——顶边贴顶栏底边，浮在内容上方，
    /// 时间线顶距不为缝线预留、显隐不推列表（无布局跳动）；
    /// 左右各留 16pt 与内容列对齐，热区高 36pt 以线为中心，
    /// 可读性靠缝线自带 bg 渐变衬底（见 BearySyncSeamView）。
    /// 随日记滚动：位移由 updateSyncSeamScroll 按列表偏移驱动，
    /// 上滑跟着内容走、滑到顶栏下被顶栏盖住；下拉过顶时位置
    /// 锚定在内容区最顶端不跟手指走（Li 2026-12-18：同一个
    /// 组件原地变，不变位置）。
    /// 首帧藏，状态广播／登录态确认后再按快照显隐，免冷启动闪现。
    func buildSyncSeam() {
        let seam = BearySyncSeamView()
        seam.isHidden = true
        seam.alpha = 0
        seam.isUserInteractionEnabled = false
        seam.accessibilityElementsHidden = true
        seam.translatesAutoresizingMaskIntoConstraints = false
        seam.addTarget(self, action: #selector(didTapSyncSeam), for: .touchUpInside)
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
        NSLayoutConstraint.activate([
            clip.topAnchor.constraint(equalTo: topGlass.bottomAnchor),
            clip.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            clip.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.syncSeamHeight + 160),
            seam.topAnchor.constraint(equalTo: clip.topAnchor),
            seam.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            seam.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.syncSeamHeight),
        ])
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

    /// 缝线随内容滚动（Li 2026-12-16 定，12-18 改下拉锚定）：
    /// delta 为列表离开顶部的距离（contentOffset.y +
    /// contentInset.top，顶部为 0、下拉为负），上滑缝线同量上移
    /// 与日记同速，下拉过顶缝线锚定原位只原地形变（橙墨填充／
    /// 过拉线形），不变位置；滑出内容区
    /// 顶端（delta ≥ 缝线高）后关触摸与读屏，不留屏外热区，
    /// 滑回顶端自动恢复（只认展示目标态＋顶栏显隐）。
    func updateSyncSeamScroll(delta: CGFloat) {
        guard let seam = syncSeamView else { return }
        // 覆盖式不占位：顶距不随显隐变，delta 即缝线位移，无补偿。
        seam.contentScrollDelta = delta
        let onContentTop = delta < BearyChromeMetrics.syncSeamHeight
        seam.isUserInteractionEnabled = syncSeamWantsVisible && headerVisible && onContentTop
        seam.accessibilityElementsHidden = !(syncSeamWantsVisible && headerVisible && onContentTop)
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
    private var syncSeamEnabled: Bool {
        BearyCloudKitSync.isEnabled || BearyLANSyncEnabled.isEnabled
    }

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
    /// 「当前无网络」，不加线、不加胶囊（渲染同久未同步小字，
    /// kind 独立以便点按只重检网络）；纯本地不显，局域网路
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

    /// 缝线显隐状态机（Gemini 规格）：已同步／纯本地不显示
    /// （游客同口径：仅纯本地路且无失败／待同步时藏）；同步中先
    /// 等 2.5 秒，慢同步才浮现「同步中…」（局域网轮次除外，
    /// 返回时间线当场显，见 .syncing 分支），快
    /// 同步全程不冒线、完成也不闪「已同步」；浮现过才在完成时
    /// 画满橙墨显「已同步」停 0.9 秒淡出；
    /// 待同步（已定真实同步路却还没同步成功）灰虚线常驻；
    /// 失败砖红实线常驻。无网络时代替待同步／久未同步只留
    /// 灰字「当前无网络」（Li 2026-12-19），联网恢复自动退回。
    /// 待同步／失败点按直接立即同步（Li
    /// 2026-12-16 定，不再跳同步设置页）；冲突副本入口仍只在
    /// 同步页（设置里进）。
    func refreshSyncSeam() {
        // 下拉进行中缝线归手势（「下拉同步／松手同步」），状态机
        // 广播不抢字；松手清 pullActive 后再刷，状态如实接管。
        guard !syncSeamPullActive, let seam = syncSeamView else { return }
        guard syncSeamEnabled else {
            cancelSyncSeamDelay()
            clearSyncSeamWaitingNetwork()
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
            clearSyncSeamWaitingNetwork()
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            hideSyncSeam(seam)
            return
        }
        switch sync.displaySyncState {
        case .syncing:
            clearSyncSeamWaitingNetwork()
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
            // 待同步虚线本就显示时网络恢复开同步：原地切同步中，
            // 不先藏等 2.5 秒（Gemini 状态机边界 3）。
            if syncSeamWantsVisible, seam.currentKind == .pending || seam.currentKind == .stale
                || seam.currentKind == .offline {
                syncSeamShownSyncing = true
            }
            // 局域网轮次接进同一条同步条（Li 2026-12-19）：用户在
            // 局域网页点了同步再返回时间线，进度当场在条上看，
            // 不等慢同步 2.5 秒阈值；字与线形仍走现行同步中态，
            // 完成走下面已同步停留、失败走失败态，不另造组件。
            if sync.currentRoadKind == .lan {
                cancelSyncSeamDelay()
                syncSeamShownSyncing = true
            }
            if syncSeamShownSyncing {
                showSyncSeam(seam, kind: .syncing, text: sync.displaySyncState.displayText)
            } else if syncSeamDelayWork == nil {
                let work = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.syncSeamDelayWork = nil
                    guard BearyEntrySync.shared.displaySyncState == .syncing,
                          let seam = self.syncSeamView else { return }
                    self.syncSeamShownSyncing = true
                    self.showSyncSeam(seam, kind: .syncing, text: BearySyncState.syncing.displayText)
                }
                syncSeamDelayWork = work
                // 冷却期（流程规格）：可见同步刚淡出 3 秒内又触发，
                // 静默阈值延长到 5 秒，免得缝线反复冒头。
                let cooling = (syncSeamCooldownUntil ?? .distantPast) > Date()
                DispatchQueue.main.asyncAfter(deadline: .now() + (cooling ? 5.0 : 2.5), execute: work)
            }
        case .synced:
            clearSyncSeamWaitingNetwork()
            cancelSyncSeamDelay()
            if syncSeamShownSyncing {
                syncSeamShownSyncing = false
                // 主动下拉真同步完成 selection 一次（标记消费即清，自动同步
                // 未置标记不震）；finishPullSyncSeam 已消费时此处无标记不叠震。
                if syncSeamManualPullHapticPending {
                    syncSeamManualPullHapticPending = false
                    BearyHaptics.selection()
                }
                // 最短显示（流程规格）：「同步中…」至少展示 800ms，
                // 2.6 秒完成也不立刻闪变成「已同步」；满后橙墨没
                // 画满再 .35 秒补满，足额停留 0.9 秒淡出。
                let shownFor = syncSeamSyncingVisibleSince.map { Date().timeIntervalSince($0) } ?? 1
                let minShowWait = max(0, 0.8 - shownFor)
                DispatchQueue.main.asyncAfter(deadline: .now() + minShowWait) { [weak self] in
                    guard let self, let seam = self.syncSeamView,
                          BearyEntrySync.shared.displaySyncState == .synced else { return }
                    seam.finishInkAnimation { [weak self] in
                    guard let self, let seam = self.syncSeamView,
                          BearyEntrySync.shared.displaySyncState == .synced else { return }
                    self.showSyncSeam(seam, kind: .synced,
                                      text: BearySyncState.synced.displayText)
                    let linger = DispatchWorkItem { [weak self] in
                        guard let self, let seam = self.syncSeamView else { return }
                        self.syncSeamLingerWork = nil
                        guard BearyEntrySync.shared.displaySyncState == .synced else { return }
                        self.refreshSyncSeam()
                    }
                    self.syncSeamLingerWork = linger
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: linger)
                    }
                }
            } else if sync.currentRoadKind != .local, syncSeamPendingCount > 0 {
                // 有待同步就显示（2026-12-19 精简：未同步提示
                // 不再给关；同步成功过一次后新写的也显）。
                // 无网络时只留「当前无网络」灰字（Li 2026-12-19）。
                if syncSeamOffline {
                    showSyncSeamOffline(seam)
                } else {
                    showSyncSeam(seam, kind: .pending,
                                 text: String(format: NSLocalizedString("settings.sync_seam.pending_count", comment: ""), syncSeamPendingCount))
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
            clearSyncSeamWaitingNetwork()
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            showSyncSeam(seam, kind: .failed,
                         text: NSLocalizedString("settings.sync_seam.failed_retry", comment: ""))
        case .usingLocal:
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            // 非纯本地路落到待同步终态不算真完成，清标记；纯本地终态留给
            // finishPullSyncSeam 消费（下拉刷新本身已完成）。
            if sync.currentRoadKind != .local {
                syncSeamManualPullHapticPending = false
                if syncSeamOffline {
                    clearSyncSeamWaitingNetwork()
                    showSyncSeamOffline(seam)
                    refreshSyncSeamPendingCount()
                    return
                }
                if !syncSeamShowsWaitingNetwork, syncSeamPendingCount == 0,
                   let stale = staleSyncSeamText() {
                    showSyncSeam(seam, kind: .stale, text: stale)
                    refreshSyncSeamPendingCount()
                    return
                }
                let text = syncSeamShowsWaitingNetwork
                    ? NSLocalizedString("settings.sync_seam.waiting_network", comment: "")
                    : syncSeamPendingCount > 0
                    ? String(format: NSLocalizedString("settings.sync_seam.pending_count", comment: ""), syncSeamPendingCount)
                    : NSLocalizedString("settings.sync_seam.pending", comment: "")
                showSyncSeam(seam, kind: .pending, text: text,
                             showsDot: !syncSeamShowsWaitingNetwork)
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
        let accountId = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = BearySyncOutbox.load(accountId: accountId)
                .filter { $0.op == .save }.count
            DispatchQueue.main.async {
                guard let self, self.syncSeamPendingCount != count else { return }
                let hadCount = self.syncSeamPendingCount > 0
                self.syncSeamPendingCount = count
                self.refreshSyncSeam()
                // 计数涨落橙点轻弹（流程规格 150ms），首显不弹。
                if hadCount, self.syncSeamWantsVisible,
                   self.syncSeamView?.currentKind == .pending {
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

    /// 显示缝线：显式目标态先落（syncSeamWantsVisible），触摸/
    /// 读屏只认目标态＋顶栏显隐，不认动画中途 alpha。已在展示
    /// 且文案未变时幂等不重播；状态切换同一组件原地过渡
    /// （Li 2026-12-18：不走整视图快照交叉淡化，字在组件内
    /// 淡下换字再淡回、线色同帧切），显隐淡入淡出 0.25
    /// easeInOut。顶栏收起时目标态仍为展示、alpha 0 且不可点，
    /// 顶栏恢复时由 setHeaderVisible 按目标态淡回。
    private func showSyncSeam(_ seam: BearySyncSeamView, kind: BearySyncSeamView.Kind,
                              text: String, showsDot: Bool = false) {
        cancelSyncSeamLinger()
        let wasVisible = syncSeamWantsVisible
        // 失败首次出现轻抖一次（Gemini 版）；已在失败态重复广播不抖。
        let wasFailed = wasVisible && seam.currentKind == .failed
        syncSeamWantsVisible = true
        if kind == .syncing, seam.currentKind != .syncing || !wasVisible {
            syncSeamSyncingVisibleSince = Date()
        }
        // 无障碍分态（Gemini 规格）：同步中静态文本常更新、待同步/
        // 失败按钮、失败带重试提示；不可见时 hide 侧整组隐藏。
        switch kind {
        case .pull:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .staticText
            seam.accessibilityHint = nil
        case .syncing:
            seam.accessibilityLabel = NSLocalizedString("settings.sync_seam.syncing_diary", comment: "")
            seam.accessibilityTraits = [.staticText, .updatesFrequently]
            seam.accessibilityHint = nil
        case .synced:
            seam.accessibilityLabel = NSLocalizedString("settings.sync.synced", comment: "")
            seam.accessibilityTraits = .staticText
            seam.accessibilityHint = nil
        case .pending:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .button
            seam.accessibilityHint = nil
        case .stale:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .button
            seam.accessibilityHint = NSLocalizedString("settings.lan_sync.sync_now", comment: "")
        case .offline:
            seam.accessibilityLabel = text
            seam.accessibilityTraits = .button
            seam.accessibilityHint = NSLocalizedString("settings.sync_seam.offline_hint", comment: "")
        case .failed:
            seam.accessibilityLabel = NSLocalizedString("settings.data_status.sync_failed", comment: "")
            seam.accessibilityTraits = .button
            seam.accessibilityHint = NSLocalizedString("settings.lan_sync.sync_now", comment: "")
        }
        // 状态跃迁播报：同步中→已同步、进入失败各播一次，同态重复不播。
        if kind == .synced, wasVisible, seam.currentKind == .syncing {
            UIAccessibility.post(notification: .announcement,
                                 argument: NSLocalizedString("settings.sync.synced", comment: ""))
        } else if kind == .failed, !wasFailed {
            UIAccessibility.post(notification: .announcement,
                                 argument: NSLocalizedString("settings.data_status.sync_failed", comment: ""))
        }
        seam.isHidden = false
        // 已随内容滑出顶端时只落目标态，不开屏外热区／读屏。
        let onContentTop = seam.contentScrollDelta < BearyChromeMetrics.syncSeamHeight
        seam.isUserInteractionEnabled = headerVisible && onContentTop
        seam.accessibilityElementsHidden = !(headerVisible && onContentTop)
        let target: CGFloat = headerVisible ? 1 : 0
        if wasVisible, seam.matches(kind: kind, text: text), seam.alpha == target {
            return
        }
        if wasVisible, headerVisible, !UIAccessibility.isReduceMotionEnabled {
            // 换字过渡：同一个组件自己变——字淡下、原地换字、
            // 淡回（morphConfigure），不生成快照视图冒充过渡；
            // alpha 本体不动（模型值已是 1）。
            seam.morphConfigure(kind: kind, text: text, showsDot: showsDot)
            if kind == .failed, !wasFailed { seam.shake() }
            if seam.alpha != target {
                UIView.animate(withDuration: 0.25, delay: 0, // beary-lint: allow
                               options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                    seam.alpha = target
                }
            }
            return
        }
        seam.configure(kind: kind, text: text, showsDot: showsDot)
        if kind == .failed, !wasFailed { seam.shake() }
        if UIAccessibility.isReduceMotionEnabled {
            seam.alpha = target
        } else {
            UIView.animate(withDuration: 0.25, delay: 0, // beary-lint: allow
                           options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction]) {
                seam.alpha = target
            }
        }
    }

    /// 隐藏缝线：目标态先落 hidden，触摸/读屏立即关（淡出中途
    /// 无隐形热区）；完成回调只认目标态仍为 hidden 才真正藏，
    /// 不查 alpha——被 show 打断或顶栏切换都不复活/误藏。
    private func hideSyncSeam(_ seam: BearySyncSeamView) {
        seam.stopSyncingAnimation()
        cancelSyncSeamLinger()
        if syncSeamWantsVisible {
            // 可见缝线淡出后进 3 秒冷却（流程规格防闪烁）。
            syncSeamCooldownUntil = Date().addingTimeInterval(3)
        }
        syncSeamWantsVisible = false
        // 按压中途被藏：先回落高亮，免得轻缩残留到下次显示。
        if seam.isHighlighted { seam.isHighlighted = false }
        seam.isUserInteractionEnabled = false
        seam.accessibilityElementsHidden = true
        if UIAccessibility.isReduceMotionEnabled || seam.isHidden {
            seam.alpha = 0
            seam.isHidden = true
            return
        }
        UIView.animate(withDuration: 0.25, delay: 0, // beary-lint: allow
                       options: [.curveEaseInOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { seam.alpha = 0 },
                       completion: { [weak self] finished in
                           guard finished, let self, !self.syncSeamWantsVisible else { return }
                           seam.isHidden = true
                       })
    }

    private func clearSyncSeamWaitingNetwork() {
        syncSeamWaitingWork?.cancel()
        syncSeamWaitingWork = nil
        syncSeamShowsWaitingNetwork = false
    }

    /// 缝线点按（Li 2026-12-16 按 Gemini 版逐态定，不进设置页）：
    /// 同步中点线只轻提示「正在同步日记…」；待同步点线轻抖＋
    /// 暂显「等待网络恢复…」2 秒，同时触发立即同步（能触发就
    /// 触发，状态切同步中后由同步中字接管、暂态清掉）；失败
    /// 点线重试进同步中。触发走与同步页同一 syncNow 入口；
    /// 设置与冲突副本入口留在设置页。
    @objc func didTapSyncSeam() {
        let state = BearyEntrySync.shared.displaySyncState
        if syncSeamOffline, state != .failed {
            // 无网络点按只重检网络（Li 2026-12-19）：不进
            // 「正在同步…」，仍无网络就留着此字，联网了退回
            // 待同步／久未同步，再点才真同步。
            refreshSyncSeam()
            return
        }
        if syncSeamView?.currentKind == .stale, state != .syncing {
            // 久未同步小字点按立即同步（Li 2026-12-19），
            // 不抖、不显等待网络暂态。
            if !BearyDevPreviewState.syncFailedPreview {
                syncSeamShownSyncing = true
                BearyEntrySync.shared.syncNow()
            }
            return
        }
        if state == .synced, syncSeamView?.currentKind == .pending {
            // 已同步态下露出的待同步点按立即同步，不当淡出处理。
            if !BearyDevPreviewState.syncFailedPreview {
                syncSeamShownSyncing = true
                BearyEntrySync.shared.syncNow()
            }
            return
        }
        if state == .synced {
            // 「已同步」停留中点线立即加速淡出（流程规格）。
            if let seam = syncSeamView { hideSyncSeam(seam) }
            return
        }
        if state == .syncing {
            showSyncSeamToast()
            return
        }
        if state == .usingLocal {
            syncSeamView?.shake()
            syncSeamShowsWaitingNetwork = true
            syncSeamWaitingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.syncSeamWaitingWork = nil
                self.syncSeamShowsWaitingNetwork = false
                self.refreshSyncSeam()
            }
            syncSeamWaitingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
            refreshSyncSeam()
        }
        // 同步失败预览只演状态，不真跑同步（与同步页同口径）。
        if !BearyDevPreviewState.syncFailedPreview {
            BearyEntrySync.shared.syncNow()
        }
        // 只置标记不立即 refresh：此刻状态多半还没切到 syncing，
        // 立即刷会走 usingLocal 分支把标记冲掉；等状态广播切到
        // syncing 时标记已在，缝线当场切「同步中…」不等 2.5 秒。
        syncSeamShownSyncing = true
        if state == .failed {
            BearyToast.show(in: view, message: NSLocalizedString("settings.data_status.resyncing", comment: ""))
        }
    }

    /// 下拉进度驱动缝线（Li 2026-12-16 三方定版）：progress 为
    /// 手指行程/140pt，0…1 橙墨两边往中间填、字「下拉同步」，
    /// 填满字变「松手同步」；填满松手后才变「正在同步」并真同步
    /// （beginPullSyncSeam），下拉中不冒充同步中。填满过程渐强
    /// 震动 60% selection／80% light／100% medium，一轮每档至多
    /// 一次（快拉跳档只震最高档，不叠震），遵守振动开关。
    /// 过拉（progress>1）再拉 40pt 缝线原地形变跟手（Li
    /// 2026-12-18：位置锚定不变、不整体缩放放大，同一组件
    /// 线变粗／起伏变大／衬底延展），松手形变弹簧收回
    /// （缝线侧 displayLink，与滚动位移互不打架）。
    /// nil＝未过阈值松手回弹，恢复状态机。用户主动下拉要给
    /// 反馈：置 syncSeamShownSyncing，完成时显「已同步」淡出，
    /// 不套快同步静默。同步中再下拉不重复触发由时间线侧守卫。
    func updatePullSyncSeam(progress: CGFloat?) {
        guard let seam = syncSeamView else { return }
        if progress != nil, !syncSeamEnabled { return }
        guard let progress else {
            guard syncSeamPullActive else { return }
            syncSeamPullActive = false
            syncSeamPullHapticStage = 0
            seam.springBackPullMorph()
            if BearyEntrySync.shared.displaySyncState == .syncing {
                syncSeamShownSyncing = true
                refreshSyncSeam()
                seam.resumeInkAnimation()
            } else {
                syncSeamShownSyncing = false
                refreshSyncSeam()
            }
            return
        }
        syncSeamPullActive = true
        syncSeamShownSyncing = true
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
        seam.setPullMorph(min(1, overpull / 40))
        let text = progress >= 1
            ? NSLocalizedString("settings.sync_seam.pull_release", comment: "")
            : NSLocalizedString("settings.sync_seam.pull", comment: "")
        showSyncSeam(seam, kind: .pull, text: text)
        seam.setPullInkProgress(progress)
    }

    /// 下拉过阈值松手：进入同步中态，橙墨从当前进度续画。
    /// willSync 为 false 是时间线节流假完成（未真发 syncNow），完成不震。
    func beginPullSyncSeam(willSync: Bool = true) {
        guard let seam = syncSeamView else { return }
        guard syncSeamEnabled else { hideSyncSeam(seam); return }
        syncSeamPullActive = false
        syncSeamPullHapticStage = 0
        seam.springBackPullMorph()
        // 真发起同步才置待完成震标记；无网络不冒充同步中、也不置标记。
        syncSeamManualPullHapticPending = willSync && !syncSeamOffline
        if syncSeamOffline {
            // 无网络下拉松手回「当前无网络」（Li 2026-12-19），
            // 不冒充同步中。
            syncSeamShownSyncing = false
            refreshSyncSeam()
            return
        }
        syncSeamShownSyncing = true
        cancelSyncSeamDelay()
        showSyncSeam(seam, kind: .syncing, text: BearySyncState.syncing.displayText)
        seam.resumeInkAnimation()
    }

    /// 下拉触发的刷新收尾：同步还在跑交状态机；失败/待同步如实
    /// 恢复；已结束/纯本地画满显「已同步」停留淡出，主动下拉必有反馈。
    func finishPullSyncSeam() {
        guard let seam = syncSeamView else { return }
        guard syncSeamEnabled else { hideSyncSeam(seam); return }
        syncSeamPullActive = false
        syncSeamPullHapticStage = 0
        seam.springBackPullMorph()
        let state = BearyEntrySync.shared.displaySyncState
        if state == .syncing {
            syncSeamShownSyncing = true
            refreshSyncSeam()
            return
        }
        if syncSeamOffline, state != .failed {
            // 无网络收尾回「当前无网络」，不画已同步停留，也不震完成。
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            refreshSyncSeam()
            return
        }
        if state == .failed
            || (state == .usingLocal && BearyEntrySync.shared.currentRoadKind != .local) {
            syncSeamShownSyncing = false
            syncSeamManualPullHapticPending = false
            refreshSyncSeam()
            return
        }
        syncSeamShownSyncing = false
        // 已同步/纯本地终态：主动下拉真完成 selection 一次（同步还在跑时
        // 上面已交状态机，标记留到 refreshSyncSeam 已同步支消费，不叠震）。
        if syncSeamManualPullHapticPending {
            syncSeamManualPullHapticPending = false
            BearyHaptics.selection()
        }
        showSyncSeam(seam, kind: .synced, text: BearySyncState.synced.displayText)
        cancelSyncSeamLinger()
        let linger = DispatchWorkItem { [weak self] in
            guard let self, let seam = self.syncSeamView else { return }
            self.syncSeamLingerWork = nil
            self.hideSyncSeam(seam)
        }
        syncSeamLingerWork = linger
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: linger)
    }

    /// 同步中点线轻提示：并入统一 BearyToast（surface3 底、墨字
    /// 14pt、按内容定宽、主页面落点安全区上 76），不再自写深底
    /// 白字小条。重复点按走 toast 同文案 3 秒去重，只出一条。
    private func showSyncSeamToast() {
        BearyToast.show(in: view,
                        message: NSLocalizedString("settings.sync_seam.syncing_diary", comment: ""))
    }

    /// 离线横幅（P0-3）：36pt 全宽轻条，文案“当前离线，显示缓存”，无按钮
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
        view.addSubview(banner)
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

        let top = banner.topAnchor.constraint(equalTo: view.topAnchor, constant: view.safeAreaInsets.top + (headerVisible ? 108 : 0) + BearyDeveloperMode.shared.devBannerInset)
        offlineBannerTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            // UI 审查二轮第 21 项：最小 36 + 右约束 + 多行，大字号随字长高。
            banner.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyChromeMetrics.bannerHeight),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: banner.trailingAnchor, constant: -16),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor, constant: BearySpace.sm),
            label.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor, constant: -BearySpace.sm),
        ])
        // 横幅右缘两态（2026-12-20 分栏收口，与开发者横幅同口径）：
        // 常规整宽；分栏收进左栏贴左栏右缘，不横跨右栏。文案
        // 右约束锚横幅自身，随宽自适应。
        registerSplitChromeConstraints(
            regular: banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split: banner.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth))
    }

    /// 离线横幅位置：顶栏显示时贴顶栏下方，收起时贴安全区顶；开发者横幅
    /// 开着时再往下叠 36pt（与各页 devBannerInset 同值，不与橙条重叠）。
    func updateOfflineBannerPosition(animated: Bool = false) {
        guard let top = offlineBannerTopConstraint else { return }
        let offset = view.safeAreaInsets.top + (headerVisible ? 108 : 0) + BearyDeveloperMode.shared.devBannerInset
        guard top.constant != offset else { return }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                top.constant = offset
                self.view.layoutIfNeeded()
            }
        } else {
            top.constant = offset
            view.layoutIfNeeded()
        }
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

    /// 开发者模式横幅：36pt 全宽橙条，文案「开发者模式已开启」＋「进入」按钮＋关闭 ×。
    /// 「进入」打开开发者模式页；× 直接退出开发者模式（清模拟态、恢复外观）。
    /// 显隐与位置由 handleDevModeChanged / setHeaderVisible / viewDidLayoutSubviews 驱动；
    /// 全屏 modal（如设置页）会盖住它，可接受（开发者模式页内自显开关态）。
    func buildDevBanner() {
        let banner = UIView()
        banner.backgroundColor = BearyColors.orange
        banner.isHidden = !BearyDeveloperMode.shared.isEnabled
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        devBannerView = banner

        let label = UILabel()
        label.text = NSLocalizedString("devmode.enabled_banner", comment: "")
        label.font = BearyDynamicType.buttonCompactFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.onBrand
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)

        let enterButton = UIButton(type: .system)
        enterButton.setTitle(NSLocalizedString("devmode.enter", comment: ""), for: .normal)
        enterButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        enterButton.titleLabel?.adjustsFontForContentSizeCategory = true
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

        let top = banner.topAnchor.constraint(equalTo: view.topAnchor, constant: view.safeAreaInsets.top + (headerVisible ? BearyTopBar.defaultHeight : 0))
        devBannerTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            // UI 审查二轮第 22 项：最小 36，文案右避让「进入」钮、多行随字长高。
            banner.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyChromeMetrics.bannerHeight),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(lessThanOrEqualTo: enterButton.leadingAnchor, constant: -BearySpace.sm),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor, constant: BearySpace.sm),
            label.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor, constant: -BearySpace.sm),
            enterButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            enterButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            enterButton.topAnchor.constraint(greaterThanOrEqualTo: banner.topAnchor, constant: BearySpace.xs),
            enterButton.bottomAnchor.constraint(lessThanOrEqualTo: banner.bottomAnchor, constant: -BearySpace.xs),
            closeButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
        ])
        // 横幅右缘两态（2026-12-20 分栏收口，与离线横幅同口径）：
        // 常规整宽；分栏收进左栏贴左栏右缘，不横跨右栏。进入／
        // 关闭钮右约束锚横幅自身，随宽自适应。
        registerSplitChromeConstraints(
            regular: banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            split: banner.trailingAnchor.constraint(
                equalTo: view.leadingAnchor, constant: BearyDesktop.splitListWidth))
    }

    /// 开发者模式变化：横幅显隐＋位置＋各页内边距同步（各页的 devBannerInset 跟总开关走）。
    @objc func handleDevModeChanged(_ note: Notification) {
        devBannerView?.isHidden = !BearyDeveloperMode.shared.isEnabled
        updateDevBannerPosition()
        updateOfflineBannerPosition()
        applyHeaderTopInsets()
    }


    /// 开发者模式横幅位置：顶栏显示时贴顶栏下方，收起时贴安全区顶。
    func updateDevBannerPosition(animated: Bool = false) {
        guard let top = devBannerTopConstraint else { return }
        let offset = view.safeAreaInsets.top + (headerVisible ? BearyTopBar.defaultHeight : 0)
        guard top.constant != offset else { return }
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                top.constant = offset
                self.view.layoutIfNeeded()
            }
        } else {
            top.constant = offset
            view.layoutIfNeeded()
        }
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
        // 缝线在裁剪容器内：提容器且恒在顶栏之下、页面之上。
        if let clip = syncSeamView?.superview { view.bringSubviewToFront(clip) }
        if let top = topGlass { view.bringSubviewToFront(top) }
        if let banner = devBannerView { view.bringSubviewToFront(banner) }
        // 离线横幅与开发者横幅同挂点同层序（建造序 dev 在前、
        // offline 在后，提层同序）；此前只提 dev，offline 会被
        // 后挂的页盖住。
        if let banner = offlineBannerView { view.bringSubviewToFront(banner) }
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
            syncActionsStackSpacing()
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
                syncActionsStackSpacing()
                return
            }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState], animations: {
                button.alpha = 0
            }) { [weak self] _ in
                if button.alpha == 0 {
                    button.isHidden = true
                    self?.syncActionsStackSpacing()
                }
            }
        }
    }

    /// 顶栏操作组间距：登录→搜索固定 8pt（许愿墙钮已随 1.0 撤出，不再有藏钮补间距的逻辑）。
    /// 登录钮藏时（已登录）登录后的间距落在组首沿、无视觉影响。
    func syncActionsStackSpacing() {
        guard let actionsStack = topActionsStack, let loginButton = loginButton else { return }
        actionsStack.setCustomSpacing(8, after: loginButton)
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

    /// 顶栏最终 transform：抽屉滑出的 X 位移 ＋ 顶栏收起的 Y 上移，两者叠加
    /// （抽屉新形态 2026-12-11：内容右滑时顶栏跟着右移；setHeaderVisible
    /// 与抽屉进度都走这里拼，不再各自直写 transform，免得互相盖掉）。
    func chromeTopBarTransform() -> CGAffineTransform {
        // 上移量取顶栏自身当前高度（布局后即安全区顶 + 60）；未布局时
        // bounds 仍为 buildChrome 初值 60，退回安全区顶 + 60 换算。
        let height = topGlass?.bounds.height ?? 0
        let hideOffset: CGFloat = height > 0 ? height : view.safeAreaInsets.top + 60
        return CGAffineTransform(translationX: drawerSlideOffsetX, y: headerVisible ? 0 : -hideOffset)
    }

    /// 底栏组（tab bar＋悬浮 +）最终 transform：抽屉
    /// 滑出的 X 位移（与首页同进度同位移，Li 2026-12-13 定：负一屏打开
    /// 时底栏跟首页一起移动，不留在原地）＋收起的 Y 下移，两者叠加；
    /// setBarsVisible 与抽屉进度都走这里拼，免得各自直写互相盖掉。
    func chromeBottomBarTransform() -> CGAffineTransform {
        CGAffineTransform(translationX: drawerSlideOffsetX, y: barsVisible ? 0 : 80)
    }

    /// 22(b) Plan A：header 只在时间线出现（调用点不变：showPage 只在时间线传 true，
    /// setBarsVisible 的 headerTarget 同样只在首页为真），显隐只改顶栏自身的
    /// transform + alpha——显示 = 位移归零 + alpha 1，收起 = 整块上移自身高度 +
    /// alpha 0 + 不可点。高度约束恒为安全区顶 + 60 不再动，显隐不再改各页
    /// contentInset，动画块里不再 layoutIfNeeded：动画期间零布局，内容不跳，
    /// 也不再有每帧改 inset 触发的重新布局开销。顶栏是覆盖层（页框本就贴
    /// view.top），恒占位不挤页。减动效分支保留：直设终值。
    /// 注意：本函数不再调 applyHeaderTopInsets；布局纠正（旋转/分屏/首建）
    /// 仍走 viewDidLayoutSubviews 与各页懒建初值，各页顶距只认各自恒定态，
    /// 真机须复核首访他页顶距是否在交叉淡入内干净收敛（见提交说明）。
    func setHeaderVisible(_ visible: Bool, animated: Bool) {
        headerVisible = visible
        topGlass.isUserInteractionEnabled = visible
        // 日期吸顶顶边跟顶栏显隐走（2026-12-17 重做）：显时贴顶栏底边、
        // 收起时贴安全区顶，与顶栏同速让位，不重叠。
        timelineVC?.topBarVisibilityChanged(visible: visible, animated: animated)
        if animated && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
                self.applyChromeContentTransforms()
                self.topGlass.alpha = visible ? 1 : 0
            })
        } else {
            applyChromeContentTransforms()
            topGlass.alpha = visible ? 1 : 0
        }
        // 同步缝线跟顶栏显隐走：只认显式目标态——展示态收起时
        // 淡出且不可点、恢复时淡回；隐藏态（含淡出中途）顶栏
        // 切换不碰它，不复活、不留隐形热区。
        if let seam = syncSeamView {
            if syncSeamWantsVisible {
                seam.isHidden = false
                seam.isUserInteractionEnabled = visible
                seam.accessibilityElementsHidden = !visible
                if animated && !UIAccessibility.isReduceMotionEnabled {
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                        seam.alpha = visible ? 1 : 0
                    }
                } else {
                    seam.alpha = visible ? 1 : 0
                }
            } else {
                seam.isUserInteractionEnabled = false
                seam.accessibilityElementsHidden = true
            }
        }
        // 开发者模式横幅：跟顶栏显隐走（显示时贴顶栏下方，收起时贴安全区顶）。
        updateDevBannerPosition(animated: animated)
        // P0-3：离线横幅位置跟顶栏显隐走（同上，另叠开发者横幅 36pt）。
        updateOfflineBannerPosition(animated: animated)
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
        case .memory: memoryVC?.applyHeaderTopInset(visible: false)
        case .me: profileVC?.applyHeaderTopInset(visible: false)
        case .search: searchVC?.applyHeaderTopInset(visible: false)
        case .user: break // 占位页无滚动视图，不发内边距。
        }
    }


    /// 栏显隐：动画可中断、可交互，reduced-motion 下直接设终值（与原栏动画同口径）。
    func setBarsVisible(_ visible: Bool, animated: Bool) {
        barsVisible = visible
        // 52 批：header 高度走 setHeaderVisible——时间线才显示、他页恒收起（各页 setChromeHidden(false)
        // 强制显示调用至此即按新规则收敛：他页只恢复底栏，不恢复 header；
        // A1-1（搜索回首页不打断顶栏动画）：若再以 animated:false 调 setHeaderVisible，
        // 会立即 layoutIfNeeded 把 showPage 刚启动的 0.26s 顶栏动画首帧硬切到终态；
        // 目标与当前 headerVisible 一致时跳过（动画继续走完），底栏恢复仍按原口径走。
        let headerTarget = visible && currentPage == .timeline
        if headerTarget != headerVisible {
            setHeaderVisible(headerTarget, animated: animated)
        }
        let applyBars = {
            if let tabBar = self.bottomTabBar {
                tabBar.alpha = visible ? 1 : 0
                tabBar.accessibilityElementsHidden = !visible
                tabBar.transform = self.chromeBottomBarTransform()
            }
            // 渐变模糊垫随栏同显隐、同位移（与底栏同口径）。
            self.bottomBlurPad?.alpha = visible ? 1 : 0
            self.bottomBlurPad?.transform = self.chromeBottomBarTransform()
            // 悬浮写日记钮随栏同显隐、同位移（与底栏同口径）。
            self.composeFabButton?.alpha = visible ? 1 : 0
            self.composeFabButton?.transform = self.chromeBottomBarTransform()
            // 圣诞积雪随栏同显隐、同位移（节日期间判定走 isHidden）。
            for cap in self.christmasSnowCaps {
                cap.alpha = visible ? 1 : 0
                cap.transform = self.chromeBottomBarTransform()
            }
        }
        if !animated || UIAccessibility.isReduceMotionEnabled {
            applyBars()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: applyBars)
        }
        bottomTabBar?.isUserInteractionEnabled = visible
        composeFabButton?.isUserInteractionEnabled = visible
    }


    /// 栏显隐容器 API（清单第 2 项容器侧）：时间线／个人主页的滚动回调调此方法；
    /// 52 批：hidden=false 时底栏恢复，header 只在时间线恢复（他页恒收起）；hidden=true 时 header 高度塌掉 + 底栏藏起。
    func setChromeHidden(_ hidden: Bool, animated: Bool) { setBarsVisible(!hidden, animated: animated) }

    /// 登录态 → 顶栏：已登录藏登录钮；未登录反之。
    /// M21：显隐走 alpha 动画（setTopButtonVisible，减动效直设终值）。
    func applyLoginState(_ user: MeUser?) {
        // G26：登录态未知（网络失败）时保持旧顶栏，不按未登录渲染。
        // 401 与显式退出都会先清 authUnknown，故此守卫不影响真实登出/过期路径。
        if user == nil && SessionManager.shared.authUnknown { return }
        setTopButtonVisible(loginButton, visible: user == nil)
        // 本地免登（2026-12-07 Li 定）：搜索搜自己的本地日记，不登录也能用，
        // 顶栏搜索入口常显；authUnknown 守卫在上方已拦住未证实态，冷启动不闪隐。
        setTopButtonVisible(searchButton, visible: true)
        // 登录／退出／切号后缝线按新账号快照重定显隐，不串旧号状态。
        refreshSyncSeam()
    }

    @objc func didTapLogo() { showPage(.timeline) }
    // 顶栏入口：登录弹原生登录页，搜索走 tab 页。
    @objc func didTapLogin() { presentLogin() }
    @objc func didTapSearch() { showPage(.search) }

    @objc func didTapTimeline() { navigator.goTab("timeline") }
    @objc func didTapMe() { navigator.goTab("me") }
    /// 悬浮写日记钮：点按直接开编辑器（音效＋presentComposer 内含登录门），
    /// 不改 currentPage、不留选中态。
    @objc func didTapCompose() {
        BearySoundPlayer.play(.fabPop)
        presentComposer()
    }

    // F4 深链入口（SceneDelegate 调用）：BearyRoute.parse 命中则 navigator.open，
    // 未命中返回 false 由调用方走旧桥。parse 签名见 BearyNavigator.swift（static func parse(url: URL) -> BearyRoute?）。
    func handleDeepLink(url: URL) -> Bool {
        guard let route = BearyRoute.parse(url: url) else { return false }
        openRouteWhenReady(route)
        return true
    }

    // D12 第一刀：外部打开 .zip／.md（SceneDelegate 分流 file URL）。
    // 直接进现有导入协调器（识别→预览→确认，不开选择器）；冷启动
    // 锁未解、modal／编辑器在栈、或已有导入在途时排队重试，
    // 不强关草稿、不叠页、不静默吞文件。系统只送声明过的类型，
    // 这里不再按扩展名过滤，认不出由导入链照常 toast。
    func handleOpenedFile(url: URL) -> Bool {
        guard url.isFileURL else { return false }
        if BearyAppLockManager.shared.isColdLocked
            || presentedViewController != nil
            || isComposerPresented()
            || !BearyDiaryImportCoordinator.startImport(from: self, fileURL: url) {
            if let pending = pendingOpenedFileURL, pending.path != url.path {
                try? FileManager.default.removeItem(at: pending)
            }
            pendingOpenedFileURL = url
            schedulePendingOpenedFileRetry()
        }
        return true
    }

    /// 解锁后／栈空后执行排队的打开文件（只留最新一条）。
    func flushPendingOpenedFile() {
        guard let url = pendingOpenedFileURL else { return }
        pendingOpenedFileURL = nil
        _ = handleOpenedFile(url: url)
    }

    private func schedulePendingOpenedFileRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, self.pendingOpenedFileURL != nil else { return }
            if BearyAppLockManager.shared.isColdLocked
                || self.presentedViewController != nil
                || self.isComposerPresented() {
                self.schedulePendingOpenedFileRetry()
            } else {
                self.flushPendingOpenedFile()
            }
        }
    }

    /// 深链／通知落点门：App 锁未解（冷启动／暖重锁）先排队、解锁后
    /// 执行（SceneDelegate onEveryUnlock 调 flushPendingDeepLink）。已有 modal 时一律排队等它
    /// 关闭再落点，不无确认收起任意 modal——导入预览／反馈／改资料／
    /// 配对等页的未保存进度不被深链静默丢弃（03 主要 1；编辑器原
    /// 已同款排队，现统一到全部 modal）。只留最新一条。
    private func openRouteWhenReady(_ route: BearyRoute) {
        // 冷启动锁与暖重锁都排队等解锁（此前只认冷启动锁，暖重锁时
        // 深链会把页面开在锁屏覆盖层下面，解锁即见已开页面）。
        if BearyAppLockManager.shared.isLocked {
            pendingDeepLinkRoute = route
            return
        }
        if presentedViewController != nil {
            pendingDeepLinkRoute = route
            schedulePendingDeepLinkRetry()
            return
        }
        navigator.open(route)
    }

    /// 解锁后／modal 关闭后执行排队的深链落点（只留最新一条）。
    func flushPendingDeepLink() {
        guard let route = pendingDeepLinkRoute else { return }
        pendingDeepLinkRoute = nil
        openRouteWhenReady(route)
    }

    private func schedulePendingDeepLinkRetry() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self = self, self.pendingDeepLinkRoute != nil else { return }
            if self.presentedViewController == nil {
                self.flushPendingDeepLink()
            } else {
                self.schedulePendingDeepLinkRetry()
            }
        }
    }

    /// 第 25 轮 60：本地通知点按落点（BearyLocalNotifications 的 delegate 回调）。
    /// 账号已在 delegate 侧校验；单篇仍走 gotoEntry 的拉取＋可见性门。
    func openLocalNotificationTarget(_ target: BearyLocalNotifications.NotificationTarget) {
        switch target {
        case .dailyReminder:
            // 今天已写就落时间线今日，不再无条件进空白编辑器
            // （排程后在别处写了／锁屏迟点都覆盖）。
            if hasWrittenToday() {
                openRouteWhenReady(.timeline)
            } else {
                openRouteWhenReady(.editor)
            }
        case .entry(let entryId):
            openRouteWhenReady(.entry(entryId))
        case .pastDay(let dayKey):
            openPastDayEntry(dayKey: dayKey)
        case .trash:
            // 回收站通知与深链同口径：暖重锁也排队，不开在覆盖层下。
            if BearyAppLockManager.shared.isLocked {
                pendingDeepLinkRoute = .trash
            } else if presentedViewController == nil {
                presentTrash()
            } else {
                pendingDeepLinkRoute = .trash
                schedulePendingDeepLinkRetry()
            }
        }
    }

    /// 今天是否已写：读今天的日文件（登录桶／游客 -1 桶同口径，
    /// 暗格／上锁篇也算写过——提醒的目的是写没写，不是露不露）。
    private func hasWrittenToday() -> Bool {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let calendar = BearyBeijingDay.deviceCalendar
        let parts = calendar.dateComponents([.year, .month, .day], from: Date())
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return false }
        let dayKey = BearyBeijingDay.dayKey(year: year, month: month, day: day)
        return !(BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) ?? []).isEmpty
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
/// 36pt 容器永不折叠，左线 — 8pt — 状态字 — 8pt — 右线，字两侧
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

final class BearySyncSeamView: UIControl {
    enum Kind { case pull, syncing, synced, pending, failed, stale, offline }

    private var kind: Kind = .pending
    var currentKind: Kind { kind }
    private let label = UILabel()
    /// 衬底渐变：覆盖式浮在内容上方（Li 2026-12-18），字线不叠
    /// 在图片／卡片上（Li 2026-12-16 深色截图：橙线压图、
    /// 「正在同步」被盖住）。BearyColors.bg 上浓下淡，底边向下
    /// 多延一个间距档融进内容，不成一条实色带。
    private let backdrop = CAGradientLayer()
    private let leftBase = CAShapeLayer()
    private let rightBase = CAShapeLayer()
    private let leftInk = CAShapeLayer()
    private let rightInk = CAShapeLayer()
    /// 本轮橙墨开画时刻（完成时判断画满没有：没画满加速 .35 补满）。
    private var inkStartTime: CFTimeInterval = 0
    /// 抽屉推开内容的位移（宿主 applyChromeContentTransforms 驱动）：
    /// 缝线钉内容区顶部随内容走，与按压轻缩合成同一 transform。
    var drawerOffsetX: CGFloat = 0 {
        didSet { applyCombinedTransform(animated: false) }
    }
    /// 列表离开顶部的距离（宿主 updateSyncSeamScroll 驱动）：
    /// 缝线在内容区最顶端，随日记同速上滑；下拉过顶（负值）
    /// 位置锚定不下移（Li 2026-12-18），只原地形变。与抽屉
    /// X 位移、按压轻缩合成同一 transform。
    var contentScrollDelta: CGFloat = 0 {
        didSet { applyCombinedTransform(animated: false) }
    }
    /// 下拉过拉形变量（Li 2026-12-18）：0…1 跟手，驱动同一
    /// 组件原地形变——线变粗、手绘起伏变大、衬底向下延展；
    /// 位置与整体尺寸不变、不走 transform 缩放。松手
    /// displayLink 弹簧收回 0，收回期间滚动位移照常跟内容走。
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
    }

    /// 形变量落到组件自身几何：底线 2.0→2.7、橙墨 2.2→3.1
    /// 变粗，起伏与衬底延展在 layoutSubviews 按同一量算；
    /// 帧与位置不动，字不缩放。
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
    func morphConfigure(kind: Kind, text: String, showsDot: Bool = false) {
        textMorphGeneration += 1
        let generation = textMorphGeneration
        UIView.animate(withDuration: 0.08, delay: 0, // beary-lint: allow
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.label.alpha = 0.2 },
                       completion: { _ in
                           guard generation == self.textMorphGeneration else { return }
                           self.configure(kind: kind, text: text, showsDot: showsDot)
                           UIView.animate(withDuration: 0.14, delay: 0, // beary-lint: allow
                                          options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                               self.label.alpha = 1
                           }
                       })
    }

    private func applyCombinedTransform(animated: Bool) {
        let press = isHighlighted && !UIAccessibility.isReduceMotionEnabled
            ? CGAffineTransform(scaleX: 0.99, y: 0.94) : .identity
        // 下拉过顶位置锚定（Li 2026-12-18）：负 delta 不下移，
        // 缝线钉在内容区最顶端原地形变；上滑照常跟内容走。
        // 过拉形变走线形几何（applyPullMorph），不进 transform。
        let target = CGAffineTransform(translationX: drawerOffsetX,
                                       y: -max(0, contentScrollDelta)).concatenating(press)
        if animated {
            UIView.animate(withDuration: 0.12, delay: 0, // beary-lint: allow
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.transform = target
            }
        } else {
            transform = target
        }
    }

    // 缝线五色走 BearyColors seam* token（2026-12-17 收 token，值不变）。
    private static var baseColor: UIColor { BearyColors.seamBase }
    private static var inkColor: UIColor { BearyColors.seamInk }
    private static var labelColor: UIColor { BearyColors.seamLabel }
    private static var dotColor: UIColor { BearyColors.seamDot }
    private static var failColor: UIColor { BearyColors.seamFail }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        backdrop.locations = [0, 0.72, 1]
        layer.addSublayer(backdrop)
        isAccessibilityElement = true
        accessibilityTraits = .button
        // 11pt semibold scaled 跟系统字号（批3 1F）、字距 .02em、单行。
        label.font = BearyDynamicType.syncSeamFont()
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.numberOfLines = 1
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
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        // 常驻 boil 门控变化（减动效／低电量开）即停抖，橙墨进度保留。
        for name in BearyMotion.persistentAnimationGateNotifications {
            NotificationCenter.default.addObserver(
                self, selector: #selector(persistentAnimationGateChanged),
                name: name, object: nil)
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func persistentAnimationGateChanged() {
        if !BearyMotion.allowsPersistentAnimation { stopBoil() }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 热区上下各外扩 4pt 至 44（视觉 36 不变，HIG 最小触控高）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: 0, dy: -4).contains(point)
    }

    /// 当前是否已是该状态字（同文案重复广播幂等判断）。
    func matches(kind: Kind, text: String) -> Bool {
        self.kind == kind && label.text == text
    }

    /// 配置状态：字（待同步带橙点前缀、等待网络暂态不带）、线色/
    /// 线型、橙墨开画/清零、boil 起停。返回是否真变了。
    @discardableResult
    func configure(kind: Kind, text: String, showsDot: Bool = false) -> Bool {
        let changed = self.kind != kind || label.text != text
        let wasSyncing = self.kind == .syncing
        self.kind = kind
        let textColor = kind == .failed ? Self.failColor : Self.labelColor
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
            // 下拉中：停 boil，橙墨进度由 setPullInkProgress 跟手，
            // 这里不清零也不自动画。
            stopBoil()
        case .syncing:
            if !wasSyncing { startInkAnimation() }
        case .synced:
            stopBoil()
            setInkStrokeEnd(1)
        case .pending, .failed, .stale, .offline:
            stopBoil()
            setInkStrokeEnd(0)
        }
        // 久未同步／无网络只留小字（Li 2026-12-19）：线与
        // 衬底全藏，不加线、不加胶囊；下拉积攒／同步中只显
        // 橙段，不留全程淡底线。
        let textOnly = kind == .stale || kind == .offline
        let hideBase = textOnly || kind == .pull || kind == .syncing
        leftBase.isHidden = hideBase
        rightBase.isHidden = hideBase
        leftInk.isHidden = textOnly
        rightInk.isHidden = textOnly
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

    /// 下拉进度：橙墨 strokeEnd 直接跟手（0…1），停 boil 与自动绘制。
    func setPullInkProgress(_ progress: CGFloat) {
        stopBoil()
        leftInk.removeAnimation(forKey: "inkDraw")
        rightInk.removeAnimation(forKey: "inkDraw")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        leftInk.strokeEnd = min(1, max(0, progress))
        rightInk.strokeEnd = min(1, max(0, progress))
        CATransaction.commit()
    }

    /// 松手触发后橙墨从当前进度续画到满（0.6s easeOut）＋boil。
    func resumeInkAnimation() {
        inkStartTime = CACurrentMediaTime()
        let current = leftInk.presentation()?.strokeEnd ?? leftInk.strokeEnd
        setInkStrokeEnd(1)
        guard BearyMotion.animated(true), current < 1 else { return }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = current
        draw.toValue = 1
        draw.duration = 0.6 // beary-lint: allow
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        leftInk.add(draw, forKey: "inkDraw")
        rightInk.add(draw, forKey: "inkDraw")
        startBoil()
    }

    /// 橙墨向心绘制：左右同时从最外侧往中间画 1.6s，CSS ease
    /// 曲线 (0.25,0.1,0.25,1)，停终点；boil 离散微颤线字同动。
    /// 减动效／低电量：不 boil，橙墨进度推进保留（规格）。
    private func startInkAnimation() {
        inkStartTime = CACurrentMediaTime()
        setInkStrokeEnd(1)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = 0
        draw.toValue = 1
        draw.duration = 1.6 // beary-lint: allow
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
        leftInk.add(draw, forKey: "inkDraw")
        rightInk.add(draw, forKey: "inkDraw")
        startBoil()
    }

    /// boil 无限微颤唯一入口：常驻动画统一门控（减动效／低电量
    /// 不抖），橙墨有限绘制不受此门影响、照常推进。
    private func startBoil() {
        guard BearyMotion.allowsPersistentAnimation else { return }
        let boil = CAKeyframeAnimation(keyPath: "transform.translation.y")
        boil.values = [0.0, 0.6, -0.4]
        boil.keyTimes = [0.0, 0.5, 1.0]
        boil.calculationMode = .discrete
        boil.duration = 0.34 // beary-lint: allow
        boil.repeatCount = .infinity
        boil.isRemovedOnCompletion = false
        for line in [leftBase, rightBase, leftInk, rightInk] {
            line.add(boil, forKey: "boil")
        }
        // 字跟线同相位一起抖（Li 2026-12-16）：同一 boil 动画
        // 挂 label 层，不另加一套抖动。
        label.layer.add(boil, forKey: "boil")
    }

    private func stopBoil() {
        for line in [leftBase, rightBase, leftInk, rightInk] {
            line.removeAnimation(forKey: "boil")
        }
        label.layer.removeAnimation(forKey: "boil")
    }

    func stopSyncingAnimation() {
        stopBoil()
    }

    /// 待同步计数变化时字（含橙点）轻弹一次（150ms 放大回弹）。
    func bounceLabel() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIView.animate(withDuration: 0.075, delay: 0, // beary-lint: allow
                       options: [.curveEaseOut, .allowUserInteraction],
                       animations: { self.label.transform = CGAffineTransform(scaleX: 1.12, y: 1.12) },
                       completion: { _ in
                           UIView.animate(withDuration: 0.075, delay: 0, // beary-lint: allow
                                          options: [.curveEaseIn, .allowUserInteraction]) {
                               self.label.transform = .identity
                           }
                       })
    }

    /// 同步完成收尾：橙墨没画满（显示不足 1.6s）不瞬间跳满，
    /// 剩余进度 .35s 平滑画满再回调切「已同步」；已画满直接回调。
    func finishInkAnimation(completion: @escaping () -> Void) {
        stopBoil()
        let elapsed = CACurrentMediaTime() - inkStartTime
        guard kind == .syncing, elapsed < 1.6,
              !UIAccessibility.isReduceMotionEnabled else {
            setInkStrokeEnd(1)
            completion()
            return
        }
        let current = leftInk.presentation()?.strokeEnd ?? 1
        setInkStrokeEnd(1)
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = current
        draw.toValue = 1
        draw.duration = 0.35 // beary-lint: allow
        draw.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        leftInk.add(draw, forKey: "inkDraw")
        rightInk.add(draw, forKey: "inkDraw")
        CATransaction.commit()
    }

    /// 轻抖一次（.4s ±3pt，keyTimes 0/.25/.75/1 easeInOut）：
    /// 待同步点按与失败首次出现；减动效不抖。
    func shake() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = [0.0, -3.0, 3.0, 0.0]
        anim.keyTimes = [0.0, 0.25, 0.75, 1.0]
        anim.duration = 0.4 // beary-lint: allow
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        // additive：叠在抽屉位移上抖，不把缝线拽回原位。
        anim.isAdditive = true
        layer.add(anim, forKey: "seamShake")
    }

    /// 按压反馈：全宽缝线只轻缩不抢 alpha，0.12 秒；减动效只淡字。
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if UIAccessibility.isReduceMotionEnabled {
                label.alpha = isHighlighted ? 0.6 : 1
                return
            }
            applyCombinedTransform(animated: true)
        }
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
        leftBase.lineDashPattern = kind == .pending ? [5, 5] : nil
        rightBase.lineDashPattern = kind == .pending ? [5, 5] : nil
        let ink = Self.inkColor.resolvedColor(with: trait)
        leftInk.strokeColor = ink.cgColor
        rightInk.strokeColor = ink.cgColor
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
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
        for line in [leftBase, leftInk] { line.frame = bounds }
        for line in [rightBase, rightInk] { line.frame = bounds }
        // 过拉形变：手绘起伏随形变量放大，线在原地变活泼，
        // 组件位置与尺寸不变。
        let amplitude = 1 + 0.6 * min(1, max(0, pullMorph))
        leftBase.path = Self.leftPath(width: leftWidth, midY: bounds.midY, amplitude: amplitude).cgPath
        leftInk.path = Self.leftPath(width: leftWidth, midY: bounds.midY, amplitude: amplitude).cgPath
        rightBase.path = Self.rightBasePath(width: rightWidth, midY: bounds.midY, originX: rightX, amplitude: amplitude).cgPath
        rightInk.path = Self.rightInkPath(width: rightWidth, midY: bounds.midY, originX: rightX, amplitude: amplitude).cgPath
        CATransaction.commit()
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

    private static func rightBasePath(width w: CGFloat, midY: CGFloat, originX: CGFloat, amplitude: CGFloat = 1) -> UIBezierPath {
        let p = UIBezierPath()
        guard w > 4 else { return p }
        let x: (CGFloat) -> CGFloat = { originX + ($0 / 120.0) * w }
        let y: (CGFloat) -> CGFloat = { midY + ($0 - 3.0) * amplitude }
        p.move(to: CGPoint(x: x(1), y: y(3.0)))
        p.addCurve(to: CGPoint(x: x(119), y: y(3.4)),
                   controlPoint1: CGPoint(x: x(35), y: y(4.2)),
                   controlPoint2: CGPoint(x: x(70), y: y(2.4)))
        return p
    }

    /// 右橙墨方向相反（起点右外侧、终点中间），strokeEnd 0→1
    /// 即从右往中间画；控制点与底线微错位是原型手绘质感，保留。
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
