import UIKit

/// 网页图标动效的原生复刻（数值对照 beary.html，颜色一律走 BearyColors）。
/// 减动效时所有动画直接跳到结束态（不动）。
/// 三层叠加口径（预览 v3 定版）：按压缩放走按钮层（pressDownVisual/pressUp 的
/// button.transform）、pop 走图标层（imageView.layer）、粒子走独立 overlay 层
/// （BearyBurstParticles，挂按钮 superview），三层互不抢 transform。
/// 旧 7 滴按钮 sublayer 粒子层已整删（见 playLikeBurst 注释）；clearLikeBurst 里
/// 按 name 认领的微粒层清理保留为旧轮兜底。
enum BearyIconMotion {

    /// 点赞反馈（ChatGPT 视觉清单已定设计第 1 项，取代 2026-10-27 爆点规格）：
    /// 只保留官方爱心原图的短暂缩放（见 playLikeBurst）；粒子炸开改走
    /// BearyBurstParticles 独立 overlay，不再是按钮 sublayer。
    /// fixall-cell 6-12：清点赞缩放动画残留；按 name 认领的微粒层清理保留为
    /// 无害兜底（旧规格的按钮 sublayer 粒子如有残留仍会被清掉）。
    /// cell 复用时调（prepareForReuse），新一轮反馈开始前也先清。
    static func clearLikeBurst(on button: UIButton) {
        button.imageView?.layer.removeAnimation(forKey: "bearyLikeBurstPop")
        guard let sublayers = button.layer.sublayers else { return }
        for layer in sublayers where layer.name == "bearyLikeBurstDrop" {
            layer.removeFromSuperlayer()
        }
    }

    /// fixall-cell 6-12：清填充淡入残留——移除在途淡入动画并把图标
    /// alpha 复位为 1，防止中途换图/复用时图标停在半透明淡入态。
    static func clearFillFade(on button: UIButton) {
        button.imageView?.layer.removeAnimation(forKey: "bearyFillFade")
        if let imageView = button.imageView, imageView.alpha != 1 {
            imageView.alpha = 1
        }
    }

    /// 点赞反馈只保留官方爱心原图的短暂缩放：1 → 1.18 → 1，motion.fast 0.14s。
    /// 只在点赞（填色）的那一刻播，与填色同起（调用方在点按确认时与填色
    /// 一起播，不再等服务端回包）；取消点赞不播。点亮色仍为点赞红
    /// BearyColors.likeRed（#ff3b30）。减动效不播。粒子炸开不在此播，
    /// 由调用方另调 BearyBurstParticles.burstLike（独立 overlay 层）。
    /// 点赞状态、颜色、请求与回滚时机一律不动（调用方原样）。
    static func playLikeBurst(on button: UIButton) {
        guard BearyMotion.animated(true) else { return }
        guard let imageView = button.imageView else { return }
        // 先清上一轮缩放动画残留（快速连点不再多轮堆叠）。
        clearLikeBurst(on: button)
        // 爱心先轻微放大再回弹（1 → 1.18 → 1，motion.fast 0.14s）。
        let pop = CAKeyframeAnimation(keyPath: "transform.scale")
        pop.values = [1, 1.18, 1]
        pop.keyTimes = [0, 0.45, 1]
        pop.duration = BearyMotion.fast
        pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1)
        imageView.layer.add(pop, forKey: "bearyLikeBurstPop")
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

