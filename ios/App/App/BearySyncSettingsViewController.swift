import UIKit

// MARK: - 同步页

/// 同步（2026-12-15 五组版层层递进）：顶部当前路＋状态详情
/// （原数据状态页并入，不再单独跳页）＋立即同步；其下各路设置
/// 收在本页——WebDAV 点进选服务商→填账号→测试通过才出现开启
/// （该页现行流程），iCloud 开关、局域网点进配对。各路偏好可
/// 同时保留，实际生效只走一条（现行优先级 WebDAV＞iCloud＞
/// 局域网），当前路在本页明确标记，被顶替的路明说暂停。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（WebDAV／局域网同步页）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改，此前是
    /// fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?
    /// 已同步行尾文案缓存（状态＋上次同步时间），按展示账号记；
    /// 账号或状态变了即失效，避免异步回包反复 render。
    private var syncedDetailCache: (accountId: Int?, text: String)?

    init() { super.init(title: NSLocalizedString("settings.sync.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidChange, object: nil
        )
        // 游客轮次不发 bearySyncStateDidChange（发布 guard 只给登录账号），
        // 组合态发布广播带账号，游客态变迁靠它刷新本页。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidPublish, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyLANSyncEnabled.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyWebDAVEnabled.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyDropboxEnabled.didChangeNotification, object: nil
        )
        refreshUnsyncedCount()
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从子页回来即刷新行尾状态，不留进页时的旧快照。
        refreshUnsyncedCount()
        render()
    }

    /// 未同步篇数（持久 outbox 脏表里的待推篇）：
    /// 后台数，数完回主线程重刷红点行。
    private var unsyncedCount = 0

    private func refreshUnsyncedCount() {
        // 未同步红点预览（开发者模式难触发）：篇数假成 3，
        // 不读 outbox、不进真实同步队列。
        if BearyDevPreviewState.unsyncedPreview {
            unsyncedCount = 3
            if isViewLoaded { render() }
            return
        }
        let accountId = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = BearySyncOutbox.load(accountId: accountId)
                .filter { $0.op == .save }.count
            DispatchQueue.main.async {
                guard let self, self.unsyncedCount != count else { return }
                self.unsyncedCount = count
                if self.isViewLoaded { self.render() }
            }
        }
    }

    @objc private func syncStateChanged() {
        render()
    }

    private func onOffDetail(isOn: Bool) -> String {
        NSLocalizedString(
            isOn ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
            comment: ""
        )
    }

    private func currentRoadName(_ road: BearySyncTransportKind) -> String {
        switch road {
        case .webdav: return NSLocalizedString("settings.sync_status.road_webdav", comment: "")
        case .dropbox: return NSLocalizedString("settings.dropbox_sync.title", comment: "")
        case .iCloud: return NSLocalizedString("settings.sync_status.road_icloud", comment: "")
        case .lan: return NSLocalizedString("settings.sync_status.road_lan", comment: "")
        default: return NSLocalizedString("settings.sync.using_local", comment: "")
        }
    }

    private func roadDetail(isOn: Bool, isCurrent: Bool) -> String {
        let base = onOffDetail(isOn: isOn)
        guard isCurrent else { return base }
        return NSLocalizedString("settings.sync.current_road", comment: "") + " · " + base
    }

    private func render() {
        // 状态行整段重刷交叉淡化（数字/可用态不硬切）；首渲未进窗口直设。
        BearyMotion.crossfade(contentStack) { self.renderContent() }
    }

    private func renderContent() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let sync = BearyEntrySync.shared
        let state = sync.displaySyncState
        let displayAccountId = sync.displayAccountId
        let road = sync.currentRoadKind
        if state != .synced { syncedDetailCache = nil }
        let detailText = (state == .synced && syncedDetailCache?.accountId == displayAccountId)
            ? (syncedDetailCache?.text ?? state.displayText) : state.displayText
        // 状态详情并入本页（原数据状态页）：当前路／日记与回收站／
        // 留话／草稿／失败腿／立即同步，不再单独跳数据状态页。
        var statusRows: [UIView] = []
        statusRows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.sync.current_road_title", comment: ""), detail: currentRoadName(road), lines: 0, lineBreakMode: .byTruncatingTail).row)
        statusRows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.diary_trash", comment: ""), detail: detailText, lines: 0, lineBreakMode: .byTruncatingTail).row)
        let pastSelfUnsynced: Int = {
            // 未同步预览：计数假成 3 条，不进真实同步队列（原数据状态页已并入本页）。
            if BearyDevPreviewState.unsyncedPreview { return 3 }
            guard let userId = SessionManager.shared.currentUser?.id else { return 0 }
            return PastSelfStore(userId: userId).unsyncedCount
        }()
        statusRows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.notes", comment: ""), detail: pastSelfUnsynced == 0 ? NSLocalizedString("settings.data_status.notes_all_synced", comment: "") : String(format: NSLocalizedString("settings.data_status.notes_unsynced", comment: ""), pastSelfUnsynced), lines: 0, lineBreakMode: .byTruncatingTail).row)
        statusRows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.drafts", comment: ""), detail: SessionManager.shared.currentUser != nil ? NSLocalizedString("settings.data_status.draft_account_sync", comment: "") : NSLocalizedString("settings.data_status.draft_local_only", comment: ""), lines: 0, lineBreakMode: .byTruncatingTail).row)
        let failedLegs = sync.displayFailedLegTitles
        if state == .failed && !failedLegs.isEmpty {
            statusRows.append(BearySettingsUI.makeStatusRow(title: NSLocalizedString("settings.data_status.sync_failed", comment: ""), detail: String(format: NSLocalizedString("settings.data_status.sync_failed_detail", comment: ""), failedLegs.joined(separator: "、")), lines: 0, lineBreakMode: .byTruncatingTail).row)
        }
        let canSyncNow = state != .syncing && road != .local
        let syncNowButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.lan_sync.sync_now", comment: ""), target: self, action: #selector(syncNowTapped))
        syncNowButton.isEnabled = canSyncNow
        let syncNowRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.sync_now", comment: ""), detail: state == .syncing ? NSLocalizedString("settings.sync_status.syncing", comment: "") : nil), button: syncNowButton)
        syncNowRow.alpha = canSyncNow ? 1 : 0.5 // 可用态随整页交叉淡化过渡
        statusRows.append(syncNowRow)
        // 冲突副本入口只留同步页一处（Li 2026-12-15 定版，负一屏
        // 入口已删）：有可见副本才显行，计数与列表同一可见分类
        // （暗格／上锁副本隐藏，防幻影行），点进现有列表页不拆步。
        let conflictCount = BearyConflictSnapshotsViewController.visibleConflicts(accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId).snapshots.count
        if conflictCount > 0 {
            let conflictsTitle = String(format: NSLocalizedString("settings.sync.conflicts_count", comment: ""), conflictCount)
            let conflictsRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: conflictsTitle, detail: nil), accessibilityLabel: conflictsTitle, target: self, action: #selector(conflictsRowTapped), pressStyle: .buttonAlpha)
            statusRows.append(conflictsRow)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.sync_status.title", comment: ""), rows: statusRows))
        let footnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        footnote.text = NSLocalizedString("settings.data_status.footnote", comment: "")
        contentStack.addArrangedSubview(footnote)
        if state == .synced && syncedDetailCache?.accountId != displayAccountId {
            sync.lastCombinedSyncDate { [weak self] lastSync in
                guard let self = self, let lastSync = lastSync else { return }
                guard BearyEntrySync.shared.displayAccountId == displayAccountId,
                      BearyEntrySync.shared.displaySyncState == .synced else { return }
                self.syncedDetailCache = (displayAccountId, String(format: NSLocalizedString("settings.data_status.diary_last_sync", comment: ""), state.displayText, BearyText.monthDayHourMinuteFormatter.string(from: lastSync)))
                self.render()
            }
        }
        let (iCloudRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.icloud_sync.title", comment: ""),
            detail: iCloudDetail(isCurrent: road == .iCloud),
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        let lanDetail = roadDetail(isOn: BearyLANSyncEnabled.isEnabled, isCurrent: road == .lan)
        let lanRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.title", comment: ""), detail: lanDetail), accessibilityLabel: NSLocalizedString("settings.lan_sync.title", comment: ""), accessibilityValue: lanDetail, target: self, action: #selector(lanRowTapped), pressStyle: .buttonAlpha)
        let webdavDetail = roadDetail(isOn: BearyWebDAVEnabled.isEnabled, isCurrent: road == .webdav)
        let webdavRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.webdav_sync.title", comment: ""), detail: webdavDetail), accessibilityLabel: NSLocalizedString("settings.webdav_sync.title", comment: ""), accessibilityValue: webdavDetail, target: self, action: #selector(webdavRowTapped), pressStyle: .buttonAlpha)
        let dropboxDetail = BearyDropboxAccount.isConnected
            ? roadDetail(isOn: BearyDropboxEnabled.isEnabled, isCurrent: road == .dropbox)
            : NSLocalizedString("settings.dropbox_sync.not_connected", comment: "")
        let dropboxRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.dropbox_sync.title", comment: ""), detail: dropboxDetail), accessibilityLabel: NSLocalizedString("settings.dropbox_sync.title", comment: ""), accessibilityValue: dropboxDetail, target: self, action: #selector(dropboxRowTapped), pressStyle: .buttonAlpha)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [webdavRow, dropboxRow, iCloudRow, lanRow]))
        renderUnsyncedRow()
        renderPreferencesCard()
        renderLogCard()
    }

    /// 未同步提示：有待同步篇时一行红点＋篇数（开关关了不显示）。
    private func renderUnsyncedRow() {
        guard BearySyncPreferences.unsyncedBadge || BearyDevPreviewState.unsyncedPreview,
              unsyncedCount > 0 else { return }
        let text = String(
            format: NSLocalizedString("settings.sync_prefs.unsynced_count", comment: ""),
            unsyncedCount
        )
        let dot = UIView()
        dot.backgroundColor = .systemRed
        dot.layer.cornerRadius = 8 / 2
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true
        let label = UILabel()
        label.text = text
        label.font = BearyDynamicType.secondaryFont()
        label.textColor = BearyColors.gray
        label.numberOfLines = 0
        let row = UIStackView(arrangedSubviews: [dot, label])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = BearySpace.sm
        row.isAccessibilityElement = true
        row.accessibilityLabel = text
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [row]))
    }

    /// 同步设置（榴莲式轻量版）：启动／保存／仅 WiFi／未同步提示／
    /// 久未同步提醒，全是本机偏好，只管自动轮次。
    private func renderPreferencesCard() {
        func switchRow(titleKey: String, detailKey: String, isOn: Bool, action: Selector) -> UIStackView {
            bearySettingsSwitchContent(
                title: NSLocalizedString(titleKey, comment: ""),
                detail: NSLocalizedString(detailKey, comment: ""),
                isOn: isOn, target: self, action: action
            ).row
        }
        let rows: [UIView] = [
            switchRow(titleKey: "settings.sync_prefs.launch_sync",
                      detailKey: "settings.sync_prefs.launch_sync_detail",
                      isOn: BearySyncPreferences.launchSync,
                      action: #selector(launchSyncChanged(_:))),
            switchRow(titleKey: "settings.sync_prefs.save_sync",
                      detailKey: "settings.sync_prefs.save_sync_detail",
                      isOn: BearySyncPreferences.saveSync,
                      action: #selector(saveSyncChanged(_:))),
            switchRow(titleKey: "settings.sync_prefs.wifi_only",
                      detailKey: "settings.sync_prefs.wifi_only_detail",
                      isOn: BearySyncPreferences.wifiOnly,
                      action: #selector(wifiOnlyChanged(_:))),
            switchRow(titleKey: "settings.sync_prefs.unsynced_badge",
                      detailKey: "settings.sync_prefs.unsynced_badge_detail",
                      isOn: BearySyncPreferences.unsyncedBadge,
                      action: #selector(unsyncedBadgeChanged(_:))),
            switchRow(titleKey: "settings.sync_prefs.stale_reminder",
                      detailKey: "settings.sync_prefs.stale_reminder_detail",
                      isOn: BearySyncPreferences.staleReminder,
                      action: #selector(staleReminderChanged(_:))),
        ]
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync_prefs.title", comment: ""),
            rows: rows
        ))
    }

    @objc private func launchSyncChanged(_ sender: UISwitch) {
        BearySyncPreferences.launchSync = sender.isOn
    }

    @objc private func saveSyncChanged(_ sender: UISwitch) {
        BearySyncPreferences.saveSync = sender.isOn
    }

    @objc private func wifiOnlyChanged(_ sender: UISwitch) {
        BearySyncPreferences.wifiOnly = sender.isOn
        if !sender.isOn {
            BearyEntrySync.shared.kickForCurrentUser()
        }
    }

    @objc private func unsyncedBadgeChanged(_ sender: UISwitch) {
        BearySyncPreferences.unsyncedBadge = sender.isOn
        render()
    }

    @objc private func staleReminderChanged(_ sender: UISwitch) {
        BearySyncPreferences.staleReminder = sender.isOn
    }

    /// 同步日志：最近几轮的时间／路／成败（只记这些，不记内容）。
    private func renderLogCard() {
        let entries = BearySyncLog.entries()
        guard !entries.isEmpty else { return }
        let roadNames: [String: String] = [
            "dropbox": "Dropbox",
            "webdav": "WebDAV",
            "icloud": "iCloud",
            "lan": NSLocalizedString("settings.sync_status.road_lan", comment: ""),
            "server": NSLocalizedString("vault.device_only.road_server", comment: ""),
            "local": NSLocalizedString("settings.sync_prefs.log_local", comment: ""),
        ]
        var rows: [UIView] = []
        for entry in entries.prefix(10) {
            let time = BearyText.monthDayHourMinuteFormatter.string(
                from: Date(timeIntervalSince1970: entry.at))
            let road = roadNames[entry.road] ?? entry.road
            let result = NSLocalizedString(
                entry.succeeded ? "settings.sync_prefs.log_success" : "settings.sync_prefs.log_failed",
                comment: ""
            )
            rows.append(BearySettingsUI.makeStatusRow(
                title: "\(road) · \(result)", detail: time
            ).row)
        }
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync_prefs.log_title", comment: ""),
            rows: rows
        ))
    }

    @objc private func dropboxRowTapped() {
        let vc = BearyDropboxSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    /// 冲突副本列表：现行列表页原样呈现（摘要＋时间、点行预览
    /// 恢复、行尾垃圾桶删单条）；恢复时先关列表与设置栈，再由
    /// 宿主开编辑器手动保存（原负一屏入口同款接线）。
    @objc private func conflictsRowTapped() {
        let vc = BearyConflictSnapshotsViewController()
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        subpageEdgeDismiss = edgeDismiss
        vc.onClose = { [weak self] in self?.dismiss(animated: BearyMotion.animated(true)) }
        vc.onRestoreConflict = { [weak self] entry, snapshot in
            guard let self = self else { return }
            let root = self.presentingViewController?.presentingViewController
            let chrome = SceneDelegate.chrome
            self.dismiss(animated: BearyMotion.animated(true)) {
                root?.dismiss(animated: BearyMotion.animated(true)) {
                    chrome?.presentComposerForEdit(entry: entry, restoredSnapshot: snapshot)
                }
            }
        }
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func syncNowTapped() {
        guard BearyEntrySync.shared.displaySyncState != .syncing else { return }
        // 同步失败预览的重试只演状态，不真跑同步（原数据状态页已并入本页）。
        if !BearyDevPreviewState.syncFailedPreview {
            BearyEntrySync.shared.syncNow()
        }
        BearyToast.show(in: view, message: NSLocalizedString("settings.data_status.resyncing", comment: ""))
    }

    /// iCloud 行说明随实际生效状态走：开关是偏好，WebDAV 打开时
    /// iCloud 暂停、没登录 iCloud 时同步不了，都明说，不假装在同步。
    private func iCloudDetail(isCurrent: Bool) -> String {
        if isCurrent {
            return NSLocalizedString("settings.sync.current_road", comment: "") + " · " + NSLocalizedString("settings.icloud_sync.switch_detail", comment: "")
        }
        if BearyCloudKitSync.isEnabled && BearyDropboxEnabled.isEnabled {
            return NSLocalizedString("settings.icloud_sync.paused_dropbox", comment: "")
        }
        if BearyCloudKitSync.isEnabled && BearyWebDAVEnabled.isEnabled {
            return NSLocalizedString("settings.icloud_sync.paused_webdav", comment: "")
        }
        if BearyCloudKitSync.isEnabled && FileManager.default.ubiquityIdentityToken == nil {
            return NSLocalizedString("settings.icloud_sync.account_unavailable", comment: "")
        }
        return NSLocalizedString("settings.icloud_sync.switch_detail", comment: "")
    }

    @objc private func iCloudSwitchChanged(_ sender: UISwitch) {
        BearyCloudKitSync.isEnabled = sender.isOn
        BearySyncRouter.invalidateICloudRuns()
        if !sender.isOn {
            // 关即停引擎：缓存 transport 全部丢弃（全局开关不分账号），
            // 在途轮次已由 epoch 作废；再开时 kick 重建并重跑账号探针。
            BearySyncRouter.dropAllICloudTransports()
        }
        BearyEntrySync.shared.kickForCurrentUser()
        render()
    }

    @objc private func webdavRowTapped() {
        let vc = BearyWebDAVSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }


    @objc private func lanRowTapped() {
        let vc = BearyLANSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：webdavRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}
