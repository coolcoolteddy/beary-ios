import UIKit

// ===== 底部 sheet：系统 UISheetPresentationController（自研容器退役）=====
// 全 App 底部 sheet 的唯一呈现入口（2026-11-20 移植支）：自研容器
// 整类删除，各 sheet 只留内容 VC＋show()，呈现一律走本文件。
// 保留的行为：抓手下滑关闭、点外面收起、关闭有退场动画（系统默认）；
// 一律不要 ×（各 sheet 自带 closeButton 已删，登录页自身的关闭行除外）；
// 上滑不动（单 detent，无可扩档）；高度自动适配内容；列表 sheet 间隙仍按
// BearySheetChrome 的 8/6/10/8（各页内容不动）。
// 高度：custom detent（读 preferredContentSize，封顶 88% 容器高），
// 自动贴合内容（登录等高内容 sheet 也按内容高，不留空）。
// 键盘：输入型 sheet（输入框／标签／地点）的停靠键盘顶升由各页内
// BearySheetKeyboardAvoidance 做（只跟停靠键盘，浮动/分屏不动，旧口径）；
// 登录页自带 inset 处理，不动。
// 背景缩小（2026-11-18 Li 定、2026-12-14 恢复、2026-12-16 Li
// 收窄）：弹窗叠在页面上（presenting 页本身是 modal，如详情页）
// 且高超过容器一半才把背景缩到 0.92 带圆角；已经是最底层页面
// （时间线主页等根页面）不缩，半屏及更矮只压暗；减动效不缩。
// 系统 sheet 无此能力，由 FloatingShadowHandler 逐帧驱动背景 transform。
// 面板底色实色 surface3、不透底（2026-11-30 Li 定，
// 作废 2026-11-25 无色液态玻璃口径——玻璃本身半透、透出背后内容；无色
// 超薄材质背板已删。顶栏／底栏／登录弹窗的玻璃不动，只改底部弹窗）；
// Threads 式悬浮圆角（2026-12-13 Li 定）：呈现层原地裁剪——卡片轮廓
// 按 container 坐标算总留边 8（上 28／下跟屏幕角同心），内容 mask／
// 系统底板 mask／阴影背板三者同框同 path；系统宿主本身已内缩时不再
// 二次内缩（2026-12-14 真机：双重内缩使内容留边 16、mask 弧被系统
// 轮廓盖掉、阴影背板漏宿主偏移落在屏顶成暗带，见 FloatingShadowHandler）；
// 不包容器 VC，内容约束／
// 量高／抓手／点外／下滑／键盘／iPad 居中／不可关闭路径一律原样；
// 出现/消失走系统弹簧，不再是 0.38s/damping 0.7 定制弹簧；iPad 宽屏 600
// iPad 宽屏 600 居中靠 widthFollowsPreferredContentSizeWhenEdgeAttached 保证。
// 部署目标 iOS 16.0。

/// 内容高 sizing：各 sheet VC 已有的 updatePreferredContentSize(extraBottomInset:)。
/// 登录页不走本协议（它在 viewDidLayoutSubviews 里直接算 preferredContentSize）。
protocol BearySystemSheetSizing: AnyObject {
    func updatePreferredContentSize(extraBottomInset: CGFloat)
}

enum BearySystemSheet {

    private static let customDetentIdentifier = UISheetPresentationController.Detent.Identifier("bearySystemSheetContent")
    /// 键盘升档 detent（2026-12-14 Li 定：带输入框弹窗键盘弹起
    /// 升大档、收键盘回原档；放大贴边保留）。只在停靠键盘期间
    /// 挂进 detents，收键盘摘掉，无键盘时不可上滑扩档（旧口径）。
    private static let keyboardDetentIdentifier = UISheetPresentationController.Detent.Identifier("bearySystemSheetKeyboardLarge")
    /// 底 sheet 高封顶（旧容器口径：min(内容高, 88% 容器高)）。
    private static let maxHeightRatio: CGFloat = 0.88
    /// 系统 sheet 内容底边距（Li 2026-11-27 定：16→8）。
    static let contentBottomPadding: CGFloat = 8
    /// 悬浮卡片内有效安全区底（2026-12-13 Li 真机：所有弹窗底部
    /// 空隙过大）。悬浮留边 8 后，内容仍锚系统安全区底（34）再减
    /// contentBottomPadding，指示区那份被关进卡内、卡外又多留边，
    /// 按钮距卡片底边 34。把 sheet 有效安全区底统一压到 16：按钮
    /// 距卡片底边 16、距屏幕底 24（留边 8＋卡内 16）；无指示区
    /// 机型反向补足到同一口径。量高公式读 view.safeAreaInsets.bottom
    /// 自动跟随，进场前 extraBottomInset 传本值与进窗口后一致。
    static let floatingBottomSafeArea: CGFloat = 16

    /// 标准弹出：按 presenter 宽算 sheet 宽并预排一次内容高，再配系统 sheet 并 present。
    /// 调用方 show() 原有的 loadViewIfNeeded／frame／layout／updatePreferredContentSize
    /// 由本方法统一做，不再各写一套。completion 在 present 完成回调里调
    /// （草稿箱编辑器侧的 isDraftBoxPresenting 防重入旗靠它复位，见调用点）。
    /// dismissable=false 时：isModalInPresentation=true（禁下滑关闭）、不挂点外关闭手势、
    /// 抓手隐藏——供强制更新这类不可关闭的 sheet 用；其余 sheet 一律默认 true。
    /// 返回是否真的发起了 present：守卫吞掉时回 false，调用方据此
    /// 决定要不要记「已展示」（B18：先记后弹失败会把公告烧掉）。
    @discardableResult
    static func present(_ sheet: UIViewController, from presenter: UIViewController, dismissable: Bool = true, completion: (() -> Void)? = nil) -> Bool {
        // N6：有在途弹窗时不叠弹：presenter 已 present 另一弹窗时再 present 会被
        // 系统静默丢弃、点按无反应（BearyConfirmSheet.show:62 同款守卫）；
        // 先到的弹窗为准，只跳过本次弹出，不动已有弹窗的关闭行为。
        let presenter = BearyPlusGate.topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else {
            // 链顶正在退场：等退场完补弹一次，不吞点按（opt-B13）。
            presenter.transitionCoordinator?.animate(alongsideTransition: nil) { _ in
                present(sheet, from: presenter, dismissable: dismissable, completion: completion)
            }
            return false
        }
        // 面板实色不透底（2026-11-30 Li 定，作废 11-25 无色液态玻璃口径）：
        // 玻璃半透、透出背后内容；改走实色 surface3（浅 #F5F5F5／深 #18181C）。
        sheet.view.backgroundColor = BearyColors.surface3
        sheet.loadViewIfNeeded()
        let presenterWidth = presenter.view.bounds.width
        let sheetWidth: CGFloat = presenterWidth >= 821 ? min(BearyDesktop.columnWidth, presenterWidth - 32) : presenterWidth
        sheet.view.frame = CGRect(x: 0, y: 0, width: max(sheetWidth, 1), height: 800)
        sheet.view.setNeedsLayout()
        sheet.view.layoutIfNeeded()
        // 悬浮底空隙（见 floatingBottomSafeArea）：基准取 window 安全区，
        // 不取 presenter 的——嵌套弹窗时 presenter 已被压到 16、带
        // tab bar 时 presenter 安全区也含栏高，都会算错。iPad 宽屏
        // sheet 不贴屏幕底，不压。量高 extra 传有效值，进场前后一致。
        let windowSafeBottom = presenter.view.window?.safeAreaInsets.bottom
            ?? presenter.view.safeAreaInsets.bottom
        let isPhoneWidth = presenterWidth < 821
        if let sizing = sheet as? BearySystemSheetSizing {
            sizing.updatePreferredContentSize(
                extraBottomInset: isPhoneWidth ? floatingBottomSafeArea : windowSafeBottom
            )
        }
        if sheet.preferredContentSize.width <= 0 {
            sheet.preferredContentSize.width = sheetWidth
        }
        configure(sheet, dismissable: dismissable, windowSafeBottom: isPhoneWidth ? windowSafeBottom : nil)
        installAccessibilityFocusHandoff(for: sheet, presenter: presenter)
        if !dismissable {
            sheet.isModalInPresentation = true
        }
        presenter.present(sheet, animated: BearyMotion.animated(true)) {
            if dismissable {
                installOutsideTapDismiss(for: sheet)
            }
            completion?()
        }
        return true
    }

