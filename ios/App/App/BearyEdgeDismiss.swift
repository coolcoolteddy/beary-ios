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

// ===== 卡片元素→详情共享转场（2026-12-13 Li 定全做）=====
// 只有标题／正文／图片飞到详情对应元素；元数据（时间／天气／⋯／引用／
// 位置／标签／圆点）位置两端不同、不参与飞行，卡片端提前淡出、详情落位
// 后逐项淡入上移（返回反向），免得穿过正文。，与视差共用同一进度、同一动画块：飞层钉
// 详情 view（本地 frame 在源位置换算坐标与目标 frame 间插值，详情 transform
// 同步滑动，合成视觉轨迹即源→目标直线）。小元素用快照、标题正文用源／
// 目标两份排版克隆，容器 frame 插值＋两份内容左上对齐交叉淡化，快照与
// 文字都不横向拉伸；图片单份飞图裁剪插值。逐元素降级：任一元素源／目标
// 不成立（滚出屏、复用、目标在折叠下方、比例不接近）只该元素随页滑入，
// 不拖累其他元素；上锁／占位整卡不飞（源／目标提供方总闸）。置顶行详情
// 无对应物，不硬造落点，随底页微暗。左滑返回同进度反向：拖动现算全部
// 飞层，取消飞回，过阈值交接退场。时长 screen 档 0.38s，减动效不飞。

final class BearyWeakViewBox {
    weak var view: UIView?
    init(_ view: UIView) { self.view = view }
}

/// 一个共享元素的源：key 配对、window 坐标 frame、要藏起的真元素、
/// 飞层内容工厂（快照／文字克隆／图片，捕获时定格）。
struct BearySharedHeroSource {
    let key: String
    let entryId: String
    let frameInWindow: CGRect
    let hideViews: [BearyWeakViewBox]
    let makeFlyView: () -> UIView
    let isStillValid: () -> Bool
    /// 图片元素专用：详情真图未到时垫源图。
    var image: UIImage? = nil
}

/// 一个共享元素的目标：详情坐标 frame、要藏起的真元素、目标排版飞层
/// 工厂（与源内容交叉淡化；图片为 nil，单份飞图）。
struct BearySharedHeroTarget {
    let key: String
    let frameInDetailView: CGRect
    let hideViews: [BearyWeakViewBox]
    var makeFlyView: (() -> UIView)? = nil
    var primaryView: UIView? { hideViews.first?.view }
}

/// 快照飞层：按 window scale 渲染定格（Lottie／GIF 覆盖层随快照定格，
/// 落地换回真元素续播）。
func bearySharedSnapshot(of view: UIView) -> UIView {
    if let snapshot = view.snapshotView(afterScreenUpdates: false) {
        snapshot.isUserInteractionEnabled = false
        return snapshot
    }
    let fallback = UIView()
    fallback.backgroundColor = .clear
    fallback.isUserInteractionEnabled = false
    return fallback
}

/// 文字克隆飞层：同 attributedText／字体／颜色，0 行、左上对齐、裁剪；
/// 段落截断模式改换行（标题源截断高由容器高度封顶表达，不复刻省略号）。
func bearySharedLabelClone(of label: UILabel) -> UILabel {
    let clone = UILabel()
    clone.font = label.font
    clone.textColor = label.textColor
    clone.numberOfLines = 0
    clone.lineBreakMode = .byWordWrapping
    clone.clipsToBounds = true
    clone.backgroundColor = .clear
    clone.isUserInteractionEnabled = false
    if let attributed = label.attributedText {
        let mutable = NSMutableAttributedString(attributedString: attributed)
        mutable.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: mutable.length)) { value, range, _ in
            if let style = value as? NSParagraphStyle {
                let copy = NSMutableParagraphStyle()
                copy.setParagraphStyle(style)
                copy.lineBreakMode = .byWordWrapping
                mutable.addAttribute(.paragraphStyle, value: copy, range: range)
            }
        }
        clone.attributedText = mutable
    } else {
        clone.text = label.text
    }
    return clone
}

/// 一组元素飞行：每元素一个容器（源内容＋目标内容交叉淡化，图片单份），
/// progress 0＝落在详情目标、1＝回到源卡。cleanup 幂等恢复两端 alpha
/// （源端先复核未复用）并摘飞层，任一完成／取消／降级路径都走它。
final class BearySharedHeroFlight {
    struct Element {
        let source: BearySharedHeroSource
        let target: BearySharedHeroTarget
        let targetFrame: CGRect
        let sourceLocalFrame: CGRect
        let container: UIView
        let sourceFly: UIView
        let targetFly: UIView?
        let sourceAlphas: [CGFloat]
        let targetAlphas: [CGFloat]
    }

    let elements: [Element]
    var progress: CGFloat = 0
    /// 认领代次：取消飞回未跑完又开拖认领时 +1，旧 completion 不清理。
    var generation = 0
    private var cleanedUp = false

    init(elements: [Element]) { self.elements = elements }

    private func localFrame(_ element: Element, at progress: CGFloat) -> CGRect {
        let t = min(max(progress, 0), 1)
        let target = element.targetFrame
        let source = element.sourceLocalFrame
        return CGRect(
            x: target.origin.x + (source.origin.x - target.origin.x) * t,
            y: target.origin.y + (source.origin.y - target.origin.y) * t,
            width: target.width + (source.width - target.width) * t,
            height: target.height + (source.height - target.height) * t
        )
    }

    /// 按同一 progress 现算全部飞层 frame 与交叉淡化（拖动 scrub 与
    /// 动画块终态共用；动画块内调用即被 UIView 动画插值）。
    func apply(progress: CGFloat) {
        self.progress = progress
        let t = min(max(progress, 0), 1)
        // 交叉淡化只走中段：两端定格纯源／纯目标排版，落地不跳变。
        let fade = min(max((t - 0.3) / 0.4, 0), 1)
        for element in elements {
            element.container.frame = localFrame(element, at: t)
            if element.targetFly != nil {
                element.sourceFly.alpha = fade
                element.targetFly?.alpha = 1 - fade
            }
        }
    }

