import UIKit

// O-2 拆分：导航／阴影／动效／键盘／Sheet／玻璃／44pt 热区（自 BearyNativeCommon.swift 纯搬移，零行为变化）


/// 导航栏左返回钮（地图等页共用）：有图用 icon_back 图、无图用「返回」文字；
/// 图标 fallback 口径只定这一处，两页不再各写一份 if/else。
enum BearyNavigation {
    static func backItem(target: Any?, action: Selector) -> UIBarButtonItem {
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            let item = UIBarButtonItem(image: backImage, style: .plain, target: target, action: action)
            item.tintColor = BearyColors.ink
            return item
        }
        let item = UIBarButtonItem(title: NSLocalizedString("topbar.back", comment: ""), style: .plain, target: target, action: action)
        item.tintColor = BearyColors.ink
        return item
    }
}


/// 阴影 token（视觉清单 Grok 项 2；2026-12-14 统一优化批1改暖灰＋三层档）：
/// hairline 用于搜索框、callout；raised 用于 FAB、新内容条、居中弹层、底 sheet；
/// focused 为聚焦态。旧三档签名与数值（opacity／radius／offset）不动，
/// 只把影色由纯黑改暖灰 rgb(68,64,60)——纯黑影压在暖白底上发脏。
/// 新增 L1（卡片／悬浮件）三层档见 applyL1；旧单层档仍有调用（搜索框／聚焦／
/// 登录卡／系统 sheet），且列表 cell 禁用三层档，故旧档保留不删。
/// CALayer shadowRadius 取 CSS blur 一半（本仓既有口径，见 BearySheetChrome
/// 注释）：统一口径三层写作 y/blur/spread/opacity，落到 radius 时除以 2。
enum BearyShadow {
    /// 暖灰影色 rgb(68,64,60)，浅色三层与旧三档共用。
    static var warmGrayColor: CGColor {
        UIColor(red: 68.0 / 255.0, green: 64.0 / 255.0, blue: 60.0 / 255.0, alpha: 1).cgColor
    }
    /// 深色下旧单层档与 L1 同口径：黑影 opacity .24（UI133 N18）；
    /// 浅色数值不变。trait 由调用方传宿主视图的，切换时须重 apply。
    private static func shadowStyle(trait: UITraitCollection, lightOpacity: Float) -> (CGColor, Float) {
        trait.userInterfaceStyle == .dark ? (UIColor.black.cgColor, 0.24) : (warmGrayColor, lightOpacity)
    }
    static func applyHairline(to layer: CALayer, trait: UITraitCollection = .current) {
        let style = shadowStyle(trait: trait, lightOpacity: 0.08)
        layer.shadowColor = style.0
        layer.shadowOpacity = style.1
        layer.shadowRadius = 4
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }
    static func applyRaised(to layer: CALayer, trait: UITraitCollection = .current) {
        let style = shadowStyle(trait: trait, lightOpacity: 0.12)
        layer.shadowColor = style.0
        layer.shadowOpacity = style.1
        layer.shadowRadius = 8
        layer.shadowOffset = CGSize(width: 0, height: 2)
    }
    /// 聚焦阴影（2026-11-07 微明度定版：聚焦态不再画蓝边，改走本档外阴影，
    /// 比 raised 强一档；与 applyRaised／applyHairline 同形）。
    // audit batch3 H: welcome login-card shadow (unchanged values)
    static func applyCard(to layer: CALayer, trait: UITraitCollection = .current) {
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = trait.userInterfaceStyle == .dark ? 0.24 : 0.12
        layer.shadowRadius = 40
        layer.shadowOffset = CGSize(width: 0, height: 12)
    }
    // audit batch3 H: annual-report card shadow color (unchanged value)
    static var annualCardShadowColor: CGColor {
        UIColor(red: 180 / 255, green: 120 / 255, blue: 60 / 255, alpha: 1).cgColor
    }
    static func applyFocused(to layer: CALayer, trait: UITraitCollection = .current) {
        let style = shadowStyle(trait: trait, lightOpacity: 0.16)
        layer.shadowColor = style.0
        layer.shadowOpacity = style.1
        layer.shadowRadius = 12
        layer.shadowOffset = CGSize(width: 0, height: 4)
    }

    // MARK: 三层档 L1／L2（2026-12-14 批1新增）

    /// 一层影的参数：offsetY／blur（CSS 口径，radius 取半）／spread（负值内缩）／opacity。
    private struct LayerSpec {
        let offsetY: CGFloat
        let blur: CGFloat
        let spread: CGFloat
        let opacity: Float
    }

    /// L1 三层（y/blur/spread/opacity）：1/2/0/.05、4/8/-2/.05、10/20/-6/.06。
    private static let l1Specs: [LayerSpec] = [
        LayerSpec(offsetY: 1, blur: 2, spread: 0, opacity: 0.05),
        LayerSpec(offsetY: 4, blur: 8, spread: -2, opacity: 0.05),
        LayerSpec(offsetY: 10, blur: 20, spread: -6, opacity: 0.06),
    ]

    /// 子层 name 前缀，兼存 spread 与 cornerRadius 供 updateLayeredShadow
    /// 重算 shadowPath（格式 bearyLayeredShadow|<spread>|<cornerRadius>），
    /// 不引入 associated object。
    private static let layeredNamePrefix = "bearyLayeredShadow|"

    /// L1 三层暖灰影（卡片／悬浮件）。CALayer 一层一影，三层靠 3 个子层
    /// 叠在宿主 layer 最底下（insertSublayer at 0），宿主自身 shadow 清零防双影。
    /// 调用方须知：
    /// - 宿主 view 的 layer.masksToBounds 须为 false，否则子层影被裁掉；
    ///   宿主内容要裁圆角时把裁剪放内层子 view，不要裁宿主本身。
    /// - 子层 frame／shadowPath 按 apply 时的 bounds 算，bounds 变了不会自己跟：
    ///   调用方在 layoutSubviews 里调 updateLayeredShadow(on:) 跟随
    ///   （滚动列表 cell 禁用本档，三子层＋path 重算滚动时太贵，列表走旧单层档）。
    /// - 深浅按 apply 时 traitCollection 判定：深色只建单层黑影 opacity .24
    ///   （取中层几何）＋悬浮边 0.5pt 白 8%（统一口径，面阶梯靠调用方
    ///   surface 档）；浅色无边。深浅切换后须重新 apply
    ///   （traitCollectionDidChange 里调），updateLayeredShadow 只跟 frame、不换档。
    /// - apply 同步把宿主 layer.cornerRadius 设为传入值（边框与背景圆角
    ///   与影形一致；调用方原先写 999 全圆的，半高数值视觉等价）。
    /// - 重复 apply 先清旧子层再建，不叠加；不用时 removeLayeredShadow(from:)。
    static func applyL1(to view: UIView, cornerRadius: CGFloat) {
        applyLayered(specs: l1Specs, to: view, cornerRadius: cornerRadius)
    }

    private static func applyLayered(specs: [LayerSpec], to view: UIView, cornerRadius: CGFloat) {
        removeLayeredShadow(from: view)
        // 宿主自身影清零：三层全走子层，免旧单层影叠加。
        view.layer.shadowOpacity = 0
        view.layer.shadowPath = nil
        view.layer.cornerRadius = cornerRadius
        let isDark = view.traitCollection.userInterfaceStyle == .dark
        // 深色悬浮边（统一口径 0.5pt 白 8%）：深色不叠多层，边界靠
        // 面阶梯＋本边＋单层黑影；浅色边宽清零，边界靠三层暖灰影。
        // 边色走 bearyDynamicBorderColor 集中重刷，深浅切换重 apply 时
        // 与边宽一并按新 trait 落值。
        view.layer.borderWidth = isDark ? 0.5 : 0
        view.layer.bearyDynamicBorderColor = UIColor(white: 1, alpha: 0.08)
        // 深色单层黑 .24：取中层（specs[1]）的 offset／blur／spread 几何。
        let effective: [(spec: LayerSpec, color: CGColor, opacity: Float)] = isDark
            ? [(specs[1], UIColor.black.cgColor, Float(0.24))]
            : specs.map { ($0, warmGrayColor, $0.opacity) }
        for entry in effective {
            let sub = CALayer()
            sub.name = layeredNamePrefix + "\(entry.spec.spread)|\(cornerRadius)"
            sub.shadowColor = entry.color
            sub.shadowOpacity = entry.opacity
            sub.shadowRadius = entry.spec.blur / 2
            sub.shadowOffset = CGSize(width: 0, height: entry.spec.offsetY)
            sub.masksToBounds = false
            view.layer.insertSublayer(sub, at: 0)
        }
        updateLayeredShadow(on: view)
    }

    /// bounds 变化后跟随：重设每个影子层的 frame（= 宿主 bounds）与
    /// shadowPath（bounds 按 spread 内缩的圆角矩形，圆角随 spread 同步收，
    /// 不小于 0）。调用方在 layoutSubviews 里调；无影子层时空转。
    /// 关隐式动画，免 layout 时影子层自己飘。
    static func updateLayeredShadow(on view: UIView) {
        guard let sublayers = view.layer.sublayers else { return }
        let shadowLayers = sublayers.filter { ($0.name ?? "").hasPrefix(layeredNamePrefix) }
        guard shadowLayers.isEmpty == false else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for sub in shadowLayers {
            let parts = (sub.name ?? "").split(separator: "|")
            guard parts.count == 3,
                  let spread = Double(parts[1]),
                  let cornerRadius = Double(parts[2]) else { continue }
            sub.frame = view.bounds
            // spread 为负即内缩：insetBy 正值向内收，故取 -spread。
            let rect = view.bounds.insetBy(dx: CGFloat(-spread), dy: CGFloat(-spread))
            let radius = max(0, CGFloat(cornerRadius + spread))
            sub.shadowPath = UIBezierPath(roundedRect: rect, cornerRadius: radius).cgPath
        }
        CATransaction.commit()
    }

    /// 摘掉三层影子层（复用／换档／深浅重 apply 前调；apply 内部已先调）。
    static func removeLayeredShadow(from view: UIView) {
        view.layer.sublayers?
            .filter { ($0.name ?? "").hasPrefix(layeredNamePrefix) }
            .forEach { $0.removeFromSuperlayer() }
    }
}


/// 6-10 减动效门控 helper（全修批统一口径，签名固定）：调用点把
/// `animated: true` 改成 `animated: BearyMotion.animated(true)`；开启系统
/// 减动效时一律返回 false，present/dismiss 即瞬时落终值。
enum BearyMotion {
    static func animated(_ animated: Bool) -> Bool { UIAccessibility.isReduceMotionEnabled ? false : animated }

    /// 整页转场是否在途（动效叠加修复统一守卫）：沿 parent 链查
    /// transitionCoordinator／isBeingPresented／isBeingDismissed，
    /// 再补 navigationController 的 coordinator（子页自身可能为 nil）。
    /// 列表页行错峰、计数与空态淡入在转场期只落终值，不与整页
    /// 右滑入叠播；转场结束后到达的数据照常播。
    static func isPageTransitionActive(_ viewController: UIViewController) -> Bool {
        var current: UIViewController? = viewController
        while let controller = current {
            if controller.transitionCoordinator != nil
                || controller.isBeingPresented
                || controller.isBeingDismissed {
                return true
            }
            current = controller.parent
        }
        return viewController.navigationController?.transitionCoordinator != nil
    }

