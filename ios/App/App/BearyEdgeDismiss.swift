import UIKit

// ===== 全屏 modal 的左边缘右滑返回（第三项：原生返回）=====
// 全屏 modal、只能点按钮关闭的页，在这里加上 iOS 原生导航同款手势：
// 从屏幕左边缘右滑 → 视图跟手右移；慢拖滑过约三成宽度、或轻甩（速度够快
// 且已拖出一小段）→ 松手完成关闭；向左甩回则取消，没滑够回弹。关闭按钮保留。
// 实现：自定义 transitioningDelegate + 视差进出动画（进从右滑入、后页左移
// 约 11% 屏宽并暗约 4.5%，出向右滑出、后页按同一进度归位；Threads 同款）。
// 手势 1:1 直驱：.changed 直接按手指位移改视图 transform，不再走
// UIPercentDrivenInteractiveTransition（弹簧曲线前快后慢，手指 20% 时页面
// 已跑 35%，比手快）；松手滑过阈值再走正常 dismiss，退场弹簧动画接管。
// transitioningDelegate 是弱引用，调用方（SceneDelegate）必须强持有本对象
// 直到 dismiss 完成，否则手势中途失效。
// 注意：只接全屏 modal。
// 完成模式（onEdgeSwipeCompleted）：编辑器取消要先存草稿/清临时文件、不能由手势
// 直接 dismiss，故本页不走交互式过渡。审计 M2（用户亲定改成 1:1 跟手）：
// 开拖先过 shouldAllowCompletionSwipe 预检（发布在途／引用面板开着／已有弹层
// 均不启动跟手）；允许时 .changed 按手指位移 1:1 更新视图 transform；松手滑过
// 阈值后走 onEdgeSwipeCompleted 原取消流程（存草稿后关页）。取舍：草稿保存失败
// 只能在松手走流程时才知道，预检拦不住——松手时取消被拒（拖动中途状态变了，
// 或保存失败），视图滑回原位，不假装已离开。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 日记本封面共享转场载荷（原型，2026-12-13 Li 定全做）：抽屉点本时
/// 冻结横排/纵滚后截下的封面快照＋源帧（window 坐标），进场动画器在
/// 同一 animate 块里把它飞到本内页封面位，与视差同 duration 同曲线
/// 即同进度。一次性消费：edgeDismiss 交给动画器后立即清空，防复用误飞。
struct BearyBookCoverFlight {
    let snapshot: UIView
    let sourceFrameInWindow: CGRect
    /// 源封面（动画期间藏起防重影，完成由 onFinished 恢复）。
    weak var sourceView: UIView?
    /// 本内页封面位（动画期间藏起，落地恢复）。
    weak var targetView: UIView?
    /// 转场完成/降级时回调（抽屉解冻滚动与交互）；必须幂等。
    var onFinished: (() -> Void)?
}

final class BearyEdgeDismissController: NSObject, UIViewControllerTransitioningDelegate {

    /// 待消费的封面飞入载荷（present 前由 presentFullscreenNav 注入；
    /// 无封面/全部格/减动效时为 nil，走纯视差）。
    var pendingCoverFlight: BearyBookCoverFlight?

    private weak var presentedVC: UIViewController?
    private var interaction: UIPercentDrivenInteractiveTransition?
    private var completionMode = false

    /// 本次手势是否在 .began 被拒（shouldAllowInteractiveDismiss 或完成模式
    /// 预检）。被拒的手势在 .ended 时直接清理，不触发完成震动、不调完成回调、
    /// 不 finish 交互式过渡（页面实际并未关闭）。
    private var dismissRejected = false

    /// R14 P2-13：提前准备好的返回目标底层画面。全屏 modal 下 presenting
    /// 方的 view 在呈现完成后已不在窗口层级里，旧代码要等正式退场
    /// （animator dismiss 分支）才 insertSubview(toView)，故拖动全程滑开
    /// 的区域背后是空窗口底；拖动开始时即把它插到 presented view 下方，
    /// 目标页全程可见。取消／被拒时在复位动画后撤掉；正式退场时转场容器
    /// 接管它（见 animationController(forDismissed:)），不再碰。
    private var underlyingViewPrepared = false
    private weak var preparedUnderlyingView: UIView?

