import UIKit

// O-2 拆分：编辑器底 sheet（自 SceneDelegate.swift 纯搬移，零行为变化）

// MARK: - iPhone 编辑器底 sheet（宽 ≤820，对应网页 #editorModal 手机端）
// 网页形态：上限 88vh（内容短时随内容收缩、超高封顶 88%）、底 sheet、顶部圆角 20、
// 抓手 40×4（margin 10 auto 0）、顶边框 1px line、阴影 0 -12 32 黑 22%、遮罩 0.45。
// 抓手与下滑关闭由本 presentation controller 提供，不改编辑器本体；遮罩点击不关闭，
// 取消仍走编辑器自身取消流程（含草稿保留/丢弃三选）。颜色只用 BearyColors：
// 遮罩为 scrim 降 alpha 至 0.45，抓手与顶边框为 line（网页 .sheet-handle 用 --line）。
// 阴影挂在容器里的独立阴影层上（presentedView 本身 clipsToBounds 会裁掉自身阴影；
// CALayer radius 取 CSS blur 一半即 16，与草稿箱 32→16 同口径）。
// 上限实现：取 preferredContentSize 高与 88% 容器高之小；编辑器本体目前不设
// preferredContentSize，届时仍按 88% 封顶呈现，内容收缩需编辑器一路设该值后才生效。
// reduced-motion：进出动画时长 0，见 BearyComposerSheetAnimator；下滑松手回弹亦直接复位。

final class BearyComposerSheetTransitioningDelegate: NSObject, UIViewControllerTransitioningDelegate {
    /// 审计 2026-11-02 弹窗组：邀请页窄屏底 sheet 与宽屏居中卡片统一为
    /// 点遮罩关闭。默认 false（编辑器底 sheet 不得点遮罩关闭，须走自身取消流程）；
    /// 仅邀请页置 true。dim 点击走 dimTapHandler（一般接被呈现页 onClose），
    /// 未置时回落直接 dismiss。
    var dimTapCloses = false
    var dimTapHandler: (() -> Void)?
    /// dismiss 完成回调（调用方做 dismiss 后清理，如 transitioningDelegate=nil）。
    var dismissalHandler: (() -> Void)?

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?, source: UIViewController) -> UIPresentationController? {
        let controller = BearyComposerSheetPresentationController(presentedViewController: presented, presenting: presenting)
        controller.dimTapCloses = dimTapCloses
        controller.dimTapHandler = dimTapHandler
        controller.dismissalHandler = dismissalHandler
        return controller
    }

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyComposerSheetAnimator(isPresenting: true)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        return BearyComposerSheetAnimator(isPresenting: false)
    }
}

/// P1-3：抓手条命中穿透——条带帧仍为全宽×44（布局/无障碍帧不动）。
/// 2026-10-30 抓手批：原先命中只认 40×4 的 pill 本体，手指稍偏就穿透、
/// 体感就是“抓手拖不动”。现扩为以 pill 为中心的 120×28 热区
/// （横向 pill 中心 ±60、纵向 y 0–28）：编辑器顶栏的取消钮在左边缘、
/// 草稿/发布钮在右边缘、邀请页关闭钮在左边缘，居中 120 区在 ≥375 宽
/// 的设备上都不与任何按钮重叠（中间只有不拦截触摸的标题文字）；
/// 热区外的触摸仍穿透到下方顶栏按钮，P1-3 的防误吞口径不变。
private final class BearyGrabberHitView: UIView {
    weak var pillView: UIView?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let pill = pillView else { return nil }
        let expanded = CGRect(x: pill.frame.midX - 60, y: 0, width: 120, height: 28)
        guard expanded.contains(point) else { return nil }
        return super.hitTest(point, with: event)
    }
}

private final class BearyComposerSheetPresentationController: UIPresentationController {
    private let dimmingView = UIView()
    var dimTapCloses = false

    @objc private func dimTapped() {
        presentedViewController.dismiss(animated: BearyMotion.animated(true))
    }
    private let grabberStrip = BearyGrabberHitView()
    private let grabberPill = UIView()
    private let sheetShadowView = UIView()
    private let sheetTopBorderView = UIView()
    private var grabberInstalled = false
    private var sheetHeight: CGFloat = 0
    /// 本次拖动起手时 presentedView 底安全区 inset（静止态）：
    /// 上拖时编辑器视图离开 Home Indicator，底安全区 inset 按上移量缩小，
    /// 底 pin 安全区的工具栏会被推回原位、与弹窗脱节；handleGrabberPan 用它
    /// 把缩掉的部分补回来（最多补到静止值，无 Home Indicator 的设备为 0、不补）。
    private var dragRestBottomInset: CGFloat = 0
    /// 审计 2026-11-02 弹窗组：见 BearyComposerSheetTransitioningDelegate。
    var dimTapHandler: (() -> Void)?
    var dismissalHandler: (() -> Void)?