    /// 底栏切页窗口标记（首次切回顾模块卡错峰守卫）：容器切页走
    /// 交叉淡入＋横移 normal 档，窗口内模块入场只落终值不叠播。
    /// 只在主线程读写（切页与模块渲染均在主线程）。
    private static var lastPageSwitchAt: Date?
    static func markPageSwitch() { lastPageSwitchAt = Date() }
    static var isPageSwitchActive: Bool {
        guard let markedAt = lastPageSwitchAt else { return false }
        return Date().timeIntervalSince(markedAt) < normal
    }

    /// 常驻无限动画统一门控：减动效或低电量任一开即不播（落雪／
    /// 同步 boil／年报 bob／Plus 呼吸光／信封摇晃共用此判据，不再
    /// 各写一份、有的漏低电量）。有限入场／进度动画不走此门，
    /// 仍只看减动效（animated）。门状态变化通知见下，正在播的
    /// 常驻动画在变化时自停／自续。
    static var allowsPersistentAnimation: Bool {
        !UIAccessibility.isReduceMotionEnabled
            && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }

    /// allowsPersistentAnimation 可能翻转的两个系统通知。
    static let persistentAnimationGateNotifications: [Notification.Name] = [
        UIAccessibility.reduceMotionStatusDidChangeNotification,
        Notification.Name.NSProcessInfoPowerStateDidChange,
    ]
    /// 三档动效 token（规范 §6，第十轮定版）：micro 0.16s（性能口径批 22 独立成档，
    /// 此前与 normal 合并 0.25s 偏慢）——图标切换、
    /// 选中态、局部状态、数字淡变、图片 crossfade、chip 出入、点赞／收藏爆点；
    /// normal 0.25s——卡片展开、页面内位移、入场错峰、通用转场／模态、Toast
    /// 淡入淡出、列表新行、日历切换、下拉刷新、拖拽收尾弹簧；screen 0.38s——
    /// 页面进出、启动揭开、下拉刷新进入／收回、拒绝摇头、（screen 档仅页面级，sheet 不走本档）
    /// 表情 chip-in。弹簧阻尼统一 0.7。筛选／切日内容过渡位移 ±12pt
    /// （BearySpace.md，预览定版③），旧内容 micro 淡出、新内容 normal 淡入。
    /// Pass 9 收口（2026-12-05）：三档之外不再新增时长；入场只保留一种——短淡入＋
    /// 仍在三档外的数值均为已定版例外，不收：按压按下 0.1s（Li 2026-11-21 定）、
    /// 解锁皇冠 0.8s（v32 定版）、视差进页 0.35s（Threads 实测，Li 2026-11-30 定）、
    /// 键盘跟随取系统通知时长、DM 命中行高亮 0.3s 进／0.6s 出（lint 放行 0.6）、
    /// 粒子爆点随机 0.45–0.72s、骨架扫光 1.5s 与三点 0.45s 循环、
    /// 随机卡换篇闪烁 0.09s（遮挡式换篇 blink，
    /// 翻倍即改手感）、解锁星光 0.6s（v32 定版同款）、定位高亮回落 0.6s（lint 放行）。
    /// 已收口：Toast／灯箱 0.25→normal、引导标题 0.3→normal、九宫格与交叉溶解
    /// 0.18→micro、拖拽收尾弹簧 0.30→normal、退出闪烁 0.14→micro、新行入场 -24→+8。
    /// 高频小反馈档（按压松开／勾选 pop／图标切换）：0.14s。
    /// 一般淡入淡出仍走 micro/normal，不全局加速；退场再快约 30%（见 setHidden）。
    static let fast: TimeInterval = 0.14
    /// micro 独立 0.16s：局部状态/图标切换/淡变不再等满 normal；
    /// 底栏切页走 normal 0.25s 定版，不受 micro 影响（勿改回合并）。
    static let micro: TimeInterval = 0.16
    static let normal: TimeInterval = 0.25
    static let screen: TimeInterval = 0.38
    /// 按压松开回弹走 fast 档 0.14s（按下仍 0.1s）；原松开 0.18s 收进高频档。
    static let pressRelease: TimeInterval = fast
    /// 回顾模块卡按压（2026-12-16 三方合版，Li 同日晚逐项加回）：按下
    /// 0.1s、松开 0.18s，缩放 0.98，比按钮 0.95 更轻；只用于模块卡。
    static let cardPressDown: TimeInterval = 0.1
    static let cardPressRelease: TimeInterval = 0.18
    /// 回顾模块入场错峰步进 40ms、墨点连线描画 0.35s（同上）。
    static let moduleStagger: TimeInterval = 0.04
    static let inkLineDraw: TimeInterval = 0.35
    /// 手势带速回弹阻尼（有过冲感，保留）。
    static let springDamping: CGFloat = 0.7
    /// 非手势场景阻尼（性能口径批 23）：布局/显隐类弹簧无初速时
    /// 用 0.92 近临界，不再恒 0.7 回弹晃一下。
    static let springDampingCalm: CGFloat = 0.92
    /// 缓动统一（2026-12-18 动效审查定）：入场/显现 easeOut 减速落稳、
    /// 小元素退场/隐藏 easeIn 加速离开、屏内移动 easeInOut；弹簧阻尼
    /// 分档见上。详情共享转场与页面级镜像转场退场同为 easeIn。
    static let easeOut: UIView.AnimationOptions = .curveEaseOut
    static let easeIn: UIView.AnimationOptions = .curveEaseIn
    static let easeInOut: UIView.AnimationOptions = .curveEaseInOut
    /// 弹簧动画统一入口（性能口径批 23）：velocity 传手势松手归一化
    /// 初速（见 restoreSpringVelocity），非 0 时默认手势阻尼 0.7
    /// 带速回弹；velocity 为 0 的非手势场景默认 calm 阻尼 0.92
    /// 不回弹。damping 显式传可覆盖默认分档。减动效内置降级
    /// （2026-12-14 批1，scan-D D-34）：开启系统减动效时不播弹簧，
    /// animations 直达终值、completion 同步回调 true，调用点不再
    /// 各自门控（旧两调用点均未门控）。
    static func springAnimate(duration: TimeInterval = normal, velocity: CGFloat = 0, damping: CGFloat? = nil, options: UIView.AnimationOptions = [], animations: @escaping () -> Void, completion: ((Bool) -> Void)? = nil) {
        guard animated(true) else {
            animations()
            completion?(true)
            return
        }
        let resolvedDamping = (damping ?? (velocity == 0 ? springDampingCalm : springDamping)).clampedToUnit
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: resolvedDamping, initialSpringVelocity: velocity, options: options, animations: animations, completion: completion)
    }

    /// 列表行增删/重刷动画：减动效时 .none 直达终值，其余 .fade 让位。
    static var rowAnimation: UITableView.RowAnimation { animated(true) ? .fade : .none }

    /// setHidden/popIn 的每视图状态（关联对象持有）：显隐目标态、
    /// 显示态基准透明度、隐藏前触摸可用态、popIn 是否已播。
    /// 显式状态而非读 alpha/isHidden 猜：动画中途的模型值与呈现值
    /// 都不代表目标态，重复 render 靠它幂等。
    private final class VisibilityState {
        enum Phase { case visible, showing, hidden, hiding }
        var phase: Phase?
        var baseAlpha: CGFloat = 1
        /// 每次新起显隐/透明度过渡递增；完成回调只认自己那代，
        /// 快速往返时旧回调不落终值（phase 相同也会误通过，故用代次）。
        var generation = 0
        /// 隐藏时由本 helper 关掉的触摸，显示时只恢复这一份；
        /// 调用方自设的 isUserInteractionEnabled=false 不被抢开。
        var interactionDisabledByHelper = false
        var didPopIn = false
    }
    private static var visibilityStateKey: UInt8 = 0
    private static func visibilityState(for view: UIView) -> VisibilityState {
        if let state = objc_getAssociatedObject(view, &visibilityStateKey) as? VisibilityState {
            return state
        }
        let state = VisibilityState()
        objc_setAssociatedObject(view, &visibilityStateKey, state, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return state
    }

    /// 非栈视图是否参与兄弟布局（与同级视图有约束链）：这类视图
    /// 隐藏要塌高，须与淡出同动画；只钉父视图边缘的覆盖层不塌高，
    /// 只淡出，免得 isHidden 提前落下把淡出截断。
    private static func collapsesWithSiblings(_ view: UIView) -> Bool {
        guard let superview = view.superview else { return false }
        return superview.constraints.contains { constraint in
            let first = constraint.firstItem as? UIView
            let second = constraint.secondItem as? UIView
            if first === view { return second != nil && second !== superview }
            if second === view { return first != nil && first !== superview }
            return false
        }
    }

    /// 显隐淡入淡出（只动 opacity，可打断）。状态机口径
    /// （2026-12-15 审计异动 1-3）：
    /// - 幂等：已可见（或正在显示）重复 setHidden(false) 直接返回，
    ///   不重置 alpha、不重播，render 反复调用不闪；已隐藏同理。
    /// - 保 baseAlpha：显示回隐藏前/调用方设定的透明度（禁用 0.35、
    ///   忙碌 0.5 等），不复位 1；隐藏完成把 alpha 还原为 baseAlpha，
    ///   藏态下也不丢禁用透明度。
    /// - 不碰 isEnabled：可用态归调用方（忙碌/禁用锁在操作入口）；
    ///   只在淡出期间关触摸防隐形热区，显示时恢复隐藏前那一份。
    /// - 塌高同动画：栈内与兄弟约束链视图的 isHidden 与 layout
    ///   进同一动画块，淡出与收高同步，不先淡完再跳位；覆盖层
    ///   只淡、完成才藏。被打断（finished=false）不落终值，
    ///   以最后一次调用的目标态为准。减动效/未进窗口直设终值。
    /// - baseAlpha: 显示态基准透明度（忙碌/禁用等）。传入即由本 helper
    ///   独占 alpha 写入：显隐过渡与基准变化同走一条动画，调用方不再
    ///   另调 animateAlpha 同写竞争。藏态传入只更新基准，下次显示生效。
    /// - animated / withAnimation: 任一为 false 时直设终值并同步状态机
    ///   （摘掉在途 opacity 动画、旧完成回调代次作废），供外层已有自己
    ///   一层淡变时去嵌套相乘（两名同义，分别兼容两批调用方）。
    static func setHidden(_ hidden: Bool, on view: UIView, duration: TimeInterval = micro,
                          baseAlpha: CGFloat? = nil, animated: Bool = true,
                          withAnimation: Bool = true) {
        let animated = animated && withAnimation
        let state = visibilityState(for: view)
        // 首次调用以现状定相位：可见即 visible、藏着即 hidden，
        // 目标与现状一致时幂等返回，不动 alpha/触摸。
        if state.phase == nil {
            state.phase = view.isHidden ? .hidden : .visible
            if !view.isHidden, view.alpha > 0 { state.baseAlpha = view.alpha }
        } else if state.phase == .visible, view.isHidden {
            // 调用方绕过 helper 手动藏过：以现状为准，不被旧相位卡住。
            state.phase = .hidden
        } else if state.phase == .hidden, !view.isHidden {
            state.phase = .visible
            if view.alpha > 0 { state.baseAlpha = view.alpha }
            if state.interactionDisabledByHelper {
                state.interactionDisabledByHelper = false
                view.isUserInteractionEnabled = true
            }
        }
        if let baseAlpha, baseAlpha > 0 { state.baseAlpha = baseAlpha }
        if !animated {
            // 直设终值：先递增代次作废旧回调，再摘在途 opacity 动画
            // （只摘 opacity，不误杀 transform 等其他动画），终值落齐。
            state.generation += 1
            cancelAnimations(on: view, keyPaths: ["opacity"])
            if hidden {
                if view.isUserInteractionEnabled {
                    state.interactionDisabledByHelper = true
                    view.isUserInteractionEnabled = false
                }
                state.phase = .hidden
                view.isHidden = true
            } else {
                if state.interactionDisabledByHelper {
                    state.interactionDisabledByHelper = false
                    view.isUserInteractionEnabled = true
                }
                state.phase = .visible
                view.isHidden = false
            }
            view.alpha = state.baseAlpha
            // 不碰 superview 布局：祖先 layoutIfNeeded 会把兄弟在途的
            // 约束动画一并结算跳变；栈塌高/展开随下一轮布局落位，
            // 与调用方同 runloop、渲染前完成，不闪帧。
            return
        }
        if !hidden, baseAlpha != nil,
           state.phase == .visible || state.phase == .showing,
           view.alpha != state.baseAlpha {
            // 已显示（或显示中）只变基准透明度：helper 自己重定向
            // alpha 到新基准，不另起调用方动画；代次递增作废旧回调。
            state.generation += 1
            let generation = state.generation
            state.phase = .showing
            guard Self.animated(true), view.window != nil else {
                view.alpha = state.baseAlpha
                state.phase = .visible
                return
            }
            UIView.animate(withDuration: duration, delay: 0,
                           options: [easeOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: { view.alpha = state.baseAlpha },
                           completion: { _ in
                guard state.generation == generation, state.phase == .showing else { return }
                view.alpha = state.baseAlpha
                state.phase = .visible
            })
            return
        }
        if hidden {
            guard state.phase == .visible || state.phase == .showing else {
                // 已藏态只更新基准：alpha 同步新基准，下次显示不闪旧值；
                // hiding 中途不碰，淡出完成自会还原新基准。
                if baseAlpha != nil, state.phase == .hidden { view.alpha = state.baseAlpha }
                return
            }
            // 显示动画中途模型 alpha 已是 baseAlpha；静止可见时
            // 现值即调用方最新设定（忙碌/禁用），以现值为准。
            if baseAlpha == nil, state.phase == .visible, view.alpha > 0 { state.baseAlpha = view.alpha }
            state.generation += 1
            let generation = state.generation
            state.phase = .hiding
            state.didPopIn = false
            if view.isUserInteractionEnabled {
                state.interactionDisabledByHelper = true
                view.isUserInteractionEnabled = false
            }
            let collapses = view.superview is UIStackView || collapsesWithSiblings(view)
            guard Self.animated(true), view.window != nil else {
                view.isHidden = true
                view.alpha = state.baseAlpha
                state.phase = .hidden
                return
            }
            UIView.animate(withDuration: duration * 0.7, delay: 0,
                           options: [easeIn, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                view.alpha = 0
                if collapses {
                    view.isHidden = true
                    view.superview?.layoutIfNeeded()
                }
            }, completion: { finished in
                // finished=false 且相位未变 = 被 helper 外的动画/
                // 移除打断（被新 setHidden 打断时相位已翻）：直接
                // 落目标终值收敛，免得卡在 hiding 被同向调用吞掉。
                guard state.generation == generation, state.phase == .hiding else { return }
                _ = finished
                view.isHidden = true
                view.alpha = state.baseAlpha
                state.phase = .hidden
            })
        } else {
            guard state.phase == .hidden || state.phase == .hiding else { return }
            let wasHidden = view.isHidden
            let wasFullyHidden = state.phase == .hidden
            if wasFullyHidden, baseAlpha == nil {
                // 藏态 alpha 是 baseAlpha 的还原值；调用方在藏态改过
                // alpha（非 0）以新值为准，alpha=0 视为旧式手动藏，
                // 基准回 1 免得显示出来仍全透明。
                state.baseAlpha = view.alpha > 0 ? view.alpha : 1
            }
            state.generation += 1
            let generation = state.generation
            state.phase = .showing
            if state.interactionDisabledByHelper {
                state.interactionDisabledByHelper = false
                view.isUserInteractionEnabled = true
            }
            let collapses = view.superview is UIStackView || collapsesWithSiblings(view)
            guard Self.animated(true), view.window != nil else {
                view.isHidden = false
                view.alpha = state.baseAlpha
                state.phase = .visible
                return
            }
            if wasHidden {
                // 全藏态淡入从 0 起；hiding 中途打断不重置 alpha，
                // beginFromCurrentState 从呈现值续淡，不跳变。
                // 塌高型 isHidden 留到动画块内与 layout 同步展开，
                // 覆盖型先亮出再淡。
                if wasFullyHidden { view.alpha = 0 }
                if !collapses { view.isHidden = false }
            }
            UIView.animate(withDuration: duration, delay: 0,
                           options: [easeOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                if collapses {
                    view.isHidden = false
                    view.superview?.layoutIfNeeded()
                }
                view.alpha = state.baseAlpha
            }, completion: { finished in
                guard state.generation == generation, state.phase == .showing else { return }
                _ = finished
                view.isHidden = false
                view.alpha = state.baseAlpha
                state.phase = .visible
            })
        }
    }

    /// 只摘指定 keyPath 的在途动画（opacity/transform），不误杀
    /// 同一视图上的其他动画；直设终值前清掉旧过渡的呈现值占用。
    static func cancelAnimations(on view: UIView, keyPaths: Set<String>) {
        for key in view.layer.animationKeys() ?? [] {
            if let animation = view.layer.animation(forKey: key) as? CABasicAnimation,
               let keyPath = animation.keyPath, keyPaths.contains(keyPath) {
                view.layer.removeAnimation(forKey: key)
            }
        }
    }

    /// 内容交叉淡化（换字/换图/整表重刷）：旧画面淡出、新画面淡入，
    /// 只动 opacity；减动效/未进窗口直接执行 changes。
    static func crossfade(_ view: UIView, duration: TimeInterval = micro, changes: @escaping () -> Void) {
        guard animated(true), view.window != nil else { changes(); return }
        UIView.transition(with: view, duration: duration, options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction], animations: changes)
    }

    /// alpha 目标值过渡（可用态/忙碌态）：同值不重播，可打断。
    static func animateAlpha(_ view: UIView, to alpha: CGFloat, duration: TimeInterval = micro) {
        guard animated(true), view.window != nil, view.alpha != alpha else {
            view.alpha = alpha
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [easeOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            view.alpha = alpha
        })
    }

    /// 布局让位动画（展开/收起/行高）：先改约束与显隐，再动画
    /// layoutIfNeeded，内容随高度平滑让位；减动效直设终值。
    static func layout(_ container: UIView?, duration: TimeInterval = normal, changes: () -> Void) {
        changes()
        guard animated(true), let container = container, container.window != nil else { return }
        UIView.animate(withDuration: duration, delay: 0, options: [easeOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            container.layoutIfNeeded()
        })
    }

    /// 小元素出现（勾选圈/清除钮/发送钮）：轻缩放＋淡入，落定回
    /// identity 与原 alpha（不抢禁用/忙碌透明度）。同一视图只播
    /// 一次（2026-12-15 审计异动 4）：已播且仍可见时重复调用直接
    /// 返回，不无条件重置 alpha/transform 反复缩放；经 setHidden
    /// 藏过、或藏态下被调用，清标记，下次显示可再播。重建的新视图
    /// 是新对象，调用方仍须按「选中变化」门控（抽屉勾）。
    static func popIn(_ view: UIView, duration: TimeInterval = fast) {
        let state = visibilityState(for: view)
        if view.isHidden {
            state.didPopIn = false
            return
        }
        guard !state.didPopIn else { return }
        let baseAlpha: CGFloat = view.alpha > 0 ? view.alpha : 1
        guard animated(true), view.window != nil else {
            // 未进窗口/减动效没真播，不标记，进窗口后还能播。
            view.alpha = baseAlpha
            view.transform = .identity
            return
        }
        state.didPopIn = true
        view.alpha = 0
        view.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        UIView.animate(withDuration: duration, delay: 0, options: [easeOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            view.alpha = baseAlpha
            view.transform = .identity
        })
    }
}


