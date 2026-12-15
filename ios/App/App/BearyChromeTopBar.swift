import UIKit

// audit batch3 H: chrome geometry single source (unchanged values)
enum BearyChromeMetrics {
    static let bottomBarWidth: CGFloat = 192
    static let bottomBarHeight: CGFloat = 58
    static let fabSize: CGFloat = 56
    static let bannerHeight: CGFloat = 36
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

    /// 底栏分段图标：与旧钮同源（资产优先、官方资源回退），统一缩到 24pt（旧钮图标尺寸），
    /// template 模式不变；两源皆空时返回空白图以保三段不断——空白只是空位，
    /// 不是绘制的替代图标（缺图时该段图标位留空，见 PR 残留风险）。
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
            top.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topHeight,
        ])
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
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 79),
            logo.heightAnchor.constraint(equalToConstant: 28),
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
        NSLayoutConstraint.activate([
            login.heightAnchor.constraint(equalToConstant: 40),
            login.widthAnchor.constraint(greaterThanOrEqualToConstant: login.bounds.width + 30),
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
        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            topStack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            topStack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topStack.heightAnchor.constraint(equalToConstant: 60),
        ])
        // ---- 底栏：官方分段选择器，只留本体（Li 2026-12-14 定 B 方案）----
        // 玻璃衬底＋高光拉伸、水珠跟手填色覆盖层三层自绘拆除，
        // 渐变模糊垫按 v2 收窄保留（见下方 blurPad）：iOS 26 分段器自带液态玻璃与选中 pill，低版本靠系统
        // 自带轨道底色保可读性，不再 clear 透出衬底。BearyHit44SegmentedControl
        // 仅扩热区至 44pt；两段等宽、纯图标 24pt；宽 192、高 58、
        // 底距安全区 6。选中填色静态换图，见 refreshBottomSegmentIcons。
        // 消息页（Li 2026-11-03 定）：底栏第 3 段由“好友”改叫“消息”、图标换气泡
        //（icon_comment）。底栏顺序（第十轮审计 VI，规范第 157 行）：
        // 时间线、首页、消息、我的。
        // 好友列表页仍保留，由消息页顶栏用户列表钮进入。
        let seg = BearyHit44SegmentedControl(items: tabOutlineIcons.map { segmentIcon(named: $0.0, officialFallback: $0.1) })
        seg.apportionsSegmentWidthsByContent = false
        // 不设 backgroundColor：系统轨道底色即底栏底（iOS 26 玻璃、
        // 低版本系统灰轨），拆衬底后靠它保可读性。
        // 图标明暗统一（2026-12-08）：未选段图标显式次级灰，不再继承 window tint。
        seg.tintColor = BearyColors.gray
        // 选中格：深色保持 bg 52% 不动；浅色改墨 12%——原 bg 52% 在浅色下近白、选中态看不清。
        // 选中指示器与阴影只用系统自带的那一层（Li 2026-12-13 定：去掉自绘胶囊，
        // 不再盖系统指示器，避免两层选中阴影叠在一起）。
        seg.selectedSegmentTintColor = Self.bottomSelectedTintColor
        seg.selectedSegmentIndex = 0
        // 审计第三轮无障碍：整栏单名“底栏”改为每段各一名（时间线/回顾），
        // 当前段带 .selected；分段器本身不再作为读屏元素，避免与代理重复。
        seg.isAccessibilityElement = false
        let segmentNames = [
            NSLocalizedString("memory.tab.timeline", comment: ""),
            NSLocalizedString("memory.tab.review", comment: ""),
        ]
        seg.accessibilityElements = segmentNames.enumerated().map { index, name in
            let element = BottomSegmentAccessibilityElement(accessibilityContainer: seg)
            element.segmentIndex = index
            element.segmentName = name
            element.segmentControl = seg
            element.onActivate = { [weak self] tapped in self?.activateBottomSegment(tapped) }
            return element
        }
        // 初始 alpha 0（栏藏起），元素同步隐藏，随 setBarsVisible 翻转。
        seg.accessibilityElementsHidden = true
        seg.addTarget(self, action: #selector(bottomSegmentChanged), for: .valueChanged)
        // 重拍：点已选段不发 valueChanged，故走分段器自身的 begin/endTracking
        //（BearyHit44SegmentedControl.onRetapCurrentSegment）；此前挂在分段器上的
        // UITapGestureRecognizer + .touchDown 快照在真机上从不触发，见该类注释。
        seg.onRetapCurrentSegment = { [weak self] index in self?.retapBottomSegment(index) }
        // 渐变模糊垫 v2（Li 2026-12-14 19:16 要保留渐变模糊、19:20 定
        // 底边最强向上渐弱）：先于分段器入层级（垫在胶囊后方、页内容
        // 上方）；宽＝胶囊宽＋两侧羽化，高 padHeight 贴屏幕底边；
        // 初始 alpha 0 随 setBarsVisible 翻转，不拦截触摸。
        let blurPad = BearyProgressiveBlur.pad(fade: .up)
        blurPad.alpha = 0
        blurPad.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(blurPad)
        bottomBlurPad = blurPad
        NSLayoutConstraint.activate([
            blurPad.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            blurPad.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            blurPad.widthAnchor.constraint(
                equalToConstant: BearyChromeMetrics.bottomBarWidth
                    + BearyProgressiveBlur.featherWidth * 2),
            blurPad.heightAnchor.constraint(equalToConstant: BearyProgressiveBlur.padHeight),
        ])
        seg.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(seg)
        bottomSegmented = seg
        refreshBottomSegmentIcons()
        seg.alpha = 0
        seg.isUserInteractionEnabled = false
        NSLayoutConstraint.activate([
            seg.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            seg.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.tightGap),
            seg.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.bottomBarWidth),
            seg.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.bottomBarHeight),
        ])
        // 悬浮写日记钮（2026-12-09 Li 定：＋ 不占段，改回右下角圆形橙色悬浮钮，
        // 跟 X 的发帖钮一样；2026-12-14 Li 真机纠正：外层圆须是苹果官方
        // 液态玻璃）：56 圆走 BearyGlassButton 官方玻璃（iOS 26+
        // UIGlassEffect 橙 tint＋interactive 按压形变、capsule 定形，低版本
        // 降级系统毛玻璃，减透明度回退实色橙），与编辑器保存胶囊同配方；
        // 此前是实色橙底＋L1 三层影（深色另带 0.5pt 白边），读作套了一层
        // 玻璃壳——玻璃钮不叠多层影，L1 与白边一并去掉，分离感靠玻璃
        // 自身边缘。onBrand ＋ 不变（橙底前景走 onBrand，白字在橙底上
        // 对比不够）；位置在底栏右上 16pt；初始 alpha 0＋不可点，
        // 随 setBarsVisible 翻转（与分段器同口径）。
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
        NSLayoutConstraint.activate([
            fab.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            fab.bottomAnchor.constraint(equalTo: seg.topAnchor, constant: -BearySpace.lg),
            fab.widthAnchor.constraint(equalToConstant: BearyChromeMetrics.fabSize),
            fab.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.fabSize),
        ])
        // 同步状态缝线（Li 2026-12-14 定 Gemini 手绘缝线版）：顶栏下方
        // 手绘横线嵌状态字，慢同步／待同步／失败才浮现，见 buildSyncSeam。
        buildSyncSeam()
        // 开发者模式横幅（2026-11-08 新增）：36pt 橙条，平时隐藏；见 buildDevBanner。
        buildDevBanner()
        // P0-3：离线横幅与开发者横幅同挂点，见 buildOfflineBanner。
        buildOfflineBanner()
        // 时间线抽屉（空壳子）：装 child VC 并挂左边缘手势，见 installTimelineDrawerIfNeeded。
        installTimelineDrawerIfNeeded()
    }

    // MARK: - 同步状态缝线（Li 2026-12-14 定 Gemini 手绘缝线版，
    // 2026-12-15 确认实施，替代顶栏云图标 #3526）

    /// 建缝线：顶栏正下方 6pt、左右各留 20pt 与顶栏内容对齐，
    /// 占固定留白区浮现／消失不推列表；热区高 36pt 以线为中心。
    /// 首帧藏，状态广播／登录态确认后再按快照显隐，免冷启动闪现。
    func buildSyncSeam() {
        let seam = BearySyncSeamView()
        seam.isHidden = true
        seam.alpha = 0
        seam.isUserInteractionEnabled = false
        seam.accessibilityElementsHidden = true
        seam.translatesAutoresizingMaskIntoConstraints = false
        seam.addTarget(self, action: #selector(didTapSyncSeam), for: .touchUpInside)
        view.addSubview(seam)
        syncSeamView = seam
        NSLayoutConstraint.activate([
            seam.topAnchor.constraint(equalTo: topGlass.bottomAnchor, constant: -12),
            seam.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: BearySpace.xl),
            seam.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -BearySpace.xl),
            seam.heightAnchor.constraint(equalToConstant: 36),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleSyncSeamStatePublished(_:)),
            name: .bearySyncStateDidPublish, object: nil
        )
        refreshSyncSeam()
    }

    /// 同步态广播：只认当前展示账号（登录号或游客桶）那条，
    /// 旧账号在途轮次不刷缝线；身份未确认不冒充游客。
    @objc func handleSyncSeamStatePublished(_ note: Notification) {
        guard let accountId = note.userInfo?["accountId"] as? Int,
              accountId == BearyEntrySync.shared.displayAccountId else { return }
        refreshSyncSeam()
    }

    /// 缝线显隐状态机（Gemini 定版）：已同步／纯本地不显示；
    /// 同步中先等 2.5 秒，慢同步才浮现「同步中…」，快同步全程
    /// 不冒线；浮现过才在完成时显「已同步」停 0.8 秒淡出；
    /// 待同步（已定真实同步路却还没同步成功）灰虚线常驻；
    /// 失败砖红实线常驻。待同步／失败点按进同步页（冲突副本
    /// 入口也在同步页，Li 2026-12-15 定版只留那一处）。
    func refreshSyncSeam() {
        guard let seam = syncSeamView else { return }
        let sync = BearyEntrySync.shared
        guard sync.displayAccountId != nil else {
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            hideSyncSeam(seam)
            return
        }
        switch sync.displaySyncState {
        case .syncing:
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
            }
        case .synced:
            cancelSyncSeamDelay()
            if syncSeamShownSyncing {
                syncSeamShownSyncing = false
                showSyncSeam(seam, kind: .synced, text: sync.displaySyncState.displayText)
                // 停留计时可取消：状态再变（show/hide 都会取消旧
                // 计时）不让这一轮的 0.8 秒藏掉后来的缝线。
                let linger = DispatchWorkItem { [weak self] in
                    guard let self, let seam = self.syncSeamView else { return }
                    self.syncSeamLingerWork = nil
                    guard BearyEntrySync.shared.displaySyncState == .synced else { return }
                    self.hideSyncSeam(seam)
                }
                syncSeamLingerWork = linger
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: linger)
            } else {
                hideSyncSeam(seam)
            }
        case .failed:
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            showSyncSeam(seam, kind: .failed,
                         text: NSLocalizedString("settings.sync_seam.failed_retry", comment: ""))
        case .usingLocal:
            cancelSyncSeamDelay()
            syncSeamShownSyncing = false
            if sync.currentRoadKind != .local {
                let text = syncSeamPendingCount > 0
                    ? String(format: NSLocalizedString("settings.sync_seam.pending_count", comment: ""), syncSeamPendingCount)
                    : NSLocalizedString("settings.sync_seam.pending", comment: "")
                showSyncSeam(seam, kind: .pending, text: text)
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
                self.syncSeamPendingCount = count
                self.refreshSyncSeam()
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
    /// 且文案未变时幂等不重播；文案变化走 0.12 秒交叉淡化换字，
    /// 不硬切。顶栏收起时目标态仍为展示、alpha 0 且不可点，
    /// 顶栏恢复时由 setHeaderVisible 按目标态淡回。
    private func showSyncSeam(_ seam: BearySyncSeamView, kind: BearySyncSeamView.Kind, text: String) {
        cancelSyncSeamLinger()
        let wasVisible = syncSeamWantsVisible
        syncSeamWantsVisible = true
        seam.accessibilityLabel = NSLocalizedString("settings.sync.title", comment: "") + " " + text
        seam.isHidden = false
        seam.isUserInteractionEnabled = headerVisible
        seam.accessibilityElementsHidden = !headerVisible
        let target: CGFloat = headerVisible ? 1 : 0
        if wasVisible, seam.matches(kind: kind, text: text), seam.alpha == target {
            return
        }
        if wasVisible, headerVisible, !UIAccessibility.isReduceMotionEnabled {
            // 换字过渡：configure 进动画块，旧画面快照才是旧字；
            // 线与字一起交叉淡化，alpha 本体不动（模型值已是 1）。
            UIView.transition(with: seam, duration: 0.12, // beary-lint: allow
                              options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction],
                              animations: { seam.configure(kind: kind, text: text) })
            if seam.alpha != target {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.beginFromCurrentState, .allowUserInteraction]) {
                    seam.alpha = target
                }
            }
            return
        }
        seam.configure(kind: kind, text: text)
        if UIAccessibility.isReduceMotionEnabled {
            seam.alpha = target
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                seam.alpha = target
            }
        }
    }

    /// 隐藏缝线：目标态先落 hidden，触摸/读屏立即关（淡出中途
    /// 无隐形热区）；完成回调只认目标态仍为 hidden 才真正藏，
    /// 不查 alpha——被 show 打断或顶栏切换都不复活/误藏。
    private func hideSyncSeam(_ seam: BearySyncSeamView) {
        cancelSyncSeamLinger()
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
        UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                       options: [.beginFromCurrentState, .allowUserInteraction],
                       animations: { seam.alpha = 0 },
                       completion: { [weak self] finished in
                           guard finished, let self, !self.syncSeamWantsVisible else { return }
                           seam.isHidden = true
                       })
    }

    /// 缝线点按进同步页：状态详情、立即同步、冲突副本入口都在
    /// 那页（与设置里同步行同款全屏 + EdgeDismiss）。
    @objc func didTapSyncSeam() {
        let vc = BearySyncSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        syncPageEdgeDismiss = edgeDismiss
        present(vc, animated: BearyMotion.animated(true))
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
        label.translatesAutoresizingMaskIntoConstraints = false
        banner.addSubview(label)
        banner.isAccessibilityElement = true
        banner.accessibilityLabel = NSLocalizedString("offline.banner_showing_cached", comment: "")

        let top = banner.topAnchor.constraint(equalTo: view.topAnchor, constant: view.safeAreaInsets.top + (headerVisible ? 108 : 0) + BearyDeveloperMode.shared.devBannerInset)
        offlineBannerTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.bannerHeight),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
        ])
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

        let top = banner.topAnchor.constraint(equalTo: view.topAnchor, constant: view.safeAreaInsets.top + (headerVisible ? 60 : 0))
        devBannerTopConstraint = top
        NSLayoutConstraint.activate([
            top,
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            banner.heightAnchor.constraint(equalToConstant: BearyChromeMetrics.bannerHeight),
            label.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            enterButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -8),
            enterButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -8),
            closeButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 36),
            closeButton.heightAnchor.constraint(equalToConstant: 36),
        ])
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
        let offset = view.safeAreaInsets.top + (headerVisible ? 60 : 0)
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
    /// 顺序须为：页 < 顶栏 < 模糊垫 < 底栏分段器 < FAB < 提亮层。
    func bringChromeToFront() {
        if let top = topGlass { view.bringSubviewToFront(top) }
        if let seam = syncSeamView { view.bringSubviewToFront(seam) }
        if let banner = devBannerView { view.bringSubviewToFront(banner) }
        if let pad = bottomBlurPad { view.bringSubviewToFront(pad) }
        if let seg = bottomSegmented { view.bringSubviewToFront(seg) }
        if let fab = composeFabButton { view.bringSubviewToFront(fab) }
        // 深色提亮层恒在内容最前（盖页＋栏＋FAB 统一提亮、无接缝；不挡触摸）。
        if let lighten = drawerHomeLightenView { view.bringSubviewToFront(lighten) }
        // 时间线抽屉在最下层（压在内容下面；关着时视图 hidden，不挡触摸）。
        if let drawerView = timelineDrawerVC?.view { view.sendSubviewToBack(drawerView) }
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

    /// 底栏组（分段器＋悬浮 +）最终 transform：抽屉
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
        // 强制显示调用至此即按新规则收敛：他页只恢复底栏分段器，不恢复 header；
        // A1-1（搜索回首页不打断顶栏动画）：若再以 animated:false 调 setHeaderVisible，
        // 会立即 layoutIfNeeded 把 showPage 刚启动的 0.26s 顶栏动画首帧硬切到终态；
        // 目标与当前 headerVisible 一致时跳过（动画继续走完），底栏恢复仍按原口径走。
        let headerTarget = visible && currentPage == .timeline
        if headerTarget != headerVisible {
            setHeaderVisible(headerTarget, animated: animated)
        }
        let applyBars = {
            if let seg = self.bottomSegmented {
                seg.alpha = visible ? 1 : 0
                seg.accessibilityElementsHidden = !visible
                seg.transform = self.chromeBottomBarTransform()
            }
            // 渐变模糊垫随栏同显隐、同位移（与分段器同口径）。
            self.bottomBlurPad?.alpha = visible ? 1 : 0
            self.bottomBlurPad?.transform = self.chromeBottomBarTransform()
            // 悬浮写日记钮随栏同显隐、同位移（与分段器同口径）。
            self.composeFabButton?.alpha = visible ? 1 : 0
            self.composeFabButton?.transform = self.chromeBottomBarTransform()
        }
        if !animated || UIAccessibility.isReduceMotionEnabled {
            applyBars()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: applyBars)
        }
        bottomSegmented?.isUserInteractionEnabled = visible
        composeFabButton?.isUserInteractionEnabled = visible
    }


    /// 栏显隐容器 API（清单第 2 项容器侧）：时间线／个人主页的滚动回调调此方法；
    /// 52 批：hidden=false 时底栏分段器恢复，header 只在时间线恢复（他页恒收起）；hidden=true 时 header 高度塌掉 + 底栏藏起。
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

    /// 底栏分段切换：只在选段变化时触发（点已选段不触发）；两段都是页
    ///（时间线／回顾，Li 2026-12-13 定去掉记忆页），沿用旧钮的导航调用。
    @objc func bottomSegmentChanged() {
        let selected = bottomSegmented.selectedSegmentIndex
        // 切段 selection（Li 2026-12-13 22:26 振动再多来点）：只在真切换
        // 时触发；重拍已选段走 retapBottomSegment 的 press，不叠震。
        if selected == 0 || selected == 1 { BearyHaptics.selection() }
        refreshBottomSegmentIcons()
        switch selected {
        case 0: didTapTimeline()
        case 1: didTapMe()
        default: break
        }
    }


    /// 底栏读屏代理点按：与点分段器同路——切段走 valueChanged，点已选段走重拍。
    func activateBottomSegment(_ index: Int) {
        guard let seg = bottomSegmented else { return }
        if seg.selectedSegmentIndex == index {
            switch index {
            case 0: didTapTimeline()
            case 1: didTapMe()
            default: break
            }
        } else {
            seg.selectedSegmentIndex = index
            bottomSegmentChanged()
        }
    }

    /// 底栏重拍：点已选段（valueChanged 不发）回顶／刷新，入口见
    /// BearyHit44SegmentedControl.onRetapCurrentSegment；切段时不触发，
    /// 切换只由 valueChanged 处理一次。重拍路径与旧钮完全一致
    ///（didTap* → showPage/goTab 的重拍分支：回顶再刷新）。
    func retapBottomSegment(_ index: Int) {
        // W6：重拍（点已选段）补 .light；切段时本分支不触发，不与上条重叠。
        BearyHaptics.press()
        switch index {
        case 0: didTapTimeline()
        case 1: didTapMe()
        default: break
        }
    }

    // F4 深链入口（SceneDelegate 调用）：BearyRoute.parse 命中则 navigator.open，
    // 未命中返回 false 由调用方走旧桥。parse 签名见 BearyNavigator.swift（static func parse(url: URL) -> BearyRoute?）。
    func handleDeepLink(url: URL) -> Bool {
        guard let route = BearyRoute.parse(url: url) else { return false }
        openRouteWhenReady(route)
        return true
    }

    /// 深链／通知落点门：冷启动锁未解先排队、解锁后执行（SceneDelegate
    /// onUnlocked 调 flushPendingDeepLink）；已有 modal 时先收起再落点，
    /// 不叠页、不静默吞。编辑器在栈时不强关（草稿在写）：排队等它
    /// 关闭后由 flush 重试（presentComposer 自带已呈现守卫，.editor
    /// 落点排队后执行也是 no-op，不叠第二层编辑器）。
    private func openRouteWhenReady(_ route: BearyRoute) {
        if BearyAppLockManager.shared.isColdLocked {
            pendingDeepLinkRoute = route
            return
        }
        if presentedViewController != nil {
            if isComposerPresented() {
                pendingDeepLinkRoute = route
                schedulePendingDeepLinkRetry()
                return
            }
            dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                self?.navigator.open(route)
            }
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
            } else if self.isComposerPresented() {
                self.schedulePendingDeepLinkRetry()
            } else {
                self.flushPendingDeepLink()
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
            if BearyAppLockManager.shared.isColdLocked {
                pendingDeepLinkRoute = .trash
            } else if presentedViewController != nil && !isComposerPresented() {
                dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                    self?.presentTrash()
                }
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
            let visible = corpus.filter { !$0.isFaceLocked && !$0.isArchived }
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
        guard let dayKey = dayKey else { return nil }
        let parts = dayKey.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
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
            let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
            for name in names where name.hasSuffix(".json") {
                let dayKey = String(name.dropLast(".json".count))
                let parts = dayKey.split(separator: "-")
                guard parts.count == 3,
                      parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
                      parts.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { continue }
                dayKeys.insert(dayKey)
            }
        }
        return dayKeys.flatMap { BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: $0) ?? [] }
    }
}