    /// 底层画面准备的代次：每次 prepareUnderlyingView 认领／插入时 +1。
    /// removePreparedUnderlyingViewAfterReset 的延迟清理只认领它调度时
    /// 那一代；新一拖已认领底层画面时，旧清理不再碰它。
    private var underlyingGeneration = 0

    /// 视差过渡（2026-11-30 Li 定，Threads 同款；2026-11-30 22:27 再定
    /// 所有页都这样改）：全部全屏 modal 进场／退场都走 BearyParallaxAnimator
    /// （后页左移约 11% 屏宽＋暗约 4.5%），右滑返回不再按页区分（原先只开
    /// 详情的开关已删）。2026-12-07 Li 再定：慢拖阈值 0.5→0.3，进／退场
    /// 动画加快约三分之一（进页 0.35s→0.23s、退场 0.26s→0.17s、弹簧阻尼
    /// 0.7→0.8）。2026-12-13 Li 再定：根据甩的速度判断返回——轻甩可返回、
    /// 向左甩回取消，慢拖仍过约三成返回（覆盖此前不看甩速口径）。

    /// 完成模式回调：设置后本控制器不再驱动交互式过渡，只在边缘滑过阈值
    /// （慢拖约三成宽度，或轻甩速度够快）时调一次回调，关闭由回调方自己的流程完成。
    /// 返回值：true 表示退出已在进行（即将关页，或草稿保存已提交、关页随后发生）；
    /// false 表示本次取消被拒（拖动中途状态变了），本控制器把跟手滑走的视图滑回原位。
    var onEdgeSwipeCompleted: (() -> Bool)?

    /// 详情只读返回：来源列表第一次被露出前预恢复锚点（不消费上下文）——
    /// 边缘拖动 .began 插底层画面时、正式退场动画起播前各调一次；只把来源
    /// 列表放回打开时的视口位置，正式的消费型恢复仍由 viewDidDisappear 的
    /// onDismissed 走（已在原位时 ±1pt 守卫直接不动，不产生二次跳变）。
    /// 未设置时（编辑器／私信等其他页）什么都不做。
    var onSourceViewWillReveal: (() -> Void)?

    /// 完成模式开拖前的预检：返回 false 时不启动 1:1 跟手、不 dismiss，
    /// 调用方自行处理（例如发布在途只 toast）。未设置时沿旧口径直接允许。
    /// 判断发生在手势 .began，而不是滑完 .ended 后补确认——先拦截，视图才不会
    /// 在拒绝时已滑走。注意：草稿保存失败只能在松手走原流程时才知道，预检拦不住，
    /// 那条由 onEdgeSwipeCompleted 返回 false 后滑回兜底。
    var shouldAllowCompletionSwipe: (() -> Bool)?

    /// 交互式退出开始前的统一判断：返回 false 时不启动交互式过渡、不 dismiss，
    /// 调用方自行处理（例如未保存时弹确认，确认后走正常 dismiss 路径）。
    /// 未设置时沿旧口径直接允许；只接需要拦截的页（编辑资料），其余页不设、
    /// 行为不变。关键：判断发生在手势 .began，而不是滑完 .ended 后补确认——
    /// 先拦截，视图才不会在确认前就滑走。
    var shouldAllowInteractiveDismiss: (() -> Bool)?