    @objc private func sheetDimTapped() {
        if let handler = dimTapHandler {
            handler()
        } else {
            presentedViewController.dismiss(animated: BearyMotion.animated(true))
        }
    }
    // 90 包修法：转场进行中跳过 presentedView.frame 重写（transform 未归位时 frame 未定义，
    // 坏写会算坏 center、动画第一帧再也出不来）；转场结束后恢复正常写帧。
    private var isTransitioning = false

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let container = containerView else { return .zero }
        let bounds = container.bounds
        let capHeight = bounds.height * 0.88
        let preferredHeight = presentedViewController.preferredContentSize.height
        let height = preferredHeight > 0 ? min(capHeight, preferredHeight) : capHeight
        return CGRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    override func presentationTransitionWillBegin() {
        isTransitioning = true
        // 临时诊断（86 包，定根因后删除）。
        DiagFile.mark("sheet-willBegin")
        guard let container = containerView else { return }
        dimmingView.backgroundColor = BearySheetChrome.scrimColor
        dimmingView.alpha = 0
        dimmingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(dimmingView)
        NSLayoutConstraint.activate([
            dimmingView.topAnchor.constraint(equalTo: container.topAnchor),
            dimmingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            dimmingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            dimmingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        // 审计 2026-11-02 弹窗组：仅 dimTapCloses 时给 dim 加点击关闭
        // （邀请窄屏版；编辑器不动）。旧窄屏 sheet 根本无 dim 手势，
        // 与宽屏居中卡片“点遮罩关闭”分裂，本处补齐为统一口径。
        if dimTapCloses {
            dimmingView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sheetDimTapped)))
        }
        // 网页抓手无附加安全区：不再补 28pt 顶 inset；抓手直接落在 sheet 顶部（顶距 10）。
        // 阴影层挂在容器里、presentedView 下方（presentedView 自身裁剪，阴影不能挂它身上）。
        sheetShadowView.backgroundColor = .clear
        BearyShadow.applyRaised(to: sheetShadowView.layer)
        container.addSubview(sheetShadowView)
        if UIAccessibility.isReduceMotionEnabled {
            dimmingView.alpha = 1
        } else if let coordinator = presentedViewController.transitionCoordinator {
            // 跳动审计第三批第 11 项：阴影与 sheet 同步入场——动画器只动 sheet 的
            // transform（从下方滑入），阴影此前以完整形态先落在终位。阴影先置与
            // sheet 同款初态（下移一整个 sheet 高），再随转场协调器一起滑到终态。
            sheetShadowView.transform = CGAffineTransform(translationX: 0, y: frameOfPresentedViewInContainerView.height)
            coordinator.animate(alongsideTransition: { _ in
                self.dimmingView.alpha = 1
                self.sheetShadowView.transform = .identity
            }, completion: nil)
        } else {
            dimmingView.alpha = 1
        }
    }

    override func dismissalTransitionWillBegin() {
        // 退场守卫（弹窗退场守卫修复第 2 项）：退场动画器同样驱动 presentedView.transform
        // （下滑出屏），退场期间 containerViewWillLayoutSubviews 若写 frame 即写在
        // 非 identity transform 下、frame 未定义；此前 isTransitioning 只在入场置位，
        // 退场期间守卫放行。入场同款口径：退场起手置位、退场结束复位（取消退场也复位，
        // 恢复正常写帧）。
        isTransitioning = true
        if UIAccessibility.isReduceMotionEnabled {
            dimmingView.alpha = 0
        } else if let coordinator = presentedViewController.transitionCoordinator {
            // 跳动审计第三批第 11 项：阴影与 sheet 同步退场——退场动画器把 sheet
            // 下滑一整个容器高，阴影此前留在终位、待 sheet 走后再消失。
            let drop = containerView?.bounds.height ?? 0
            coordinator.animate(alongsideTransition: { _ in
                self.dimmingView.alpha = 0
                self.sheetShadowView.transform = CGAffineTransform(translationX: 0, y: drop)
            }, completion: nil)
        } else {
            dimmingView.alpha = 0
        }
    }

    override func presentationTransitionDidEnd(_ completed: Bool) {
        isTransitioning = false
        // 临时诊断（86 包，定根因后删除；UIKit 无 presentationTransitionDidComplete，此为最接近的结束点）。
        DiagFile.mark("sheet-didComplete")
        if completed {
            // 邀请弹窗根因修（2026-11-11）：转场进行中 /me 回来改了 preferredContentSize，
            // 高度更新被 isTransitioning 守卫丢掉；转场结束后再重布局一次，按最新高度重算帧，
            // 否则弹窗帧冻在初帧、绑定行被截。
            containerView?.setNeedsLayout()
        }
        if !completed {
            // 审计 2026-11-02 弹窗组：取消路径同时清遮罩与阴影（旧路径只清阴影）。
            dimmingView.removeFromSuperview()
            sheetShadowView.removeFromSuperview()
        }
    }

    override func dismissalTransitionDidEnd(_ completed: Bool) {
        isTransitioning = false
        if completed {
            // 审计 2026-11-02 弹窗组：取消路径同时清遮罩与阴影，再通知调用方清理。
            dimmingView.removeFromSuperview()
            sheetShadowView.removeFromSuperview()
            dismissalHandler?()
        } else {
            // 跳动审计第三批第 11 项：退场取消时把阴影复位到终态（退场起手时已把它
            // 播向下滑出屏，不复位会残留错位阴影）。
            sheetShadowView.transform = .identity
        }
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        // 临时诊断（82 包追加，定根因后删除）：每调一次记一次，不节流，循环时时间戳能证明转圈。
        DiagFile.mark("sheet-layout")
        guard let presentedView = presentedView else {
            // 临时诊断（86 包，定根因后删除）：布局方法出口（presentedView 为空的早退路径）。
            DiagFile.mark("sheet-layout-exit")
            return
        }
        let frame = frameOfPresentedViewInContainerView
        // 看门狗修法（2026-10-27，第二层）：等值帧不再重复赋值与带阴影层重算，
        // 防止等值帧设置本身反复脏化呈现子树；与 Composer 宽门互为备份。
        if presentedView.frame != frame {
            // 90 包修法：转场进行中 transform 未归位，frame 未定义，跳过这次写帧；
            // sheetHeight 与阴影层照常从局部变量 frame 更新，转场结束后恢复正常写帧。
            // 拖动同款口径（BearyBottomSheet containerViewWillLayoutSubviews）：
            // 抓手拖动中 transform 带位移，写 frame 会连 center 一起改掉；
            // 跳过本次写帧，等复位弹簧把 transform 播回单位阵后补布局。
            if !isTransitioning, presentedView.transform.isIdentity {
                presentedView.frame = frame
            }
            sheetHeight = frame.height
            // 阴影层与 sheet 同框、跟 sheet 帧走（跟手下滑时 transform 由 pan 回调同步）。
            // 跳动审计第三批第 11 项：阴影布局只写 bounds/center，不写 frame——
            // 阴影在转场期间带非 identity transform（与 sheet 同步滑入/滑出），
            // transform 下 frame 无定义（90 包修法同款口径，见 presentedView 的守卫）。
            sheetShadowView.bounds = CGRect(origin: .zero, size: frame.size)
            sheetShadowView.center = CGPoint(x: frame.midX, y: frame.midY)
            sheetShadowView.layer.shadowPath = UIBezierPath(
                roundedRect: sheetShadowView.bounds,
                byRoundingCorners: [.topLeft, .topRight],
                cornerRadii: CGSize(width: BearySheetChrome.topCornerRadius, height: BearySheetChrome.topCornerRadius)
            ).cgPath
        }
        presentedView.layer.cornerRadius = BearySheetChrome.topCornerRadius
        presentedView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        presentedView.clipsToBounds = true
        // 阴影层在 presentationTransitionWillBegin 里先于 presentedView 加进容器，故天然在其下方。
        // 抓手与顶边框挂在 sheet 自身 view 顶部，随 sheet 跟手下滑而动；只装一次，帧随布局重算。
        // 抓手条不再是 28pt：仅占抓手自身高度（顶距 10 + 高 4 = 14），无附加安全区。
        if grabberInstalled == false {
            grabberPill.backgroundColor = BearyColors.line
            grabberPill.layer.cornerRadius = BearySheetChrome.grabberCornerRadius
            grabberStrip.addSubview(grabberPill)
            grabberStrip.pillView = grabberPill
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handleGrabberPan(_:)))
            grabberStrip.addGestureRecognizer(pan)
            // U20：抓手热区无障碍标签（视觉 pill 位置不动，见下方帧）。
            grabberStrip.isAccessibilityElement = true
            grabberStrip.accessibilityLabel = "下滑关闭"
            presentedView.addSubview(grabberStrip)
            sheetTopBorderView.backgroundColor = BearyColors.line
            presentedView.addSubview(sheetTopBorderView)
            grabberInstalled = true
        }
        // P1-3（2026-10-30 抓手批扩热区后）：条带帧仍为全宽×44（视觉/布局不动），
        // BearyGrabberHitView 只在 pill 居中 120×28 热区内命中：热区外触摸
        // 穿透到编辑器顶栏（取消/发布钮），不再被条带空吞；pan 手势仍挂在
        // 条带上，滑动关闭从扩大的热区起手。
        grabberStrip.frame = CGRect(x: 0, y: 0, width: presentedView.bounds.width, height: 44)
        let pillWidth: CGFloat = BearySheetChrome.grabberWidth
        grabberPill.frame = CGRect(x: (presentedView.bounds.width - pillWidth) / 2, y: BearySheetChrome.grabberTop, width: pillWidth, height: BearySheetChrome.grabberHeight)
        sheetTopBorderView.frame = CGRect(x: 0, y: 0, width: presentedView.bounds.width, height: 1)
        presentedView.bringSubviewToFront(grabberStrip)
        presentedView.bringSubviewToFront(sheetTopBorderView)
        // 临时诊断（86 包，定根因后删除）：布局方法出口。
        DiagFile.mark("sheet-layout-exit")
    }

    @objc private func handleGrabberPan(_ pan: UIPanGestureRecognizer) {
        guard let presentedView = presentedView, let container = containerView else { return }
        let translation = pan.translation(in: container).y
        switch pan.state {
        case .began:
            // 记下静止态底安全区 inset，供上拖安全区补偿封顶用。
            dragRestBottomInset = presentedView.safeAreaInsets.bottom
        case .changed:
            // 抓手批统一口径：下滑跟手，上滑不动（弹窗贴底，底部不空）。
            let drag = BearySheetDrag.offset(for: translation)
            presentedView.transform = CGAffineTransform(translationX: 0, y: drag)
            sheetShadowView.transform = presentedView.transform
            // 上拖安全区补偿：presentedView 上移时底安全区 inset 按上移量
            // 缩小，底 pin 安全区的工具栏会被推回原位、与弹窗脱节；用
            // additionalSafeAreaInsets 把缩掉的部分补回来，工具栏跟弹窗
            // 1:1 一起动。下拖时底安全区不缩小，无需补偿；复位时补 0。
            // 注意：键盘抬起时工具栏改锚到键盘顶（编辑器内切换），不走安全
            // 区，补偿此时对工具栏无影响、无害；键盘收起时工具栏回安全区锚，
            // 补偿生效。
            presentedViewController.additionalSafeAreaInsets.bottom = drag < 0 ? min(-drag, dragRestBottomInset) : 0
            // 审计第 14 项：原口径不动，改走共用映射（其余面板与此同口径）。
            dimmingView.alpha = BearySheetDrag.scrimAlpha(forDragOffset: drag, sheetHeight: sheetHeight)
        case .ended:
            // 审计 B 组 8：只在正常松手时执行关闭判断，条件走多数派口径
            // （位移 > 80pt 或速度 > 600pt/s 即关闭，否则弹回原位）。
            let velocity = pan.velocity(in: container).y
            if translation > 80 || velocity > 600 {
                presentedViewController.dismiss(animated: BearyMotion.animated(true))
            } else {
                let restore = {
                    presentedView.transform = .identity
                    self.sheetShadowView.transform = .identity
                    self.presentedViewController.additionalSafeAreaInsets.bottom = 0
                    self.dimmingView.alpha = 1
                }
                // 拖动结束复位时补布局（BearyBottomSheet restoreDrag 同款）：
                // 拖动中 containerViewWillLayoutSubviews 为保跟手跳过写帧，
                // 期间旋转/键盘/内容高变化只记了值、未落帧；复位完成后再跑
                // 一次布局，按最新容器尺寸把帧落到正确位置。
                let relayout = { [weak self] in
                    self?.containerView?.setNeedsLayout()
                    self?.containerView?.layoutIfNeeded()
                }
                if UIAccessibility.isReduceMotionEnabled {
                    restore()
                    relayout()
                } else {
                    let drag = BearySheetDrag.offset(for: translation)
                    UIView.animate(withDuration: BearyMotion.normal, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: drag), options: [], animations: restore, completion: { _ in relayout() })
                }
            }
        case .cancelled, .failed:
            // 审计 B 组 8：系统取消与手势失败时跟手位移可能已产生，
            // 统一弹簧（0.26s／damping 0.7）弹回原位，不触发关闭（此前 .cancelled 与 .ended 共用
            // 关闭分支，系统取消也可能关掉编辑器/邀请弹层）。
            let restore = {
                presentedView.transform = .identity
                self.sheetShadowView.transform = .identity
                self.presentedViewController.additionalSafeAreaInsets.bottom = 0
                self.dimmingView.alpha = 1
            }
            // 与 .ended 复位同款：复位完成时补布局（BearyBottomSheet restoreDrag 同款），
            // 把拖动中跳过的写帧按最新容器尺寸落到正确位置。
            let relayout = { [weak self] in
                self?.containerView?.setNeedsLayout()
                self?.containerView?.layoutIfNeeded()
            }
            if UIAccessibility.isReduceMotionEnabled {
                restore()
                relayout()
            } else {
                BearyMotion.springAnimate(animations: restore) { _ in relayout() }
            }
        default:
            break
        }
    }
}