/// 116 数据填入动效共享版（Label 文字淡入）：换文字时同值不重播 →
/// 减动效／未进窗口直设终值 → 否则 alpha 0 再淡入到 1；纯显隐淡入
/// （无换文字）走同一形状，见 fadeIn。
enum BearyLabelFade {
    /// 换文字并淡入：同值不赋值不重播。
    static func setText(_ text: String?, on label: UILabel, duration: TimeInterval) {
        guard label.text != text else { return }
        label.text = text
        fadeIn(label, duration: duration)
    }

    /// 纯显隐淡入变体（无换文字）：已可见时不重播，只直设 alpha。
    static func fadeIn(_ view: UIView, duration: TimeInterval) {
        guard !UIAccessibility.isReduceMotionEnabled, view.window != nil else {
            view.alpha = 1
            return
        }
        view.alpha = 0
        UIView.animate(withDuration: duration, delay: 0, options: [BearyMotion.easeOut, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }
}


/// 键盘遮挡滚动区的共享口径（2026-12-14 键盘批统一数值）：
/// - 贴底键盘的 bottom inset = 滚动区底边到键盘顶的遮挡 + 12。滚动区底锚
///   安全区底时即「键盘高 − 安全区底 + 12」；底锚 view 底时安全区那截自然
///   含在遮挡里，不另扣、不重复计。浮动键盘不贴底不垫 inset（只在盖住
///   焦点时把焦点滚到键盘上方，见 scrollRectAboveKeyboard）。
/// - 焦点（光标/输入框）底边距键盘顶至少 24，滚不够时靠 inset 补的滚动量。
/// - 输入条/贴底主钮距键盘顶 8，由各页在 additionalAnimations 里按同一
///   遮挡量抬（邮箱页）；底 sheet 页的贴底钮抬升由
///   BearySheetKeyboardAvoidance 转调 occlusionAboveSafeArea 回传 lift，
///   公式只此一份（收口第 7 项）。本 helper 只管滚动区 inset、焦点滚动
///   与遮挡量本身，不接键盘通知。
/// - 时长/曲线一律取键盘通知的系统值，收键盘走 interactive 下拉（各页设
///   keyboardDismissMode）。ComposerPickers 与私信页已有各自口径，不在此合。
enum KeyboardInset {
    /// inset 在遮挡之外多垫的留白。
    static let bottomPadding: CGFloat = 12
    /// 焦点底边与键盘顶的最小间距。
    static let cursorTopMargin: CGFloat = 24
    /// 贴底输入条/主钮与键盘顶的间距（各页抬钮时用）。
    static let inputBarTopGap: CGFloat = 8

    /// 贴底键盘应垫的 bottom inset；浮动键盘（底边未贴视图底）为 0。
    /// keyboardFrame 须已转到 view 坐标（调用方 view.convert）。
    static func bottom(forKeyboardFrame keyboardFrame: CGRect, scrollView: UIScrollView, in view: UIView) -> CGFloat {
        guard keyboardFrame.maxY >= view.bounds.maxY - 1, keyboardFrame.minY < view.bounds.maxY else { return 0 }
        let scrollFrame = view.convert(scrollView.bounds, from: scrollView)
        return max(0, scrollFrame.maxY - keyboardFrame.minY) + bottomPadding
    }

    /// 键盘对 view 底边的遮挡量（不含 +12 留白）：贴底主钮抬升用，
    /// 钮底 = 安全区底 − 遮挡 − inputBarTopGap 即距键盘顶 8。浮动键盘为 0。
    static func occlusionAboveSafeArea(forKeyboardFrame keyboardFrame: CGRect, in view: UIView) -> CGFloat {
        guard keyboardFrame.maxY >= view.bounds.maxY - 1, keyboardFrame.minY < view.bounds.maxY else { return 0 }
        return max(0, view.bounds.maxY - view.safeAreaInsets.bottom - keyboardFrame.minY)
    }

    /// 按通知的系统时长/曲线，把 scrollView 两处 bottom inset 改到统一口径；
    /// focusedRect（view 坐标，焦点框或光标矩形）给出时同动画滚到距键盘顶
    /// ≥24。additionalAnimations 在同一动画块内跑（如贴底主钮抬升）。
    static func apply(to scrollView: UIScrollView, keyboardFrame: CGRect, focusedRect: CGRect?, in view: UIView, note: Notification, additionalAnimations: (() -> Void)? = nil) {
        let bottom = Self.bottom(forKeyboardFrame: keyboardFrame, scrollView: scrollView, in: view)
        animate(note: note) {
            scrollView.contentInset.bottom = bottom
            scrollView.verticalScrollIndicatorInsets.bottom = bottom
            additionalAnimations?()
            if let focusedRect {
                scrollRectAboveKeyboard(focusedRect, keyboardFrame: keyboardFrame, scrollView: scrollView)
            }
        }
    }

    /// 带系统动画的复位（keyboardWillHide 同款：时长/曲线取通知）。
    /// additionalAnimations 同块跑（如贴底主钮回落）。
    static func reset(_ scrollView: UIScrollView, note: Notification, additionalAnimations: (() -> Void)? = nil) {
        animate(note: note) {
            scrollView.contentInset.bottom = 0
            scrollView.verticalScrollIndicatorInsets.bottom = 0
            additionalAnimations?()
        }
    }

    /// 把 rect（view 坐标）滚到距键盘顶至少 cursorTopMargin；已够远不动，
    /// 滚量封顶到可滚上限（inset 已垫 +12，正常够滚）。须在 inset 改完的
    /// 同一动画块内调用，contentOffset 变化随键盘动画一起走。
    static func scrollRectAboveKeyboard(_ rect: CGRect, keyboardFrame: CGRect, scrollView: UIScrollView) {
        let excess = rect.maxY + cursorTopMargin - keyboardFrame.minY
        guard excess > 0, rect.minY < keyboardFrame.maxY else { return }
        let maxOffsetY = max(-scrollView.contentInset.top,
                             scrollView.contentSize.height + scrollView.contentInset.bottom - scrollView.bounds.height)
        let targetY = min(maxOffsetY, scrollView.contentOffset.y + excess)
        guard targetY > scrollView.contentOffset.y else { return }
        scrollView.contentOffset.y = targetY
    }

    /// 视图树里当前第一响应者（子页壳等不知道具体字段的页面用）。
    static func firstResponder(in view: UIView) -> UIView? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let found = firstResponder(in: subview) { return found }
        }
        return nil
    }

