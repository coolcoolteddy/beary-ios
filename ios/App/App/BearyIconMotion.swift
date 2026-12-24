import UIKit

/// 网页图标动效的原生复刻（数值对照 beary.html，颜色一律走 BearyColors）。
/// 减动效时所有动画直接跳到结束态（不动）。
/// 三层叠加口径（预览 v3 定版）：按压缩放走按钮层（pressDownVisual/pressUp 的
/// button.transform）、pop 走图标层（imageView.layer）、粒子走独立 overlay 层
/// （BearyBurstParticles，挂按钮 superview），三层互不抢 transform。
enum BearyIconMotion {

    /// fixall-cell 6-12：清填充淡入残留——移除在途淡入动画并把图标
    /// alpha 复位为 1，防止中途换图/复用时图标停在半透明淡入态。
    static func clearFillFade(on button: UIButton) {
        button.imageView?.layer.removeAnimation(forKey: "bearyFillFade")
        if let imageView = button.imageView, imageView.alpha != 1 {
            imageView.alpha = 1
        }
    }

    /// 收藏弹一下（视觉清单第 9 项：峰值由 1.3 收到 1.12、再收到 1.10、时长由 .28s 收到 .16s，
    /// 曲线与回弹终态不变，作用于图标本身）。星星炸开不在此播，由调用方
    /// 另调 BearyBurstParticles.burstStar（独立 overlay 层）。
    static func playBookmarkPop(on button: UIButton) {
        guard let imageView = button.imageView else { return }
        guard BearyMotion.animated(true) else { return }
        imageView.layer.removeAnimation(forKey: "bearyBmPop")
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.10, 1]
        pop.keyTimes = [0, 0.4, 1]
        pop.duration = BearyMotion.fast
        pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        imageView.layer.add(pop, forKey: "bearyBmPop")
    }

    /// 通用按压反馈（80 包 W6 全量推广）：按下缩 0.95，松手弹簧回 1。（2026-11-19 震动精简：轻震去掉）
    /// Li 2026-11-21 点选：按下 0.1s、松开 0.14s 两段（取代 2026-11-12
    /// 第十四轮审计二-2「按下与回弹同为单段 0.18s」的定版）；按下时长
    /// 不走 BearyMotion.micro（全局 0.16s token，动全站 micro 动效），
    /// 此处单独传 0.1s；松开走 fast 0.14s。
    /// 口径（2026-11-19 震动精简，改 2026-10-28 定版）：按压只留视觉缩放，不发轻震；
    /// 点赞/发布/拒绝三处专属反馈（成功/警告）另算。
    /// 缩放一律走按钮层（button.transform）：图标层 pop 与粒子 overlay 不受影响，
    /// 三层叠加不抢 transform；行级全宽钮与 imageView 自带旋转的钮不用它。
    /// 减动效：只降透明度到 0.9、不缩放（2026-12-14 批1，scan-D D-35；
    /// 旧为瞬间缩放 0.95，与统一口径不符；透明度值与行级按压同档）。
    /// 审计第 30 项的分流保留：touchDown 与重新滑入都只恢复视觉按压态；
    /// touchDragEnter 只在已开始的触摸序列内触发。
    /// 成功/警告反馈按实际结果触发（publishSuccess/rejectionWarning），不受此分流影响。
    /// 审计 M1：两项动画选项补齐 .allowUserInteraction（回弹窗口内的下一按
    /// 不被吞）与 .beginFromCurrentState（新按压从当前态起播，中断旧回弹）。
    /// 按下曲线仍为 easeOut、幅度仍为 0.95 缩放；按下 0.1s、松开 0.14s
    /// 两段（Li 2026-11-21 点选）。
    static func pressDownVisual(on control: UIControl) {
        // 官方玻璃配置自带按压／拖动形变，自绘 0.95 缩放叠上去是双重反馈
        // （2026-12-14 玻璃圆改官方配置）；低版本手插玻璃仍走自绘缩放。
        if (control as? BearyGlassButton)?.usesSystemGlass == true { return }
        let pressed = CGAffineTransform(scaleX: 0.95, y: 0.95)
        guard BearyMotion.animated(true) else {
            control.transform = .identity
            control.alpha = 0.9
            return
        }
        // Li 2026-11-21 点选：按下 0.1s，不走 BearyMotion.micro（全局 0.16s token）。
        UIView.animate(withDuration: 0.1, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: { // beary-lint: allow
            control.transform = pressed
        })
    }

    /// 松手弹簧回 1：第十四轮审计二-2（Li 2026-11-12 定版）——原三段关键帧
    /// （1.03 → 0.99 → 1，0.32s）合成单段 0.18s 弹簧动画；阻尼 0.7 为规范
    /// 统一弹簧阻尼，弹簧自然超调后收敛，视觉仍是轻缩后回弹。
    /// 减动效时瞬时复位（transform 与 alpha 都回终值，批1只透明度口径）；
    /// 正常路径动画里也带 alpha 回 1，防按压中途开关减动效留下半透明。
    /// 审计 M1：同 pressDownVisual，补 .allowUserInteraction 与
    /// .beginFromCurrentState——回弹中途再按不从模型值起跳、不吞下一按。
    static func pressUp(on control: UIControl) {
        if (control as? BearyGlassButton)?.usesSystemGlass == true { return }
        guard BearyMotion.animated(true) else {
            control.transform = .identity
            // 按压中途被禁用的钮 alpha 由禁用态管（0.4），不误恢复为 1。
            if control.isEnabled { control.alpha = 1 }
            return
        }
        UIView.animate(withDuration: BearyMotion.pressRelease, delay: 0, usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            control.transform = .identity
            if control.isEnabled { control.alpha = 1 }
        })
    }

    /// 行级极轻按压态（HIG W9）：只降透明度到 0.9，不缩放。按下 0.1s
    /// （Li 2026-11-21 定版按压时长），松手回弹走 motion.fast 0.14s；
    /// 减动效时直达终值。调用方：表行 didHighlight／didUnhighlight、
    /// 集合格 didHighlightItem／didUnhighlightItem、
    /// UIView.bearyAddRowPressFeedback。
    static func rowPressDown(on view: UIView) {
        guard BearyMotion.animated(true) else {
            view.alpha = 0.9
            return
        }
        // Li 2026-11-21 定版：按压按下 0.1s；token 表只有 micro 0.16 一档，0.1 无 token，用具名常量。
        let pressDownDuration: TimeInterval = 0.1
        UIView.animate(withDuration: pressDownDuration, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            view.alpha = 0.9
        })
    }

    /// 行级按压松手：透明度回 1，走 motion.fast 0.14s；减动效直达终值。
    static func rowPressUp(on view: UIView) {
        guard BearyMotion.animated(true) else {
            view.alpha = 1
            return
        }
        UIView.animate(withDuration: BearyMotion.pressRelease, delay: 0, options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            view.alpha = 1
        })
    }

    /// 转圈时长三档（数值对照 beary.html，调用方一律走常量、不写裸数字）：
    /// 通用 1.0s＝网页 `.spin`（bspin 1s）；官方 0.9s＝网页 `.official-spin`
    /// （仅发布钮与搜索框）；图片环 0.8s＝网页 `.imgbox::after`（imgspin .8s）。
    static let spinDuration: TimeInterval = 1.0
    static let officialSpinDuration: TimeInterval = 0.9
    static let ringSpinDuration: TimeInterval = 0.8

    /// 无限旋转（常驻动画统一门：减动效/低电量不转，见
    /// BearyMotion.allowsPersistentAnimation；网页 prefers-reduced-motion
    /// 下 .spin{animation:none} 同义）。
    /// duration 默认通用档 spinDuration（网页 `.spin` 1s）；发布钮与搜索框
    /// 传 officialSpinDuration（网页 `.official-spin` .9s）；图片加载环
    /// 传 ringSpinDuration（网页 `.imgbox::after` .8s）。
    /// 中途门关（控制中心开减动效/低电量）由下方注册表统一停转，
    /// 静态环保留作加载指示；门再开不自动续转（与 EmotePlayer
    /// 减动效口径一致，等调用方下次 startSpin），也避免把已由
    /// 调用方直接 removeAnimation 停掉的环（如 WebRingSpinner
    /// stopSpinning 不走 stopSpin）误复活。
    static func startSpin(on view: UIView, duration: TimeInterval = spinDuration, key: String) {
        registerSpin(view: view, key: key)
        view.layer.removeAnimation(forKey: key)
        guard BearyMotion.allowsPersistentAnimation else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 2
        spin.duration = duration
        spin.repeatCount = .infinity
        view.layer.add(spin, forKey: key)
    }

    static func stopSpin(on view: UIView, key: String) {
        unregisterSpin(view: view, key: key)
        view.layer.removeAnimation(forKey: key)
    }

    // MARK: - 转圈注册表（常驻动画门控收编）
    // 弱引用登记在转的 view+key，订阅 persistentAnimationGateNotifications
    // （只装一次，照 EmotePlayer livePlayers 模式）；门关时统一
    // removeAnimation 并清空登记。startSpin/stopSpin 调用方均为
    // 主线程 UI 调用，通知回调走 .main 队列，注册表不另加锁。
    private struct SpinRegistration {
        weak var view: UIView?
        let key: String
    }
    private static var spinRegistrations: [SpinRegistration] = []
    private static var spinGateObservers: [NSObjectProtocol] = []

    private static func registerSpin(view: UIView, key: String) {
        installSpinGateObserversIfNeeded()
        spinRegistrations.removeAll { $0.view == nil || ($0.view === view && $0.key == key) }
        spinRegistrations.append(SpinRegistration(view: view, key: key))
    }

    private static func unregisterSpin(view: UIView, key: String) {
        spinRegistrations.removeAll { $0.view == nil || ($0.view === view && $0.key == key) }
    }

    private static func installSpinGateObserversIfNeeded() {
        guard spinGateObservers.isEmpty else { return }
        spinGateObservers = BearyMotion.persistentAnimationGateNotifications.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                guard BearyMotion.allowsPersistentAnimation == false else { return }
                for registration in spinRegistrations {
                    registration.view?.layer.removeAnimation(forKey: registration.key)
                }
                spinRegistrations.removeAll()
            }
        }
    }

    /// 拒绝摇头（0.38s，values [0,-8,8,-5,5,0]／keyTimes 0／0.2／0.4／0.6／0.8／1）：
    /// 先清同 key 在途动画再播；key 作参数，各调用点原 key 不变；
    /// 减动效时跳过视觉摇头（震动／音效由调用方另给，不在此补；三件套走 playDenyShake）。
    static func denyShake(on view: UIView?, key: String) {
        guard let view = view else { return }
        guard BearyMotion.animated(true) else { return }
        view.layer.removeAnimation(forKey: key)
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -8, 8, -5, 5, 0]
        shake.keyTimes = [0, 0.2, 0.4, 0.6, 0.8, 1]
        shake.duration = BearyMotion.screen
        view.layer.add(shake, forKey: key)
    }

    /// 拒绝反馈（震动＋拒绝音）：不拿减动效门控，减动效时震动与音效照常给；
    /// 摇头不在此播（视觉部分另走 denyShake；时序分开的调用点如草稿箱／好友取关只调它）。
    static func playDenyFeedback() {
        BearyHaptics.rejectionWarning()
        BearySoundPlayer.play(.refuseBonk)
    }

    /// 拒绝反馈三件套（震动＋拒绝音＋摇头）：震动与音效照常给，摇头只在减动效关时播；
    /// view 为 nil 时只给震动＋音效、不摇头。
    static func playDenyShake(on view: UIView?, key: String) {
        playDenyFeedback()
        denyShake(on: view, key: key)
    }
}

