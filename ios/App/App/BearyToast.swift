import UIKit

// toast／发布 pill／删除撤销条本体淡入淡出唯一入口（同文件三类
// 悬浮条共用，不再各写一套）：beginFromCurrentState 使淡入中途
// 改淡出（或反之）从呈现值接续、不跳变；allowUserInteraction 使
// 淡入／淡出期间动作钮／pill 点按／撤销钮照常可点（默认动画会
// 锁住被动画视图的触摸）；淡出 completion 只认 finished，中途被
// 新动画打断不误摘视图。减动效直达终值。
fileprivate extension UIView {
    func bearyFadeIn() {
        guard !UIAccessibility.isReduceMotionEnabled else {
            alpha = 1
            return
        }
        UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                       options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 1
        }
    }

    func bearyFadeOutAndRemove(duration: TimeInterval = BearyMotion.normal) {
        guard superview != nil else { return }
        // 模型 alpha 已是 0 即已在淡出（或已隐）：直接摘，不重播一轮
        // 淡出把摘除推迟；原淡出 completion 随后为空操作。
        guard alpha > 0, !UIAccessibility.isReduceMotionEnabled else {
            alpha = 0
            removeFromSuperview()
            return
        }
        UIView.animate(withDuration: duration, delay: 0,
                       options: [.curveEaseIn, .beginFromCurrentState, .allowUserInteraction],
                       animations: { self.alpha = 0 },
                       completion: { [weak self] finished in
                           guard finished else { return }
                           self?.removeFromSuperview()
                       })
    }
}

/// 统一轻提示：此前 10 处 toast 各写一套（圆角 20/16/12、内边距
/// 8/16、9/16、10/14、12/16、时长 1.6/2.0/2.2 分裂，且 10 处 bottom 全是
/// -158、含无 FAB 的页），B 批收敛为一处；2026-10-29 玻璃批再改两处：
/// 落点不再由调用方传参决定（调用点各猜一次，猜错即被底栏挡住——
/// 我的页／消息页有底栏无 FAB，旧 -32 正压在底栏上），改由组件按当前页
/// 实际可见的底部 chrome 计算；样式由实色 ink 底换成官方液态玻璃 pill
/// （与顶栏／底栏同款 BearyGlass 中性 tint），文字走 ink。
///
/// 统一样式：玻璃 pill、ink 字、14pt medium、内边距 top 10 / left 18 /
/// bottom 10 / right 18、两侧留 20pt 上限、居中；pill 圆角取半高
/// （layoutSubviews 跟 bounds 走，单行约 19pt，与“圆角 18”同口径）。
/// 展示时长按文案长度分档（U9，见 displayDuration）：≤20 字 2.0s（与旧值一致）、
/// 21–40 字 3.0s、>40 字 4.0s；带动作入口时取字数档与动作档（保底 4.0s）的大值，
/// 无动作提示的时长一字不动；淡入 0.26s、到点淡出 0.26s 后移除；减动效时直接现身、
/// 到点直接移除，不播淡入淡出（与各页原 A5-3 口径一致）。
/// 动作入口（U9）：show 的 actionTitle/action 均可选、默认 nil；两者都传时 toast
/// 右侧显示动作入口、点按先撤 toast 再执行回调；任一缺省即无动作入口，现有
/// 无动作调用点行为与外观完全不变。无动作时容器仍不参与触摸。
/// 落点三档：主页面（容器页是 Chrome 子页且底栏可见）落底栏胶囊顶
/// 之上 12pt——胶囊底距安全区 6、高 58、顶为安全区上 64，故底边在
/// 安全区上 76，与发布 pill 齐平（定位按胶囊算不按栏框，框顶高 11）；
/// 弹窗／无底栏（容器不在 Chrome 子页内、全屏模态等盖住 Chrome 的页）
/// 落安全区上 32；键盘升起时落键盘顶之上 12（见下）。挂 window 的
/// 调用先解析宿主（见 resolvedContainer）：无模态盖住时改挂 Chrome
/// 视图走主页面档，有模态时留 window 走弹窗档。长文案右端避让右下
/// ＋钮（见 trailingInset）：右内缩扩到钮左缘外 8、居中降优先级，
/// 短文案仍居中、长文案左移／换行不压钮。
/// 键盘避让（审计第 10 项）：上述落点只是无键盘时的基线；键盘升起时
/// 若键盘顶边高于该基线对应的遮挡边界，toast 改落键盘顶之上 12pt，
/// 取两者中更高的遮挡边界（min），键盘收起后落回基线。基线在 show 时
/// 冻结（与旧行为一致，显示期内底栏/FAB 变化不重算）；键盘位置在
/// 显示期内随键盘通知实时跟随，与键盘同速同曲线移动。编辑器自身的
/// keyboardWillShow/Hide 处理不动，本文件只读键盘通知、不改编辑器。
/// 新 toast 先清同容器旧 toast：草稿箱 G7“新 toast 先清旧 toast”
/// 原语义由此处统一承接，其余页旧实现的多例叠加/计时互踩一并收敛；
/// 旧 toast 挂起的到点闭包只持有旧视图，移除后为空操作，不会误清新 toast。
enum BearyToast {

    /// 去重合并（数据同步审阅 #5）：同一文案 3 秒内只出一条——失败回滚
    /// 成串时只给第一条，后面的合并进在屏那条：续满显示时长并重播报
    /// （R3-23 P2-03，长文案 4 秒档第 3 秒后触发若直接吞掉，反馈转眼
    /// 就消失）；去重是全局的（跨容器也只一条，跨容器同现多条正是要修的体感）。
    /// 带动作入口的 toast（撤销等）是用户要点的，不参与去重。
    /// 只在主线程读写（show 本身就是 UIKit 调用）。
    private static let dedupWindow: TimeInterval = 3
    private static var lastShownMessage: String?
    private static var lastShownAt: Date?
    /// 去重只认仍在屏上的那条（opt-B19）：弱引用，旧条消失即失效。
    private static weak var lastShownToast: BearyToastView?

