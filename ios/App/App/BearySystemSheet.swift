import UIKit

// ===== 底部 sheet：系统 UISheetPresentationController（自研容器退役）=====
// 全 App 底部 sheet 的唯一呈现入口（2026-11-20 移植支）：自研容器
// 整类删除，各 sheet 只留内容 VC＋show()，呈现一律走本文件。
// 保留的行为：下滑关闭、点外面收起、关闭有退场动画（系统默认）；抓手统一隐藏。
// 一律不要 ×（各 sheet 自带 closeButton 已删，登录页自身的关闭行除外）；
// 上滑不动（单 detent，无可扩档）；高度自动适配内容；列表 sheet 间隙仍按
// BearySheetChrome 的 8/6/10/8（各页内容不动）。
// 高度：custom detent（读 preferredContentSize，封顶 88% 容器高），
// 自动贴合内容（登录等高内容 sheet 也按内容高，不留空）。
// 键盘：输入型 sheet（输入框／标签／地点）的停靠键盘顶升由各页内
// BearySheetKeyboardAvoidance 做（只跟停靠键盘，浮动/分屏不动，旧口径）；
// 登录页自带 inset 处理，不动。
// 背景不缩小（2026-12-16 Li 定，作废此前叠页面才缩的口径）：
// 保留背景尺寸意图；背景模态隔离及压暗交给 UIKit，具体呈现由系统决定。
// 面板底色实色 sheetBackground 统一底、不透底（2026-12-16 Li 定统一弹窗底，
// 作废 2026-11-25 无色液态玻璃口径——玻璃本身半透、透出背后内容；无色
// 超薄材质背板已删。顶栏／底栏／登录弹窗的玻璃不动，只改底部弹窗）；
// 外壳由 UISheetPresentationController 统一决定（2027-01-02 Li 定系统圆角）：
// 不再按设备计算圆角、对内容叠一层圆角，或用阴影/垫色另画外壳。
// 视图框以系统实际呈现为准；点外关闭不猜系统的圆角路径。
// 不包容器 VC，内容约束／
// 量高／点外／下滑／键盘／iPad 居中／不可关闭路径一律原样；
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
    /// 底 sheet 内容的有效安全区底（保留既有 16pt 内容间距）。
    /// 系统决定外壳和实际留边；量高公式只使用这里的内容安全区。
    /// 进场前 extraBottomInset 传本值，与进窗口后量高口径一致。
    static let floatingBottomSafeArea: CGFloat = BearySheetSizing.floatingBottomSafeArea

    /// 标准弹出：按 window 宽算 sheet 宽并预排一次内容高，再配系统 sheet 并 present。
    /// 调用方 show() 原有的 loadViewIfNeeded／frame／layout／updatePreferredContentSize
    /// 由本方法统一做，不再各写一套。completion 在 present 完成回调里调
    /// （草稿箱编辑器侧的 isDraftBoxPresenting 防重入旗靠它复位，见调用点）。
    /// dismissable=false 时：isModalInPresentation=true（禁下滑关闭）、不挂点外关闭手势；
    /// 抓手无论能否下滑关闭都隐藏。禁关仅供确需禁关的 sheet 用（强更已可关闭、不走此路）；
    /// 其余 sheet 一律默认 true。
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
        // 玻璃半透、透出背后内容；改走实色 sheetBackground（浅纯白／深 surface1，2026-12-16 统一弹窗底）。
        sheet.view.backgroundColor = BearyColors.sheetBackground
        sheet.loadViewIfNeeded()
        // sheet 贴 window 呈现、宽按 window 算：两栏时 presenter 可能
        // 只是左栏（320），按栏宽算会把宽屏 sheet 误判成手机宽全宽铺；
        // 未挂窗时回退 presenter 宽（原口径）。
        let windowWidth = presenter.view.window?.bounds.width ?? 0
        let sheetBaseWidth = windowWidth > 0 ? windowWidth : presenter.view.bounds.width
        let sheetWidth: CGFloat = sheetBaseWidth >= 821 ? min(BearyDesktop.columnWidth, sheetBaseWidth - 32) : sheetBaseWidth
        sheet.view.frame = CGRect(x: 0, y: 0, width: max(sheetWidth, 1), height: 800)
        sheet.view.setNeedsLayout()
        sheet.view.layoutIfNeeded()
        // 悬浮底空隙（见 floatingBottomSafeArea）：基准取 window 安全区，
        // 不取 presenter 的——嵌套弹窗时 presenter 已被压到 16、带
        // tab bar 时 presenter 安全区也含栏高，都会算错。iPad 宽屏
        // sheet 不贴屏幕底，不压。量高 extra 传有效值，进场前后一致。
        let windowSafeBottom = presenter.view.window?.safeAreaInsets.bottom
            ?? presenter.view.safeAreaInsets.bottom
        let isPhoneWidth = sheetBaseWidth < 821
        if let sizing = sheet as? BearySystemSheetSizing {
            sizing.updatePreferredContentSize(
                extraBottomInset: isPhoneWidth ? floatingBottomSafeArea : windowSafeBottom
            )
        }
        if sheet.preferredContentSize.width <= 0 {
            sheet.preferredContentSize.width = sheetWidth
        }
        configure(sheet, dismissable: dismissable, windowSafeBottom: isPhoneWidth ? windowSafeBottom : nil)
        // 打开 sheet 先收呈现页键盘（2026-12-21 Li 反馈：编辑器点地点/
        // 标签等入口键盘不自动收）；sheet 内自带输入框的页会在出现时
        // 自己聚焦，不受影响。卡内点空白收键盘一并挂上。
        presenter.view.endEditing(true)
        sheet.view.bearyInstallTapToDismissKeyboard()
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
    /// 底色，页面自带底色与关闭钮；抓手统一隐藏，呈现动画与原写法一致
    /// （BearyMotion.animated(true)）。presented 守卫仍归调用方。
    /// 整页不做悬浮留边（2026-12-13 悬浮圆角只管底部弹窗），保持原样。
    static func presentPageSheet(_ sheet: UIViewController, from presenter: UIViewController) {
        sheet.loadViewIfNeeded()
        sheet.view.accessibilityViewIsModal = true
        sheet.modalPresentationStyle = .pageSheet
        sheet.sheetPresentationController?.prefersGrabberVisible = false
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
        // 玻璃半透、透出背后内容；改走实色 sheetBackground（浅纯白／深 surface1，2026-12-16 统一弹窗底）。
        // 无色超薄材质背板已删（installGlassBackdrop 随之删除）；各 sheet VC
        // 自己的 view.backgroundColor = .clear 先跑、本方法后跑，以这里为准。
        sheet.loadViewIfNeeded()
        sheet.view.backgroundColor = BearyColors.sheetBackground
        // 读屏模态捕获在中央呈现口统一声明（R2-C P1-04）：各底 sheet
        // 经 present/configure 到这里，不逐文件重复；悬浮背板安装时
        // 亦会再声明一次，背板未装上（container 为空）时本处兜底。
        sheet.view.accessibilityViewIsModal = true
        installAccessibilityFocusHandoff(for: sheet, presenter: sheet.presentingViewController)
        sheet.modalPresentationStyle = .pageSheet
        guard let spc = sheet.sheetPresentationController else { return }
        spc.prefersGrabberVisible = false
        // 和 Plus / 编辑器一样，系统自己决定各形态的外壳。
        spc.preferredCornerRadius = nil
        if #available(iOS 26.0, *) {
            // 保留已有矩形内容裁剪，不再覆盖 UIKit 宿主的圆角。
            sheet.view.clipsToBounds = true
        }
        spc.prefersScrollingExpandsWhenScrolledToEdge = false
        spc.detents = detents(for: sheet)
        spc.selectedDetentIdentifier = spc.detents.first?.identifier
        // Keep every detent modal. An undimmed detent explicitly lets
        // the presenting content receive touches; an animated scrim is
        // not a reliable interaction boundary (including cancelled drags).
        // UIKit owns the whole shell, including modality and dimming.
        spc.largestUndimmedDetentIdentifier = nil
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

    /// 量高底安全区只计一次（2026-12-20 Li 定全 App 修：弹窗量高把
    /// 安全区重复计约 32pt，余高堆进分组卡底部 spacer，末行下大片
    /// 空白）。进场前 view 未进窗口、安全区为 0，present 传
    /// extraBottomInset（手机 floatingBottomSafeArea／iPad 窗口安全区）
    /// 补齐；进窗口后 viewDidLayoutSubviews 以 extra=0 重算、读真实
    /// 安全区并刷新 detent。两份是同一份的进场前／后写法，取大不
    /// 相加（草稿箱 spacer 取大不相加同口径）；真实安全区先封顶
    /// floatingBottomSafeArea，additionalSafeAreaInsets 压区未生效
    /// （仍为窗口 34）时也不多算。手写量高公式一律走本函数，
    /// 不再各写 +safeAreaInsets.bottom+extraBottomInset。
    static func bottomSafeAreaInset(safeBottom: CGFloat, extraBottomInset: CGFloat = 0) -> CGFloat {
        BearySheetSizing.bottomSafeAreaInset(safeBottom: safeBottom, extraBottomInset: extraBottomInset)
    }

    /// 量高宽唯一口径（收口第 2 项，2026-12-20）：已布局取 view 宽，
    /// 未布局一律 bearyFallbackWidth（窗口宽／iPad 列宽 600／手机
    /// 375）。此前各页手写 375／390／默认参 375 三种回落，统一到
    /// 此处；present() 量高前已设 frame 宽，回落只影响直调路径的
    /// 首帧估算，布局落定后 viewDidLayoutSubviews 重算纠正。
    static func sheetWidth(for vc: UIViewController) -> CGFloat {
        vc.view.bounds.width > 0 ? vc.view.bounds.width : bearyFallbackWidth(for: vc.view)
    }

    /// 带缓存量高三键（收口第 2 项）：宽／内容高键／底安全区任一
    /// 变了才重跑 fitting，其余布局轮次复用上次量到的高——快照
    /// 列表／对比、暗格、分享图四处原各写一份 lastMeasured 字段
    /// 与比对，收成一处。内容高键由各页传决定内容高的那个量
    /// （表高／正文高／显隐旗编码），内容真变但键不变的页在变化
    /// 点调 invalidate()（原 lastMeasuredWidth = -1 同义）。
    /// 引用类型而非值类型＋inout（2026-12-21 分享图闪退实证）：
    /// apply 刷 detent 的 animateChanges 会同步触发布局、重入
    /// viewDidLayoutSubviews 再调量高，inout 独占访问跨重入即
    /// exclusivity 崩；传引用则重入读到已落键的缓存、尺寸不变
    /// 被 applyPreferredContentSize 守卫挡回。
    final class HeightCache {
        private var width: CGFloat = -1
        private var contentKey: CGFloat = -1
        private var safeBottom: CGFloat = -1
        private var cachedHeight: CGFloat = 0

        func invalidate() {
            width = -1
        }

        func fittingHeight(
            width: CGFloat,
            contentKey: CGFloat,
            safeBottom: CGFloat,
            measure: () -> CGFloat
        ) -> CGFloat {
            if width == self.width, contentKey == self.contentKey, safeBottom == self.safeBottom {
                return cachedHeight
            }
            cachedHeight = measure()
            self.width = width
            self.contentKey = contentKey
            self.safeBottom = safeBottom
            return cachedHeight
        }
    }

    /// 量高内容段：view＋该段量高宽相对 sheet 宽的扣减／上限。
    /// 多数段与 sheet 同宽（扣减 0）；标签段左右各留边传扣减
    /// （日记本编辑扣 32、上限 432），不再各页手算
    /// labelTarget／width 后逐段 fitting。
    struct FittingSegment {
        let view: UIView
        let widthInset: CGFloat
        let maxWidth: CGFloat

        init(_ view: UIView, widthInset: CGFloat = 0, maxWidth: CGFloat = .infinity) {
            self.view = view
            self.widthInset = widthInset
            self.maxWidth = maxWidth
        }
    }

    /// 逐段 fitting 原始高（不 ceil）：合成口径的 ceil 在
    /// BearySheetSizing.composedHeight 一处。须先量后判的页
    /// （草稿箱量不到保持原高）拿原始高做守卫再走合成。
    static func fittingHeights(for segments: [FittingSegment], sheetWidth: CGFloat) -> [CGFloat] {
        segments.map { segment in
            let width = min(max(sheetWidth - segment.widthInset, 0), segment.maxWidth)
            return segment.view.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
    }

    /// 分段量高合成尺寸：逐段 ceil 相加＋底边距＋底安全区（只计
    /// 一次，见 bottomSafeAreaInset），下限／上限封顶后回
    /// CGSize（宽走 sheetWidth）。写回时机各异的页（日记本编辑
    /// 转场期暂存、地图列表 0.5 容差守卫）拿尺寸自理写回，
    /// 公式不再各写一份。
    static func composedContentSize(
        for vc: UIViewController,
        fittingHeights: [CGFloat],
        bottomPadding: CGFloat = 0,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0,
        maximumHeight: CGFloat = .infinity
    ) -> CGSize {
        let height = BearySheetSizing.composedHeight(
            fittingHeights: fittingHeights,
            bottomPadding: bottomPadding,
            safeBottom: vc.view.safeAreaInsets.bottom,
            extraBottomInset: extraBottomInset,
            includesBottomSafeArea: includesBottomSafeArea,
            minimumHeight: minimumHeight
        )
        return CGSize(width: sheetWidth(for: vc), height: min(height, maximumHeight))
    }

    /// 手工段量高落位：内容高已由各页算好（固有高／集合内容高／
    /// 公式段）的 sheet 只传段高＋边距，合成与写回走一处。
    static func applyComposedContentSize(
        for vc: UIViewController,
        fittingHeights: [CGFloat],
        bottomPadding: CGFloat = 0,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0,
        maximumHeight: CGFloat = .infinity
    ) {
        applyPreferredContentSize(
            composedContentSize(
                for: vc,
                fittingHeights: fittingHeights,
                bottomPadding: bottomPadding,
                extraBottomInset: extraBottomInset,
                includesBottomSafeArea: includesBottomSafeArea,
                minimumHeight: minimumHeight,
                maximumHeight: maximumHeight
            ),
            for: vc
        )
    }

    /// 内容段量高落位（审查批3 G组 93 起，收口第 2 项扩段宽）：
    /// 按 sheetWidth fitting 各内容段、逐段 ceil 相加＋底边距＋
    /// 底安全区（只计一次）、变了才写 preferredContentSize 并
    /// 刷新 detent。普通滚动 sheet 传 [scrollContentView]、底边
    /// 距 0；滚动＋底部按钮组传两段、底边距 contentBottomPadding。
    /// includesBottomSafeArea=false 只给滚动区底钉 view.bottom、
    /// 内容底距已含在 fitting 里的 sheet（地点选择器）：再加
    /// 安全区即内容下恒定多一份空白，extra 亦不叠加。
    static func applyFittingContentSize(
        for vc: UIViewController,
        segments: [FittingSegment],
        bottomPadding: CGFloat = 0,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0,
        maximumHeight: CGFloat = .infinity
    ) {
        applyComposedContentSize(
            for: vc,
            fittingHeights: fittingHeights(for: segments, sheetWidth: sheetWidth(for: vc)),
            bottomPadding: bottomPadding,
            extraBottomInset: extraBottomInset,
            includesBottomSafeArea: includesBottomSafeArea,
            minimumHeight: minimumHeight,
            maximumHeight: maximumHeight
        )
    }

    /// 同宽内容段简写：各段与 sheet 同宽的 sheet 传 view 数组。
    static func applyFittingContentSize(
        for vc: UIViewController,
        contentViews: [UIView],
        bottomPadding: CGFloat = 0,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0,
        maximumHeight: CGFloat = .infinity
    ) {
        applyFittingContentSize(
            for: vc,
            segments: contentViews.map { FittingSegment($0) },
            bottomPadding: bottomPadding,
            extraBottomInset: extraBottomInset,
            includesBottomSafeArea: includesBottomSafeArea,
            minimumHeight: minimumHeight,
            maximumHeight: maximumHeight
        )
    }

    /// 带缓存内容段量高落位：三键不变不重跑 fitting（暗格／
    /// 分享图原 lastMeasured 守卫同义；原守卫是整函数早退，
    /// 此处三键不变时合成尺寸与现值相同、applyPreferredContentSize
    /// 不写不刷，结果一致）。
    static func applyCachedFittingContentSize(
        for vc: UIViewController,
        cache: HeightCache,
        contentKey: CGFloat,
        segments: [FittingSegment],
        bottomPadding: CGFloat = 0,
        extraBottomInset: CGFloat = 0,
        includesBottomSafeArea: Bool = true,
        minimumHeight: CGFloat = 0
    ) {
        let width = sheetWidth(for: vc)
        let fittingSum = cache.fittingHeight(
            width: width,
            contentKey: contentKey,
            safeBottom: vc.view.safeAreaInsets.bottom
        ) {
            fittingHeights(for: segments, sheetWidth: width).reduce(0) { $0 + ceil($1) }
        }
        // 缓存存的是逐段 ceil 后总和，合成时整段传入不再二次 ceil
        // （ceil(整数和)＝整数和），与 applyFittingContentSize 同值。
        applyComposedContentSize(
            for: vc,
            fittingHeights: [fittingSum],
            bottomPadding: bottomPadding,
            extraBottomInset: extraBottomInset,
            includesBottomSafeArea: includesBottomSafeArea,
            minimumHeight: minimumHeight
        )
    }

    /// 整 view 带缓存量高落位（快照列表／对比双胞胎收一处）：
    /// 整 view fitting 已含底边距＋当前安全区，只补差额去双计
    /// （BearySheetSizing.wholeViewHeight）；三键不变复用上次
    /// fitting 高，动画帧不整树量一遍。
    static func applyWholeViewContentSize(
        for vc: UIViewController,
        cache: HeightCache,
        contentKey: CGFloat,
        extraBottomInset: CGFloat = 0
    ) {
        let width = sheetWidth(for: vc)
        let safeBottom = vc.view.safeAreaInsets.bottom
        let fittingHeight = cache.fittingHeight(
            width: width,
            contentKey: contentKey,
            safeBottom: safeBottom
        ) {
            vc.view.systemLayoutSizeFitting(
                CGSize(width: width, height: UIView.layoutFittingCompressedSize.height),
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height
        }
        let height = BearySheetSizing.wholeViewHeight(
            fittingHeight: fittingHeight,
            safeBottom: safeBottom,
            extraBottomInset: extraBottomInset
        )
        applyPreferredContentSize(CGSize(width: width, height: height), for: vc)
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

    /// 键盘大档：仍占满键盘上方可用高（不封顶 88%）。
    /// 贴边放大的外壳由 UIKit 绘制。
    private static func keyboardDetent() -> UISheetPresentationController.Detent {
        UISheetPresentationController.Detent.custom(identifier: keyboardDetentIdentifier) { context in
            context.maximumDetentValue
        }
    }

    /// 键盘升／降档（KeyboardDetentHandler 监听）：升档挂
    /// 大档并选中，降档先选回内容档再摘大档，同 animateChanges
    /// 一次完成，收键盘动画与 detent 回落同帧。
    fileprivate static func setKeyboardRaised(_ raised: Bool, for sheet: UIViewController, animated: Bool = true) {
        guard let spc = sheet.sheetPresentationController else { return }
        let isRaised = spc.selectedDetentIdentifier == keyboardDetentIdentifier
        guard raised != isRaised else { return }
        // 动效叠加修复（2026-12-21）：进场转场中升档直接落终值、
        // 不走 animateChanges——sheet 上滑本身就是入场，再叠一层
        // detent 升档动画等于四股向上；静态时键盘开关联动照常动画。
        let apply = {
            if raised {
                spc.detents = detents(for: sheet, keyboardRaised: true)
                spc.selectedDetentIdentifier = keyboardDetentIdentifier
            } else {
                spc.selectedDetentIdentifier = customDetentIdentifier
                spc.detents = detents(for: sheet)
            }
        }
        if animated {
            spc.animateChanges(apply)
        } else {
            apply()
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
        if let previous = objc_getAssociatedObject(sheet, &outsideTapHandlerKey) as? OutsideTapDismissHandler {
            previous.remove()
        }
        objc_setAssociatedObject(sheet, &outsideTapHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        let tap = UITapGestureRecognizer(target: handler, action: #selector(OutsideTapDismissHandler.handleTap(_:)))
        // We admit only outside taps. Do not let a second recognizer
        // recognize the same dismissal simultaneously with this one.
        tap.cancelsTouchesInView = true
        tap.delegate = handler
        handler.gesture = tap
        containerView.addGestureRecognizer(tap)
    }

    /// 点外手势的 target／delegate：由 sheet 的 associated object
    /// 强持有（见 installOutsideTapDismiss）；sheet 只弱引用。
    private final class OutsideTapDismissHandler: NSObject, UIGestureRecognizerDelegate {
        private weak var sheet: UIViewController?
        weak var gesture: UITapGestureRecognizer?

        init(sheet: UIViewController) {
            self.sheet = sheet
        }

        func remove() {
            if let gesture { gesture.view?.removeGestureRecognizer(gesture) }
        }

        private func dismissableSheet() -> UIViewController? {
            guard let sheet, sheet.presentingViewController != nil,
                  sheet.presentedViewController == nil, !sheet.isBeingDismissed,
                  !sheet.isModalInPresentation else { return nil }
            return sheet
        }

        private func isOutside(_ point: CGPoint, in containerView: UIView, sheet: UIViewController) -> Bool {
            guard let pc = sheet.presentationController, pc.containerView === containerView,
                  let content = sheet.viewIfLoaded,
                  let window = containerView.window, content.window === window,
                  content.isDescendant(of: containerView),
                  point.x.isFinite, point.y.isFinite else { return false }
            // UIKit 不承诺公开精确圆角路径。用真实内容框作为保守边界：
            // 不按屏幕猜半径/留边，也不把可能满容器的呈现 wrapper
            // 当作卡片（否则点外取消会失效）。
            let contentFrame = content.convert(content.bounds, to: containerView)
            guard contentFrame.minX.isFinite, contentFrame.minY.isFinite,
                  contentFrame.maxX.isFinite, contentFrame.maxY.isFinite,
                  !contentFrame.isEmpty else { return false }
            return !contentFrame.contains(point)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let sheet = dismissableSheet(), let container = gestureRecognizer.view,
                  let content = sheet.viewIfLoaded else { return false }
            if let hit = touch.view, hit === content || hit.isDescendant(of: content) { return false }
            return isOutside(touch.location(in: container), in: container, sheet: sheet)
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let sheet = dismissableSheet(), let containerView = gesture.view,
                  isOutside(gesture.location(in: containerView), in: containerView, sheet: sheet) else { return }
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

    }

    /// 键盘升降档属于交互，不属于外壳。保留原有 appearance 安装点，
    /// 但不再向 UIKit 的 presentation container 塞阴影或垫色视图。
    fileprivate static func installKeyboardDetentObserver(for sheet: UIViewController) {
        guard let containerView = sheet.sheetPresentationController?.containerView else { return }
        if let previous = objc_getAssociatedObject(sheet, &keyboardDetentHandlerKey) as? KeyboardDetentHandler {
            if previous.isInstalled(in: containerView) { return }
            previous.remove()
        }
        let handler = KeyboardDetentHandler(sheet: sheet, containerView: containerView)
        objc_setAssociatedObject(sheet, &keyboardDetentHandlerKey, handler, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    fileprivate static func removeKeyboardDetentObserver(for sheet: UIViewController) {
        guard let handler = objc_getAssociatedObject(sheet, &keyboardDetentHandlerKey) as? KeyboardDetentHandler else { return }
        handler.remove()
        objc_setAssociatedObject(sheet, &keyboardDetentHandlerKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    private final class KeyboardDetentHandler: NSObject {
        private weak var sheet: UIViewController?
        private weak var containerView: UIView?
        private var isKeyboardRaised = false
        private var keyboardTokens: [NSObjectProtocol] = []

        init(sheet: UIViewController, containerView: UIView) {
            self.sheet = sheet
            self.containerView = containerView
            super.init()
            installKeyboardObserver()
        }

        deinit { remove() }

        func isInstalled(in containerView: UIView) -> Bool {
            self.containerView === containerView
        }

        /// 带输入框弹窗的停靠键盘升档行为不变。
        /// 登录页自带 inset 处理不升；iPad 宽屏不升；浮动/分屏键盘不贴底不升。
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
            ) { [weak self] _ in self?.setRaised(false) })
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
            setRaised(docked && Self.hasFirstResponderTextInput(sheet.view))
        }

        /// 只认卡内正在编辑的输入框：子树里有隐藏字段、或键盘
        /// 来自背后页面时不误升。
        private static func hasFirstResponderTextInput(_ view: UIView) -> Bool {
            if (view is UITextField || view is UITextView) && view.isFirstResponder { return true }
            return view.subviews.contains { hasFirstResponderTextInput($0) }
        }

        /// 登录页可能嵌在导航容器里，沿子 VC 递归判。
        private static func isLoginSheet(_ vc: UIViewController) -> Bool {
            if String(describing: type(of: vc)).contains("Login") { return true }
            return vc.children.contains { isLoginSheet($0) }
        }

        private func setRaised(_ raised: Bool) {
            guard raised != isKeyboardRaised, let sheet = sheet else { return }
            // 退场中冻结 detent；只更新状态机，避免交互取消后
            // 下一次键盘升起被 raised == isKeyboardRaised 吞掉。
            if sheet.isBeingDismissed {
                isKeyboardRaised = raised
                return
            }
            isKeyboardRaised = raised
            BearySystemSheet.setKeyboardRaised(raised, for: sheet, animated: !sheet.isBeingPresented)
        }

        func remove() {
            keyboardTokens.forEach { NotificationCenter.default.removeObserver($0) }
            keyboardTokens = []
        }
    }
}

private var keyboardDetentHandlerKey: UInt8 = 0
private var outsideTapHandlerKey: UInt8 = 0

/// 审查批2-41 的焦点移交子 VC（见 installAccessibilityFocusHandoff）。
private final class SheetAccessibilityFocusViewController: UIViewController {
    weak var presenter: UIViewController?
    private var didAppearOnce = false
    /// 打开 sheet 前读屏停靠的元素（触发控件）：关闭后焦点回它，
    /// 不回整页让用户重新滑找位置。
    private weak var triggerElement: UIView?
    private weak var observedSheet: UIViewController?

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
        if !didAppearOnce, triggerElement == nil {
            triggerElement = UIAccessibility.focusedElement(using: nil) as? UIView
        }
        if let sheet = sheetAncestor {
            observedSheet = sheet
            BearySystemSheet.installKeyboardDetentObserver(for: sheet)
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // viewWillAppear 时 containerView 若还没就绪，这里幂等补装一次。
        if let sheet = sheetAncestor {
            observedSheet = sheet
            BearySystemSheet.installKeyboardDetentObserver(for: sheet)
        }
        didAppearOnce = true
        if presenter == nil { presenter = parent?.presentingViewController }
        if let sheetView = parent?.view {
            UIAccessibility.post(notification: .screenChanged, argument: sheetView)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if let sheet = observedSheet ?? sheetAncestor,
           sheet.isBeingDismissed || sheet.presentingViewController == nil {
            BearySystemSheet.removeKeyboardDetentObserver(for: sheet)
            observedSheet = nil
        }
        guard didAppearOnce, parent?.isBeingDismissed == true || parent?.presentingViewController == nil else { return }
        if let triggerElement = triggerElement, triggerElement.window != nil,
           !triggerElement.isHidden, !triggerElement.accessibilityElementsHidden {
            UIAccessibility.post(notification: .layoutChanged, argument: triggerElement)
        } else if let presenterView = (presenter ?? parent?.presentingViewController)?.view {
            UIAccessibility.post(notification: .screenChanged, argument: presenterView)
        }
    }
}

// MARK: - 停靠键盘顶升

/// 输入型 sheet 的停靠键盘顶升（只跟停靠键盘，浮动/分屏键盘不动；
/// 判定口径照抄旧键盘跟随 presentation 控制器：帧须与视图相交且触到视图底边）。
/// 拥有方在 viewDidLoad 建一个、强持有；随页释放时自动反注册。
/// 回调给停靠键盘顶边（视图坐标，无停靠键盘时为 nil）与贴底钮抬升量 lift
///（键盘盖住安全区底边的部分，转调 KeyboardInset.occlusionAboveSafeArea，
/// 公式只一份，收口第 7 项；无停靠键盘时为 0）。贴安全区底的按钮组直接用
/// lift；滚动区底钉 view 底、inset 须含安全区那截的页（地点选择／许愿墙）
/// 用键盘顶边自算，不用 lift。回调在键盘动画块内执行，调用方只改约束
/// 常量（按钮组底边／滚动区底边），布局由本类统一推。
final class BearySheetKeyboardAvoidance {

    private weak var view: UIView?
    private let onKeyboardTopChange: (CGFloat?, CGFloat) -> Void
    private var tokens: [NSObjectProtocol] = []

    init(view: UIView, onKeyboardTopChange: @escaping (CGFloat?, CGFloat) -> Void) {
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
            apply(keyboardTop: nil, lift: 0, note: note)
            return
        }
        apply(keyboardTop: frameInView.minY,
              lift: KeyboardInset.occlusionAboveSafeArea(forKeyboardFrame: frameInView, in: view),
              note: note)
    }

    private func keyboardHidden(_ note: Notification) {
        apply(keyboardTop: nil, lift: 0, note: note)
    }

    private func apply(keyboardTop: CGFloat?, lift: CGFloat, note: Notification) {
        guard let view = view else { return }
        // 动效叠加修复（2026-12-21）：按钮组不自加顶升动画层——
        // 进场转场中顶升量直接落终值随卡/键盘系统联动升入，
        // 退场中冻结跟随（键盘 hide 不再把按钮组往下拽一截），
        // 只留整卡一层；静态时键盘开关联动照常同曲线动画。
        var owner: UIViewController?
        var responder: UIResponder? = view
        while let current = responder {
            if let vc = current as? UIViewController { owner = vc; break }
            responder = current.next
        }
        if owner?.isBeingDismissed == true { return }
        let duration = (note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double) ?? 0.25
        let curveRaw = (note.userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
        if UIAccessibility.isReduceMotionEnabled || owner?.isBeingPresented == true {
            onKeyboardTopChange(keyboardTop, lift)
            view.layoutIfNeeded()
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [options, .beginFromCurrentState]) { [weak self] in
            self?.onKeyboardTopChange(keyboardTop, lift)
            self?.view?.layoutIfNeeded()
        }
    }
}

/// 底部弹窗里的分组卡片（Threads 式分组，2026-11-30 Li 定）：
/// 同类操作／选项合成一张圆角卡，行间细分隔线；卡底 sheetCard、圆角 groupedCard（16，弹窗分组卡档）。
/// 放本文件里：底部 sheet 的共用基础设施已在此，不另开文件（新文件须在工程里逐 target 注册）。
/// 卡片无描边（2026-12-06 Li 定：分层只用颜色微明度区分，不加描边框）：
/// 浅色卡 surface1 #F2F2F7 对弹窗底纯白、深色卡 surface2 #1F1F24 对弹窗底 surface1 #17171B，
/// 边界靠这点底色差＋圆角剪影＋16pt 边距认出。
final class BearySheetCardView: UIView {

    private let stackView = UIStackView()
    private let spacerView = UIView()
    private var rowCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.sheetCard
        layer.cornerRadius = BearyCorners.groupedCard
        clipsToBounds = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 0
        // 行高各自钉常态：余高由底部弹性 spacer 吃掉，不均分拉高各行，
        // 一行长高（副标题／大字号）也不拖高同组行。
        stackView.distribution = .fill
        setContentHuggingPriority(.required, for: .vertical)
        addSubview(stackView)
        spacerView.translatesAutoresizingMaskIntoConstraints = false
        spacerView.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacerView.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        BearySheetSizing.pinSpacerHeightToZeroForFitting(spacerView)
        stackView.addArrangedSubview(spacerView)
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

    /// 往卡里加一行。首行不加分隔线，其后每行先在行顶挂一条分隔线
    ///（divider 色、左缩 49、右缘贴卡边）；分隔线是行视图的子视图——直接
    /// 放进 stack 会与 stack 的 cross-axis 约束冲突。左缩 49 与新分组卡统一。
    /// height 传 nil 时行高走内容自高（如开关行靠上下内边距撑开）。
    func addRow(_ row: UIView, height: CGFloat? = nil) {
        row.translatesAutoresizingMaskIntoConstraints = false
        if rowCount > 0 {
            let separator = BearyDividerView.make()
            row.addSubview(separator)
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: row.topAnchor),
                separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 49),
                separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            ])
        }
        row.setContentHuggingPriority(.required, for: .vertical)
        row.setContentCompressionResistancePriority(.required, for: .vertical)
        stackView.insertArrangedSubview(row, at: rowCount)
        if let height {
            // 行高是最小高，长标题／大字号下行自适应长高；正常标题行高不变。
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        }
        rowCount += 1
    }

    /// 分组卡片里的操作/选择行（最小 48/60pt，操作 16 semibold、选择 15 medium）：确认弹窗的操作钮、
    /// 输入弹窗的清除行、软更新弹窗的两行共用。样式只分字色：default／取消
    /// 走 ink，destructive 走 destructiveText 红字；选中行右侧官方
    /// icon_check（15pt，现行选中口径，不用文字 ✓）＋ .selected trait；
    /// 选择副标题 13 regular；危险后果文字保留原 15 regular。
    /// iconName 有值时行首渲染该图标（21pt，字色 tint），label 左缘改
    /// 图标右缘＋12；与 isSelected 的行尾 icon_check 互斥。
    /// iconTintColor 有值时图标单独按此色 tint、标题仍走字色
    /// （收藏已收藏态传 bookmarkGold）；nil 时图标随字色。
    /// 不挂回调：调用方按原有方式 addTarget（确认弹窗用 sender.tag 索引
    /// actions，流程不动）。
    static func makeActionRow(title: String, subtitle: String? = nil, textColor: UIColor, isSelected: Bool, isEnabled: Bool, iconName: String? = nil, iconTintColor: UIColor? = nil, selectionMark: ((UIImageView) -> Void)? = nil, isChoice: Bool = false, preservesConsequenceSubtitle: Bool = false) -> BearyHit44Button {
        let button = BearyHit44Button(type: .custom)
        // Shared action rows use the same floors without changing content lists.
        let rowFloor = BearySettingsActionSizing.minimumHeight(for: subtitle)
        button.bearyApplyUnifiedButtonRules(minimumHeight: rowFloor)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = subtitle.map { title + "，" + $0 } ?? title
        button.isEnabled = isEnabled
        button.alpha = isEnabled ? 1.0 : BearyButton.disabledAlpha
        if isSelected { button.accessibilityTraits.insert(.selected) }
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.text = title
        label.font = (isChoice || isSelected || selectionMark != nil)
            ? BearySettingsActionSizing.selectionTitleFont() : BearyDynamicType.buttonFont()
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
            subtitleLabel.font = preservesConsequenceSubtitle
                ? BearyDynamicType.secondaryFont() : BearySettingsActionSizing.selectionSubtitleFont()
            subtitleLabel.adjustsFontForContentSizeCategory = true
            subtitleLabel.textColor = BearyColors.gray
            subtitleLabel.numberOfLines = 0
            button.addSubview(subtitleLabel)
            // Center both lines as a unit. A wrapped subtitle must not create
            // a matching empty area above the title.
            let block = UILayoutGuide()
            button.addLayoutGuide(block)
            constraints.append(contentsOf: [
                block.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                block.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                block.topAnchor.constraint(equalTo: label.topAnchor),
                block.bottomAnchor.constraint(equalTo: subtitleLabel.bottomAnchor),
                block.centerYAnchor.constraint(equalTo: button.centerYAnchor),
                subtitleLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 2),
                subtitleLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: isSelected || selectionMark != nil ? -39 : -16),
                subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: button.bottomAnchor, constant: -BearySpace.sm),
            ])
        } else {
            constraints.append(label.centerYAnchor.constraint(equalTo: button.centerYAnchor))
        }
        if let iconName = iconName, let iconImage = BearyIconImages.image(named: iconName, pointSize: 24) {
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
        if isSelected || selectionMark != nil,
           let checkImage = BearyIconImages.image(named: "icon_check", pointSize: 15) {
            let checkView = UIImageView(image: checkImage)
            checkView.isHidden = !isSelected
            selectionMark?(checkView)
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

