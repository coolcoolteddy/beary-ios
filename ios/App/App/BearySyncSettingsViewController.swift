import UIKit

// MARK: - 同步页

/// 同步：同步状态／iCloud 开关／局域网／WebDAV（2026-12-11 Li 定：
/// 存储与数据组下同步状态、局域网同步两行合成一个「同步」行，点按进
/// 本页；WebDAV 入口由 #3216 跟进支补；iCloud 开关 2026-12-13 补——
/// 引擎默认开、总开关一直在 BearyCloudKitSync.isEnabled，此前无 UI）。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（数据状态／局域网同步页）的 EdgeDismiss 强持有（transitioningDelegate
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

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let sync = BearyEntrySync.shared
        let state = sync.displaySyncState
        let displayAccountId = sync.displayAccountId
        if state != .synced { syncedDetailCache = nil }
        let detailText = (state == .synced && syncedDetailCache?.accountId == displayAccountId)
            ? (syncedDetailCache?.text ?? state.displayText) : state.displayText
        let syncStatusRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.sync_status.title", comment: ""), detail: detailText), accessibilityLabel: NSLocalizedString("settings.sync_status.title", comment: ""), accessibilityValue: detailText, target: self, action: #selector(syncStatusRowTapped), pressStyle: .buttonAlpha)
        // 已同步时行尾补上次同步时间，与设置页同步行同口径（复用既有
        // key）；回包时账号或状态已变即丢弃，不把旧时间写到新态上。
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
            detail: iCloudDetail(),
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        let lanRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.lan_sync.title", comment: ""), detail: onOffDetail(isOn: BearyLANSyncEnabled.isEnabled)), accessibilityLabel: NSLocalizedString("settings.lan_sync.title", comment: ""), accessibilityValue: onOffDetail(isOn: BearyLANSyncEnabled.isEnabled), target: self, action: #selector(lanRowTapped), pressStyle: .buttonAlpha)
        let webdavRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.webdav_sync.title", comment: ""), detail: onOffDetail(isOn: BearyWebDAVEnabled.isEnabled)), accessibilityLabel: NSLocalizedString("settings.webdav_sync.title", comment: ""), accessibilityValue: onOffDetail(isOn: BearyWebDAVEnabled.isEnabled), target: self, action: #selector(webdavRowTapped), pressStyle: .buttonAlpha)
        let dropboxDetail = BearyDropboxAccount.isConnected
            ? onOffDetail(isOn: BearyDropboxEnabled.isEnabled)
            : NSLocalizedString("settings.dropbox_sync.not_connected", comment: "")
        let dropboxRow = BearySettingsUI.makeTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.dropbox_sync.title", comment: ""), detail: dropboxDetail), accessibilityLabel: NSLocalizedString("settings.dropbox_sync.title", comment: ""), accessibilityValue: dropboxDetail, target: self, action: #selector(dropboxRowTapped), pressStyle: .buttonAlpha)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [syncStatusRow, iCloudRow, lanRow, webdavRow, dropboxRow]))
        renderUnsyncedRow()
        renderPreferencesCard()
        renderLogCard()
    }

    /// 未同步提示：有待同步篇时一行红点＋篇数（开关关了不显示）。
    private func renderUnsyncedRow() {
        guard BearySyncPreferences.unsyncedBadge, unsyncedCount > 0 else { return }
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

    /// iCloud 行说明随实际生效状态走：开关是偏好，WebDAV 打开时
    /// iCloud 暂停、没登录 iCloud 时同步不了，都明说，不假装在同步。
    private func iCloudDetail() -> String {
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

    @objc private func syncStatusRowTapped() {
        let vc = BearyDataStatusViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：安全页 devicesRowTapped／mcpRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func lanRowTapped() {
        let vc = BearyLANSyncViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：syncStatusRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }
}