    /// 无宿主视图时的轻提示（暗格／上锁验证失败等，批3 6B）：挂
    /// 前台 key window，resolvedContainer 再解析到 Chrome 主页面
    /// 档（胶囊上方同基线）或模态档；无前台窗口时静默不弹。
    static func showInForegroundWindow(message: String) {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        // 多场景（iPad 分屏）时 key window 可能不在首个 scene，
        // 逐 scene 找；都无 key 时退首个前台窗口，不漏弹。
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow }
            ?? scenes.first?.windows.first
        guard let window else { return }
        show(in: window, message: message)
    }

    static func show(in rawContainer: UIView, message: String,
                     actionTitle: String? = nil, action: (() -> Void)? = nil) {
        let container = resolvedContainer(rawContainer)
        if actionTitle == nil && action == nil {
            let now = Date()
            if lastShownMessage == message, let at = lastShownAt,
               now.timeIntervalSince(at) < Self.dedupWindow,
               let shown = lastShownToast, shown.superview === container,
               !shown.isHidden, shown.alpha > 0 {
                lastShownAt = now
                shown.scheduleDismiss(after: displayDuration(for: message))
                UIAccessibility.post(notification: .announcement, argument: message)
                return
            }
            lastShownMessage = message
            lastShownAt = now
        }
        // 带动作（撤销/重试）的旧条不被无动作新条顶掉（opt-B19）：
        // 保留它，新条叠在它上方；删除撤销条同理保留、新条叠上方 8；
        // 其余旧条照旧清除。
        let newHasAction = actionTitle != nil && action != nil
        let baseConstant = bottomConstant(for: container)
        // 堆叠槽位（view 为 nil 即新条）：保留条按现有基线上下序排，
        // 顶替旧动作条时新条占旧条槽位，其余新条落最上方。随后整摞
        // 按实际高度紧凑重排（见 restack）——三条共存时新普通条在
        // 动作高＋8＋撤销高＋8 之上，不再只取 max＋8 压撤销条；
        // 顶替时撤销条随新条高度同步重排，不悬旧偏移同位重叠；
        // 撤销条在下、动作条在上的翻序同样按序紧凑，不留空档。
        var slots: [(view: BearyFloatingBar?, sortBase: CGFloat)] = []
        var replacedAction = false
        for oldToast in container.subviews {
            if let pill = oldToast as? BearyPublishPillView {
                // 发布 pill 同入堆叠槽，新条叠其上方不重叠（R3-06-M04）。
                slots.append((pill, pill.baseBottomConstant))
                continue
            }
            if let undoBar = oldToast as? BearyDeleteUndoBar {
                slots.append((undoBar, undoBar.baseBottomConstant))
                continue
            }
            guard let old = oldToast as? BearyToastView else { continue }
            if !newHasAction, old.hasActionEntry {
                slots.append((old, old.baseBottomConstant))
            } else {
                if old.hasActionEntry {
                    replacedAction = true
                    slots.append((nil, old.baseBottomConstant))
                }
                // 顶替即摘旧条：同位淡出+淡入会双文案重影；
                // 新条自有淡入承接，不叠两层。
                old.removeFromSuperview()
            }
        }
        if !replacedAction {
            slots.append((nil, -CGFloat.greatestFiniteMagnitude))
        }
        let toast = BearyToastView(message: message, actionTitle: actionTitle, action: action)
        // r27-10：动作入口是否真实存在（与 BearyToastView 建钮条件一致：
        // actionTitle 与 action 双全才算有动作），决定时长是否取动作保底档。
        let hasAction = actionTitle != nil && action != nil
        container.addSubview(toast)
        container.bringSubviewToFront(toast)
        if actionTitle == nil && action == nil { lastShownToast = toast }
        // 底约束先占基线，整摞落点由 restack 按槽位序统一赋值。
        let bottomConstraint = toast.installFloating(in: container, bottomConstant: baseConstant)
        // 键盘避让接线后整摞重排：每条基线与堆叠偏移同步赋值，
        // 键盘升起时整摞在键盘顶之上按序错开、收起落回基线。
        toast.bindKeyboardAvoidance(bottomConstraint: bottomConstraint, container: container)
        restack(slots: slots, newView: toast, in: container, baseConstant: baseConstant)
        // 8-8：VoiceOver 播报——toast 仅为普通 UIView + UILabel 时 VoiceOver
        // 用户可能错过反馈，显示时同步发 announcement（减动效与否同播）。
        // polish-p3-29：带动作时播报拼上动作名，读屏用户知道有入口可点。
        let announcement = (actionTitle != nil && action != nil)
            ? String(format: NSLocalizedString("toast.announcement_with_action_format", comment: ""), message, actionTitle ?? "")
            : message
        UIAccessibility.post(notification: .announcement, argument: announcement)
        // 审计 2026-11-02 弹窗组：到点闭包改 [weak toast]——旧强持有会把已被
        // 新 toast 清掉的旧视图再留 2 秒（且到点闭包可能误触已复用的视图层级）；
        // 弱持有下旧视图提前移除后到点闭包为空操作。（阴影/描边不补，属样式 token。）
        toast.alpha = 0
        toast.bearyFadeIn()
        toast.scheduleDismiss(after: displayDuration(for: message, hasAction: hasAction))
    }

    /// 服务端错误 toast（唯一拼装处）：优先服务端 message，其次 error，
    /// 都没有才用调用方的本地化兜底文案。兜底文案由调用方以
    /// NSLocalizedString 字面量传入，i18n 目录核对不丢键。
    static func showError(in container: UIView, message: String?, error: String?, fallback: String) {
        show(in: container, message: message.nonBlank ?? error.nonBlank ?? fallback.nonBlank ?? fallback)
    }

    /// 整摞紧凑重排：槽位按现有基线自下而上排（基线越大越靠下），
    /// 从容器基线起逐条赋底约束基线与堆叠偏移，条间恒隔 8。
    /// view 为 nil 的槽位是新条（顶替时占被顶替条的上下序，否则
    /// sortBase 最小落最上方）。新条须已接键盘避让，保留条的
    /// 基线／偏移同步更新，键盘态随即按新值重算。
    fileprivate static func restack(slots: [(view: BearyFloatingBar?, sortBase: CGFloat)],
                                    newView: BearyFloatingBar, in container: UIView,
                                    baseConstant: CGFloat) {
        // 同一拍连出时各条可能还没布局、高为 0，先落一拍再量高。
        if container.bounds.width > 0, container.bounds.height > 0 {
            container.layoutIfNeeded()
        }
        var cursor = baseConstant
        for slot in slots.sorted(by: { $0.sortBase > $1.sortBase }) {
            let view = slot.view ?? newView
            view.moveBottom(toConstant: cursor, stackOffset: baseConstant - cursor)
            cursor -= view.bounds.height + 8
        }
    }

    /// U9 展示时长分档（按文案字符数，CJK 每字计 1）：短文案沿用旧 2.0s，
    /// 中长文案给足读完时间，长文案再延长一档；r27-10：带动作入口时取字数档
    /// 与动作档（保底 4.0s）的大值——短文案的重试钮也有时间点到；无动作时
    /// 各档数值与旧版逐字一致。fileprivate：发布 pill 的失败态同款分档。
    /// 第十轮：带动作且 VoiceOver 开启时延长到 8.0s——读屏用户需要时间找到、
    /// 聚焦并激活操作钮；8.0s 为动作档 4.0s 的两倍，可调。
    fileprivate static func displayDuration(for message: String, hasAction: Bool = false) -> TimeInterval {
        let base: TimeInterval
        if message.count <= 20 {
            base = 2.0
        } else if message.count <= 40 {
            base = 3.0
        } else {
            base = 4.0
        }
        if hasAction, UIAccessibility.isVoiceOverRunning {
            return 8.0
        }
        return hasAction ? max(base, 4.0) : base
    }

    /// 挂 window 的调用解析宿主：window 本身找不到底栏、恒落弹窗档
    /// -32，站在主页面时会低 44 压进底栏带。无模态盖住 Chrome 时
    /// 改挂 Chrome 视图（走主页面档、与删除撤销条同容器可叠放）；
    /// 有模态盖住时留 window（弹窗档 -32 本就对，不进模态视图
    /// 免得 sheet 内安全区把落点抬高）；非 window 容器原样返回。
    fileprivate static func resolvedContainer(_ container: UIView) -> UIView {
        guard let window = container as? UIWindow,
              let root = window.rootViewController else { return container }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        return top is BearyChromeViewController ? top.view : container
    }

    /// 右内缩：常规 20；主页面 ＋钮可见时扩到钮左缘外 8（钮底在
    /// 安全区上 80、顶 136，toast 底 76 与钮同带，长文案右端会压钮）。
    /// 发布 pill／删除撤销条同带同口径，共用本值。
    fileprivate static func trailingInset(for container: UIView) -> CGFloat {
        chromeViewController(for: container)?.toastFabTrailingInset(in: container) ?? 20
    }

    /// 落点计算：只认“容器页是 Chrome 子页”这一条——模态页的 parent 链
    /// 到不了 Chrome，落 -32；Chrome 子页则读 Chrome 当前 chrome 态。
    /// 未布局（高为 0）或无 window 时回落 -32，不产野值。
    /// fileprivate：toast／发布 pill／删除撤销条同落点同基线
    /// （批3 1B）：栏藏起（alpha 0＋下移 transform）时也按栏的
    /// layout 顶沿留位，浮层悬在栏将回到的位置上方、不落进底栏带
    /// （旧固定常数落点的语义，改由同一函数按实际栏几何算）；几何
    /// 暂不可得（无 window／未布局／栏 bounds 为 0）但 Chrome 与栏
    /// 都在时，按栏几何指标回落保留位，不落 -32 压进底栏带，与旧
    /// 存在性判断落固定常数的语义一致。
    fileprivate static func bottomConstant(for container: UIView) -> CGFloat {
        let fallback: CGFloat = -32
        guard let chrome = chromeViewController(for: container) else { return fallback }
        let reserveFallback = chrome.floatingReserveBottomConstant()
        guard container.bounds.height > 0, container.window != nil,
              let top = chrome.toastObstructionTop(in: container) else {
            return reserveFallback ?? fallback
        }
        let safeBottomY = container.bounds.height - container.safeAreaInsets.bottom
        let constant = top - 12 - safeBottomY
        return constant < 0 ? constant : (reserveFallback ?? fallback)
    }

    /// 响应链找容器所属 VC（子视图→父视图→根视图→VC）。
    private static func viewController(for view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let current = responder {
            if let vc = current as? UIViewController { return vc }
            responder = current.next
        }
        return nil
    }

    /// parent 链上找 Chrome：子页（addChild 挂进 Chrome 的页、Chrome 自身）
    /// 能找到；模态页（present 出来的，parent 为 nil）找不到，回落 -32。
    private static func chromeViewController(for container: UIView) -> BearyChromeViewController? {
        var vc = viewController(for: container)
        while let current = vc {
            if let chrome = current as? BearyChromeViewController { return chrome }
            vc = current.parent
        }
        return nil
    }
}

