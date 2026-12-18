import UIKit

// MARK: - 同步页

/// 同步（2026-12-16 重构版，Li 点头预览）：删「同步状态」大卡；
/// 顶部只在有待同步／冲突副本时出现动态组，平时整组消失。云同步
/// 组：iCloud 一行开关，WebDAV＋Dropbox 合并「第三方云同步」一行，
/// 点进先选服务再填账号／授权（底层协议各自走、多路并存不变）。
/// 局域网单独「设备之间」组。状态平时看时间线缝线。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（WebDAV／局域网同步页）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改，此前是
    /// fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?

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
        // 加密状态／迁移进度变化刷新「加密」组行尾（片 4）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncEncryptionStateDidChange, object: nil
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
        startElapsedTimerIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    /// 同步中状态行的已用秒数每秒刷新（只改那一行文字，不整页重刷）。
    private var elapsedTimer: Timer?
    private weak var syncElapsedLabel: UILabel?

    private func startElapsedTimerIfNeeded() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard BearyEntrySync.shared.displaySyncState == .syncing else { return }
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            if BearyEntrySync.shared.displaySyncState != .syncing {
                self.elapsedTimer?.invalidate()
                self.elapsedTimer = nil
                self.render()
                return
            }
            self.syncElapsedLabel?.text = self.syncingDetailText()
        }
    }

    private func syncingDetailText() -> String {
        let legs = BearyEntrySync.shared.displaySyncingLegTitles
            .joined(separator: " · ")
        let elapsed = BearyEntrySync.shared.displaySyncStartedAt
            .map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        return String(
            format: NSLocalizedString("settings.sync.syncing_elapsed_format", comment: ""),
            legs, elapsed
        )
    }

    /// 未同步篇数（持久 outbox 脏表里的待推篇）：
    /// 后台数，数完回主线程重刷动态组。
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
        if isViewLoaded, view.window != nil { startElapsedTimerIfNeeded() }
    }

    private func onOffDetail(isOn: Bool) -> String {
        NSLocalizedString(
            isOn ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
            comment: ""
        )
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
        // 顶部动态组：只有待同步／冲突副本时出现，平时整组消失、
        // 下面上移。待同步点开立即传；冲突副本只在同步页处理。
        var dynamicRows: [UIView] = []
        // 当前状态行：同步中写清走哪条路、在同步什么、已用多久；
        // 失败写清哪条路、为什么，点开重试。平时整行不出现。
        let syncState = BearyEntrySync.shared.displaySyncState
        if syncState == .syncing || syncState == .failed {
            let road = BearyEntrySync.roadDisplayName(BearyEntrySync.shared.currentRoadKind)
            let title = syncState == .syncing
                ? String(format: NSLocalizedString("settings.sync.syncing_via_format", comment: ""), road)
                : String(format: NSLocalizedString("settings.sync.failed_via_format", comment: ""), road)
            let detail = syncState == .syncing
                ? syncingDetailText()
                : (BearyEntrySync.shared.displaySyncFailureText
                    ?? NSLocalizedString("settings.sync.failure_reason_generic", comment: ""))
            let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
            titleLabel.text = title
            let detailLabel = makeLabel(
                font: BearyDynamicType.captionFont(),
                color: syncState == .failed ? BearyColors.deepOrangeText : BearyColors.gray,
                lines: 0
            )
            detailLabel.text = detail
            if syncState == .syncing { syncElapsedLabel = detailLabel }
            let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
            textStack.axis = .vertical
            textStack.spacing = BearySpace.xs
            textStack.alignment = .fill
            dynamicRows.append(BearySettingsUI.makeTappableRow(
                content: BearySettingsUI.makeNavContent(titleView: textStack),
                accessibilityLabel: title,
                accessibilityValue: detail,
                target: self, action: #selector(syncNowTapped), pressStyle: .buttonAlpha
            ))
        }
        if unsyncedCount > 0,
           BearySyncPreferences.unsyncedBadge || BearyDevPreviewState.unsyncedPreview {
            let title = String(
                format: NSLocalizedString("settings.sync.pending_title", comment: ""),
                unsyncedCount
            )
            let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
            titleLabel.text = title
            let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            detailLabel.text = NSLocalizedString("settings.sync.pending_detail", comment: "")
            let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
            textStack.axis = .vertical
            textStack.spacing = BearySpace.xs
            textStack.alignment = .fill
            dynamicRows.append(BearySettingsUI.makeTappableRow(
                content: BearySettingsUI.makeNavContent(titleView: textStack),
                accessibilityLabel: title,
                accessibilityValue: detailLabel.text,
                target: self, action: #selector(syncNowTapped), pressStyle: .buttonAlpha
            ))
        }
        let conflictCount = BearyConflictSnapshotsViewController.visibleConflicts(accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId).snapshots.count
        if conflictCount > 0 {
            let title = String(
                format: NSLocalizedString("settings.sync.conflicts_title", comment: ""),
                conflictCount
            )
            let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.deepOrangeText, lines: 0)
            titleLabel.text = title
            let actionLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
            actionLabel.text = NSLocalizedString("settings.sync.conflicts_action", comment: "")
            let content = UIStackView(arrangedSubviews: [
                titleLabel, BearySettingsUI.makeRowSpacer(), actionLabel,
                BearySettingsUI.makeRowChevron(),
            ])
            content.axis = .horizontal
            content.spacing = BearySpace.md
            content.alignment = .center
            dynamicRows.append(BearySettingsUI.makeTappableRow(
                content: content,
                accessibilityLabel: title,
                accessibilityValue: actionLabel.text,
                target: self, action: #selector(conflictsRowTapped), pressStyle: .buttonAlpha
            ))
        }
        if !dynamicRows.isEmpty {
            contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: dynamicRows))
        }
        // 云同步组：iCloud 开关＋第三方云同步一行（右侧写当前服务名，
        // 没配写未配置，就是当前方式，不另设状态栏）。
        let (iCloudRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.icloud_sync.title", comment: ""),
            detail: nil,
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        let thirdPartyDetail = thirdPartyDetailText()
        let thirdPartyRow = BearySettingsUI.makeTappableRow(
            content: bearySettingsNavContent(
                title: NSLocalizedString("settings.sync.third_party", comment: ""),
                detail: thirdPartyDetail
            ),
            accessibilityLabel: NSLocalizedString("settings.sync.third_party", comment: ""),
            accessibilityValue: thirdPartyDetail,
            target: self, action: #selector(thirdPartyRowTapped), pressStyle: .buttonAlpha
        )
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync.cloud_group", comment: ""),
            rows: [iCloudRow, thirdPartyRow]
        ))
        // 设备之间：局域网单独一组，和云同步分开。
        let lanDetail = onOffDetail(isOn: BearyLANSyncEnabled.isEnabled)
        let lanRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.title", comment: ""), detail: lanDetail), accessibilityLabel: NSLocalizedString("settings.lan_sync.title", comment: ""), accessibilityValue: lanDetail, target: self, action: #selector(lanRowTapped), pressStyle: .buttonAlpha)
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync.devices_group", comment: ""),
            rows: [lanRow]
        ))
        renderEncryptionGroup()
        let footnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        footnote.text = NSLocalizedString("settings.sync.footnote", comment: "")
        contentStack.addArrangedSubview(footnote)
        renderPreferencesCard()
        renderLogCard()
    }

    /// 加密组（片 4，预览定版）：端到端加密行看状态（未开启／已开启／
    /// 迁移中 x/y），恢复码行已开启才出现、验证身份后查看。默认关、
    /// 不进 Plus；行不带图标，与本页现有行一致（锁图标与上锁日记撞义）。
    private func renderEncryptionGroup() {
        let state = BearySyncEncryptionController.shared.state
        let title = NSLocalizedString("settings.sync_encryption.title", comment: "")
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        let detailLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: state.detailColor, lines: 0)
        detailLabel.text = state.detailText
        let content = UIStackView(arrangedSubviews: [
            titleLabel, BearySettingsUI.makeRowSpacer(), detailLabel,
            BearySettingsUI.makeRowChevron(),
        ])
        content.axis = .horizontal
        content.spacing = BearySpace.md
        content.alignment = .center
        var rows: [UIView] = [BearySettingsUI.makeTappableRow(
            content: content,
            accessibilityLabel: title,
            accessibilityValue: state.detailText,
            target: self, action: #selector(encryptionRowTapped), pressStyle: .buttonAlpha
        )]
        if state.showsRecoveryCodeRow {
            let recoveryTitle = NSLocalizedString("settings.sync_encryption.recovery_code", comment: "")
            let recoveryDetail = NSLocalizedString("settings.sync_encryption.recovery_code_view", comment: "")
            rows.append(BearySettingsUI.makeTappableRow(
                content: bearySettingsNavContent(title: recoveryTitle, detail: recoveryDetail),
                accessibilityLabel: recoveryTitle,
                accessibilityValue: recoveryDetail,
                target: self, action: #selector(recoveryCodeRowTapped), pressStyle: .buttonAlpha
            ))
        }
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync_encryption.group", comment: ""),
            rows: rows
        ))
        // 开启确认文案（方案定版原样）作组下注脚，与预览一致。
        let encryptionFootnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        encryptionFootnote.text = NSLocalizedString("settings.sync_encryption.enable_note", comment: "")
        contentStack.addArrangedSubview(encryptionFootnote)
    }

    @objc private func encryptionRowTapped() {
        subpageEdgeDismiss = bearyPresentSyncEncryptionSubpage(
            BearySyncEncryptionViewController(), from: self
        )
    }

    @objc private func recoveryCodeRowTapped() {
        bearyShowSyncRecoveryCode(
            from: self, controller: BearySyncEncryptionController.shared
        ) { [weak self] edgeDismiss in
            self?.subpageEdgeDismiss = edgeDismiss
        }
    }

    /// 第三方行尾：开着的服务名（多路并存，两边开着都写）；
    /// 都没开但配过，写配过的服务名；没配过写未配置。
    private func thirdPartyDetailText() -> String {
        var names: [String] = []
        if BearyWebDAVEnabled.isEnabled {
            names.append(NSLocalizedString("settings.sync_status.road_webdav", comment: ""))
        }
        if BearyDropboxEnabled.isEnabled {
            names.append(NSLocalizedString("settings.sync_status.road_dropbox", comment: ""))
        }
        if names.isEmpty {
            if BearyWebDAVSettings.load() != nil {
                names.append(NSLocalizedString("settings.sync_status.road_webdav", comment: ""))
            }
            if BearyDropboxAccount.isConnected {
                names.append(NSLocalizedString("settings.sync_status.road_dropbox", comment: ""))
            }
        }
        guard !names.isEmpty else {
            return NSLocalizedString("settings.sync.third_party_not_configured", comment: "")
        }
        return names.joined(separator: " · ")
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

    @objc private func thirdPartyRowTapped() {
        let vc = BearyThirdPartySyncViewController()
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

    @objc private func lanRowTapped() {
        let vc = BearyLANSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}

// MARK: - 第三方云同步（选服务）

/// 第三方云同步：先选服务，再进各自的账号／授权／测试流程
/// （WebDAV、Dropbox 底层协议各自走，多路并存不变）。
final class BearyThirdPartySyncViewController: BearySettingsSubpageViewController {
    private var subpageEdgeDismiss: BearyEdgeDismissController?

    init() { super.init(title: NSLocalizedString("settings.sync.third_party", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        NotificationCenter.default.addObserver(
            self, selector: #selector(render),
            name: BearyWebDAVEnabled.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(render),
            name: BearyDropboxEnabled.didChangeNotification, object: nil
        )
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if isViewLoaded { render() }
    }

    @objc private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let webdavDetail = BearyWebDAVSettings.load() == nil
            ? NSLocalizedString("settings.sync.third_party_not_configured", comment: "")
            : NSLocalizedString(
                BearyWebDAVEnabled.isEnabled
                    ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
                comment: ""
            )
        let webdavRow = BearySettingsUI.makeTappableRow(
            content: bearySettingsNavContent(
                title: NSLocalizedString("settings.webdav_sync.title", comment: ""),
                detail: webdavDetail
            ),
            accessibilityLabel: NSLocalizedString("settings.webdav_sync.title", comment: ""),
            accessibilityValue: webdavDetail,
            target: self, action: #selector(webdavRowTapped), pressStyle: .buttonAlpha
        )
        let dropboxDetail = BearyDropboxAccount.isConnected
            ? NSLocalizedString(
                BearyDropboxEnabled.isEnabled
                    ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
                comment: ""
            )
            : NSLocalizedString("settings.dropbox_sync.not_connected", comment: "")
        let dropboxRow = BearySettingsUI.makeTappableRow(
            content: bearySettingsNavContent(
                title: NSLocalizedString("settings.dropbox_sync.title", comment: ""),
                detail: dropboxDetail
            ),
            accessibilityLabel: NSLocalizedString("settings.dropbox_sync.title", comment: ""),
            accessibilityValue: dropboxDetail,
            target: self, action: #selector(dropboxRowTapped), pressStyle: .buttonAlpha
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [webdavRow, dropboxRow]))
    }

    @objc private func webdavRowTapped() {
        presentSubpage(BearyWebDAVSyncViewController())
    }

    @objc private func dropboxRowTapped() {
        presentSubpage(BearyDropboxSyncViewController())
    }

    private func presentSubpage(_ vc: UIViewController) {
        vc.modalPresentationStyle = .fullScreen
        let edgeDismiss = BearyEdgeDismissController()
        edgeDismiss.attach(to: vc)
        vc.transitioningDelegate = edgeDismiss
        subpageEdgeDismiss = edgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}
