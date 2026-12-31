import UIKit

extension Notification.Name {
    static let restoreBucketAvailable = Notification.Name("beary.restoreBucketAvailable")
}

@UIApplicationMain
class AppDelegate: UIResponder, UIApplicationDelegate {

    var window: UIWindow?

    private var firstWeekday = BearyBeijingDay.localeFirstWeekday

    @objc private nonisolated func refreshWeekStart() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { publishWeekStartIfNeeded() }
        } else {
            DispatchQueue.main.async { [weak self] in self?.publishWeekStartIfNeeded() }
        }
    }

    private func publishWeekStartIfNeeded() {
        let current = BearyBeijingDay.localeFirstWeekday
        guard current != firstWeekday else { return }
        firstWeekday = current
        BearyBroadcast.post(name: BearyBeijingDay.weekStartChanged, object: nil)
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        _ = BearyPaths.restoreAdmission.blocked
        BearyImportOnboarding.captureStoreBeforeLaunchWrites()
        NotificationCenter.default.addObserver(self,selector:#selector(davReleased),name:DAVLocalDispatch.released,object:nil)
        for name in [NSLocale.currentLocaleDidChangeNotification, UIApplication.didBecomeActiveNotification,
                     BearyBeijingDay.weekChoiceChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(refreshWeekStart), name: name, object: nil)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(retryPendingRestore),
                                               name: BearyPaths.retryRestore, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retryPendingRestore),
                                               name: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(restoreReleased),
                                               name: .restoreBucketAvailable, object: nil)
        // 输入光标/选中色全 App 深橙（与批注选中同档），不走系统蓝；
        // appearance 作用本进程输入框（含 App 内系统弹窗的输入框，同色一致），
        // 分享单/自动填充等系统进程界面不受影响。
        UITextField.appearance().tintColor = BearyColors.deepOrangeText
        UITextView.appearance().tintColor = BearyColors.deepOrangeText
        // 第三轮审计 ④：注册 BGAppRefreshTask 后台刷新（此前全仓 0 命中，
        // 系统从不会在后台唤醒 App）；标识须在 Info.plist 的
        // BGTaskSchedulerPermittedIdentifiers 里，否则注册返回 false。
        // 上次清除本机数据中途失败/退出只保留未完成提示，禁止冷启动补扫活动库。
        BearySettingsViewController.resumeClearLocalDataIfNeeded()
        // Only the disposable Live Photo inputs from the previous process.
        BearyLivePhotoLoader.scheduleInputCleanupAtLaunch()
        BearyLegacyThirdPartySyncCleanup.runOnce()
        BearyLegacyPastSelfCleanup.run()
        BearyBackgroundRefresh.registerAndSchedule()
        // 服务端回包叠本地锁态：BearyAPIDiary 在测试 target 里不能直引
        // BearyDiaryLock，启动时注入钩子（见 BearyAPIDiary.localLockOverlay）。
        BearyPrivateReplicaSafety.sharedInlineAsset = { key, entry in
            !BearyCloudKitSync.isContentHash(key)
                && BearyGIF.isInlineImageKey(key, content: entry.content ?? "", title: entry.title ?? "")
        }
        BearyPrivateReplicaSafety.legacyVoiceURL = { BearyVoiceStore.audioURL(forEntryId: $0, accountId: $1) }
        BearyAPI.localLockOverlay = { BearyDiaryLock.overlayLocalLockState($0) }
        BearyAPI.localLockOverlayEntries = { BearyDiaryLock.overlayLocalLockState($0) }
        // LAN piece 2：注册手动 LAN 同步的 BGContinuedProcessingTask
        // （probe：须真机验证，见 BearyLANBackgroundSync 头注释）。
        BearyLANBackgroundSync.register()
        // 本地优先 P0-1：旧 Caches 媒体字节后台校验迁入持久目录
        // （不分登录／游客），游客本地桶孤儿字节一并保全挂回；
        // 迁移失败的旧文件双读兜底、下次启动重试。
        BearyCloudKitSync.migrateLegacyMediaInBackground()
        BearyHistoricalMediaMigration.run(accountId: -1)
        // 媒体迁移片6：历史服务端图后台迁本地（登录态 kick 时扫，
        // 每轮上限＋本进程不重试，见 BearyHistoricalMediaMigration）。
        BearyEntrySync.onKickForLoggedInUser = { accountId in
            // 只留本机待补字节：回前台／下次同步 kick 时自动重试
            // （联网恢复另有 NWPathMonitor 触发，见 BearyDeviceOnlyMediaBackfill）。
            BearyDeviceOnlyMediaBackfill.retryPending(accountId: accountId, force: true)
            BearyHistoricalMediaMigration.run(accountId: accountId)
            // 头像本地化切片 1：旧服务端头像下回本地（失败下次重试）。
            BearyAvatarMigration.run(accountId: accountId)
        }
        // 审计动效组：启动时后台预热全部 11 音，首次播放不走主线程文件 IO。
        // 第三轮审计 14：音效关闭时不预热（门控在 BearySoundPlayer.prewarmAll 内）。
        // 同步精简：设置腿经钩子接整轮入口（设置同步文件不在
        // 测试 target 里，BearyEntrySync 不能直引）；路已由入口定死。
        BearyEntrySync.onKickSettingsLeg = { accountId, road in
            BearySettingsSync.shared.kickIfNeeded(userId: accountId, road: road)
        }
        BearyEntrySync.onAbandonStuckSettingsLeg = { runId in
            BearySettingsSync.shared.abandonStuckRun(runId: runId)
        }
        BearySoundPlayer.prewarmAll()
        // 审计四轮 16：启动时清掉过期导出临时文件（只认 teddyhn-data-
        // 前缀、只清超过 24 小时的，中途退出残留兜底；分享收起即删仍是主路径）。
        BearySettingsViewController.BearyExportTempFileCleanup.cleanStaleExportFiles()
        // 本地化批4支16：启动扫孤儿录音（语音库引用 sidecar＋旧
        // tmp 残留），未被草稿引用的有效录音恢复成草稿。
        BearySpotlightIndex.install()
        if DAVLocalDispatch.intercept(.launch) { return true }
        if BearyPaths.restoreAdmission.blocked {
            BearyBackup.resumeInterruptedRestore()
        } else {
            startLocalProjections()
        }
        return true
    }

    @objc private func davReleased(_ notification:Notification) {
        guard !BearyPaths.restoreAdmission.blocked,let id = notification.userInfo?["accountId"] as? Int,
              BearyWebDAV.confirmedAccount() == id,BearyWebDAV.dataAvailable else { return }
        BearySharedEntryLoader.shared.invalidateAll()
        startLocalProjections()
        BearyBroadcast.post(name:.bearyLocalEntriesDidChange,object:nil,userInfo:["accountId":id])
    }
    @objc private func retryPendingRestore(_ notification: Notification) {
        if DAVLocalDispatch.intercept(.launch) { return }
        BearyBackup.resumeInterruptedRestore()
    }

    @objc private func restoreReleased(_ notification: Notification) {
        guard !BearyPaths.restoreAdmission.blocked else { return }
        startLocalProjections()
        guard let owner = SessionManager.shared.handoffLocalOwner() else { return }
        BearyDraftStore.setAccount(owner)
        BearyBroadcast.post(name: .bearyLocalEntriesDidChange, object: nil, userInfo: ["accountId": owner])
        BearyEntrySync.shared.kickForCurrentUser()
        BearyDraftSync.shared.kickForCurrentUser()
    }

    private var projectionsStarted = false
    private func startLocalProjections() {
        if !projectionsStarted {
            projectionsStarted = true
            BearyVoiceRecovery.runInBackground()
            BearyWatchBridge.shared.start()
        }
        BearyPeopleStore.reconcileBirthdayPrivacy()
        BearySpotlightIndex.refreshIfNeeded()
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: "Default Configuration",
                                          sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}