/// 底部浮层基类（收口第 4 项）：toast／发布 pill／删除撤销条共用
/// 一份落点安装（居中＋两侧留白＋右端避 ＋钮＋底约束）、键盘避让
/// （基线＋堆叠偏移，键盘升起整摞上移、收起落回）与 L1 影跟随；
/// 三条只留各自内容与显隐。堆叠槽位语义在 BearyToast.show／
/// BearyDeleteUndoBar.show 的 slots 排序里（撤销条在下、动作条在上，
/// 顶替占旧槽位、新条落最上方），本类只承接槽位赋值 moveBottom。
/// RefreshFailedBanner 是顶部常驻条、落点体系不同，不并入（只登记）。
class BearyFloatingBar: UIView {

    /// 无键盘基线（底栏／-32 回落，见 BearyToast.bottomConstant）；
    /// 整摞重排时同步更新（见 moveBottom），键盘态在其上叠加。
    fileprivate var baseBottomConstant: CGFloat = -32
    /// 叠在保留条上方时的堆叠偏移：键盘落点同样减它，键盘升起后
    /// 叠放条与底位条仍错开 8，不落一线。
    private var stackOffset: CGFloat = 0
    private weak var floatingContainer: UIView?
    private var bottomConstraint: NSLayoutConstraint?
    /// 压住本条的键盘在 container 坐标系中的顶边；nil = 无键盘
    /// 压条（未弹出、已收起、或悬浮键盘悬在条上方未压住）。
    private var keyboardTopInContainer: CGFloat?
    /// 最近一帧键盘帧（container 坐标）：整摞重排后基线带上移，
    /// 靠它重判悬浮键盘是否压住新位置，不只在通知拍判一次。
    private var lastKeyboardFrameInContainer: CGRect?