    /// 起飞：飞层挂详情 view 最上层、两端真元素同帧藏起（防双影）。
    func begin(in detailView: UIView, at progress: CGFloat) {
        for element in elements {
            element.container.clipsToBounds = true
            element.container.isUserInteractionEnabled = false
            element.sourceFly.frame = CGRect(origin: .zero, size: element.sourceLocalFrame.size)
            if let targetFly = element.targetFly {
                targetFly.frame = CGRect(origin: .zero, size: element.targetFrame.size)
                element.container.addSubview(targetFly)
            }
            element.container.addSubview(element.sourceFly)
            detailView.addSubview(element.container)
            for box in element.source.hideViews { box.view?.alpha = 0 }
            for box in element.target.hideViews { box.view?.alpha = 0 }
        }
        apply(progress: progress)
    }

    /// 落地／取消收尾：先同帧显真元素再摘飞层（防闪），源元素仅在原卡
    /// 仍是同一篇时恢复 alpha（已复用则不动新卡）。
    func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true
        for element in elements {
            for (index, box) in element.target.hideViews.enumerated() {
                box.view?.alpha = index < element.targetAlphas.count ? element.targetAlphas[index] : 1
            }
            if element.source.isStillValid() {
                for (index, box) in element.source.hideViews.enumerated() {
                    box.view?.alpha = index < element.sourceAlphas.count ? element.sourceAlphas[index] : 1
                }
            }
            element.container.removeFromSuperview()
        }
    }
}

/// 组装一组飞行：按 key 配对源／目标，图片查比例、其余查 frame 有效；
/// sourceRestFrames 为源静止坐标（调用方按当下后页位移换算好）。
func bearyMakeSharedFlight(sources: [BearySharedHeroSource], targets: [BearySharedHeroTarget], sourceRestFrames: [String: CGRect], detailOrigin: CGPoint, pageWidth: CGFloat) -> BearySharedHeroFlight? {
    var targetByKey: [String: BearySharedHeroTarget] = [:]
    for target in targets { targetByKey[target.key] = target }
    var elements: [BearySharedHeroFlight.Element] = []
    for source in sources {
        guard !BearyMetaTransition.isMetaKey(source.key), source.isStillValid(), let target = targetByKey[source.key],
              let rest = sourceRestFrames[source.key],
              rest.width > 0, rest.height > 0,
              target.frameInDetailView.width > 0, target.frameInDetailView.height > 0 else { continue }
        if source.key.hasPrefix("image") {
            guard bearySharedHeroAspectClose(source: rest, target: target.frameInDetailView) else { continue }
            if let targetImageView = target.primaryView as? UIImageView, targetImageView.image == nil, let image = source.image {
                targetImageView.image = image
            }
        }
        let sourceLocal = CGRect(
            x: rest.origin.x - detailOrigin.x - pageWidth,
            y: rest.origin.y - detailOrigin.y,
            width: rest.width,
            height: rest.height
        )
        elements.append(BearySharedHeroFlight.Element(
            source: source,
            target: target,
            targetFrame: target.frameInDetailView,
            sourceLocalFrame: sourceLocal,
            container: UIView(),
            sourceFly: source.makeFlyView(),
            targetFly: target.makeFlyView?(),
            sourceAlphas: source.hideViews.map { $0.view?.alpha ?? 1 },
            targetAlphas: target.hideViews.map { $0.view?.alpha ?? 1 }
        ))
    }
    return elements.isEmpty ? nil : BearySharedHeroFlight(elements: elements)
}

/// 比例接近才飞图：源／目标宽高比相对差超一成半即该图降级。
func bearySharedHeroAspectClose(source: CGRect, target: CGRect) -> Bool {
    guard source.width > 0, source.height > 0, target.width > 0, target.height > 0 else { return false }
    let sourceAspect = source.width / source.height
    let targetAspect = target.width / target.height
    return abs(sourceAspect - targetAspect) / targetAspect <= 0.15
}


/// 元数据转场（2026-12-15 三方共识方案 1 优化版）：地址／天气等元数据
/// 两端位置不同，不参与共享飞行。进详情卡片端约 100ms 淡出，详情落位后
/// 延迟约 150ms 逐项淡入＋上移 7pt；返回反向。减动效不走本路径（动画器
/// 提前返回直达终值）。恢复幂等：取消／完成／复用都清 alpha/transform/交互。
enum BearyMetaTransition {
    /// 出发端淡出时长（约 100ms，三方共识定版，不走 normal 档）。
    private static let fadeOutDuration: TimeInterval = 0.1
    private static let metaKeys: Set<String> = ["time", "weather", "more", "quote", "location", "tags", "dots"]
    static func isMetaKey(_ key: String) -> Bool { metaKeys.contains(key) }

    struct Item {
        weak var view: UIView?
        let alpha: CGFloat
        let transform: CGAffineTransform
        let interaction: Bool
        let isStillValid: () -> Bool
    }

    static func sourceItems(_ sources: [BearySharedHeroSource]) -> [Item] {
        collect(sources.filter { isMetaKey($0.key) }.map { ($0.hideViews, $0.isStillValid) })
    }
    static func targetItems(_ targets: [BearySharedHeroTarget]) -> [Item] {
        collect(targets.filter { isMetaKey($0.key) }.map { ($0.hideViews, { true }) })
    }
    private static func collect(_ groups: [([BearyWeakViewBox], () -> Bool)]) -> [Item] {
        var seen = Set<ObjectIdentifier>()
        var items: [Item] = []
        for (boxes, valid) in groups {
            for box in boxes {
                guard let view = box.view, !view.isHidden, seen.insert(ObjectIdentifier(view)).inserted else { continue }
                items.append(Item(view: view, alpha: view.alpha, transform: view.transform, interaction: view.isUserInteractionEnabled, isStillValid: valid))
            }
        }
        // 逐项顺序按画面位置（上→下、左→右），不按捕获顺序乱跳。
        return items.sorted {
            let a = $0.view?.convert($0.view?.bounds ?? .zero, to: nil) ?? .zero
            let b = $1.view?.convert($1.view?.bounds ?? .zero, to: nil) ?? .zero
            return abs(a.minY - b.minY) > 1 ? a.minY < b.minY : a.minX < b.minX
        }
    }

