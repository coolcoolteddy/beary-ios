import UIKit

// MARK: - 同步页

/// 同步（2026-12-20 轻版 v2，Li 点头预览）：只留 iCloud／局域网
/// 两个开关，局域网开了同组内展开已配对设备在线行＋配对新设备，
/// 不进新页。同步进度只在首页同步条显示，本页不显进度／上次
/// 同步／立即同步。加密组与仅 WiFi 保留（无其他入口）；冲突
/// 副本只在有冲突时出现动态组，平时整组消失。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（加密页／冲突列表）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?

    /// 局域网组内嵌控制器：开关／设备行／配对流程全在它里面，
    /// 本页只把它的 sectionView 放进内容列，不再进局域网新页。
    private let lanSection = BearyLANSyncSectionController()

    init() { super.init(title: NSLocalizedString("settings.sync.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 冲突副本数随同步轮次变：订组合态发布广播一条，签名没变
        // 不重刷（见 syncPageSignature）。进度本身不在本页显示。
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidPublish, object: nil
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
        // 从子页回来即刷新行尾状态，不留进页时的旧快照；
        // 局域网组同理（切号重建 view-model、起同账号发现）。
        render()
        lanSection.pageWillAppear(host: self)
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
        lanSection.pageWillDisappear()
    }

    /// 广播合并：同一 runloop 内连到的多条只处理一次。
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
        }
    }

    /// 同步页内容签名：本页动态行（冲突、加密、iCloud 开关），
    /// 任一变了才值得整页重建。局域网组自带签名、自刷自组。
    private func syncPageSignature() -> String {
        let encryption = BearySyncEncryptionController.shared.state
        let conflictCount = BearyConflictSnapshotsViewController.visibleConflicts(
            accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        ).snapshots.count
        return [
            String(BearyCloudKitSync.isEnabled),
            String(describing: iCloudAccountAvailable),
            encryption.detailText,
            String(encryption.showsRecoveryCodeRow),
            String(conflictCount),
        ].joined(separator: "|")
    }

    /// 广播路径直设重刷：不走整页 crossfade；签名没变直接跳过。
    /// 本地开关操作仍走 render() 的原动效。
    private func renderSyncStateDirect() {
        let signature = syncPageSignature()
        guard signature != lastRenderedSignature else { return }
        lastRenderedSignature = signature
        renderContent()
    }

    private func render() {
        // 本地操作（开关等）整段重刷交叉淡化；
        // 广播走 renderSyncStateDirect 直设，不闪整页。
        lastRenderedSignature = syncPageSignature()
        BearyMotion.crossfade(contentStack) { self.renderContent() }
    }

    private func renderContent() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 冲突副本动态组：只有有冲突时出现，平时整组消失。
        // 同步进度／失败重试不在本页（首页同步条管）。
        let conflictCount = BearyConflictSnapshotsViewController.visibleConflicts(accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId).snapshots.count
        if conflictCount > 0 {
            let title = NSString.localizedStringWithFormat(
                NSLocalizedString("settings.sync.conflicts_title", comment: "") as NSString,
                conflictCount
            ) as String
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
            let row = BearySettingsUI.makeTappableRow(
                content: content,
                accessibilityLabel: title,
                accessibilityValue: actionLabel.text,
                target: self, action: #selector(conflictsRowTapped), pressStyle: .buttonAlpha
            )
            contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [row]))
        }
        // iCloud 开关单独一卡（轻版预览：无组标题、无说明行）。
        let (iCloudRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.icloud_sync.title", comment: ""),
            detail: nil,
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [iCloudRow]))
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
        // 局域网组：开关＋（开了才展开）设备在线行＋配对新设备，
        // 同组内展开，不进新页。
        contentStack.addArrangedSubview(lanSection.sectionView)
        renderEncryptionGroup()
        renderPreferencesCard()
        // 同步去向两行实话（第25项）：一行说清同步到哪、正文不经
        // Beary 服务器，一行说清只留本机不走；与上方 iCloud 关闭/
        // 不可用脚注分工不同（那两句说当前状态，这两句说去向）。
        for key in ["settings.sync.footnote", "settings.sync.device_only_footnote"] {
            let label = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            label.text = NSLocalizedString(key, comment: "")
            contentStack.addArrangedSubview(label)
        }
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

}