    /// 落点安装：居中（右端避 ＋钮时降为 defaultHigh，短文案仍居中、
    /// 长文案左移／换行不压钮）＋左留白 20＋右内缩（trailingInset
    /// 同口径）＋底约束钉安全区底加 bottomConstant。调用方先把条
    /// 加进容器并 bringSubviewToFront，本方法只装约束、回底约束。
    @discardableResult
    func installFloating(in container: UIView, bottomConstant: CGFloat) -> NSLayoutConstraint {
        let trailing = BearyToast.trailingInset(for: container)
        let center = centerXAnchor.constraint(equalTo: container.centerXAnchor)
        if trailing > 20 { center.priority = .defaultHigh }
        let bottom = bottomAnchor.constraint(
            equalTo: container.safeAreaLayoutGuide.bottomAnchor,
            constant: bottomConstant)
        NSLayoutConstraint.activate([
            center,
            leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 20),
            trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -trailing),
            bottom,
        ])
        // Every installed floating bar must remain restackable, including
        // publish pills that intentionally do not bind keyboard notifications.
        self.bottomConstraint = bottom
        floatingContainer = container
        baseBottomConstant = bottomConstant
        return bottom
    }

    /// 键盘避让接线：存基线与底部约束，读一次键盘当前态（键盘可能
    /// 在条出现前就已升起——通知不会重播，故不能只等通知；
    /// keyboardLayoutGuide 的 layoutFrame 在键盘已升起时即为当前
    /// 键盘帧，补上这一拍），随后用键盘通知跟随位置变化。
    /// deinit 时注销，不留野观察者。发布 pill 不接线（编辑器退出时
    /// 才露出、键盘随编辑器收走，落点即无键盘基线）。
    func bindKeyboardAvoidance(bottomConstraint: NSLayoutConstraint, container: UIView,
                               stackOffset: CGFloat = 0) {
        baseBottomConstant = bottomConstraint.constant
        self.stackOffset = stackOffset
        self.bottomConstraint = bottomConstraint
        floatingContainer = container
        let guideFrame = container.keyboardLayoutGuide.layoutFrame
        lastKeyboardFrameInContainer = guideFrame.height > 0 ? guideFrame : nil
        keyboardTopInContainer = lastKeyboardFrameInContainer.flatMap {
            keyboardTopToAvoid(frameInContainer: $0, container: container)
        }
        applyKeyboardAvoidance()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(keyboardDidChange(_:)),
                           name: UIResponder.keyboardWillShowNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidChange(_:)),
                           name: UIResponder.keyboardWillHideNotification, object: nil)
        center.addObserver(self, selector: #selector(keyboardDidChange(_:)),
                           name: UIResponder.keyboardWillChangeFrameNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func keyboardDidChange(_ notification: Notification) {
        guard let container = floatingContainer, superview != nil else { return }
        if notification.name == UIResponder.keyboardWillHideNotification {
            lastKeyboardFrameInContainer = nil
            keyboardTopInContainer = nil
        } else if let frameValue = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue {
            // 与编辑器 applyKeyboard 同口径：from: nil 即按 window 坐标换算。
            let inContainer = container.convert(frameValue.cgRectValue, from: nil)
            lastKeyboardFrameInContainer = inContainer
            keyboardTopInContainer = keyboardTopToAvoid(frameInContainer: inContainer,
                                                         container: container)
        }
        var duration: TimeInterval = 0.25
        var curveRaw: UInt = 0
        if let userInfo = notification.userInfo {
            if let d = userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double {
                duration = d
            }
            if let c = userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber {
                curveRaw = c.uintValue
            }
        }
        if UIAccessibility.isReduceMotionEnabled {
            applyKeyboardAvoidance()
            container.layoutIfNeeded()
        } else {
            // 2026-11-05 M5：布局一次落到目标，视觉过渡只用 transform。
            // 先读当前视觉位置（presentation 层含在途动画），再落布局、
            // 由旧位置起播回 0；连续键盘事件每次都从实际视觉位置重算，
            // 中断也不留残余偏移。模型值起播时即为 .identity，播完自然清零。
            // 本体出入场只动 alpha，不与这里的 transform 冲突。
            let hadFrame = frame.height > 0
            let oldVisualY = layer.presentation()?.frame.minY ?? frame.minY
            applyKeyboardAvoidance()
            container.layoutIfNeeded()
            guard hadFrame else { return }
            let dy = oldVisualY - frame.minY
            guard dy != 0 else { return }
            transform = CGAffineTransform(translationX: 0, y: dy)
            let options = UIView.AnimationOptions(rawValue: curveRaw << 16)
            UIView.animate(withDuration: duration, delay: 0,
                           options: [options, .beginFromCurrentState], animations: { [weak self] in
                self?.transform = .identity
            })
        }
    }

    /// 键盘帧是否真压住本条基线位置：贴底键盘与悬浮／分体键盘同判——
    /// 帧与容器相交、横向与条重叠、纵向压到条基线带（基线底减条高
    /// 至基线底）才避让，取键盘顶。悬浮键盘悬在条上方不抬条（免把条
    /// 顶到屏中）；收起终帧在屏外不相交，同判为无。条未布局时横向
    /// 按重叠、条高取固有高兜底 44。
    private func keyboardTopToAvoid(frameInContainer frame: CGRect,
                                    container: UIView) -> CGFloat? {
        guard frame.intersects(container.bounds) else { return nil }
        let barFrame = convert(bounds, to: container)
        if barFrame.width > 0, frame.maxX <= barFrame.minX || frame.minX >= barFrame.maxX {
            return nil
        }
        let safeBottomY = container.bounds.height - container.safeAreaInsets.bottom
        let restingBottom = safeBottomY + baseBottomConstant
        let barHeight = bounds.height > 0 ? bounds.height
            : max(intrinsicContentSize.height, 44)
        guard frame.minY < restingBottom, frame.maxY > restingBottom - barHeight else {
            return nil
        }
        return frame.minY
    }

    /// 落点 = min(基线, 键盘顶之上 12pt 再减堆叠偏移)：键盘顶更高
    /// （Y 更小）时取键盘，否则维持基线；无键盘时恒为基线。
    /// 仅改 constant，不触布局本身；初次调用时只设值、不强制布局，
    /// 由系统下一布局拍统一生效。
    private func applyKeyboardAvoidance() {
        guard let container = floatingContainer, let constraint = bottomConstraint else { return }
        var constant = baseBottomConstant
        if let top = keyboardTopInContainer {
            let safeBottomY = container.bounds.height - container.safeAreaInsets.bottom
            constant = min(constant, top - 12 - safeBottomY - stackOffset)
        }
        constraint.constant = constant
    }

    /// 整摞重排赋值：基线与堆叠偏移同步换新，键盘态随即重算。
    fileprivate func moveBottom(toConstant constant: CGFloat, stackOffset: CGFloat) {
        baseBottomConstant = constant
        self.stackOffset = stackOffset
        // 基线带随堆叠上移后，用最近键盘帧重判是否压住新位置
        // （悬浮键盘只压上层条时，初绑按未堆叠基线判会漏）。
        if let container = floatingContainer, let frame = lastKeyboardFrameInContainer {
            keyboardTopInContainer = keyboardTopToAvoid(frameInContainer: frame,
                                                         container: container)
        }
        applyKeyboardAvoidance()
    }

    /// 浮层圆角：默认半高药丸；撤销条多行时封顶，覆写本值。
    var floatingCornerRadius: CGFloat { bounds.height / 2 }

    /// L1 影跟随：高变（多行／字号）时影形圆角随 floatingCornerRadius
    /// 重 apply，宽变只跟 shadowPath；高不变不重建子层。子类在
    /// layoutSubviews 末尾调本方法，深浅切换由本类统一重刷。
    private var shadowedHeight: CGFloat = 0
    func refreshFloatingShadow() {
        guard bounds.height > 0 else { return }
        if bounds.height != shadowedHeight {
            shadowedHeight = bounds.height
            BearyShadow.applyL1(to: self, cornerRadius: floatingCornerRadius)
        } else {
            BearyShadow.updateLayeredShadow(on: self)
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            shadowedHeight = 0
            refreshFloatingShadow()
        }
    }
}

