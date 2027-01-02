import AppIntents
import UIKit
import CloudKit
import GoogleSignIn
import Lottie
import UserNotifications

// ===== 外观手动切换（审计 N3）：主题档位 → window.overrideUserInterfaceStyle =====
// 存档键 beary_theme_mode，值 system/light/dark；未知值按 system（跟随系统）处理。
private func bearyUserInterfaceStyle(forThemeMode mode: String) -> UIUserInterfaceStyle {
    switch mode {
    case "light": return .light
    case "dark": return .dark
    default: return .unspecified
    }
}

class SceneDelegate: UIResponder, UIWindowSceneDelegate, UNUserNotificationCenterDelegate {
    var window: UIWindow?

    // CK account changes invalidate process-wide sync state, not a specific
    // window. Lazy static registration remains alive across scene reconnects.
    private static let iCloudAccountChangedObserver = NotificationCenter.default.addObserver(
        forName: Notification.Name.CKAccountChanged, object: nil, queue: .main) { _ in
        BearySyncRouter.invalidateICloudRuns()
        BearySyncRouter.dropAllICloudTransports()
        BearyEntrySync.shared.kickForCurrentUser()
    }

    // The app supports one scene. A replacement connection may begin before
    // UIKit disconnects its predecessor; only the newest connection owns routes.
    // All access is on the main scene/notification lane.
    private static var currentSceneConnection: UUID?
    private var sceneConnection: UUID?
    private var ageActivation: UUID?
    private var ageRoutesDrained = false
    private var ageKeyboardVisible = false
    private weak var observedScene: UIScene?
    private var sceneObservationGeneration: UInt64 = 0
    private var sceneNotificationTokens: [NSObjectProtocol] = []
    private var quickWriteDarwinToken: UUID?
    private var captureDarwinToken: UUID?
    private var languageRefreshPending = false
    private static let composerClosedNotification = Notification.Name("bearyComposerClosedForLanguageRefresh")

    // Deliver after UIKit has completed the dismissal/child removal. The
    // scene still checks its current root and all surviving editors.
    static func composerClosedForLanguageRefresh() {
        DispatchQueue.main.async {
            BearyBroadcast.post(name: SceneDelegate.composerClosedNotification)
        }
    }

    private func isCurrentSceneObservation(_ generation: UInt64) -> Bool {
        guard let connection = sceneConnection else { return false }
        return observedScene != nil && sceneObservationGeneration == generation &&
            Self.currentSceneConnection == connection
    }

    private static func releaseSceneConnection(_ connection: UUID) {
        if currentSceneConnection == connection {
            BearyAppLockManager.shared.disconnect(connection)
            currentSceneConnection = nil
        }
    }

    var ownsHandoffRoute: Bool { isCurrentSceneObservation(sceneObservationGeneration) }
    var reviewConnection: UUID? { ownsHandoffRoute ? sceneConnection : nil }

    private func mayConsumeSceneRequest(coldStart: Bool) -> Bool {
        guard isCurrentSceneObservation(sceneObservationGeneration) else { return false }
        return coldStart || (observedScene?.activationState == .foregroundActive &&
            UIApplication.shared.applicationState == .active)
    }

    private func removeSceneObservers() {
        endAgeForeground(observedScene)
        if let connection = sceneConnection { Self.releaseSceneConnection(connection) }
        sceneConnection = nil
        languageRefreshPending = false
        sceneObservationGeneration &+= 1
        observedScene = nil
        sceneNotificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        sceneNotificationTokens.removeAll()
        if let token = quickWriteDarwinToken { BearyQuickWriteRequest.stopObservingDarwin(token: token) }
        if let token = captureDarwinToken { BearyCaptureRequest.stopObservingDarwin(token: token) }
        quickWriteDarwinToken = nil
        captureDarwinToken = nil
    }

    private func beginSceneObservation(_ scene: UIScene) -> UInt64 {
        removeSceneObservers()
        observedScene = scene
        let connection = UUID()
        sceneConnection = connection
        Self.currentSceneConnection = connection
        iCloudGateSheetShowing = false
        iCloudGateDismissedThisForeground = false
        iCloudGateRetryScheduled = false
        return sceneObservationGeneration
    }

