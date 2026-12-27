import UIKit
import Lottie

// O-2 拆分：启动面纱与启动登录（自 SceneDelegate.swift 纯搬移，零行为变化）

/// 监听只属于本次启动遮罩。换根等未走正常清场的路径由 deinit 兜底。
private final class LaunchVeilView: UIView {
    var motionObserver: NSObjectProtocol?

    deinit {
        if let motionObserver { NotificationCenter.default.removeObserver(motionObserver) }
    }
}

extension BearyChromeViewController {

    /// 秒开-启动瘦身：启动期 /me 调度（viewDidLoad 里 showPage 之前调用）。
    /// 首页已删，首屏观察者随之取消，只留 3 秒兜底工作项；触发后清掉，不留常驻监听。
    func scheduleDeferredStartupMe() {
        let item = DispatchWorkItem { [weak self] in self?.fireStartupMeIfNeeded() }
        startupMeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: item)
    }

    /// 秒开-启动瘦身：启动期 /me 唯一触发点（首屏信号、3 秒兜底共用）。
    /// 原 viewDidLoad 直发版的审计 P1-7 原因 toast 逻辑原样保留在 completion 里；
    /// 登录态变迁本身仍走 refreshMe → onUserChanged，与旧口径一致，只是更晚发生。
    func fireStartupMeIfNeeded() {
        guard !startupMeFired, !startupMeResolved else { return }
        startupMeFired = true
        startupMeWorkItem?.cancel()
        startupMeWorkItem = nil
        // 审计 P1-7：冷启动 /me 带原因 401（封禁/踢下线/过期）时，登录态变迁
        // 已由 refreshMe 的 authFailure 分支处理（清用户态、翻登录 chrome），
        // 此处只把服务端 message 透传为 toast；无 message 时按 reason 给兜底文案。
        SessionManager.shared.refreshMe { [weak self] result in
            BearyVoiceRecovery.resumeForLocalOwner()
            guard case .failure(.authFailure(let reason, let message)) = result else { return }
            let text: String
            if let m = message.nonBlank {
                text = m
            } else if reason == "banned" {
                text = NSLocalizedString("account.switch.banned", comment: "")
            } else if reason == "kicked" {
                text = NSLocalizedString("account.switch.kicked", comment: "")
            } else {
                text = BearyRepeatedCopy.sessionExpiredRelogin
            }
            DispatchQueue.main.async { [weak self] in self?.showToast(message: text) }
        }
    }

    /// 文字启动图 veil：挂首帧画面（网页 launchVeil 口径：全屏 bg 底、中心偏上 43% 处；
    /// 深浅由当前 trait 定，无 App 级深浅覆写）。Lottie 画布 2135×360 透明底，veil 的 BearyColors.bg 作底色承接。
    /// 播放不在此触发：Lottie 在 viewDidAppear 的 runLaunchVeilIfNeeded 里起播，
    /// 避免首帧与出现时机错开。动画在 viewDidAppear 跑（见 runLaunchVeilIfNeeded 新链路）。
    func installLaunchVeil() {
        guard launchVeilView == nil, !launchVeilPlayed else { return }
        let veil = LaunchVeilView()
        // N35：手动主题冷启不闪——veil 在 viewDidLoad 装、view 未进
        // window，trait 是系统值；手动深/浅须按存档主题解析首帧，
        // 先 override 再设底色/选标语资产。跟随系统时不 override。
        // 系统 LaunchScreen 本身不读存档、仍随系统（iOS 限制），
        // 本修只保证 App 首帧 veil 与手动主题一致。
        switch BearyTheme.mode {
        case "dark": veil.overrideUserInterfaceStyle = .dark
        case "light": veil.overrideUserInterfaceStyle = .light
        default: break
        }
        veil.backgroundColor = BearyColors.bg
        // 启动 veil 穿透修复：veil 铺满全屏，旧口径 isUserInteractionEnabled = false
        // （88 包 H4，为解决“挡住点击”而关掉）会让动画期间的点按穿透到底层
        // 底栏／列表——画面上还是启动动画，手指已能点中看不见的按钮，
        // 可能误建日记或误触入口。故 veil 必须可交互以截住点按，但不能长期
        // 拦截：点按即跳过（见 handleLaunchVeilTap），第一次点击只结束 veil，
        // 不触发底层任何操作；veil 清掉后手势随视图移除，之后点按正常落到底层。
        veil.isUserInteractionEnabled = true
        veil.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleLaunchVeilTap(_:))))
        veil.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(veil)
        NSLayoutConstraint.activate([
            veil.topAnchor.constraint(equalTo: view.topAnchor),
            veil.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            veil.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            veil.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // 标语宽度（107 修复，按屏宽分档，不再 360 一刀切）：
        // 旧口径 min(max(W-64,200),360) 在手机上根本碰不到上限（390-64=326），
        // 在 iPad/大屏上反而把标语压成屏宽三成；且停留帧图是 1920×1080 全幅渲染
        // （墨迹占图宽 89.9%、图高仅 18.1%），以 aspectFit 塞进 2135×360 画布框时
        // 按高适配只剩约 1/3 宽——390 屏上墨迹只剩约 88×10pt，这就是 107 真机
        // “一行很小的细线字”的确定性来源之一（静帧路径）。
        // 新口径：手机档屏宽 - 40；大屏档屏宽 × 0.72、上限 880；高恒按画布比走。
        // 例：390→350×59.0（墨迹约 331×36、线宽约 1.8pt）；430→390×65.8；
        // 820→590×99.6（墨迹约 558×61、线宽约 3.0pt）；1180→850×143.3
        // （墨迹约 803×88、线宽约 4.4pt）。线宽由资产笔宽（10.5–11/2135）定，
        // 手机档线宽仍约 1.8pt——若仍嫌细，须改资产笔宽，尺寸档解决不了。
        let baseWidth = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let sloganWidth: CGFloat = baseWidth <= 500 ? max(baseWidth - 40, 260) : min(baseWidth * 0.72, 880)
        let sloganHeight = sloganWidth * 360 / 2135
        let dark: Bool
        switch BearyTheme.mode {
        case "dark": dark = true
        case "light": dark = false
        default: dark = traitCollection.userInterfaceStyle == .dark
        }
        let slogan: UIView
        if UIAccessibility.isReduceMotionEnabled {
            // 减动效：不播 Lottie，直接挂停留帧 53 静帧（不是末帧 89，末帧是空白）。
            // 107 修复：静帧图改 aspectFill + 裁边——图高方向上下空白带被裁掉，
            // 墨迹竖向中心（图高 49.3%）落在框中心附近、墨迹竖向区间（图高
            // 40.3%–58.4%）完全落在可视带内，墨迹宽度回到约 90% 框宽，与 Lottie
            // 路径（墨迹占画布宽 94.5%）基本对齐；旧 aspectFit 是静帧变小的根因。
            let imageView = UIImageView(image: Self.sloganHoldImage(dark: dark))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            slogan = imageView
        } else {
            // 审计动效组：106KB 标语 JSON 不再主线程同步解析——先挂帧 53
            // 静帧占位（与旧解析失败兜底同一张图），后台线程解析后再换；
            // 解析失败则静帧即最终兜底，并记一行反馈日志（旧失败分支同款）。
            let imageView = UIImageView(image: Self.sloganHoldImage(dark: dark))
            imageView.contentMode = .scaleAspectFill
            imageView.clipsToBounds = true
            slogan = imageView
        }
        slogan.isUserInteractionEnabled = false
        slogan.translatesAutoresizingMaskIntoConstraints = false
        veil.addSubview(slogan)
        NSLayoutConstraint.activate([
            slogan.centerXAnchor.constraint(equalTo: veil.centerXAnchor),
            slogan.widthAnchor.constraint(equalToConstant: sloganWidth),
            slogan.heightAnchor.constraint(equalToConstant: sloganHeight),
            // 网页 launchVeil：标语中心落在 43% 高度处。注意：centerY 是位置属性，
            // 只能配另一位置属性——配 .height（尺寸属性）会在 viewDidLoad 直接抛
            // NSInvalidArgumentException 致 SIGABRT（65 包闪退根因，崩溃日志实证）。
            // veil 铺满 view（top = view.top），故 veil.bottom 在 view 坐标系里即 veil 高，
            // centerY = 0.43 × bottom 与原意图完全等价。
            NSLayoutConstraint(item: slogan, attribute: .centerY, relatedBy: .equal,
                               toItem: veil, attribute: .bottom, multiplier: 0.43, constant: 0),
        ])
        launchVeilView = veil
        launchVeilSloganView = slogan
        veil.motionObserver = NotificationCenter.default.addObserver(
            forName: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil, queue: .main
        ) { [weak self, weak veil] _ in
            // 首次出现前和冷锁等待期不揭开，起播时会重新读取系统设置。
            guard let self, let veil, self.launchVeilView === veil,
                  self.launchVeilPlayed || self.launchVeilRevealing,
                  !BearyAppLockManager.shared.isColdLocked,
                  UIAccessibility.isReduceMotionEnabled else { return }
            self.topLogoButton?.alpha = 1
            self.removeLaunchVeil()
        }
        // 审计动效组：后台解析标语 Lottie（见上）——起播前完成即换上 Lottie
        // 视图；起播后/已清掉则丢弃结果，静帧继续作兜底，不闪换。
        if !UIAccessibility.isReduceMotionEnabled {
            let placeholder = slogan
            let darkValue = dark
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let animation = Self.sloganAnimation(dark: darkValue) else {
                    BearyAppLog.event("launch veil lottie parse failed")
                    return
                }
                DispatchQueue.main.async {
                    guard let self = self, !self.launchVeilPlayed, !self.launchVeilRevealing,
                          self.launchVeilView != nil, self.launchVeilSloganView === placeholder,
                          let veil = self.launchVeilView else { return }
                    let animationView = LottieAnimationView(animation: animation)
                    animationView.backgroundColor = .clear
                    animationView.contentMode = .scaleAspectFit
                    animationView.translatesAutoresizingMaskIntoConstraints = false
                    animationView.isUserInteractionEnabled = false
                    placeholder.removeFromSuperview()
                    veil.addSubview(animationView)
                    NSLayoutConstraint.activate([
                        animationView.centerXAnchor.constraint(equalTo: veil.centerXAnchor),
                        animationView.widthAnchor.constraint(equalToConstant: sloganWidth),
                        animationView.heightAnchor.constraint(equalToConstant: sloganHeight),
                        NSLayoutConstraint(item: animationView, attribute: .centerY, relatedBy: .equal,
                                           toItem: veil, attribute: .bottom, multiplier: 0.43, constant: 0),
                    ])
                    self.launchVeilSloganAnimation = animationView
                    self.launchVeilSloganView = animationView
                }
            }
        }
        view.bringSubviewToFront(veil)
        // 107 修复：删掉 install 时起算的 6 秒绝对兜底——它按 viewDidLoad 计时，
        // 若 viewDidAppear 来得稍迟就会在动画中途清 veil（旧 4 秒截断的前科即
        // 如此）。正常兜底改由 run 里按起播时刻 + 动画时长建（见
        // runLaunchVeilIfNeeded）；此处只留一道 10 秒最后一道兜底，且仅当起播
        // 从未发生（viewDidAppear 始终没来）时才清 veil，绝不截断进行中的动画。
        let lastResort = DispatchWorkItem { [weak self, weak veil] in
            guard let self, let veil, self.launchVeilView === veil, !self.launchVeilPlayed,
                  !self.launchVeilRevealing, !BearyAppLockManager.shared.isColdLocked else { return }
            self.removeLaunchVeil()
        }
        launchVeilLastResort = lastResort
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: lastResort)
    }

    /// 标语 Lottie：深浅两版分别取 keep_v3_dark / keep_v3_light。
    /// Resources 入包为平铺（与 LottieEmotes 同款口径），故 forResource
    /// 不带目录名；加载失败返回 nil，调用方走帧 53 静帧兜底。
    static func sloganAnimation(dark: Bool) -> LottieAnimation? {
        let name = dark ? "keep_v3_dark" : "keep_v3_light"
        guard let path = Bundle.main.path(forResource: name, ofType: "json") else { return nil }
        return LottieAnimation.filepath(path)
    }

    /// 减动效静帧：停留帧 53 的渲染（keep_v3_hold_light/dark.png），与 Lottie
    /// markers 的 `complete`（53 帧）同帧；末帧 89 是空白，绝不能作静帧。
    static func sloganHoldImage(dark: Bool) -> UIImage? {
        if let cached = BearyFirstScreenImagePredecode.cachedHoldImage(dark: dark) {
            return cached
        }
        let name = dark ? "keep_v3_hold_dark" : "keep_v3_hold_light"
        guard let path = Bundle.main.path(forResource: name, ofType: "png") else { return nil }
        return UIImage(contentsOfFile: path)
    }

    /// 文字 veil 动画链：Lottie 播完（入场＋停留＋退场，末两帧空白）→
    /// revealHomeWithLaunchVeil 做 veil 原地淡出 0.38s 露主页。
    /// 减动效：静帧已挂好，直接揭开，无错峰。只播一次。
    /// 冷启动判定：install 只在 viewDidLoad 跑一次、launchVeilPlayed 守卫、
    /// veil 清掉后 viewDidAppear 重进不再触发；热启动（前后台切换、modal 回落）
    /// 不经过本函数重播，sceneDidBecomeActive 亦不触 veil。
    /// 冷启动锁解锁后补跑被推迟的 veil 起播（SceneDelegate 锁回调接线）。
    func startDeferredLaunchVeil() {
        guard launchVeilDeferredAfterUnlock else { return }
        launchVeilDeferredAfterUnlock = false
        runLaunchVeilIfNeeded()
    }

    func runLaunchVeilIfNeeded() {
        guard !launchVeilPlayed, !launchVeilRevealing,
              let veil = launchVeilView, launchVeilSloganView != nil else { return }
        // 冷启动锁着时不起播：锁屏已盖住内容，veil 动画留到解锁后补跑；
        // 10 秒最后一道兜底一并取消（它只在“起播从未发生”时清 veil，锁着时
        // viewDidAppear 已来、兜底若跑会把 veil 清掉，补跑将 no-op，虽不透
        // 内容但丢了品牌动画，故锁着时取消兜底、解锁后正常起播）。
        if BearyAppLockManager.shared.isColdLocked {
            launchVeilDeferredAfterUnlock = true
            launchVeilLastResort?.cancel()
            launchVeilLastResort = nil
            return
        }
        launchVeilPlayed = true
        // 起播已发生，install 侧 10 秒最后一道兜底不再需要（其自身亦有
        // !launchVeilPlayed 守卫，此处取消只是不再留悬空任务）。
        launchVeilLastResort?.cancel()
        launchVeilLastResort = nil
        view.layoutIfNeeded()
        // 107 修复：起播时刻把 veil 重新提至最前——install 与 appear 之间若有
        // 懒建页 view 后加入（深链切页等），整页 view 会盖住 veil 使动画在
        // 不可见处空播；起播点重提一次封住这个口子（栏是小件，不受影响）。
        guard launchVeilView === veil, !launchVeilRevealing else { return }
        view.bringSubviewToFront(veil)
        if UIAccessibility.isReduceMotionEnabled {
            removeLaunchVeil()
            return
        }
        guard let animationView = launchVeilSloganAnimation, let animation = animationView.animation else {
            // Lottie 兜底静帧路径：107 修复——旧 0.4s 停留使静帧一闪而过，
            // 解析失败时用户只看到一闪的细线（且旧尺寸下本就极小），极易被
            // 读成“没有动画”；审查 G16 L15 把停留由 1.2s 改 0.6s（＋0.38s
            // 淡出揭开，总计约 0.98 秒 ≤1 秒），静帧本身仍是可见的标语而非一闪而过的残影。
            let hold = DispatchWorkItem { [weak self, weak veil] in
                guard let veil else { return }
                self?.revealHomeWithLaunchVeil(veil: veil)
            }
            launchVeilPlayTimeout = hold
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: hold)
            return
        }
        // 审查 G16 L15：冷启动 veil 缩至 ≤1 秒——Lottie 以 5 倍速播（89 帧 @30fps
        // 约 2.97 秒 → 约 0.59 秒）＋0.38 秒淡出揭开，总计约 0.97 秒；veil 本身
        // 保留，点按跳过与减动效跳过（见本函数开头的减动效早退与 handleLaunchVeilTap）不动。
        // 107 修复：起播显式归零 + 从动画首帧播起（旧代码只传了 fromFrame: 0，
        // 未显式复位 currentFrame/速度；任一残留态都会让逐笔描出从中断帧开始或
        // 以非提速跑完，用户侧即“没看到描出”）。
        // 另建起播相对兜底：有效播完时长 + 0.4s 淡出 + 1.0s 余量，到时 veil
        // 仍在且未在揭开中才补揭开——完成回调丢失/渲染卡住时 veil 不会
        // 久留；正常播完则完成回调先揭开，兜底因 veil 已空/揭开中而 no-op。
        animationView.currentFrame = animation.startFrame
        animationView.animationSpeed = 5
        let startFrame = animation.startFrame
        let endFrame = animation.endFrame
        let playDuration = max((endFrame - startFrame) / CGFloat(animation.framerate) / animationView.animationSpeed, 0)
        let timeout = DispatchWorkItem { [weak self, weak veil] in
            guard let veil else { return }
            self?.revealHomeWithLaunchVeil(veil: veil)
        }
        launchVeilPlayTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + playDuration + 1.4, execute: timeout)
        animationView.play(fromFrame: startFrame, toFrame: endFrame, loopMode: .playOnce) { [weak self, weak veil] _ in
            guard let veil else { return }
            self?.revealHomeWithLaunchVeil(veil: veil)
        }
    }

    /// 启动 veil 点按跳过：第一次点击只结束 veil，绝不穿透到底层。
    /// veil 可交互（见 installLaunchVeil），点按命中 veil 自身而非底层按钮；
    /// 此处不直接 remove，而是走与自然播完／起播兜底同一条 reveal→remove
    /// 解锁流程（0.38s 淡出、引导补触发），
    /// 不另起一条跳过路径。揭开进行中再次点按由 reveal 的
    /// launchVeilRevealing 守卫挡下（0.38s 淡出内点按仍被 veil 截住，不穿透）；
    /// veil 清掉后手势随视图移除，之后点按正常落到底层。
    /// 起播前点按（viewDidAppear 未到）同样走 reveal：remove 会取消两路兜底，
    /// 且 launchVeilView 已空使后续 runLaunchVeilIfNeeded no-op，不会重播。
    @objc func handleLaunchVeilTap(_ sender: UITapGestureRecognizer) {
        guard let veil = sender.view, !BearyAppLockManager.shared.isColdLocked else { return }
        revealHomeWithLaunchVeil(veil: veil)
    }

    /// veil 原地淡出 0.38s 露主页（动效叠加修复 2026-12-21）：
    /// 只播 veil 淡出一层——logo 与首屏卡在 veil 下已是终值，
    /// 不再同场淡入/上浮错峰（三层同场正是异向叠加感来源）；
    /// 时间线首载行错峰在 veil 在场时落终值不播（willDisplay 守卫），
    /// 数据在 veil 退完后才到时首载错峰正常播一层。
    /// 淡出完成 → removeLaunchVeil。揭开时机按时间走，绝不为等
    /// 内容加载而延长 veil。本函数只随 runLaunchVeilIfNeeded 跑一次。
    func revealHomeWithLaunchVeil(veil: UIView) {
        // 107 修复：起播完成回调与起播相对兜底只揭开一次（见 launchVeilRevealing）。
        guard launchVeilView === veil, !launchVeilRevealing else { return }
        launchVeilRevealing = true
        // 减动效：直出终值，不播淡出（自然起播路径已有早退，此处补点按路径）。
        if UIAccessibility.isReduceMotionEnabled {
            topLogoButton?.alpha = 1
            removeLaunchVeil()
            return
        }
        UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut], animations: {
            veil.alpha = 0
        }) { [weak self, weak veil] _ in
            guard let self, let veil, self.launchVeilView === veil, self.launchVeilRevealing else { return }
            self.removeLaunchVeil()
        }
    }

    func removeLaunchVeil() {
        // 先撤销本次所有权，再停动画。UIKit / Lottie 可在取消时同步或稍后回调。
        guard let veil = launchVeilView else { return }
        launchVeilView = nil
        if let owner = veil as? LaunchVeilView, let observer = owner.motionObserver {
            NotificationCenter.default.removeObserver(observer)
            owner.motionObserver = nil
        }
        // 107 修复：清 veil 时一并取消两路兜底任务，防悬空任务在 veil 已空后
        // 又触发一次揭开/清场（remove 本身幂等，但悬空任务无谓且难查）。
        launchVeilPlayTimeout?.cancel()
        launchVeilPlayTimeout = nil
        launchVeilLastResort?.cancel()
        launchVeilLastResort = nil
        launchVeilRevealing = false
        launchVeilDeferredAfterUnlock = false
        let animation = launchVeilSloganAnimation
        launchVeilSloganView = nil
        launchVeilSloganAnimation = nil
        veil.layer.removeAllAnimations()
        veil.removeFromSuperview()
        animation?.stop()
        // 已换根或尚未挂窗时不从旧容器弹层；正常首次出现仍走 viewDidAppear 补检。
        guard let window = viewIfLoaded?.window, window.rootViewController === self else { return }
        // veil 完成点（正常揭开／减动效／兜底三路汇合）：植物引导
        // 先弹，弹了本轮不查公告防叠弹；没弹才走公告栏（拉取每进程
        // 只发一次、重复调用走缓存）。
        if !BearyImportOnboarding.presentIfNeeded(from: self) {
            BearyAnnouncementCenter.shared.checkOnLaunch(from: self)
        }
    }
}