    /// 键盘通知的系统时长/曲线动画（各页自有抬升/复位共用，不各写一份）。
    static func animate(note: Notification, animations: @escaping () -> Void) {
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState, UIView.AnimationOptions(rawValue: curveRaw << 16)], animations: animations)
    }
}


// MARK: - 登录成功／取消收尾共享

/// 登录成功／取消收尾共享（可复用资源第十六批第 5 项）：
/// 登录页 onLoggedIn 原在四处各写一套同一组收尾——关登录页 →
/// refreshMe 立新态 → 主线程跑各页后续动作；onCancelled 原在五处各写同一行
/// （关登录页）。各页差异只在三处，本 helper 不动它们：
/// - refreshMe 是否等 dismiss 完成再发：设置页／主登录路等，盲盒／许愿墙与 dismiss 并行；
/// - 邀请绑定 toast 的落点与时机：各页自己的 view／showToast／拼串／暂存；
/// - 后续动作（loadInitial／补投／意图消费／引导）作闭包传入。

enum BearyLoginFinish {
    /// 登录成功收尾。followUp 在 refreshMe 回包后主线程跑，两入参为登录页带来的
    /// 邀请绑定原文与拼好的 toast 文案（无邀请绑定时两入参均为 nil；toast 文案
    /// 的 Plus 到期日补全在 refreshMe 回包后、currentUser 已立新态时算）。
    /// loginVC 已释放时只跳过 dismiss，其余三步照走（与原各页 `self?.dismiss` 为
    /// 空操作时 refreshMe 仍跑一致）。
    static func finish(
        loginVC: UIViewController?,
        referralText: String?,
        refreshAfterDismiss: Bool = false,
        followUp: @escaping (_ referralText: String?, _ toastText: String?) -> Void
    ) {
        let refresh = {
            SessionManager.shared.refreshMe { _ in
                DispatchQueue.main.async {
                    let toastText: String?
                    if let text = referralText, !text.isEmpty {
                        toastText = text
                    } else {
                        toastText = nil
                    }
                    followUp(referralText, toastText)
                }
            }
        }
        guard let loginVC = loginVC else {
            refresh()
            return
        }
        if refreshAfterDismiss {
            loginVC.dismiss(animated: BearyMotion.animated(true), completion: refresh)
        } else {
            loginVC.dismiss(animated: BearyMotion.animated(true), completion: nil)
            refresh()
        }
    }

    /// 登录取消收尾：只关登录页。
    /// loginVC 已释放时是空操作。
    static func cancel(loginVC: UIViewController?) {
        loginVC?.dismiss(animated: BearyMotion.animated(true), completion: nil)
    }
}


/// 新卡片入场统一配置（性能口径批 24）：只首屏前 6 行错峰，
/// 步进递减（40/30/20/10/10ms），单行时长 fast 0.14s，末行
/// 延迟 0.11s，总时长封顶 0.25s（≤0.3s；此前延迟封顶 0.24＋
/// normal 0.25 近 0.5s）。分页加载取消错峰（pagination 恒不
/// 错峰、延迟 0）。8pt 上移、可交互；减动效时调用方不播。
/// 切日 N3 行同走本配置（位移仍 12pt，见时间线 N3 注释）。
enum BearyEntranceConfig {
    enum Kind {
        case firstLoad
        case pagination
    }
    static let maxStaggeredRows = 6
    static let duration: TimeInterval = BearyMotion.fast
    static let maxDelay: TimeInterval = 0.11
    /// 前 6 行累计延迟：步进 40/30/20/10/10ms 递减。
    private static let firstLoadDelays: [TimeInterval] = [0, 0.04, 0.07, 0.09, 0.10, 0.11]
    static func shouldStagger(for kind: Kind, order: Int) -> Bool {
        kind == .firstLoad && order >= 0 && order < maxStaggeredRows
    }
    static func yOffset(for kind: Kind) -> CGFloat {
        switch kind {
        case .firstLoad: return 8
        case .pagination: return 8
        }
    }
    static func delay(for kind: Kind, order: Int) -> TimeInterval {
        guard kind == .firstLoad else { return 0 }
        return firstLoadDelays[min(max(order, 0), firstLoadDelays.count - 1)]
    }
}


/// 视口锚点恢复共用数学（可复用资源第十六批第 1 项）：
/// 详情返回五处（广场／搜索／照片墙／标签／时间线）与重渲染恢复两处
/// （标签整表 reload、许愿墙）原先各写一套相同的钳制——行顶减视口偏移、
/// ±1pt 守卫、钳到 [-topInset, max(…, contentSize - bounds + bottomInset)]。
/// 锚点捕获（首可见行／首可见愿望）与已删回落各留自己的，不进本 helper。
enum BearyScrollAnchor {
    /// 行顶放到视口偏移处后的钳制偏移 y。
    /// - Parameters:
    ///   - scrollView: 要恢复滚动位置的滚动视图。
    ///   - rowTop: 行顶在内容坐标系里的 y（tableView rectForRow origin.y／
    ///     行视图 convert 后 frame.minY／collectionView layoutAttributes frame.minY）。
    ///   - viewportOffset: 行顶相对视口顶的目标偏移（详情打开时记下的值）。
    ///   - contentInset: 钳制用的内边距——详情返回传 scrollView.contentInset，
    ///     重渲染恢复传 scrollView.adjustedContentInset（与原地行为一致）。
    static func clampedOffsetY(in scrollView: UIScrollView, rowTop: CGFloat, viewportOffset: CGFloat, contentInset: UIEdgeInsets) -> CGFloat {
        let targetY = rowTop - viewportOffset
        let minY = -contentInset.top
        let maxY = max(minY, scrollView.contentSize.height - scrollView.bounds.height + contentInset.bottom)
        return min(max(targetY, minY), maxY)
    }

    /// 详情关闭时把该行放回打开时的视口位置；已在原位（±1pt）时不动（x 置 0）。
    static func restoreDetailReturn(in scrollView: UIScrollView, rowTop: CGFloat, viewportOffset: CGFloat) {
        let targetY = rowTop - viewportOffset
        guard abs(targetY - scrollView.contentOffset.y) >= 1 else { return }
        scrollView.contentOffset = CGPoint(x: 0, y: clampedOffsetY(in: scrollView, rowTop: rowTop, viewportOffset: viewportOffset, contentInset: scrollView.contentInset))
    }
}


// MARK: - Sheet/居中模态统一口径（B 批）