    private func observeSceneNotification(_ name: Notification.Name, generation: UInt64,
                                          handler: @escaping (SceneDelegate) -> Void) {
        let token = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            guard let self, self.isCurrentSceneObservation(generation) else { return }
            handler(self)
        }
        sceneNotificationTokens.append(token)
    }

    private func applyPendingLanguageRefresh() {
        guard languageRefreshPending, isCurrentSceneObservation(sceneObservationGeneration),
              observedScene?.activationState == .foregroundActive,
              let window, let chrome = window.rootViewController as? BearyChromeViewController,
              chrome.splitComposerVC == nil, chrome.presentedComposer() == nil else { return }
        // Never dismiss an editor to apply language. Finishing a normal
        // save/publish/discard retains the existing exit and failure policy.
        languageRefreshPending = false
        // 已排通知正文与「写一笔」动作标题在排程／注册时写死语言：
        // 切语言后重注册类别＋强制重算，避免旧语言最长挂一个月。
        BearyLocalNotifications.registerCategories()
        BearyLocalNotifications.shared.refreshAll(force: true)
        Self.ageCoordinator?.leaveForeground()
        window.rootViewController = BearyChromeViewController()
        window.makeKeyAndVisible()
        BearyAppLockManager.shared.restoreCover(on: window)
        // 硬蹦补：语言切换整页替换，新根整级淡入一次（只 opacity，
        // 不走系统转场防快照残影；减动效直达终值）。
        if BearyMotion.animated(true), let rootView = window.rootViewController?.view {
            rootView.alpha = 0
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction],
                           animations: { rootView.alpha = 1 })
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        guard observedScene === scene else { return }
        // 首屏还没显示场景就断开：冷启区间在此收尾，不悬空。
        BearyPerf.endColdLaunch()
        removeSceneObservers()
    }

    deinit {
        // Fallback when an old delegate is released without disconnect.
        // Token-scoped main cleanup cannot erase a replacement scene's handler.
        if let connection = sceneConnection {
            DispatchQueue.main.async { SceneDelegate.releaseSceneConnection(connection) }
        }
        sceneNotificationTokens.forEach { NotificationCenter.default.removeObserver($0) }
        if let token = quickWriteDarwinToken {
            DispatchQueue.main.async { BearyQuickWriteRequest.stopObservingDarwin(token: token) }
        }
        if let token = captureDarwinToken {
            DispatchQueue.main.async { BearyCaptureRequest.stopObservingDarwin(token: token) }
        }
    }

    /// D22 指纹门确认弹窗状态：已弹出／本次前台已划掉（回前台
    /// 再弹）／锁屏等待重试已排。同步在确认前一直停着，弹窗
    /// 只是把选择递到用户面前，不弹也不丢待确认态。
    private var iCloudGateSheetShowing = false
    private var iCloudGateDismissedThisForeground = false
    private var iCloudGateRetryScheduled = false

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        #if DEBUG && targetEnvironment(simulator)
        if let scene = scene as? UIWindowScene, let probe = TodayPaper.sceneryWindow(in: scene) ?? BearyScreenshotSeed.twilightModalWindow(in: scene) {
            window = probe
            probe.makeKeyAndVisible()
            return
        }
        #endif
        // 冷启量测：willConnectTo 起、首屏首次显示收（见容器
        // viewDidAppear），进程内只记一次。
        BearyPerf.beginColdLaunch()
        // 前台通知横幅：未设 UNUserNotificationCenter delegate 时，iOS 对前台本地通知
        // 静默投递（无横幅、无声音），开发者模式的通知测试与 21:00 写日记提醒在用 App 时
        // 都看不到。SceneDelegate 随场景存活，直接作 delegate；只管展示方式，不动排程与权限。
        UNUserNotificationCenter.current().delegate = self
        // Install the saved language before constructing any localized notification categories.
        BearyAppLanguage.installBundleOverrideIfNeeded()
        // 长按通知「写一笔」动作类别：启动即注册，杀后台后长按也认。
        BearyLocalNotifications.registerCategories()
        // 离线 outbox（审阅 #3）：冷启动起连接监控，离线→在线自动补发排队意图。
        BearyOfflineOutbox.start()
        // Recovery is local, including when the user never starts a sync.
        if let admission = BearyTombstonePropagation.CleanupAdmission.captureCurrent() {
            let recoveryAccount = admission.account
            BearyEntrySync.shared.runTrashDiskWrite(accountId: recoveryAccount) {
                BearyTombstonePropagation.resumeTerminalPurges(accountId: recoveryAccount, admission: admission)
            }
        }
        // 主屏幕小组件：冷启动起订阅同步完成通知，快照写盘只走这三处刷新点
        // （另两处：回前台 sceneDidBecomeActive、/me 回包 onUserChanged）。
        BearyWidgetSnapshotWriter.startObserving()
        // 临时诊断（81 包，定根因后删除）：冷启动先记一行 launch，供下次启动判断上次是否卡在打开流程。
        DiagFile.mark("launch")
        // MetricKit 本地收集（第 8 条）：只收 crash/hang/launch 落本机，
        // 无上传路径；用户导出反馈包时才外发。开关关闭时不写入。
        BearyMetricKitCollector.start()
        // 反馈日志：生命周期只记固定事件名（不含任何用户内容）。
        BearyAppLog.event("app launch")
        // 埋点停发（纯本地定版）：不再上报 app_open，本地日志保留。
        // 登出队列补发（数据同步审阅 #8）：上次登出未落定的，下次启动补发。
        BearyLogoutQueue.flush()
        // 离线保存残留清扫与可重建缓存的备份排除仍按原前缀执行，
        // 但扫目录和 isExcludedFromBackup 改到后台，避免堵住首帧。
        BearyColdStartLaunch.prepareFilesystemInBackground()
        // 首屏启动静帧在后台预解码；主线程挂图时优先用已解码像素。
        BearyFirstScreenImagePredecode.start()
        guard let windowScene = scene as? UIWindowScene else {
            BearyPerf.endColdLaunch()
            return
        }
        let observationGeneration = beginSceneObservation(scene)
        observeAgeHost(generation: observationGeneration)

        window = UIWindow(windowScene: windowScene)
        // 外观手动切换（审计 N3）：建窗时读存档主题应用一次（未存档按 system 跟随系统）。
        window?.overrideUserInterfaceStyle = bearyUserInterfaceStyle(forThemeMode: UserDefaults.standard.string(forKey: BearyTheme.defaultsKey) ?? "system")
        // 顶栏玻璃底色兜底：窗口底色与容器 view 同为 BearyColors.bg（动态色，深浅自动跟随），
        // 避免顶栏玻璃透出未设底色的空窗口（见 viewDidLoad 注释，此为本轮灰顶栏的根因）。
        window?.backgroundColor = BearyColors.bg
        // 截图测试种子准备（仅 -BearyScreenshotPage 启动参数在位时生效）：
        // 必须在建窗／容器 viewDidLoad 之前立种子会话——各页首载在 viewDidLoad
        // 里按 currentUser 定桶，种子晚到一步首载就按游客走了，之后 /me 成功
        // 也不重载（见 BearyScreenshotSeed.prepareIfNeeded）；导航仍在建窗后
        // 由 applyIfNeeded 负责。无参数时 prepareIfNeeded 直接返回，生产不动。
        #if DEBUG
        BearyScreenshotSeed.prepareIfNeeded()
        #endif
        window?.rootViewController = BearyChromeViewController()
        guard let connection = sceneConnection, let newWindow = window,
              isCurrentSceneObservation(observationGeneration) else { return }
        BearyAppLockManager.shared.connect(connection, to: newWindow) { [weak self, weak newWindow] in
            guard let self, let newWindow else { return false }
            return self.isCurrentSceneObservation(observationGeneration) &&
                self.window === newWindow && self.observedScene === newWindow.windowScene
        }
        window?.makeKeyAndVisible()
        BearyAppLockManager.shared.restoreCover(on: newWindow)
        // D22 指纹门：换 Apple ID／删 iCloud 数据检出时弹确认
        // （现行确认底 sheet，不新设计）；冷启动探针在建窗后才
        // 回包，钩子先挂好不丢检出。
        BearyICloudAccountGate.onGateNeeded = { [weak self] _ in
            guard let self, self.isCurrentSceneObservation(observationGeneration) else { return }
            self.presentICloudGateIfNeeded()
        }
        // Apple ID 在系统设置里换掉即停引擎丢 transport，不等
        // CKSyncEngine 的 accountChange 事件慢慢到；下一轮 kick
        // 重建探针过指纹门，确认前不推不拉（D22）。
        _ = Self.iCloudAccountChangedObserver
        // 附属 store 损坏提示（2026-12-20 Li 定）：隔离发生时
        // 弹一次「部分数据读取失败，已保留原文件」；建窗前
        // 已检测到的挂在 pending 里，建窗后补弹。
        observeSceneNotification(BearyAuxStoreGuard.corruptNoticeName, generation: observationGeneration) { owner in
            guard let window = owner.window,
                  BearyAuxStoreGuard.consumePendingNotice() else { return }
            BearyToast.show(in: window, message: NSLocalizedString("store.corrupt_kept_original", comment: ""))
        }
        if isCurrentSceneObservation(observationGeneration), let window = window,
           BearyAuxStoreGuard.consumePendingNotice() {
            BearyToast.show(in: window, message: NSLocalizedString("store.corrupt_kept_original", comment: ""))
        }
        // 截图测试种子（仅 -BearyScreenshotPage 启动参数在位时生效）：
        // 离线种子数据＋测试导航；无参数时生产行为一字不动。
        #if DEBUG
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            BearyScreenshotSeed.applyIfNeeded(chrome: chrome)
        }
        #endif
        // 本地墓碑传播重试＋旧 PendingDelete 迁移（批1止血支3）：
        // 迁移写完墓碑后的界面清理走 Chrome 的 cleanupResumedDelete
        // （本方法是 SceneDelegate 的，清理 helper 在 Chrome 上，
        // 须经 rootViewController 取）。保留天数门控在此注入
        // （传播层编进单测 target、够不到 BearyPlusGate）。
        BearyTombstonePropagation.trashRetentionDaysProvider = {
            BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        }
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            BearyTombstonePropagation.retryPending(accountId: accountId, cleanup: { [weak chrome] entryId in
                guard let chrome = chrome else { return }
                chrome.cleanupResumedDelete(entryId: entryId)
            })
        }
        // RevenueCat 全替（2026-12-11 Li 定）：冷启动配好 SDK 并按当前登录态
        // 绑身份；续订／退款／过期由 RevenueCat 服务端推到 SDK，权益经 delegate
        // 更新，不再自搭 StoreKit 交易监听与服务端验单。
        // 纯游客延后 configure，不建匿名档案；已登录/曾登录冷启动
        // 照常 configure，续订等异步交易事件有人监听、权益不丢。
        // 纯游客进 Plus/登录页时由 refreshPlusStatus 补 configure。
        if SessionManager.shared.isLoggedIn || SessionManager.shared.hasPriorSession {
            BearyRevenueCat.configure()
        }
        // P0-3：App 级 reachability 随场景启动（唯一一份 NWPathMonitor；
        // 预取器复用同一份，不再自起。离线横幅由容器订阅变化驱动，
        // 见 BearyChromeViewController.buildOfflineBanner）。
        BearyReachability.shared.start()
        // 锁屏已在窗口可见前就位。解锁后补跑当前连接的 veil 和排队落点。
        if isCurrentSceneObservation(observationGeneration) {
            BearyAppLockManager.shared.onUnlocked = { [weak self] in
                guard let self, self.isCurrentSceneObservation(observationGeneration) else { return }
                let chrome = self.window?.rootViewController as? BearyChromeViewController
                chrome?.startDeferredLaunchVeil()
                chrome?.flushPendingDeepLink()
                chrome?.flushPendingOpenedFile()
            }
            // 暖重锁解锁后同样补跑排队的深链落点（快速记录等）；
            // onUnlocked 只在冷启动解锁跑一次，暖重锁走这一条。
            // 按当前 root 解析（语言切换换根后旧容器已释放，
            // 捕获旧 chrome 会让新容器的排队落点永远等不到补跑）。
            BearyAppLockManager.shared.onEveryUnlock = { [weak self] in
                guard let self, self.isCurrentSceneObservation(observationGeneration) else { return }
                let chrome = self.window?.rootViewController as? BearyChromeViewController
                chrome?.flushPendingDeepLink()
                chrome?.flushPendingOpenedFile()
                // 标记若在锁定时才写下、回前台消费已错过，解锁时补消费
                //（此时已解锁，落点直开编辑器；无标记时为空操作）。
                self.consumeQuickWriteRequest()
                self.consumeCaptureRequest()
                // 解锁后排空捕捉队列：锁着时分享进来的件此时建篇，
                // 角标与小组件随排空广播刷新。
                self.drainCaptureQueue()
                self.considerAgePresentation()
            }
        }
        // 语言切换（2026-11-19 七组版）：启动时装一次 Bundle 覆盖（上次切过
        // 简体中文后重开也要生效）；语言切档发广播后重建根界面，使走
        // Bundle 的文案刷新。不重跑冷启动锁与 deep link（锁只冷启动一次，
        // deep link 只认启动意图）；旧根的通知订阅随旧根释放而失效。
        // 场景自身 block 订阅由本连接代次与 token 明确管理。
        // 文案走 Localizable.xcstrings＋Bundle 覆盖，重建根界面刷新。
        observeSceneNotification(BearyAppLanguage.didChangeNotification, generation: observationGeneration) { owner in
            owner.languageRefreshPending = true
            owner.applyPendingLanguageRefresh()
        }
        observeSceneNotification(Self.composerClosedNotification, generation: observationGeneration) { owner in
            owner.applyPendingLanguageRefresh()
        }
        // 审计 4 冷启动：建窗后立即补读 connectionOptions，走与 openURLContexts /
        // continue userActivity 同一条 handleDeepLink 链路（SceneDelegate 下方两方法），
        // 不另起解析。urlContexts 命中后不再走 userActivities（两者互斥的同一启动意图）。
        // D12 第一刀：file URL 是外部打开的 .zip／.md（系统拷贝进 Inbox），
        // 走容器 handleOpenedFile 进现有导入；冷启动顺带清 Inbox 孤儿副本
        // （本次送达的保留）。
        let deliveredFilePaths = Set(connectionOptions.urlContexts.map(\.url).filter(\.isFileURL).map { $0.resolvingSymlinksInPath().path })
        BearyDiaryImportCoordinator.cleanStaleInboxCopies(exceptPaths: deliveredFilePaths)
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            var coldHandled = false
            for context in connectionOptions.urlContexts {
                if context.url.isFileURL {
                    if chrome.handleOpenedFile(url: context.url) { coldHandled = true }
                } else if chrome.handleDeepLink(url: context.url) { coldHandled = true }
            }
            if !coldHandled {
                for activity in connectionOptions.userActivities {
                    if handleUserActivity(activity, chrome: chrome) { break }
                }
            }
            // 长按图标「写一笔」冷启动：与深链同一落点（锁未解先排队）。
            if let shortcutItem = connectionOptions.shortcutItem {
                _ = handleQuickWriteShortcut(shortcutItem)
            }
            // 控制中心／快捷指令冷启动：消费意图留下的请求标记。
            consumeQuickWriteRequest(coldStart: true)
            consumeCaptureRequest(coldStart: true)
            drainCaptureQueue(coldStart: true)
        }
        // 意图在 App 进程内运行时（快捷指令／Siri）即时消费标记；
        // 扩展进程（控制中心）靠 sceneDidBecomeActive 消费兜底。
        observeSceneNotification(BearyQuickWriteRequest.didMarkNotification, generation: observationGeneration) { owner in
            owner.consumeQuickWriteRequest()
        }
        // R2 G-22：扩展进程（控制中心）标记经 Darwin 通知即时唤醒消费，
        // 回前台 + 1.5s 延迟保留作兜底。后台收到不消费（呈现不了
        // 编辑器、标记会被清掉），留给 sceneDidBecomeActive 兜底。
        quickWriteDarwinToken = BearyQuickWriteRequest.startObservingDarwin { [weak self] in
            guard let self, self.isCurrentSceneObservation(observationGeneration),
                  UIApplication.shared.applicationState == .active else { return }
            self.consumeQuickWriteRequest()
        }
        // 捕捉意图（语音／照片／预填）同口径：同进程广播即时
        // 消费，扩展进程靠 Darwin 唤醒＋回前台兜底。
        observeSceneNotification(BearyCaptureRequest.didMarkNotification, generation: observationGeneration) { owner in
            owner.consumeCaptureRequest()
        }
        captureDarwinToken = BearyCaptureRequest.startObservingDarwin { [weak self] in
            guard let self, self.isCurrentSceneObservation(observationGeneration),
                  UIApplication.shared.applicationState == .active else { return }
            self.consumeCaptureRequest()
        }
    }

    /// 消费 AppIntent 留下的快速记录标记，走既有深链落点
    /// （App 锁未解时 openRouteWhenReady 排队等解锁，不绕锁）。
    private func consumeQuickWriteRequest(coldStart: Bool = false) {
        // 先确认落点可达再消费标记，免得 root 未就绪时标记被清掉丢落点。
        guard mayConsumeSceneRequest(coldStart: coldStart),
              let chrome = window?.rootViewController as? BearyChromeViewController,
              let url = URL(string: "beary://editor"),
              BearyQuickWriteRequest.consumeIfFresh() else { return }
        _ = chrome.handleDeepLink(url: url)
    }

    // MARK: - 长按图标菜单「写一笔」

    /// 长按图标菜单只挂一枚「写一笔」（动态项，文案随语言走；
    /// 图标用系统 compose，不自画）。每次回前台重挂，语言切换后自动跟随。
    private func installQuickWriteShortcutItem() {
        UIApplication.shared.shortcutItems = [
            UIApplicationShortcutItem(
                type: Self.quickWriteShortcutType,
                localizedTitle: NSLocalizedString("local_notifications.action.write", comment: ""),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(type: .compose),
                userInfo: nil),
        ]
    }

    private static let quickWriteShortcutType = "com.teddyhn.beary.write"

    @discardableResult
    private func handleQuickWriteShortcut(_ shortcutItem: UIApplicationShortcutItem) -> Bool {
        guard shortcutItem.type == Self.quickWriteShortcutType,
              let chrome = window?.rootViewController as? BearyChromeViewController,
              let url = URL(string: "beary://editor") else { return false }
        return chrome.handleDeepLink(url: url)
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem, completionHandler: @escaping (Bool) -> Void) {
        completionHandler(handleQuickWriteShortcut(shortcutItem))
    }

    /// 消费捕捉意图标记，走深链落点（锁未解时排队等解锁）。
    private func consumeCaptureRequest(coldStart: Bool = false) {
        guard mayConsumeSceneRequest(coldStart: coldStart),
              let chrome = window?.rootViewController as? BearyChromeViewController,
              let mode = BearyCaptureRequest.consumeIfFresh() else { return }
        let urlString = "beary://capture/\(mode.rawValue)"
        guard let url = URL(string: urlString) else { return }
        _ = chrome.handleDeepLink(url: url)
    }

    /// 分享／文字意图队列件：打开／回前台／解锁后预填进编辑器
    /// （分享扩展官方不能打开宿主 App，下次打开自动进编辑器是
    /// 审核最稳落点）。锁未解不排，解锁钩子补跑；已有编辑器
    /// 在栈时只排空建草稿，不打断正在写的内容。
    private func drainCaptureQueue(coldStart: Bool = false) {
        guard mayConsumeSceneRequest(coldStart: coldStart),
              !BearyAppLockManager.shared.isLocked else { return }
        guard BearyCaptureQueue.pendingCount() > 0 else { return }
        guard let chrome = window?.rootViewController as? BearyChromeViewController,
              !chrome.isComposerPresented(),
              let url = URL(string: "beary://capture/prefill") else {
            BearyCaptureDraft.drain()
            return
        }
        _ = chrome.handleDeepLink(url: url)
    }

    // UNUserNotificationCenterDelegate：前台收到本地通知时显示横幅并播提示音
    //（默认不设 delegate 时前台静默投递）；点按见下方 didReceive 转发。
    // 例外：正在编辑器里写时，四类本地提醒都只进通知中心、不弹横幅
    // 不响铃，不打断写作（R3-04 F8：晨间三类同晨连响同样打断）。
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let kind = notification.request.content.userInfo["kind"] as? String
        if kind != nil, findPresentedComposer() != nil {
            completionHandler([.list])
            return
        }
        completionHandler([.banner, .sound])
    }

    // UNUserNotificationCenterDelegate：点按本地通知的路由（第 25 轮 60）。
    // 落点逻辑在 BearyLocalNotifications（userInfo 带 kind＋账号＋目标 id），这里只转发；
    // 前台横幅仍由上面的 willPresent 负责。
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping () -> Void) {
        BearyLocalNotifications.shared.userNotificationCenter(center, didReceive: response, withCompletionHandler: completionHandler)
    }

    private func drainReviewBeforeUncover(on window: UIWindow, scene: UIScene, generation: UInt64) {
        guard self.window === window, observedScene === scene, window.windowScene === scene,
              isCurrentSceneObservation(generation), let connection = sceneConnection,
              let chrome = window.rootViewController as? BearyChromeViewController,
              chrome.currentPage == .me else { return }
        chrome.profileVC?.drainReviewBeforeUncover(on: window, connection: connection)
    }

    // 反馈日志：前后台切换只记固定事件名（不含任何用户内容）。
    func sceneDidBecomeActive(_ scene: UIScene) {
        BearyBackup.resumeInterruptedRestore()
        guard observedScene === scene, isCurrentSceneObservation(sceneObservationGeneration) else { return }
        if MCPDevicePilot.enabled { _ = BearyMCPDeviceConnection.shared }
        applyPendingLanguageRefresh()
        if let window {
            BearyAppLockManager.shared.activate(on: window) { [generation = sceneObservationGeneration] in
                self.drainReviewBeforeUncover(on: window, scene: scene, generation: generation)
            }
        }
        if Self.ageCoordinator?.phase == .idle, ageActivation == nil { ageActivation = UUID() }
        let activation = ageActivation
        BearyAppLog.event("app foreground")
        // 天气预取（2026-12-23 Li 定）：启动／回前台后台取好进缓存，
        // 进编辑器立刻显示不等网络；开关与节流在 BearyWeatherPrefetch。
        BearyWeatherPrefetch.kick()
        // 长按图标菜单重挂（文案随语言）。
        installQuickWriteShortcutItem()
        // 快速记录：消费意图标记。标记可能在回前台之后才由扩展
        // 进程写下，延迟再消费一次兜底；已消费时第二次读不到
        // 标记，无副作用。
        consumeQuickWriteRequest()
        consumeCaptureRequest()
        // 分享／快捷指令攒下的捕捉件回前台排空进草稿箱；App 锁
        // 未解时不排（建草稿不露内容，草稿数等解锁后一起走）。
        drainCaptureQueue()
        let observationGeneration = sceneObservationGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self, self.isCurrentSceneObservation(observationGeneration) else { return }
            self.consumeQuickWriteRequest()
            self.consumeCaptureRequest()
            if let activation, self.ageActivation == activation {
                self.ageRoutesDrained = true
                self.considerAgePresentation()
            }
        }
        // 圣诞帽：节日期间图标自动戴帽、过后自动摘（只在需切换时调）。
        BearyChristmasHat.applyIconIfNeeded()
        // 主屏幕小组件：回前台重算快照（登录／切号／买 Plus／写完日记回来都经此刷新）。
        BearyWidgetSnapshotWriter.refresh()
        // 系统搜索索引（D11）：回前台按修订号补重建（关着零动作）。
        BearySpotlightIndex.install()
        BearySpotlightIndex.refreshIfNeeded()
        // 门槛 4：首启不再问通知权限；写完第一篇日记后由 onPublished 接线问。
        // Plus 降档提示（2026-12-20 Li 定）：到期确认后首次回到前台
        // 弹一次（冷启动同走本路）；无候选时零网络，防叠弹与确认
        // 口径在 BearyPlusDowngradeNotice 内。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            BearyPlusDowngradeNotice.checkOnForeground(from: chrome)
        }
    }

    func sceneWillResignActive(_ scene: UIScene) {
        endAgeForeground(scene, temporary: true)
        (window?.rootViewController as? BearyChromeViewController)?.weekFlight?.finish()
        BearyAppLog.event("app background")
        // 隐私遮罩（2026-10-31，独立于锁开关）：切后台的最早信号即盖遮罩，
        // 确保切换器快照拍到的是遮罩而不是上一屏内容。
        if observedScene === scene, let window, window.windowScene === scene {
            if isCurrentSceneObservation(sceneObservationGeneration) {
                BearyAppLockManager.shared.resign(on: window)
            }
            BearyAppLockManager.shared.installShield(on: window)
        }
        // R14 P1-7：切后台的最早信号即补存草稿——400ms 防抖窗口内刚打的字
        // 尚未落盘，计时器在后台不会触发；此处立即拍快照交后台写队列。
        // 只是短暂打断（通知中心/控制中心/来电横幅）时补存也是幂等重写，
        // 无副作用；随后真进后台时 sceneDidEnterBackground 再补一次（无
        // 待保存内容时即同步返回，不重复写）。
        flushComposerDraftForBackground(scene)
        // R2 G-20：同理把小组件待刷快照立即跑掉，防删后回桌面残影。
        BearyWidgetSnapshotWriter.flushPendingRefresh()
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        // D12 第一刀：file URL 是外部打开的 .zip／.md（系统拷贝进
        // Inbox），先分出来走容器 handleOpenedFile 进现有导入，
        // 不进 Google 回调与深链解析。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            for context in URLContexts where context.url.isFileURL {
                _ = chrome.handleOpenedFile(url: context.url)
            }
        }
        // Google 登录（2026-11-20）：OAuth 回调先交给 GoogleSignIn SDK 解析；
        // 未配置真实 client ID（占位）时不碰 SDK，直接走深链。
        let deepLinkURLs = URLContexts.compactMap { context -> URL? in
            if context.url.isFileURL { return nil }
            if BearyGoogleSignIn.isConfigured && GIDSignIn.sharedInstance.handle(context.url) { return nil }
            return context.url
        }
        // F4：先走原生深链解析，命中则经容器 navigator 打开；未命中直接丢弃
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            var handledAny = false
            for url in deepLinkURLs {
                if chrome.handleDeepLink(url: url) { handledAny = true }
            }
            if handledAny { return }
        }
    }

    private func handleUserActivity(_ activity: NSUserActivity, chrome: BearyChromeViewController) -> Bool {
        guard ownsHandoffRoute else { return false }
        if activity.activityType == BearyHandoffDraftTarget.activityType {
            // Recognize malformed/legacy activities too, but never convert a
            // missing draft ID into an unrelated generic editor restore.
            if let id = BearyHandoffDraftTarget.draftId(activityType: activity.activityType, userInfo: activity.userInfo) {
                chrome.handleDraftHandoff(draftId: id)
            } else if !BearyAppLockManager.shared.isLocked {
                chrome.showToast(message: NSLocalizedString("draftbox.load_failed_title", comment: ""))
            }
            return true
        }
        if let url = BearySpotlightIndex.deepLinkURL(from: activity), chrome.handleDeepLink(url: url) {
            return true
        }
        if let url = activity.webpageURL, chrome.handleDeepLink(url: url) { return true }
        return false
    }

    func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
        guard observedScene === scene, ownsHandoffRoute,
              let chrome = window?.rootViewController as? BearyChromeViewController else { return }
        _ = handleUserActivity(userActivity, chrome: chrome)
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        endAgeForeground(scene)
        if observedScene === scene, let window, window.windowScene === scene {
            if isCurrentSceneObservation(sceneObservationGeneration) {
                BearyAppLockManager.shared.noteEnteredBackground(on: window)
            }
            BearyAppLockManager.shared.installShield(on: window)
        }
        // R14 P1-7：进后台再补存一次（resignActive 已补过时无待保存内容，
        // 即同步返回；若 resignActive 被打断没跑到，此处兜底）。
        flushComposerDraftForBackground(scene)
    }

    /// R14 P1-7：沿 presented 链找正在写的编辑器（编辑器从 chrome 或详情
    /// nav 上 present；其上若有 alert/sheet 也能找到，链上逐个比对）。
    private func findPresentedComposer() -> BearyComposerViewController? {
        var current = window?.rootViewController
        while let vc = current {
            if let composer = vc as? BearyComposerViewController { return composer }
            current = vc.presentedViewController
        }
        return nil
    }

    // 两个场景事件和应用通知共用编辑器本次写入的后台任务。
    // 不在 SceneDelegate 持有跨文档/跨轮次的计数或句柄。
    private func flushComposerDraftForBackground(_ scene: UIScene) {
        guard observedScene === scene, window?.windowScene === scene else { return }
        findPresentedComposer()?.flushPendingDraftSaveForBackground()
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        guard observedScene === scene, isCurrentSceneObservation(sceneObservationGeneration) else { return }
        // 本地通知：回前台按最新本地数据 + 开关重算待发送（5 分钟内只刷一次）。
        BearyLocalNotifications.shared.refreshAll()
        // 图标角标：消息页已删，无未读来源，回前台清零。
        if #available(iOS 16.0, *) {
            UNUserNotificationCenter.current().setBadgeCount(0) { _ in }
        } else {
            UIApplication.shared.applicationIconBadgeNumber = 0
        }
        // 先确认本窗锁屏或免验，再撤本窗遮罩。仅失活的路径由 active 补位。
        if let window {
            BearyAppLockManager.shared.enterForeground(on: window) { [generation = sceneObservationGeneration] in
                self.drainReviewBeforeUncover(on: window, scene: scene, generation: generation)
            }
        }
        BearySyncPreferences.cancelLegacyStaleReminder()
        // 回前台不自动同步（2026-12-21 Li 定）：从别的 App 切回来
        // 不再整轮重跑，待同步篇数留在同步条上，用户下拉手动同步
        // （syncNow）才跑；冷启动／登录与保存触发的同步不变。
        // D22：指纹门待确认而上次划掉弹窗的，回前台再弹（同步
        // 仍停着，直到用户选继续／仅本地／清空本地）。
        iCloudGateDismissedThisForeground = false
        presentICloudGateIfNeeded()
        // MCP 收编（本地化批4支20）：回前台拉中转队列（在途不重复）。
        BearyMCPInboxSync.shared.kickForCurrentUser()
        // 离线 outbox（审阅 #3）：回前台补发排队意图（在线变化已自动补发，
        // 这里兜底监控首报未到、或补发中途又断网的队）。
        BearyOfflineOutbox.flush()
        // 资料离线 pending：回前台兜底自动提交（联网变化已自动触发，
        // 这里覆盖监控首报未到／提交中途断网的记录；内部守门防重入）。
        BearyPendingProfileEdit.resumeIfNeeded()
        // 本地墓碑传播重试（批1止血支3）：回前台再试一次未确认的
        // 删除／恢复／彻底删除传播，并迁移旧 PendingDelete 遗留。
        if let chrome = window?.rootViewController as? BearyChromeViewController {
            let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            BearyTombstonePropagation.retryPending(accountId: accountId, cleanup: { [weak chrome] entryId in
                guard let chrome = chrome else { return }
                chrome.cleanupResumedDelete(entryId: entryId)
            })
        }
        // 登出队列补发（数据同步审阅 #8）：回前台再续一次未落定的登出。
        BearyLogoutQueue.flush()
    }

    // MARK: - iCloud 指纹门确认（D22）

    /// 弹指纹门确认（现行 BearyConfirmSheet 底 sheet）：锁屏中／
    /// 不在前台／已弹出／本次前台已划掉时不弹——锁屏等解锁后
    /// 重试（0.5 秒一探，待确认解除即停），划掉的回前台再弹。
    /// 确认前 iCloud 同步一直停着（指纹门），不弹不等于放行。
    func presentICloudGateIfNeeded() {
        guard isCurrentSceneObservation(sceneObservationGeneration),
              let reason = BearyICloudAccountGate.pendingReason,
              BearyCloudKitSync.isEnabled,
              !iCloudGateSheetShowing,
              !iCloudGateDismissedThisForeground,
              UIApplication.shared.applicationState == .active,
              let chrome = window?.rootViewController as? BearyChromeViewController
        else { return }
        guard !BearyAppLockManager.shared.isLocked else {
            guard !iCloudGateRetryScheduled else { return }
            iCloudGateRetryScheduled = true
            let generation = sceneObservationGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, self.isCurrentSceneObservation(generation) else { return }
                self.iCloudGateRetryScheduled = false
                self.presentICloudGateIfNeeded()
            }
            return
        }
        iCloudGateSheetShowing = true
        let title: String
        let message: String
        let continueTitle: String
        switch reason {
        case .firstSync:
            title = NSLocalizedString("settings.icloud_gate.first_sync_title", comment: "")
            message = NSLocalizedString("settings.icloud_gate.first_sync_message", comment: "")
            continueTitle = NSLocalizedString("settings.icloud_gate.continue_current_account", comment: "")
        case .accountChanged:
            title = NSLocalizedString("settings.icloud_gate.account_changed_title", comment: "")
            message = NSLocalizedString("settings.icloud_gate.account_changed_message", comment: "")
            continueTitle = NSLocalizedString("settings.icloud_gate.continue_new_account", comment: "")
        case .zoneDeleted:
            title = NSLocalizedString("settings.icloud_gate.zone_deleted_title", comment: "")
            message = NSLocalizedString("settings.icloud_gate.zone_deleted_message", comment: "")
            continueTitle = NSLocalizedString("settings.icloud_gate.continue_reupload", comment: "")
        }
        BearyConfirmSheet.show(from: chrome, title: title, message: message, actions: [
            BearyConfirmSheet.Action(title: continueTitle, style: .default, handler: { [weak self] in
                self?.iCloudGateSheetShowing = false
                self?.acceptICloudGateAndSync()
            }),
            BearyConfirmSheet.Action(
                title: NSLocalizedString("settings.icloud_gate.local_only", comment: ""),
                style: .default, handler: { [weak self] in
                    self?.iCloudGateSheetShowing = false
                    self?.keepICloudGateLocalOnly()
                }),
            BearyConfirmSheet.Action(
                title: NSLocalizedString("settings.icloud_gate.clear_local", comment: ""),
                style: .destructive, handler: { [weak self] in
                    self?.iCloudGateSheetShowing = false
                    self?.verifyThenClearLocalForICloudGate()
                }),
            BearyConfirmSheet.Action(
                title: NSLocalizedString("settings.icloud_gate.later", comment: ""),
                style: .cancel, handler: { [weak self] in
                    self?.iCloudGateSheetShowing = false
                    self?.iCloudGateDismissedThisForeground = true
                }),
        ], onDismissWithoutAction: { [weak self] in
            self?.iCloudGateSheetShowing = false
            self?.iCloudGateDismissedThisForeground = true
        })
    }

    /// 确认后整轮强制同步：force 清掉「本启动已同步」标记，
    /// 不然换账号前跑过的轮次会把确认后的首轮挡下。
    private func kickAllForceForICloudGate() {
        let uid = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        BearyEntrySync.shared.kickAll(
            userId: uid, force: true)
    }

    /// 继续同步到当前账号：指纹更新、允许建区，在途轮次作废后
    /// 整轮重跑（本机日记含暗格按用户确认上传）。
    private func acceptICloudGateAndSync() {
        // 继续同步即打开开关：用户可能先在同步页关掉、回前台
        // 又在弹窗选继续，开关与选择保持一致。
        BearyCloudKitSync.isEnabled = true
        BearyICloudAccountGate.acceptCurrentAccount()
        BearySyncRouter.invalidateICloudRuns()
        BearySyncRouter.dropAllICloudTransports()
        kickAllForceForICloudGate()
    }

    /// 仅本地：关 iCloud 开关（指纹保留，日后重开再确认），
    /// 整轮改走局域网／本地。
    private func keepICloudGateLocalOnly() {
        BearyICloudAccountGate.dismissPending()
        BearyCloudKitSync.isEnabled = false
        BearySyncRouter.invalidateICloudRuns()
        BearySyncRouter.dropAllICloudTransports()
        kickAllForceForICloudGate()
    }

    /// 清空本地再拉：照设置页「清除本机数据」口径——先验证
    /// （Face ID／设备密码）、再二次确认；任一步取消都回到
    /// 指纹门弹窗，不默认任何选择。
    private func verifyThenClearLocalForICloudGate() {
        guard let chrome = window?.rootViewController as? BearyChromeViewController else { return }
        guard let intent = BearySettingsViewController.prepareLocalClearIntent() else {
            if let window = self.window {
                BearyToast.show(in: window, message: NSLocalizedString(
                    "settings.clear_local_data.failed", comment: ""))
            }
            presentICloudGateIfNeeded()
            return
        }
        let reason = String(
            format: NSLocalizedString("settings.clear_local_data.verify_reason", comment: ""),
            BearyAppLockSettings.biometryName)
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard let self = self else { return }
            guard success, BearySettingsViewController.isCurrentLocalClearIntent(intent) else {
                BearySettingsViewController.cancelLocalClearIntent(intent)
                if let window = self.window {
                    BearyToast.show(in: window, message: NSLocalizedString(
                        "settings.clear_local_data.verify_failed", comment: ""))
                }
                self.presentICloudGateIfNeeded()
                return
            }
            BearyConfirmSheet.show(
                from: chrome,
                title: NSLocalizedString("settings.clear_local_data.confirm_again_title", comment: ""),
                message: intent.requiresFreshConfirmation
                    ? NSLocalizedString("settings.clear_local_data.retry_new_message", comment: "")
                    : NSLocalizedString("settings.clear_local_data.confirm_message", comment: ""),
                actions: [
                    BearyConfirmSheet.Action(
                        title: NSLocalizedString("common.clear", comment: ""),
                        style: .destructive, handler: { [weak self] in
                            self?.performClearLocalForICloudGate(intent: intent, acknowledgedUnresolved: intent.requiresFreshConfirmation)
                        }),
                    BearyConfirmSheet.Action(
                        title: NSLocalizedString("common.cancel", comment: ""),
                        style: .cancel, handler: { [weak self] in
                            BearySettingsViewController.cancelLocalClearIntent(intent)
                            self?.presentICloudGateIfNeeded()
                        }),
                ], onDismissWithoutAction: { [weak self] in
                    BearySettingsViewController.cancelLocalClearIntent(intent)
                    self?.presentICloudGateIfNeeded()
                })
        }
    }

    /// 执行清空：先停引擎防在途推拉与清除交错；清完才接受指纹
    /// 并整轮拉取。有残留没清掉时不接受、不拉取——残留旧日记
    /// 不能借「清空再拉」进新账号，回弹窗让用户再选。
    private func performClearLocalForICloudGate(intent: BearyLocalClearIntent, acknowledgedUnresolved: Bool) {
        guard BearySettingsViewController.isCurrentLocalClearIntent(intent),
              !intent.requiresFreshConfirmation || acknowledgedUnresolved else {
            presentICloudGateIfNeeded()
            return
        }
        BearySyncRouter.invalidateICloudRuns()
        BearySyncRouter.dropAllICloudTransports()
        BearySettingsViewController.performClearLocalDataShared(intent: intent,
                                                                acknowledgedUnresolved: acknowledgedUnresolved) { [weak self] failures in
            guard let self = self else { return }
            guard failures == 0 else {
                if let window = self.window {
                    BearyToast.show(in: window, message: NSLocalizedString(
                        "settings.clear_local_data.failed", comment: ""))
                }
                self.presentICloudGateIfNeeded()
                return
            }
            guard BearySettingsViewController.isCurrentLocalClearOwner(intent) else {
                self.presentICloudGateIfNeeded()
                return
            }
            self.acceptICloudGateAndSync()
        }
    }

    /// 栏显隐查找（#47 修正）：setChromeHidden 在容器 VC 上，不在 SceneDelegate 上；
    /// 这里找 scene delegate，再取其窗口的容器 VC 返回。上一轮把 helper 放进了容器 VC，
    /// 导致旧调用编译报无此成员（#47 根因）。
    static var chrome: BearyChromeViewController? {
        for scene in UIApplication.shared.connectedScenes {
            guard let sd = scene.delegate as? SceneDelegate,
                  let chrome = sd.window?.rootViewController as? BearyChromeViewController else { continue }
            return chrome
        }
        return nil
    }
}