    /// 把边缘手势挂到已呈现容器的 view 上（详情是 nav 容器的 view，编辑器是自身 view）。
    /// 必须在 present 之前调用，且调用方要一直强持有本对象。
    func attach(to presented: UIViewController) {
        presentedVC = presented
        let pan = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgePan(_:)))
        pan.edges = .left
        presented.view.addGestureRecognizer(pan)
    }

    // MARK: - UIViewControllerTransitioningDelegate

    func animationController(forPresented presented: UIViewController, presenting: UIViewController, source: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        let flight = pendingCoverFlight
        pendingCoverFlight = nil
        return BearyParallaxAnimator(isPresenting: true, coverFlight: flight)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        // R14 P2-13：正式退场开始，转场容器接管提前插入的底层画面——
        // animator 的 dismiss 分支会把它 insertSubview 进容器；此处只把
        // 所有权交出去（清旗标），让待撤的延迟清理不再碰它。
        if underlyingViewPrepared {
            underlyingViewPrepared = false
            preparedUnderlyingView = nil
        }
        return BearyParallaxAnimator(isPresenting: false, onDismissWillStart: onSourceViewWillReveal)
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        return interaction
    }

    // MARK: - R14 P2-13：返回目标底层画面

    /// 拖动开始即把返回目标页提前放进底层：presenting 方的 view 插到
    /// presented view 下方。上一轮复位弹簧未跑完就又开拖时（0.17s 窗口内）：
    /// 底层画面若还在（延迟清理未到），直接认领、不重复插，代次往前推，
    /// 让旧的延迟清理失效——否则旧清理会在新拖进行中把底层画面撤掉，
    /// 拖动露窗口底；若已撤掉，先把视图归位再插（新一拖取代未跑完的
    /// 复位弹簧），不再按旧口径跳过。
    /// 提前插入会触发 presenting 方的 appearance 回调，与正式退场时同一
    /// 套回调（feed 只做本地复位、chrome 的启动 veil 与引导均有已播／已见
    /// 守卫），只是时机从退场提前到开拖，不引入新副作用。
    private func prepareUnderlyingView(for presented: UIViewController) {
        guard let underlying = presented.presentingViewController?.view else { return }
        guard let superview = presented.view.superview else { return }
        // 上一轮的底层画面还在：直接认领，不重复插。
        if underlying.window != nil, underlying.superview == superview {
            preparedUnderlyingView = underlying
            underlyingViewPrepared = true
            underlyingGeneration += 1
            // 已在上一拖露出过、预恢复已做过；再调一次无害（不消费上下文，
            // 已在原位时 ±1pt 守卫直接不动）。
            onSourceViewWillReveal?()
            return
        }
        // 底层画面已在别处（正走退场转场、已被容器接管）时不动它。
        guard underlying.window == nil else { return }
        // 新一拖取代未跑完的复位弹簧：先把视图归位再插。
        if presented.view.transform != .identity {
            presented.view.transform = .identity
        }
        if !UIAccessibility.isReduceMotionEnabled {
            // 视差：后页带着 present 残留的 -shift；先归位再定帧，否则
            // frame 会把 -shift 吃掉（中心被顶出去，视觉上回到 0）。
            underlying.transform = .identity
        }
        underlying.frame = presented.view.frame
        superview.insertSubview(underlying, belowSubview: presented.view)
        if !UIAccessibility.isReduceMotionEnabled {
            // 后页静止态即 -shift（进页结束时的位置），遮罩 0.045 待命；
            // .changed 再按手指进度现算归位。
            underlying.transform = CGAffineTransform(translationX: -parallaxShift(for: superview.bounds.width), y: 0)
            parallaxDimView(in: underlying).view.alpha = BearyParallax.dimAlpha
        }
        preparedUnderlyingView = underlying
        underlyingViewPrepared = true
        underlyingGeneration += 1
        // 来源页刚被插进层级、手指尚未拖出第一帧：先把来源列表放回打开时
        // 的视口位置，再让用户看到它（同步在 .began 主线程内做完，下一帧
        // 渲染时位置已是对的；不消费上下文，正式恢复仍走 viewDidDisappear）。
        onSourceViewWillReveal?()
    }

    /// 取消／被拒／未过阈值：复位动画跑完后再撤提前插入的底层画面——
    /// 动画期间仍露着它，撤早了复位过程露出的条带会变黑底。
    /// 正式退场已把它接进转场容器时不再碰（见 animationController(forDismissed:)
    /// 的交接；superview 已变的也一律不动，等转场自己收尾）。
    private func removePreparedUnderlyingViewAfterReset() {
        guard underlyingViewPrepared, let underlying = preparedUnderlyingView, let presented = presentedVC else { return }
        // 延迟与复位动画同长（视差退场 0.17s 弹簧复位）；减动效时复位是瞬时的，延迟取 0。
        let delay = UIAccessibility.isReduceMotionEnabled ? 0 : BearyParallax.dismissDuration
        // 只认领调度时那一代：新一拖已认领底层画面时，旧清理不再碰它。
        let generation = underlyingGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak underlying, weak presented] in
            guard let self = self, self.underlyingViewPrepared, self.underlyingGeneration == generation, let underlying = underlying, let presented = presented else { return }
            guard underlying.superview == presented.view.superview, presented.view.window != nil else { return }
            underlying.removeFromSuperview()
            self.underlyingViewPrepared = false
            self.preparedUnderlyingView = nil
        }
    }

    // MARK: - 手势

    @objc private func handleEdgePan(_ pan: UIScreenEdgePanGestureRecognizer) {
        guard let presented = presentedVC, let view = pan.view else { return }
        let width = view.bounds.width
        guard width > 0 else { return }
        // 130 扫 bug：translation/velocity 必须在不动的坐标系里量。
        // 之前取在被拖动的 view 自身坐标系里：view 一右移，它的坐标系跟着走，
        // 量到的位移只有手指位移的一半（页面比手慢一半、35% 阈值实际要拖 70% 宽、
        // 800pt/s 甩速实际要 1600pt/s）。底 sheet 同款量在 container 里。
        // 呈现容器的 superview 是不动的，取它；取不到时退回 view（旧口径）。
        let referenceView = view.superview ?? view
        let progress = min(max(pan.translation(in: referenceView).x / width, 0), 1)
        switch pan.state {
        case .began:
            if let shouldAllow = shouldAllowInteractiveDismiss, !shouldAllow() {
                interaction = nil
                completionMode = false
                dismissRejected = true
                return
            }
            dismissRejected = false
            if onEdgeSwipeCompleted != nil {
                // 完成模式：先过预检门控（发布在途／面板开着／已有弹层），被拒不启动
                // 跟手；允许时只记下本次手势，.changed 按手指 1:1 更新 transform，
                // 阈值在 .ended 判。
                if let shouldAllowCompletion = shouldAllowCompletionSwipe, !shouldAllowCompletion() {
                    completionMode = false
                    interaction = nil
                    dismissRejected = true
                    return
                }
                completionMode = true
                interaction = nil
                // R14 P2-13：拖动开始即准备好返回目标的底层画面，不等正式退场。
                prepareUnderlyingView(for: presented)
                return
            }
            completionMode = false
            interaction = nil
            // 1:1 跟手改版：不再启动交互式过渡（弹簧曲线会让页面比手快）；
            // R14 P2-13：拖动开始即准备好返回目标的底层画面，不等正式退场。
            // .changed 直接按手指位移改视图 transform，松手过阈值再走正常 dismiss。
            prepareUnderlyingView(for: presented)
        case .changed:
            // 被拒的手势不跟手：.began 里 return 并不会停掉 recognizer，手指
            // 继续滑仍会送 .changed；不拦这里，被拒的手势（引用面板开着）
            // 照样把视图拖走，松手又在 dismissRejected 分支直接 return，
            // 视图就冻在半偏移位。见 .ended 的 dismissRejected 分支。
            guard !dismissRejected else { return }
            // 1:1 跟手：视图随手指右移（只向右，不向左出屏）。完成模式与普通模式同款。
            // 位移取在不动的 referenceView 坐标系里（见 handler 顶部注释），
            // 取在被拖动的 view 自身坐标系里只有一半。
            view.transform = CGAffineTransform(translationX: max(pan.translation(in: referenceView).x, 0), y: 0)
            // 视差：后页按同一进度归位（-shift → 0）、遮罩同步淡出
            // （0.045 → 0）；前页 1:1 跟手指，后页速度约前页的九分之一。
            if !UIAccessibility.isReduceMotionEnabled, underlyingViewPrepared, let underlying = preparedUnderlyingView {
                let shift = parallaxShift(for: width)
                underlying.transform = CGAffineTransform(translationX: -shift * (1 - progress), y: 0)
                parallaxDimView(in: underlying).view.alpha = BearyParallax.dimAlpha * (1 - progress)
            }
        case .cancelled, .failed:
            // U24：.failed 与 .cancelled 同处理——视图滑回原位＋撤底层画面，不留悬空态。
            resetCompletionFollow(view: view)
            resetParallaxUnderlying(width: width)
            // R14 P2-13：复位后撤提前插入的底层画面（复位曲线本身不动，
            // 本支不碰 resetCompletionFollow——那是 #1000 的范围）。
            removePreparedUnderlyingViewAfterReset()
            interaction = nil
            completionMode = false
            dismissRejected = false
        case .ended:
            // 被拒的手势直接清理：不震动、不调完成回调、不 finish（页面并未关闭）。
            // 兜底复位：视图绝不能停在半偏移位——.changed 即使被拦，也可能带
            // 残留位移（上一轮复位动画未跑完又开拖）；任何未真正 dismiss 的
            // 手势结束都必须把视图滑回原位，不能只靠某一条复位路径。
            if dismissRejected {
                resetCompletionFollow(view: view)
                dismissRejected = false
                interaction = nil
                completionMode = false
                return
            }
            let velocity = pan.velocity(in: referenceView).x
            // 根据甩的速度判断返回（2026-12-13 Li 定，覆盖此前不看甩速）：
            // 慢拖过约三成（0.3，2026-12-07 由 0.5 改）完成；轻甩速度够快
            // 且已拖出一小段（防蹭边尖峰误触）也完成，不必拖到三成；向左
            // 甩回速度够快则取消，即使已过三成。所有页同一口径。
            let committed = velocity < -BearyParallax.flickVelocity
                ? false
                : (progress > BearyParallax.dismissThreshold
                    || (velocity > BearyParallax.flickVelocity && progress > BearyParallax.flickMinProgress))
            if committed {
                if completionMode {
                    completionMode = false
                    // 松手确认退出仍走原保存流程；被拒（拖动中途状态变了）时滑回原位。
                    let proceeding = onEdgeSwipeCompleted?() ?? false
                    if !proceeding {
                        // 被拒滑回：松手速度归一化后传弹簧初速度，快甩带 momentum、
                        // 慢拖近 0（与底 sheet／灯箱复位同口径）。
                        resetCompletionFollow(view: view, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                        // R14 P2-13：被拒滑回后撤提前插入的底层画面。
                        removePreparedUnderlyingViewAfterReset()
                    }
                } else {
                    // 1:1 跟手改版：松手过阈值走正常 dismiss，退场弹簧动画从手指
                    // 停下的位置接管；提前插入的底层画面按 R14 交接口径由 animator 接管。
                    presented.dismiss(animated: true)
                }
            } else {
                // 未过阈值滑回：松手速度归一化后传弹簧初速度，快甩带 momentum、
                // 慢拖近 0（与底 sheet／灯箱复位同口径）。
                resetCompletionFollow(view: view, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                // 视差：后页跟前页同一弹簧归位（-shift＋遮罩 0.045）。
                resetParallaxUnderlying(width: width)
                // R14 P2-13：未过阈值滑回后撤提前插入的底层画面。
                removePreparedUnderlyingViewAfterReset()
            }
            interaction = nil
            completionMode = false
            dismissRejected = false
        default:
            break
        }
    }

    /// 视差复位：手势取消／未过阈值时，后页跟前页同一弹簧归位
    /// （-shift＋遮罩 0.045）。前页的复位仍走 resetCompletionFollow。
    /// 减动效时不碰后页（拖动中也没动过它）；底层画面没准备好时什么都不做。
    private func resetParallaxUnderlying(width: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled,
              underlyingViewPrepared, let underlying = preparedUnderlyingView else { return }
        let shift = parallaxShift(for: width)
        UIView.animate(withDuration: BearyParallax.dismissDuration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: 0, options: [], animations: {
            underlying.transform = CGAffineTransform(translationX: -shift, y: 0)
            parallaxDimView(in: underlying).view.alpha = BearyParallax.dimAlpha
        })
    }

    /// 完成模式跟手取消／被拒：视图滑回原位（视差退场弹簧 0.17s／
    /// damping 0.8，与同文件退场动画同档；快甩松手把手势结束速度归一化后
    /// 传 initialSpringVelocity，慢拖为 0；减动效时瞬时归位）。
    /// 取消／失败无有效松手速度，调用方不传（默认 0）。
    private func resetCompletionFollow(view: UIView, initialSpringVelocity: CGFloat = 0) {
        guard view.transform != .identity else { return }
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyParallax.dismissDuration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: initialSpringVelocity, options: [], animations: {
            view.transform = .identity
        })
    }
}

