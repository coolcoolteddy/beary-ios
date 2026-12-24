import UIKit
import LocalAuthentication

// ===== 冷启动生物识别锁 + 隐私遮罩（2026-10-31 Li 定，均仅 App）=====
// 锁：冷启动必锁；回前台按免验时长（2026-12-19 Li 定只两档：15 分钟默认／
// 立即验证），切后台超过免验时长回来重锁，划掉后台（进程被杀）即冷启动必锁。
// 走系统 LAContext 生物识别——iPhone 面容、
// iPad Air 5 触控指纹同一套代码，绝不写死 Face ID；失败走设备密码兜底
// （.deviceOwnerAuthentication：生物识别或设备密码均可）；取消/失败未通过时
// 一直停在锁屏，没有“跳过”按钮。锁屏与遮罩都是窗口级覆盖层，盖在一切内容
// 之上（包括 veil、modal、游客页），锁屏本身只放官方 logo 与解锁提示，
// 不含任何用户内容（无头像、无数字、无标题、无日记）。
// 遮罩：独立于锁开关（锁关了遮罩照样生效），但另有独立开关（默认开；
// 关了切后台不显示遮罩）。切后台时立即显示、回到 active 时
// 无验证直接撤掉——只防切换器快照偷看；回前台重锁由免验时长判定单独走。
// 开关默认关：用户在设置页“隐私与安全”手动开启后，下一次冷启动才锁；
// 开启/关闭操作本身都要先验一次生物识别（防已解锁手机被他人随手关掉）。
// 后端、网页端一字不动；生物识别数据不出设备（系统自己管）。

enum BearyAppLockSettings {
    static let defaultsKey = "beary_biometric_lock_enabled"

    /// 回前台免验时长（2026-12-19 Li 定只留两档）：15 分钟（默认）／立即验证。
    enum Grace: Int {
        case immediate = 0
        case fifteenMinutes = 900

        var title: String {
            switch self {
            case .immediate: return NSLocalizedString("settings.applock.grace_immediate", comment: "")
            case .fifteenMinutes: return NSLocalizedString("settings.applock.grace_fifteen", comment: "")
            }
        }
    }

    static let graceDefaultsKey = "beary_biometric_lock_grace_seconds"

    /// 免验档（默认 15 分钟；存量无值即默认档）。
    static var grace: Grace {
        let raw = UserDefaults.standard.object(forKey: graceDefaultsKey) as? Int
        return raw.flatMap(Grace.init(rawValue:)) ?? .fifteenMinutes
    }

    static func setGrace(_ grace: Grace) {
        UserDefaults.standard.set(grace.rawValue, forKey: graceDefaultsKey)
    }

    /// 锁屏说明句：随免验档走，锁屏与设置页口径一致。
    static var graceNote: String {
        switch grace {
        case .immediate: return NSLocalizedString("app_lock.grace_note_immediate", comment: "")
        case .fifteenMinutes: return NSLocalizedString("app_lock.grace_note_fifteen", comment: "")
        }
    }