// The single main-app connection already owns presentation and its observer tokens.
extension SceneDelegate {
    private static var ageScope: BearyAgeScope {
        BearyAgeScope(authEpoch: SessionManager.shared.currentAuthEpoch,
                      sessionGeneration: SessionManager.shared.currentSessionGeneration)
    }

    static let ageCoordinator: BearyAgeCoordinator? = {
        guard let service = BearyAgeServiceFactory.make() else { return nil }
        return BearyAgeCoordinator(service: service, scope: SceneDelegate.ageScope)
    }()

    private func observeAgeHost(generation: UInt64) {
        guard let coordinator = Self.ageCoordinator else { return }
        // A replacement may connect before its predecessor disconnects.
        coordinator.leaveForeground()
        for name in [BearyAPI.authEpochDidChange, Notification.Name.CKAccountChanged,
                     BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
                     BearyAppLockManager.didInstallLock] {
            observeSceneNotification(name, generation: generation) { _ in coordinator.retire() }
        }
        observeSceneNotification(UIResponder.keyboardWillShowNotification, generation: generation) { owner in
            owner.ageKeyboardVisible = true
        }
        observeSceneNotification(UIResponder.keyboardDidHideNotification, generation: generation) { owner in
            owner.ageKeyboardVisible = false
            owner.considerAgePresentation()
        }
    }