/// 底 sheet 与居中模态的共享 chrome：悬浮圆角上 37 下同心（2026-12-20 Li 定 C 版，见下 token）、抓手 40×4（顶距 10、圆角 2）、
/// 自绘居中模态遮罩走 BearyColors.sheetScrim 浅 0.32／深 0.45；系统底 sheet 由 UIKit 模态压暗。
/// 2026-12-14 Li 定调暗融合：浅色遮罩加深
/// 反而拉大与卡的明度差更脱离，浅色减淡、深色不动。
/// 2026-10-28 Li 令：回应 Sheet 与草稿箱 Sheet 统一走本 chrome（此前草稿箱遮罩全透明、
/// 回应 Sheet 圆角 22 / 抓手 38×4 的例外一律撤销）。
/// 注意：CenteredModal 旧值 UIColor(white: 0, alpha: 0.45) 与 sheetScrim 深色档等值。
/// 面板阴影（2026-11-01 清理批：此前各面板自写两组数值，现统一于此，视觉不变）：
/// 底 sheet（手机布局、Composer 底 sheet、草稿箱 sheet）0.22 / radius 16 / offset (0, -12)。
/// CALayer radius 取 CSS blur 一半（网页 32 → 16），不要照 CSS 值直写。
/// 注意（2026-11-02 样式定版第 2 组，Li 定）：旧 0.30 / radius 30 / offset (0, 24) 档
/// 已废弃并删除——@ 选人 iPad 卡片改走 raised（BearyShadow.applyRaised），
/// 草稿箱 sheet 改走底 sheet 档；居中卡片此前已走 raised（见 BearyCenteredModal），不变。
enum BearySheetChrome {
    /// 底 sheet 悬浮圆角（2026-12-20 Li 定 C 版，作废同日四角等大
    /// 口径）：留边 floatingMargin，上两角 37、下两角屏幕角减留边
    /// 同心（iPhone 17 Pro 下角 62－8＝54）。150 真机实测系统单值
    /// preferredCornerRadius 四角全 37；spc.cornerConfiguration
    /// 经 CI 编译证伪不存在，改 preferredCornerRadius=nil 宿主
    /// 同心＋presented view 非对称 cornerConfiguration 裁内容
    /// （见 BearySystemSheet.configure），低版本回落单值；不自绘补。
    /// 小屏／iPad 屏幕角小时上角不大于下角同心值、且不小于 28：
    /// cornerRadius＝min(37, max(屏幕角－8, 28))，SE 方角／iPad
    /// 小角取 28，查不到机型屏幕角回落 38 时取 30。不再自绘 mask
    /// 与宿主打架（拖动回弹漏底板即双层轮廓不一致所致）。
    static let floatingMargin: CGFloat = 8
    static var bottomCornerRadius: CGFloat {
        max(BearyScreenCornerRadius.current - floatingMargin, 28)
    }
    static var cornerRadius: CGFloat {
        min(37, bottomCornerRadius)
    }
    /// 键盘升档垫色顶角：与 sheet 上两角同值，键盘态贴边放大时
    /// 垫色轮廓与卡片顶角齐平，不再留 28 的错位。
    static var keyboardPadTopCornerRadius: CGFloat { cornerRadius }

    /// 悬浮卡片轮廓：上两角 cornerRadius、下两角 bottomCornerRadius。
    /// 阴影背板与点外关闭判定共用；矮 sheet 两档半径各钳到高/2，
    /// 与系统圆角的钳制一致。cardRect 为卡片自身坐标系下的框
    /// （原点可非零）。
    static func floatingCardPath(cardRect: CGRect) -> UIBezierPath {
        let top = min(cornerRadius, cardRect.width / 2, cardRect.height / 2)
        let bottom = min(bottomCornerRadius, cardRect.width / 2, cardRect.height / 2)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: cardRect.minX + top, y: cardRect.minY))
        path.addLine(to: CGPoint(x: cardRect.maxX - top, y: cardRect.minY))
        path.addArc(withCenter: CGPoint(x: cardRect.maxX - top, y: cardRect.minY + top),
                    radius: top, startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: cardRect.maxX, y: cardRect.maxY - bottom))
        path.addArc(withCenter: CGPoint(x: cardRect.maxX - bottom, y: cardRect.maxY - bottom),
                    radius: bottom, startAngle: 0, endAngle: .pi / 2, clockwise: true)
        path.addLine(to: CGPoint(x: cardRect.minX + bottom, y: cardRect.maxY))
        path.addArc(withCenter: CGPoint(x: cardRect.minX + bottom, y: cardRect.maxY - bottom),
                    radius: bottom, startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: cardRect.minX, y: cardRect.minY + top))
        path.addArc(withCenter: CGPoint(x: cardRect.minX + top, y: cardRect.minY + top),
                    radius: top, startAngle: .pi, endAngle: .pi * 3 / 2, clockwise: true)
        path.close()
        return path
    }

    static let grabberWidth: CGFloat = 40
    static let grabberHeight: CGFloat = 4
    static let grabberTop: CGFloat = 10
    static let grabberCornerRadius: CGFloat = 2
    /// sheet 标题顶距主流口径（审查批3 G组 94）：抓手顶＋抓手高＋lg，
    /// 公告／输入／表情／定位／柔性更新／LAN 配对同值，统一取本常量。
    static var titleTopInset: CGFloat { grabberTop + grabberHeight + BearySpace.lg }
    /// 列表式底部 sheet 统一间距（2026-11-18 定，时间线筛选 sheet 起，见规范 §1）：
    /// 行上下内边距 8、顶留白 6、底留白 8（＋有效安全区 16＝底空白
    /// 统一 24，2026-12-20 高度扫查）、行内元素间距 8、无分隔线。
    /// 只适用于纯选项列表型 sheet（时间线筛选、标签、快照、上传方式、@ 选人）；
    /// 抓手本身仍走 grabberTop 10 的通用 chrome——列表 sheet 的顶留白 6
    /// 指抓手到 sheet 顶边的距离，调用方按本值约束抓手顶，不改 grabberTop。
    static let listRowVerticalPadding: CGFloat = 8
    static let listTopPadding: CGFloat = 6
    static let listBottomPadding: CGFloat = 8
    static let listRowElementSpacing: CGFloat = 8
    /// 列表行最小高两档（2026-12-15 界面不一致第四组统一）：单行 44
    /// （标签／呼出菜单）、标题＋副行两行 56（地点／模板）；均为最小高，
    /// 大字号下按 scaled 字号长高不裁字。抽屉行 52、快照行 64 是带
    /// 图标／缩略图的专属行，不归此两档。
    static let listRowMinHeight: CGFloat = 44
    static let listRowTwoLineMinHeight: CGFloat = 56

    /// 旧入口保留（内容 VC viewDidLoad 调用）：圆角由系统
    /// cornerConfiguration／preferredCornerRadius 定
    /// （BearySystemSheet.configure 设），此处只统一面板底色，
    /// 不再装自绘 mask。
    static func applyTopCorners(to view: UIView) {
        view.backgroundColor = BearyColors.sheetBackground
    }

    /// sheet 小标签定档（2026-12-20 Li 定去大标题，Threads 式）：
    /// 弹窗不再有大标题，只有靠左小灰字标签／副标题。15 regular 灰色
    /// 左对齐，读屏保留 header 语义；行数／文案仍归各页。顶距 titleTopInset。
    /// 有副标题的页去标题行、只留副标题（各页处置）；危险确认走
    /// configureConsequenceTitle，内容型标题（公告）同走那档。
    static func configureTitle(_ label: UILabel) {
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.gray
        label.textAlignment = .left
        label.accessibilityTraits.insert(.header)
    }

    /// 危险／后果确认与内容型标题档：15 semibold 墨色左对齐，不再 18
    /// 大标题；后果说明与红钮照留，清晰度不靠大字号。
    static func configureConsequenceTitle(_ label: UILabel) {
        label.font = BearyDynamicType.secondarySemiboldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.textAlignment = .left
        label.accessibilityTraits.insert(.header)
    }
}

// MARK: - sheet 内滚动视图钉位（第九遍扫查第 3 条）

/// sheet 内滚动视图的标准钉位（原 Input／Location／Tag／Announcement 四份逐字相同）：
/// scrollView 上／左／右钉容器 view、底边取调用方传入的约束；内容列上／下／左／右钉
/// scrollView 的 contentLayoutGuide、宽钉 frameLayoutGuide。
/// 底边由调用方传入——贴按钮组顶边的三处（Input／Tag／Announcement）带 999 优先级
/// （容器封顶压短时先断底边、保按钮可见），LocationPicker 直钉 view.bottom。
/// 只收钉位，不动各页抓手／标题等其余约束。
extension UIView {
    /// 点空白收键盘共用件（2026-12-21 Li 反馈全查）：挂整页 view，
    /// cancelsTouchesInView=false 不吞点按；落在输入框/控件子树内的
    /// 点按不收（连写、连加、开关切换不被打断），其余空白/正文/行
    /// 点按收键盘且原点按照常走。重复安装只挂一次。
    func bearyInstallTapToDismissKeyboard() {
        guard !(gestureRecognizers ?? []).contains(where: { $0.name == "bearyTapToDismissKeyboard" }) else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(bearyTapToDismissKeyboard(_:)))
        tap.name = "bearyTapToDismissKeyboard"
        tap.cancelsTouchesInView = false
        addGestureRecognizer(tap)
    }

    @objc func bearyTapToDismissKeyboard(_ gesture: UITapGestureRecognizer) {
        var hit = hitTest(gesture.location(in: self), with: nil)
        while let view = hit {
            if view is UITextField || view is UITextView || view is UIControl { return }
            hit = view.superview
        }
        endEditing(true)
    }
}

enum SheetScrollPin {
    static func pin(scrollView: UIScrollView, contentView: UIView, in container: UIView, bottom: NSLayoutConstraint) {
        // 输入型 sheet 统一滚动收键盘＋点空白收键盘（2026-12-21 全查：
        // 此前各 sheet 都没设，键盘只能手动关）。
        scrollView.keyboardDismissMode = .interactive
        container.bearyInstallTapToDismissKeyboard()
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottom,

            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
        ])
    }
}


// MARK: - 抓手拖动统一口径（2026-10-30 抓手批）

/// 抓手热区透传视图：透明覆盖在抓手行上方时，只把 passthroughView
/// （如右上角关闭钮）那一块的触摸放过去，其余触摸归自己（挂在其上的
/// pan 手势接管）。视觉不动：本视图自身不画任何东西。
final class BearyGrabHitView: UIView {
    weak var passthroughView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let target = passthroughView, let parent = superview {
            let pointInParent = convert(point, to: parent)
            if target.frame.contains(pointInParent) { return nil }
        }
        return super.hitTest(point, with: event)
    }
}


/// 审计第 9 项：滚动取消共享类——抽取首页（BearyFeedTableView）、个人页
/// （BearyProfileTableView）已有的滚动取消策略。背景：滚动容器 delaysContentTouches=false 时，UIKit 默认
/// touchesShouldCancel 对 UIControl 返回 false，从按钮上起滑时按钮会一直占住
/// 触摸、滚动视图抢不到 pan；返回 true 则拖动时按钮收到 touchCancel（各页已有的
/// touchCancel 回弹/复位照常走），点按不动仍走 touchUpInside。
/// 普通按钮一律取消；输入框（UITextField/UITextView）保留各自处理（不取消，
/// 避免打断光标/选区/键盘交互——搜索页与选人页的输入框本就不在滚动区内，
/// 此处是防御性口径，防以后移入滚动区时行为突变）；其余控件走系统默认。
final class BearyCancellableScrollView: UIScrollView {
    override func touchesShouldCancel(in view: UIView) -> Bool {
        if view is UITextField || view is UITextView { return false }
        if view is UIButton { return true }
        return super.touchesShouldCancel(in: view)
    }
}