/// 统一 toast 视图本体：类型即身份（show 先清同容器旧 toast 时以此识别，
/// 不占 tag、不与 Feed 的 991/992 号 tag 冲突）。
/// 视觉清单第 12 项：玻璃已撤（玻璃范围 Token 只允许栏/菜单，Toast 不在内），
/// 改实色 surface3 底；文字仍走 ink（深浅两色下均可读）、字号与内边距不动；
/// 容器不参与触摸（瞬时提示不应吞掉下方内容的点按）。注：2026-10-29 玻璃批
/// 之前是实色 ink 底，本支未恢复 ink 底——动态 ink 在深色下近白，配 ink 文字
/// 会看不清，surface3 是两色下都可读的实色兜底。
private final class BearyToastView: BearyFloatingBar {

    private let label = UILabel()
    /// U9 动作入口：仅 actionTitle 与 action 双全时建钮；无动作时恒 nil，
    /// 视图外观与约束与旧版逐项一致。
    private var actionButton: UIButton?
    private var actionHandler: (() -> Void)?
    /// 是否带动作入口（opt-B19：无动作新条不得顶掉它）。
    var hasActionEntry: Bool { actionButton != nil }
    /// 到点淡出任务（R3-23 P2-03）：去重命中续时须能取消旧任务，
    /// 故不用一次性 asyncAfter 闭包。
    private var dismissWorkItem: DispatchWorkItem?

    /// 排到点淡出（重排先取消旧任务）：show 首排与去重续时共用。
    func scheduleDismiss(after delay: TimeInterval) {
        dismissWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.bearyFadeOutAndRemove()
        }
        dismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    init(message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        super.init(frame: .zero)
        backgroundColor = BearyColors.surface3
        // 悬浮 toast 走 L1 三层暖灰影（2026-12-14 统一口径，旧 hairline
        // 单层作废）；圆角半高随 bounds，首次 layoutSubviews 时 apply
        // （init 时 bounds 为零，影形算不出）。
        // U9：有动作入口时容器须接点按（仅钮本身可点）；无动作时保持旧版
        // 不参与触摸，瞬时提示不吞下方内容的点按。
        if let actionTitle = actionTitle, let action = action {
            isUserInteractionEnabled = true
            actionHandler = action
            let button = BearyHit44Button(type: .system)
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(actionTitle, for: .normal)
            button.titleLabel?.font = BearyDynamicType.buttonCompactFont()
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.setTitleColor(BearyColors.ink, for: .normal)
            // R3-23 P2-01 同类：单独聚焦动作钮时 hint 带正文语境，
            // label 保持短动作名不拼全文。
            button.accessibilityLabel = actionTitle
            button.accessibilityHint = message
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
            actionButton = button
        } else {
            isUserInteractionEnabled = false
        }
        translatesAutoresizingMaskIntoConstraints = false
        label.text = message
        label.font = BearyDynamicType.toastFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        if let button = actionButton {
            addSubview(button)
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
                label.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -12),
                button.centerYAnchor.constraint(equalTo: centerYAnchor),
                button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            ])
        } else {
            NSLayoutConstraint.activate([
                label.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
                label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
                label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
                label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            ])
        }
    }

    /// U9：点动作先撤 toast（到点闭包弱持有旧视图，撤后为空操作，不会
    /// 二次清理），再执行回调；动效只走既有 alpha 淡入淡出，不新增。
    @objc private func actionTapped() {
        // 回调立即执行（点按即终态），条本身 micro 淡出后摘除。
        // 先摘回调防淡出期间二次点按重复执行；触摸不锁，淡出中
        // 点按落在下方内容不被条吞掉（point(inside:) 只认钮区）。
        guard let handler = actionHandler else { return }
        actionHandler = nil
        if window != nil {
            bearyFadeOutAndRemove(duration: BearyMotion.micro)
        } else {
            removeFromSuperview()
        }
        handler()
    }

    /// U9：有动作时仅钮区接点按，pill 其余区域继续透传、不吞下方点按；
    /// 无动作时容器本身不参与触摸（isUserInteractionEnabled=false，hit-test
    /// 不到本视图，本分支不生效）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let button = actionButton {
            // polish-p3-29：动作钮热区扩到至少 44×44（视觉不变），
            // 扩区仍只限钮周，不吞 pill 其余区域的点按。
            return BearyHit44.expandedRect(for: button.frame).contains(point)
        }
        return false
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        // 阴影在 bounds 外：clipsToBounds 会裁掉阴影，故不裁剪；label 内缩 18/10，无溢出。
        clipsToBounds = false
        refreshFloatingShadow()
    }
}