    /// 图标缩放（取消点赞 pre-unlike .8 / 恢复 1；按压已改走按钮层
    /// pressDownVisual/pressUp，不再用本方法；默认走 motion.fast 0.14s
    /// （原网页 svg transition .13s 同款，已随三档 token 收敛）。
    static func animateIconScale(on button: UIButton, to scale: CGFloat, duration: TimeInterval = BearyMotion.fast) {
        guard let imageView = button.imageView else { return }
        let transform = scale == 1 ? CGAffineTransform.identity : CGAffineTransform(scaleX: scale, y: scale)
        if UIAccessibility.isReduceMotionEnabled {
            imageView.transform = transform
            return
        }
        UIView.animate(withDuration: duration, animations: { imageView.transform = transform })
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

    /// 无限旋转（减动效不转，见网页 prefers-reduced-motion 下 .spin{animation:none}）。
    /// duration 默认通用档 spinDuration（网页 `.spin` 1s）；发布钮与搜索框
    /// 传 officialSpinDuration（网页 `.official-spin` .9s）；图片加载环
    /// 传 ringSpinDuration（网页 `.imgbox::after` .8s）。
    static func startSpin(on view: UIView, duration: TimeInterval = spinDuration, key: String) {
        if UIAccessibility.isReduceMotionEnabled { return }
        view.layer.removeAnimation(forKey: key)
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = CGFloat.pi * 2
        spin.duration = duration
        spin.repeatCount = .infinity
        view.layer.add(spin, forKey: key)
    }

    static func stopSpin(on view: UIView, key: String) {
        view.layer.removeAnimation(forKey: key)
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

    /// 液态玻璃输入胶囊按压形变（2026-12-19 Li 报评论胶囊点按无放大）：
    /// 官方按压／拖动形变只在 UIButton.Configuration.glass() 自带，
    /// 输入胶囊的玻璃是独立背景层、触摸落在输入框与钮上，形变到不了
    /// （2026-12-14 玻璃圆同类根因）。此处用只观察不识别的触摸跟踪
    /// 手势驱动整条胶囊放大：按下 1.02（宽胶囊横向约涨 7pt、纵向约
    /// 涨 1pt，与玻璃圆按压胀幅同档、不夸张），拖动朝手指方向微偏
    /// （横 ±3pt／纵 ±2pt 封顶，如官方玻璃跟随），松手弹簧回位。
    /// 跟踪手势永不 recognize、不取消不延迟触摸，打字／选字／光标／
    /// 钮点按／键盘唤起全走原路；减动效不形变。
    func bearyAddGlassCapsulePressFeedback() {
        let tracker = BearyTouchTrackingGestureRecognizer { [weak self] phase, location in
            guard let self = self else { return }
            switch phase {
            case .began:
                self.bearyGlassCapsulePressChanged(offset: .zero)
            case .changed:
                self.bearyGlassCapsulePressChanged(offset: location)
            case .ended:
                self.bearyGlassCapsulePressEnded()
            }
        }
        tracker.cancelsTouchesInView = false
        tracker.delaysTouchesBegan = false
        tracker.delaysTouchesEnded = false
        addGestureRecognizer(tracker)
    }

    private func bearyGlassCapsulePressChanged(offset: CGPoint) {
        guard BearyMotion.animated(true) else { return }
        let dx = max(-3, min(3, offset.x * 0.04))
        let dy = max(-2, min(2, offset.y * 0.04))
        let target = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: 1.02, y: 1.02)
        UIView.animate(withDuration: BearyMotion.cardPressDown, delay: 0,
                       options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState], animations: {
            self.transform = target
        })
    }

    private func bearyGlassCapsulePressEnded() {
        guard BearyMotion.animated(true) else {
            transform = .identity
            return
        }
        UIView.animate(withDuration: BearyMotion.pressRelease, delay: 0,
                       usingSpringWithDamping: BearyMotion.springDamping, initialSpringVelocity: 0,
                       options: [.allowUserInteraction, .beginFromCurrentState], animations: {
            self.transform = .identity
        })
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

/// 只观察不识别的触摸跟踪手势：state 恒停 .possible，永不 recognize，
/// 因此不与输入框选字长按／滚动 pan／钮点按互斥，也不吞触摸；
/// 回调只报阶段与相对起点的位移，供玻璃胶囊形变跟随。
final class BearyTouchTrackingGestureRecognizer: UIGestureRecognizer {
    enum Phase { case began, changed, ended }
    private let handler: (Phase, CGPoint) -> Void
    private var trackingTouch: UITouch?
    private var startLocation: CGPoint = .zero

    init(handler: @escaping (Phase, CGPoint) -> Void) {
        self.handler = handler
        super.init(target: nil, action: nil)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard trackingTouch == nil, let touch = touches.first else { return }
        trackingTouch = touch
        startLocation = touch.location(in: view)
        handler(.began, .zero)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let trackingTouch = trackingTouch, touches.contains(trackingTouch) else { return }
        let current = trackingTouch.location(in: view)
        handler(.changed, CGPoint(x: current.x - startLocation.x, y: current.y - startLocation.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        finish(touches)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        finish(touches)
    }

    private func finish(_ touches: Set<UITouch>) {
        guard let trackingTouch = trackingTouch, touches.contains(trackingTouch) else { return }
        self.trackingTouch = nil
        handler(.ended, .zero)
    }

    override func reset() {
        super.reset()
        if trackingTouch != nil {
            trackingTouch = nil
            handler(.ended, .zero)
        }
    }
}