    /// 审查批2-41：sheet 开合移交读屏焦点——挂一个零尺寸子 VC，
    /// 出现时 post .screenChanged 到 sheet、消失时移回 presenter，
    /// 焦点不再留在被遮页。重复安装只挂一次。
    private static func installAccessibilityFocusHandoff(for sheet: UIViewController, presenter: UIViewController?) {
        // 导航容器不直接挂子 VC（会混进栈），挂到栈顶页。
        let host = (sheet as? UINavigationController)?.topViewController ?? sheet
        guard !host.children.contains(where: { $0 is SheetAccessibilityFocusViewController }) else { return }
        let focus = SheetAccessibilityFocusViewController()
        focus.presenter = presenter
        host.addChild(focus)
        focus.view.frame = .zero
        focus.view.isHidden = true
        focus.view.isAccessibilityElement = false
        host.view.addSubview(focus.view)
        focus.didMove(toParent: host)
    }

    /// 审查批3-45：整页 pageSheet 呈现变体（年度回顾／词汇指纹详情原三处
    /// 各自 .pageSheet 直 present）。与内容高底部 sheet 不同：不设 detent／
    /// 抓手／底色，页面自带底色与关闭钮；呈现动画与原写法一致
    /// （BearyMotion.animated(true)）。presented 守卫仍归调用方。
    /// 整页不做悬浮留边（2026-12-13 悬浮圆角只管底部弹窗），保持原样。
    static func presentPageSheet(_ sheet: UIViewController, from presenter: UIViewController) {
        sheet.modalPresentationStyle = .pageSheet
        presenter.present(sheet, animated: BearyMotion.animated(true), completion: nil)
    }

    /// 只配系统 sheet、不 present（present() 内部用；外部调用方须先
    /// loadViewIfNeeded＋layoutIfNeeded 算好 preferredContentSize 再调）。
    /// windowSafeBottom 非空时把有效安全区底压到 floatingBottomSafeArea
    /// （量高已按该值算好，见 present）；nil 不压（iPad 宽屏）。
    /// 压安全区放在量高之后：离窗 fitting 不受 additional 影响。
    static func configure(_ sheet: UIViewController, dismissable: Bool = true, windowSafeBottom: CGFloat? = nil) {
        if let windowSafeBottom {
            sheet.additionalSafeAreaInsets.bottom = floatingBottomSafeArea - windowSafeBottom
        }
        // 面板实色不透底（2026-11-30 Li 定，作废 11-25 无色液态玻璃口径）：
        // 玻璃半透、透出背后内容；改走实色 surface3（浅 #F5F5F5／深 #18181C）。
        // 无色超薄材质背板已删（installGlassBackdrop 随之删除）；各 sheet VC
        // 自己的 view.backgroundColor = .clear 先跑、本方法后跑，以这里为准。
        // 悬浮裁剪同在此统一装（2026-12-13）：手写顶角／applyTopCorners
        // 的 sheet 都被 mask 收成同一悬浮轮廓，留边处透明。
        sheet.loadViewIfNeeded()
        BearySheetChrome.applyFloatingCorners(to: sheet.view)
        installAccessibilityFocusHandoff(for: sheet, presenter: sheet.presentingViewController)
        sheet.modalPresentationStyle = .pageSheet
        guard let spc = sheet.sheetPresentationController else { return }
        spc.prefersGrabberVisible = dismissable
        // 系统圆角是单值，做不到上 28／下跟屏幕角同心：取上角值保底
        // （2026-12-14 真机取下角 54 时宿主全角裁剪把上角也裁成约 54，
        // 内容 mask 的上 28 完全被盖）；下角 54 靠呈现后 handler 清掉
        // 宿主祖先层的系统圆角裁剪、由内容/底板同款 mask 定轮廓，
        // 清不掉时退化为上下同 28，不再上角过大。
        spc.preferredCornerRadius = BearySheetChrome.topCornerRadius
        spc.prefersScrollingExpandsWhenScrolledToEdge = false
        spc.detents = detents(for: sheet)
        spc.selectedDetentIdentifier = spc.detents.first?.identifier
        // 遮罩改自有 scrim（2026-12-13 Li 真机：系统压暗层出现／
        // 消失生硬）：公开 API 关系统 dimming，压暗由 FloatingShadowHandler
        // 的全屏 scrim 随转场进度淡入淡出（拖动下滑同步变淡）；
        // scrim 本身阻断背后触摸，undimmed 档背景可交互的副作用不外露，
        // 点外关闭手势挂 container 照常收到。
        spc.largestUndimmedDetentIdentifier = customDetentIdentifier
        spc.widthFollowsPreferredContentSizeWhenEdgeAttached = true
    }

    /// 量高结果落位（各 sheet 现行同款尾段）：preferredContentSize 真变
    /// 才写入并刷新 detent，不变直接跳过防布局循环。各页量高公式不同
    /// （滚动区＋按钮组／整体系 fitting／手工分段），只收这一段。
    static func applyPreferredContentSize(_ preferred: CGSize, for vc: UIViewController) {
        guard vc.preferredContentSize != preferred else { return }
        vc.preferredContentSize = preferred
        refreshDetentsIfNeeded(for: vc)
    }

    /// 内容高量高 helper（审查批3 G组 93）：各 sheet 原逐字复制的
    /// 「按当前宽 fitting 各内容段、逐段 ceil 相加＋底边距＋安全区
    /// ＋extraBottomInset、变了才写 preferredContentSize 并刷新
    /// detent」收一处。普通滚动 sheet 传 [scrollContentView]、
    /// 底边距 0；滚动＋底部按钮组传两段、底边距 contentBottomPadding。
    /// 宽为 0 时的回落宽各保现行（多数 375，公告走 bearyFallbackWidth）。
    static func applyFittingContentSize(
        for vc: UIViewController,
        contentViews: [UIView],
        bottomPadding: CGFloat = 0,
        fallbackWidth: CGFloat = 375,
        extraBottomInset: CGFloat = 0
    ) {
        let width = vc.view.bounds.width > 0 ? vc.view.bounds.width : fallbackWidth
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        var height: CGFloat = 0
        for contentView in contentViews {
            height += ceil(contentView.systemLayoutSizeFitting(
                target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel
            ).height)
        }
        // 安全区只算悬浮口径一份（2026-12-16 Li 真机：语言弹窗说明与
        // 选项卡中间空一大块）：系统 sheet 的 view 安全区底可能仍是
        // 窗口的 34（additionalSafeAreaInsets 压到 16 未生效），量高
        // 若照单全收，detent 比内容高一截，多出的高度全堆进滚动区
        // 成空隙。封顶 floatingBottomSafeArea，与进场前 extra 传值
        // 同口径，进场前后量高一致；iPad 安全区底为 0 不受影响。
        height += bottomPadding + min(vc.view.safeAreaInsets.bottom, floatingBottomSafeArea) + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if vc.preferredContentSize != preferred {
            vc.preferredContentSize = preferred
            refreshDetentsIfNeeded(for: vc)
        }
    }

    /// 内容高变化后重算 detent（custom detent 用；未呈现／非系统 sheet 时无操作）。
    /// 各页在 preferredContentSize 真变时调一次（updatePreferredContentSize 内）。
    static func refreshDetentsIfNeeded(for vc: UIViewController) {
        guard vc.isViewLoaded, vc.view.window != nil else { return }
        guard let spc = vc.sheetPresentationController else { return }
        guard spc.detents.contains(where: { $0.identifier == customDetentIdentifier }) else { return }
        // 键盘升档期间内容高变化（如选封面刷新）不把大档刷掉。
        let raised = spc.selectedDetentIdentifier == keyboardDetentIdentifier
        spc.animateChanges {
            spc.detents = detents(for: vc, keyboardRaised: raised)
        }
    }

