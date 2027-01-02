import UIKit
import ObjectiveC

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
// 位置／标签／圆点）位置两端不同、不参与飞行，卡片端提前淡出、详情端与主体
// 同钟淡入上移（返回反向），免得穿过正文。，与视差共用同一进度、同一动画块：飞层钉
// 详情 view（本地 frame 在源位置换算坐标与目标 frame 间插值，详情 transform
// 同步滑动，合成视觉轨迹即源→目标直线）。小元素用快照、标题正文用源／
// 目标两份排版克隆，容器 frame 插值＋两份内容左上对齐交叉淡化，快照与
// 文字都不横向拉伸；图片单份飞图裁剪插值。逐元素降级：任一元素源／目标
// 不成立（滚出屏、复用、目标在折叠下方、比例不接近）只该元素随页滑入，
// 不拖累其他元素；上锁／占位整卡不飞（源／目标提供方总闸）。置顶行详情
// 无对应物，不硬造落点，随底页微暗。左滑返回同进度反向：拖动现算全部
// 飞层，取消飞回，过阈值交接退场。时长与纯视差同档 0.23s，减动效不飞。

final class BearyWeakViewBox {
    weak var view: UIView?
    private let onHide: ((BearyWeakViewBox) -> Void)?
    private var saved: (alpha: CGFloat, interaction: Bool)?
    init(_ view: UIView, onHide: ((BearyWeakViewBox) -> Void)? = nil) {
        self.view = view
        self.onHide = onHide
    }

    func willHide() {
        guard let view, let onHide, saved == nil else { return }
        saved = (view.alpha, view.isUserInteractionEnabled)
        onHide(self)
    }

    func didRestore() { saved = nil }

    func resetForRebinding() {
        guard let view, let saved else { return }
        view.layer.removeAnimation(forKey: "opacity")
        view.alpha = saved.alpha
        view.isUserInteractionEnabled = saved.interaction
        didRestore()
    }
}

/// The actual visible source sheet. Geometry only; the original binding
/// owns content visibility and no diary pixels are copied.
struct BearyPaperTransitionOrigin {
    let entryId: String
    let frameInWindow: CGRect
    let currentFrame: () -> CGRect?
    let matchesDetail: (Entry) -> Bool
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
    var paperOrigin: BearyPaperTransitionOrigin? = nil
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

    private(set) var elements: [Element]
    var progress: CGFloat = 0
    /// 认领代次：取消飞回未跑完又开拖认领时 +1，旧 completion 不清理。
    var generation = 0
    private var cleanedUp = false

    private var observers: [NSObjectProtocol] = []

    init(elements: [Element]) { self.elements = elements }

    // Own these observers on the flight itself: an animator can take over a
    // drag, and a stationary finger may never deliver another changed event.
    private func observeWithdrawal() {
        let events: [Notification.Name] = [
            UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
            UIScene.willDeactivateNotification, UIApplication.didBecomeActiveNotification,
            .bearyUserDidChange, BearyAPI.authEpochDidChange, // local-first: allow local invalidation only
            BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
            BearyDiaryLock.revealClearedNotification, .bearyPeoplePrivacySourcesDidChange,
            .bearyLocalEntriesDidChange, .bearySyncDidComplete,
            UIAccessibility.reduceMotionStatusDidChangeNotification
        ]
        observers = events.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.cleanup()
            }
        }
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func localFrame(_ element: Element, at progress: CGFloat) -> CGRect {
        let t = progress.clampedToUnit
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
        guard !cleanedUp else { return }
        guard !BearyAppLockManager.shared.isLocked,
              elements.allSatisfy({ $0.source.isStillValid() }) else {
            cleanup()
            return
        }
        let t = progress.clampedToUnit
        // 交叉淡化只走中段：两端定格纯源／纯目标排版，落地不跳变。
        let fade = ((t - 0.3) / 0.4).clampedToUnit
        for element in elements {
            element.container.frame = localFrame(element, at: t)
            if element.targetFly != nil {
                element.sourceFly.alpha = fade
                element.targetFly?.alpha = 1 - fade
                // 图片：源／目标飞层都补满容器交叉淡化
                // （两端填充方式／尺寸不同靠淡化过渡，不跳裁、不拉伸
                // 内容本身，contentMode 各跟源／目标槽走）。九宫格
                // 不进飞行（meta key grid 整组淡入淡出）。
                if element.source.image != nil {
                    element.sourceFly.frame = element.container.bounds
                    element.targetFly?.frame = element.container.bounds
                }
            } else {
                // 图片单份飞图：飞图须始终补满容器。begin 时飞图框定格在
                // 源尺寸，容器向目标尺寸插值时不跟，落地前图只占一角、
                // 落地换真图瞬间补满跳变。
                element.sourceFly.frame = element.container.bounds
            }
        }
    }

    /// 起飞：飞层挂详情 view 最上层、两端真元素同帧藏起（防双影）。
    func begin(in detailView: UIView, at progress: CGFloat) {
        guard !cleanedUp, observers.isEmpty else { return }
        guard UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
              elements.allSatisfy({ $0.source.isStillValid() }) else {
            cleanedUp = true
            elements.removeAll()
            return
        }
        observeWithdrawal()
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
            for box in element.source.hideViews {
                box.willHide()
                box.view?.alpha = 0
            }
            for box in element.target.hideViews { box.view?.alpha = 0 }
        }
        apply(progress: progress)
    }

    /// 落地／取消收尾：先同帧显真元素再摘飞层（防闪），源元素仅在原卡
    /// 仍是同一篇时恢复 alpha（已复用则不动新卡）。
    func cleanup() {
        guard !cleanedUp else { return }
        cleanedUp = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        // Retire only the snapshots. UIKit still owns cancellation, progress
        // and completion. A handed-off flight cannot create a second overlay.
        let retiring = elements
        elements.removeAll()
        for element in retiring {
            element.container.removeFromSuperview()
        }
        for element in retiring {
            for (index, box) in element.target.hideViews.enumerated() {
                box.view?.alpha = index < element.targetAlphas.count ? element.targetAlphas[index] : 1
            }
            if element.source.isStillValid() {
                for (index, box) in element.source.hideViews.enumerated() {
                    box.didRestore()
                    box.view?.alpha = index < element.sourceAlphas.count ? element.sourceAlphas[index] : 1
                }
            }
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
        // 图片不再按源／目标比例降级：源／目标两份飞层交叉淡化，
        // 横列单图 fill→fit、轮播 fit→fit 都平滑过渡（旧 15% 门
        // 让横列单图常不飞、硬切）。详情真图未到垫源图，目标飞层
        // 图未到同样垫源图，落地不空白。
        let targetFly = target.makeFlyView?()
        if source.key.hasPrefix("image") {
            if let targetImageView = target.primaryView as? UIImageView, targetImageView.image == nil, let image = source.image {
                targetImageView.image = image
            }
            if let targetFlyImageView = targetFly as? UIImageView, targetFlyImageView.image == nil, let image = source.image {
                targetFlyImageView.image = image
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
            targetFly: targetFly,
            sourceAlphas: source.hideViews.map { $0.view?.alpha ?? 1 },
            targetAlphas: target.hideViews.map { $0.view?.alpha ?? 1 }
        ))
    }
    return elements.isEmpty ? nil : BearySharedHeroFlight(elements: elements)
}

/// 元数据转场：地址／天气等元数据两端位置不同，不参与共享飞行。
/// 进详情卡片端约 100ms 淡出，详情端与主体同钟只淡入、不上移
/// （Li 2026-12-21 复合动效减一层：去元数据上移，只留淡入淡出；
/// 九宫格同走本路淡入兜底、不逐格飞）；返回反向。减动效不走本路径（动画器
/// 提前返回直达终值）。恢复幂等：取消／完成／复用都清 alpha/交互，
/// transform 只恢复捕获原值、本路径不再写位移。
enum BearyMetaTransition {
    /// 出发端淡出时长（约 100ms，三方共识定版，不走 normal 档）。
    private static let fadeOutDuration: TimeInterval = 0.1
    private static let metaKeys: Set<String> = ["time", "weather", "more", "quote", "location", "tags", "dots", "grid"]
    static func isMetaKey(_ key: String) -> Bool { metaKeys.contains(key) }