/// 抓手跟手位移统一口径：下滑 80pt 以内原样跟手，超过 80pt 后阻尼渐增
///（橡皮筋：多拖的距离按渐减比例跟进，拖得越远、单位距离跟进越少，
/// 额外跟进量封顶约 120pt；2026-11-17 Li 定，弹窗拒绝手感统一——
/// 拉抓手要有阻力感）；上滑不动（不扩高、不关闭、也不上浮，弹窗始终贴底，
/// 往上拉底部不再空出来）。
/// 2026-11-19 改：此前上滑按 0.25 阻尼跟手微移、上限 24pt，弹窗上浮脱底、
/// 底部露出一截遮罩后页面，Li 截图报“往上拉时底部会空出来”。
enum BearySheetDrag {
    /// 下滑关闭阈值（规范 §6：拖动关闭统一位移 ＞80pt，与
    /// BearyBottomSheet.dismissDistance 同值）。
    static let dismissDistance: CGFloat = 80
    /// 超阈值橡皮筋常数：超过 80pt 后额外跟进量 = 120x／(120＋x)，
    /// x 为超阈值多拖的距离；x 越大、单位距离跟进越少，额外跟进渐近 120pt。
    static let overshootRubberBand: CGFloat = 120

    static func offset(for translationY: CGFloat) -> CGFloat {
        if translationY >= 0 {
            if translationY <= dismissDistance { return translationY }
            let extra = translationY - dismissDistance
            return dismissDistance + overshootRubberBand * extra / (overshootRubberBand + extra)
        }
        return 0
    }

    /// 审计第 14 项：拖动进度到遮罩透明度的统一映射——与登录弹窗
    /// （BearyLoginSheet 抓手拖动）原口径一致：下滑位移占
    /// 面板高比例线性变淡，上滑/未拖动时保持 1；面板高 ≤0 时返回 1，
    /// 避免除零。拖动面板的各处 .changed 与取消恢复均走此函数。
    static func scrimAlpha(forDragOffset offset: CGFloat, sheetHeight: CGFloat) -> CGFloat {
        guard sheetHeight > 0 else { return 1 }
        return max(0, 1 - max(0, offset) / sheetHeight)
    }

    /// 拖拽收尾统一弹簧初速度（规格 §6：快甩松手把手势结束速度归一化后传
    /// initialSpringVelocity，慢拖为 0）：回弹从 offset 回 0，动画方向与拖动
    /// 方向相反，故沿动画方向的速度为 -velocity，再按行程归一化（UIKit 口径：
    /// 1.0 = 一秒走完全部行程）；慢拖速度小、算出值自然接近 0；行程 ≤1pt
    /// 时归 0；行程极小而速度大时封顶 ±2，防弹簧冲过头。取消/失败无有效
    /// 松手速度，调用方传 0。
    static func restoreSpringVelocity(velocity: CGFloat, offset: CGFloat) -> CGFloat {
        guard abs(offset) > 1 else { return 0 }
        return max(-2, min(2, -velocity / offset))
    }
}


// MARK: - 液态玻璃

/// 玻璃适用范围 Token（视觉清单第 12 项）：系统材质（UIGlassEffect /
/// systemMaterial 降级）只允许在栏与菜单区域使用——顶栏、底栏衬底、顶栏内
/// 登录 pill、菜单卡（BearyGlass.effectView）、私信聊天页输入条＋输入框盒子
/// （Li 2026-11-30 定：跟 Muse 输入栏一样的系统液态玻璃；条整条玻璃、
/// 盒子另落一块玻璃，列表从条底伸上来透出来）——以及底部弹窗（Li 2026-11-25 新定：
/// 底部弹窗要不带颜色的液态玻璃效果，覆盖本条对弹窗的限制；2026-11-27 修：
/// 弹窗背板改走 .systemUltraThinMaterial（无色、无亮面），盖住系统液态玻璃
/// 自带的颜色与上下亮边，见 BearySystemSheet.installGlassBackdrop）。
/// 返回／关闭玻璃圆（Li 2026-12-11 定）：全屏／子页左上返回箭头、整页
/// 详情页评论输入胶囊（Li 2026-12-16 定：图片与发送都进胶囊，胶囊改
/// 官方液态玻璃不自绘，中性 tint 与底栏同款）。
/// 任务页右上关闭叉统一 BearyGlassButton.navCircle——系统默认 regular
/// 玻璃、无 tint、interactive 按压形变；底部弹窗无关闭钮、根页无钮。
/// 右下悬浮写日记 +（Li 2026-12-14 真机定）：外层圆走官方液态玻璃
/// BearyGlassButton 橙 tint＋interactive（与编辑器保存胶囊同配方），
/// 不再是实色橙底＋L1 三层影的自绘圆；玻璃钮不叠多层影。
/// 其余窗口 / 弹窗 / Toast / 浮动按钮
/// 一律不用系统材质，改走实色底（见各调用点注释）。
/// 注意：本令推翻 Li 2026-10-26“所有窗口弹窗与全 App 按钮都用官方玻璃”
/// 的旧令，可逆——恢复旧令 = 把本支删掉的玻璃背板原样贴回（见 PR 描述清单）。
/// 本 Token 为口径声明 + 调用点收敛，不拦编译；新增玻璃调用点须先对上本表。
/// 玻璃配方唯一口径：iOS 26+ 为 UIGlassEffect，低版本降级系统毛玻璃；
/// tint 只用两档：中性 bg 52%（与顶栏/底栏同款）、主操作橙（编辑器保存
/// 胶囊、右下悬浮写日记 + 同款，前景 onBrand 黑字/黑 +）。例外：
/// 评论输入胶囊无 tint（2026-12-20 Li 选 A 版，中性 tint 与页面同色
/// 会把大面胶囊压得比背景还黑），回退色走 fallbackFill。
/// 部署目标 iOS 15.0：分支内 #available 兜底，不抬部署目标，不引新依赖。
/// 例外（Li 2026-11-02 批准）：登录底 sheet 弹窗（BearyLoginSheet）是最早一例，
/// 用本配方中性玻璃（顶栏同款）；2026-11-25 起该口径扩至全部底部弹窗。
/// 不要把底部弹窗的玻璃“统一”回实色底，其余窗口/弹窗仍走实色底。
enum BearyGlass {
    /// capsule 定形（2026-12-13 底栏外方框实证）：iOS 26+ 玻璃的形状不由
    /// layer.cornerRadius／clipsToBounds 裁——backdrop 照外接矩形渲染，
    /// 胶囊外露一圈直角方框（interactive 打开后边缘高光更明显）；
    /// 须用 cornerConfiguration 定形。layer 圆角只作低版本／减透明度
    /// 回退，调用点照旧设。胶囊形宿主（底栏底座、玻璃按钮）传 true。
    /// fallbackFill：无 tint 玻璃（评论输入胶囊）的回退填充——低版本
    /// 毛玻璃上叠此色、减透明度时以此色合成实色，保证与页面有对比；
    /// 与 tint 不可同传（同传时减透明度取 fallbackFill、低版本取 tint）；
    /// 不传则各回退路径与旧行为逐字一致（顶/底栏等调用点不动）。
    static func effectView(tint: UIColor? = nil, interactive: Bool = false, capsule: Bool = false, fallbackFill: UIColor? = nil) -> UIVisualEffectView {
        assert(tint == nil || fallbackFill == nil, "fallbackFill only for untinted glass")
        // M1+M8 减弱透明度：回退实色——有 tint 时取 tint 的不透明版
        //（栏＝实色 bg；登录 pill＝实色 ink），无 tint 无 fallbackFill
        // 时取 surface1；
        // UIVisualEffectView(effect: nil) 只剩 contentView 实色底，不再模糊。
        if UIAccessibility.isReduceTransparencyEnabled {
            let view = UIVisualEffectView(effect: nil)
            if let fallbackFill = fallbackFill {
                // fallbackFill 多为半透明系统填充色（如 secondarySystemFill）：
                // 垫一层页面底色合成不透明结果，滚动内容不透上来；
                // clipsToBounds 让垫色跟调用点 layer 圆角走，不露方角。
                view.backgroundColor = BearyColors.bg
                view.clipsToBounds = true
                view.contentView.backgroundColor = fallbackFill
            } else if let tint = tint {
                view.contentView.backgroundColor = UIColor { t in tint.resolvedColor(with: t).withAlphaComponent(1) }
            } else {
                view.contentView.backgroundColor = BearyColors.surface1
            }
            if capsule, #available(iOS 26.0, *) {
                view.cornerConfiguration = .capsule()
            }
            view.isUserInteractionEnabled = false
            return view
        }
        let view: UIVisualEffectView
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect()
            effect.tintColor = tint
            effect.isInteractive = interactive
            view = UIVisualEffectView(effect: effect)
        } else {
            view = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
            view.contentView.backgroundColor = tint ?? fallbackFill
            if fallbackFill != nil {
                // 无 tint 回退填充须跟调用点 layer 圆角走，毛玻璃方角不外露。
                view.clipsToBounds = true
            }
        }
        if capsule, #available(iOS 26.0, *) {
            view.cornerConfiguration = .capsule()
        }
        // 撤回批（2026-10-27，76 包死钮根因）：UIVisualEffectView 默认可交互，命中测试
        // 落在玻璃层上即吞掉触摸；经此 helper 出来的玻璃一律只做视觉（栏衬底与栏内按钮玻璃），
        // 触摸由上层内容/按钮本体接管，故永不参与触摸。
        view.isUserInteractionEnabled = false
        return view
    }

    /// 中性玻璃 tint：bg 52%（顶栏/底栏同款）。
    static var neutralTint: UIColor { BearyColors.alpha(BearyColors.bg, 0.52) }
}


/// 渐进模糊（规范 §6 滚动交界）：毛玻璃＋渐变遮罩，模糊从贴体处最强、向内容方向渐弱至透明。
/// 底栏垫（Li 2026-12-16 定全宽）：铺满屏幕宽度（+ 号橙钮区域也在
/// 渐变内），底边贴屏幕底边强度 1、向上 smoothstep 渐弱约 150pt
/// 消失，横向不羽化（到边即满强度）；深色叠黑 tint 压暗（0.62，
/// 文字滚到底栏区被压暗可读、亮内容不扩散成发光带）、浅色叠白 tint。
/// 材质 systemUltraThinMaterial（小半径模糊，扩散不远）；Reduce Transparency 开启
/// 直接隐藏垫片（不回退实色，免深色再成亮带）。
/// 垫片永不拦截触摸；遮罩烘焙为静态 alpha 图（纵横 smoothstep 相乘），尺寸/缩放
/// 变化时 layoutSubviews 重烘，不动画遮罩、不带阴影。
/// 124 实证（iOS 27 真机）：渐变遮罩绝不能直接挂毛玻璃自己身上——layer.mask 不裁
/// UIVisualEffectView 的 backdrop 模糊，垫片整块硬边显示；本类改普通容器包毛玻璃、
/// 遮罩挂容器层上，容器遮罩裁的是合成后的整棵子树，渐变才生效。
enum BearyProgressiveBlur {
    /// 垫片高：底边最强、向上渐弱至此高度完全消失。
    static let padHeight: CGFloat = 150

    enum Fade {
        /// 贴体边在下、向上方内容渐弱（底栏）。现行唯一方向。
        case up
    }

    static func pad(fade: Fade) -> BearyProgressiveBlurView {
        BearyProgressiveBlurView(fade: fade)
    }
}


