import CloudKit
import UIKit

// MARK: - 同步页

/// 同步：iCloud 开关（仅 Wi-Fi 同卡）／局域网开关，局域网开了
/// 同组内展开已配对设备在线行＋配对新设备，不进新页。同步进度
/// 只在首页同步条显示，本页不显进度／上次同步／立即同步。
/// 冲突副本只在有冲突时出现动态组，平时整组消失。云端加密
/// 已去掉（2026-12-23），同步走 iCloud 原生保护。
final class BearySyncSettingsViewController: BearySettingsSubpageViewController {
    /// 子页（冲突列表）的 EdgeDismiss 强持有（transitioningDelegate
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
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        for observer in accountObservers { NotificationCenter.default.removeObserver(observer) }
    }

    /// 删除数据进行中：行尾显「正在删除…」、点按不重入。
    private var isDeletingData = false

    /// 每次探测单独持有结果，退出页面、重探或同账号重登后旧回包失效。
    private final class AccountProbe {
        let owner = SessionManager.shared.currentUser?.id
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let cloud = BearySyncRouter.iCloudEpoch
        var status: CKAccountStatus?
        var errorCode: CKError.Code?

        var isCurrent: Bool {
            let manager = SessionManager.shared
            return owner == manager.currentUser?.id && session == manager.currentSessionGeneration
                && auth == manager.currentAuthEpoch && cloud == BearySyncRouter.iCloudEpoch
        }
    }

    private var accountProbe: AccountProbe?
    private var accountObservers: [NSObjectProtocol] = []

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if accountObservers.isEmpty {
            let changes: [Notification.Name] = [.CKAccountChanged, .NSUbiquityIdentityDidChange,
                .bearyUserDidChange, .bearyReachabilityDidChange, UIApplication.didBecomeActiveNotification]
            accountObservers = changes.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    // 先作废旧结果，下一轮主队列再取 SceneDelegate 更新后的代次。
                    self?.accountProbe = nil
                    self?.syncStateChanged()
                }
            }
        }
        probeICloudAccount()
        render()
        lanSection.pageWillAppear(host: self)
    }

    private func probeICloudAccount() {
        accountProbe = nil
        guard !accountObservers.isEmpty, BearyCloudKitSync.isEnabled else { return }
        let probe = AccountProbe()
        accountProbe = probe
        guard BearyReachability.shared.isOnline else {
            probe.status = .couldNotDetermine
            probe.errorCode = .networkUnavailable
            return
        }
        BearyCloudKitSync.probeAccountAvailability { [weak self] status, errorCode in
            guard let self, self.accountProbe === probe, probe.status == nil,
                  probe.isCurrent, BearyCloudKitSync.isEnabled,
                  BearyReachability.shared.isOnline else { return }
            probe.status = status
            probe.errorCode = errorCode
            self.renderSyncStateDirect()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        accountProbe = nil
        for observer in accountObservers { NotificationCenter.default.removeObserver(observer) }
        accountObservers.removeAll()
        lanSection.pageWillDisappear()
    }

    private var iCloudFootnoteKey: String? {
        guard BearyCloudKitSync.isEnabled else { return "settings.sync.icloud_off_footnote" }
        guard let probe = accountProbe, probe.isCurrent, let status = probe.status else { return nil }
        switch probe.errorCode {
        case .networkUnavailable, .networkFailure: return "settings.sync.icloud_network_footnote"
        case .accountTemporarilyUnavailable: return "settings.sync.icloud_unavailable_footnote"
        case .permissionFailure: return "settings.sync.icloud_restricted_footnote"
        default: break
        }
        switch status {
        case .available: return nil
        case .noAccount: return "settings.sync.icloud_no_account_footnote"
        case .restricted: return "settings.sync.icloud_restricted_footnote"
        case .temporarilyUnavailable: return "settings.sync.icloud_unavailable_footnote"
        case .couldNotDetermine: return "settings.sync.icloud_unknown_footnote"
        @unknown default: return "settings.sync.icloud_unknown_footnote"
        }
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
            if self.accountProbe?.isCurrent != true {
                self.probeICloudAccount()
            }
            self.renderSyncStateDirect()
        }
    }

    /// 同步页内容签名：本页动态行（冲突、iCloud 开关），任一
    /// 变了才值得整页重建。局域网组自带签名、自刷自组。
    private func currentVisibleConflictCount() -> Int {
        BearyConflictSnapshotsViewController.visibleConflicts(
            accountId: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        ).snapshots.count
    }

    private func syncPageSignature(conflictCount: Int) -> String {
        return [
            String(BearyCloudKitSync.isEnabled),
            iCloudFootnoteKey ?? "",
            String(conflictCount),
            String(isDeletingData),
        ].joined(separator: "|")
    }

    /// 广播路径直设重刷：不走整页 crossfade；签名没变直接跳过。
    /// 本地开关操作仍走 render() 的原动效。
    private func renderSyncStateDirect() {
        // 签名和本次渲染使用同一次可见性读取；不跨刷新缓存冲突数。
        let conflictCount = currentVisibleConflictCount()
        let signature = syncPageSignature(conflictCount: conflictCount)
        guard signature != lastRenderedSignature else { return }
        lastRenderedSignature = signature
        renderContent(conflictCount: conflictCount)
    }

    private func render() {
        // 本地操作（开关等）整段重刷交叉淡化；
        // 广播走 renderSyncStateDirect 直设，不闪整页。
        BearyMotion.crossfade(contentStack) {
            let conflictCount = self.currentVisibleConflictCount()
            self.lastRenderedSignature = self.syncPageSignature(conflictCount: conflictCount)
            self.renderContent(conflictCount: conflictCount)
        }
    }

    private func renderContent(conflictCount: Int) {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 冲突副本动态组：只有有冲突时出现，平时整组消失。
        // 同步进度／失败重试不在本页（首页同步条管）。
        if conflictCount > 0 {
            let title = NSString.localizedStringWithFormat(
                NSLocalizedString("settings.sync.conflicts_title", comment: "") as NSString,
                conflictCount
            ) as String
            let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.deepOrangeText, lines: 0)
            titleLabel.text = title
            let content = UIStackView(arrangedSubviews: [
                titleLabel, BearySettingsUI.makeRowSpacer(),
                BearySettingsUI.makeRowChevron(),
            ])
            content.axis = .horizontal
            content.spacing = BearySpace.md
            content.alignment = .center
            let row = BearySettingsUI.makeTappableRow(
                content: content,
                accessibilityLabel: title,
                target: self, action: #selector(conflictsRowTapped), pressStyle: .buttonAlpha
            )
            contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [row]))
        }
        // iCloud 开关＋仅 Wi-Fi 同卡（2026-12-23 设置整合：同步
        // 设置组去组标题，仅 Wi-Fi 并入本卡；只影响自动同步）。
        let (iCloudRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.icloud_sync.title", comment: ""),
            detail: nil,
            isOn: BearyCloudKitSync.isEnabled,
            target: self,
            action: #selector(iCloudSwitchChanged(_:))
        )
        let (wifiRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.sync_prefs.wifi_only", comment: ""),
            detail: NSLocalizedString("settings.sync_prefs.wifi_only_detail", comment: ""),
            isOn: BearySyncPreferences.wifiOnly,
            target: self,
            action: #selector(wifiOnlyChanged(_:))
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [iCloudRow, wifiRow]))
        // 账号可用不代表已经同步。局域网状态只由下方独立开关和设备行展示。
        if let iCloudFootnoteKey {
            let iCloudFootnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            iCloudFootnote.text = NSLocalizedString(iCloudFootnoteKey, comment: "")
            contentStack.addArrangedSubview(iCloudFootnote)
        }
        // 局域网组：开关＋（开了才展开）设备在线行＋配对新设备，
        // 同组内展开，不进新页。
        contentStack.addArrangedSubview(lanSection.sectionView)
        renderDeleteDataCard()
        // 同步去向一段实话：同步到哪、正文不经 Beary 服务器、
        // 只留本机不走。这里说明可选的同步方式，不表示当前已同步。
        let footnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        footnote.text = NSLocalizedString("settings.sync.footnote", comment: "")
            + NSLocalizedString("settings.sync.device_only_footnote", comment: "")
        contentStack.addArrangedSubview(footnote)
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

    /// 删除数据整合入口（2026-12-23 Li 点头预览）：同步页只留一个
    /// 红色入口，点开三选（仅删本机／仅删云端／都删，默认不选）。
    /// 设置主页原「清除本机数据」行与本页原「删除云端数据」行合并
    /// 到此，不再两个危险入口分散。局域网已配对设备数据不在删除
    /// 范围，弹窗脚注写清。
    private func renderDeleteDataCard() {
        let title = NSLocalizedString("settings.delete_data.title", comment: "")
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.destructiveText, lines: 0)
        titleLabel.text = title
        var arranged: [UIView] = [titleLabel, BearySettingsUI.makeRowSpacer()]
        var rowAccessibility = title
        if isDeletingData {
            let detailLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
            detailLabel.text = NSLocalizedString("settings.delete_data.deleting", comment: "")
            arranged.append(detailLabel)
            rowAccessibility += "，" + (detailLabel.text ?? "")
        } else if BearySettingsViewController.hasUnresolvedLocalClear {
            let detailLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
            detailLabel.text = NSLocalizedString("settings.clear_local_data.failed", comment: "")
            arranged.append(detailLabel)
            rowAccessibility += "，" + (detailLabel.text ?? "")
        }
        arranged.append(BearySettingsUI.makeRowChevron())
        let content = UIStackView(arrangedSubviews: arranged)
        content.axis = .horizontal
        content.spacing = BearySpace.md
        content.alignment = .center
        let row = BearySettingsUI.makeTappableRow(
            content: content,
            accessibilityLabel: rowAccessibility,
            target: self, action: #selector(deleteDataRowTapped), pressStyle: .buttonAlpha
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [row]))
    }

    @objc func deleteDataRowTapped() {
        guard !isDeletingData else { return }
        let intent = BearySettingsViewController.prepareLocalClearIntent()
        let sheet = BearyDeleteDataSheetViewController(onDelete: { [weak self] scope in
            self?.requestDeleteData(scope: scope, intent: intent)
        }, onCancel: {
            if let intent = intent { BearySettingsViewController.cancelLocalClearIntent(intent) }
        })
        BearySystemSheet.present(sheet, from: self)
    }

    /// 所有包含本机的选择共用此门：旧未完成标记必须再明示新范围，
    /// 即使用户不是从失败 toast 进入。三选已退场后才呈现确认。
    private func requestDeleteData(scope: BearyDeleteDataScope,
                                   intent: BearyLocalClearIntent?,
                                   forceConfirmation: Bool = false) {
        guard scope != .cloud else {
            if let intent = intent { BearySettingsViewController.cancelLocalClearIntent(intent) }
            performDeleteData(scope: scope)
            return
        }
        guard let intent = intent, BearySettingsViewController.isCurrentLocalClearIntent(intent) else {
            showDeleteDataFailed(key: "settings.clear_local_data.verify_failed", retryScope: scope)
            return
        }
        if intent.requiresFreshConfirmation || forceConfirmation {
            confirmNewLocalDeleteAfterFailure(scope: scope, intent: intent)
        } else {
            verifyThenPerformDeleteData(scope: scope, intent: intent, acknowledgedUnresolved: false)
        }
    }

    /// 明确选择后再做设备验证，核账号代次/操作代次，旧回包不启动新清除。
    private func verifyThenPerformDeleteData(scope: BearyDeleteDataScope,
                                             intent: BearyLocalClearIntent,
                                             acknowledgedUnresolved: Bool) {
        guard BearySettingsViewController.isCurrentLocalClearIntent(intent),
              !intent.requiresFreshConfirmation || acknowledgedUnresolved else {
            showDeleteDataFailed(key: "settings.clear_local_data.verify_failed", retryScope: scope)
            return
        }
        let reason = String(format: NSLocalizedString("settings.clear_local_data.verify_reason", comment: ""), BearyAppLockSettings.biometryName)
        BearyAppLockSettings.evaluate(reason: reason) { [weak self] success in
            guard let self else { return }
            guard success, BearySettingsViewController.isCurrentLocalClearIntent(intent) else {
                BearySettingsViewController.cancelLocalClearIntent(intent)
                BearyToast.show(in: self.view, message: NSLocalizedString("settings.clear_local_data.verify_failed", comment: ""))
                return
            }
            self.performDeleteData(scope: scope, intent: intent, acknowledgedUnresolved: acknowledgedUnresolved)
        }
    }

    /// 执行顺序：都删先云端后本机——云端失败停在原地（本机未动）
    /// 给重试，不假装成功；云端成功本机失败只重试本机。任一步
    /// 失败都不继续下一步。
    private func performDeleteData(scope: BearyDeleteDataScope,
                                   intent: BearyLocalClearIntent? = nil,
                                   acknowledgedUnresolved: Bool = false) {
        guard !isDeletingData else { return }
        if scope != .cloud {
            guard let intent = intent, BearySettingsViewController.isCurrentLocalClearIntent(intent),
                  !intent.requiresFreshConfirmation || acknowledgedUnresolved else {
                showDeleteDataFailed(key: "settings.clear_local_data.verify_failed", retryScope: scope)
                return
            }
        }
        isDeletingData = true
        render()
        switch scope {
        case .local:
            clearLocalData(intent: intent, acknowledgedUnresolved: acknowledgedUnresolved) { [weak self] failures in
                guard let self else { return }
                self.finishDeletingData()
                if failures == 0 {
                    self.showDeleteDataDone(key: "settings.clear_local_data.done")
                } else {
                    self.showDeleteDataFailed(key: "settings.clear_local_data.failed", retryScope: .local)
                }
            }
        case .cloud:
            deleteCloudData { [weak self] error in
                guard let self else { return }
                self.finishDeletingData()
                if let error {
                    self.showCloudDeleteError(error, retryScope: .cloud)
                } else {
                    self.showDeleteDataDone(key: "settings.sync.delete_cloud_data.done")
                    // 开关还开着就照常踢一轮：新容器建区，本机数据
                    // 按新容器口径同步（弹窗文案已说清会重新上传）。
                    if BearyCloudKitSync.isEnabled {
                        BearyEntrySync.shared.kickForCurrentUser()
                    }
                }
            }
        case .both:
            deleteCloudData { [weak self] error in
                guard let self else { return }
                if let error {
                    self.finishDeletingData()
                    self.showCloudDeleteError(error, retryScope: .both)
                    return
                }
                self.clearLocalData(intent: intent, acknowledgedUnresolved: acknowledgedUnresolved) { [weak self] failures in
                    guard let self else { return }
                    self.finishDeletingData()
                    if failures == 0 {
                        self.showDeleteDataDone(key: "settings.delete_data.done_both")
                    } else {
                        self.showDeleteDataFailed(key: "settings.clear_local_data.failed", retryScope: .local)
                    }
                }
            }
        }
    }

    private func finishDeletingData() {
        isDeletingData = false
        render()
    }

    private func showDeleteDataDone(key: String) {
        BearyToast.show(in: view, message: NSLocalizedString(key, comment: ""))
    }

    private func showDeleteDataFailed(key: String, retryScope: BearyDeleteDataScope) {
        BearyToast.show(
            in: view,
            message: NSLocalizedString(key, comment: ""),
            actionTitle: NSLocalizedString("common.retry", comment: ""),
            action: { [weak self] in
                guard let self = self else { return }
                switch retryScope {
                case .local:
                    // 旧失败目标身份不明：这次是新的本机清除授权，必须再次
                    // 明示范围并设备验证；取消不会触发清除或移走未完成标记。
                    self.requestDeleteData(scope: .local, intent: BearySettingsViewController.prepareLocalClearIntent(),
                                           forceConfirmation: true)
                case .both:
                    // 云端未成功、原本机授权也已过时，重新选择范围与验证。
                    self.deleteDataRowTapped()
                case .cloud:
                    self.performDeleteData(scope: .cloud)
                }
            }
        )
    }

    private func confirmNewLocalDeleteAfterFailure(scope: BearyDeleteDataScope,
                                                   intent: BearyLocalClearIntent) {
        guard !isDeletingData else { return }
        let title = scope == .both
            ? NSLocalizedString("settings.delete_data.option.both.title", comment: "")
            : NSLocalizedString("settings.delete_data.option.local.title", comment: "")
        let message = scope == .both
            ? NSLocalizedString("settings.clear_local_data.retry_both_message", comment: "")
            : NSLocalizedString("settings.clear_local_data.retry_new_message", comment: "")
        BearyConfirmSheet.show(from: self, title: title, message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.clear", comment: ""), style: .destructive) { [weak self] in
                self?.verifyThenPerformDeleteData(scope: scope, intent: intent, acknowledgedUnresolved: true)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel) {
                BearySettingsViewController.cancelLocalClearIntent(intent)
            },
        ], onDismissWithoutAction: {
            BearySettingsViewController.cancelLocalClearIntent(intent)
        })
    }

    private func showCloudDeleteError(_ error: Error, retryScope: BearyDeleteDataScope) {
        if let deleteError = error as? BearyCloudKitSync.CloudDataDeleteError,
           deleteError == .iCloudUnavailable {
            BearyToast.show(
                in: view,
                message: NSLocalizedString("settings.sync.delete_cloud_data.unavailable", comment: "")
            )
        } else {
            showDeleteDataFailed(key: "settings.sync.delete_cloud_data.failed", retryScope: retryScope)
        }
    }

    /// 删云端：删前先停引擎，在途 iCloud 轮次作废、缓存 transport
    /// 全丢（镜像／墓碑镜像随 stop 清空），删到一半不许推回重建；
    /// 局域网 transport 不动。开关保持，下次同步当新容器。
    private func deleteCloudData(completion: @escaping (Error?) -> Void) {
        BearySyncRouter.invalidateICloudRuns()
        BearySyncRouter.dropAllICloudTransports()
        Task {
            do {
                try await BearyCloudKitSync.deleteCloudData()
                await MainActor.run { completion(nil) }
            } catch {
                await MainActor.run { completion(error) }
            }
        }
    }

    /// 删本机：走设置页原清除口径共享实现（防重入／持久标记／
    /// 清后广播都在那边），本页只收失败数给结果提示。
    private func clearLocalData(intent: BearyLocalClearIntent?,
                                acknowledgedUnresolved: Bool,
                                completion: @escaping (Int) -> Void) {
        guard let intent = intent else {
            completion(1)
            return
        }
        BearySettingsViewController.performClearLocalDataShared(intent: intent,
                                                               acknowledgedUnresolved: acknowledgedUnresolved,
                                                               completion: completion)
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
        probeICloudAccount()
        render()
    }

}

