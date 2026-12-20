import UIKit

// MARK: - 同步页

/// 同步（2026-12-16 重构版，Li 点头预览）：删「同步状态」大卡；
/// 顶部只在有待同步／冲突副本时出现动态组，平时整组消失。iCloud 同步
/// 组：iCloud 一行开关。
/// 局域网单独「设备之间」组。状态平时看时间线缝线。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（局域网同步页）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改，此前是
    /// fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?

    init() { super.init(title: NSLocalizedString("settings.sync.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 只订组合态发布广播一条：publishCombinedSyncState 每轮连发
        // DidPublish＋DidChange 两条，两条都订会让整页一轮重刷两遍
        // （2026-12-19 真机整页闪）。DidPublish 在 currentUser 守卫
        // 之前发、带账号，游客轮次也靠它；登录账号的展示快照在同
        // 一主线程块内随后更新，syncStateChanged 合并到下一 runloop
        // 再读，读到的已是新快照。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidPublish, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: BearyLANSyncEnabled.didChangeNotification, object: nil
        )
        // 加密状态／迁移进度变化刷新「加密」组行尾（片 4）。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncEncryptionStateDidChange, object: nil
        )
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 系统 iCloud 账号可用态（批3 6A）：nil 未探明（不先吓用户），
    /// 探明不可用且开关开着时云同步组下脚注说清不会同步。
    private var iCloudAccountAvailable: Bool?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从子页回来即刷新行尾状态，不留进页时的旧快照。
        render()
        startElapsedTimerIfNeeded()
        probeICloudAccount()
    }

    private func probeICloudAccount() {
        BearyCloudKitSync.probeAccountAvailability { [weak self] available in
            guard let self, self.iCloudAccountAvailable != available else { return }
            self.iCloudAccountAvailable = available
            if self.isViewLoaded, self.view.window != nil {
                // 签名含账号态，直设重刷不整页交叉淡化闪一下。
                self.renderSyncStateDirect()
            }
        }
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
                self.renderSyncStateDirect()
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

    /// 同步状态广播合并：同一 runloop 内连到的多条只处理一次，
    /// 且等发布块把展示快照写完再读（DidPublish 先于快照更新发）。
    private var syncStateRefreshScheduled = false
    /// 上次已渲染的同步页签名：签名没变不重刷整页。
    private var lastRenderedSignature: String?

    @objc private func syncStateChanged() {
        guard !syncStateRefreshScheduled else { return }
        syncStateRefreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.syncStateRefreshScheduled = false
            self.renderSyncStateDirect()
            if self.isViewLoaded, self.view.window != nil {
                self.startElapsedTimerIfNeeded()
            }
        }
    }

    /// 同步页内容签名：状态／腿标题／失败文案及
    /// 本页其他动态行（路、局域网、加密、冲突、日志），
    /// 任一变了才值得整页重建；已用秒数不进签名（定时器只改
    /// 那一行文字）。
    private func syncPageSignature() -> String {
        let sync = BearyEntrySync.shared
        let encryption = BearySyncEncryptionController.shared.state
        let conflictCount = BearyConflictSnapshotsViewController.visibleConflicts(
            accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        ).snapshots.count
        let logSignature = BearySyncLog.entries().prefix(10)
            .map { "\($0.at)-\($0.road)-\($0.succeeded)" }.joined(separator: ",")
        return [
            sync.displaySyncState.rawValue,
            sync.displaySyncingLegTitles.joined(separator: ","),
            sync.displaySyncFailureText ?? "",
            String(describing: sync.currentRoadKind),
            onOffDetail(isOn: BearyLANSyncEnabled.isEnabled),
            String(BearyCloudKitSync.isEnabled),
            String(describing: iCloudAccountAvailable),
            encryption.detailText,
            String(encryption.showsRecoveryCodeRow),
            String(conflictCount),
            logSignature,
        ].joined(separator: "|")
    }

    /// 同步状态路径直设重刷：不走整页 crossfade（状态广播一轮
    /// 多条，交叉淡化叠整页重建即整页闪）；签名没变直接跳过。
    /// 本地开关操作仍走 render() 的原动效。
    private func renderSyncStateDirect() {
        let signature = syncPageSignature()
        guard signature != lastRenderedSignature else { return }
        lastRenderedSignature = signature
        renderContent()
    }

    private func onOffDetail(isOn: Bool) -> String {
        NSLocalizedString(
            isOn ? "settings.sync.enabled_on" : "settings.sync.enabled_off",
            comment: ""
        )
    }

    private func render() {
        // 本地操作（开关等）整段重刷交叉淡化（数字/可用态不硬切）；
        // 同步状态广播走 renderSyncStateDirect 直设，不闪整页。
        lastRenderedSignature = syncPageSignature()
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
        // iCloud 同步组：iCloud 一行开关（云端只走 iCloud，与下面
        // 设备之间的局域网同步分开，不混称云同步）。
        let (iCloudRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.icloud_sync.title", comment: ""),
            detail: nil,
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync.cloud_group", comment: ""),
            rows: [iCloudRow]
        ))
        // iCloud 未开启说清（批3 6A）：开关关、或开关开但系统
        // iCloud 账号不可用，组下脚注各说一句后果与下一步；
        // 可用／未探明不加字，页面保持安静。
        let iCloudFootnoteKey: String?
        if !BearyCloudKitSync.isEnabled {
            iCloudFootnoteKey = "settings.sync.icloud_off_footnote"
        } else if iCloudAccountAvailable == false {
            iCloudFootnoteKey = "settings.sync.icloud_unavailable_footnote"
        } else {
            iCloudFootnoteKey = nil
        }
        if let iCloudFootnoteKey {
            let iCloudFootnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            iCloudFootnote.text = NSLocalizedString(iCloudFootnoteKey, comment: "")
            contentStack.addArrangedSubview(iCloudFootnote)
        }
        // 设备之间：局域网同步单独一组，和 iCloud 同步分开。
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

    /// 同步设置（2026-12-19 精简）：只留仅 WiFi，本机偏好，
    /// 只管自动轮次。
    private func renderPreferencesCard() {
        func switchRow(titleKey: String, detailKey: String, isOn: Bool, action: Selector) -> UIStackView {
            bearySettingsSwitchContent(
                title: NSLocalizedString(titleKey, comment: ""),
                detail: NSLocalizedString(detailKey, comment: ""),
                isOn: isOn, target: self, action: action
            ).row
        }
        let rows: [UIView] = [
            switchRow(titleKey: "settings.sync_prefs.wifi_only",
                      detailKey: "settings.sync_prefs.wifi_only_detail",
                      isOn: BearySyncPreferences.wifiOnly,
                      action: #selector(wifiOnlyChanged(_:))),
        ]
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.sync_prefs.title", comment: ""),
            rows: rows
        ))
    }

    @objc private func wifiOnlyChanged(_ sender: UISwitch) {
        BearySyncPreferences.wifiOnly = sender.isOn
        if !sender.isOn {
            BearyEntrySync.shared.kickForCurrentUser()
        }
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
        // 刚打开开关时账号态可能还没探明，补探一次让脚注及时出现。
        probeICloudAccount()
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