    /// 开关值（默认关）。只读走 UserDefaults，写走 setEnabled（设置页已验身份后才调）。
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey, defaultValue: false)
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: defaultsKey)
        // 隐私 b：锁开关变化即同步补丁小组件快照（关锁清遮蔽时刻
        // 并全量重算恢复内容），不等回前台。
        BearyWidgetSnapshotWriter.applyAppLockStateImmediately()
        BearyWidgetSnapshotWriter.refresh()
        // 手表同口径：关锁恢复摘要、开锁按当前锁态重算，不等同步广播。
        BearyWatchBridge.shared.refresh(immediate: true)
    }

    // 隐私遮罩开关（2026-11-04 Li 定，独立于锁开关）：默认开；
    // 关了切后台不再显示遮罩。只读走 UserDefaults，写走 setMaskEnabled。
    static let maskDefaultsKey = "beary_privacy_mask_enabled"

    static var isMaskEnabled: Bool {
        UserDefaults.standard.bool(forKey: maskDefaultsKey, defaultValue: true)
    }

    static func setMaskEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: maskDefaultsKey)
    }

    /// 当前设备的生物识别名：面容识别 / 触控 ID / Optic ID；无生物识别时回落“生物识别”。
    /// 文案一律由此出，iPad 上绝不写成仅面容。
    static var biometryName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return NSLocalizedString("app_lock.face_id", comment: "")
        case .touchID: return NSLocalizedString("app_lock.touch_id", comment: "")
        case .opticID: return "Optic ID"
        default: return NSLocalizedString("app_lock.biometrics", comment: "")
        }
    }

    /// 开关是否可开：只有设备已录入生物识别才可开。未录入时设置页置灰并给原因，不硬开。
    static var availability: (available: Bool, reason: String?) {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            return (true, nil)
        }
        let reason: String
        switch error?.code {
        case LAError.biometryNotEnrolled.rawValue:
            reason = String(format: NSLocalizedString("app_lock.biometry_not_enrolled", comment: ""), biometryName)
        case LAError.biometryNotAvailable.rawValue:
            reason = NSLocalizedString("app_lock.biometry_not_available", comment: "")
        case LAError.passcodeNotSet.rawValue:
            reason = NSLocalizedString("app_lock.passcode_not_set", comment: "")
        default:
            reason = NSLocalizedString("app_lock.biometry_unavailable", comment: "")
        }
        return (false, reason)
    }

    /// 设备验证是否可用（生物识别或设备密码任一）：都没设时 evaluate 必失败，
    /// 注销等再验证流程据此改走邮箱验证码，不让用户撞死胡同（2026-12-20 D19）。
    static var canEvaluateDeviceOwnerAuth: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    /// 验证结论（批3 6B）：主动取消与真失败分开——取消静默、
    /// 失败轻提示。系统取消（来电打断等）与 App 主动取消同归
    /// cancelled，不怪用户；其余未通过（没认出来、密码错、
    /// 锁定、未录入等）归 failed。
    enum EvaluateOutcome {
        case granted
        case cancelled
        case failed
    }

    /// 通用验证入口（设置页开关操作复用）：生物识别或设备密码均可，取消/失败返回 false。
    static func evaluate(reason: String, completion: @escaping (Bool) -> Void) {
        evaluateOutcome(reason: reason) { completion($0 == .granted) }
    }

    static func evaluateOutcome(reason: String,
                                completion: @escaping (EvaluateOutcome) -> Void) {
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
            let outcome: EvaluateOutcome
            if success {
                outcome = .granted
            } else if let laError = error as? LAError,
                      laError.code == .userCancel
                        || laError.code == .systemCancel
                        || laError.code == .appCancel {
                outcome = .cancelled
            } else {
                outcome = .failed
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }

    /// 暗格／上锁验证失败的统一轻提示（批3 6B）：取消不调本方法。
    static func showVerificationFailedToast() {
        BearyToast.showInForegroundWindow(
            message: NSLocalizedString("app_lock.verification_failed_short", comment: ""))
    }
}

final class BearyAppLockManager {
    static let shared = BearyAppLockManager()

    /// 本次进程是否正处冷启动锁中（解锁成功后即 false；回前台重锁不置此位，
    /// veil 起播只认冷启动）。
    private(set) var isColdLocked = false
    /// 最近一次真进后台的时刻（sceneDidEnterBackground 记；下拉通知中心等
    /// 只 resignActive 不进后台不记，免验计时不被打断误触发）。单调时钟
    /// （ContinuousClock 含休眠时长）：改系统时间回拨绕不过免验计时。
    private var backgroundedAt: ContinuousClock.Instant?
    /// 进后台的墙钟时刻（与 backgroundedAt 同点记录）：小组件遮蔽
    /// 时刻＝此值＋免验时长，写进快照供时间线到点切换占位。
    private var backgroundedAtDate: Date?
    /// 冷启动解锁完成后的回调（容器接：补跑被推迟的 veil 起播）。
    var onUnlocked: (() -> Void)?
    /// 每次解锁（冷启动＋暖重锁）都跑的回调（容器接：补跑排队的
    /// 深链落点）。onUnlocked 跑完即置 nil，暖重锁解锁靠这一条，
    /// 否则锁定时排队的快速记录落点永远等不到执行。
    var onEveryUnlock: (() -> Void)?