private final class BearyComposerSheetAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let isPresenting: Bool
    // 临时诊断（85 包，定根因后删除）：completion 是否跑过；用于 1 秒探针防误报。
    private var completionEntered = false

    init(isPresenting: Bool) {
        self.isPresenting = isPresenting
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        // 入场／退场均走 motion.normal 0.26s（第十轮三档收敛，原入场 0.25s／退场 0.30s）。
        return UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        BearyLog.debug(tag: "Diag", message: "sheetAnimator-enter")
        // 临时诊断（81 包，定根因后删除）。
        DiagFile.mark("sheetAnimator-enter")
        let container = transitionContext.containerView
        let duration = transitionDuration(using: transitionContext)
        if isPresenting {
            guard let toView = transitionContext.view(forKey: .to), let toVC = transitionContext.viewController(forKey: .to) else {
                transitionContext.completeTransition(false)
                return
            }
            container.addSubview(toView)
            // 临时诊断（82 包追加，定根因后删除）。
            DiagFile.mark("animator-added")
            toView.frame = transitionContext.finalFrame(for: toVC)
            // 临时诊断（82 包追加，定根因后删除）。
            DiagFile.mark("animator-framed")
            let height = toView.bounds.height
            toView.transform = CGAffineTransform(translationX: 0, y: height)
            // 临时诊断（83 包，定根因后删除）。
            DiagFile.mark("animator-animate-call")
            // 临时诊断（84 包，定根因后删除）：动画系统参数快照。
            DiagFile.mark("animator-anim-params speed=\(toView.layer.speed) containerSpeed=\(container.layer.speed) duration=\(duration) reduce=\(UIAccessibility.isReduceMotionEnabled)")
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut, animations: {
                // 临时诊断（86 包，定根因后删除）。
                DiagFile.mark("animator-closure-enter")
                toView.transform = .identity
                // 临时诊断（86 包，定根因后删除）。
                DiagFile.mark("animator-closure-exit")
            }, completion: { _ in
                // 临时诊断（83 包，定根因后删除）。
                DiagFile.mark("animator-completion-enter")
                // 临时诊断（85 包，定根因后删除）：completion 已跑过，1 秒探针不再误报。
                self.completionEntered = true
                transitionContext.completeTransition(transitionContext.transitionWasCancelled == false)
                // 临时诊断（82 包追加，定根因后删除）：转场终态，不进非终态集合。
                DiagFile.mark("animator-completed")
            })
            // 临时诊断（86 包，定根因后删除）：animate 调用已返回，与 animate-call 配对。
            DiagFile.mark("animator-animate-returned")
            // 临时诊断（84 包，定根因后删除）：1 秒后主线程 runloop 还在转即记一行。
            // 临时诊断（85 包，定根因后删除）：completion 已跑过则不记，避免正常打开后误报。
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                if !self.completionEntered {
                    DiagFile.mark("animator-1s-later")
                }
            }
        } else {
            guard let fromView = transitionContext.view(forKey: .from) else {
                transitionContext.completeTransition(false)
                return
            }
            let height = container.bounds.height
            // duration 在减动效时为 0（本 animator 无单独早退分支，靠时长 0 瞬时完成），故仍用 duration 变量。
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [], animations: {
                // 临时诊断（86 包，定根因后删除）：关闭闭包入口。
                DiagFile.mark("animator-dismiss-closure-enter")
                fromView.transform = CGAffineTransform(translationX: 0, y: height)
                // 临时诊断（86 包，定根因后删除）：关闭闭包出口。
                DiagFile.mark("animator-dismiss-closure-exit")
            }, completion: { _ in
                transitionContext.completeTransition(transitionContext.transitionWasCancelled == false)
            })
        }
    }
}