// MARK: - 发布后台化底部 pill（Threads Posting/Posted 同款位置）

/// 发布后台化底部 pill：底贴底栏顶沿之上 12pt（落点走 BearyToast.bottomConstant 并保留栏位，见 show；
/// 栏藏起时 pill 仍悬在栏将回到的位置上方 12pt、不盖栏；找不到 Chrome
/// 时回落安全区常数）、同 surface3 底、ink 字、14pt medium、10/18 内边距、
/// 半高圆角、L1 三层影；宽度按内容定（2026-11-17，见 init 内 stack 约束）。
/// 结构：文案 label（进行中「正在发布…」）＋ 底部 2pt 进度条（track
/// BearyColors.line、fill ink，内缩 14pt、底边之上 6pt，避开 pill 圆角）；
/// 成功时 fill 走满、对勾 +「已发布」，2.0s 后淡出；失败时文案换调用方传的
/// 现有失败文案、进度条隐去，按文案长度分档（同 BearyToast.displayDuration）
/// 后淡出。无点按回调时 isUserInteractionEnabled = false，不吞下方点按；
/// 发布中心设了点按回调后（多篇并行时点开状态表）pill 接点按。
/// 减动效时直现直消、进度直设终值；VoiceOver 在各态切换时播报文案，进度到
/// 25%／50%／75% 节点时各播报一次（不逐字节播报）。
/// 同容器已有 pill 时 show 先移除旧 pill（新任务接管）；视图从容器移除后
/// 全部更新为空操作。键盘不避让：pill 在编辑器退出时才露出，键盘随编辑器
/// 一起收走，落点即无键盘基线。
enum BearyPublishPill {

    static func show(in rawContainer: UIView) -> BearyPublishPillView {
        let container = BearyToast.resolvedContainer(rawContainer)
        for oldPill in container.subviews where oldPill is BearyPublishPillView {
            oldPill.removeFromSuperview()
        }
        let pill = BearyPublishPillView()
        container.addSubview(pill)
        container.bringSubviewToFront(pill)
        // 落点与 toast 同一函数（bottomConstant）同基线：栏藏起时
        // 仍按栏 layout 顶沿留位、悬在栏将回到的
        // 位置上方 12pt，不落进底栏带（旧固定常数落点的语义，现按
        // 实际栏几何算，底栏几何变时自动跟）；找不到 Chrome／栏未建
        // 时回落 -32，与旧回落一致。＋钮相邻：右内缩走 installFloating
        // 的 toast 同口径避让，长失败文案左移／换行不压钮。
        // 已有 toast/撤销条时 pill 叠其上方 8pt，不同高重叠（R3-06-M04）；
        // 基线记入 baseBottomConstant，后续新条入槽时按此排序。
        if container.bounds.width > 0 { container.layoutIfNeeded() }
        let occupied = container.subviews
            .filter { $0 is BearyToastView || $0 is BearyDeleteUndoBar }
            .reduce(CGFloat(0)) { $0 + $1.bounds.height + 8 }
        let pillConstant = BearyToast.bottomConstant(for: container) - occupied
        pill.installFloating(in: container, bottomConstant: pillConstant)
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("publish.publishing", comment: ""))
        pill.alpha = 0
        pill.bearyFadeIn()
        return pill
    }
}

/// 发布 pill 视图本体（类型即身份，show 以此识别同容器旧 pill）。
/// 多篇并行时标题报篇数（「正在发布 N 篇」，见 setTitle），点按打开
/// 发布中心的状态表（见 setTapHandler）；不设点按回调时沿用旧版
/// 不参与触摸，不吞下方点按。
final class BearyPublishPillView: BearyFloatingBar {

    private let label = UILabel()
    private let checkView = UIImageView()
    private let trackView = UIView()
    private let fillView = UIView()
    private var fillWidthConstraint: NSLayoutConstraint?
    private var progress: Double = 0
    private var lastAnnouncedMilestone = 0
    private var dismissed = false
    /// 点按回调（发布中心设）：非空时 pill 接点按，打开状态表。
    private var tapHandler: (() -> Void)?