/// 渐进模糊垫片：普通容器 UIView 包一层毛玻璃＋tint，烘焙遮罩挂容器层上。
/// 结构不可改回毛玻璃子类（见上方 124 实证：遮罩挂毛玻璃身上不生效）。
final class BearyProgressiveBlurView: UIView {
    let fade: BearyProgressiveBlur.Fade
    private let maskLayer = CALayer()
    private let effectView: UIVisualEffectView
    private var bakedSize: CGSize = .zero
    private var bakedScale: CGFloat = 0
    /// 抽屉首页左缘弯角切口（宿主坐标）：半径／宿主尺寸／本层原点。
    /// 烘进渐变遮罩 alpha，不另挂子遮罩（backdrop 不认，见抽屉侧）。
    private var cornerCut: (radius: CGFloat, hostSize: CGSize, origin: CGPoint)?
    private var bakedCornerCutKey = ""

    func setDrawerCornerCut(radius: CGFloat, hostSize: CGSize, originInHost: CGPoint) {
        let key = "\(radius)x\(hostSize.width)x\(hostSize.height)x\(originInHost.x)x\(originInHost.y)"
        guard key != bakedCornerCutKey else { return }
        bakedCornerCutKey = key
        cornerCut = (radius, hostSize, originInHost)
        bakedSize = .zero
        setNeedsLayout()
    }

    init(fade: BearyProgressiveBlur.Fade) {
        self.fade = fade
        let effectView = Self.makeEffectView()
        effectView.isUserInteractionEnabled = false
        self.effectView = effectView
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        pinEffectView()
        layer.mask = maskLayer
        applyReduceTransparency()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceTransparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil)
    }

    required init?(coder: NSCoder) {
        self.fade = .up
        let effectView = Self.makeEffectView()
        effectView.isUserInteractionEnabled = false
        self.effectView = effectView
        super.init(coder: coder)
        isUserInteractionEnabled = false
        pinEffectView()
        layer.mask = maskLayer
        applyReduceTransparency()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reduceTransparencyChanged),
            name: UIAccessibility.reduceTransparencyStatusDidChangeNotification,
            object: nil)
    }

    private static func makeEffectView() -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: UIBlurEffect(style: .systemUltraThinMaterial))
        // tint 均匀纯色放 contentView，统一由遮罩控制渐变：深色黑压暗、
        // 浅色白提亮，动态色随深浅自动跟随、无需 trait 回调。
        let tint = UIView()
        tint.isUserInteractionEnabled = false
        tint.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.black.withAlphaComponent(0.62)
                : UIColor.white.withAlphaComponent(0.18)
        }
        tint.translatesAutoresizingMaskIntoConstraints = false
        view.contentView.addSubview(tint)
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: view.contentView.topAnchor),
            tint.bottomAnchor.constraint(equalTo: view.contentView.bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: view.contentView.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: view.contentView.trailingAnchor),
        ])
        return view
    }

    @objc private func reduceTransparencyChanged() {
        applyReduceTransparency()
    }

    private func applyReduceTransparency() {
        isHidden = UIAccessibility.isReduceTransparencyEnabled
    }

    private func pinEffectView() {
        addSubview(effectView)
        effectView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            effectView.topAnchor.constraint(equalTo: topAnchor),
            effectView.bottomAnchor.constraint(equalTo: bottomAnchor),
            effectView.leadingAnchor.constraint(equalTo: leadingAnchor),
            effectView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = bounds.size
        guard size.width > 0, size.height > 0 else { return }
        maskLayer.frame = bounds
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 2
        guard size != bakedSize || scale != bakedScale else { return }
        bakedSize = size
        bakedScale = scale
        maskLayer.contents = Self.bakeMask(size: size, scale: scale, cornerCut: cornerCut)
        maskLayer.contentsGravity = .resize
    }

    /// 烘焙遮罩：纵向底边强度 1、向上 smoothstep 渐弱至顶边 0；
    /// 横向全宽满强度不羽化（Li 2026-12-16 全宽定版）。
    private static func bakeMask(size: CGSize, scale: CGFloat,
                                 cornerCut: (radius: CGFloat, hostSize: CGSize, origin: CGPoint)?) -> CGImage? {
        let width = max(1, Int((size.width * scale).rounded()))
        let height = max(1, Int((size.height * scale).rounded()))
        // CALayer.mask 只认 alpha：强度写进 RGBA 的 alpha 通道（预乘白）。
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        func smoothstep(_ t: Double) -> Double {
            let x = t.clampedToUnit
            return x * x * (3 - 2 * x)
        }
        for row in 0..<height {
            // row 0 在顶：距底边越近越强，底边行强度 1。
            let vertical = smoothstep(Double(row + 1) / Double(height))
            for column in 0..<width {
                var alpha = vertical
                // 左缘弯角切口：宿主坐标下左上／左下圆角外 alpha 归零，
                // 弧边 1pt smoothstep 抗锯齿，与首页统一遮罩同弧。
                if let cut = cornerCut, cut.radius > 0 {
                    let hx = cut.origin.x + (Double(column) + 0.5) / Double(scale)
                    let hy = cut.origin.y + (Double(row) + 0.5) / Double(scale)
                    let r = Double(cut.radius)
                    if hx < r {
                        let cy = hy < r ? r : (hy > Double(cut.hostSize.height) - r
                                               ? Double(cut.hostSize.height) - r : hy)
                        if cy != hy {
                            let dist = hypot(hx - r, hy - cy)
                            alpha *= smoothstep(r - dist + 0.5)
                        }
                    }
                }
                let value = UInt8((alpha * 255).rounded())
                let offset = (row * width + column) * 4
                pixels[offset] = value
                pixels[offset + 1] = value
                pixels[offset + 2] = value
                pixels[offset + 3] = value
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent)
    }
}


/// 玻璃按钮：BearyHit44Button + 背部玻璃底。只换按钮底质，不动图标/文字/尺寸/44pt 热区；
/// 点亮色、描边、边框等上层样式一律不动。圆角取半高（44×44 图标钮为圆、宽钮为 pill 形，与预览一致）。
/// 玻璃视图插在 index 0，位于 imageView/titleLabel 之下；backgroundColor 必须保持 clear，
/// 否则实色底会盖住玻璃——转换点须同步把原实色底改 clear（边框/描边不动）。
/// 范围（视觉清单第 12 项）：本类只允许用在栏内按钮（顶栏登录 pill、
/// 编辑器顶栏保存玻璃胶囊，2026-12-13 Li 定；草稿/日记本 2026-12-14 已去玻璃裸图标）、返回／关闭玻璃圆
/// （2026-12-11 Li 定：全屏／子页左上箭头、整页任务页右上叉，走
/// navCircle 工厂）、年度报告胶囊（2026-12-13 Li 定）与右下悬浮
/// 写日记 +（2026-12-14 Li 定，橙 tint）；其余页内按钮一律不用本类
/// （不用系统材质），不要再把它推广到全 App 按钮。
/// UIButton(type:) 在子类上调用仍走本类实例，现有 BearyHit44Button(type:) 调用点只改类名即可。
final class BearyGlassButton: BearyHit44Button {
    private var glassView: UIVisualEffectView?
    /// iOS 26+ interactive 玻璃走官方 UIButton.Configuration.glass()／
    /// prominentGlass()（2026-12-14 Li 真机：手插 UIGlassEffect 子视图
    /// 长按拖动不形变——effectView 关了交互防死钮，触摸根本到不了玻璃层；
    /// 就算打开交互也只有高光跟随，官方按压／拖动形变是系统按钮配置
    /// 自带的）。非 interactive（登录 pill）与低版本保留手插毛玻璃子视图。
    private(set) var usesSystemGlass = false
    private var storedImage: UIImage?
    private var storedTitle: String?
    private var storedTitleColor: UIColor?
    private var appliedFont: UIFont?
    private var appliedInsets: UIEdgeInsets?
    private var applyingSystemGlass = false

    /// 玻璃 tint：默认中性 bg 52%；顶栏登录 pill 置 BearyColors.ink
    /// （2026-11-04 黑白灰）；编辑器保存胶囊可保存态与右下悬浮 + 置
    /// BearyColors.orange（主操作橙，前景 onBrand）。
    var glassTint: UIColor? = BearyGlass.neutralTint {
        didSet {
            // 同值不重建：保存胶囊外观随打字高频刷新（启用态没变时
            // 反复赋值），重建玻璃视图纯浪费且可能闪一帧。
            guard oldValue != glassTint else { return }
            rebuildGlass()
        }
    }

    /// interactive 按压形变（返回／关闭玻璃圆、编辑器保存胶囊用；登录 pill 保持 false）。
    var glassInteractive = false {
        didSet {
            guard oldValue != glassInteractive else { return }
            rebuildGlass()
        }
    }

    /// 返回／关闭玻璃圆工厂：系统默认 regular 玻璃、无 tint、interactive
    /// 按压形变；减透明度时 effectView 回退实色 surface1。尺寸／图标／
    /// 回调仍由调用方定（常规 44×44，工厂关闭钮 40×40）。
    static func navCircle(type: UIButton.ButtonType) -> BearyGlassButton {
        let button = BearyGlassButton(type: type)
        button.glassInteractive = true
        button.glassTint = nil
        // 默认墨色（浅黑深白）：调用方忘了设 tint 时箭头/叉也不能白着看不见
        // （2026-12-13 搜索页实证）；需要别色的调用方后设覆盖。
        button.tintColor = BearyColors.ink
        return button
    }

    /// 模板图 tint 同步到 imageView：.custom 型按钮不保证把 tintColor
    /// 作用到模板图上（2026-12-13 搜索页返回箭头白着看不见），
    /// 在工厂类里统一兜住，全部玻璃圆调用点不再各漏各的。
    override func tintColorDidChange() {
        super.tintColorDidChange()
        imageView?.tintColor = tintColor
        if usesSystemGlass, !applyingSystemGlass { applySystemGlass() }
    }

    override func setImage(_ image: UIImage?, for state: UIControl.State) {
        super.setImage(image, for: state)
        imageView?.tintColor = tintColor
        if state == .normal {
            storedImage = image
            if usesSystemGlass { applySystemGlass() }
        }
    }

    override func setTitle(_ title: String?, for state: UIControl.State) {
        super.setTitle(title, for: state)
        if state == .normal {
            storedTitle = title
            if usesSystemGlass { applySystemGlass() }
        }
    }

    override func setTitleColor(_ color: UIColor?, for state: UIControl.State) {
        super.setTitleColor(color, for: state)
        if state == .normal {
            storedTitleColor = color
            if usesSystemGlass { applySystemGlass() }
        }
    }

    /// 官方玻璃配置：橙 tint（保存胶囊／悬浮 +）走 prominentGlass，
    /// 其余 glass()；前景恒显式写（storedTitleColor 优先、否则 tintColor），
    /// 不靠系统对比色猜（橙底须 onBrand 黑字）。font／insets 由调用方
    /// 旧写法（titleLabel.font／contentEdgeInsets）同步进来，见 layoutSubviews。
    private func applySystemGlass() {
        guard #available(iOS 26.0, *), usesSystemGlass else { return }
        applyingSystemGlass = true
        defer { applyingSystemGlass = false }
        let prominent = glassTint == BearyColors.orange
        var config: UIButton.Configuration = prominent ? .prominentGlass() : .glass()
        config.baseBackgroundColor = glassTint
        let foreground = storedTitleColor ?? tintColor
        config.baseForegroundColor = foreground
        config.image = storedImage
        config.title = storedTitle
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(
            top: contentEdgeInsets.top, leading: contentEdgeInsets.left,
            bottom: contentEdgeInsets.bottom, trailing: contentEdgeInsets.right)
        if let font = titleLabel?.font {
            appliedFont = font
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { container in
                var container = container
                container.font = font
                return container
            }
        }
        appliedInsets = contentEdgeInsets
        configuration = config
    }