    private func endAgeForeground(_ scene: UIScene?, temporary: Bool = false) {
        guard let scene, observedScene === scene else { return }
        if isCurrentSceneObservation(sceneObservationGeneration) {
            // The age sheet may resign active before settling. Preserve only
            // its request ticket; the normal App privacy shield still runs.
            // Actual background, replacement or disconnect still retires it.
            if temporary, Self.ageCoordinator?.phase == .requesting { return }
            Self.ageCoordinator?.leaveForeground()
        }
        ageRoutesDrained = false
        ageActivation = nil
        ageKeyboardVisible = false
    }

    func considerAgePresentation() {
        guard let coordinator = Self.ageCoordinator, coordinator.phase == .idle,
              let scene = observedScene as? UIWindowScene, let window,
              let chrome = window.rootViewController as? BearyChromeViewController,
              let ticket = ageTicket(scene, window, chrome) else { return }
        coordinator.consider(ticket) { [weak self, weak scene, weak window, weak chrome] in
            guard let self, let scene, let window, let chrome,
                  let live = self.ageTicket(scene, window, chrome),
                  let state = self.ageReadiness(scene, window, chrome) else { return nil }
            // Only wait through temporary deactivation or UI settling on this
            // exact scene. Never wait for an actual lock to be unlocked.
            let lock = BearyAppLockManager.shared
            let temporarilyInactive = scene.activationState == .foregroundInactive &&
                UIApplication.shared.applicationState != .background
            let canWait = (temporarilyInactive || state.foreground) &&
                !state.launching && !state.occupied && !state.editing && !state.clearing &&
                !lock.isLocked && !lock.isColdLocked
            return (live, chrome, state, canWaitForSheet: canWait)
        }
    }

    private func ageTicket(_ scene: UIWindowScene, _ window: UIWindow,
                           _ chrome: BearyChromeViewController) -> BearyAgeTicket? {
        guard ageRoutesDrained, let activation = ageActivation, let connection = sceneConnection,
              isCurrentSceneObservation(sceneObservationGeneration), observedScene === scene,
              scene.delegate === self, self.window === window, window.windowScene === scene,
              window.rootViewController === chrome, chrome.viewIfLoaded?.window === window else { return nil }
        return BearyAgeTicket(scope: Self.ageScope, connection: connection, activation: activation,
                              scene: ObjectIdentifier(scene), window: ObjectIdentifier(window),
                              presenter: ObjectIdentifier(chrome))
    }

    private func ageReadiness(_ scene: UIWindowScene, _ window: UIWindow,
                              _ chrome: BearyChromeViewController) -> BearyAgeReadiness? {
        guard let view = chrome.viewIfLoaded else { return nil }
        let launchBusy = chrome.launchVeilView != nil || chrome.launchVeilRevealing ||
            chrome.launchVeilDeferredAfterUnlock || languageRefreshPending || chrome.pendingTodayComposer || chrome.pendingReminderDraftIntent != nil ||
            BearyAnnouncementCenter.shared.hasPendingFetch || BearyPlusDowngradeNotice.hasPendingNotice
        let routeBusy = chrome.weekFlight != nil || !chrome.pendingDeepLinkRoutes.isEmpty || !chrome.pendingOpenedFileURLs.isEmpty ||
            chrome.pendingUnresolvedHandoff != nil || chrome.pendingCaptureAction != nil ||
            chrome.composerMeWaitPending || chrome.autoLoginPromptPending || chrome.settingsPresentInFlight ||
            chrome.timelineDrawerNeedsClose || chrome.splitDetailVC != nil || chrome.isComposerPresented() ||
            chrome.currentPage == nil || chrome.currentPage == .search || iCloudGateSheetShowing || iCloudGateRetryScheduled
        return BearyAgeReadiness(
            foreground: scene.activationState == .foregroundActive && UIApplication.shared.applicationState == .active &&
                window.isKeyWindow && !window.isHidden && window.alpha == 1 && !view.isHidden && view.alpha == 1,
            locked: BearyAppLockManager.shared.isLocked || BearyAppLockManager.shared.isColdLocked ||
                !BearyAppLockManager.shared.canPresentAgeSheet(on: window),
            launching: launchBusy, occupied: routeBusy,
            editing: ageKeyboardVisible || view.keyboardLayoutGuide.layoutFrame.height > view.safeAreaInsets.bottom + 1 ||
                BearyAgeUI.hasInput(view),
            transitioning: !BearyAgeUI.settled(chrome),
            clearing: BearySettingsViewController.isLocalDataClearRunning ||
                BearySettingsViewController.hasUnresolvedLocalClear
        )
    }
}

// ===== beary 原生栏：液态玻璃顶栏 + 底栏 tab bar =====
// 栏状态（选中 tab、登录态）由容器本地管理；未读角标在批二接通知接口前保持隐藏。
// iOS 26+ 用官方 UIGlassEffect，低版本自动降级系统毛玻璃；部署目标不用抬。