extension UIControl {
    /// W6：挂通用按压反馈（UIButton 与自钉子视图的 UIControl 容器同走；touchDown 缩放，松手/滑出/取消回弹）。不改原有
    /// touchUpInside 逻辑与布局；钮自身作 target，不依赖所在 VC 的方法。
    /// 审计 15 项第 12 项：补 touchDragExit（滑出恢复）与 touchDragEnter
    /// （滑入恢复按压态）；业务动作仍只由 touchUpInside 执行；滚动容器
    /// 内滑动时 touchCancel 仍兜底（原有行为不动）。
    /// 审计第 30 项：touchDragEnter 改挂 bearyPressDownVisual——同一次按压
    /// 滑出再滑入只恢复视觉按压态。（2026-11-19 震动精简：按压轻震去掉。）
    func bearyAddPressFeedback() {
        // 工厂钮 init 已自带挂载，调用方再补挂不叠加（防双挂重启同一动画）。
        if actions(forTarget: self, forControlEvent: .touchDown)?.contains("bearyPressDownVisual") == true { return }
        addTarget(self, action: #selector(bearyPressDownVisual), for: .touchDown)
        addTarget(self, action: #selector(bearyPressUp), for: [.touchUpInside, .touchUpOutside, .touchCancel, .touchDragExit])
        addTarget(self, action: #selector(bearyPressDownVisual), for: .touchDragEnter)
    }

    /// 重新滑入只恢复视觉按压态，不发触感。
    @objc func bearyPressDownVisual() { BearyIconMotion.pressDownVisual(on: self) }
    @objc func bearyPressUp() { BearyIconMotion.pressUp(on: self) }
}

extension UIView {
    /// 行级极轻按压态（HIG W9）：给无 UIControl 按压态的可点行／卡片挂
    /// 0 秒长按手势，touch-down 时整体透明度降到 0.9，松手／取消时恢复。
    /// 只动 alpha，不动 transform（行 transform 另有用途：草稿卡拖动、
    /// 个人页行跟移）；不延迟、不拦截原有 tap 手势与按钮触摸。
    func bearyAddRowPressFeedback() {
        let press = BearyPressGestureRecognizer(target: self, action: #selector(bearyRowPressChanged(_:)))
        press.minimumPressDuration = 0
        press.cancelsTouchesInView = false
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        addGestureRecognizer(press)
    }

    /// 回顾模块卡按压：整卡缩 0.98（按下 0.1s／松开 0.18s），
    /// 触摸落在卡内按钮上时不叠加（按钮自带 0.95 反馈）。
    func bearyAddCardPressFeedback() {
        let press = BearyCardPressGestureRecognizer(target: self, action: #selector(bearyCardPressChanged(_:)))
        press.minimumPressDuration = 0
        press.cancelsTouchesInView = false
        press.delaysTouchesBegan = false
        press.delaysTouchesEnded = false
        addGestureRecognizer(press)
    }

    @objc func bearyCardPressChanged(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            if BearyMotion.animated(true) {
                UIView.animate(withDuration: BearyMotion.cardPressDown, delay: 0,
                               options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
                    self.transform = CGAffineTransform(scaleX: 0.98, y: 0.98)
                })
            } else {
                alpha = 0.9
            }
        case .changed:
            // 与滚动 pan 并行后手指拖动不会自动 cancel 本手势：
            // 移出按压容差即复位视觉，滚动全程不残留缩放。
            if let press = gesture as? BearyPressGestureRecognizer, press.movedBeyondPressTolerance {
                transform = .identity
                alpha = 1
            }
        case .ended, .cancelled, .failed:
            if BearyMotion.animated(true) {
                UIView.animate(withDuration: BearyMotion.cardPressRelease, delay: 0,
                               usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState], animations: {
                    self.transform = .identity
                    self.alpha = 1
                })
            } else {
                transform = .identity
                alpha = 1
            }
        default:
            break
        }
    }

    @objc func bearyRowPressChanged(_ gesture: UILongPressGestureRecognizer) {
        switch gesture.state {
        case .began:
            BearyIconMotion.rowPressDown(on: self)
        case .changed:
            if let press = gesture as? BearyPressGestureRecognizer, press.movedBeyondPressTolerance {
                BearyIconMotion.rowPressUp(on: self)
            }
        case .ended, .cancelled, .failed:
            BearyIconMotion.rowPressUp(on: self)
        default:
            break
        }
    }
}

/// 按压手势基类（2026-12-17 Li 报回顾页从模块区起滑滑不动）：
/// minimumPressDuration=0 的假长按 touch-down 即 recognize，默认与
/// 滚动 pan 互斥会挡住起滑。delegate 精确放行与 pan 并行识别
/// （shouldRecognizeSimultaneouslyWith 是 delegate 方法，子类 override
/// 无效，须真实设 delegate；delegate 弱引用指向自身不构成环）。
/// 并行后拖动不自动 cancel，靠 movedBeyondPressTolerance 在
/// handler 的 .changed 主动复位按压视觉。
class BearyPressGestureRecognizer: UILongPressGestureRecognizer, UIGestureRecognizerDelegate {
    private var pressStartLocation: CGPoint?

    var movedBeyondPressTolerance: Bool {
        guard let start = pressStartLocation, let hostView = view else { return false }
        let current = location(in: hostView)
        let dx = current.x - start.x
        let dy = current.y - start.y
        // 容差与系统 long-press allowableMovement 默认 10pt 同口径。
        return dx * dx + dy * dy > 100
    }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delegate = self
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        otherGestureRecognizer is UIPanGestureRecognizer
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        pressStartLocation = touches.first?.location(in: view)
        super.touchesBegan(touches, with: event)
    }

    override func reset() {
        pressStartLocation = nil
        super.reset()
    }
}

/// 模块卡按压手势：触摸起点在 UIControl 内时不接收，避免与按钮反馈叠缩。
private final class BearyCardPressGestureRecognizer: BearyPressGestureRecognizer {
    override func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        // A zero-duration decorative press recognizes before tap-up. Allow only
        // the tap on its own card (including the heatmap canvas), not unrelated
        // gestures. The tap still fails normally on movement.
        if let host = view, let tapView = otherGestureRecognizer.view,
           otherGestureRecognizer is UITapGestureRecognizer,
           tapView === host || tapView.isDescendant(of: host) {
            return true
        }
        return super.gestureRecognizer(gestureRecognizer, shouldRecognizeSimultaneouslyWith: otherGestureRecognizer)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if let touch = touches.first, let hit = view?.hitTest(touch.location(in: view), with: event) {
            var current: UIView? = hit
            while let candidate = current, candidate !== view {
                if candidate is UIControl {
                    state = .failed
                    return
                }
                current = candidate.superview
            }
        }
        super.touchesBegan(touches, with: event)
    }
}