    private func rebuildGlass() {
        if #available(iOS 26.0, *), glassInteractive {
            glassView?.removeFromSuperview()
            glassView = nil
            usesSystemGlass = true
            applySystemGlass()
            setNeedsLayout()
            return
        }
        usesSystemGlass = false
        configuration = nil
        glassView?.removeFromSuperview()
        let gv = BearyGlass.effectView(tint: glassTint, interactive: glassInteractive, capsule: true)
        gv.translatesAutoresizingMaskIntoConstraints = false
        // 玻璃只做底：层序钉死在图标/文字之下（2026-12-13 真机实证：
        // 只 insert at 0 不够，iOS 27 玻璃 backdrop 会压住同级 imageView，
        // ink 图标被压到约四成亮度看不清；文字同理须在玻璃之上）。
        gv.layer.zPosition = -1
        insertSubview(gv, at: 0)
        NSLayoutConstraint.activate([
            gv.topAnchor.constraint(equalTo: topAnchor),
            gv.bottomAnchor.constraint(equalTo: bottomAnchor),
            gv.leadingAnchor.constraint(equalTo: leadingAnchor),
            gv.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        glassView = gv
        setNeedsLayout()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        configureForeground()
        rebuildGlass()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureForeground()
        rebuildGlass()
    }

    /// 前景不许被系统变暗：禁用/高亮时 UIButton 默认把图片压淡，
    /// 玻璃底上再叠一层就看不清（2026-12-13 Li 真机报所有玻璃钮无色）；
    /// 禁用态颜色由调用方显式给（如保存胶囊灰字），不靠系统自动压淡。
    private func configureForeground() {
        backgroundColor = .clear
        adjustsImageWhenHighlighted = false
        adjustsImageWhenDisabled = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // 调用方旧写法后设 font／contentEdgeInsets 时同步进官方配置
        // （配置的 transformer 会盖 titleLabel.font，不同步字号就回默认）。
        if usesSystemGlass, !applyingSystemGlass,
           titleLabel?.font != appliedFont || contentEdgeInsets != appliedInsets {
            applySystemGlass()
        }
        glassView?.layer.cornerRadius = bounds.height / 2
        glassView?.clipsToBounds = true
        // 每轮布局后重申层序：UIButton 在状态/布局变化时会重排自带
        // imageView/titleLabel，玻璃沉底、前景置顶不能只在建钮时定一次。
        if let glassView = glassView {
            sendSubviewToBack(glassView)
        }
        if let imageView = imageView {
            imageView.layer.zPosition = 1
            bringSubviewToFront(imageView)
        }
        if let titleLabel = titleLabel {
            titleLabel.layer.zPosition = 1
            bringSubviewToFront(titleLabel)
        }
    }
}


// MARK: - 44pt 热区（B 组：只扩触摸帧，视觉帧一律不动）
// 口径（规格附录第 7 项已定）：默认优先扩到 44；排得很密的场景可例外不扩，
// 但默认仍扩到 44。扩热区逻辑本身不动。
// BearyHit44Button / BearyHit44SegmentedControl：point(inside:) 向外扩到至少 44x44，
// 小于 44 的轴按 (44-边长)/2 向两侧扩，已达 44 的轴不扩；不改约束、不改图标、不改布局。
// 先例：SceneDelegate 的 BearyHitExpandingButton（32 视觉扩 4pt 至 40）；本类是其通用版。
// final 已摘：BearyGlassButton 继承此类（玻璃批 CI 报错 inheritance from a final class 的修法；除继承外无其他影响）。
/// 44pt 热区共享实现：小于 minSize 的轴按差值一半向两侧扩，已达标的轴不扩。
enum BearyHit44 {
    static let minSize: CGFloat = 44
    static func expandedRect(for rect: CGRect) -> CGRect {
        let dx: CGFloat = rect.width < minSize ? (minSize - rect.width) / 2 : 0
        let dy: CGFloat = rect.height < minSize ? (minSize - rect.height) / 2 : 0
        return rect.insetBy(dx: -dx, dy: -dy)
    }
    static func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        expandedRect(for: bounds).contains(point)
    }
}

class BearyHit44Button: UIButton {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        BearyHit44.contains(point, in: bounds)
    }

    /// 读屏焦点框随热区扩到 44（UI133 N23，与日历标题栈同口径）。
    override var accessibilityFrame: CGRect {
        get {
            let frame = super.accessibilityFrame
            guard frame.width > 0, frame.height > 0 else { return frame }
            let dx = max(0, (BearyHit44.minSize - frame.width) / 2)
            let dy = max(0, (BearyHit44.minSize - frame.height) / 2)
            return frame.insetBy(dx: -dx, dy: -dy)
        }
        set { super.accessibilityFrame = newValue }
    }
}

/// 自钉子视图的可点容器：无 intrinsicContentSize，宽高由子视图约束链推导。
/// UIButton 的 intrinsic 只算自带 title/image，自钉标签时在 stack 里会被
/// 分到近乎零宽、标签逐字竖排（2026-12-13 编辑器地点实证）；这类容器
/// 改用本类，热区同样扩到 44。
final class BearyHit44Control: UIControl {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        BearyHit44.contains(point, in: bounds)
    }

    /// 读屏焦点框随热区扩到 44（UI133 N23，与日历标题栈同口径）。
    override var accessibilityFrame: CGRect {
        get {
            let frame = super.accessibilityFrame
            guard frame.width > 0, frame.height > 0 else { return frame }
            let dx = max(0, (BearyHit44.minSize - frame.width) / 2)
            let dy = max(0, (BearyHit44.minSize - frame.height) / 2)
            return frame.insetBy(dx: -dx, dy: -dy)
        }
        set { super.accessibilityFrame = newValue }
    }
}


final class BearyHit44SegmentedControl: UISegmentedControl {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        BearyHit44.contains(point, in: bounds)
    }

    /// 读屏焦点框随热区扩到 44（UI133 N23，与日历标题栈同口径）。
    override var accessibilityFrame: CGRect {
        get {
            let frame = super.accessibilityFrame
            guard frame.width > 0, frame.height > 0 else { return frame }
            let dx = max(0, (BearyHit44.minSize - frame.width) / 2)
            let dy = max(0, (BearyHit44.minSize - frame.height) / 2)
            return frame.insetBy(dx: -dx, dy: -dy)
        }
        set { super.accessibilityFrame = newValue }
    }

    /// 重拍回调：点按已选段抬起时触发，传抬起落点的段号。
    /// 底栏重拍走这条——与 valueChanged 同一条 UIControl 触摸管线
    ///（beginTracking/endTracking），不依赖分段器上的 UITapGestureRecognizer
    /// 与 .touchDown 事件：分段器默认点按动作会抢手势识别、且不发 .touchDown
    ///（见 SceneDelegate bottomSegmentChanged 的 W6 注释），#457 起挂在分段器
    /// 上的那只重拍手势在真机上从不触发，touchDown 快照恒为 -1、守卫恒失败，
    /// 重拍自上线起就没通过。未设回调时（首页顶栏分段器）行为与原来完全一致。
    var onRetapCurrentSegment: ((Int) -> Void)?
    private var retapTouchDownIndex: Int = -1
    private var retapTouchDownLocation: CGPoint = .zero

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        retapTouchDownIndex = selectedSegmentIndex
        retapTouchDownLocation = touch.location(in: self)
        return super.beginTracking(touch, with: event)
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        super.endTracking(touch, with: event)
        guard let touch = touch else { return }
        let location = touch.location(in: self)
        guard bounds.width > 0, bounds.contains(location) else { return }
        // 只认点按：抬起位置离按下位置超过 10pt 视为拖动，不算重拍
        //（与 UITapGestureRecognizer 的位移容差同口径）。
        guard abs(location.x - retapTouchDownLocation.x) <= 10,
              abs(location.y - retapTouchDownLocation.y) <= 10 else { return }
        let count = max(1, numberOfSegments)
        let segmentWidth = bounds.width / CGFloat(count)
        let tapped = min(count - 1, max(0, Int(location.x / segmentWidth)))
        guard tapped == retapTouchDownIndex else { return }
        onRetapCurrentSegment?(tapped)
    }

    override func cancelTracking(with event: UIEvent?) {
        super.cancelTracking(with: event)
        retapTouchDownIndex = -1
    }
}


/// 审查批3-40：胶囊文本输入统一配置（评论栏原手写：50 高胶囊的半高圆角、
/// surface2 底、墨字、框内灰占位 label）。只收视觉配置，高度／行数上限／
/// 尾钮槽位与 delegate 仍归调用方；数值与评论栏原写法逐项一致。
enum BearyCapsuleTextInput {
    static func configure(textView: UITextView, placeholderLabel: UILabel, placeholder: String, font: UIFont, verticalPad: CGFloat, leftInset: CGFloat) {
        textView.translatesAutoresizingMaskIntoConstraints = false
        textView.font = font
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = BearyColors.ink
        textView.backgroundColor = BearyColors.surface2
        textView.layer.borderWidth = 0
        textView.layer.cornerRadius = 25 // beary-lint: allow（50 高胶囊半高圆角，评论栏原值）
        textView.layer.masksToBounds = false
        textView.autocorrectionType = .default
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainerInset = UIEdgeInsets(top: verticalPad, left: leftInset, bottom: verticalPad, right: BearySpace.lg)
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        placeholderLabel.font = font
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = BearyColors.gray
        placeholderLabel.text = placeholder
        placeholderLabel.isAccessibilityElement = false
        textView.addSubview(placeholderLabel)
    }
}

// audit batch3 H: shared page dot (callers keep their spacing/current-state values)
enum BearyDotIndicator {
    static let dotSize: CGFloat = 6
    static func makeDot(color: UIColor, clipsToBounds: Bool = false) -> UIView {
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = color
        dot.layer.cornerRadius = dotSize / 2
        dot.clipsToBounds = clipsToBounds
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: dotSize),
            dot.heightAnchor.constraint(equalToConstant: dotSize),
        ])
        return dot
    }
}

// audit batch3 H: shared tooltip bubble (mood picker spec, unchanged values)
final class BearyTooltipView: UIView {
    let label = UILabel()
    private var hideTimer: Timer?
    init(text: String, accessibilityText: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.ink
        layer.cornerRadius = BearyCorners.single
        layer.masksToBounds = true
        isHidden = true
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = text
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.bg
        label.numberOfLines = 0
        label.isAccessibilityElement = true
        label.accessibilityLabel = accessibilityText
        addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.md + 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(BearySpace.md + 2)),
        ])
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(hide)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func toggle() {
        if isHidden {
            isHidden = false
            hideTimer?.invalidate()
            hideTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.hide() }
        } else { hide() }
    }
    @objc func hide() {
        hideTimer?.invalidate()
        hideTimer = nil
        isHidden = true
    }
}