    struct Item {
        let box: BearyWeakViewBox
        var view: UIView? { box.view }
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
                items.append(Item(box: box, alpha: view.alpha, transform: view.transform, interaction: view.isUserInteractionEnabled, isStillValid: valid))
            }
        }
        // 逐项顺序按画面位置（上→下、左→右），不按捕获顺序乱跳。
        return items.sorted {
            let a = $0.view?.convert($0.view?.bounds ?? .zero, to: nil) ?? .zero
            let b = $1.view?.convert($1.view?.bounds ?? .zero, to: nil) ?? .zero
            return abs(a.minY - b.minY) > 1 ? a.minY < b.minY : a.minX < b.minX
        }
    }

    /// 出发端提前淡出（约 100ms，转场全程 0.23s 内先消失不穿越）。
    static func fadeOut(_ items: [Item]) {
        for item in items where item.isStillValid() {
            item.box.willHide()
            item.view?.isUserInteractionEnabled = false
            UIView.animate(withDuration: fadeOutDuration, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
                item.view?.alpha = 0
            })
        }
    }
    /// 到达端预备：只藏起（alpha 0），不下移；主体动画块内
    /// applyIn 同钟只淡入（去上移，复合动效减一层）。
    static func prepareIn(_ items: [Item]) {
        for item in items where item.isStillValid() {
            guard let view = item.view else { continue }
            item.box.willHide()
            view.layer.removeAllAnimations()
            view.alpha = 0
            view.isUserInteractionEnabled = false
        }
    }
    /// 与主体同钟淡入：调用方在主体动画块内调，元数据 alpha
    /// 随主体同一时长同一曲线插值，不再落位后延迟逐项错峰。
    static func applyIn(_ items: [Item]) {
        for item in items where item.isStillValid() {
            item.view?.alpha = item.alpha
            item.view?.transform = item.transform
        }
    }
    /// 落位即恢复交互（主体动画 completion 内、completeTransition 前调）。
    static func finishIn(_ items: [Item]) {
        for item in items where item.isStillValid() {
            guard let view = item.view else { continue }
            view.alpha = item.alpha
            view.transform = item.transform
            view.isUserInteractionEnabled = item.interaction
            item.box.didRestore()
        }
    }
    /// 幂等恢复终值（源端已复用则不动新卡）。
    static func restore(_ items: [Item]) {
        for item in items where item.isStillValid() {
            guard let view = item.view else { continue }
            item.box.didRestore()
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

    /// 本次拖动的基线偏移：.began 时呈现层实际偏移（复位弹簧未跑完
    /// 又开拖时模型值已是 0、画面还在半路）。后续 .changed/.ended 的
    /// 有效偏移＝基线＋手指位移，抓取不跳回 0 再跟手。
    private var dragBaselineOffset: CGFloat = 0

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
    /// 冻结底层（负一屏进设置编排）：进场／返回／边缘拖动／复位
    /// 全程底层不加视差位移与压暗，画面上只有前页一段运动。只给
    /// 设置页从抽屉进时置真，其余页恒假、行为不变。
    var freezeUnderlying = false
    /// A system sheet owns its presentation hierarchy; never move its live root.
    weak var sheetHierarchyHost: UIViewController?
    private var paperWasPresented = false
    var paperCardRoute = false
    private var paperGestureRejected = false

    /// 底层视差位移（冻结时 0）。
    private func underlyingShift(for width: CGFloat) -> CGFloat {
        (freezeUnderlying || paperWasPresented) ? 0 : parallaxShift(for: width)
    }

    /// 底层压暗终值（冻结时 0）。
    private var underlyingDimAlpha: CGFloat {
        (freezeUnderlying || paperWasPresented) ? 0 : BearyParallax.dimAlpha
    }

    var onEdgeSwipeCompleted: (() -> Bool)?

    /// 详情只读返回：来源列表第一次被露出前预恢复锚点（不消费上下文）——
    /// 边缘拖动 .began 插底层画面时、正式退场动画起播前各调一次；只把来源
    /// 列表放回打开时的视口位置，正式的消费型恢复仍由 viewDidDisappear 的
    /// onDismissed 走（已在原位时 ±1pt 守卫直接不动，不产生二次跳变）。
    /// 未设置时（编辑器／私信等其他页）什么都不做。
    var onSourceViewWillReveal: (() -> Void)?

    /// 详情顶栏日期标题绑打开进度（2026-12-20 Li 定 B 幅度 10pt、
    /// 升起配下沉）：参数为关闭进度（0 落位→1 关闭）。进／退场在
    /// 动画器同块设终值（与整页同曲线同钟、与共享元素同到达），
    /// 拖动 .changed 直写当前进度，取消复位弹簧块内设落位终值。
    /// 无条件调用、不依赖共享飞行（深链／非时间线来源同样绑）；
    /// 未设置时（其他页）什么都不做。减动效终态由详情侧收口。
    var onApplyTitleProgress: ((CGFloat) -> Void)?
    /// 复位弹簧未跑完又开拖时先冻结标题呈现值再摘动画，防闪现；
    /// 与 onApplyTitleProgress 成对设置（仅详情）。
    var onFreezeTitleProgress: (() -> Void)?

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
    /// 手势松手确认退场时记下的进度与松手速度，正式退场动画器消费一次：
    /// 退场弹簧按剩余距离折算时长、带松手速度接管，不与按钮退场同曲线。
    private var pendingGestureDismiss: (progress: CGFloat, velocity: CGFloat)?

    // Asynchronous draft rejection must retire the accepted swipe as well.
    func cancelPendingEditorExit(_ editor: UIViewController) {
        guard presentedVC === editor, pendingGestureDismiss != nil else { return }
        pendingGestureDismiss = nil
        if let view = editor.viewIfLoaded {
            resetCompletionFollow(view: view)
        }
        removePreparedUnderlyingViewAfterReset()
    }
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
        paperWasPresented = false
        return BearyParallaxAnimator(isPresenting: true, heroCandidates: sharedHeroCandidates, heroTargetProvider: sharedHeroTargetProvider, coverFlight: coverFlight, onApplyTitleProgress: onApplyTitleProgress, freezeUnderlying: freezeUnderlying, paperCardRoute: paperCardRoute, onPaperPresented: { [weak self] in self?.paperWasPresented = true }, sheetHierarchyHost: sheetHierarchyHost)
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
        let gesture = pendingGestureDismiss
        pendingGestureDismiss = nil
        return BearyParallaxAnimator(isPresenting: false, onDismissWillStart: onSourceViewWillReveal, heroSourceProvider: sharedHeroSourceProvider, heroTargetProvider: sharedHeroTargetProvider, handedFlight: flight, gestureDismiss: gesture, onApplyTitleProgress: onApplyTitleProgress, freezeUnderlying: freezeUnderlying || paperWasPresented, allowsPaperReturn: paperWasPresented, paperCardRoute: paperCardRoute, originalPaper: sharedHeroCandidates.compactMap { $0.paperOrigin }.first, sheetHierarchyHost: sheetHierarchyHost)
    }

    func interactionControllerForDismissal(using animator: UIViewControllerAnimatedTransitioning) -> UIViewControllerInteractiveTransitioning? {
        return interaction
    }

    // MARK: - R14 P2-13：返回目标底层画面

    /// 拖动开始即把返回目标页提前放进底层：presenting 方的 view 插到
    /// presented view 下方。上一轮复位弹簧未跑完就又开拖时（0.23s 窗口内）：
    /// 底层画面若还在（延迟清理未到），直接认领、不重复插，代次往前推，
    /// 让旧的延迟清理失效——否则旧清理会在新拖进行中把底层画面撤掉，
    /// 拖动露窗口底；若已撤掉，先把视图归位再插（新一拖取代未跑完的
    /// 复位弹簧），不再按旧口径跳过。
    /// 提前插入会触发 presenting 方的 appearance 回调，与正式退场时同一
    /// 套回调（feed 只做本地复位、chrome 的启动 veil 与引导均有已播／已见
    /// 守卫），只是时机从退场提前到开拖，不引入新副作用。
    private func prepareUnderlyingView(for presented: UIViewController) {
        guard sheetHierarchyHost == nil else { return }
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
        // 新一拖取代未跑完的复位弹簧：presented 的呈现偏移已由
        // captureDragBaseline 定格为基线，不归位（归位即跳变）。
        // 后页带着 present 残留的 -shift；先归位再定帧，否则
        // frame 会把 -shift 吃掉（中心被顶出去，视觉上回到 0）。
        // 减动效同样归位：残留 transform 下定帧未定义。
        underlying.transform = .identity
        // 定帧用 presented 的静止框：其 frame 已含基线偏移
        // （captureDragBaseline 写回的 transform.tx），照抄会让
        // 底层重插入时多偏一个基线（上一轮底层已被延迟清理撤掉、
        // 复位弹簧还没停稳的窄窗口）；减掉 tx 回静止位，视差再由
        // 下方 -shift 与 syncParallaxToBaseline 按基线进度叠加。
        var restFrame = presented.view.frame
        restFrame.origin.x -= presented.view.transform.tx
        underlying.frame = restFrame
        superview.insertSubview(underlying, belowSubview: presented.view)
        if !UIAccessibility.isReduceMotionEnabled {
            // 后页静止态即 -shift（进页结束时的位置），遮罩 0.045 待命；
            // .changed 再按手指进度现算归位。
            underlying.transform = CGAffineTransform(translationX: -underlyingShift(for: superview.bounds.width), y: 0)
            parallaxDimView(in: underlying).view.alpha = underlyingDimAlpha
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
        // 延迟与复位动画同长（视差复位弹簧 0.23s）；减动效时复位是瞬时的，延迟取 0。
        let delay = UIAccessibility.isReduceMotionEnabled ? 0 : BearyParallax.duration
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
        if pan.state == .began { paperGestureRejected = view.layer.mask?.name == "beary.detail.paperClip" }
        if paperGestureRejected {
            if pan.state == .ended || pan.state == .failed || pan.state == .cancelled { paperGestureRejected = false }
            return
        }
        // P1-6（2026-12-20 iPad 分栏审计）：本控制器只接全屏 modal
        // （见文件头）。两栏右栏内嵌的详情／编辑器是容器 child、
        // presentingViewController 为 nil，其左缘手势与容器负一屏
        // 抽屉手势同触摸双开：抽屉 applyChromeContentTransforms
        // 给全部 child 写 transform、本手势 .changed 又直写同一
        // view.transform，两边互相盖。最小根本改法是内嵌态根本
        // 不启动本手势（全状态早退，连复位都不写 transform），
        // 抽屉成为唯一写者；右栏关闭走返回／取消钮的
        // onCloseRequest。同一实例升 modal 后 presenting 非 nil，
        // 左滑返回自动恢复；iPhone／单栏恒为 modal，不受影响。
        guard presented.presentingViewController != nil else { return }
        let width = view.bounds.width
        guard width > 0 else { return }
        // 130 扫 bug：translation/velocity 必须在不动的坐标系里量。
        // 之前取在被拖动的 view 自身坐标系里：view 一右移，它的坐标系跟着走，
        // 量到的位移只有手指位移的一半（页面比手慢一半、35% 阈值实际要拖 70% 宽、
        // 800pt/s 甩速实际要 1600pt/s）。底 sheet 同款量在 container 里。
        // 呈现容器的 superview 是不动的，取它；取不到时退回 view（旧口径）。
        let referenceView = view.superview ?? view
        let translationX = pan.translation(in: referenceView).x
        // .began 时尚无本次基线（progress 不用）；其余状态有效偏移含基线。
        let effectiveOffset = pan.state == .began ? translationX : dragBaselineOffset + translationX
        let progress = (effectiveOffset / width).clampedToUnit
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
                captureDragBaseline(view: view, width: width)
                freezeTitleAtBaseline(width: width)
                // R14 P2-13：拖动开始即准备好返回目标的底层画面，不等正式退场。
                prepareUnderlyingView(for: presented)
                syncParallaxToBaseline(width: width)
                return
            }
            completionMode = false
            interaction = nil
            captureDragBaseline(view: view, width: width)
            freezeTitleAtBaseline(width: width)
            // 1:1 跟手改版：不再启动交互式过渡（弹簧曲线会让页面比手快）；
            // R14 P2-13：拖动开始即准备好返回目标的底层画面，不等正式退场。
            // .changed 直接按基线＋手指位移改视图 transform，松手过阈值再走正常 dismiss。
            prepareUnderlyingView(for: presented)
            syncParallaxToBaseline(width: width)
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
            view.transform = CGAffineTransform(translationX: max(effectiveOffset, 0), y: 0)
            // 视差：后页按同一进度归位（-shift → 0）、遮罩同步淡出
            // （0.045 → 0）；前页 1:1 跟手指，后页速度约前页的九分之一。
            if !UIAccessibility.isReduceMotionEnabled, underlyingViewPrepared, let underlying = preparedUnderlyingView {
                let shift = underlyingShift(for: width)
                underlying.transform = CGAffineTransform(translationX: -shift * (1 - progress), y: 0)
                parallaxDimView(in: underlying).view.alpha = underlyingDimAlpha * (1 - progress)
            }
            // 共享转场：飞图与页滑／压暗同一 progress 现算（钉在详情页上，
            // 本地 frame 向源位置插值，视觉随页面 transform 一起右移）。
            activeFlight?.apply(progress: progress)
            // 标题绑同一进度：手指一动即下沉渐隐，1:1 跟手。
            onApplyTitleProgress?(progress)
        case .cancelled, .failed:
            // U24：.failed 与 .cancelled 同处理——视图滑回原位＋撤底层画面，不留悬空态。
            // 共享飞行中取消：页／图／后页／压暗同一弹簧块原路飞回。
            if activeFlight != nil {
                resetSharedFlight(view: view, width: width, initialSpringVelocity: 0)
            } else {
                resetCompletionFollow(view: view)
                resetParallaxUnderlying(width: width)
            }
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
            // 松手帧与画面对齐：有效偏移（含基线）写回模型，退场／复位
            // 弹簧从手指实际停处接管，不从旧模型值起播。
            view.transform = CGAffineTransform(translationX: max(effectiveOffset, 0), y: 0)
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
                    pendingGestureDismiss = (progress: progress, velocity: velocity)
                    let proceeding = onEdgeSwipeCompleted?() ?? false
                    if !proceeding {
                        pendingGestureDismiss = nil
                        // 被拒滑回：松手速度归一化后传弹簧初速度，快甩带 momentum、
                        // 慢拖近 0（与底 sheet／灯箱复位同口径）。
                        resetCompletionFollow(view: view, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                        // R14 P2-13：被拒滑回后撤提前插入的底层画面。
                        removePreparedUnderlyingViewAfterReset()
                    }
                } else {
                    // 1:1 跟手改版：松手过阈值走正常 dismiss，退场弹簧动画从手指
                    // 停下的位置接管；提前插入的底层画面按 R14 交接口径由 animator 接管。
                    BearySoundPlayer.suppressNavigationSounds()
                    pendingGestureDismiss = (progress: progress, velocity: velocity)
                    presented.dismiss(animated: BearyMotion.animated(true))
                }
            } else if activeFlight != nil {
                    // 未过阈值：共享飞行原路飞回，页／图／后页／压暗同一弹簧块。
                resetSharedFlight(view: view, width: width, initialSpringVelocity: BearySheetDrag.restoreSpringVelocity(velocity: velocity, offset: view.transform.tx))
                removePreparedUnderlyingViewAfterReset()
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

    /// .began 定格基线：停复位动画、呈现偏移写回模型，后续跟手叠加。
    private func captureDragBaseline(view: UIView, width: CGFloat) {
        let presentedTx = view.layer.presentation()?.transform.m41 ?? view.transform.tx
        dragBaselineOffset = min(max(presentedTx, 0), width)
        view.layer.removeAllAnimations()
        view.transform = CGAffineTransform(translationX: dragBaselineOffset, y: 0)
    }

    /// 开拖定基线时同步标题：先冻结呈现值摘动画，再按基线进度直写，
    /// 复位弹簧未跑完重拖不闪现、不跳回落位。
    private func freezeTitleAtBaseline(width: CGFloat) {
        guard onApplyTitleProgress != nil else { return }
        onFreezeTitleProgress?()
        onApplyTitleProgress?((dragBaselineOffset / width).clampedToUnit)
    }

    /// 后页视差／遮罩同步到基线进度（停其复位动画，不与跟手打架）。
    private func syncParallaxToBaseline(width: CGFloat) {
        guard !UIAccessibility.isReduceMotionEnabled,
              underlyingViewPrepared, let underlying = preparedUnderlyingView else { return }
        let progress = (dragBaselineOffset / width).clampedToUnit
        let shift = underlyingShift(for: width)
        underlying.layer.removeAllAnimations()
        underlying.transform = CGAffineTransform(translationX: -shift * (1 - progress), y: 0)
        let dim = parallaxDimView(in: underlying).view
        dim.layer.removeAllAnimations()
        dim.alpha = underlyingDimAlpha * (1 - progress)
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
            flight.apply(progress: (dragBaselineOffset / width).clampedToUnit)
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
        flight.begin(in: presented.view, at: (dragBaselineOffset / width).clampedToUnit)
    }

    /// 取消／未过阈值：页／飞图／后页／压暗同一弹簧块原路飞回，跑完同帧
    /// 换回真图。时长按已拖进度折算、不短于视差退场档；新一拖认领了同一
    /// 飞行时旧 completion 不清理（activeFlight 已不是它或已被认领续飞）。
    private func resetSharedFlight(view: UIView, width: CGFloat, initialSpringVelocity: CGFloat) {
        guard let flight = activeFlight else { return }
        let generation = flight.generation
        let duration = BearyParallax.duration
        let shift = underlyingShift(for: width)
        let underlying = underlyingViewPrepared ? preparedUnderlyingView : nil
        UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: initialSpringVelocity, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            view.transform = .identity
            flight.apply(progress: 0)
            // 标题随同一弹簧升回落位，不残留半透明。
            self.onApplyTitleProgress?(0)
            if let underlying = underlying {
                underlying.transform = CGAffineTransform(translationX: -shift, y: 0)
                parallaxDimView(in: underlying).view.alpha = self.underlyingDimAlpha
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
        let shift = underlyingShift(for: width)
        UIView.animate(withDuration: BearyParallax.duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: 0, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            underlying.transform = CGAffineTransform(translationX: -shift, y: 0)
            parallaxDimView(in: underlying).view.alpha = self.underlyingDimAlpha
        })
    }

    /// 完成模式跟手取消／被拒：视图滑回原位（视差复位弹簧 0.23s／
    /// damping 0.8，与同文件退场动画同档；快甩松手把手势结束速度归一化后
    /// 传 initialSpringVelocity，慢拖为 0；减动效时瞬时归位）。
    /// 取消／失败无有效松手速度，调用方不传（默认 0）。
    private func resetCompletionFollow(view: UIView, initialSpringVelocity: CGFloat = 0) {
        // 不以 view.transform 是否 identity 早退：复位弹簧途中模型值已是
        // identity、画面还在半路，此时重拖后取消标题仍须随弹簧升回
        // 落位，早退会卡半透明。identity 时动画块本身无视觉副作用。
        UIView.animate(withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : BearyParallax.duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: initialSpringVelocity, options: [.beginFromCurrentState, .allowUserInteraction], animations: {
            view.transform = .identity
            self.onApplyTitleProgress?(0)
        })
    }
}


/// 全页视差过渡常量（Threads 实测，2026-11-30；2026-11-30 22:27 Li 定
/// 所有页都这样改）：进页约 0.23s；后页整程约屏宽 11%（约 44pt）；
/// 后页变暗约 4.5%（0.04–0.05）。
/// 2026-12-07 Li 再定：进／退场加快约三分之一（进页 0.35s→0.23s、
/// 退场 0.26s→0.17s、弹簧阻尼 0.7→0.8），右滑返回阈值 0.5→0.3；
/// 位移与变暗口径不动。
/// 2026-12-17 Li 再定：进出速度统一——进退同为 0.23s，按钮退场走进场
/// easeOut 的时间反向 easeIn（同为一进一出的镜像手感）；手势松手退场
/// 保留弹簧带松手速度接管，时长按剩余距离折算。复位弹簧同档 0.23s。
private enum BearyParallax {
    static let paperDuration: TimeInterval = 0.41
    static let paperHalfDuration: TimeInterval = paperDuration / 2
    /// 进／退场统一时长（进页 0.23s 不动，退场 0.17s→0.23s 对齐）。
    static let duration: TimeInterval = 0.23
    /// 手势退场按剩余距离折算的时长下限，防拖满松手被下限拉长爬行。
    static let minGestureDuration: TimeInterval = 0.05
    /// 退场与复位弹簧阻尼（2026-12-07 由 0.7 改 0.8，收得更干脆、少晃）。
    static let springDamping: CGFloat = 0.8
    /// 右滑返回慢拖完成阈值（占屏宽比例；2026-12-07 由 0.5 改 0.3，滑约三成即返回）。
    static let dismissThreshold: CGFloat = 0.3
    /// 轻甩完成／向左甩回取消的速度门槛（pt/s；2026-12-13 Li 定根据甩速判断）。
    static let flickVelocity: CGFloat = 500
    /// 轻甩完成还须已拖出的最小进度（占屏宽比例，约 40pt，防蹭边误关）。
    /// 判定式：committed = progress > dismissThreshold(0.3)
    ///   || (velocity > flickVelocity(500) && progress > flickMinProgress(0.10))；
    /// 向左甩 velocity < -500 直接取消。本值只管甩速路径，慢拖阈值不变。
    static let flickMinProgress: CGFloat = 0.10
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
        existing.isUserInteractionEnabled = false
        existing.isAccessibilityElement = false
        return (existing, false)
    }
    let dim = BearyParallaxDimView(frame: backView.bounds)
    dim.isUserInteractionEnabled = false
    dim.isAccessibilityElement = false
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
    /// 手势松手确认退场的进度与松手速度（按钮退场为 nil，走镜像曲线）。
    private let gestureDismiss: (progress: CGFloat, velocity: CGFloat)?
    /// 详情标题绑打开进度（关闭进度 0 落位→1 关闭）；仅详情设置，
    /// 进场块内设 0、退场块内设 1，与整页同曲线同钟。其他页为 nil。
    private let onApplyTitleProgress: ((CGFloat) -> Void)?
    /// 冻结底层（负一屏进设置）：视差位移与压暗全程为 0，只动前页。
    private let freezeUnderlying: Bool
    private let allowsPaperReturn: Bool
    private let paperCardRoute: Bool
    private let originalPaper: BearyPaperTransitionOrigin?
    private let onPaperPresented: (() -> Void)?
    private weak var sheetHierarchyHost: UIViewController?

    init(isPresenting: Bool, onDismissWillStart: (() -> Void)? = nil, heroCandidates: [BearySharedHeroSource] = [], heroSourceProvider: (() -> [BearySharedHeroSource])? = nil, heroTargetProvider: (() -> [BearySharedHeroTarget])? = nil, handedFlight: BearySharedHeroFlight? = nil, coverFlight: BearyBookCoverFlight? = nil, gestureDismiss: (progress: CGFloat, velocity: CGFloat)? = nil, onApplyTitleProgress: ((CGFloat) -> Void)? = nil, freezeUnderlying: Bool = false, allowsPaperReturn: Bool = false, paperCardRoute: Bool = false, originalPaper: BearyPaperTransitionOrigin? = nil, onPaperPresented: (() -> Void)? = nil, sheetHierarchyHost: UIViewController? = nil) {
        self.sheetHierarchyHost = sheetHierarchyHost
        self.isPresenting = isPresenting
        self.onDismissWillStart = onDismissWillStart
        // 封面飞入与全元素飞入同场互斥：封面载荷在场时 hero 候选作废，
        // 防 container 快照盖住 toView 内 hero 元素双份收尾。
        self.heroCandidates = coverFlight == nil ? heroCandidates : []
        self.heroSourceProvider = heroSourceProvider
        self.heroTargetProvider = heroTargetProvider
        self.handedFlight = handedFlight
        self.coverFlight = coverFlight
        self.gestureDismiss = gestureDismiss
        self.onApplyTitleProgress = onApplyTitleProgress
        self.freezeUnderlying = freezeUnderlying
        self.allowsPaperReturn = allowsPaperReturn
        self.paperCardRoute = paperCardRoute
        self.originalPaper = originalPaper
        self.onPaperPresented = onPaperPresented
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        if UIAccessibility.isReduceMotionEnabled { return 0 }
        if handedFlight == nil, gestureDismiss == nil,
           (paperCardRoute || (isPresenting ? heroCandidates.contains(where: { $0.paperOrigin != nil }) : allowsPaperReturn)) { return BearyParallax.paperDuration }
        // 共享模式与纯视差同走统一档（0.23s，总时长压回 0.3s 内，
        // 元数据同钟淡入不另加错峰）；手势交接按剩余进度折算
        //（下限 0.05s，防拖满松手时长被下限拉长爬行）。
        if let flight = handedFlight {
            return max(BearyParallax.minGestureDuration, BearyParallax.duration * TimeInterval(1 - flight.progress))
        }
        if !isPresenting, let gesture = gestureDismiss {
            return max(BearyParallax.minGestureDuration, BearyParallax.duration * TimeInterval(1 - gesture.progress))
        }
        return BearyParallax.duration
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        if sheetHierarchyHost != nil {
            animateSheetChild(using: transitionContext)
            return
        }
        if isPresenting {
            animatePresent(using: transitionContext)
        } else {
            animateDismiss(using: transitionContext)
        }
    }

    /// The .overFullScreen child retains the system sheet underneath. The
    /// system owns that sheet; only animate the foreground transition view.
    private func animateSheetChild(using context: UIViewControllerContextTransitioning) {
        let container = context.containerView
        let width = container.bounds.width
        let duration = transitionDuration(using: context)
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        if isPresenting {
            guard let child = context.viewController(forKey: .to),
                  let childView = context.view(forKey: .to) else {
                context.completeTransition(false)
                return
            }
            container.addSubview(childView)
            childView.transform = .identity
            childView.frame = context.finalFrame(for: child)
            childView.layoutIfNeeded()
            if reduceMotion {
                childView.alpha = 0
            } else {
                childView.transform = CGAffineTransform(translationX: width, y: 0)
            }
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseOut, animations: {
                childView.alpha = 1
                childView.transform = .identity
            }, completion: { _ in
                childView.alpha = 1
                childView.transform = .identity
                context.completeTransition(!context.transitionWasCancelled)
            })
            return
        }
        guard let childView = context.view(forKey: .from) else {
            context.completeTransition(false)
            return
        }
        let animations = {
            if reduceMotion {
                childView.alpha = 0
            } else {
                childView.transform = CGAffineTransform(translationX: width, y: 0)
            }
        }
        let completion: (Bool) -> Void = { _ in
            if context.transitionWasCancelled {
                childView.alpha = 1
                childView.transform = .identity
            }
            context.completeTransition(!context.transitionWasCancelled)
        }
        if !reduceMotion, let gesture = gestureDismiss {
            let remaining = max(width - childView.transform.tx, 1)
            let springVelocity = min(max(gesture.velocity / remaining, 0), 2)
            UIView.animate(withDuration: duration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping,
                           initialSpringVelocity: springVelocity, options: [], animations: animations, completion: completion)
        } else {
            UIView.animate(withDuration: duration, delay: 0, options: .curveEaseIn, animations: animations, completion: completion)
        }
    }

    // Detail-R2: the real detail surface expands from the measured source paper.
    // The existing hero flight is reused with pageWidth=0, so its local
    // coordinates become world-aligned. There is no second horizontal motion.
    private func animatePaper(using context: UIViewControllerContextTransitioning, root: UIView,
                              sources: [BearySharedHeroSource], targets: [BearySharedHeroTarget],
                              opening: Bool, duration: TimeInterval = BearyParallax.paperDuration,
                              paperOrigin: BearyPaperTransitionOrigin? = nil) -> Bool {
        guard !context.isInteractive, coverFlight == nil, handedFlight == nil, gestureDismiss == nil,
              !UIAccessibility.isReduceMotionEnabled, !UIAccessibility.isVoiceOverRunning,
              UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked,
              root.transform.isIdentity, root.layer.mask == nil, root.bounds.origin == .zero,
              root.window != nil, root.traitCollection.userInterfaceIdiom == .phone,
              !root.traitCollection.preferredContentSizeCategory.isAccessibilityCategory,
              let origin = paperOrigin ?? sources.compactMap({ $0.paperOrigin }).first,
              let current = origin.currentFrame(), Self.samePaperRect(current, origin.frameInWindow),
              let detail = context.viewController(forKey: opening ? .to : .from) as? BearyDetailViewController,
              let id = detail.entry.id, id == origin.entryId, origin.matchesDetail(detail.entry),
              detail.entry.isContentExposable, !detail.entry.isFaceLocked,
              !detail.entry.isArchived, detail.entry.placeholder != true,
              sources.allSatisfy({ $0.entryId == id && $0.isStillValid() }) else {
            #if DEBUG
            NSLog("[PaperTransition] admission-precondition")
            #endif
            return false
        }
        let revision = detail.entry.updatedAt
        let paper = root.convert(current, from: nil)
        let full = root.bounds
        guard paper.width > 1, paper.height > 1, full.insetBy(dx: -1, dy: -1).contains(paper) else {
            #if DEBUG
            NSLog("[PaperTransition] invalid-paper-geometry")
            #endif
            return false
        }
        var paperSources = sources
        var paperTargets = targets
        func visibleMark(_ view: UIView) -> Bool {
            guard view.window === root.window, !view.bounds.isEmpty else { return false }
            var node: UIView? = view
            while let item = node {
                guard !item.isHidden, item.alpha > 0 else { return false }
                if item.clipsToBounds, !item.bounds.contains(view.convert(view.bounds, to: item)) { return false }
                node = item.superview
            }
            return true
        }
        func weatherImage(_ icon: UIImageView, artwork: String) -> UIImage? {
            guard visibleMark(icon) else { return nil }
            let overlays = icon.subviews.compactMap { $0 as? BearyEmoteView }
            if let overlay = overlays.first {
                guard overlays.count == 1, visibleMark(overlay),
                      overlay.emoteKey == BearyText.weatherLottieKey(for: artwork) else { return nil }
                return overlay.fallbackImageOverride
            }
            return icon.image
        }
        for key in ["time", "weather"] {
            guard let source = sources.first(where: { $0.key == key }),
                  let sourceOrigin = source.paperOrigin, sourceOrigin.matchesDetail(detail.entry),
                  let rect = sourceOrigin.currentFrame(), Self.samePaperRect(rect, current),
                  let target = targets.first(where: { $0.key == key }),
                  let original = source.hideViews.first?.view else { continue }
            var ancestor: UIView? = original
            while let view = ancestor, !(view is BearyTimelineCell) { ancestor = view.superview }
            guard let cell = ancestor as? BearyTimelineCell,
                  let box = cell.paperMarkBox(source, matching: detail.entry),
                  let mark = box.view, visibleMark(mark) else { continue }
            let from = mark.convert(mark.bounds, to: nil)
            guard current.contains(from) else { continue }
            let destination: UIView
            let sourceCopy: UIView
            let targetCopy: UIView
            var image: UIImage?
            if key == "time" {
                guard target.primaryView === detail.readingTime,
                      let clock = mark as? UILabel, let text = clock.text, !text.isEmpty,
                      text == detail.readingTime.text else { continue }
                destination = detail.readingTime
                sourceCopy = bearySharedLabelClone(of: clock)
                targetCopy = bearySharedLabelClone(of: detail.readingTime)
            } else {
                guard target.primaryView === detail.weatherGroup,
                      let icon = mark as? UIImageView, let weather = detail.entry.weather,
                      weather.nonBlank == weather, BearyText.isValidWeatherKey(weather),
                      detail.weatherImageView.isDescendant(of: detail.weatherWrapLabel),
                      detail.weatherWrapLabel.isDescendant(of: detail.weatherGroup) else { continue }
                let artwork = BearyText.weatherArtwork(weather, createdAt: detail.entry.createdAt, timeZone: detail.entry.diaryTimeZone)
                guard let first = weatherImage(icon, artwork: artwork),
                      let last = weatherImage(detail.weatherImageView, artwork: artwork) else { continue }
                let a = UIImageView(image: first)
                a.contentMode = icon.contentMode
                a.tintColor = icon.tintColor
                let b = UIImageView(image: last)
                b.contentMode = detail.weatherImageView.contentMode
                b.tintColor = detail.weatherImageView.tintColor
                destination = detail.weatherWrapLabel
                sourceCopy = a
                targetCopy = b
                image = first
            }
            guard visibleMark(destination) else { continue }
            let to = destination.convert(destination.bounds, to: root)
            guard full.inset(by: root.safeAreaInsets).contains(to) else { continue }
            let flightKey = "paper." + key
            paperSources.append(BearySharedHeroSource(key: flightKey, entryId: id,
                frameInWindow: from, hideViews: [box], makeFlyView: { sourceCopy },
                isStillValid: source.isStillValid, image: image, paperOrigin: sourceOrigin))
            paperTargets.append(BearySharedHeroTarget(key: flightKey, frameInDetailView: to,
                hideViews: [BearyWeakViewBox(destination)], makeFlyView: { targetCopy }))
        }
        var frames: [String: CGRect] = [:]
        for source in paperSources { frames[source.key] = context.containerView.convert(source.frameInWindow, from: nil) }
        let rootOrigin = root.convert(CGPoint.zero, to: context.containerView)
        let flight = bearyMakeSharedFlight(sources: paperSources, targets: paperTargets,
              sourceRestFrames: frames, detailOrigin: rootOrigin, pageWidth: 0)
        // A real, current paper can expand even if its title/body/photo has no
        // matching eligible element. The geometry is authoritative; no
        // synthetic source or stale snapshot is added.
        if let flight {
            flight.begin(in: root, at: opening ? 1 : 0)
            guard !flight.elements.isEmpty else { return false }
        }
        guard sources.allSatisfy({ $0.isStillValid() }),
              let latest = origin.currentFrame(), Self.samePaperRect(latest, current) else {
            flight?.cleanup()
            return false
        }
        // This is a mask on the actual destination, not a snapshot/overlay of
        // journal contents. Title/body remain the existing native label heroes.
        let mask = CAShapeLayer()
        mask.name = "beary.detail.paperClip"
        mask.frame = full
        root.layer.mask = mask
        let flying = Set(flight?.elements.map { $0.source.key } ?? [])
        let fading = targets.compactMap { target -> BearySharedHeroTarget? in
            if target.key == "time", flying.contains("paper.time") { return nil }
            if target.key == "weather", flying.contains("paper.weather") {
                return BearySharedHeroTarget(key: target.key, frameInDetailView: target.frameInDetailView,
                    hideViews: [BearyWeakViewBox(detail.weatherNameLabel), BearyWeakViewBox(detail.weatherTempLabel)])
            }
            return target
        }
        let targetMeta = BearyMetaTransition.targetItems(fading)
        if opening { BearyMetaTransition.prepareIn(targetMeta) }
        let draw: (CGFloat) -> Void = { [weak root, weak flight] p in
            guard let root, root.layer.mask === mask else { return }
            let r = CGRect(x: full.minX + (paper.minX - full.minX) * p,
                           y: full.minY + (paper.minY - full.minY) * p,
                           width: full.width + (paper.width - full.width) * p,
                           height: full.height + (paper.height - full.height) * p)
            mask.path = UIBezierPath(roundedRect: r, cornerRadius: BearyCorners.small * p).cgPath
            flight?.apply(progress: p)
            for item in targetMeta where item.isStillValid() {
                item.view?.alpha = item.alpha * max(0, 1 - 2 * p)
            }
            self.onApplyTitleProgress?(p)
        }
        let finish: (Bool) -> Void = { completedPaper in
            let complete = !context.transitionWasCancelled
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                // The contracted detail is leaving the container. Hide its
                // actual surface before dropping the clip, so the full page
                // cannot flash for a frame even on an early abort.
                if !opening && complete { root.alpha = 0 }
                flight?.cleanup()
                BearyMetaTransition.restore(targetMeta)
                if root.layer.mask === mask { root.layer.mask = nil }
                self.onApplyTitleProgress?(0)
            }
            CATransaction.commit()
            if opening && complete && completedPaper { self.onPaperPresented?() }
            // Let UIKit appearance/cancellation callbacks execute normally;
            // only the temporary clip and hero cleanup were nonanimated.
            context.completeTransition(complete)
        }
        BearyPaperClipDriver(opening: opening, duration: duration, valid: {
            guard root.layer.mask === mask, root.bounds == full else {
                #if DEBUG
                NSLog("[PaperTransition] target-geometry-changed")
                #endif
                return false
            }
            guard let frame = origin.currentFrame(), Self.samePaperRect(frame, current) else {
                #if DEBUG
                NSLog("[PaperTransition] source-geometry-or-binding-changed")
                #endif
                return false
            }
            guard !context.transitionWasCancelled, detail.entry.id == origin.entryId,
                  detail.entry.updatedAt == revision, detail.entry.isContentExposable,
                  !detail.entry.isFaceLocked, !detail.entry.isArchived, detail.entry.placeholder != true
            else { return false }
            let valid = sources.allSatisfy { $0.isStillValid() }
            #if DEBUG
            if !valid { NSLog("[PaperTransition] shared-source-invalid") }
            #endif
            return valid
        }, draw: draw, finish: finish).start()
        return true
    }

    private var stationaryDuration: TimeInterval {
        UIApplication.shared.applicationState == .active && !BearyAppLockManager.shared.isLocked
            && !UIAccessibility.isReduceMotionEnabled && !UIAccessibility.isVoiceOverRunning ? 0.18 : 0
    }

    private static func samePaperRect(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 1 && abs(a.minY - b.minY) <= 1
            && abs(a.width - b.width) <= 1 && abs(a.height - b.height) <= 1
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
        if let detail = transitionContext.viewController(forKey: .from) as? BearyDetailViewController,
           detail.editPaper?.animate(transitionContext, opening: true, duration: duration) == true { return }
        // 减动效：只淡入，不动位置、不加遮罩，封面不飞（载荷直接收尾解冻）。
        if UIAccessibility.isReduceMotionEnabled {
            finishCoverFlight()
            // 减动效标题直接终态，不藏起。
            onApplyTitleProgress?(0)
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
        let shift = freezeUnderlying ? 0 : parallaxShift(for: width)
        // 共享转场：详情已按终态排版，现查首图目标组装飞行；不成立即
        // 降级纯视差（时长回统一档）。源 frame 转容器坐标。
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
        if transitionContext.viewController(forKey: .to) is BearyDetailViewController {
            let anchor = paperCardRoute ? heroCandidates.compactMap({ $0.paperOrigin }).first : nil
            if animatePaper(using: transitionContext, root: toView, sources: freshSources, targets: targets,
                            opening: true, paperOrigin: anchor) { return }
            if paperCardRoute && coverSnapshot == nil && !transitionContext.isInteractive {
                // There is no longer a verified paper, so do not fake a flight
                // or introduce the retired right-to-left page motion.
                onApplyTitleProgress?(0)
                toView.alpha = 0
                UIView.animate(withDuration: stationaryDuration, animations: { toView.alpha = 1 }, completion: { _ in
                    toView.alpha = 1
                    transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
                })
                return
            }
        }
        let flight = bearyMakeSharedFlight(sources: freshSources, targets: targets, sourceRestFrames: restFrames, detailOrigin: toView.frame.origin, pageWidth: width)
        // 元数据不飞：卡片端提前淡出，详情端藏起待与主体同钟淡入。
        let metaSourceItems = BearyMetaTransition.sourceItems(freshSources)
        // 两端各自独立：一端缺失（如九宫格只在一端）另一端照常
        // 淡出／淡入，不因缺配对整组不做。
        let metaTargetItems = BearyMetaTransition.targetItems(targets)
        BearyMetaTransition.prepareIn(metaTargetItems)
        BearyMetaTransition.fadeOut(metaSourceItems)
        // 标题进场前藏起（关闭进度 1：alpha 0），动画块内
        // 设落位终值随整页同钟渐显（去上升），与共享元素同到达。无条件
        // 调用，不依赖有没有飞行（深链／非时间线来源同样绑）。
        onApplyTitleProgress?(1)
        let animateDuration = BearyParallax.duration
        toView.transform = CGAffineTransform(translationX: width, y: 0)
        let originalFromTransform = fromView.transform
        let (dim, newDim) = parallaxDimView(in: fromView)
        let originalDimAlpha = dim.alpha
        dim.alpha = 0
        flight?.begin(in: toView, at: 1)
        var pendingCompletions = 1
        let finishPresent = {
            pendingCompletions -= 1
            guard pendingCompletions == 0 else { return }
            self.finishCoverFlight()
            flight?.cleanup()
            toView.transform = .identity
            toView.frame = transitionContext.finalFrame(for: toVC)
            // 标题终值兜底：取消／打断都不残留半透明。
            self.onApplyTitleProgress?(0)
            if transitionContext.transitionWasCancelled {
                fromView.transform = originalFromTransform
                if newDim { dim.removeFromSuperview() } else { dim.alpha = originalDimAlpha }
                BearyMetaTransition.restore(metaSourceItems)
                BearyMetaTransition.restore(metaTargetItems)
            } else {
                // 卡片端在详情下方恢复终值（被盖住无跳变）；详情元数据
                // 已同钟淡入，落位即恢复交互。
                BearyMetaTransition.restore(metaSourceItems)
                BearyMetaTransition.finishIn(metaTargetItems)
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
        // 图飞／页滑／底页微暗同一动画块同一进度，不单独弹簧。
        UIView.animate(withDuration: animateDuration, delay: 0, options: .curveEaseOut, animations: {
            toView.transform = .identity
            fromView.transform = CGAffineTransform(translationX: -shift, y: 0)
            dim.alpha = self.freezeUnderlying ? 0 : BearyParallax.dimAlpha
            coverSnapshot?.frame = coverTargetFrame
            BearyMetaTransition.applyIn(metaTargetItems)
            self.onApplyTitleProgress?(0)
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
        let shift = freezeUnderlying ? 0 : parallaxShift(for: width)
        let startOffset = min(max(toView.transform.tx, -shift), 0)
        toView.transform = .identity
        toView.frame = transitionContext.finalFrame(for: toVC)
        // 详情只读返回：退场动画起播前先把来源列表放回打开时的视口位置。
        onDismissWillStart?()
        if gestureDismiss == nil, abs(startOffset) < 1, let detail = toVC as? BearyDetailViewController,
           detail.editPaper?.animate(transitionContext, opening: false, duration: duration) == true { return }
        // 减动效：只淡出，不动位置、不加遮罩（交接飞行一并清理，不留藏图）。
        if UIAccessibility.isReduceMotionEnabled {
            handedFlight?.cleanup()
            UIView.animate(withDuration: duration, animations: {
                fromView.alpha = 0
            }, completion: { _ in
                if transitionContext.transitionWasCancelled {
                    fromView.alpha = 1
                    self.onApplyTitleProgress?(0)
                } else {
                    // The underlying dim may predate the change to Reduce Motion.
                    toView.subviews.first(where: { $0 is BearyParallaxDimView })?.removeFromSuperview()
                }
                transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
            })
            return
        }
        // BUTTON return only: edge-pan remains 1:1 and uses its existing path.
        if paperCardRoute, handedFlight == nil, gestureDismiss == nil, !transitionContext.isInteractive,
           let detail = transitionContext.viewController(forKey: .from) as? BearyDetailViewController {
            @MainActor func fadeWithoutPaper() {
                #if DEBUG
                NSLog("[PaperTransition] stationary-return-fallback")
                #endif
                self.onApplyTitleProgress?(0)
                UIView.animate(withDuration: self.stationaryDuration, animations: {
                    fromView.alpha = 0
                }, completion: { _ in
                    let cancelled = transitionContext.transitionWasCancelled
                    if cancelled {
                        fromView.alpha = 1
                    } else {
                        toView.subviews.first(where: { $0 is BearyParallaxDimView })?.removeFromSuperview()
                    }
                    transitionContext.completeTransition(!cancelled)
                })
            }
            @MainActor func returnToPaper(duration: TimeInterval) {
                guard !transitionContext.transitionWasCancelled else {
                    transitionContext.completeTransition(false)
                    return
                }
                // Original binding must survive. The timeline provider can
                // find a replacement by ID, but that must not authorize this
                // paper flight. Re-measure only the original live paper.
                guard let original = self.originalPaper, original.matchesDetail(detail.entry),
                      let frame = original.currentFrame() else {
                    fadeWithoutPaper()
                    return
                }
                let current = BearyPaperTransitionOrigin(entryId: original.entryId, frameInWindow: frame,
                                                         currentFrame: original.currentFrame, matchesDetail: original.matchesDetail)
                let sources = (self.heroSourceProvider?() ?? []).filter { source in
                    guard let live = source.paperOrigin?.currentFrame() else { return false }
                    return Self.samePaperRect(live, frame)
                }
                let targets = self.heroTargetProvider?() ?? []
                if !self.animatePaper(using: transitionContext, root: fromView, sources: sources,
                                      targets: targets, opening: false, duration: duration, paperOrigin: current) {
                    fadeWithoutPaper()
                }
            }
            let livePaper = originalPaper?.matchesDetail(detail.entry) == true &&
                originalPaper?.currentFrame() != nil
            let scroll = detail.scrollView
            let top = -scroll.adjustedContentInset.top
            let offset = scroll.contentOffset
            // Detail-R2: a scrolled reading first returns its original text to
            // the top, then contracts the paper in the second half of 410 ms.
            if livePaper, offset.y > top + 1, !UIAccessibility.isVoiceOverRunning,
               UIApplication.shared.applicationState == .active, !BearyAppLockManager.shared.isLocked {
                UIView.animate(withDuration: BearyParallax.paperHalfDuration, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState], animations: {
                    scroll.contentOffset = CGPoint(x: offset.x, y: top)
                    scroll.layoutIfNeeded()
                }, completion: { _ in
                    MainActor.assumeIsolated {
                        if transitionContext.transitionWasCancelled { scroll.contentOffset = offset }
                        returnToPaper(duration: BearyParallax.paperHalfDuration)
                    }
                })
            } else {
                returnToPaper(duration: BearyParallax.paperDuration)
            }
            return
        }
        if allowsPaperReturn, handedFlight == nil, gestureDismiss == nil,
           transitionContext.viewController(forKey: .from) is BearyDetailViewController,
           let sources = heroSourceProvider?(), let targets = heroTargetProvider?(),
           animatePaper(using: transitionContext, root: fromView, sources: sources, targets: targets, opening: false) { return }
        #if DEBUG
        if transitionContext.viewController(forKey: .from) is BearyDetailViewController, gestureDismiss == nil {
            NSLog("[PaperTransition] return-fallback admitted=%d", allowsPaperReturn ? 1 : 0)
        }
        #endif
        // 共享转场：拖动交接的飞行直接接管；非手势退场在锚点恢复后、
        // 后页仍静止（transform 未恢复 startOffset）时现查源卡组装，
        // 原卡滚出屏／复用、详情不在顶部即降级纯视差。
        let flight: BearySharedHeroFlight?
        // 元数据不飞（拖动交接同口径）：详情端淡出，卡片端藏起待与主体同钟淡入。
        var metaSourceItems: [BearyMetaTransition.Item] = []
        var metaTargetItems: [BearyMetaTransition.Item] = []
        if let handedFlight = handedFlight {
            flight = handedFlight
            metaSourceItems = BearyMetaTransition.sourceItems(heroSourceProvider?() ?? [])
            metaTargetItems = BearyMetaTransition.targetItems(heroTargetProvider?() ?? [])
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
        // 手势退场交接时卡片元数据已在拖动中露出（底层画面开拖即插入），
        // 再 prepareIn 会把它瞬间压 alpha 0、动画里又淡回来，闪没
        // 一下；已露出的元数据保持原样，详情滑走自然全露。按钮退场
        // 未露出过，照旧 prepareIn 藏起待同钟淡入。
        let isGesture = handedFlight != nil || gestureDismiss != nil
        if !isGesture {
            BearyMetaTransition.prepareIn(metaSourceItems)
        }
        BearyMetaTransition.fadeOut(metaTargetItems)
        // 按钮退场与进场等时长镜像曲线；手势退场弹簧带松手速度、按
        // 剩余距离折算时长（共享与纯视差同统一档）。
        let animateDuration: TimeInterval
        if let flight = flight, isGesture {
            animateDuration = max(BearyParallax.minGestureDuration, BearyParallax.duration * TimeInterval(1 - flight.progress))
        } else if let gesture = gestureDismiss {
            animateDuration = max(BearyParallax.minGestureDuration, BearyParallax.duration * TimeInterval(1 - gesture.progress))
        } else {
            animateDuration = BearyParallax.duration
        }
        toView.transform = CGAffineTransform(translationX: startOffset, y: 0)
        let (dim, isNew) = parallaxDimView(in: toView)
        if isNew {
            dim.alpha = freezeUnderlying ? 0 : BearyParallax.dimAlpha
        }
        var pendingCompletions = 1
        let finishDismiss = {
            pendingCompletions -= 1
            guard pendingCompletions == 0 else { return }
            flight?.cleanup()
            if transitionContext.transitionWasCancelled {
                // 转场取消：详情仍在台上，详情元数据恢复终值、卡片端恢复原状。
                self.onApplyTitleProgress?(0)
                BearyMetaTransition.restore(metaTargetItems)
                BearyMetaTransition.restore(metaSourceItems)
                fromView.transform = .identity
                toView.transform = CGAffineTransform(translationX: -shift, y: 0)
                dim.alpha = self.freezeUnderlying ? 0 : BearyParallax.dimAlpha
            } else {
                dim.removeFromSuperview()
                // 详情已离场恢复其元数据终值防残留；卡片元数据已同钟
                // 淡入，落位即恢复交互。
                BearyMetaTransition.restore(metaTargetItems)
                BearyMetaTransition.finishIn(metaSourceItems)
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
        // 退场动画：按钮退场 easeIn（进场 easeOut 的时间反向、等时长）；
        // 手势退场弹簧 damping 0.8 带松手速度归一化接管（速度／剩余
        // 距离，钳 0–2），图飞／页滑／压暗退掉同一块。
        let dismissAnimations = {
            fromView.transform = CGAffineTransform(translationX: width, y: 0)
            toView.transform = .identity
            dim.alpha = 0
            BearyMetaTransition.applyIn(metaSourceItems)
            // 标题随退场同块渐隐到消失终值（去下沉；按钮 easeIn／手势
            // 弹簧同口径，从拖动当前值接管）。
            self.onApplyTitleProgress?(1)
            flight?.apply(progress: 1)
        }
        let dismissCompletion: (Bool) -> Void = { _ in
            // 落回源卡同帧换真图；转场取消同样恢复两端、不留藏图。
            // 收尾在 finishDismiss（等顶栏 morph 一并落位；取消时详情仍在
            // 台上，后页回 -shift 待命、遮罩回 0.045）。
            finishDismiss()
        }
        if isGesture {
            let remaining = max(width - fromView.transform.tx, 1)
            let springVelocity = min(max((gestureDismiss?.velocity ?? 0) / remaining, 0), 2)
            UIView.animate(withDuration: animateDuration, delay: 0, usingSpringWithDamping: BearyParallax.springDamping, initialSpringVelocity: springVelocity, options: [], animations: dismissAnimations, completion: dismissCompletion)
        } else {
            UIView.animate(withDuration: animateDuration, delay: 0, options: .curveEaseIn, animations: dismissAnimations, completion: dismissCompletion)
        }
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
    let edgeDismiss = bearyAttachFullscreenEdgeDismiss(to: nav) { edgeDismiss in
        edgeDismiss.pendingCoverFlight = coverFlight
        configureEdgeDismiss?(edgeDismiss, nav)
    }
    presenter.present(nav, animated: BearyMotion.animated(true))
    return (nav, edgeDismiss)
}

// MARK: - 非 nav 全屏页 EdgeDismiss 四件套共享入口

// 非 nav 全屏页同一副骨架收一处：modalPresentationStyle 全屏＋建
// EdgeDismiss＋（可选 configure，如 shouldAllow 门，须在 attach 前接）＋
// attach＋transitioningDelegate。调用方须把返回值存进强持有属性
// （transitioningDelegate 弱引用，不持有则手势与动画代理失效）。
// present 由调用方自行做（呈现方／时机各页不同，不在此收）。
// 控制器经 associated object 挂在被呈现页上自持有（presentedVC 为 weak，
// 无循环引用），调用方不必再存强引用（UI133 N42 公告／导入路无处存）。
private var bearyEdgeDismissRetainKey: UInt8 = 0

@discardableResult
func bearyAttachFullscreenEdgeDismiss(
    to vc: UIViewController,
    configure: ((BearyEdgeDismissController) -> Void)? = nil
) -> BearyEdgeDismissController {
    vc.modalPresentationStyle = .fullScreen
    let edgeDismiss = BearyEdgeDismissController()
    configure?(edgeDismiss)
    edgeDismiss.attach(to: vc)
    vc.transitioningDelegate = edgeDismiss
    objc_setAssociatedObject(vc, &bearyEdgeDismissRetainKey, edgeDismiss, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return edgeDismiss
}


// One display clock drives both the real-surface clip and the already existing
// hero flight. A source withdrawal, lock, accessibility change or scene
// retirement terminates the optional visual work immediately. UIKit owns the
// actual transition result; no save, navigation intent or permission is added.
@MainActor private final class BearyPaperClipDriver: NSObject {
    private let opening: Bool
    private let valid: () -> Bool
    private let draw: (CGFloat) -> Void
    private var finish: ((Bool) -> Void)?
    private let duration: TimeInterval
    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private var began: CFTimeInterval = 0

    init(opening: Bool, duration: TimeInterval, valid: @escaping () -> Bool, draw: @escaping (CGFloat) -> Void,
         finish: @escaping (Bool) -> Void) {
        self.opening = opening
        self.duration = duration
        self.valid = valid
        self.draw = draw
        self.finish = finish
        super.init()
    }

    func start() {
        let events: [Notification.Name] = [
            UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
            UIScene.willDeactivateNotification, .bearyUserDidChange, BearyAPI.authEpochDidChange,
            BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
            BearyDiaryLock.revealClearedNotification, .bearyPeoplePrivacySourcesDidChange,
            BearyAppLockManager.privateReadsRetired,
            .bearyLocalEntriesDidChange, .bearySyncDidComplete,
            UIContentSizeCategory.didChangeNotification,
            UIAccessibility.reduceMotionStatusDidChangeNotification,
            UIAccessibility.voiceOverStatusDidChangeNotification
        ]
        observers = events.map { event in
            NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    #if DEBUG
                    NSLog("[PaperTransition] abort-event %@", event.rawValue)
                    #endif
                    self?.end()
                }
            }
        }
        render(opening ? 1 : 0)
        began = CACurrentMediaTime()
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        self.link = link
        link.add(to: .main, forMode: .common)
    }

    private func render(_ p: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        UIView.performWithoutAnimation { draw(p) }
        CATransaction.commit()
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard finish != nil else { return }
        guard valid(), UIApplication.shared.applicationState == .active,
              !BearyAppLockManager.shared.isLocked, !UIAccessibility.isReduceMotionEnabled,
              !UIAccessibility.isVoiceOverRunning else {
            #if DEBUG
            NSLog("[PaperTransition] abort-invalid-or-inactive")
            #endif
            end()
            return
        }
        let t = CGFloat(min(1, max(0, (CACurrentMediaTime() - began) / duration)))
        // Detail-R2: cubic ease-out on opening, smoothstep on return.
        let u = 1 - t
        let k = opening ? u * u * u : t * t * (3 - 2 * t)
        render(k)
        if t >= 1 {
            #if DEBUG
            NSLog("[PaperTransition] completed")
            #endif
            end(completed: true)
        }
    }

    private func end(completed: Bool = false) {
        guard let finish else { return }
        self.finish = nil
        link?.invalidate()
        link = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        finish(completed)
    }
}