    init() {
        super.init(frame: .zero)
        backgroundColor = BearyColors.surface3
        // 悬浮发布 pill 走 L1 三层暖灰影（2026-12-14 统一口径，旧
        // hairline 单层作废）；圆角半高随 bounds，首次 layoutSubviews
        // 时 apply（init 时 bounds 为零）。
        isUserInteractionEnabled = false
        translatesAutoresizingMaskIntoConstraints = false

        label.text = NSLocalizedString("publish.publishing", comment: "")
        label.font = BearyDynamicType.toastFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = BearyColors.ink
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false

        checkView.image = BearyIconImages.image(named: "icon_check", pointSize: 15)
        checkView.tintColor = BearyColors.ink
        checkView.isHidden = true
        checkView.translatesAutoresizingMaskIntoConstraints = false

        trackView.backgroundColor = BearyColors.line
        trackView.translatesAutoresizingMaskIntoConstraints = false
        fillView.backgroundColor = BearyColors.ink
        fillView.translatesAutoresizingMaskIntoConstraints = false

        let stack = UIStackView(arrangedSubviews: [checkView, label])
        stack.axis = .horizontal
        stack.spacing = BearySpace.iconTextGap
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(trackView)
        addSubview(fillView)
        let fillWidth = fillView.widthAnchor.constraint(equalToConstant: 0)
        fillWidthConstraint = fillWidth
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            // 按内容定宽（2026-11-17）：两侧用等式钉死，pill 宽 = 内容宽 + 36；
            // 之前用 ≥/≤ 不等式，pill 宽无等式定死，布局按最大可宽拉满屏
            // （BearyToastView 的 label 是等式钉死，故 toast 一直是收窄的）。
            // 最宽仍受 show 的容器两侧 ≥20/≤-20 夹住，超长文案换行不溢出。
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            checkView.widthAnchor.constraint(equalToConstant: 15),
            checkView.heightAnchor.constraint(equalToConstant: 15),
            trackView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.cardInset),
            trackView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.cardInset),
            trackView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.tightGap),
            trackView.heightAnchor.constraint(equalToConstant: 2),
            fillView.leadingAnchor.constraint(equalTo: trackView.leadingAnchor),
            fillView.bottomAnchor.constraint(equalTo: trackView.bottomAnchor),
            fillView.heightAnchor.constraint(equalToConstant: 2),
            fillWidth,
        ])
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
        trackView.layer.cornerRadius = 1
        fillView.layer.cornerRadius = 1
        clipsToBounds = false
        fillWidthConstraint?.constant = trackView.bounds.width * CGFloat(progress)
        refreshFloatingShadow()
    }

    /// 标题：单篇「正在发布…」，多篇「正在发布 N 篇」（发布中心在任务
    /// 起止时同步）；文案不变时不重设、不重复播报。
    func setTitle(_ text: String) {
        guard superview != nil, !dismissed else { return }
        guard label.text != text else { return }
        label.text = text
        if tapHandler != nil { accessibilityLabel = text }
        UIAccessibility.post(notification: .announcement, argument: text)
    }

    /// 点按回调：设了即接点按（打开状态表），撤了即恢复不参与触摸；
    /// 手势只加一次，回调为空时动作为空操作。
    func setTapHandler(_ handler: (() -> Void)?) {
        tapHandler = handler
        isUserInteractionEnabled = handler != nil
        isAccessibilityElement = handler != nil
        accessibilityTraits = handler != nil ? .button : []
        accessibilityLabel = handler != nil ? label.text : nil
        label.isAccessibilityElement = handler == nil
        if handler != nil, gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) != true {
            addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(pillTapped)))
        }
    }

    @objc private func pillTapped() {
        tapHandler?()
    }

    override func accessibilityActivate() -> Bool {
        guard tapHandler != nil else { return false }
        pillTapped()
        return true
    }

    /// 进度 0...1：调用方按真实上传字节比喂；animated 只在收尾走满时用，
    /// 上传途中的每次回调都直设（回调本身即动画，不叠加 0.25s 补间）。
    /// 读屏：进度越过 25%／50%／75% 节点时各播报一次「正在发布，已完成 X%」，
    /// 单次大跳变只播报所到的最高节点，不逐字节播报。
    func setProgress(_ value: Double, animated: Bool) {
        guard superview != nil, !dismissed else { return }
        progress = value.clampedToUnit
        let crossedMilestone = [25, 50, 75]
            .filter { Double($0) / 100 <= progress && $0 > lastAnnouncedMilestone }
            .max()
        if let milestone = crossedMilestone {
            lastAnnouncedMilestone = milestone
            UIAccessibility.post(notification: .announcement, argument: String(format: NSLocalizedString("publish.progress_announcement", comment: ""), milestone))
        }
        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(withDuration: BearyMotion.normal) {
                self.layoutIfNeeded()
            }
        } else {
            layoutIfNeeded()
        }
    }

    /// 成功：进度走满、只留对勾（结果已在时间线可见，不再弹成功文案），2.0s 后淡出移除。
    func finishSuccess() {
        guard superview != nil, !dismissed else { return }
        progress = 1
        label.isHidden = true
        checkView.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString("composer.voice.saved", comment: ""))
        if UIAccessibility.isReduceMotionEnabled {
            trackView.alpha = 0
            fillView.alpha = 0
            layoutIfNeeded()
        } else {
            UIView.animate(withDuration: BearyMotion.normal) {
                self.trackView.alpha = 0
                self.fillView.alpha = 0
                self.layoutIfNeeded()
            }
        }
        scheduleDismiss(after: 2.0)
    }

    /// 失败：文案换调用方传的现有失败文案、进度条隐去，按文案长度分档后淡出移除。
    func finishFailure(message: String) {
        guard superview != nil, !dismissed else { return }
        label.text = message
        UIAccessibility.post(notification: .announcement, argument: message)
        if UIAccessibility.isReduceMotionEnabled {
            trackView.alpha = 0
            fillView.alpha = 0
            layoutIfNeeded()
        } else {
            UIView.animate(withDuration: BearyMotion.normal) {
                self.trackView.alpha = 0
                self.fillView.alpha = 0
                self.layoutIfNeeded()
            }
        }
        scheduleDismiss(after: BearyToast.displayDuration(for: message))
    }

    private func scheduleDismiss(after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.dismiss()
        }
    }

    /// 立即淡出移除（新任务接管旧 pill 时调）；重复调用为空操作。
    func dismiss() {
        guard !dismissed else { return }
        dismissed = true
        bearyFadeOutAndRemove()
    }
}

// MARK: - 删除撤销条（数据同步审阅 #9）

/// 删除撤销条：surface3 pill，文案＋撤销钮，5 秒到期自动消失；
/// 单槽，只留最近一次删除，同容器内旧条先撤。样式与 BearyToast
/// 统一：14pt 文案（toastFont）、撤销钮 14pt semibold（与 toast
/// 动作钮同 buttonCompactFont）、左右内边距 18、上下 compactInset；
/// 撤销钮 44 热区由条高容纳（钮上下不出条），单行条高 44。
/// 落点与 BearyToast 同款（见 bottomConstant），右端同避 ＋钮。
final class BearyDeleteUndoBar: BearyFloatingBar {
    /// 撤销保留时长（秒）：删除是整篇操作，5 秒够点、又不长占底部。
    static let undoSeconds: TimeInterval = 5

    private let messageLabel = UILabel()
    private let undoButton = UIButton(type: .system)
    private var dismissWorkItem: DispatchWorkItem?
    /// dismissed 只表撤销已消费；到期淡出中撤销钮仍可点（见 dismiss）。
    private var dismissed = false
    private var isFadingOut = false
    private var onUndo: (() -> Void)?