    /// 隐私 b：锁屏是否正挂着（冷启动／回前台重锁未解）。
    var isLocked: Bool { lockOverlay != nil }

    /// 隐私 b：小组件遮蔽时刻（毫秒）。未开锁或前台已解锁为 nil；
    /// 锁屏挂着为 0（立即遮蔽）；后台免验期内为后台时刻＋免验时长
    /// （与 App 回前台重锁同一口径，宽限内小组件照常、到点占位）。
    var widgetRedactAfterMs: Int? {
        guard BearyAppLockSettings.isEnabled else { return nil }
        if lockOverlay != nil { return 0 }
        guard let backgroundedAtDate = backgroundedAtDate else { return nil }
        let redactAt = backgroundedAtDate.addingTimeInterval(
            TimeInterval(BearyAppLockSettings.grace.rawValue))
        return Int(redactAt.timeIntervalSince1970 * 1000)
    }

    private var lockOverlay: UIView?
    private var lockStatusLabel: UILabel?
    private var lockUnlockButton: UIButton?
    /// 锁屏出现前 VoiceOver 的焦点元素（通常为冷启动前最后聚焦处；冷启动时常为 nil）。
    /// weak 持有：原元素失效即放弃返回，不强留。取焦点 API 与通知弹层同款 iOS 17 守门。
    private weak var lockPreviousFocusedElement: AnyObject?
    private var lockEvaluating = false
    private var shieldOverlay: UIView?

    private init() {}

    // MARK: - 冷启动锁

    /// 冷启动时调用（SceneDelegate willConnect，建窗后立即调）：开关开着才挂锁屏，
    /// 锁屏在同 runloop 内盖上窗口，首帧渲染前已盖住内容；随后立即发起验证。
    func installColdLockIfNeeded(on window: UIWindow) {
        installLockIfNeeded(on: window, isColdStart: true)
    }

    /// 真进后台时记时刻（SceneDelegate sceneDidEnterBackground 调）。
    /// 已在锁屏中不记：锁屏下切后台回来仍是同一把锁，不叠加计时。
    func noteEnteredBackground() {
        guard BearyAppLockSettings.isEnabled, lockOverlay == nil else { return }
        backgroundedAt = ContinuousClock().now
        backgroundedAtDate = Date()
        // 隐私 b：进后台即把遮蔽时刻写进小组件快照，时间线预生成
        // 到点占位条目；立即验证档遮蔽时刻即当下，后台即占位。
        // 同步补丁不等后台队列，防进程挂起前写不落盘。
        BearyWidgetSnapshotWriter.applyAppLockStateImmediately()
        // 立即验证档进后台即遮蔽手表快照；15 分钟档此刻未到点，
        // 快照带宽限截止（与小组件宽限同口径），手表到点自行遮蔽。
        BearyWatchBridge.shared.refresh(immediate: true)
    }

    /// 回前台重锁判定（SceneDelegate sceneWillEnterForeground 调）：
    /// 后台停留达到免验时长即挂锁屏验证；立即验证档停留任意时长都验；
    /// 15 分钟档未超时免验。进程被杀走冷启动锁，不经此处。
    func relockIfNeeded(on window: UIWindow) {
        guard BearyAppLockSettings.isEnabled, lockOverlay == nil,
              let backgroundedAt = backgroundedAt else { return }
        self.backgroundedAt = nil
        backgroundedAtDate = nil
        let elapsed = backgroundedAt.duration(to: ContinuousClock().now)
        guard elapsed >= .seconds(BearyAppLockSettings.grace.rawValue) else { return }
        installLockIfNeeded(on: window, isColdStart: false)
    }