    /// 出发端提前淡出（约 100ms，转场全程 0.38s 内先消失不穿越）。
    static func fadeOut(_ items: [Item]) {
        for item in items {
            item.view?.isUserInteractionEnabled = false
            UIView.animate(withDuration: fadeOutDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                item.view?.alpha = 0
            })
        }
    }
    /// 到达端预备：藏起并下移 7pt，落位后 playIn 上移淡入。
    static func prepareIn(_ items: [Item]) {
        for item in items {
            guard let view = item.view else { continue }
            view.layer.removeAllAnimations()
            view.alpha = 0
            view.transform = item.transform.translatedBy(x: 0, y: 7)
            view.isUserInteractionEnabled = false
        }
    }
    /// 落位后延迟约 150ms 逐项淡入上移（间隔 40ms，normal 档）。
    static func playIn(_ items: [Item]) {
        for (index, item) in items.enumerated() {
            guard let view = item.view else { continue }
            UIView.animate(withDuration: BearyMotion.normal, delay: 0.15 + TimeInterval(index) * 0.04,
                           options: [.curveEaseOut, .beginFromCurrentState], animations: {
                view.alpha = item.alpha
                view.transform = item.transform
            }, completion: { _ in
                view.alpha = item.alpha
                view.transform = item.transform
                view.isUserInteractionEnabled = item.interaction
            })
        }
    }
    /// 幂等恢复终值（源端已复用则不动新卡）。
    static func restore(_ items: [Item]) {
        for item in items where item.isStillValid() {
            guard let view = item.view else { continue }
            view.layer.removeAllAnimations()
            view.alpha = item.alpha
            view.transform = item.transform
            view.isUserInteractionEnabled = item.interaction
        }
    }
}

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

    /// 共享转场候选源（仅时间线卡进详情时由容器填；空即纯视差）。
    var sharedHeroCandidates: [BearySharedHeroSource] = []
    /// 退场／拖动开始时现查源卡元素（原卡滚出屏／复用即空，降级纯视差）。
    var sharedHeroSourceProvider: (() -> [BearySharedHeroSource])?
    /// 现查详情目标元素（详情不在顶部／占位／上锁即空，降级纯视差）。
    var sharedHeroTargetProvider: (() -> [BearySharedHeroTarget])?
    /// 边缘拖动中已起飞的飞行（松手过阈值时交接给退场动画接管）。
    private var activeFlight: BearySharedHeroFlight?
    /// 边缘拖动中已装上的顶栏玻璃圆 morph（松手完成交接退场动画）。
    private var activeTopBarMorph: BearyTopBarMorph?
    /// 待消费的封面飞入载荷（present 前由 presentFullscreenNav 注入；
    /// 无封面/全部格/减动效时为 nil，走纯视差）。
    var pendingCoverFlight: BearyBookCoverFlight?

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
        let coverFlight = pendingCoverFlight
        pendingCoverFlight = nil
        return BearyParallaxAnimator(isPresenting: true, heroCandidates: sharedHeroCandidates, heroTargetProvider: sharedHeroTargetProvider, coverFlight: coverFlight)
    }

    func animationController(forDismissed dismissed: UIViewController) -> UIViewControllerAnimatedTransitioning? {
        // R14 P2-13：正式退场开始，转场容器接管提前插入的底层画面——
        // animator 的 dismiss 分支会把它 insertSubview 进容器；此处只把
        // 所有权交出去（清旗标），让待撤的延迟清理不再碰它。
        if underlyingViewPrepared {
            underlyingViewPrepared = false
            preparedUnderlyingView = nil
        }
        // 拖动中已起飞：飞行交接给退场动画从当前 frame／progress 接管，
        // 不重建飞图、不跳变；非手势退场由动画器现查源卡与目标再决定飞不飞。
        let flight = activeFlight
        activeFlight = nil
        let morph = activeTopBarMorph
        activeTopBarMorph = nil
        return BearyParallaxAnimator(isPresenting: false, onDismissWillStart: onSourceViewWillReveal, heroSourceProvider: sharedHeroSourceProvider, heroTargetProvider: sharedHeroTargetProvider, handedFlight: flight, handedTopBarMorph: morph)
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
            beginTopBarMorphIfEligible(presented: presented)
            // 共享转场：底层画面与锚点恢复就绪后再现查源卡／详情首图，
            // 条件全满足才起飞（完成模式／被拒不飞，降级纯视差）。
            beginSharedFlightIfEligible(presented: presented, width: width)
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
            // 共享转场：飞图与页滑／压暗同一 progress 现算（钉在详情页上，
            // 本地 frame 向源位置插值，视觉随页面 transform 一起右移）。
            activeFlight?.apply(progress: progress)
            activeTopBarMorph?.apply(progress: 1 - progress)
        case .cancelled, .failed:
            // U24：.failed 与 .cancelled 同处理——视图滑回原位＋撤底层画面，不留悬空态。
            // 共享飞行中取消：页／图／后页／压暗同一弹簧块原路飞回。
            if activeFlight != nil {
                resetSharedFlight(view: view, width: width, initialSpringVelocity: 0)
            } else {
                resetCompletionFollow(view: view)
                resetParallaxUnderlying(width: width)
            }
            resetTopBarMorph()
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
                if activeFlight != nil {
                    resetSharedFlight(view: view, width: width, initialSpringVelocity: 0)
                } else {
                    resetCompletionFollow(view: view)
                }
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
                    presented.dismiss(animated: BearyMotion.animated(true))
                }
            } else if activeFlight != nil {
                resetTopBarMorph()
                // 未过阈值：共享飞行原路飞回，页／图／后页／压暗同一弹簧块。
                resetSharedFlight(view: view, width: width, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                removePreparedUnderlyingViewAfterReset()
            } else {
                // 未过阈值滑回：松手速度归一化后传弹簧初速度，快甩带 momentum、
                // 慢拖近 0（与底 sheet／灯箱复位同口径）。
                resetCompletionFollow(view: view, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                resetTopBarMorph()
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

    /// 边缘拖动开拖装顶栏 morph：克隆钉 superview 原地，页面在下面滑；
    /// 进度反读（拖出越多越回来源态）。上一轮复位未跑完又开拖时认领同一
    /// morph，不叠第二份克隆。减动效不装。
    private func beginTopBarMorphIfEligible(presented: UIViewController) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if activeTopBarMorph != nil { return }
        guard let superview = presented.view.superview else { return }
        let targetItems = bearyTopBarMorphItems(of: presented)
        guard !targetItems.isEmpty else { return }
        let sourceItems = bearyTopBarMorphItems(of: presented.presentingViewController)
        guard let morph = BearyTopBarMorph.make(fromItems: sourceItems, toItems: targetItems, overlay: superview) else { return }
        morph.apply(progress: 1)
        activeTopBarMorph = morph
    }

    /// 拖动取消／未过阈值：顶栏 morph 回目标态后摘克隆换回真按钮。
    private func resetTopBarMorph() {
        guard let morph = activeTopBarMorph else { return }
        activeTopBarMorph = nil
        morph.animate(toProgress: 1, duration: BearyParallax.dismissDuration) {
            morph.cleanup(landedOnTarget: true)
        }
    }

    /// 边缘拖动开拖起飞：现查源卡（底层画面已插入、锚点已恢复）与详情
    /// 首图，任一不满足（原卡滚出屏／复用、详情不在顶部、多图、比例不
    /// 接近、减动效）即不飞，本次拖动纯视差。上一轮取消飞回未跑完又开
    /// 拖时认领同一飞行（两端真图仍藏着），不叠第二张飞图。
    private func beginSharedFlightIfEligible(presented: UIViewController, width: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        if let flight = activeFlight {
            flight.generation += 1
            // 认领当下飞层可能正飞回途中：先定格 presentation frame 再摘
            // 动画，不跳回落点；.changed 随即按新 progress 现算。
            for element in flight.elements {
                if let presentation = element.container.layer.presentation() {
                    element.container.frame = presentation.frame
                }
                element.container.layer.removeAllAnimations()
            }
            flight.progress = 0
            return
        }
        guard let sources = sharedHeroSourceProvider?(), !sources.isEmpty,
              let targets = sharedHeroTargetProvider?(), !targets.isEmpty else { return }
        // 源 frame 量在后页带 -shift 的当下，静止坐标须把后页位移加回。
        let underlyingTx = underlyingViewPrepared ? (preparedUnderlyingView?.transform.tx ?? 0) : 0
        var restFrames: [String: CGRect] = [:]
        for source in sources {
            restFrames[source.key] = source.frameInWindow.offsetBy(dx: -underlyingTx, dy: 0)
        }
        let detailOrigin = CGPoint(x: presented.view.frame.origin.x - presented.view.transform.tx, y: presented.view.frame.origin.y)
        guard let flight = bearyMakeSharedFlight(sources: sources, targets: targets, sourceRestFrames: restFrames, detailOrigin: detailOrigin, pageWidth: width) else { return }
        activeFlight = flight
        flight.begin(in: presented.view, at: 0)
    }

    /// 取消／未过阈值：页／飞图／后页／压暗同一弹簧块原路飞回，跑完同帧
    /// 换回真图。时长按已拖进度折算、不短于视差退场档；新一拖认领了同一
    /// 飞行时旧 completion 不清理（activeFlight 已不是它或已被认领续飞）。
    private func resetSharedFlight(view: UIView, width: CGFloat, initialSpringVelocity: CGFloat) {
        guard let flight = activeFlight else { return }
        let generation = flight.generation
        let duration = max(BearyParallax.dismissDuration, BearyMotion.screen * TimeInterval(flight.progress))
        let shift = parallaxShift(for: width)
        let underlying = underlyingViewPrepared ? preparedUnderlyingView : nil
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: initialSpringVelocity, options: [], animations: {
            view.transform = .identity
            flight.apply(progress: 0)
            if let underlying = underlying {
                underlying.transform = CGAffineTransform(translationX: -shift, y: 0)
                parallaxDimView(in: underlying).view.alpha = BearyParallax.dimAlpha
            }
        }, completion: { [weak self] _ in
            guard let self = self, self.activeFlight === flight, flight.generation == generation else { return }
            self.activeFlight = nil
            flight.cleanup()
        })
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


// ===== 顶栏玻璃圆共享原地 morph（2026-12-15 Li 定，照参考视频抽帧）=====
// 参考视频逐帧量（30fps，3x 像素）：玻璃圆直径 132px=44pt，中心全程不动；
// 进页形变帧 51→66 共 0.50s，scale 1→峰值 1.21（第 0.13–0.17s）→
// 下冲 0.985（第 0.33–0.47s）→1.0；旧图标在峰值前淡出（帧 52–56），
// 新图标峰值后淡入（帧 57–59）；返回松手帧 178→191 共 0.43s，同曲线。
// 拖动中无 scale，图标交叉淡化随手势进度；无对应按钮时淡出缩小消失、
// 进页淡入放大出现（视频无此例，按 Li 定版，时长同形变档）。
// 玻璃本体用官方 UIButton.Configuration.glass()（BearyGlassButton.navCircle，
// iOS 26+ 系统玻璃，与 UINavigationBar bar button item 同源）；官方导航栏
// morph 只在 UINavigationController push/pop 共享导航栏时自带，Beary 详情
// 是 modal 视差转场、来源页无系统导航栏，官方组件无法自带原地形变，故
// 形变编排在此，玻璃不手做。热区：克隆不接触摸，真按钮 alpha 藏起但
// 目标页按钮立即可交互（转场容器期间系统本就拦触摸），落位同帧换回。

/// 顶栏玻璃圆一项：key 配对（topBack/topMore），button 为真按钮。
struct BearyTopBarMorphItem {
    let key: String
    weak var button: UIButton?
}

/// 页面声明自己的顶栏玻璃圆；两端同 key 即原地换图标，只一端有即
/// 淡入放大出现／淡出缩小消失。
protocol BearyTopBarMorphProviding: AnyObject {
    var topBarMorphItems: [BearyTopBarMorphItem] { get }
}

private enum BearyTopBarMorphMode {
    case morph
    case appear
    case disappear
}

private final class BearyTopBarMorphElement {
    let mode: BearyTopBarMorphMode
    let clone: UIView
    let iconFrom: UIImageView?
    let iconTo: UIImageView?
    weak var sourceButton: UIButton?
    weak var targetButton: UIButton?
    let sourceAlpha: CGFloat
    let targetAlpha: CGFloat

    init(mode: BearyTopBarMorphMode, clone: UIView, iconFrom: UIImageView?, iconTo: UIImageView?,
         sourceButton: UIButton?, targetButton: UIButton?) {
        self.mode = mode
        self.clone = clone
        self.iconFrom = iconFrom
        self.iconTo = iconTo
        self.sourceButton = sourceButton
        self.targetButton = targetButton
        self.sourceAlpha = sourceButton?.alpha ?? 1
        self.targetAlpha = targetButton?.alpha ?? 1
    }
}

/// 一场顶栏 morph：克隆钉在转场容器／拖动 superview，原地不动；
/// progress 0=来源态、1=目标态（进页），返回反向读同一进度。
final class BearyTopBarMorph {
    private let elements: [BearyTopBarMorphElement]
    private(set) var progress: CGFloat = 0
    /// 形变总时长（抽帧 0.43–0.50s，取 0.45s）。
    static let duration: TimeInterval = 0.45
    /// scale 峰值（抽帧 160/132≈1.21）与下冲（130/132≈0.985）。
    static let peakScale: CGFloat = 1.21
    static let undershootScale: CGFloat = 0.985
    /// 无对应按钮消失／出现的小档（Li 定淡出缩小／淡入放大）。
    static let absentScale: CGFloat = 0.8

    private init(elements: [BearyTopBarMorphElement]) {
        self.elements = elements
    }

    /// 组装：fromItems/toItems 按 key 配对；frame 取目标钮（无则来源钮）
    /// 在 overlay 坐标系的位置，中心全程不动。任一钮不可见即该项不参加。
    static func make(fromItems: [BearyTopBarMorphItem], toItems: [BearyTopBarMorphItem],
                     overlay: UIView) -> BearyTopBarMorph? {
        guard !UIAccessibility.isReduceMotionEnabled else { return nil }
        var elements: [BearyTopBarMorphElement] = []
        let toByKey = Dictionary(uniqueKeysWithValues: toItems.map { ($0.key, $0) })
        var matchedToKeys = Set<String>()
        func usable(_ button: UIButton?) -> UIButton? {
            guard let button = button, !button.isHidden, button.alpha > 0,
                  button.bounds.width > 0, button.bounds.height > 0 else { return nil }
            return button
        }
        func build(mode: BearyTopBarMorphMode, source: UIButton?, target: UIButton?) {
            guard let anchor = target ?? source else { return }
            let frame = anchor.convert(anchor.bounds, to: overlay)
            guard frame.width > 0, frame.height > 0 else { return }
            let clone = BearyGlassButton.navCircle(type: .custom)
            clone.frame = frame
            clone.isUserInteractionEnabled = false
            clone.accessibilityElementsHidden = true
            func iconView(for button: UIButton?) -> UIImageView? {
                guard let button = button, let image = button.image(for: .normal) else { return nil }
                let icon = UIImageView(image: image)
                icon.tintColor = button.tintColor
                icon.contentMode = .center
                icon.frame = clone.bounds
                icon.isUserInteractionEnabled = false
                clone.addSubview(icon)
                return icon
            }
            let from = iconView(for: source)
            let to = iconView(for: target)
            overlay.addSubview(clone)
            elements.append(BearyTopBarMorphElement(mode: mode, clone: clone, iconFrom: from,
                                                    iconTo: to, sourceButton: source, targetButton: target))
        }
        for item in fromItems {
            guard let source = usable(item.button) else { continue }
            if let targetItem = toByKey[item.key], let target = usable(targetItem.button) {
                matchedToKeys.insert(item.key)
                build(mode: .morph, source: source, target: target)
            } else {
                build(mode: .disappear, source: source, target: nil)
            }
        }
        for item in toItems where !matchedToKeys.contains(item.key) {
            guard let target = usable(item.button) else { continue }
            build(mode: .appear, source: nil, target: target)
        }
        guard !elements.isEmpty else { return nil }
        let morph = BearyTopBarMorph(elements: elements)
        morph.hideRealButtons()
        morph.apply(progress: 0)
        return morph
    }

    private func hideRealButtons() {
        for element in elements {
            element.sourceButton?.alpha = 0
            element.sourceButton?.isUserInteractionEnabled = false
            element.targetButton?.alpha = 0
            // 热区逻辑立刻切新页：目标钮保持可交互（alpha 藏起不影响 hit test）。
            element.targetButton?.isUserInteractionEnabled = true
        }
    }

    /// 按进度定格（拖动跟手）：图标旧出新入以中点为界（抽帧旧图标峰值前
    /// 淡完、新图标峰值后淡入）；无对应钮 alpha/scale 随进度；拖动无弹跳。
    func apply(progress: CGFloat) {
        self.progress = min(max(progress, 0), 1)
        let p = self.progress
        for element in elements {
            switch element.mode {
            case .morph:
                element.clone.alpha = 1
                element.clone.transform = .identity
                element.iconFrom?.alpha = max(0, 1 - p * 2)
                element.iconTo?.alpha = max(0, p * 2 - 1)
            case .appear:
                element.clone.alpha = p
                let scale = Self.absentScale + (1 - Self.absentScale) * p
                element.clone.transform = CGAffineTransform(scaleX: scale, y: scale)
                element.iconTo?.alpha = 1
            case .disappear:
                element.clone.alpha = 1 - p
                let scale = 1 - (1 - Self.absentScale) * p
                element.clone.transform = CGAffineTransform(scaleX: scale, y: scale)
                element.iconFrom?.alpha = 1
            }
        }
    }

    /// 非拖动形变（进页／点按返回／拖动松手完成）：scale 关键帧照抽帧
    /// 1→1.21→0.985→1，图标中点交叉；appear 从小档放大同曲线，
    /// disappear 淡出缩小不弹。direction 1=进页、-1=返回（进度反读）。
    func animate(toProgress target: CGFloat, duration: TimeInterval, completion: @escaping () -> Void) {
        let from = progress
        guard duration > 0, from != target else {
            apply(progress: target)
            completion()
            return
        }
        // 先定格到起点再挂关键帧，避免 apply 的 transform 与动画打架。
        apply(progress: from)
        for element in elements {
            let scale = CAKeyframeAnimation(keyPath: "transform.scale")
            let scaleValues: [CGFloat]
            switch element.mode {
            case .morph:
                scaleValues = [1, Self.peakScale, Self.undershootScale, 1]
            case .appear:
                scaleValues = target > from
                    ? [Self.absentScale, Self.peakScale, Self.undershootScale, 1]
                    : [1, Self.undershootScale, Self.absentScale]
            case .disappear:
                scaleValues = target > from ? [1, Self.absentScale] : [Self.absentScale, 1]
            }
            scale.values = scaleValues
            scale.keyTimes = scaleValues.count == 4 ? [0, 0.3, 0.75, 1] : (scaleValues.count == 3 ? [0, 0.6, 1] : [0, 1])
            scale.duration = duration
            scale.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            element.clone.layer.add(scale, forKey: "topBarMorphScale")
        }
        UIView.animateKeyframes(withDuration: duration, delay: 0, options: [], animations: {
            UIView.addKeyframe(withRelativeStartTime: 0, relativeDuration: 0.5) {
                self.applyIconPhase(progress: (from + target) / 2)
            }
            UIView.addKeyframe(withRelativeStartTime: 0.5, relativeDuration: 0.5) {
                self.applyIconPhase(progress: target)
            }
        }, completion: { _ in
            self.apply(progress: target)
            for element in self.elements {
                element.clone.layer.removeAnimation(forKey: "topBarMorphScale")
                element.clone.transform = .identity
            }
            completion()
        })
    }

    /// 只动 alpha（图标交叉＋无对应钮淡入淡出），scale 交关键帧。
    private func applyIconPhase(progress: CGFloat) {
        let p = min(max(progress, 0), 1)
        for element in elements {
            switch element.mode {
            case .morph:
                element.iconFrom?.alpha = max(0, 1 - p * 2)
                element.iconTo?.alpha = max(0, p * 2 - 1)
            case .appear:
                element.clone.alpha = p
            case .disappear:
                element.clone.alpha = 1 - p
            }
        }
    }

    /// 收尾：摘克隆、恢复真按钮 alpha 与交互。landedOnTarget=true 时目标
    /// 钮显形、来源钮保持藏（随底页，退场时再恢复）；false 反之。
    func cleanup(landedOnTarget: Bool) {
        for element in elements {
            element.clone.removeFromSuperview()
            if landedOnTarget {
                element.targetButton?.alpha = element.targetAlpha
                element.targetButton?.isUserInteractionEnabled = true
                // 来源钮恢复显形：它在 modal 底下不可见，退场组装时须 alpha>0。
                element.sourceButton?.alpha = element.sourceAlpha
                element.sourceButton?.isUserInteractionEnabled = true
            } else {
                element.sourceButton?.alpha = element.sourceAlpha
                element.sourceButton?.isUserInteractionEnabled = true
                element.targetButton?.alpha = element.targetAlpha
                element.targetButton?.isUserInteractionEnabled = true
            }
        }
    }

    /// 克隆换挂到转场容器（拖动交接退场动画时），frame 换算不跳位。
    func reparent(to overlay: UIView) {
        for element in elements {
            guard let superview = element.clone.superview, superview !== overlay else { continue }
            element.clone.frame = overlay.convert(element.clone.frame, from: superview)
            overlay.addSubview(element.clone)
        }
    }

    /// 退场落位后恢复来源钮（进页时藏起的那份），目标钮随详情页走。
    func restoreSourceButtons() {
        for element in elements {
            element.sourceButton?.alpha = element.sourceAlpha
            element.sourceButton?.isUserInteractionEnabled = true
        }
    }
}

/// 从 VC（含 nav 包裹）取顶栏 morph 项。
func bearyTopBarMorphItems(of viewController: UIViewController?) -> [BearyTopBarMorphItem] {
    if let provider = viewController as? BearyTopBarMorphProviding {
        return provider.topBarMorphItems
    }
    if let nav = viewController as? UINavigationController,
       let provider = nav.topViewController as? BearyTopBarMorphProviding {
        return provider.topBarMorphItems
    }
    return []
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
    /// 共享转场：进场候选源／退场现查源与目标／拖动交接的飞行。
    /// 任一缺失或复核不通过即降级纯视差，动画块与原口径逐字一致。
    private let heroCandidates: [BearySharedHeroSource]
    private let heroSourceProvider: (() -> [BearySharedHeroSource])?
    private let heroTargetProvider: (() -> [BearySharedHeroTarget])?
    private let handedFlight: BearySharedHeroFlight?
    /// 封面飞入载荷（仅进场；nil 为纯视差，与现行一致）。
    private var coverFlight: BearyBookCoverFlight?
    /// 拖动交接的顶栏 morph（退场接管，不重建克隆）。
    private let handedTopBarMorph: BearyTopBarMorph?

    init(isPresenting: Bool, onDismissWillStart: (() -> Void)? = nil, heroCandidates: [BearySharedHeroSource] = [], heroSourceProvider: (() -> [BearySharedHeroSource])? = nil, heroTargetProvider: (() -> [BearySharedHeroTarget])? = nil, handedFlight: BearySharedHeroFlight? = nil, coverFlight: BearyBookCoverFlight? = nil, handedTopBarMorph: BearyTopBarMorph? = nil) {
        self.isPresenting = isPresenting
        self.onDismissWillStart = onDismissWillStart
        // 封面飞入与全元素飞入同场互斥：封面载荷在场时 hero 候选作废，
        // 防 container 快照盖住 toView 内 hero 元素双份收尾。
        self.heroCandidates = coverFlight == nil ? heroCandidates : []
        self.heroSourceProvider = heroSourceProvider
        self.heroTargetProvider = heroTargetProvider
        self.handedFlight = handedFlight
        self.coverFlight = coverFlight
        self.handedTopBarMorph = handedTopBarMorph
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        if UIAccessibility.isReduceMotionEnabled { return 0 }
        // 共享模式页面与图同走 screen 档（0.38s）；拖动交接按剩余进度折算。
        if let flight = handedFlight {
            return max(BearyParallax.dismissDuration, BearyMotion.screen * TimeInterval(1 - flight.progress))
        }
        if !heroCandidates.isEmpty || heroSourceProvider != nil {
            return BearyMotion.screen
        }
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
            finishCoverFlight()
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
        var coverSnapshot: UIView?
        var coverTargetFrame = CGRect.zero
        if let flight = coverFlight, let target = flight.targetView, target.window != nil || target.superview != nil {
            coverTargetFrame = target.convert(target.bounds, to: container)
            let sourceFrame = container.convert(flight.sourceFrameInWindow, from: nil)
            if coverTargetFrame.width > 0, sourceFrame.width > 0 {
                target.alpha = 0
                flight.sourceView?.alpha = 0
                flight.snapshot.transform = .identity
                flight.snapshot.frame = sourceFrame
                container.addSubview(flight.snapshot)
                coverSnapshot = flight.snapshot
            }
        }
        if coverSnapshot == nil { finishCoverFlight() }
        let shift = parallaxShift(for: width)
        // 共享转场：详情已按终态排版，现查首图目标组装飞行；不成立即
        // 降级纯视差（时长回 presentDuration）。源 frame 转容器坐标。
        // 候选 frame 是点按当下量的：验锁等异步间隔里列表滚过、原卡移位
        // 即降级，不从过期位置起飞。
        let freshSources = heroCandidates.filter { candidate in
            guard candidate.isStillValid(), let primary = candidate.hideViews.first?.view, primary.window != nil else { return false }
            let current = primary.convert(primary.bounds, to: nil)
            // 图片源 frame 即 thumb frame；其余元素 frame 与主视图一致，
            // 位置漂移超 1pt 即该元素过期降级，不从过期位置起飞。
            return abs(current.origin.x - candidate.frameInWindow.origin.x) <= 1
                && abs(current.origin.y - candidate.frameInWindow.origin.y) <= 1
        }
        var restFrames: [String: CGRect] = [:]
        for source in freshSources {
            restFrames[source.key] = container.convert(source.frameInWindow, from: nil)
        }
        let targets = heroTargetProvider?() ?? []
        let flight = bearyMakeSharedFlight(sources: freshSources, targets: targets, sourceRestFrames: restFrames, detailOrigin: toView.frame.origin, pageWidth: width)
        // 元数据不飞：卡片端提前淡出，详情端藏起待落位后逐项淡入上移。
        let metaSourceItems = BearyMetaTransition.sourceItems(freshSources)
        let metaTargetItems = metaSourceItems.isEmpty ? [] : BearyMetaTransition.targetItems(targets)
        BearyMetaTransition.prepareIn(metaTargetItems)
        BearyMetaTransition.fadeOut(metaSourceItems)
        let animateDuration = flight != nil ? BearyMotion.screen : BearyParallax.presentDuration
        // 顶栏玻璃圆原地 morph：克隆钉容器，页面在下面滑入；形变时长
        // 照抽帧 0.45s，页面先到、圆后落位，完成回调等两者都完。
        let topBarMorph = BearyTopBarMorph.make(fromItems: bearyTopBarMorphItems(of: transitionContext.viewController(forKey: .from)),
                                                toItems: bearyTopBarMorphItems(of: toVC), overlay: container)
        toView.transform = CGAffineTransform(translationX: width, y: 0)
        let (dim, _) = parallaxDimView(in: fromView)
        dim.alpha = 0
        flight?.begin(in: toView, at: 1)
        var pendingCompletions = topBarMorph == nil ? 1 : 2
        let finishPresent = {
            pendingCompletions -= 1
            guard pendingCompletions == 0 else { return }
            self.finishCoverFlight()
            flight?.cleanup()
            topBarMorph?.cleanup(landedOnTarget: !transitionContext.transitionWasCancelled)
            toView.transform = .identity
            toView.frame = transitionContext.finalFrame(for: toVC)
            if transitionContext.transitionWasCancelled {
                BearyMetaTransition.restore(metaSourceItems)
                BearyMetaTransition.restore(metaTargetItems)
            } else {
                // 卡片端在详情下方恢复终值（被盖住无跳变），详情元数据逐项入场。
                BearyMetaTransition.restore(metaSourceItems)
                BearyMetaTransition.playIn(metaTargetItems)
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
        topBarMorph?.animate(toProgress: 1, duration: BearyTopBarMorph.duration, completion: finishPresent)
        // 图飞／页滑／底页微暗同一动画块同一进度，不单独弹簧。
        UIView.animate(withDuration: animateDuration, delay: 0, options: .curveEaseOut, animations: {
            toView.transform = .identity
            fromView.transform = CGAffineTransform(translationX: -shift, y: 0)
            dim.alpha = BearyParallax.dimAlpha
            coverSnapshot?.frame = coverTargetFrame
            if let flight = flight {
                flight.apply(progress: 0)
            }
        }, completion: { _ in
            // 落点同帧换真图（先显真图再摘飞图）；取消同样恢复两端。
            // 终态归位在 finishPresent（等顶栏 morph 一并落位）。
            finishPresent()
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
        // 减动效：只淡出，不动位置、不加遮罩（交接飞行一并清理，不留藏图）。
        if UIAccessibility.isReduceMotionEnabled {
            handedFlight?.cleanup()
            handedTopBarMorph?.cleanup(landedOnTarget: false)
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
        // 共享转场：拖动交接的飞行直接接管；非手势退场在锚点恢复后、
        // 后页仍静止（transform 未恢复 startOffset）时现查源卡组装，
        // 原卡滚出屏／复用、详情不在顶部即降级纯视差。
        let flight: BearySharedHeroFlight?
        // 元数据不飞（拖动交接同口径）：详情端淡出，卡片端藏起待落位逐项淡入。
        var metaSourceItems: [BearyMetaTransition.Item] = []
        var metaTargetItems: [BearyMetaTransition.Item] = []
        if let handedFlight = handedFlight {
            flight = handedFlight
            metaSourceItems = BearyMetaTransition.sourceItems(heroSourceProvider?() ?? [])
            metaTargetItems = metaSourceItems.isEmpty ? [] : BearyMetaTransition.targetItems(heroTargetProvider?() ?? [])
        } else if let sources = heroSourceProvider?(), !sources.isEmpty {
            var restFrames: [String: CGRect] = [:]
            for source in sources {
                restFrames[source.key] = container.convert(source.frameInWindow, from: nil)
            }
            let targets = heroTargetProvider?() ?? []
            flight = bearyMakeSharedFlight(sources: sources, targets: targets, sourceRestFrames: restFrames, detailOrigin: CGPoint(x: fromView.frame.origin.x - fromView.transform.tx, y: fromView.frame.origin.y), pageWidth: width)
            flight?.begin(in: fromView, at: 0)
            metaSourceItems = BearyMetaTransition.sourceItems(sources)
            metaTargetItems = BearyMetaTransition.targetItems(targets)
        } else {
            flight = nil
        }
        BearyMetaTransition.prepareIn(metaSourceItems)
        BearyMetaTransition.fadeOut(metaTargetItems)
        let animateDuration: TimeInterval
        if let flight = flight {
            animateDuration = max(BearyParallax.dismissDuration, BearyMotion.screen * TimeInterval(1 - flight.progress))
        } else {
            animateDuration = BearyParallax.dismissDuration
        }
        // 顶栏玻璃圆原地 morph：拖动交接的克隆换挂容器续演；非手势退场
        // 现组装（此刻 toView 已归位，来源钮 frame 准），进度从目标态反读。
        let topBarMorph: BearyTopBarMorph?
        if let handed = handedTopBarMorph {
            handed.reparent(to: container)
            topBarMorph = handed
        } else if let made = BearyTopBarMorph.make(fromItems: bearyTopBarMorphItems(of: toVC),
                                                    toItems: bearyTopBarMorphItems(of: transitionContext.viewController(forKey: .from)),
                                                    overlay: container) {
            made.apply(progress: 1)
            topBarMorph = made
        } else {
            topBarMorph = nil
        }
        toView.transform = CGAffineTransform(translationX: startOffset, y: 0)
        let (dim, isNew) = parallaxDimView(in: toView)
        if isNew {
            dim.alpha = BearyParallax.dimAlpha
        }
        var pendingCompletions = topBarMorph == nil ? 1 : 2
        let finishDismiss = {
            pendingCompletions -= 1
            guard pendingCompletions == 0 else { return }
            flight?.cleanup()
            topBarMorph?.cleanup(landedOnTarget: transitionContext.transitionWasCancelled)
            if transitionContext.transitionWasCancelled {
                // 转场取消：详情仍在台上，详情元数据恢复终值、卡片端恢复原状。
                BearyMetaTransition.restore(metaTargetItems)
                BearyMetaTransition.restore(metaSourceItems)
                fromView.transform = .identity
                toView.transform = CGAffineTransform(translationX: -shift, y: 0)
                dim.alpha = BearyParallax.dimAlpha
            } else {
                dim.removeFromSuperview()
                // 详情已离场恢复其元数据终值防残留，卡片元数据逐项淡入上移。
                BearyMetaTransition.restore(metaTargetItems)
                BearyMetaTransition.playIn(metaSourceItems)
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
        // 返回形变同抽帧曲线（放大一下落位）；拖动交接按剩余进度折算时长。
        if let topBarMorph = topBarMorph {
            let morphDuration = BearyTopBarMorph.duration * TimeInterval(topBarMorph.progress)
            topBarMorph.animate(toProgress: 0, duration: max(morphDuration, BearyParallax.dismissDuration), completion: finishDismiss)
        }
        // 退场弹簧（视差 0.17s／共享 screen 档剩余进度，damping 0.8）：
        // 手势松手后从手指停下的位置接管，图飞／页滑／压暗退掉同一块。
        UIView.animate(withDuration: animateDuration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: 0, options: [], animations: {
            fromView.transform = CGAffineTransform(translationX: width, y: 0)
            toView.transform = .identity
            dim.alpha = 0
            flight?.apply(progress: 1)
        }, completion: { _ in
            // 落回源卡同帧换真图；转场取消同样恢复两端、不留藏图。
            // 收尾在 finishDismiss（等顶栏 morph 一并落位；取消时详情仍在
            // 台上，后页回 -shift 待命、遮罩回 0.045）。
            finishDismiss()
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