final class BearyChromeViewController: UIViewController {
    var topGlass: UIVisualEffectView!
    /// 94 包：淡入 + 上移模态过渡共享实例（现仅诊断页用；他人主页/设置页/
    /// 回收站已改走 EdgeDismiss，见 G1；
    /// transitioningDelegate 为弱引用，实例由容器长期持有防提前释放；
    /// 类型写协议，实体类保持文件私有，跨文件只传协议值）。
    let fadeRiseTransitionDelegate: UIViewControllerTransitioningDelegate = BearyFadeRiseTransitioningDelegate()
    /// G1：边缘返回控制器强持有（transitioningDelegate 弱引用，present 期间必须活着；
    /// 每页一个，呈现时新建；关闭后由下次同页呈现覆盖，不主动清）。
    var settingsEdgeDismiss: BearyEdgeDismissController?
    /// 设置页 present 在途标记（负一屏进设置编排用，见 presentSettings）：
    /// 点按后下一 runloop 才构建＋present，这段窗口里连点设置行只认
    /// 第一下，防双 present 叠两页设置；present 覆写凭它认出设置页
    /// 呈现、不提前关抽屉（冻结盖满后盖下关）。
    var settingsPresentInFlight = false
    var trashEdgeDismiss: BearyEdgeDismissController?
    var archivedEdgeDismiss: BearyEdgeDismissController?
    var favoritesEdgeDismiss: BearyEdgeDismissController?
    /// Plus 页 modal 的 EdgeDismiss 强持有（小组件锁态点按经 beary://plus 进页，同款）。
    var plusPageEdgeDismiss: BearyEdgeDismissController?
    var editProfileEdgeDismiss: BearyEdgeDismissController?
    /// 日记详情页 modal 的 EdgeDismiss 强持有（见 presentDetail）。
    var detailEdgeDismiss: BearyEdgeDismissController?
    /// 标签聚合页 modal 的 EdgeDismiss 强持有（见 presentTagPage）。
    var tagPageEdgeDismiss: BearyEdgeDismissController?
    /// 合集页 modal 的 EdgeDismiss 强持有（见 presentCollections）。
    var collectionsEdgeDismiss: BearyEdgeDismissController?
    /// 详情只读返回的定位上下文：只记来源列表＋该篇在打开时的视口内位置；
    /// 关闭时仅恢复来源列表，不再向各来源列表广播 scrollToRow(.middle)。
    /// 来源不明（深链/引用卡/通知等）时为 nil，关闭时什么都不做。
    /// T3：搜索亦为来源——从搜索结果进详情，关闭时放回该篇打开时的视口位置。
    /// 搜索与照片墙同样是来源列表：搜索记关键词＋行 id＋视口偏移，
    /// 照片墙记打开详情那张照片的篇 id＋视口偏移（见各页锚点方法）。
    enum DetailReturnSource { case timeline, profile, tag, search, photos, memory }
    struct DetailReturnContext {
        let source: DetailReturnSource
        let entryId: String
        let viewportOffset: CGFloat
        /// 搜索来源的关键词：关闭时关键词变了（换词重搜）不恢复旧位置。
        let searchQuery: String?
        /// 显式 init：合成 memberwise init 在本工程工具链下不接受
        /// searchQuery 实参（sideload 报 extra argument），此处明写。
        init(source: DetailReturnSource, entryId: String, viewportOffset: CGFloat, searchQuery: String? = nil) {
            self.source = source
            self.entryId = entryId
            self.viewportOffset = viewportOffset
            self.searchQuery = searchQuery
        }
    }
    var pendingDetailReturn: DetailReturnContext?
    /// 第七轮审计 01：详情返回锚点的标签页来源——标签 modal 是临时页，
    /// 不进 feed/timeline/profile 三常驻页；打开详情时记下点按时最上层
    /// 那页（嵌套标签页以顶层为准），关闭时只恢复它。
    weak var detailReturnTagPage: BearyTagEntriesViewController?
    /// 编辑器 modal 的 EdgeDismiss 强持有（见 configureComposerPresentation；
    /// 编辑器取消要先存草稿/清临时文件，不能由手势直接 dismiss，故本页只用
    /// 边缘滑过阈值后走 didTapCancel 的完成模式，见 BearyEdgeDismiss）。
    var composerEdgeDismiss: BearyEdgeDismissController?
    /// 开发者模式页 modal 的 EdgeDismiss 强持有（见 devBannerEnterTapped；
    /// dev banner 入口直 present，不走 presentSettingsPage）。
    var developerModeEdgeDismiss: BearyEdgeDismissController?
    /// 同步状态缝线（Li 2026-12-14 定 Gemini 手绘缝线版，替代顶栏云图标
    /// #3526）：顶栏下方手绘横线中间嵌状态字，已同步／纯本地不显示，
    /// 快同步不冒线、慢同步才浮现；待同步／失败全线显一阵收小字；
    /// 不点按（Li 2026-12-21 去掉点按立即同步），只下拉触发。
    var syncSeamView: BearySyncSeamView?
    /// 慢同步延迟浮现的计时（同步开始后 2.5 秒仍在同步才显示）。
    var syncSeamDelayWork: DispatchWorkItem?
    /// 缝线显式目标态（2026-12-15 审计异动 10）：true 才允许
    /// 触摸/读屏/顶栏恢复时淡回；隐藏动画中途 alpha/isHidden
    /// 都不作状态判断，防隐形热区与顶栏切换复活已藏缝线。
    var syncSeamWantsVisible = false
    /// 缝线不浮层（Li 2026-12-21 改回）：显时时间线顶距多留
    /// 缝线高推开内容、藏时收回，占位态在时间线侧。
    /// 「已同步」停留计时（可取消，时长见 BearySyncSeamTiming）：
    /// 状态一变就取消，不让旧计时藏掉后来显示的缝线。
    var syncSeamLingerWork: DispatchWorkItem?
    /// 本轮同步已浮现过缝线（完成时才显「已同步」停留再淡出；
    /// 快同步全程没浮现过，完成也不冒字）。
    var syncSeamShownSyncing = false
    /// 待同步篇数（outbox 待推 save 数，后台数完回主线程刷缝线字）。
    var syncSeamPendingCount = 0
    /// 待同步／失败全线显一阵收小字的计时与已收态（Li
    /// 2026-12-21 连贯优化）：同态同文案重复广播不重置计时，
    /// 文案变（篇数变）重新展开全线再计时；占位不收回。
    var syncSeamCollapseWork: DispatchWorkItem?
    var syncSeamCollapseKey: String?
    var syncSeamCollapsedKind: BearySyncSeamView.Kind?
    /// UI 会话及状态代次只在主线程更新，旧展示回调不得跨代次生效。
    var syncSeamContext: BearySyncSeamContext?
    var syncSeamGeneration = 0
    var syncSeamPendingRequest = 0
    /// 流程规格防闪烁：同步中浮现时刻（最短显示 800ms）与可见
    /// 同步淡出后 3 秒冷却（冷却内新同步静默阈值 2.5→5 秒）。
    var syncSeamSyncingVisibleSince: Date?
    var syncSeamCooldownUntil: Date?
    /// 下拉手势驱动缝线进行中（Li 2026-12-16）：拉动进度直接画橙墨，
    /// 松手过阈值触发同步；期间状态机不抢缝线。
    var syncSeamPullActive = false
    /// 下拉滞回武装（2026-12-25 Sol P0-1）：拉满置位，回落到解除线
    /// 以下才清；武装期文案与虚线保持满格，松手仍触发，防临界闪烁。
    var syncSeamPullArmed = false
    /// 下拉渐强震动已触发档位（0 无／1 selection／2 light／3 medium，
    /// Li 2026-12-16）：一轮下拉只升不降、每档至多震一次，松手清零。
    var syncSeamPullHapticStage = 0
    /// 主动下拉真同步待完成震标记（2026-12-20 Li 批准）：下拉过阈值且真
    /// 发起 syncNow（非节流假完成、非无网络）才置位，真完成（已同步/纯
    /// 本地终态）消费震 selection 一次；失败/离线/切号清掉。自动同步与
    /// 自动同步不置位，完成不震。
    var syncSeamManualPullHapticPending = false
    /// 过拉新音效一轮下拉只响一次（Li 2026-12-21）：跨进过拉区
    /// 播 sync_stretch，松手／回弹清零，下一轮再响。
    var syncSeamOverpullSoundPlayed = false
    /// 截图测试（r6 全页截图）各页 modal 的 EdgeDismiss 强持有：盲盒／
    /// 那年今日／Plus 权益／全量照片／地图／设置子页等没有现成持有位，
    /// 统一放数组里，transitioningDelegate 弱引用才不断。
    var screenshotEdgeDismissHolders: [BearyEdgeDismissController] = []
    /// 22(b) Plan A：顶栏高恒为安全区顶 + 60，显隐不再塌高（收起态只上移 +
    /// 淡出，见 setHeaderVisible）；页顶约束恒为 view.top，但常量为 -12：
    /// 液态玻璃顶边自带高光恰落在屏幕顶边即用户报的那条白线，顶边推出屏外
    /// 12pt 后高光落在屏外，底边仍为安全区顶 + 60（高同步 +12 补回）。
    /// 顶栏是覆盖层而非把页往下推的栈元素。显隐不再驱动各页 contentInset：
    /// 容器版 applyHeaderTopInsets 只把各页收敛到各自恒定态（首页显示态、他页收起态），
    /// 调用点：viewDidLayoutSubviews 布局纠正与开发者横幅开关；切页时只准备入场页，
    /// 见 applyHeaderTopInsetForPage；各页懒建初值同样走各自恒定态。
    var headerVisible = true
    /// 统一收起进度（2026-12-21 根本修法）：0=栏全显、1=全收，
    /// 滚动逐帧驱动，顶栏／吸顶条／横幅／缝线／底栏同认此值，
    /// 落位见 BearyChromeTopBar.applyChromeHideProgress。
    var chromeHideProgress: CGFloat = 0
    var timelineChromeSettlement: UIViewPropertyAnimator?
    /// 底栏显隐态（setBarsVisible 写）：底栏 transform 拼抽屉 X 位移＋
    /// 收起 Y 下移时读它，与 headerVisible 同口径，免得两处直写互相盖掉。
    var barsVisible = true
    var topHeightConstraint: NSLayoutConstraint?
    /// 顶部统一容器栈：同步条槽位／开发者横幅／离线横幅同栈
    /// 排布（建造与落位见 BearyChromeTopBar.buildSyncSeam /
    /// applyTopBannerStackTransform），谁显谁占高、后者自动
    /// 被推下去，不再各贴顶栏底手算偏移。
    var topBannerStackView: UIStackView?
    /// 同步条在栈内的等高槽位（缝线本体在裁剪容器随内容滚动，
    /// 槽位只替它占位推挤横幅，显隐与缝线目标态同拍）。
    var syncSeamSlotView: UIView?
    /// 开发者模式横幅（2026-11-08 新增）：开着时顶上挂一条橙条防忘关，
    /// 在容器栈内同步条槽位之下。
    var devBannerView: UIView?
    /// 离线横幅（P0-3）：App 级轻横幅，文案“当前离线，显示缓存”，
    /// 在容器栈内开发者横幅之下。
    var offlineBannerView: UIView?
    /// 顶栏玻璃顶边推出屏外的量（见上）：只推顶边，不动 tint、高度内容区与 Plan A 显隐。
    let topGlassTopOvershoot: CGFloat = 12
    var topTopConstraint: NSLayoutConstraint?
    var pageTopConstraints: [ContainerPage: NSLayoutConstraint] = [:]
    /// 底栏：官方 UITabBar 原型（Li 2026-12-19 同意原型；独立
    /// UITabBar 替换分段器，只留系统玻璃与选中水珠，见
    /// BearyBottomTabBar／BearyChromeBottomBar）。
    var bottomTabBar: UITabBar!
    /// 底栏渐变模糊垫（Li 2026-12-14 19:20 定 v2）：只在分段胶囊后方，
    /// 底边最强向上渐弱；显隐/位移与底栏同口径，见 buildChrome。
    var bottomBlurPad: BearyProgressiveBlurView?
    /// 悬浮写日记钮（2026-12-09 Li 定：＋ 不占段，改回右下角圆形橙色悬浮钮，
    /// 跟 X 的发帖钮一样；2026-12-14 Li 定外层圆走官方液态玻璃橙 tint，
    /// 见 buildChrome）：56 圆、onBrand ＋；点按与旧中间段同去向
    /// （didTapCompose）；显隐与位移跟 setBarsVisible 走，圆角在
    /// viewDidLayoutSubviews 按半高重算（旋转／分屏后 bounds 会变）。
    var composeFabButton: UIButton?
    weak var weekFlight: WeekInkFlight?
    var updatePhoneDock: (() -> Void)?

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        if let flight = weekFlight, flight.hostSize != view.bounds.size { flight.finish() }
        updatePhoneDock?()
    }
    /// 悬浮＋右缘锚点两态（Li 2026-12-17 定贴内容列）：窄屏贴安全区右缘
    /// 留 BearySpace.lg（与 iPhone 内容边距 16 同口径，不变）；桌面式
    /// （iPad 宽 ≥821、内容列 600 居中）贴内容列右缘留同一边距，不再
    /// 贴屏幕边。两条约束只活一条，开关随 updateDesktopLayout 与各页
    /// 列约束同拍，初始态与 desktopActive 对齐（见 buildChrome）。
    var composeFabEdgeTrailingConstraint: NSLayoutConstraint?
    var composeFabColumnTrailingConstraint: NSLayoutConstraint?
    /// 圣诞积雪层（底栏胶囊＋悬浮＋顶，2026-12-16 Li 定）：宿主在
    /// chrome view，显隐/位移随 setBarsVisible 与栏同口径同步；
    /// 节日期间判定在积雪层内（isHidden），alpha 只管栏显隐。
    var christmasSnowCaps: [BearyChristmasSnowCapView] = []
    /// 底栏两段图标名（描边版／填色版一一对应，顺序：时间线、回顾；
    /// Li 2026-12-13 定去掉记忆页，记忆页代码保留、入口移除）。
    /// 填色版是线条本身颜色的黑色剪影 template 图（选中 item 的
    /// selectedImage，颜色由 appearance iconColor 染：浅色黑、
    /// 深色白，见 BearyBottomTabBar），外轮廓与描边版一致
    ///（时间线是房子图标（Li 2026-12-16 定），描边版 icon_home 与
    /// 填色版 IconHomeFilled 同边界，填色即加粗，选中切换不跳变）。
    let tabOutlineIcons: [(String, String)] = [
        ("TabPages", "TabPages"),
        ("TabDawn", "TabDawn"),
        ("TabMemories", "TabMemories"),
    ]
    let tabFilledIcons: [String] = [
        "TabPagesFilled", "TabDawnFilled", "TabMemoriesFilled",
    ]
    /// 同 tab 连点刷新：上一拍重拍的页、时间、上一拍是否只回了顶（未刷新）。
    /// 第二下在 0.35s 内点同 tab 时直接刷新，不等回顶动画走完（见 retapCurrentPage）。
    var lastRetapPage: ContainerPage?
    var lastRetapTime = Date.distantPast
    var lastRetapDidScrollToTop = false
    /// 顶栏搜索钮（buildChrome 内建；显隐见 applyLoginState）。
    var searchButton: UIButton!
    /// 圣诞活动礼盒钮（原邀请好友礼盒位，活动期才显，见
    /// BearyChristmasActivityStore.shouldShowEntry）。
    var christmasActivityButton: UIButton?
    /// 顶栏 logo 钮（buildChrome 内建，veil 下终值、随 veil 淡出露面）。
    var topLogoButton: UIButton?
    /// 时间线抽屉（空壳子，2026-12-07 Li 定做）：左边缘右滑＋顶栏菜单钮双入口。
    /// 抽屉是时间线页的导航，换页／开 modal 即收（见 showPage 与 present 覆写）。
    var timelineDrawerVC: BearyTimelineDrawerViewController?
    /// 顶栏菜单钮（抽屉入口，buildChrome 内建，只在时间线页显示）。
    var drawerMenuButton: UIButton?
    /// 左边缘右滑开抽屉的手势（只认左缘起手，不抢卡片右滑与日历手势）。
    var drawerEdgePan: UIScreenEdgePanGestureRecognizer?
    /// 抽屉滑出进度（0 关 → 1 开，宿主据此平移内容；见 BearyChromeDrawer）。
    var drawerSlideProgress: CGFloat = 0
    /// 抽屉选标签待落筛选（动效叠加修复 2026-12-21）：选标签先关
    /// 抽屉、落定后才落内容更新；外层 nil=无待落，内层 nil=全部。
    /// 落定完成回调与 onOpenStateChanged 双路消费、只生效一次
    /// （关闭中被抓取打断时完成回调不跑，靠状态回调兜底）。
    var pendingDrawerTagFilter: String??
    /// 内容左滑收抽屉的手势（抽屉开着时才放行，见 BearyChromeDelegates）。
    var drawerClosePan: UIPanGestureRecognizer?
    /// 点时间线收抽屉的手势（只在抽屉开着时启用）。
    var drawerCloseTap: UITapGestureRecognizer?
    /// 深色下抽屉打开时盖首页的提亮层（随内容平移、alpha 绑进度；
    /// 浅色 clear 不生效，见 BearyChromeDrawer）。
    var drawerHomeLightenView: UIView?
    /// 首页左缘淡阴影层（夹在负一屏与首页之间，见 BearyChromeDrawer）。
    var drawerHomeShadowView: UIView?
    /// 文字启动图 veil（v3 接线，取代旧熊图 veil）：系统 LaunchScreen.storyboard
    /// 本身已是纯色空白（文件保留、无熊无字，见 Base.lproj/LaunchScreen.storyboard），
    /// 侧载覆盖安装时 iOS 常缓存旧启动图、且冷启动快时一闪而过，App 内 veil 作保底：
    /// 冷启动首帧必见品牌画面。veil 里只留文字动画，不再并存熊图。
    /// 标语 `Keep your days here.`（K 大写、其余小写、句末句号；Leave 版已否决）。
    /// 资产：LottieSlogan/keep_v3_light.json（浅）/ keep_v3_dark.json（深），30fps、
    /// 89 帧约 2.97s（入场 0–47、停留 48–59、退场 60–88，末两帧空白）；
    /// 减动效与 Lottie 加载失败时用同目录 keep_v3_hold_light/dark.png（停留帧 53 的渲染，
    /// 绝不用末帧 89——末帧是空白）。中文手绘 v3 仅设计稿、未转 Lottie，本批不接。
    /// 时序：Lottie 播完 → veil 原地淡出 0.38s 露主页（同时顶栏 logo 淡入、首屏卡片
    /// 上滑＋淡入错峰）；减动效下静态直出。只冷启动播一次，热启动不播。
    var launchVeilView: UIView?
    var launchVeilSloganView: UIView?
    var launchVeilSloganAnimation: LottieAnimationView?
    var launchVeilPlayed = false
    var launchVeilDeferredAfterUnlock = false
    /// 冷启动锁推迟 veil 的标记：锁着时 viewDidAppear 已跑过但 veil 不起播，
    /// 解锁后由 startDeferredLaunchVeil 补跑一次（锁屏本身已盖住内容，veil
    /// 不会成为透出内容的口子；若锁着时 veil 被 10 秒兜底清掉，补跑守卫会
    /// 因 veil 已空而 no-op，解锁后直接露主页，同样不透内容）。
    /// 107 修复：veil 揭开进行中标记——起播完成回调与起播相对兜底可能同时
    /// 到达，reveal 只跑一次（否则淡出重播、首屏卡片二次错峰）。
    var launchVeilRevealing = false
    /// 107 修复：起播相对兜底（run 里按动画时长建，见 runLaunchVeilIfNeeded）。
    var launchVeilPlayTimeout: DispatchWorkItem?
    /// 107 修复：最后一道兜底（install 里建，仅 viewDidAppear 始终没来时清 veil）。
    var launchVeilLastResort: DispatchWorkItem?
    // 批一：原生页切换状态。currentPage 为 nil 表示尚未显示任何页（启动时 showPage(.today) 显示今天）。
    enum ContainerPage {
        case today, timeline, memory, me, search, user
    }
    var currentPage: ContainerPage?
    var todayVC: BearyToday?
    var searchPull: BearySearchPull?
    var placeholderVCs: [ContainerPage: UIViewController] = [:]
    // 一次性补齐：新页常驻 VC 与桌面式列约束（宽 ≥821 时内容列 600 居中，与 Feed 同口径）。
    var timelineVC: BearyTimelineViewController?
    var memoryVC: BearyMemoryViewController?
    var profileVC: BearyProfileViewController?
    private let reviewGutter = BearyReviewGutter()
    var searchVC: BearySearchViewController?
    /// 搜索页空闲预热只排一次（见 viewDidAppear）。
    var searchPrewarmScheduled = false
    var profileGated = false
    /// 账号隔离 2 号：我页建造时绑定的账号 id（ensureProfileVC 写入）。
    /// onUserChanged 以它为准判定是否重建，不再只看 gated 态与当前页。
    var profileBuiltForUserId: Int?
    struct PageColumn {
        let leading: NSLayoutConstraint
        let trailing: NSLayoutConstraint
        let colWidth: NSLayoutConstraint
        let centerX: NSLayoutConstraint
    }
    var pageColumns: [ContainerPage: PageColumn] = [:]
    /// G27（S10 后）：门控取自 refreshMe 结果，不再单独拉取；refreshMe 失败时
    /// onUserChanged 不触发，旧 enabled 自然保留，不按关闭处理。
    /// 登录循环修：自动弹登录定时器（401 后 1.2 秒延迟弹 + .me 门延迟弹）同一时刻
    /// 只排一个——排队时已有待触发的直接跳过，触发时先清标记再走原有守卫；显式
    /// 登录路径（顶栏 pill、onRequireLogin、编辑器未登录）不受影响。
    var autoLoginPromptPending = false
    /// P1-1：启动期首个 /me 是否已回包——成功与 401 经 onUserChanged、网络失败
    /// 经 onNetworkUnstable 标记；任一终态都算回包，之后写入口直接按登录态判。
    var startupMeResolved = false
    /// 秒开-启动瘦身：启动期 /me 不再随 viewDidLoad 立即发，改由 3 秒兜底触发
    ///（首页已删，首屏信号随之取消）。已发过、或已有显式 /me 回包（写入口/我页门
    /// 直接调 refreshMe 的路径）时不再补发——meSeq 会丢弃旧回包，重复只浪费一次请求。
    /// 首帧登录态仍走 hasCachedSession 缓存直出（viewDidLoad 下方原有口径），/me 只做
    /// 后台校验；其下游（entry 同步 kick、未读角标拉取）随 onUserChanged 自然延后。
    var startupMeFired = false
    var startupMeWorkItem: DispatchWorkItem?
    /// P1-1：写入口已在等 /me 回包时不再重复排队等（等的过程中再点写入口直接返回）。
    var composerMeWaitPending = false
    var pendingTodayComposer = false
    var pendingReminderDraftIntent: BearyReminderDraftIntent?
    /// 直达编辑器初始态（voice／photo）等 /me 回包时暂存，补开时带上。
    var pendingCaptureAction: String?
    /// 深链／通知落点排队（冷启动锁未解或 modal 在栈时）：FIFO 队列
    /// 上限 5 条，连点多条通知不互相顶掉（R3-03-P2-01）；解锁后或
    /// modal 关闭后由 flushPendingDeepLink 逐个执行。
    var pendingDeepLinkRoutes = BearyReminderRouteQueue<BearyRoute>()
    // Cold locked startup can defer the first authoritative local owner.
    // No draft data is read until this request resumes after unlock.
    var pendingUnresolvedHandoff: (id: String, scope: BearyHandoffOwnerResolution)?

    var pendingDeepLinkRetryScheduled = false
    /// 外部打开文件排队（D12 第一刀：锁未解、modal／编辑器
    /// 在栈或已有导入在途时）：按到达顺序排队逐个导入，多选
    /// 打开的几份文件不互相顶掉；解锁后或栈空后由
    /// flushPendingOpenedFile 逐个执行。
    var pendingOpenedFileURLs: [URL] = []
    /// 打开文件排队轮询防重：同一时刻只挂一个 1 秒重试，
    /// 多份文件到达／被挡重排不叠加定时器。
    var pendingOpenedFileRetryScheduled = false
    /// 发布代次：每次开编辑器（presentComposer）发一个新值，记为最新；
    /// onPublished 回调须凭它验明仍是最新一次发布，否则（用户等待期间
    /// 又开下一篇编辑器等）只刷新列表，不 dismiss、不切时间线——旧发布
    /// 的成功回调不得关掉用户后来打开的页面。
    var latestPublishToken = UUID()
    /// 删帖进回收站的在途防重复提交：按日记 id 记在途删除；同一篇首请求
    /// 在途时重开确认框再点直接丢弃，不重发 DELETE。成功／失败（含 401）
    /// 回包时一律清除，失败后用户可再次确认重删，不会被标记永久卡住。
    var deletingEntryIds: Set<String> = []
    /// 登录循环修（401 无限重载）：onUserChanged 上次见到的用户 id；只有 id 真变了
    /// 才走时间线/消息/首页三处重载，nil→nil（已是未登录态、401 重复触发）直接跳过。
    var lastUserChangedUserId: Int?
    /// G11：首次会话同步只是恢复态、不是登录/退出翻转——首页已在首拉，
    /// 首次同步跳过翻转刷新，避免启动双拉；第二次起的 onUserChanged 才走翻转刷新。
    var sessionFlipArmed = false
    // 原生页路由：四个 tab 走 goTab；搜索 / 个人主页 / 单篇 / 编辑器走 open（批二 / 批三逐页接真实现时只改 handler，不改调用点）。
    lazy var navigator = BearyNavigationCoordinator(handler: { [weak self] route in
        guard let self = self else { return }
        switch route {
        case .home: self.showPage(.timeline)
        case .timeline: self.showPage(.timeline)
        case .memory: self.showPage(.timeline) // 记忆页入口已移除（Li 2026-12-13 定），深链落时间线；页代码保留
        case .profile: self.showPage(.me)
        case .search: self.showPage(.search)
        case .editor: self.presentComposer()
        case .reminderEditor(let intent): self.presentComposer(reminderIntent: intent)
        case .handoffDraft(let target): self.openHandoffDraft(target)
        case .entry(let entryId): self.gotoEntry(entryId: entryId)
        case .trash: self.presentTrash()
        case .plus: self.presentPlusPage()
        case .capture(let mode): self.presentCapture(mode: mode)
        }
    })
    // 状态栏：批一跟随系统深浅（原桥的 setStatusBarStyle 由 preferredStatusBarStyle 接管；
    // Info.plist 的 UIViewControllerBasedStatusBarAppearance 已是 true）。
    var currentStatusBarStyle: UIStatusBarStyle = .default
    override var preferredStatusBarStyle: UIStatusBarStyle { currentStatusBarStyle }
    // 桌面式布局（宽 ≥821，与网页 @media 断点一致）：内容列 600 居中；iPhone 式（宽 ≤820）全宽列。
    // 分栏已整体撤除，不留分栏状态；底栏在 iPad 端与 iPhone 完全一致，走原有栏显隐逻辑。
    /// 桌面式当前状态（updateDesktopLayout 的幂等守卫：状态不变直接返回，绝不在布局回调里反复开关约束）
    var desktopActive = false
    /// iPad/Duo 两栏当前状态（2026-12-20 Li 定左 380）：宽 ≥1012 且在
    /// 时间线页时左时间线定宽 380、右详情/编辑器吃余宽；窄窗收回单栏。
    /// 底栏两段保留、无左图标栏；顶栏/底栏/＋ 收进左栏（见 buildChrome
    /// 的分栏约束变体，updateDesktopLayout 统一开关）。
    var splitActive = false
    /// 右栏内嵌的详情/编辑器（两栏时不走全屏 modal，child 嵌右栏；
    /// 关闭经各自 onCloseRequest 回容器摘除，见 BearyChromeEntry）。
    var splitDetailVC: BearyDetailViewController?
    var splitComposerVC: BearyComposerViewController?
    /// 右栏详情／编辑器内嵌时的来源页（2026-12-21 第16项）：
    /// 搜索／回顾也进右栏后，park 只藏、回来源页才恢复，
    /// 不在别的右栏页上突然盖回来。
    var splitPaneOriginPage: ContainerPage?
    /// 右栏空态（分栏且右栏无内容时显）：统一 BearyStateView 形制
    /// （N26，图标＋老文案 split.empty_hint，上三分之一）。
    var splitEmptyLabel: BearyStateView?
    /// 左右栏分界线（贴左栏右缘；显隐见 refreshSplitDivider）。
    var splitDividerView: UIView?
    /// chrome 层分栏约束对登记表（2026-12-20 分栏收口）：顶栏实色层／
    /// 顶栏栈／底栏居中／底部模糊垫／同步缝线／横幅的右缘（或居中）
    /// 常规态与分栏态成对登记，splitActive 单一开关经
    /// applySplitChromeLayout 一次驱动全部，不再逐层开关。新增整宽
    /// chrome 层时在此登记一对即可，不要另写分栏判断。
    var splitChromeConstraintPairs: [(regular: NSLayoutConstraint, split: NSLayoutConstraint)] = []
    /// 悬浮＋右缘分栏态：贴左栏右缘留边距（优先于桌面列/贴边两态）。
    var composeFabSplitTrailingConstraint: NSLayoutConstraint?


    override func viewDidLoad() {
        super.viewDidLoad()
        // 首屏装配量测：容器建页全程（单桶迁移在内另有子区间）。
        let assemblyInterval = BearyPerf.begin(BearyPerf.Name.launchFirstScreenAssembly)
        defer { BearyPerf.end(assemblyInterval) }
        // Apply install defaults before sample seeding and migration.
        BearyImportOnboarding.captureLaunchEligibility()
        // 顶栏玻璃根因修复（2026-10-25）：顶栏玻璃帧为 view.top 至安全区+60，页面内容
        // （Feed/各页顶距均为安全区+60）从玻璃下方才开始，玻璃下方本无内容可透；此前容器
        // view.backgroundColor 从未设置，玻璃透出空底色，在浅色下呈约 #D0 灰渐变（截图实测
        // 顶栏带全宽约 208 灰、下方页面内容为纯白）。此处补 BearyColors.bg（动态色：浅色白/
        // 深色黑，深浅切换自动跟随，无需 trait 回调），玻璃透出 bg 而非空底色；tint 仍为网页
        // 口径 52% 不动，玻璃类型、布局尺寸均不动（底栏已改系统 tab bar）。
        view.backgroundColor = BearyColors.bg
        // 外观存档兜底：建窗时 SceneDelegate 已应用过一次；此处再对已有 window 应用一次
        //（window 已就绪的路径），window 为 nil 时无操作。
        if let window = view.window {
            window.overrideUserInterfaceStyle = bearyUserInterfaceStyle(forThemeMode: UserDefaults.standard.string(forKey: BearyTheme.defaultsKey) ?? "system")
        }
        buildChrome()
        // 开发者模式变化：横幅显隐＋位置＋各页内边距同步（见 handleDevModeChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleDevModeChanged(_:)), name: .bearyDeveloperModeChanged, object: nil)
        // P0-3：离线横幅跟 App 级 reachability 走（见 handleReachabilityChanged）。
        NotificationCenter.default.addObserver(self, selector: #selector(handleReachabilityChanged(_:)), name: .bearyReachabilityDidChange, object: nil)
        // P0-3：语言切换重建容器后无新广播也会到此——按当前快照同步一次，
        // 离线重建不漏横幅（首报前 isOnline 为 true，不误报）。
        setOfflineBannerVisible(!BearyReachability.shared.isOnline)
        // 冷启动快照先行恢复（2026-11-04）：本地有会话残留（活 cookie 或钥匙串
        // 快照）时，首帧即恢复已登录态，不再等 /me 回包才翻态；弱网/断网时
        // /me 回不来也不退登，旧内容照常从本地缓存出。后台 /me 仍按原口径
        // 校验，401 时走原有清态路径；首帧翻转与数据刷新仍由 /me 回包驱动，
        // 这里只立内存态、切草稿/图片桶（迁移提示仍由 /me 回包
        // 的 onUserChanged 按原口径弹，不在这里重复）。
        if let cachedUser = SessionManager.shared.restoreCachedUserFromVault() {
            // S1：setAccount 只在主线程提交账号，旧文件迁移在后台排队；
            // 迁移提示仍由 /me 回包的 onUserChanged 按原口径弹，不在这里重复。
            BearyDraftStore.setAccount(cachedUser.id)
            BearyImageLoader.shared.setAccount(cachedUser.id)
        }
        // 秒开-启动瘦身：先注册首屏信号观察再亮首页——Feed 在 showPage 建页时即可能
        // 走缓存渲染、其静默首拉终结后发信号，观察者必须先于建页存在，否则信号会漏接。
        scheduleDeferredStartupMe()
        // 栏初始即显示（不再等网页首推）；启动落点：直接亮原生列表。
        setBarsVisible(true, animated: false)
        // 单桶迁移（2026-12-15）：进主界面前同步并入存量账号桶，
        // 幂等；失败源保留下次启动重试，不挡进主界面。
        _ = BearyEntrySyncStore.migrateLegacyBucketsToSingleBucket()
        BearyVoiceRecovery.resumeForLocalOwner()
        showPage(.today)
        updateStatusBarFromTrait()
        // 登录态：从共享 cookie 恢复（已登录用户不用重登）；变化时刷新顶栏登录钮 / 头像。
        SessionManager.shared.onUserChanged = { [weak self] user in
            self?.applyLoginState(user)
            // 资料离线 pending：登录／身份确认后按当前账号桶自动提交
            // （游客 -1 桶记录不串到登录账号，内部按真账号 id 守门）。
            BearyPendingProfileEdit.resumeIfNeeded()
            // 主屏幕小组件：/me 回包即身份／Plus 态确认，重算快照（登录／切号／买 Plus
            // 成功后服务端回包都经此刷新；id 未变时只刷新快照，不触发换号分支）。
            BearyWidgetSnapshotWriter.refresh()
            // 同账号重新确认不会发换号广播。设置页仅复核当前证明，不传递用户或凭据。
            BearyBroadcast.post(name: BearySettingsAuxOwner.sessionDidRefresh)
            guard let self = self else { return }
            // P1-1：首个 /me 回包（成功或 401 映射的 nil）即标记已回包；写入口若在
            // 等回包，待本次回调走完再恢复（defer 到下一 runloop，防重入）。
            if !self.startupMeResolved { self.startupMeResolved = true }
            if self.composerMeWaitPending {
                DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
            }
            // 登录循环修（401 无限重载）：先记本次用户 id 是否真变了；nil→nil 时
            // 下面三处重载全部跳过，断掉 401→重载→再 401 的循环。
            // Same-owner credential confirmation does not post a user change.
            self.profileVC?.mapSource.requestIfNeeded()
            let userChanged = self.lastUserChangedUserId != user?.id
            self.lastUserChangedUserId = user?.id
            // 补缺 P3-38：账号真变时广播（已用上行去重，重复 /me 不误发；通知页据此复位 seen 水印）。
            if userChanged {
                BearyBroadcast.post(name: .bearyUserDidChange, object: nil)
            }
            // 账号隔离：冷启动首帧因身份未确认跳过加载（时间线持
            // identityPendingFirstLoad 标记），/me 回包即身份确认，在此补调
            // 一次读本号桶。id 真变且下方翻转分支会重调时（userChanged 且非
            // 首个回包）不重复——翻转分支的加载会清掉两页的标记；首个回包时
            // 翻转分支被 sessionFlipArmed 早退拦住，由本处补调。
            // /me 网络失败不发 onUserChanged，标记留着、继续停在加载态，
            // 等下一次 /me 或用户手动刷新。
            if !(userChanged && sessionFlipArmed) {
                if let tl = self.timelineVC, tl.isViewLoaded, tl.identityPendingFirstLoad {
                    tl.loadTimelineCachedOrRefresh()
                }
            }
            // 账号隔离 1/4 号：登录态每次变化先切草稿桶与图片桶（分桶路径
            // 随账号自动切换，内存态不跨账号）；旧全局草稿首启迁移到当前
            // 账号时 toast 明示一次（迁移后旧文件消失，不再触发）。
            // 本地免登：未登录时用本地哨兵账号 -1（草稿／图片存本地桶）；
            // 登录后 setAccount 切到真账号时，本地桶随旧全局草稿一并迁移。
            // S1：setAccount 只在主线程提交账号，旧文件迁移在后台排队；
            // 同步 Bool 返回已取消，迁移 toast 改由完成回调驱动。
            BearyDraftStore.setAccount(user?.id ?? SessionManager.localAccountId) { [weak self] migrated in
                if migrated {
                    self?.showToast(message: NSLocalizedString("draftbox.moved_to_current_account", comment: ""))
                }
            }
            BearyImageLoader.shared.setAccount(user?.id ?? SessionManager.localAccountId)
            BearyVoiceRecovery.resumeForLocalOwner()
            // 登录后全量同步：登录成功与冷启动的 refreshMe 都汇到
            // 本回调；一个入口整轮各腿共用一次选路（同一启动同一
            // 账号只跑一次，在途不重复），nil 时一处复位（下次登录
            // 重跑）；放 sessionFlipArmed 早退之前，冷启动也不跳过。
            // 单桶后登录只切会员/设置，不再认领游客桶。
            if let uid = user?.id {
                // 冷启动整轮同步延后到首屏首次显示之后；kickAll 本身的
                // 选路、去重与腿顺序不变。显示前若切号或 epoch 变化，排队作废。
                BearyColdStartSync.scheduleLaunchKick(
                    userId: uid,
                    authEpoch: BearyAPI.shared.authEpoch,
                    currentUserId: SessionManager.shared.currentUser?.id,
                    currentEpoch: BearyAPI.shared.authEpoch)
                // MCP 收编（本地化批4支20）：登录／切号拉中转队列落
                // 本地＋存量扫入；服务端未部署时静默失败不退役。
                BearyMCPInboxSync.shared.kick(userId: uid)
            } else {
                BearyColdStartSync.cancelPendingLaunchKick()
                BearyEntrySync.shared.noteLoggedOutAll()
                BearyMCPInboxSync.shared.noteLoggedOut()
            }
            // 我页 tab 跟账号走：重建判断放 sessionFlipArmed 早退之前——
            // 进程内首个 onUserChanged 也可能是翻转（登录回另一号），
            // 只广播不重建会让 tab 永久停在旧号。判断本身幂等：冷启动
            // 首个 /me 回同一号时 profileBuiltForUserId 与回包 id 相等，
            // 不重建、不多一次加载；其余翻转刷新仍由早退跳过（见 sessionFlipArmed 注释）。
            // 只看 user != nil：首个回包是 nil（401）时沿用旧口径，不重建。
            if user != nil, self.profileVC != nil, self.profileBuiltForUserId != user?.id {
                self.rebuildProfileVC()
            }
            // 首次同步只恢复态：顶栏显隐由 applyLoginState 复用，不再单独拉；翻转刷新跳过（见 sessionFlipArmed 注释）。
            if !self.sessionFlipArmed {
                self.sessionFlipArmed = true
                return
            }
            if user != nil {
                // 登录后恢复完整 chrome：登录本身不切页，故在此显式恢复一次。
                setBarsVisible(true, animated: BearyMotion.animated(true))
                // S10：顶栏显隐已由 applyLoginState 复用，此处不再单独拉。
                // 账号隔离 2 号：我页按建造时账号钉死，账号变化时重建
                //（不限当前页与 gated 态；重建后非我页保持隐藏，见 rebuildProfileVC）。
                // G11 登录翻转刷新：gated 我页重建（新页自拉），其余已建页各走已存在的方法
                //（Timeline.reloadTimeline / Profile.reloadProfile，
                // 均经 grep 核实存在，只调已存在的）。已开详情页此处不重拉（无 Detail.refreshEntry
                // 方法，旧注释误写已订正）；详情引用占位不随登录翻转解锁。
                if self.profileVC != nil, self.profileBuiltForUserId != user?.id {
                    self.rebuildProfileVC()
                } else if self.currentPage == .me && self.profileGated {
                    self.rebuildProfileVC()
                } else if let profile = self.profileVC, profile.isViewLoaded {
                    profile.reloadProfile()
                }
                if userChanged {
                    // 账号隔离：先清时间线日缓存再重载（登录与退出两个方向都覆盖；
                    // 时间线 VC 换账号不重建，只 reload 会先闪出旧账号的日缓存）。
                    // 秒开-本地持久化：切号走缓存优先（新号快照先画 + 静默刷新，
                    // 无快照时该方法内部回落 reloadTimeline），不再强制清表重拉。
                    if let tl = self.timelineVC { tl.clearDayCacheForAccountChange() }
                    if let tl = self.timelineVC, tl.isViewLoaded { tl.loadTimelineCachedOrRefresh() }
                    // 单桶备份提醒：真登录翻转后只弹一次；延迟等登录页
                    // dismiss 与邀请 toast 落定，有 modal 在前则不弹
                    // （标记未落，下次登录再弹）。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self = self, self.presentedViewController == nil,
                              SessionManager.shared.currentUser != nil else { return }
                        BearyLoginBackupReminder.presentIfNeeded(from: self)
                    }
                }
            } else {
                // 退出翻转：当前页是我页且非 gated 时回首页（原有口径）；其余页各走已存在的方法刷新为未登录态。
                if self.currentPage == .me && !self.profileGated {
                    self.showPage(.timeline)
                }
                if userChanged {
                    // 账号隔离：先清时间线日缓存再重载（登录与退出两个方向都覆盖；
                    // 时间线 VC 换账号不重建，只 reload 会先闪出旧账号的日缓存）。
                    // 秒开-本地持久化：退出翻转同样走缓存优先——登出时本号快照
                    // 已由 SessionManager 清掉，故此处无快照即回落 reloadTimeline
                    //（未登录态），不会把旧号快照画给未登录用户；切号到另一已登录号时
                    // 则先画该号自己的快照。
                    if let tl = self.timelineVC { tl.clearDayCacheForAccountChange() }
                    if let tl = self.timelineVC, tl.isViewLoaded { tl.loadTimelineCachedOrRefresh() }
                }
                // 退出翻转不切页，底栏不会随切页重算——登录翻转分支已有显式恢复，
                // 此处对称地重算一次栏显隐，使底栏按新登录态恢复。
                setBarsVisible(true, animated: BearyMotion.animated(true))
            }
        }
        // G10 + F7：容器接线 SessionManager.onUnauthorized——401 后 toast“请先登录”，
        // 私密页（时间线/我页）先回时间线，再于 1.2 秒后弹登录页（网页同口径的延迟，
        // 让 toast 先可见；回调里校验仍未登录、未切页、无 modal 在前，否则取消，见 U21）。
        // B6 例外取消（2026-11-03 Li 定）：401 触发登录门时也给拒绝震动，与其他失败
        // 一致取 BearyHaptics.rejectionWarning()（warning 档）；震动在 401 回调触发时
        // （与 toast 同时）给，不等 1.2 秒后登录页真正弹出；401 走登录门本身的流程不动。
        // 本地免登（2026-12-07 Li 定）：从未登录过（保管库空）时 401 只是“无会话”，
        // 不 toast、不弹登录门；会话过期／被踢／被封（保管库仍有账号）时走原口径。
        SessionManager.shared.onUnauthorized = { [weak self] in
            // 纯本地定版：云端会话过期只提示一次，不切页、不自动
            // 弹登录；本地照常使用，重登入口在设置/同步页。
            guard let self = self else { return }
            self.showToast(message: NSLocalizedString("session.cloud_expired_local_ok", comment: ""))
        }
        // G26：refreshMe 网络失败时只 toast，不弹登录页、不按未登录渲染
        //（SessionManager 侧网络失败不发 onUserChanged，currentUser 保持旧值）。
        SessionManager.shared.onNetworkUnstable = { [weak self] in
            // P1-1：网络失败同样是 /me 终态（G26：未证实未登录），标记已回包；
            // 写入口若在等回包，恢复时见 authUnknown 不弹登录页（只留本 toast）。
            self?.startupMeResolved = true
            if self?.composerMeWaitPending == true {
                DispatchQueue.main.async { [weak self] in self?.resumePendingComposerAfterMe() }
            }
            self?.showToast(message: NSLocalizedString("common.network_unstable", comment: ""))
        }
        // 秒开-启动瘦身：启动期 /me 不在此处立即发——已改由 showPage 之前注册的
        // scheduleDeferredStartupMe 调度（首屏信号或 3 秒兜底，见下方两方法）。
        // 原审计 P1-7 的原因 toast 逻辑原样移到 fireStartupMeIfNeeded 的 completion 里。
        // 文字启动图 veil（v3 接线）：viewDidLoad 挂画面（Lottie 未起播时停在第 0 帧，
        // 减动效则直接挂停留帧 53 静帧），viewDidAppear 起播 Lottie → 播完 veil 淡出＋
        // 主页首次揭开错峰；只播一次，modal 回落与热启动不重播。
        installLaunchVeil()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 冷启区间在首屏首次显示收尾（幂等，后续出现不再记）。
        BearyPerf.endColdLaunch()
        // 首屏首次显示后再放行冷启动整轮同步；之后的登录／切号 kick 仍即时走同一入口。
        BearyColdStartSync.noteFirstScreenShown(
            currentUserId: SessionManager.shared.currentUser?.id,
            currentEpoch: BearyAPI.shared.authEpoch)
        let veilWasPresent = launchVeilView != nil
        runLaunchVeilIfNeeded()
        // Synchronous veil removal already checked announcements.
        if !veilWasPresent, launchVeilView == nil {
            BearyAnnouncementCenter.shared.checkOnLaunch(from: self)
        }
        (viewIfLoaded?.window?.windowScene?.delegate as? SceneDelegate)?.considerAgePresentation()
        // 搜索打开卡修：首屏后空闲预热搜索页——懒建的建视图/约束/
        // 最近搜索/快照渲染原本全挤在点搜索那一拍、淡入第一帧前。
        // 延后到 veil/首屏错峰之后建好藏着，点开只剩淡入本身。
        // 预热不聚焦键盘（聚焦只走进页 pageDidReturn），不改当前页；
        // 已建或正开着搜索时 ensure 自行 no-op 返回现页。
        if !searchPrewarmScheduled {
            searchPrewarmScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self = self, self.searchVC == nil,
                      self.currentPage != .search else { return }
                _ = self.ensureSearchVC()
                // 建好即定帧：首开 showPage 不再零帧全容器布局。
                self.view.layoutIfNeeded()
            }
        }
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.preferredContentSizeCategory
            != previousTraitCollection?.preferredContentSizeCategory {
            // 字号档变化：同步条槽位高随缝线新字重算，横幅让位；
            // 顶距由随后布局拍 applyHeaderTopInsets 同步。
            syncSeamSlotView?.invalidateIntrinsicContentSize()
        }
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            updateStatusBarFromTrait()
            // 底栏未选图标灰烘在图里，深浅切换重烘（选中墨色走
            // appearance/tintColor 动态色，自动跟随）。
            refreshBottomTabIcons()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 旋转/多任务改 bounds 时重算桌面式（iPad 旋转不改 size class，trait 回调靠不住，以 bounds 为准）
        updateDesktopLayout()
        // 22(b) Plan A：顶栏高恒为安全区顶 + 60（显隐不再塌高）；安全区变化
        // （旋转/分屏）时恒纠正高度，收起态同步把上移量纠正为新高度，
        // 否则 transform 仍是旧高度、顶栏会露出半截。
        // 高 = 安全区顶 + 60 + 顶边推出量：底边仍为安全区顶 + 60 不变。
        if let heightConstraint = topHeightConstraint {
            let corrected = view.safeAreaInsets.top + BearyChromeMetrics.topHeaderHeight(for: traitCollection.userInterfaceIdiom) + topGlassTopOvershoot
            if heightConstraint.constant != corrected { heightConstraint.constant = corrected }
            // 收起位移认统一进度（只走 60pt 行程），安全区变化后
            // 按当前进度重落位，不再整高上移。
            topGlass.transform = chromeTopBarTransform()
        }
        // 顶部容器栈锚顶栏底边，安全区变化随顶栏高纠正自动跟随，
        // 横幅位置由栈排布，不再逐条改偏移。
        // 悬浮写日记钮：56 固定尺寸，圆角取半高（布局后 bounds 已定，不写字面量；
        // 官方玻璃靠 cornerConfiguration 定形，此圆角只作低版本／减透明度回退）。
        if let fab = composeFabButton {
            fab.layer.cornerRadius = fab.bounds.height / 2
        }
        // 顶栏透度批：安全区顶变了，Feed/时间线的属性内边距（含安全区顶）必须跟变；
        // 各页收敛到各自恒定态（首页显示态、他页收起态），与当前选中页无关；
        // 各页 helper 自带“值不变跳过”，故此处全量重发是无害 no-op（消息页下拉刷新中被守卫挡下，见其 helper）。
        applyHeaderTopInsets()
        // 布局变化（旋转／分屏／安全区）后刷新抽屉统一轮廓遮罩与
        // 内容位移：遮罩路径按宿主尺寸烘，旧路径会留在旧尺寸上，
        // 左下／左上弯角裁不干净；顶栏收起态上移也须叠抽屉位移。
        applyChromeContentTransforms()
    }


    /// C6/C7 共用删除执行路径：原时间线 onDeleteEntry 闭包原样抽出
    /// （网页 confirmDelete 文案确认 → deleteEntry → 时间线行级退场 +
    /// 主页重载；失败 toast）。Profile 上下文菜单删除与
    /// 时间线滑动删除均走此方法，不另写执行逻辑。
    /// 在途防重复：同一确认框点按后即 dismiss，框内重按不可能；真缺口
    /// 在关框后、首请求在途时重开确认框再点，故按日记 id 记在途
    /// （deletingEntryIds），在途重按直接丢弃、不重发 DELETE。
    /// 删除成功后的快照清理与段快照逻辑一字不动（未合入 #734 的范围）。
    /// 乐观删除（本批 ①）：点确认后行立即退场——先调各页现成的
    /// removeDeletedEntry 把该篇从时间线／个人页／搜索摘掉，
    /// 内存留 Entry＋原位供失败回滚；DELETE 放后台跑，失败时按原位
    /// 插回＋toast。图片逐出与快照失效仍在成功分支，不提前做。
    struct OptimisticDeleteRemoval {
        let timeline: BearyTimelineViewController.TimelineDeleteRemoval?
        let profile: BearyProfileViewController.ProfileDeleteRemoval?
        let search: BearySearchViewController.SearchDeleteRemoval?
        let listPage: ListPageDeleteRemoval?
    }

    /// 单列列表页（日记本／标签列表）的乐观删除位点：失败回滚时调 restore
    /// 把该篇插回原位；页已关时 restore 内部 no-op。
    struct ListPageDeleteRemoval {
        let restore: () -> Void
    }


    /// R22-A1：详情单篇请求的发起身份快照——日记 ID、账号、会话代次。
    /// 切号／退出／重登都会推 BearyAPI.authEpoch 或换 authAccountId；回包时
    /// 三者任一失配即丢弃，旧账号回包绝不进新账号页面与快照。传输层只门控
    /// 401 与重试、不丢弃成功回包，比对只在调用方做（见 BearyAPI.request）。
    struct DetailFetchRequest {
        let entryId: String
        let accountId: Int?
        let epoch: Int
        let bucket: String
    }

    // MARK: - 桌面式布局（仅 iPad 且宽 ≥821，与网页 @media 断点一致）

    /// 桌面式判定：只在 iPad 上为真（iPhone 横屏 932/852/844/926pt 也 ≥821，但仍走 iPhone 式全宽，
    /// 不进「列表锁 600 宽居中」的桌面态）；宽度阈值保留作 iPad 窄屏/分屏的补充条件。
    /// iPad 竖屏 820 回 iPhone 式，横屏 1180 走桌面式；旋转/多任务改 bounds 时 viewDidLayoutSubviews 重算。
    func isDesktopLayout() -> Bool {
        // 821 是单栏 600 居中的遗留阈值（BearyDesktop.isWide 单点定义）；
        // 两栏另走 isSplitLayout 的 1012 阈值，821–1011 仍单栏居中。
        BearyDesktop.isWide(view.bounds.width)
    }

    /// 列表显隐或 bounds 变化时重算：桌面式 → 列表列锁 600 宽居中；iPhone 式 → 列表回全宽。
    /// 只开关约束，不拆子 VC（滚动位留在内存里）；重复调用无变化即无操作，不会布局循环。
    /// 底栏不参与本函数：iPad 端与 iPhone 完全一致，走原有栏显隐逻辑；
    /// 悬浮＋只切右缘锚点（贴内容列／贴安全区，见 composeFabButton 处），
    /// 尺寸、底距、显隐与位移口径不动。
    func updateDesktopLayout() {
        let wantDesktop = isDesktopLayout()
        // 两栏在时间线／搜索／回顾页（2026-12-21 第16项）：
        // 左时间线常驻 380，右栏放详情/编辑器，或搜索/回顾页
        // 本身（内容列 600 居中于右区，600 仍是内容上限）。
        // 编辑器不再硬撑分栏无下限（P1-7）：变窄后右栏去向交
        // reconcileSplitPaneAfterLayoutChange 升 modal 保活。
        let wantSplit = BearyDesktop.isSplitLayout(view.bounds.width)
            && (currentPage == .timeline || currentPage == .search
                || currentPage == .me)
        if wantDesktop == desktopActive && wantSplit == splitActive {
            // 分栏态没变但页可能刚懒建（搜索/回顾首开时分栏
            // 已开），列约束仍要按当前态落位；右栏内容刚嵌／
            // 刚摘时分界线显隐与右栏去向同样复核。
            applyPageColumns(wantDesktop: wantDesktop, wantSplit: wantSplit)
            refreshSplitDivider()
            reconcileSplitPaneAfterLayoutChange()
            return
        }
        desktopActive = wantDesktop
        splitActive = wantSplit
        applyPageColumns(wantDesktop: wantDesktop, wantSplit: wantSplit)
        // 分栏收起（变窄/切页）右栏不销毁（P1-7）：切页藏起保活、
        // 变窄升 modal，唯一裁决在 reconcileSplitPaneAfterLayoutChange。
        // chrome 各层（顶栏实色层／栈／底栏／模糊垫／缝线／横幅）
        // 右缘与分界线显隐由 splitActive 单一开关一次驱动。
        applySplitChromeLayout()
        reconcileSplitPaneAfterLayoutChange()
        // 悬浮＋右缘：分栏贴左栏右缘、桌面式贴 600 列右缘、窄屏贴
        // 安全区右缘，三态都留 BearySpace.lg；先全关再开目标锚，
        // 免一帧双锚冲突。
        composeFabEdgeTrailingConstraint?.isActive = false
        composeFabColumnTrailingConstraint?.isActive = false
        composeFabSplitTrailingConstraint?.isActive = false
        if wantSplit {
            composeFabSplitTrailingConstraint?.isActive = true
        } else if wantDesktop {
            composeFabColumnTrailingConstraint?.isActive = true
        } else {
            composeFabEdgeTrailingConstraint?.isActive = true
        }
    }

    /// 页列约束落位（幂等）：桌面式 600 居中、iPhone 式全宽；
    /// 分栏时时间线左栏 380，搜索/回顾 600 居中于右区
    /// （中心偏移左栏半宽，600 仍是内容上限）。
    func applyPageColumns(wantDesktop: Bool, wantSplit: Bool) {
        reviewGutter.update(in: view, active: currentPage == .me && wantDesktop,
                            leftWidth: wantSplit ? BearyDesktop.splitListWidth : 0,
                            paper: BearyReviewPaper.page)
        // 分栏开关时左时间线显隐跟随：进分栏（搜索/回顾页
        // 变宽）亮出左栏，出分栏（变窄）藏回，免得压在整页下。
        if currentPage == .search || currentPage == .me {
            // Only the active phone tab flight keeps the departing page visible.
            // No interaction or sync eligibility is restored by that visual hold.
            let inFlight = currentPage == .me && weekFlight?.holds(timelineVC?.view) == true
            if !inFlight { timelineVC?.view.isHidden = !wantSplit }
        }
        for (page, column) in pageColumns {
            if wantSplit && page == .timeline {
                column.trailing.isActive = false
                column.centerX.isActive = false
                column.colWidth.constant = BearyDesktop.splitListWidth
                column.leading.isActive = true
                column.colWidth.isActive = true
            } else if wantDesktop {
                column.leading.isActive = false
                column.trailing.isActive = false
                column.colWidth.constant = BearyDesktop.columnWidth
                column.colWidth.isActive = true
                column.centerX.constant = (wantSplit
                    && (page == .search || page == .me))
                    ? BearyDesktop.splitListWidth / 2 : 0
                column.centerX.isActive = true
            } else {
                column.colWidth.isActive = false
                column.centerX.isActive = false
                column.leading.isActive = true
                column.trailing.isActive = true
            }
        }
        // A live left column may remain visible after pageDidLeave, or
        // disappear on rotation. Only actual column policy may resume the
        // sync refresh; the interactive back preview does not call this.
        let timelineColumnVisible = currentPage == .timeline
            || (wantSplit && (currentPage == .search || currentPage == .me))
        timelineVC?.setSyncRefreshPageVisible(timelineColumnVisible)
    }

    /// 登记一对 chrome 分栏约束并按当前 splitActive 立即定态
    /// （buildChrome 各层建造时调；分栏态右缘一律贴左栏右缘
    /// BearyDesktop.splitListWidth，层内边距由各层自己留）。
    func registerSplitChromeConstraints(regular: NSLayoutConstraint, split: NSLayoutConstraint) {
        splitChromeConstraintPairs.append((regular: regular, split: split))
        regular.isActive = !splitActive
        split.isActive = splitActive
    }

    /// splitActive 单一开关：登记表内每对只活一条（先关后开，
    /// 免一帧双锚冲突），分界线显隐同拍刷新。悬浮＋右缘是
    /// 分栏／桌面列／贴边三态，不进登记表，仍在
    /// updateDesktopLayout 内单独开关。
    func applySplitChromeLayout() {
        for pair in splitChromeConstraintPairs {
            if splitActive {
                pair.regular.isActive = false
                pair.split.isActive = true
            } else {
                pair.split.isActive = false
                pair.regular.isActive = true
            }
        }
        refreshSplitDivider()
    }

    // MARK: - 时间线左滑抽屉（空壳子）

    /// 开 modal／详情前抽屉先处置：抽屉是时间线页的导航层，任何新页面
    /// 出现时它都不该留在下面。覆写 present 是唯一总入口——所有 present
    /// 流程（设置／详情／登录门／编辑器／登录页）都走这里，逐个加会漏。
    /// 动效叠加修复（2026-12-21，设置口径推广到全部全屏入口）：
    /// 抽屉开着时呈现全屏页（回收站／暗格／收藏／日记本／标签页等），
    /// 抽屉冻结不动、新页一段滑入盖满（EdgeDismiss 底层视差/压暗
    /// 一并关，freezeUnderlying），盖满后在盖下无动画关抽屉——
    /// 不再抽屉关闭弹簧与页面滑入同段双推。设置页同口径且自带
    /// 编排（presentSettings），凭 settingsPresentInFlight 跳过本处
    /// 重复处置。非全屏呈现（sheet 等盖不满）维持动画关抽屉。
    /// 抽屉未开（详情／编辑器等绝大多数入口）直接 super.present，
    /// 路径不变。已 present 的控制器再 present 时 UIKit 直接抛错，
    /// 不走本覆写。
    override func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)? = nil) {
        guard timelineDrawerNeedsClose, !settingsPresentInFlight else {
            super.present(viewControllerToPresent, animated: flag, completion: completion)
            return
        }
        guard viewControllerToPresent.modalPresentationStyle == .fullScreen else {
            timelineDrawerVC?.close(animated: flag)
            super.present(viewControllerToPresent, animated: flag, completion: completion)
            return
        }
        if let edgeDismiss = viewControllerToPresent.transitioningDelegate as? BearyEdgeDismissController {
            edgeDismiss.freezeUnderlying = true
        }
        super.present(viewControllerToPresent, animated: flag) { [weak self, weak viewControllerToPresent] in
            // 新页已盖满：盖下无动画关抽屉，返回直接落复位的首页；
            // present 被丢弃时完成回调不跑、抽屉保持打开，正是原状；
            // 已在退场中途不关，防滑出途中底层跳变。
            if let vc = viewControllerToPresent,
               vc.presentingViewController != nil, !vc.isBeingDismissed {
                self?.timelineDrawerVC?.close(animated: false)
            }
            completion?()
        }
    }
}