/// 全页视差过渡常量（Threads 实测，2026-11-30；2026-11-30 22:27 Li 定
/// 所有页都这样改）：进页约 0.23s；后页整程约屏宽 11%（约 44pt）；
/// 后页变暗约 4.5%（0.04–0.05）。
/// 2026-12-07 Li 再定：进／退场加快约三分之一（进页 0.35s→0.23s、
/// 退场 0.26s→0.17s、弹簧阻尼 0.7→0.8），右滑返回阈值 0.5→0.3；
/// 位移与变暗口径不动。
private enum BearyParallax {
    /// 进页时长（2026-12-07 由 0.35s 改 0.23s，约快三分之一；退场走 dismissDuration 弹簧）。
    static let presentDuration: TimeInterval = 0.23
    /// 退场时长（2026-12-07 由 BearyMotion.normal 0.26s 改 0.17s，约快三分之一；
    /// 只改本过渡，不动 BearyMotion.normal 共享档）。
    static let dismissDuration: TimeInterval = 0.17
    /// 退场与复位弹簧阻尼（2026-12-07 由 0.7 改 0.8，收得更干脆、少晃）。
    static let springDamping: CGFloat = 0.8
    /// 右滑返回慢拖完成阈值（占屏宽比例；2026-12-07 由 0.5 改 0.3，滑约三成即返回）。
    static let dismissThreshold: CGFloat = 0.3
    /// 轻甩完成／向左甩回取消的速度门槛（pt/s；2026-12-13 Li 定根据甩速判断）。
    static let flickVelocity: CGFloat = 500
    /// 轻甩完成还须已拖出的最小进度（占屏宽比例，约 20pt，防蹭边速度尖峰误触）。
    static let flickMinProgress: CGFloat = 0.05
    /// 后页整程位移占屏宽比例（约 44pt @ 402pt 宽）。
    static let shiftRatio: CGFloat = 0.11
    /// 后页遮罩最深 alpha。
    static let dimAlpha: CGFloat = 0.045
}