    private static func detents(for sheet: UIViewController, keyboardRaised: Bool = false) -> [UISheetPresentationController.Detent] {
        guard keyboardRaised else { return [customDetent(for: sheet)] }
        return [customDetent(for: sheet), keyboardDetent()]
    }

    /// 键盘大档：占满键盘上方可用高（不再封顶 88%），贴边放大
    /// 是 Li 2026-12-14 定版保留的形态，两侧垫色由 handler 的
    /// padView 与卡面同色补齐。
    private static func keyboardDetent() -> UISheetPresentationController.Detent {
        UISheetPresentationController.Detent.custom(identifier: keyboardDetentIdentifier) { context in
            context.maximumDetentValue
        }
    }

    /// 键盘升／降档（FloatingShadowHandler 键盘监听调）：升档挂
    /// 大档并选中，降档先选回内容档再摘大档，同 animateChanges
    /// 一次完成，收键盘动画与 detent 回落同帧。
    fileprivate static func setKeyboardRaised(_ raised: Bool, for sheet: UIViewController) {
        guard let spc = sheet.sheetPresentationController else { return }
        let isRaised = spc.selectedDetentIdentifier == keyboardDetentIdentifier
        guard raised != isRaised else { return }
        spc.animateChanges {
            if raised {
                spc.detents = detents(for: sheet, keyboardRaised: true)
                spc.selectedDetentIdentifier = keyboardDetentIdentifier
            } else {
                spc.selectedDetentIdentifier = customDetentIdentifier
                spc.detents = detents(for: sheet)
            }
        }
    }

    private static func customDetent(for sheet: UIViewController) -> UISheetPresentationController.Detent {
        UISheetPresentationController.Detent.custom(identifier: customDetentIdentifier) { [weak sheet] context in
            let contentHeight = sheet?.preferredContentSize.height ?? 0
            let maxHeight = context.maximumDetentValue * maxHeightRatio
            guard contentHeight > 0 else { return maxHeight * 0.5 }
            return min(contentHeight, maxHeight)
        }
    }