/// 快捷指令／Siri「写日记」：与控制中心共用 BearyWriteDiaryIntent，
/// 落点同为现有编辑器。只在主 App 注册（本文件不编进小组件扩展）。
struct BearyAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: BearyWriteDiaryIntent(),
            // 短语须含 \(.applicationName) 占位（系统抽取校验）；
            // 抽取后 xcstrings key 形如 ${applicationName}，译文走同名 key。
            phrases: [
                "Write a diary in \(.applicationName)",
                "Write an entry with \(.applicationName)",
            ],
            shortTitle: "local_notifications.action.write",
            systemImageName: "square.and.pencil")
        AppShortcut(
            intent: BearyCaptureTextIntent(),
            phrases: ["Capture a note in \(.applicationName)"],
            shortTitle: "capture.intent.text.title",
            systemImageName: "square.and.pencil")
        AppShortcut(
            intent: BearyCaptureVoiceIntent(),
            phrases: ["Voice capture in \(.applicationName)"],
            shortTitle: "capture.intent.voice.title",
            systemImageName: "mic")
        AppShortcut(
            intent: BearyCapturePhotoIntent(),
            phrases: ["Photo capture in \(.applicationName)"],
            shortTitle: "capture.intent.photo.title",
            systemImageName: "camera")
    }
}


// MARK: - 直达编辑器落点（2026-12-22 Li 定，不画新界面）

extension BearyChromeViewController {
    /// 小组件／锁屏／控制中心／快捷指令点按直达编辑器：
    /// text 键盘弹起、voice 录音态、photo 选图态；
    /// prefill 把分享／文字意图队列件预填进编辑器确认保存。
    /// 游客可用、不走 Plus 门；锁未解时深链排队等解锁。
    func presentCapture(mode: String) {
        if mode == "prefill" {
            BearyCaptureDraft.drain { [weak self] draft, target, version in
                self?.presentComposer(openingDraft: draft, handoffTarget: target, handoffVersion: version)
            }
            return
        }
        presentComposer(captureAction: mode)
    }
}