/// 后页整程位移（屏宽的 11%，约 44pt）。
private func parallaxShift(for width: CGFloat) -> CGFloat {
    width * BearyParallax.shiftRatio
}

/// 视差遮罩：盖在后页上的黑遮罩，随过渡进度淡入淡出。以类型查找
/// （后页的子视图里找），不靠 tag；退场结束时由动画器摘掉。
private final class BearyParallaxDimView: UIView {}

/// 后页上的视差遮罩（有则复用、无则新建；新建时 alpha 0，调用方定起播值）。
private func parallaxDimView(in backView: UIView) -> (view: BearyParallaxDimView, isNew: Bool) {
    if let existing = backView.subviews.first(where: { $0 is BearyParallaxDimView }) as? BearyParallaxDimView {
        return (existing, false)
    }
    let dim = BearyParallaxDimView(frame: backView.bounds)
    dim.backgroundColor = .black
    dim.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    dim.alpha = 0
    backView.addSubview(dim)
    return (dim, true)
}

/// 全页视差过渡（Threads 同款，2026-11-30 Li 定；22:27 再定所有页都这样改）：进页前页从右滑入约
/// 0.23s，后页跟着往左挪整程约屏宽 11%（约 44pt），速度约前页的九分之一，
/// 还暗约 4.5%；右滑返回时前页跟手指 1:1，退场动画从手指停下的位置接管，
/// 后页按同一进度归位、遮罩同步淡出。
///
/// 实现：进场与退场用同一个进度值驱动后页位移＋遮罩——同一 UIView.animate
/// 块里前页位移、后页位移、遮罩 alpha 一起走同一时钟同一曲线，速度比全程
/// 恒定约 1:9；拖动中途由手势按同一比例现算后页位移＋遮罩，退场动画从
/// 手势停下的 transform 直接接管，不另起一套进度。
/// 减动效时只淡入淡出，不动位置、不加遮罩。
final class BearyParallaxAnimator: NSObject, UIViewControllerAnimatedTransitioning {