    private func installLockIfNeeded(on window: UIWindow, isColdStart: Bool) {
        guard BearyAppLockSettings.isEnabled, lockOverlay == nil else { return }
        // 锁屏出现前先记焦点：覆盖层加进层级后当前焦点即被锁屏夺走，此时再记就晚了
        //（与通知弹层 show 时记 previousFocusedElement 同款做法）。
        if #available(iOS 17.0, *) {
            lockPreviousFocusedElement = UIAccessibility.focusedElement(using: nil) as? AnyObject
        }
        isColdLocked = isColdStart
        let overlay = makeLockOverlay()
        overlay.frame = window.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(overlay)
        window.bringSubviewToFront(overlay)
        lockOverlay = overlay
        // 隐私 b：锁屏挂上即同步剥离小组件快照（内容剥离＋遮蔽
        // 时刻为过去时刻＋清缩略图＋reload），桌面不残留解锁前渲染。
        BearyWidgetSnapshotWriter.applyAppLockStateImmediately()
        // 手表 20 篇摘要同刻遮蔽，不等下一次同步／启动刷新。
        BearyWatchBridge.shared.refresh(immediate: true)
        // VoiceOver：锁屏出现即聚焦“解锁”。下一 runloop 再发，等布局落位；
        // 若期间已解锁（lockOverlay 已置 nil）则不发。未开 VoiceOver 时 post 为空操作。
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.lockOverlay?.superview != nil,
                  let button = self.lockUnlockButton else { return }
            UIAccessibility.post(notification: .screenChanged, argument: button)
        }
        evaluateForUnlock()
    }

    /// N24：logo 定框高按当前资产宽高比（普通 620×220→28，
    /// 圣诞戴帽 620×272→约 34.7，与顶栏同值）；图缺失回落 28。
    private static func logoHeight(forWidth width: CGFloat, image: UIImage?) -> CGFloat {
        guard let image = image, image.size.width > 0 else { return 28 }
        return width * image.size.height / image.size.width
    }

    private func makeLockOverlay() -> UIView {
        let overlay = UIView()
        overlay.backgroundColor = BearyColors.bg
        // 默认 UIView 即拦截触摸：锁屏在时底下任何按钮都点不到（veil 本身
        // isUserInteractionEnabled=false，若锁屏不拦截，首页按钮会从锁屏下透出）。
        overlay.isUserInteractionEnabled = true
        // VoiceOver：锁屏为普通叠加层、非 VC，须显式声明模态，焦点才不越过
        // 覆盖层浏览到底下的内容（与通知弹层 overlayView 同款声明）。
        overlay.accessibilityViewIsModal = true
        overlay.accessibilityLabel = NSLocalizedString("app_lock.locked", comment: "")

        let logo = UIImageView(image: UIImage(named: BearyAssets.logoHorizontal))
        logo.contentMode = .scaleAspectFit
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.accessibilityLabel = "Beary"

        let name = BearyAppLockSettings.biometryName
        let title = UILabel()
        title.translatesAutoresizingMaskIntoConstraints = false
        // 审计-个人页设置：锁屏字号改 scaledFont（旧 15/13 写死，不跟系统字号）。
        title.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 15, weight: .semibold))
        title.adjustsFontForContentSizeCategory = true
        title.textColor = BearyColors.ink
        title.textAlignment = .center
        title.numberOfLines = 0
        title.text = String(format: NSLocalizedString("app_lock.unlock_with_biometry", comment: ""), name)

        let status = UILabel()
        status.translatesAutoresizingMaskIntoConstraints = false
        status.font = BearyDynamicType.secondaryFont()
        status.adjustsFontForContentSizeCategory = true
        status.textColor = BearyColors.gray
        status.textAlignment = .center
        status.numberOfLines = 0
        status.text = BearyAppLockSettings.graceNote
        lockStatusLabel = status

        let button = BearyButton(style: .secondaryOutline(.regular))
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(NSLocalizedString("app_lock.unlock", comment: ""), for: .normal)
        button.accessibilityLabel = NSLocalizedString("app_lock.unlock", comment: "")
        button.addTarget(self, action: #selector(lockUnlockButtonTapped), for: .touchUpInside)
        lockUnlockButton = button

        let stack = UIStackView(arrangedSubviews: [logo, title, status, button])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.lg
        stack.alignment = .center
        // 锁屏安全区滚动：内容改放安全区内的滚动列。空间足够时内容区与滚动视口
        // 等高、栈在内容区内居中（与旧居中布局同观感）；空间不足（横屏、窄窗口/
        // 分屏、最大字号加验证失败长文案）时内容区随栈长高、超出视口部分可滚动，
        // 解锁按钮始终可滚到，不再被居中布局上下同溢推出可见区。
        // 圆角/间距/颜色/字号一律不动：栈间距 16、左右 40、logo 79×28、按钮宽 220 均沿用旧值。
        let scrollView = UIScrollView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        let contentView = UIView()
        contentView.translatesAutoresizingMaskIntoConstraints = false
        overlay.addSubview(scrollView)
        scrollView.addSubview(contentView)
        contentView.addSubview(stack)
        // 750 优先级：栈高超内容区时上下贴边约束（必需）先胜出、内容区随栈长高；
        // 栈矮时内容区由“不低于视口高”撑满，居中约束生效、栈居中。
        // 同优先级的“内容区高 = 栈高”把内容区高度钉在最小可行值（视口高与栈高取大），
        // 避免仅用 ≥ 约束时内容区高度欠定。
        let stackCenterY = stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        stackCenterY.priority = .defaultHigh
        let contentHeightFitsStack = contentView.heightAnchor.constraint(equalTo: stack.heightAnchor)
        contentHeightFitsStack.priority = .defaultHigh
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 79),
            // N24：戴帽版画布更高（620×272），定框高按当前图宽高比推，
            // 熊字不被 aspectFit 压小；普通版仍 79×28。
            logo.heightAnchor.constraint(equalToConstant: Self.logoHeight(forWidth: 79, image: logo.image)),
            button.widthAnchor.constraint(equalToConstant: 220),
            scrollView.topAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: overlay.safeAreaLayoutGuide.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            contentView.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor),
            contentHeightFitsStack,
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stackCenterY,
            stack.topAnchor.constraint(greaterThanOrEqualTo: contentView.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 40),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -40),
        ])
        return overlay
    }

    @objc private func lockUnlockButtonTapped() {
        evaluateForUnlock()
    }

    private func evaluateForUnlock() {
        guard !lockEvaluating else { return }
        lockEvaluating = true
        let name = BearyAppLockSettings.biometryName
        BearyAppLockSettings.evaluate(reason: String(format: NSLocalizedString("app_lock.unlock_beary_with_biometry", comment: ""), name)) { [weak self] success in
            guard let self = self else { return }
            self.lockEvaluating = false
            if success {
                // 解锁成功 selection 最轻（2026-12-20 Li 批准）；取消/失败不震。
                // 只挂应用锁解锁，通用 evaluate 的设置/导出等验证不震。
                BearyHaptics.selection()
                self.unlock()
            } else {
                // 取消/失败都停在锁屏：不撤覆盖层、不放内容；只把提示换成可重试的文案。
                // （系统密码兜底已在 evaluatePolicy 内：生物识别失败后用户可选设备密码，
                // 只有最终仍未通过才走到这里。）
                // 审计-个人页设置：失败文案补设备密码入口（旧文案只说再试一次，
                // 未提示点“解锁”可改走设备密码）。
                self.lockStatusLabel?.text = NSLocalizedString("app_lock.verification_failed", comment: "")
                UIAccessibility.post(notification: .announcement,
                                     argument: NSLocalizedString("app_lock.verification_failed", comment: ""))
            }
        }
    }

    private func unlock() {
        guard let overlay = lockOverlay else {
            isColdLocked = false
            return
        }
        isColdLocked = false
        lockOverlay = nil
        backgroundedAt = nil
        backgroundedAtDate = nil
        // 隐私 b：解锁即重算小组件快照恢复内容（遮蔽时刻清 nil）。
        BearyWidgetSnapshotWriter.refresh()
        BearyWatchBridge.shared.refresh(immediate: true)
        lockStatusLabel = nil
        lockUnlockButton = nil
        let previousFocusedElement = lockPreviousFocusedElement
        lockPreviousFocusedElement = nil
        // VoiceOver 焦点恢复：覆盖层移除后，把焦点还给锁屏出现前记下的元素；
        // 冷启动时无原焦点（记下的是 nil）则发 screenChanged、由系统落到新页首个元素。
        // 未开 VoiceOver 时 post 为空操作。恢复挂在移除完成点，不在淡出动画中途抢焦点。
        let restoreVoiceOverFocus = {
            if let element = previousFocusedElement {
                UIAccessibility.post(notification: .layoutChanged, argument: element)
            } else {
                UIAccessibility.post(notification: .screenChanged, argument: nil)
            }
        }
        // 审计动效组：锁屏解锁补减动效分支——减动效时直出终值，不播 0.26s 淡出。
        if UIAccessibility.isReduceMotionEnabled {
            overlay.alpha = 0
            overlay.removeFromSuperview()
            restoreVoiceOverFocus()
        } else {
            UIView.animate(withDuration: BearyMotion.normal, animations: {
                overlay.alpha = 0
            }) { _ in
                overlay.removeFromSuperview()
                restoreVoiceOverFocus()
            }
        }
        // 审计-个人页设置：onUnlocked 调完置 nil。复核结论：容器接线确为
        // [weak chrome] 捕获（SceneDelegate），本处置 nil 属纵深防御——
        // 防 unlock 被重复触发时回调重跑（veil 起播只应跑一次）。
        let callback = onUnlocked
        onUnlocked = nil
        callback?()
        onEveryUnlock?()
    }

    // MARK: - 隐私遮罩（独立于锁开关）

    /// 切后台时立即显示：只放官方 logo 与纯色底，不含任何用户内容。
    /// 触发点在 sceneWillResignActive（快照拍下之前的最早信号），
    /// sceneDidEnterBackground 再补一次（幂等），确保切换器快照里是遮罩。
    func installShield(on window: UIWindow) {
        // 2026-11-04 隐私遮罩开关：关了不显示遮罩（默认开，保持现行行为）。
        guard BearyAppLockSettings.isMaskEnabled else { return }
        // 隐私遮罩是 Plus 权益（2026-12-11 Li 定）：免费（含已开遮罩的存量
        // 用户、游客）停遮罩；开关值保留，开通后自动恢复（存量保留口径，
        // 设置隐私页同口径：进页/撞门都不清存储值，显示态为开关值 && Plus）。
        guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else { return }
        if let existing = shieldOverlay {
            if existing.window === window {
                window.bringSubviewToFront(existing)
                return
            }
            // 残留引用：旧遮罩已不在本窗口层级里（层级重建等）——丢掉重建，
            // 避免“引用非空、屏上无遮罩、新遮罩又建不出来”的 stale 态。
            existing.removeFromSuperview()
            shieldOverlay = nil
        }
        let shield = UIView()
        shield.backgroundColor = BearyColors.bg
        shield.isUserInteractionEnabled = true
        let logo = UIImageView(image: UIImage(named: BearyAssets.logoHorizontal))
        logo.contentMode = .scaleAspectFit
        logo.translatesAutoresizingMaskIntoConstraints = false
        logo.accessibilityLabel = "Beary"
        shield.addSubview(logo)
        NSLayoutConstraint.activate([
            logo.widthAnchor.constraint(equalToConstant: 79),
            logo.heightAnchor.constraint(equalToConstant: Self.logoHeight(forWidth: 79, image: logo.image)),
            logo.centerXAnchor.constraint(equalTo: shield.centerXAnchor),
            logo.centerYAnchor.constraint(equalTo: shield.centerYAnchor),
        ])
        shield.frame = window.bounds
        shield.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(shield)
        window.bringSubviewToFront(shield)
        shieldOverlay = shield
    }

    /// 回前台时无验证直接撤掉（遮罩只防切换器偷看；重锁判定走 relockIfNeeded）。
    /// 撤掉挂在两个点：sceneWillEnterForeground（真进后台再回来）与
    /// sceneDidBecomeActive（下拉通知中心/控制中心、切换器点回本卡等只走
    /// resignActive → becomeActive、根本不进后台的路）；后者缺了就会卡遮罩。
    func removeShield() {
        shieldOverlay?.removeFromSuperview()
        shieldOverlay = nil
    }
}