/// 同步状态缝线视图（Gemini 手绘缝线定版）：左段手绘线 + 中间
/// 状态字 + 右段手绘线，字两侧各断开 8pt。线带轻微手绘抖动
/// （正弦微弯、两端收尖的观感靠圆头），待同步走虚线、同步中
/// 橙线、失败砖红线、已同步橙线合拢。只绘线与字，底透明，
/// 浮在顶栏下方留白区，不占布局高度。
final class BearySyncSeamView: UIControl {
    enum Kind { case syncing, synced, pending, failed }

    private var kind: Kind = .pending
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isAccessibilityElement = true
        accessibilityTraits = .button
        label.font = BearyDynamicType.captionFont()
        label.adjustsFontForContentSizeCategory = true
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 当前是否已是该状态字（同文案重复广播幂等判断）。
    func matches(kind: Kind, text: String) -> Bool {
        self.kind == kind && label.text == text
    }

    /// 配置状态字；返回是否真变了（同文案重复广播不重绘、
    /// 不触发换字过渡）。
    @discardableResult
    func configure(kind: Kind, text: String) -> Bool {
        let changed = self.kind != kind || label.text != text
        self.kind = kind
        label.text = text
        switch kind {
        case .syncing, .synced:
            label.textColor = BearyColors.gray
        case .pending:
            label.textColor = BearyColors.gray
        case .failed:
            label.textColor = BearyColors.destructiveText
        }
        setNeedsDisplay()
        setNeedsLayout()
        return changed
    }