    private let isPresenting: Bool
    /// 正式退场起播前调一次（来源页刚被插进容器、尚未露出一帧时）；
    /// 其余页不设，行为不变。
    private let onDismissWillStart: (() -> Void)?
    /// 封面飞入载荷（仅进场；nil 为纯视差，与现行一致）。
    private var coverFlight: BearyBookCoverFlight?

    init(isPresenting: Bool, onDismissWillStart: (() -> Void)? = nil, coverFlight: BearyBookCoverFlight? = nil) {
        self.isPresenting = isPresenting
        self.onDismissWillStart = onDismissWillStart
        self.coverFlight = coverFlight
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        if UIAccessibility.isReduceMotionEnabled { return 0 }
        return isPresenting ? BearyParallax.presentDuration : BearyParallax.dismissDuration
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        if isPresenting {
            animatePresent(using: transitionContext)
        } else {
            animateDismiss(using: transitionContext)
        }
    }

    // MARK: - 开场

    private func animatePresent(using transitionContext: UIViewControllerContextTransitioning) {
        guard let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        let width = container.bounds.width
        let duration = transitionDuration(using: transitionContext)
        container.addSubview(toView)
        toView.frame = transitionContext.finalFrame(for: toVC)
        // 首帧提交：详情先按终态排好版再开动画，中间不闪。
        toView.layoutIfNeeded()
        // 减动效：只淡入，不动位置、不加遮罩，封面不飞（载荷直接收尾解冻）。
        if UIAccessibility.isReduceMotionEnabled {
            finishCoverFlight()
            toView.alpha = 0
            UIView.animate(withDuration: duration, animations: {
                toView.alpha = 1
            }, completion: { _ in
                if transitionContext.transitionWasCancelled {
                    toView.alpha = 1
                }
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
            return
        }
        // 封面飞入：终帧须在 toView 定帧 layout 后、设 translationX 前取
        // （transform 非单位时 convert 会叠加偏移）；源帧 window 坐标转
        // container 坐标，不直塞。源/目标封面动画期间藏起防重影。
        var flightSnapshot: UIView?
        var flightTargetFrame = CGRect.zero
        if let flight = coverFlight, let target = flight.targetView, target.window != nil || target.superview != nil {
            flightTargetFrame = target.convert(target.bounds, to: container)
            let sourceFrame = container.convert(flight.sourceFrameInWindow, from: nil)
            if flightTargetFrame.width > 0, sourceFrame.width > 0 {
                target.alpha = 0
                flight.sourceView?.alpha = 0
                flight.snapshot.transform = .identity
                flight.snapshot.frame = sourceFrame
                container.addSubview(flight.snapshot)
                flightSnapshot = flight.snapshot
            }
        }
        if flightSnapshot == nil { finishCoverFlight() }
        let shift = parallaxShift(for: width)
        toView.transform = CGAffineTransform(translationX: width, y: 0)
        let (dim, _) = parallaxDimView(in: fromView)
        dim.alpha = 0
        UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut, animations: {
            toView.transform = .identity
            fromView.transform = CGAffineTransform(translationX: -shift, y: 0)
            dim.alpha = BearyParallax.dimAlpha
            flightSnapshot?.frame = flightTargetFrame
        }, completion: { _ in
            self.finishCoverFlight()
            // 终态归位兜底：toView 强制归位防中断残留；fromView 的 -shift
            // transform 留着（退场时从它起播，遮罩也随它留在后页上）。
            toView.transform = .identity
            toView.frame = transitionContext.finalFrame(for: toVC)
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        })
    }

    /// 封面载荷收尾（幂等）：摘快照、恢复目标封面、回调解冻源侧。
    private func finishCoverFlight() {
        guard let flight = coverFlight else { return }
        coverFlight = nil
        flight.snapshot.removeFromSuperview()
        flight.targetView?.alpha = 1
        flight.onFinished?()
    }

    // MARK: - 关场

    private func animateDismiss(using transitionContext: UIViewControllerContextTransitioning) {
        guard let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to),
              let toVC = transitionContext.viewController(forKey: .to) else {
            transitionContext.completeTransition(false)
            return
        }
        let container = transitionContext.containerView
        let width = container.bounds.width
        let duration = transitionDuration(using: transitionContext)
        container.insertSubview(toView, belowSubview: fromView)
        // toView 可能带着 present 残留的 -shift 或拖动中的 -shift*(1-p)：
        // 先读起播位移、归位、再定帧（frame 在非单位 transform 下未定义），
        // 最后恢复起播位移开动画。
        let shift = parallaxShift(for: width)
        let startOffset = min(max(toView.transform.tx, -shift), 0)
        toView.transform = .identity
        toView.frame = transitionContext.finalFrame(for: toVC)
        // 详情只读返回：退场动画起播前先把来源列表放回打开时的视口位置。
        onDismissWillStart?()
        // 减动效：只淡出，不动位置、不加遮罩。
        if UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: duration, animations: {
                fromView.alpha = 0
            }, completion: { _ in
                if transitionContext.transitionWasCancelled {
                    fromView.alpha = 1
                }
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
            return
        }
        toView.transform = CGAffineTransform(translationX: startOffset, y: 0)
        let (dim, isNew) = parallaxDimView(in: toView)
        if isNew {
            dim.alpha = BearyParallax.dimAlpha
        }
        // 退场弹簧（0.17s／damping 0.8）：手势松手后从手指
        // 停下的位置接管，非手势退场同样走它，与进页的 easeOut 对称收尾。
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: 0, options: [], animations: {
            fromView.transform = CGAffineTransform(translationX: width, y: 0)
            toView.transform = .identity
            dim.alpha = 0
        }, completion: { _ in
            if transitionContext.transitionWasCancelled {
                // 转场取消：详情仍在台上，后页回 -shift 待命、遮罩回 0.045。
                fromView.transform = .identity
                toView.transform = CGAffineTransform(translationX: -shift, y: 0)
                dim.alpha = BearyParallax.dimAlpha
            } else {
                dim.removeFromSuperview()
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        })
    }
}