    /// 点外面收起：系统 sheet 默认点遮罩不关，容器上挂点按手势补齐（旧容器口径）。
    /// 手势挂 containerView 上，点按落在 sheet 框内时忽略（按钮／滚动照常）。
    private static func installOutsideTapDismiss(for sheet: UIViewController) {
        guard let containerView = sheet.sheetPresentationController?.containerView else { return }
        let handler = OutsideTapDismissHandler(sheet: sheet)
        // 手势的 target 与 delegate 都是弱引用，不强持有 handler：
        // 只靠局部变量时装完即释放，点外手势永远没人接（2026-12-14
        // Li 真机：所有弹窗点外部不能取消）。挂 associated object
        // 到 sheet 上强持有，随 sheet 释放；同一 sheet 再呈现时
        // 新 handler 覆盖旧的，旧手势在旧 container 上一并失效。
        objc_setAssociatedObject(sheet, &outsideTapHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let tap = UITapGestureRecognizer(target: handler, action: #selector(OutsideTapDismissHandler.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = handler
        containerView.addGestureRecognizer(tap)
    }

    /// 点外手势的 target／delegate：由 sheet 的 associated object
    /// 强持有（见 installOutsideTapDismiss）；sheet 只弱引用。
    private final class OutsideTapDismissHandler: NSObject, UIGestureRecognizerDelegate {
        private weak var sheet: UIViewController?

        init(sheet: UIViewController) {
            self.sheet = sheet
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let sheet = sheet, let containerView = gesture.view, let presentedView = sheet.view else { return }
            let point = gesture.location(in: containerView)
            // 悬浮留边（左右下总留边 8pt 透明带）算卡片外，点之关闭；
            // 卡片框内点按仍忽略，按钮／滚动照常。卡框走 container
            // 坐标（presentedView.frame 是宿主内坐标，漏宿主偏移会错位，
            // 与阴影背板暗带同根，2026-12-14 真机）。
            let cardFrame = BearySystemSheet.floatingCardFrame(
                sheetView: presentedView, containerView: containerView
            )
            // 按轮廓判内外：圆角镂空区算卡外，点之关闭。
            guard !BearySheetChrome.floatingCardPath(cardRect: cardFrame).contains(point) else { return }
            // 登录页等自定义关闭路径：先问 presentationController delegate；
            // delegate 拦下（shouldDismiss=false）时由它自己走取消路径并关闭。
            // shouldDismiss 是 optional 方法：未实现时可选链回 nil、不拦下，直接 dismiss。
            if let pc = sheet.presentationController,
               let delegate = pc.delegate,
               delegate.presentationControllerShouldDismiss?(pc) == false {
                delegate.presentationControllerDidAttemptToDismiss?(pc)
                return
            }
            // polish-p3-25：点外关闭走减动效门控（与 present 同口径）。
            sheet.dismiss(animated: BearyMotion.animated(true))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }
    }

    /// 悬浮卡片在 container 坐标系下的框（内容 mask／底板 mask／阴影
    /// 背板／点外关闭共用唯一口径）：总留边 floatingMargin，系统宿主
    /// 已内缩的部分不再二次内缩——宿主贴边时内缩满 8，宿主已留边 8
    /// 时内缩 0（2026-12-14 真机内容留边 16 即双重内缩）；iPad 居中
    /// 宿主离边远，内缩 0、卡框不扩张；键盘顶升宿主离底远，底内缩 0
    /// 卡底贴宿主底；下滑拖动宿主越过容器底，底内缩封顶 8 卡随宿主走。
    fileprivate static func floatingCardFrame(sheetView: UIView, containerView: UIView) -> CGRect {
        let rootFrame = sheetView.convert(sheetView.bounds, to: containerView)
        let margin = BearySheetChrome.floatingMargin
        let containerBounds = containerView.bounds
        let leftInset = min(margin, max(0, margin - (rootFrame.minX - containerBounds.minX)))
        let rightInset = min(margin, max(0, margin - (containerBounds.maxX - rootFrame.maxX)))
        let bottomInset = min(margin, max(0, margin - (containerBounds.maxY - rootFrame.maxY)))
        return CGRect(
            x: rootFrame.minX + leftInset,
            y: rootFrame.minY,
            width: max(rootFrame.width - leftInset - rightInset, 0),
            height: max(rootFrame.height - bottomInset, 0)
        )
    }

    /// 悬浮卡片阴影背板（2026-12-13）：root view 的 mask 会把自身阴影
    /// 一并裁掉，故在 container 里 sheet view 下方贴一张同轮廓的
    /// surface3 背板只出阴影，KVO 跟随 sheet frame——出现／下滑拖动／
    /// 退场全程贴合。由焦点移交子 VC 的 viewWillAppear 调（present 与
    /// configure 两条路径都覆盖），viewDidDisappear 摘掉。
    fileprivate static func installFloatingShadow(for sheet: UIViewController, animated: Bool) {
        guard let containerView = sheet.sheetPresentationController?.containerView else { return }
        if let handler = objc_getAssociatedObject(sheet, &floatingShadowHandlerKey) as? FloatingShadowHandler,
           handler.isInstalled(in: containerView) {
            handler.update()
            handler.animateScrim(to: 1, sheet: sheet, animated: animated)
            return
        }
        let handler = FloatingShadowHandler(sheet: sheet, containerView: containerView)
        objc_setAssociatedObject(sheet, &floatingShadowHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        handler.animateScrim(to: 1, sheet: sheet, animated: animated)
    }

    /// 退场时遮罩随转场淡出（交互下滑拖动同步变淡、取消回滚恢复）。
    fileprivate static func fadeFloatingScrim(for sheet: UIViewController, animated: Bool) {
        guard let handler = objc_getAssociatedObject(sheet, &floatingShadowHandlerKey) as? FloatingShadowHandler else { return }
        handler.animateScrim(to: 0, sheet: sheet, animated: animated)
    }

    fileprivate static func removeFloatingShadow(for sheet: UIViewController) {
        guard let handler = objc_getAssociatedObject(sheet, &floatingShadowHandlerKey) as? FloatingShadowHandler else { return }
        handler.remove()
        objc_setAssociatedObject(sheet, &floatingShadowHandlerKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private final class FloatingShadowHandler: NSObject {
        private weak var sheet: UIViewController?
        private weak var containerView: UIView?
        private let shadowView = UIView()
        /// 内容层同款悬浮 mask：configure 时装的 mask 在系统呈现层
        /// 接管后未见生效（2026-12-14 真机可见弧线是系统底板单值
        /// 圆角与内容直边的交集，上约 16／下约 20，非定版上 28／
        /// 下同心），故呈现后由本 handler 按 container 卡框重申，
        /// 与底板 mask、阴影背板同框同 path。
        private let contentMask = CAShapeLayer()
        private var lastCardInRoot: CGRect?
        private var lastShadowSize: CGSize?
        /// 跟随宿主 presentation 位置：呈现/退场动画与下滑拖动动的是
        /// 系统宿主，sheetView 在宿主内的 frame 不变，KVO center 跟不
        /// 到；displayLink 采样宿主 presentation frame 的偏移，阴影
        /// 背板全程贴卡。只在弹窗存续期跑，remove 时停。
        private var displayLink: CADisplayLink?
        /// 自有压暗遮罩（系统 dimming 已在 configure 关掉）：全屏
        /// scrimColor，alpha 由转场 alongside 动画驱动——出现淡入、
        /// 消失淡出、交互下滑拖动同步变淡、取消回滚恢复；不监听
        /// center（KVO 只报动画终值、键盘顶升也会误触发）。本身
        /// 阻断背后触摸（undimmed 档背景可交互，靠它挡），读屏
        /// modal 防遍历穿到背景。
        private let scrimView = UIView()
        /// 系统 sheet 自带底板（material 复合层）的同款悬浮 mask：
        /// root view 的 mask 只裁内容层，底板填满整个 sheet frame，
        /// 左右下留边 8pt 处露出底板系统色、与面板 surface3 不一致
        /// （2026-12-13 Li 真机：深色两侧一圈浅灰带）。给底板加同一
        /// 轮廓 mask，留边才真透明露出压暗背景；不用 clear（颜色在
        /// 内层 material，外层清色无效）、不用 hidden（抓手可能在
        /// 底板子树里）。抓手在顶部中央、落在裁切轮廓内，不受影响。
        private var maskedBackgrounds: [UIView: CAShapeLayer] = [:]
        /// 键盘升档两侧垫色（2026-12-14 Li 定）：放大贴边后卡左右
        /// 留边 8 露系统底板色、与卡面不一致；pad 垫满宿主框、
        /// 色取 sheet 底色，上圆角同卡顶，键盘态显示、收起隐藏，
        /// 两侧条与卡面同色读作整块放大弹窗。
        private let padView = UIView()
        private var isKeyboardRaised = false
        private var keyboardTokens: [NSObjectProtocol] = []
        private var observations: [NSKeyValueObservation] = []
        /// 背景缩小（2026-11-18 Li 定、2026-12-14 恢复、2026-12-16
        /// Li 收窄）：高弹窗（卡高 > 容器高一半）且背后还有页面
        /// （presenting 页本身是 modal）才缩到 0.92 带圆角；最底层
        /// 页面（根页面，如时间线主页）不缩，矮弹窗只压暗。
        /// 背景视图取 presenting VC 沿 parent 爬到顶的 view（整屏
        /// chrome／modal 页本身，连顶底栏一起缩）；原 transform／
        /// 圆角／裁剪捕获后在 remove 时完整恢复。缩放露出的边缘
        /// 垫纯黑 backdrop（懒插入，矮弹窗不插、不闪黑）。
        private weak var backgroundView: UIView?
        private let backdropView = UIView()
        private var baseTransform: CGAffineTransform = .identity
        private var baseCornerRadius: CGFloat = 0
        private var baseClipsToBounds = false
        private var baseMasksToBounds = false
        private var currentBackgroundScale: CGFloat = 1
        /// 背后是否还有页面（2026-12-16 Li 定）：presenting 页沿
        /// parent 爬到顶后自身还有 presentingViewController，说明
        /// 它是叠在别的页面上的 modal（详情／编辑器／设置等），
        /// 弹窗叠它时背景缩小；爬到顶无 presenting 即根／最底层
        /// 页面（时间线主页、回顾、抽屉等 chrome 子页），不缩。
        private var hasPageBehind = false
        private var lastScaleTimestamp: CFTimeInterval = 0
        private var wasTallSheet = false
        /// 当前持有背景缩放的 handler（连弹防竞写）：新弹窗捕获同一
        /// 背景时沿用旧 handler 捕获的原值并接管，旧 handler 的
        /// update／restore 变无操作，免把 0.92 采成原值或互相覆盖。
        private static weak var activeBackgroundHandler: FloatingShadowHandler?
        private static let backgroundMinScale: CGFloat = 0.92
        private static let backgroundCornerRadius: CGFloat = 36 // beary-lint: allow（背景缩小卡片圆角，2026-12-14 恢复定版）

        init(sheet: UIViewController, containerView: UIView) {
            self.sheet = sheet
            self.containerView = containerView
            super.init()
            // 背板本身透明、只出 shadowPath 的阴影：实色底会把卡片
            // 圆角外的方角填上 surface3，悬浮轮廓就没了。
            shadowView.backgroundColor = .clear
            shadowView.isUserInteractionEnabled = false
            shadowView.isAccessibilityElement = false
            shadowView.alpha = 0
            BearyShadow.applyRaised(to: shadowView.layer)
            scrimView.frame = containerView.bounds
            scrimView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            scrimView.backgroundColor = BearyColors.sheetScrim
            scrimView.alpha = 0
            scrimView.isAccessibilityElement = false
            scrimView.accessibilityViewIsModal = true
            padView.isUserInteractionEnabled = false
            padView.isAccessibilityElement = false
            padView.alpha = 0
            padView.clipsToBounds = true
            padView.layer.cornerRadius = BearySheetChrome.topCornerRadius
            padView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            containerView.insertSubview(shadowView, belowSubview: sheet.view)
            containerView.insertSubview(padView, belowSubview: shadowView)
            containerView.insertSubview(scrimView, belowSubview: padView)
            installKeyboardObserver()
            captureBackground(for: sheet)
            backdropView.backgroundColor = .black
            backdropView.isUserInteractionEnabled = false
            backdropView.isAccessibilityElement = false
            backdropView.alpha = 0
            backdropView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            observations = [
                sheet.view.observe(\.center, options: [.new]) { [weak self] _, _ in self?.update() },
                sheet.view.observe(\.bounds, options: [.new]) { [weak self] _, _ in self?.update() },
                sheet.view.observe(\.alpha, options: [.new]) { [weak self] _, _ in self?.update() },
            ]
            let link = CADisplayLink(target: self, selector: #selector(displayLinkTick))
            link.add(to: .main, forMode: .common)
            displayLink = link
            update()
        }

        @objc private func displayLinkTick() {
            // sheet 已释放而 remove 未被调到时自停，免 displayLink
            // 强持有 handler 空转。
            guard sheet != nil, shadowView.superview != nil else {
                // remove 没被调到就自停时也恢复背景，免 transform 残留。
                restoreBackground()
                displayLink?.invalidate()
                displayLink = nil
                return
            }
            update()
        }

        func isInstalled(in containerView: UIView) -> Bool {
            shadowView.superview === containerView
        }

        /// 遮罩（与阴影背板同进度）淡入／淡出：有转场协调器就挂
        /// alongside 跟弹窗同曲线、交互拖动同步 scrub、取消回滚
        /// 恢复；减动效／无转场直设终值，不留无遮罩弹窗或残留黑层。
        func animateScrim(to target: CGFloat, sheet: UIViewController, animated: Bool) {
            guard animated, let coordinator = sheet.transitionCoordinator else {
                scrimView.alpha = target
                shadowView.alpha = target
                return
            }
            let registered = coordinator.animate(alongsideTransition: { [weak self] _ in
                self?.scrimView.alpha = target
                self?.shadowView.alpha = target
            }, completion: { [weak self] context in
                if context.isCancelled {
                    self?.scrimView.alpha = 1 - target
                    self?.shadowView.alpha = 1 - target
                }
            })
            if !registered {
                scrimView.alpha = target
                shadowView.alpha = target
            }
        }

        func update() {
            guard let sheetView = sheet?.view, let containerView = containerView,
                  sheetView.superview != nil else { return }
            // 卡框一律 container 坐标：旧写法拿 sheetView.frame（宿主
            // 内坐标，原点约 0）偏移背板，漏宿主顶偏移，透明背板的
            // shadowPath 内侧透影在屏顶成一整块暗带（2026-12-14 真机
            // 暗区高与弹窗卡同高、暗度与 shadowOpacity 一致）。
            let cardFrame = BearySystemSheet.floatingCardFrame(
                sheetView: sheetView, containerView: containerView
            )
            // 呈现/退场动画中宿主 model frame 已是终值、presentation
            // 还在路上：背板按两者偏移跟随视觉位置，下滑拖动同理。
            var host = sheetView
            while let superview = host.superview, superview !== containerView {
                host = superview
            }
            var presentationOffset = CGPoint.zero
            if host.superview === containerView,
               let presentationFrame = host.layer.presentation()?.frame {
                presentationOffset = CGPoint(
                    x: presentationFrame.minX - host.frame.minX,
                    y: presentationFrame.minY - host.frame.minY
                )
            }
            let shadowFrame = cardFrame.offsetBy(
                dx: presentationOffset.x, dy: presentationOffset.y
            )
            if shadowView.frame != shadowFrame {
                shadowView.frame = shadowFrame
            }
            updateBackgroundScale(
                cardFrame: cardFrame,
                presentationOffsetY: presentationOffset.y,
                containerView: containerView
            )
            // pad 垫满宿主框（贴边放大形态），色随 sheet 底色
            // （分组弹窗 willAppear 覆盖底色也在此跟随）。
            let padFrame = host.frame.offsetBy(
                dx: presentationOffset.x, dy: presentationOffset.y
            )
            if padView.frame != padFrame {
                padView.frame = padFrame
            }
            if padView.backgroundColor != sheetView.backgroundColor {
                padView.backgroundColor = sheetView.backgroundColor
            }
            // shadow alpha 由 animateScrim 与遮罩同进度驱动，不在此
            // 跟 sheet alpha（KVO 终值会把淡入打回全亮、生硬突现）。
            if scrimView.frame != containerView.bounds {
                scrimView.frame = containerView.bounds
            }
            if lastShadowSize != cardFrame.size {
                lastShadowSize = cardFrame.size
                shadowView.layer.shadowPath = BearySheetChrome.floatingCardPath(
                    cardRect: CGRect(origin: .zero, size: cardFrame.size)
                ).cgPath
            }
            // 内容 mask 按同一卡框重申（见 contentMask 注释）：只在
            // 卡框变化或 mask 被系统换掉时写，displayLink 空转不重设。
            let cardInRoot = containerView.convert(cardFrame, to: sheetView)
            if sheetView.layer.mask !== contentMask || lastCardInRoot != cardInRoot {
                lastCardInRoot = cardInRoot
                contentMask.frame = sheetView.bounds
                contentMask.path = BearySheetChrome.floatingCardPath(
                    cardRect: cardInRoot
                ).cgPath
                if sheetView.layer.mask !== contentMask {
                    sheetView.layer.mask = contentMask
                }
            }
            clearHostCornerClipping(sheetView: sheetView, containerView: containerView)
            maskSystemBackground(sheetView: sheetView, cardFrame: cardFrame)
        }

        /// 清系统宿主的单值圆角裁剪：preferredCornerRadius 会落到
        /// sheet view 的祖先宿主层上全角裁剪，与内容 mask 取交集——
        /// 取下角 54 时上角被裁成 54（2026-12-14 Li 真机量测上下
        /// 轮廓一致约 54），取上角 28 时下角又被裁小。祖先层圆角
        /// 清零后，轮廓只由内容/底板同款 mask 定（上 28／下同心
        /// 54）；masksToBounds 不动，仍按宿主矩形裁溢出。系统在
        /// detent 动画／布局时可能重设圆角，displayLink 每帧重申。
        /// 底板自身的系统圆角不影响轮廓：底板在内容下层且已被
        /// 同款 mask 裁到卡框，露边处本就透明。
        private func clearHostCornerClipping(sheetView: UIView, containerView: UIView) {
            var node = sheetView.superview
            while let ancestor = node, ancestor !== containerView {
                if ancestor.layer.cornerRadius != 0 {
                    ancestor.layer.cornerRadius = 0
                }
                node = ancestor.superview
            }
        }

        /// 找 container 里系统 sheet 的背景底板并裁到悬浮轮廓。
        /// 识别：presented 宿主（sheet view 向上走到 container 直接
        /// 子层）之前的同级视图里，尺寸与宿主近似（容差 2pt）、
        /// 非自加 shadowView 的那个；类名含 Background 优先，类名
        /// 只作辅助防系统改名。全屏 dimming 尺寸对不上自然排除。
        /// 每次 update 重扫：detent 动画／系统重设圆角可能换底板
        /// 或清 mask，KVO 跟随 frame 变化时一并重设。
        private func maskSystemBackground(sheetView: UIView, cardFrame: CGRect) {
            guard let containerView = containerView else { return }
            var host = sheetView
            while let superview = host.superview, superview !== containerView {
                host = superview
            }
            guard host.superview === containerView,
                  let hostIndex = containerView.subviews.firstIndex(of: host) else { return }
            // 系统底板可能不止一层（material＋描边层），且框可能比宿主
            // 大一圈（贴到容器底、宿主悬浮内缩 8）：只裁认出的一层、
            // 或尺寸容差太严漏裁，漏掉的那层就以系统单值圆角 28 露在
            // 内容轮廓外成双层边（2026-12-16 Li 真机：弹窗底部一圈
            // 旧圆角 rim，里面颜色换了底还是原来那样）。宿主之前、
            // 与宿主框相交且尺寸相近的系统层一律同轮廓裁剪；自加的
            // scrim／pad／shadow 排除，全屏压暗层尺寸对不上自然排除。
            let candidates = containerView.subviews[..<hostIndex].filter { candidate in
                candidate !== shadowView
                    && candidate !== padView
                    && candidate !== scrimView
                    && candidate.frame.intersects(host.frame)
                    && abs(candidate.frame.width - host.frame.width) <= BearySheetChrome.floatingMargin * 2
                    && candidate.frame.height >= host.frame.height - 2 // beary-lint: allow（底板尺寸识别容差）
                    && candidate.frame.height <= host.frame.height + BearySheetChrome.floatingMargin * 2
            }
            // 已裁层里不在候选中的摘 mask（系统换底板时旧层不残留）。
            for (view, mask) in maskedBackgrounds where !candidates.contains(view) {
                if view.layer.mask === mask { view.layer.mask = nil }
                maskedBackgrounds.removeValue(forKey: view)
            }
            for background in candidates {
                let mask = maskedBackgrounds[background] ?? CAShapeLayer()
                maskedBackgrounds[background] = mask
                // 卡框已是 container 坐标，落到底板自身坐标系；只在
                // 卡框变化或 mask 被系统换掉时写，displayLink 空转不重设。
                let cardInBackground = cardFrame.offsetBy(
                    dx: background.bounds.minX - background.frame.minX,
                    dy: background.bounds.minY - background.frame.minY
                )
                if background.layer.mask !== mask || mask.path?.boundingBox != cardInBackground {
                    mask.frame = background.bounds
                    mask.path = BearySheetChrome.floatingCardPath(cardRect: cardInBackground).cgPath
                    if background.layer.mask !== mask {
                        background.layer.mask = mask
                    }
                }
            }
        }

        /// 捕获背景视图与原状态（见 backgroundView 注释）。presenting
        /// VC 沿 parent 爬到顶：页面子 VC 的 view 只含内容、顶底栏
        /// 在 chrome 层，缩它会栏不动页动；爬到顶整屏一起缩。
        /// 背景就是 sheet 本身／无 superview 时不缩（只压暗）。
        private func captureBackground(for sheet: UIViewController) {
            var background = sheet.presentingViewController
            while let parent = background?.parent {
                background = parent
            }
            guard let backgroundView = background?.view,
                  backgroundView !== sheet.view,
                  backgroundView.superview != nil else { return }
            hasPageBehind = background?.presentingViewController != nil
            self.backgroundView = backgroundView
            if let active = Self.activeBackgroundHandler,
               active !== self, active.backgroundView === backgroundView {
                baseTransform = active.baseTransform
                baseCornerRadius = active.baseCornerRadius
                baseClipsToBounds = active.baseClipsToBounds
                baseMasksToBounds = active.baseMasksToBounds
                currentBackgroundScale = active.currentBackgroundScale
            } else {
                baseTransform = backgroundView.transform
                baseCornerRadius = backgroundView.layer.cornerRadius
                baseClipsToBounds = backgroundView.clipsToBounds
                baseMasksToBounds = backgroundView.layer.masksToBounds
            }
            Self.activeBackgroundHandler = self
        }

        /// 逐帧驱动背景缩放：目标缩放由可见卡高占比定——呈现动画
        /// 中 presentation 偏移收敛、progress 0→1 背景同步缩；
        /// 下滑拖动偏移增大、progress 减小背景同步放大，取消回滚
        /// 跟回；点外／程序 dismiss 走退场动画同理。键盘顶升宿主
        /// 上移、可见卡高钳满，背景保持缩不回弹。当前缩放向目标
        /// 按帧间隔 lerp：呈现首帧 presentation 可能已是终值、
        /// detent 内容高跨过半屏阈值，目标会跳变，lerp 把跳变
        /// 抹成平滑过渡；拖动时只落后约两帧，手感仍跟手。
        private func updateBackgroundScale(cardFrame: CGRect, presentationOffsetY: CGFloat, containerView: UIView) {
            guard Self.activeBackgroundHandler === self,
                  let backgroundView = backgroundView,
                  let superview = backgroundView.superview else { return }
            let containerHeight = containerView.bounds.height
            // 半屏阈值带迟滞：内容高在半屏附近微调时不反复翻转。
            if cardFrame.height > containerHeight / 2 {
                wasTallSheet = true
            } else if cardFrame.height < containerHeight * 0.48 {
                wasTallSheet = false
            }
            let isTallSheet = wasTallSheet
            let targetScale: CGFloat
            if !isTallSheet
                || !hasPageBehind
                || backgroundView.traitCollection.userInterfaceIdiom == .pad
                || UIAccessibility.isReduceMotionEnabled {
                // 最底层页面不缩（2026-12-16 Li 定：时间线主页上弹
                // 弹窗背景保持原尺寸，只压暗）；矮弹窗只压暗
                // （2026-11-18 Li 定）；iPad sheet 本就
                // 是居中浮卡，背景不缩（按 idiom 判，不按宽度，
                // 分屏／横屏不误判）；减动效只压暗。
                targetScale = 1
            } else {
                let visibleHeight = min(
                    max(containerView.bounds.maxY - (cardFrame.minY + presentationOffsetY), 0),
                    cardFrame.height
                )
                let progress = cardFrame.height > 0 ? visibleHeight / cardFrame.height : 0
                targetScale = 1 - (1 - Self.backgroundMinScale) * progress
            }
            let now = CACurrentMediaTime()
            let delta = lastScaleTimestamp > 0 ? now - lastScaleTimestamp : 0
            lastScaleTimestamp = now
            // 首帧／长间隔也只走一步 lerp，不直达目标（呈现首帧
            // presentation 已是终值时背景先缩满再弹的跳变由此抹掉）。
            let factor = delta > 0 && delta < 0.1 ? min(1, CGFloat(delta) * 18) : 0.3
            currentBackgroundScale += (targetScale - currentBackgroundScale) * factor
            if abs(currentBackgroundScale - targetScale) < 0.001 {
                currentBackgroundScale = targetScale
            }
            applyBackgroundScale(currentBackgroundScale, backgroundView: backgroundView, superview: superview)
        }

        private func applyBackgroundScale(_ scale: CGFloat, backgroundView: UIView, superview: UIView) {
            if scale >= 0.999 {
                // 近 1 只还原外观、不注销 handler：矮弹窗首帧／下滑
                // 回滚触及 1 后弹窗还在，后续变高／回弹还要继续
                // 缩放，注销了 update 入口 active===self 过不了，
                // 背景就再也不缩（2026-12-14 Muse 补核）。注销只
                // 在 remove／自停的最终关闭时做。
                restoreBackgroundAppearance()
                return
            }
            if backdropView.superview !== superview {
                backdropView.frame = superview.bounds
                superview.insertSubview(backdropView, belowSubview: backgroundView)
            }
            let shrink = (1 - scale) / (1 - Self.backgroundMinScale)
            backdropView.alpha = shrink
            // 先缩放再叠原 transform（抽屉右移等原位移保留）。
            backgroundView.transform = CGAffineTransform(scaleX: scale, y: scale)
                .concatenating(baseTransform)
            // 圆角量化到 2pt 步进再写，免全屏视图逐帧改圆角
            // 反复离屏合成；transform 逐帧改只是合成层变换。
            let radius = baseCornerRadius
                + (Self.backgroundCornerRadius - baseCornerRadius) * shrink
            let quantizedRadius = (radius / 2).rounded() * 2
            if backgroundView.layer.cornerRadius != quantizedRadius {
                backgroundView.layer.cornerRadius = quantizedRadius
            }
            backgroundView.clipsToBounds = true
            backgroundView.layer.masksToBounds = true
        }

        /// 背景外观恢复原 transform／圆角／裁剪，摘 backdrop，
        /// 但不注销 handler（见 applyBackgroundScale 近 1 分支）。
        /// 已被新弹窗接管时不恢复，免把新弹窗的缩放打回原值；
        /// 重复调用无副作用。
        private func restoreBackgroundAppearance() {
            backdropView.removeFromSuperview()
            guard Self.activeBackgroundHandler === self
                    || Self.activeBackgroundHandler == nil else { return }
            guard let backgroundView = backgroundView else { return }
            backgroundView.transform = baseTransform
            backgroundView.layer.cornerRadius = baseCornerRadius
            backgroundView.clipsToBounds = baseClipsToBounds
            backgroundView.layer.masksToBounds = baseMasksToBounds
            currentBackgroundScale = 1
        }

        /// 最终关闭（remove／displayLink 自停）：还原外观并注销
        /// handler，后续弹窗重新捕获。已被接管时只摘自己的
        /// backdrop，不动新 handler 的登记与缩放。
        private func restoreBackground() {
            restoreBackgroundAppearance()
            if Self.activeBackgroundHandler === self {
                Self.activeBackgroundHandler = nil
            }
        }

        /// 带输入框弹窗键盘升档（2026-12-14 Li 定，统一呈现层）：
        /// 停靠键盘弹起升大档＋pad 垫色，收键盘回原档＋pad 隐藏。
        /// 输入框在键盘通知时现扫子树（晚建的输入框也覆盖）；
        /// 登录页自带 inset 处理不升（旧口径）；iPad 宽屏不升
        /// （居中卡形态不变）；浮动/分屏键盘不贴底不升。
        private func installKeyboardObserver() {
            let center = NotificationCenter.default
            keyboardTokens.append(center.addObserver(
                forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main
            ) { [weak self] note in self?.keyboardChanged(note) })
            keyboardTokens.append(center.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
            ) { [weak self] note in self?.keyboardChanged(note) })
            keyboardTokens.append(center.addObserver(
                forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main
            ) { [weak self] note in self?.setRaised(false, note: note) })
        }

        private func keyboardChanged(_ note: Notification) {
            guard let sheet = sheet, let containerView = containerView,
                  containerView.bounds.width < 821,
                  !Self.isLoginSheet(sheet),
                  let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue
            else { return }
            let frame = containerView.convert(value.cgRectValue, from: nil)
            let docked = frame.minY < containerView.bounds.maxY - 1
                && frame.maxY >= containerView.bounds.maxY - 1
                && frame.intersects(containerView.bounds)
            setRaised(docked && Self.hasFirstResponderTextInput(sheet.view), note: note)
        }

        /// 只认卡内正在编辑的输入框：子树里有隐藏字段、或键盘
        /// 来自背后页面时不误升（Muse 核对指摘）。
        private static func hasFirstResponderTextInput(_ view: UIView) -> Bool {
            if (view is UITextField || view is UITextView) && view.isFirstResponder { return true }
            return view.subviews.contains { hasFirstResponderTextInput($0) }
        }

        /// 登录页可能嵌在导航容器里，沿子 VC 递归判。
        private static func isLoginSheet(_ vc: UIViewController) -> Bool {
            if String(describing: type(of: vc)).contains("Login") { return true }
            return vc.children.contains { isLoginSheet($0) }
        }

        private func setRaised(_ raised: Bool, note: Notification) {
            guard raised != isKeyboardRaised, let sheet = sheet else { return }
            isKeyboardRaised = raised
            BearySystemSheet.setKeyboardRaised(raised, for: sheet)
            let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
            if UIAccessibility.isReduceMotionEnabled {
                padView.alpha = raised ? 1 : 0
            } else {
                UIView.animate(withDuration: duration, delay: 0, options: [.beginFromCurrentState]) { [weak self] in
                    self?.padView.alpha = raised ? 1 : 0
                }
            }
            update()
        }

        func remove() {
            keyboardTokens.forEach { NotificationCenter.default.removeObserver($0) }
            keyboardTokens = []
            displayLink?.invalidate()
            displayLink = nil
            restoreBackground()
            observations.forEach { $0.invalidate() }
            observations = []
            for (view, mask) in maskedBackgrounds where view.layer.mask === mask {
                view.layer.mask = nil
            }
            maskedBackgrounds.removeAll()
            // 内容 mask 是本 handler 按呈现期卡框装的，摘掉免同一 VC
            // 复用再呈现时残留旧框（configure 会重装悬浮裁剪）。
            if let sheetView = sheet?.view, sheetView.layer.mask === contentMask {
                sheetView.layer.mask = nil
            }
            shadowView.removeFromSuperview()
            padView.removeFromSuperview()
            scrimView.removeFromSuperview()
        }
    }
}

private var floatingShadowHandlerKey: UInt8 = 0
private var outsideTapHandlerKey: UInt8 = 0

/// 审查批2-41 的焦点移交子 VC（见 installAccessibilityFocusHandoff）。
private final class SheetAccessibilityFocusViewController: UIViewController {
    weak var presenter: UIViewController?
    private var didAppearOnce = false

    /// 被呈现的 sheet 本体：本子 VC 可能挂在导航容器的栈顶页下，
    /// 向上找到 presentingViewController 非空的那一层。
    private var sheetAncestor: UIViewController? {
        var current = parent
        while let vc = current, vc.presentingViewController == nil {
            current = vc.parent
        }
        return current ?? parent
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 悬浮阴影背板＋遮罩随出现装上，遮罩挂转场 alongside 淡入
        // （退场动画期间 KVO 跟随，消失后摘）。
        if let sheet = sheetAncestor {
            BearySystemSheet.installFloatingShadow(for: sheet, animated: animated)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // viewWillAppear 时 containerView 若还没就绪，这里补装一次
        // （幂等；已出现完，遮罩直设终值不重播淡入）。
        if let sheet = sheetAncestor {
            BearySystemSheet.installFloatingShadow(for: sheet, animated: false)
        }
        didAppearOnce = true
        if presenter == nil { presenter = parent?.presentingViewController }
        if let sheetView = parent?.view {
            UIAccessibility.post(notification: .screenChanged, argument: sheetView)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // 真退场才淡出遮罩（被上层页面盖住不淡，回来不重播）；
        // 交互下滑拖动同步变淡、取消回滚由 alongside 恢复。
        if let sheet = sheetAncestor, sheet.isBeingDismissed {
            BearySystemSheet.fadeFloatingScrim(for: sheet, animated: animated)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let sheet = sheetAncestor,
           sheet.isBeingDismissed || sheet.presentingViewController == nil {
            BearySystemSheet.removeFloatingShadow(for: sheet)
        }
        guard didAppearOnce, parent?.isBeingDismissed == true || parent?.presentingViewController == nil else { return }
        if let presenterView = (presenter ?? parent?.presentingViewController)?.view {
            UIAccessibility.post(notification: .screenChanged, argument: presenterView)
        }
    }
}

// MARK: - 停靠键盘顶升

/// 输入型 sheet 的停靠键盘顶升（只跟停靠键盘，浮动/分屏键盘不动；
/// 判定口径照抄旧键盘跟随 presentation 控制器：帧须与视图相交且触到视图底边）。
/// 拥有方在 viewDidLoad 建一个、强持有；随页释放时自动反注册。
/// 回调给停靠键盘顶边（视图坐标），无停靠键盘时为 nil；回调在键盘动画块内
/// 执行，调用方只改约束常量（按钮组底边／滚动区底边），布局由本类统一推。
final class BearySheetKeyboardAvoidance {

    private weak var view: UIView?
    private let onKeyboardTopChange: (CGFloat?) -> Void
    private var tokens: [NSObjectProtocol] = []

    init(view: UIView, onKeyboardTopChange: @escaping (CGFloat?) -> Void) {
        self.view = view
        self.onKeyboardTopChange = onKeyboardTopChange
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] note in
            self?.keyboardChanged(note)
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main) { [weak self] note in
            self?.keyboardChanged(note)
        })
        tokens.append(center.addObserver(forName: UIResponder.keyboardWillHideNotification, object: nil, queue: .main) { [weak self] note in
            self?.keyboardHidden(note)
        })
    }

    deinit {
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    private func keyboardChanged(_ note: Notification) {
        guard let view = view else { return }
        guard let value = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue else { return }
        let frameInView = view.convert(value.cgRectValue, from: nil)
        let bounds = view.bounds
        guard frameInView.minY < bounds.maxY - 1,
              frameInView.maxY >= bounds.maxY - 1,
              frameInView.intersects(bounds) else {
            // 键盘不再贴底（iPad 悬浮/分屏／已移出屏幕）：顶升清零。
            apply(keyboardTop: nil, note: note)
            return
        }
        apply(keyboardTop: frameInView.minY, note: note)
    }

    private func keyboardHidden(_ note: Notification) {
        apply(keyboardTop: nil, note: note)
    }

    private func apply(keyboardTop: CGFloat?, note: Notification) {
        guard let view = view else { return }
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
        if UIAccessibility.isReduceMotionEnabled {
            onKeyboardTopChange(keyboardTop)
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState]) { [weak self] in
            self?.onKeyboardTopChange(keyboardTop)
            self?.view?.layoutIfNeeded()
        }
    }
}

/// 底部弹窗里的分组卡片（Threads 式分组，2026-11-30 Li 定）：
/// 同类操作／选项合成一张圆角卡，行间细分隔线；卡底 sheetCard、圆角 single（12）。
/// 放本文件里：底部 sheet 的共用基础设施已在此，不另开文件（新文件须在工程里逐 target 注册）。
/// 卡片无描边（2026-12-06 Li 定：分层只用颜色微明度区分，不加描边框）：
/// 浅色卡白对弹窗底 surface3 #F5F5F5 约 1.09:1、深色 surface2 对 #18181C 约 1.13:1，
/// 边界靠这点底色差＋圆角剪影＋16pt 边距认出。
final class BearySheetCardView: UIView {

    private let stackView = UIStackView()
    private var rowCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.sheetCard
        layer.cornerRadius = BearyCorners.single
        clipsToBounds = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 0
        // 卡内各行等高（现行各卡的行本就等高：确认卡 44pt、强制更新卡 44pt、
        // 原图上传卡 64pt）：栈被外层拉高时多余高度由各行均分，不再全塞给
        // 末行（2026-12-06 138 截图实测：删除行被拉到约 74pt）。
        stackView.distribution = .fillEqually
        addSubview(stackView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// 往卡里加一行。首行不加分隔线，其后每行先在行顶挂一条 1px 分隔线
    ///（line 色、左缩 49、右缘贴卡边）；分隔线是行视图的子视图——直接
    /// 放进 stack 会与 stack 的 cross-axis 约束冲突。左缩 49 与新分组卡统一。
    /// height 传 nil 时行高走内容自高（如开关行靠上下内边距撑开）。
    func addRow(_ row: UIView, height: CGFloat? = nil) {
        row.translatesAutoresizingMaskIntoConstraints = false
        if rowCount > 0 {
            let separator = UIView()
            separator.translatesAutoresizingMaskIntoConstraints = false
            separator.backgroundColor = BearyColors.line
            row.addSubview(separator)
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: row.topAnchor),
                separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 49),
                separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
                separator.heightAnchor.constraint(equalToConstant: 0.5),
            ])
        }
        stackView.addArrangedSubview(row)
        if let height {
            // polish-p3-24：行高是最小高，长标题／大字号下行自适应长高
            // （卡内 fillEqually 使各行同步等分）；正常标题行高不变。
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        }
        rowCount += 1
    }

    /// 分组卡片里的单行操作行（44pt、标题 16 semibold）：确认弹窗的操作钮、
    /// 输入弹窗的清除行、软更新弹窗的两行共用。样式只分字色：default／取消
    /// 走 ink，destructive 走 destructiveText 红字；选中行右侧官方
    /// icon_check（15pt，现行选中口径，不用文字 ✓）＋ .selected trait；
    /// 标题一律 buttonFont（16 semibold，无 16 bold 语义入口，不另立）。
    /// iconName 有值时行首渲染该图标（21pt，字色 tint），label 左缘改
    /// 图标右缘＋12；与 isSelected 的行尾 icon_check 互斥。
    /// iconTintColor 有值时图标单独按此色 tint、标题仍走字色
    /// （收藏已收藏态传 bookmarkGold）；nil 时图标随字色。
    /// 不挂回调：调用方按原有方式 addTarget（确认弹窗用 sender.tag 索引
    /// actions，流程不动）。
    static func makeActionRow(title: String, subtitle: String? = nil, textColor: UIColor, isSelected: Bool, isEnabled: Bool, iconName: String? = nil, iconTintColor: UIColor? = nil) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = subtitle.map { title + "，" + $0 } ?? title
        button.isEnabled = isEnabled
        button.alpha = isEnabled ? 1.0 : BearyButton.disabledAlpha
        if isSelected { button.accessibilityTraits.insert(.selected) }
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = title
        label.font = BearyDynamicType.buttonFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = textColor
        // polish-p3-24：长标题多行换行不尾截，上下留白撑行高。
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        button.addSubview(label)
        var constraints: [NSLayoutConstraint] = [
            label.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor, constant: BearySpace.sm),
            label.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
        ]
        if let subtitle = subtitle, !subtitle.isEmpty {
            let subtitleLabel = UILabel()
            subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
            subtitleLabel.text = subtitle
            subtitleLabel.font = BearyDynamicType.secondaryFont()
            subtitleLabel.adjustsFontForContentSizeCategory = true
            subtitleLabel.textColor = BearyColors.gray
            subtitleLabel.numberOfLines = 0
            button.addSubview(subtitleLabel)
            constraints.append(contentsOf: [
                label.centerYAnchor.constraint(equalTo: button.centerYAnchor, constant: -BearySpace.sm),
                subtitleLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
                subtitleLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -16),
                subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
            ])
        } else {
            constraints.append(label.centerYAnchor.constraint(equalTo: button.centerYAnchor))
        }
        if let iconName = iconName, let iconImage = BearyIconImages.image(named: iconName, pointSize: 21) {
            let iconView = UIImageView(image: iconImage)
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.contentMode = .scaleAspectFit
            iconView.tintColor = iconTintColor ?? textColor
            iconView.isUserInteractionEnabled = false
            button.addSubview(iconView)
            constraints.append(contentsOf: [
                iconView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16),
                iconView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: 21),
                iconView.heightAnchor.constraint(equalToConstant: 21),
                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            ])
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: 16))
        }
        if isSelected, let checkImage = BearyIconImages.image(named: "icon_check", pointSize: 15) {
            let checkView = UIImageView(image: checkImage)
            checkView.translatesAutoresizingMaskIntoConstraints = false
            checkView.contentMode = .scaleAspectFit
            checkView.tintColor = textColor
            checkView.isUserInteractionEnabled = false
            button.addSubview(checkView)
            constraints.append(contentsOf: [
                checkView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -16),
                checkView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                checkView.widthAnchor.constraint(equalToConstant: 15),
                checkView.heightAnchor.constraint(equalToConstant: 15),
                label.trailingAnchor.constraint(lessThanOrEqualTo: checkView.leadingAnchor, constant: -8),
            ])
        } else {
            constraints.append(label.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: -16))
        }
        NSLayoutConstraint.activate(constraints)
        return button
    }
    /// 开关行构造器（审查批3-27）：分享成图开关行原手工拼法原样收口——
    /// 标题左、开关右、行身可点拨开关（点开关本身不重复触发）、标题不单独
    /// 读屏、开关带标题标签与禁用提示。标题/开关实例由调用方持有（状态
    /// 回调仍走调用方 target/action），本工厂只拼行。卡底色不在此列。
    static func makeSwitchRow(
        titleLabel: UILabel,
        toggle: UISwitch,
        title: String,
        isOn: Bool,
        isEnabled: Bool,
        disabledHint: String? = nil,
        minHeight: CGFloat,
        target: Any?,
        action: Selector
    ) -> UIView {
        let rowView = BearySheetSwitchRowView(toggle: toggle)
        titleLabel.text = title
        // 开关标题统一定版 secondaryFont 15（原 diaryBodyFont 17，与设置／确认弹窗不一致）。
        titleLabel.font = BearyDynamicType.secondaryFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        BearySwitchStyle.apply(to: toggle)
        toggle.isOn = isOn
        toggle.isEnabled = isEnabled
        titleLabel.isAccessibilityElement = false
        toggle.accessibilityLabel = titleLabel.text
        toggle.accessibilityHint = isEnabled ? nil : disabledHint
        if isEnabled {
            toggle.accessibilityTraits.remove(.notEnabled)
        } else {
            toggle.accessibilityTraits.insert(.notEnabled)
        }
        toggle.addTarget(target, action: action, for: .valueChanged)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        rowView.addSubview(titleLabel)
        rowView.addSubview(toggle)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            titleLabel.leadingAnchor.constraint(equalTo: rowView.leadingAnchor),
            titleLabel.topAnchor.constraint(equalTo: rowView.topAnchor),
            titleLabel.bottomAnchor.constraint(equalTo: rowView.bottomAnchor),
            toggle.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: BearySpace.md),
            toggle.trailingAnchor.constraint(equalTo: rowView.trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
            rowView.heightAnchor.constraint(greaterThanOrEqualToConstant: minHeight),
        ])
        return rowView
    }
}

/// 开关行行身（审查批3-27）：点行身即拨开关，点开关本身由开关自己处理、
/// 行手势不重复触发（分享成图原 switchRowTapped 逻辑原样搬入）。
private final class BearySheetSwitchRowView: UIView {
    private weak var toggle: UISwitch?

    init(toggle: UISwitch) {
        self.toggle = toggle
        super.init(frame: .zero)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:))))
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func rowTapped(_ gesture: UITapGestureRecognizer) {
        let location = gesture.location(in: self)
        guard let toggle = toggle, toggle.isEnabled, !toggle.frame.contains(location) else { return }
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
    }
}