    /// 按压反馈（2026-12-15 可补充④）：全宽缝线只轻缩不抢
    /// alpha（alpha 归显隐状态机），0.12 秒；减动效只淡字。
    /// 松手/取消/滑出由 UIControl 的 isHighlighted 自动回落。
    override var isHighlighted: Bool {
        didSet {
            guard isHighlighted != oldValue else { return }
            if UIAccessibility.isReduceMotionEnabled {
                label.alpha = isHighlighted ? 0.6 : 1
                return
            }
            UIView.animate(withDuration: 0.12, delay: 0, // beary-lint: allow
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
                self.transform = self.isHighlighted
                    ? CGAffineTransform(scaleX: 0.99, y: 0.94)
                    : .identity
            }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        let midY = bounds.midY
        let textWidth = label.intrinsicContentSize.width
        let gap: CGFloat = BearySpace.sm
        let leftEnd = bounds.midX - textWidth / 2 - gap
        let rightStart = bounds.midX + textWidth / 2 + gap
        let color: UIColor
        switch kind {
        case .syncing, .synced:
            color = BearyColors.orange
        case .pending:
            color = BearyColors.gray.withAlphaComponent(0.45)
        case .failed:
            color = BearyColors.destructiveText
        }
        color.setStroke()
        drawHandLine(from: bounds.minX, to: leftEnd, midY: midY)
        drawHandLine(from: rightStart, to: bounds.maxX, midY: midY)
        if kind == .pending {
            // 待同步橙点缀在字前（定版「• 待同步」），点随字宽走。
            BearyColors.orange.setFill()
            let dotR: CGFloat = 2.5
            let dotCenter = CGPoint(x: bounds.midX - textWidth / 2 - gap / 2, y: midY)
            UIBezierPath(ovalIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR,
                                        width: dotR * 2, height: dotR * 2)).fill()
        }
    }

    /// 手绘线：沿 x 每 6pt 一个点、y 带 ±0.6pt 正弦微弯，
    /// 待同步虚线（5 实 4 空），其余实线；线宽 2 圆头。
    private func drawHandLine(from startX: CGFloat, to endX: CGFloat, midY: CGFloat) {
        guard endX > startX + 4 else { return }
        let path = UIBezierPath()
        path.lineWidth = 2
        path.lineCapStyle = .round
        if kind == .pending {
            path.setLineDash([5, 4], count: 2, phase: 0)
        }
        var x = startX
        path.move(to: CGPoint(x: x, y: midY))
        while x < endX {
            x = min(x + 6, endX)
            let wobble = sin((x - startX) / 14) * 0.6
            path.addLine(to: CGPoint(x: x, y: midY + wobble))
        }
        path.stroke()
    }
}