    init(message: String, undoTitle: String, onUndo: @escaping () -> Void) {
        self.onUndo = onUndo
        super.init(frame: .zero)
        backgroundColor = BearyColors.surface3
        // 悬浮撤销条走 L1 三层暖灰影（2026-12-14 统一口径）；影子层在
        // bounds 外，masksToBounds 须关，文案／撤销钮内缩不溢出圆角。
        layer.masksToBounds = false
        messageLabel.text = message
        messageLabel.font = BearyDynamicType.toastFont()
        messageLabel.textColor = BearyColors.ink
        // 审查批2-35：文案多行＋跟字号，大字号下不单行截断。
        messageLabel.numberOfLines = 0
        messageLabel.adjustsFontForContentSizeCategory = true
        undoButton.setTitle(undoTitle, for: .normal)
        // R3-23 P2-01：单独聚焦撤销钮时 hint 带删除正文语境，
        // label 保持短撤销名不拼全文（announcement 已拼正文）。
        undoButton.accessibilityLabel = undoTitle
        undoButton.accessibilityHint = message
        undoButton.setTitleColor(BearyColors.ink, for: .normal)
        undoButton.titleLabel?.font = BearyDynamicType.buttonCompactFont()
        undoButton.titleLabel?.adjustsFontForContentSizeCategory = true
        undoButton.addTarget(self, action: #selector(undoTapped), for: .touchUpInside)
        undoButton.bearyAddPressFeedback()
        translatesAutoresizingMaskIntoConstraints = false
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        undoButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(messageLabel)
        addSubview(undoButton)
        NSLayoutConstraint.activate([
            messageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            messageLabel.topAnchor.constraint(equalTo: topAnchor, constant: BearySpace.compactInset),
            messageLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -BearySpace.compactInset),
            undoButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            undoButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            // 44 热区不出条：钮上下夹在条内，条高随之至少 44。
            undoButton.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
            undoButton.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            undoButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            undoButton.leadingAnchor.constraint(greaterThanOrEqualTo: messageLabel.trailingAnchor, constant: 12),
        ])
    }

    required init?(coder: NSCoder) { return nil }

    /// 多行时封顶圆角，避免整条变大胶囊；单行仍是半高药丸。
    override var floatingCornerRadius: CGFloat {
        min(bounds.height / 2, BearyCorners.single * 2)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = floatingCornerRadius
        refreshFloatingShadow()
    }

    /// 在容器底部弹出；同容器内旧的撤销条先撤掉（单槽）。
    static func show(in rawContainer: UIView, message: String, undoTitle: String, onUndo: @escaping () -> Void) {
        let container = BearyToast.resolvedContainer(rawContainer)
        // 同容器旧撤销条先撤（单槽），新条占其槽位；无动作 toast
        // 让位给撤销条（新反馈接管），带动作 toast 保留。整摞按
        // 现有上下序紧凑重排（见 BearyToast.restack）：撤销条在下、
        // 动作条在上时新撤销条仍在下、动作条随新高上移，不压叠
        // 也不留旧撤销条的空档。
        let baseConstant = BearyToast.bottomConstant(for: container)
        var slots: [(view: BearyFloatingBar?, sortBase: CGFloat)] = []
        var replacedUndo = false
        for old in container.subviews {
            if let pill = old as? BearyPublishPillView {
                slots.append((pill, pill.baseBottomConstant))
            } else if let oldBar = old as? BearyDeleteUndoBar {
                if !replacedUndo {
                    replacedUndo = true
                    slots.append((nil, oldBar.baseBottomConstant))
                }
                oldBar.removeFromSuperview()
            } else if let toast = old as? BearyToastView {
                if toast.hasActionEntry {
                    slots.append((toast, toast.baseBottomConstant))
                } else {
                    toast.removeFromSuperview()
                }
            }
        }
        if !replacedUndo {
            slots.append((nil, -CGFloat.greatestFiniteMagnitude))
        }
        let bar = BearyDeleteUndoBar(message: message, undoTitle: undoTitle, onUndo: onUndo)
        container.addSubview(bar)
        container.bringSubviewToFront(bar)
        let bottom = bar.installFloating(in: container, bottomConstant: baseConstant)
        bar.bindKeyboardAvoidance(bottomConstraint: bottom, container: container)
        BearyToast.restack(slots: slots, newView: bar, in: container, baseConstant: baseConstant)
        bar.scheduleAutoDismiss()
        // 审查批2-35：读屏播报删除结果（撤销钮随后可达）；拼动作名，
        // 与普通 toast 带动作播报同口径。
        UIAccessibility.post(notification: .announcement, argument: String(
            format: NSLocalizedString("toast.announcement_with_action_format", comment: ""),
            message, undoTitle))
        bar.alpha = 0
        bar.bearyFadeIn()
    }

    @objc private func undoTapped() {
        guard !dismissed else { return }
        dismissed = true
        dismissWorkItem?.cancel()
        removeFromSuperview()
        onUndo?()
    }

    private func scheduleAutoDismiss() {
        let workItem = DispatchWorkItem { [weak self] in self?.dismiss() }
        dismissWorkItem = workItem
        // 审查批2-35：VoiceOver 开启时延长到 3 倍，给读屏用户留操作时间。
        let seconds = UIAccessibility.isVoiceOverRunning ? Self.undoSeconds * 3 : Self.undoSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: workItem)
    }

    /// 到期淡出：不置 dismissed，淡出期间点撤销仍生效（undoTapped
    /// 摘条＋回调，淡出 completion 随后为空操作）。
    private func dismiss() {
        guard !dismissed, !isFadingOut else { return }
        isFadingOut = true
        bearyFadeOutAndRemove()
    }
}

// MARK: - UIViewController 共享轻提示

/// 各页原私有的 showToast 薄包装收敛到此处（2026-11-22）：本体只是包一层
/// BearyToast.show(in: view, message:)，4 个逐字相同的包装直接删掉，调用点
/// 不动、走本方法；带 toastOverride 的两页（私信会话列表、通知页）把各自的
/// override 作可选参数传进来——设了 override 时 toast 改投指定闭包（消息页
/// 容器转投当前可见页），无 override 时与原来的一行包装行为一致。
/// showToastAfterClose（编辑器）不在此列：它挂 presenting 方视图，有意不同。
extension UIViewController {

    func showToast(message: String, toastOverride: ((String) -> Void)? = nil) {
        if let override = toastOverride {
            override(message)
            return
        }
        BearyToast.show(in: view, message: message)
    }
}