// MARK: - 删除数据三选弹窗（2026-12-23 Li 点头预览）

/// 删除范围：仅删本机／仅删云端／本机和云端都删。
enum BearyDeleteDataScope {
    case local
    case cloud
    case both
}

/// 悬浮弹窗（七成线以下）：左上小灰字「删除数据」、无大标题、无 ×、
/// 下滑关闭；三张选项卡默认不选，选了才启用红色删除钮，防误触。
/// 每项后果直接写在选项下；局域网已配对设备不在删除范围，脚注写清。
final class BearyDeleteDataSheetViewController: UIViewController, BearySystemSheetSizing {
    private let onDelete: (BearyDeleteDataScope) -> Void
    private let onCancel: () -> Void
    private var resolved = false
    private var selectedScope: BearyDeleteDataScope?
    private var optionButtons: [UIButton] = []
    private let deleteButton = BearyHit44Button(type: .system)
    private let heightCache = BearySystemSheet.HeightCache()
    private let contentStack = UIStackView()

    init(onDelete: @escaping (BearyDeleteDataScope) -> Void, onCancel: @escaping () -> Void) {
        self.onDelete = onDelete
        self.onCancel = onCancel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)
        view.backgroundColor = BearyColors.sheetBackground

        let titleLabel = UILabel()
        titleLabel.text = NSLocalizedString("settings.delete_data.title", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0

        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.addArrangedSubview(titleLabel)
        contentStack.setCustomSpacing(BearySpace.lg, after: titleLabel)

        let options: [(BearyDeleteDataScope, String, String)] = [
            (.local, "settings.delete_data.option.local.title", "settings.delete_data.option.local.detail"),
            (.cloud, "settings.delete_data.option.cloud.title", "settings.delete_data.option.cloud.detail"),
            (.both, "settings.delete_data.option.both.title", "settings.delete_data.option.both.detail"),
        ]
        for (index, option) in options.enumerated() {
            let button = makeOptionButton(titleKey: option.1, detailKey: option.2)
            button.tag = index
            button.addTarget(self, action: #selector(optionTapped(_:)), for: .touchUpInside)
            optionButtons.append(button)
            contentStack.addArrangedSubview(button)
        }

        let lanNote = UILabel()
        lanNote.text = NSLocalizedString("settings.delete_data.lan_note", comment: "")
        lanNote.font = BearyDynamicType.captionFont()
        lanNote.adjustsFontForContentSizeCategory = true
        lanNote.textColor = BearyColors.gray
        lanNote.numberOfLines = 0
        contentStack.addArrangedSubview(lanNote)
        contentStack.setCustomSpacing(BearySpace.lg, after: lanNote)
        // 余高出口：detent 比内容高时余高落说明与删除钮之间，
        // 不拉选项卡（录音钮拉伸同族教训）；量高时归零。
        let bottomSpacer = UIView()
        bottomSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        BearySheetSizing.pinSpacerHeightToZeroForFitting(bottomSpacer)
        contentStack.addArrangedSubview(bottomSpacer)
        contentStack.setCustomSpacing(0, after: bottomSpacer)

        deleteButton.setTitle(NSLocalizedString("settings.delete_data.action", comment: ""), for: .normal)
        deleteButton.titleLabel?.font = BearyDynamicType.buttonFont()
        deleteButton.titleLabel?.adjustsFontForContentSizeCategory = true
        deleteButton.setTitleColor(.white, for: .normal)
        deleteButton.backgroundColor = BearyColors.red
        deleteButton.clipsToBounds = true
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.bearyApplyUnifiedButtonRules(minimumHeight: BearyHit44.minSize)
        deleteButton.bearyAddPressFeedback()
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        contentStack.addArrangedSubview(deleteButton)
        refreshSelection()

        view.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            contentStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            contentStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 红钮全圆角按 bounds 半高同步（999+masksToBounds 会裁空，铁律）。
        deleteButton.layer.cornerRadius = min(deleteButton.bounds.height, deleteButton.bounds.width) / 2
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = BearySystemSheet.sheetWidth(for: self)
        let measured = heightCache.fittingHeight(
            width: width, contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize,
            safeBottom: view.safeAreaInsets.bottom
        ) {
            BearySheetChrome.titleTopInset + BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(contentStack, widthInset: BearySpace.lg * 2)],
                sheetWidth: width
            ).reduce(0) { $0 + ceil($1) }
        }
        BearySystemSheet.applyComposedContentSize(
            for: self,
            fittingHeights: [measured],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    /// 选项卡：单选圆＋标题＋后果说明，整卡可点（热区即卡面，≥44）。
    private func makeOptionButton(titleKey: String, detailKey: String) -> UIButton {
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.backgroundColor = BearyColors.surface1
        button.layer.cornerRadius = BearyCorners.groupedCard
        button.layer.borderWidth = 1.5
        button.layer.borderColor = UIColor.clear.cgColor
        button.bearyAddPressFeedback()
        button.setContentHuggingPriority(.required, for: .vertical)

        let radio = UIView()
        radio.translatesAutoresizingMaskIntoConstraints = false
        radio.layer.cornerRadius = 11 // beary-lint: allow（22 单选圆半高）
        radio.layer.borderWidth = 1.5
        radio.layer.borderColor = BearyColors.gray.cgColor
        radio.isUserInteractionEnabled = false
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = BearyColors.orange
        dot.layer.cornerRadius = 6 // beary-lint: allow（12 选中点半高）
        dot.isHidden = true
        dot.isUserInteractionEnabled = false
        radio.addSubview(dot)

        let titleLabel = UILabel()
        titleLabel.text = NSLocalizedString(titleKey, comment: "")
        titleLabel.font = BearyDynamicType.secondarySemiboldFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.numberOfLines = 0
        titleLabel.isUserInteractionEnabled = false

        let detailLabel = UILabel()
        detailLabel.text = NSLocalizedString(detailKey, comment: "")
        detailLabel.font = BearyDynamicType.secondaryFont()
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.gray
        detailLabel.numberOfLines = 0
        detailLabel.isUserInteractionEnabled = false

        let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.isUserInteractionEnabled = false

        button.addSubview(radio)
        button.addSubview(textStack)
        NSLayoutConstraint.activate([
            radio.widthAnchor.constraint(equalToConstant: 22),
            radio.heightAnchor.constraint(equalToConstant: 22),
            radio.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearySpace.lg),
            radio.topAnchor.constraint(equalTo: button.topAnchor, constant: BearySpace.lg),
            dot.widthAnchor.constraint(equalToConstant: 12),
            dot.heightAnchor.constraint(equalToConstant: 12),
            dot.centerXAnchor.constraint(equalTo: radio.centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: radio.centerYAnchor),
            textStack.leadingAnchor.constraint(equalTo: radio.trailingAnchor, constant: BearySpace.md),
            textStack.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -BearySpace.lg),
            textStack.topAnchor.constraint(equalTo: button.topAnchor, constant: BearySpace.lg),
            textStack.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -BearySpace.lg),
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyHit44.minSize),
        ])
        button.accessibilityLabel = (titleLabel.text ?? "") + "。" + (detailLabel.text ?? "")
        return button
    }

    @objc private func optionTapped(_ sender: UIButton) {
        selectedScope = [.local, .cloud, .both][sender.tag]
        refreshSelection()
    }

    private func refreshSelection() {
        let scopes: [BearyDeleteDataScope] = [.local, .cloud, .both]
        for (index, button) in optionButtons.enumerated() {
            let isSelected = selectedScope == scopes[index]
            button.layer.borderColor = isSelected ? BearyColors.orange.cgColor : UIColor.clear.cgColor
            button.backgroundColor = isSelected ? BearyColors.profileThemeWarmBackground : BearyColors.surface1
            // 单选圆内点：radio 是首个子视图、dot 是其首个子视图。
            button.subviews.first?.subviews.first?.isHidden = !isSelected
            if isSelected {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
        deleteButton.isEnabled = selectedScope != nil
        deleteButton.alpha = selectedScope == nil ? BearyButton.disabledAlpha : 1
    }

    @objc private func deleteTapped() {
        guard !resolved, let selectedScope else { return }
        resolved = true
        dismiss(animated: BearyMotion.animated(true)) { [onDelete] in
            onDelete(selectedScope)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 与确认 sheet 同一退场规则；下滑/点遮罩只撤销这次选择，不动数据。
        if isBeingDismissed && !resolved {
            resolved = true
            onCancel()
        }
    }
}