// MARK: - 全屏 nav modal 共享入口（第二十四批第 6 项）

// 七处「全屏 nav modal」同一副骨架收一处：nav 包裹＋藏栏＋全屏＋
// EdgeDismiss（attach＋transitioningDelegate）＋present。调用方须把返回的
// edgeDismiss 存进强持有属性（transitioningDelegate 弱引用，不持有则手势与
// 动画代理失效）；nav 由调用方按需取用（如标签页的 onBack／shouldAllow 门）。
// hidesNavigationBar 默认 true；Profile 地图原就不藏栏，传 false，
// 此时连赋值都不做（isNavigationBarHidden 默认即 false），行为与原来逐字一致。
@discardableResult
func presentFullscreenNav(
    root: UIViewController,
    from presenter: UIViewController,
    hidesNavigationBar: Bool = true,
    coverFlight: BearyBookCoverFlight? = nil,
    configureEdgeDismiss: ((BearyEdgeDismissController, UINavigationController) -> Void)? = nil
) -> (nav: UINavigationController, edgeDismiss: BearyEdgeDismissController) {
    let nav = UINavigationController(rootViewController: root)
    if hidesNavigationBar {
        nav.isNavigationBarHidden = true
    }
    nav.modalPresentationStyle = .fullScreen
    let edgeDismiss = BearyEdgeDismissController()
    edgeDismiss.pendingCoverFlight = coverFlight
    configureEdgeDismiss?(edgeDismiss, nav)
    edgeDismiss.attach(to: nav)
    nav.transitioningDelegate = edgeDismiss
    presenter.present(nav, animated: BearyMotion.animated(true))
    return (nav, edgeDismiss)
}
