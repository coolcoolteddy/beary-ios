import AVFoundation
import CoreImage
import UIKit

// ===== 局域网同步组（2026-12-20 轻版 v2，Li 点头预览）=====
// 不再是独立页：内嵌在同步设置页里，只留局域网开关；开了同组内
// 展开已配对设备在线行（左滑取消配对）＋配对新设备（亮码/输码/
// 扫码，流程不变）。同步进度／上次同步／立即同步／步号不在这里
// 显示，进度只看首页同步条。
// 配对与状态逻辑在 BearyLANSyncViewModel（BearyLANSyncSettingsModel.swift），
// 本文件只做布局与 sheet 转接。文案一律走 settings.lan_sync.*。

final class BearyLANSyncSectionController: NSObject {

    /// 组容器：同步页把它放进自己的内容列；本控制器往里重建
    /// 局域网卡（＋同账号发现卡，出现候选时才有）。
    let sectionView = UIStackView()

    /// 宿主同步页：sheet／确认框从它 present，toast 落在它的 view。
    private weak var hostViewController: UIViewController?

    override init() {
        super.init()
        sectionView.translatesAutoresizingMaskIntoConstraints = false
        sectionView.axis = .vertical
        sectionView.spacing = BearySpace.xxl
        sectionView.alignment = .fill
        viewModel = makeViewModel()
        wireViewModel()
        NotificationCenter.default.addObserver(
            self, selector: #selector(lanSwitchChangedElsewhere),
            name: BearyLANSyncEnabled.didChangeNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(appDidEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var viewModel: BearyLANSyncViewModel!
    private var accountId: Int? { SessionManager.shared.currentUser?.id }

    /// 整页可见签名：view-model 回调时签名没变就不全量重建，
    /// 免得状态广播打断左滑设备行与读屏焦点。
    private var lastRenderKey: String?

    private func renderKey() -> String {
        let devices = viewModel.pairedDevices.map {
            "\($0.peerDeviceId):\($0.peerDeviceName ?? ""):\(viewModel.onlinePeerIDs.contains($0.peerDeviceId))"
        }.joined(separator: ",")
        let candidates = discoveryCandidates.map { "\($0.rand):\($0.epoch)" }.joined(separator: ",")
        return "\(BearyLANSyncEnabled.isEnabled)|\(viewModel.isPeerOnline)|\(devices)|\(accountId ?? 0)|\(candidates)|\(discoveryBusy)|\(connectingCandidateRand ?? "-")"
    }

    /// 当前左滑露出的设备行（同一时间只露一行；重刷即复位）。
    private weak var revealedDeviceRow: BearyLANDeviceRowView?

    // Same-account discovery state. The service exists only while a
    // signed-in account is on this page; stopping clears its keys.
    private var discoveryService: BearyLANDiscoveryService?
    private var discoveryAccountId: Int?
    private var discoveryCandidates: [BearyLANDiscoveryCandidate] = []
    private var discoveryBusy = false
    private var connectingCandidateRand: String?
    private var isPageVisible = false
    private var discoveryPausedForPairingSheet = false
    private var lastConfirmWasInitiator = false

    /// 宿主同步页出现：切号后回来 view-model 按新号重建，
    /// 设备列表与在线态即按新号读；同账号发现只在页可见时跑。
    func pageWillAppear(host: UIViewController) {
        hostViewController = host
        isPageVisible = true
        if viewModel.accountId != accountId {
            viewModel = makeViewModel()
            wireViewModel()
        }
        viewModel.refreshDevices()
        viewModel.ensureSessionStartedIfEnabled(isOn: BearyLANSyncEnabled.isEnabled)
        startDiscoveryIfNeeded()
        render()
    }

    func pageWillDisappear() {
        isPageVisible = false
        stopDiscovery()
    }

    @objc private func appDidEnterBackground() {
        stopDiscovery()
    }

    @objc private func appWillEnterForeground() {
        if isPageVisible {
            startDiscoveryIfNeeded()
        }
    }

    private func makeViewModel() -> BearyLANSyncViewModel {
        BearyLANSyncViewModel(accountId: accountId)
    }

    private func wireViewModel() {
        viewModel.onStateChanged = { [weak self] in
            guard let self else { return }
            if self.renderKey() != self.lastRenderKey {
                self.render()
            }
            (self.hostViewController?.presentedViewController as? BearyLANPairingSheetViewController)?.refresh()
        }
    }

    @objc private func lanSwitchChangedElsewhere() {
        viewModel.ensureSessionStartedIfEnabled(isOn: BearyLANSyncEnabled.isEnabled)
        if BearyLANSyncEnabled.isEnabled {
            startDiscoveryIfNeeded()
        } else {
            stopDiscovery()
        }
        render()
    }

    // MARK: - 渲染（全量重建组容器）

    private func render() {
        lastRenderKey = renderKey()
        for view in sectionView.arrangedSubviews {
            sectionView.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        revealedDeviceRow = nil
        // 轻版（Li 2026-12-20）：关只留开关；开同组内展开已配对
        // 设备在线行＋配对新设备。同步中也不藏配对、不显进度，
        // 进度只在首页同步条。
        var rows: [UIView] = [makeSwitchRow()]
        if BearyLANSyncEnabled.isEnabled {
            rows.append(contentsOf: makeDeviceRows())
            rows.append(makePairRow())
        }
        sectionView.addArrangedSubview(
            BearySettingsUI.makeGroupCard(title: nil, rows: rows, repinCoverButtons: false).card
        )
        // 同账号发现：附近真有可配对候选时才在组下出现一卡，
        // 平时不占地方（发现本身只在页可见＋开关开时跑）。
        if BearyLANSyncEnabled.isEnabled, accountId != nil, !discoveryCandidates.isEmpty {
            renderSameAccountCard()
        }
    }

    /// 已配对设备行：只写在线／离线，不带上次同步时间；
    /// 左滑取消配对不变。没配对过就不出行（组里只剩开关＋配对）。
    private func makeDeviceRows() -> [UIView] {
        viewModel.pairedDevices.map { device in
            let name = device.peerDeviceName.nonBlank
                ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
            let online = viewModel.onlinePeerIDs.contains(device.peerDeviceId)
            let row = BearyLANDeviceRowView(
                deviceName: name,
                detail: NSLocalizedString(
                    online ? "settings.lan_sync.device_online" : "settings.lan_sync.device_offline",
                    comment: ""
                )
            )
            row.onReveal = { [weak self, weak row] in
                guard let self, let row else { return }
                self.revealedDeviceRow?.hideDelete(animated: true)
                self.revealedDeviceRow = row
            }
            row.onUnpair = { [weak self] in
                self?.confirmUnpair(device: device)
            }
            return row
        }
    }

    private func makeSwitchRow() -> UIView {
        // 游客也能用局域网同步（Li 2026-12-08 定）：开关不置灰。
        // 轻版无说明行，只留标题＋开关（预览定版）。
        bearySettingsSwitchContent(
            title: NSLocalizedString("settings.lan_sync.title", comment: ""),
            detail: nil,
            isOn: BearyLANSyncEnabled.isEnabled,
            target: self,
            action: #selector(switchChanged(_:))
        ).row
    }

    private func makePairRow() -> UIView {
        bearySettingsTappableRow(
            content: bearySettingsNavContent(
                title: NSLocalizedString("settings.lan_sync.pair_new", comment: ""),
                detail: nil
            ),
            accessibilityLabel: NSLocalizedString("settings.lan_sync.pair_new", comment: ""),
            target: self, action: #selector(pairRowTapped)
        )
    }

    // MARK: - Same-account discovery card

    private func renderSameAccountCard() {
        // 只在有候选时才渲染本卡（见 render），无空态分支。
        var rows: [UIView] = []
        for (index, candidate) in discoveryCandidates.enumerated() {
            rows.append(makeSameAccountRow(candidate: candidate, index: index))
        }
        sectionView.addArrangedSubview(BearySettingsUI.makeGroupCard(
            title: NSLocalizedString("settings.lan_sync.same_account_title", comment: ""),
            rows: rows, repinCoverButtons: false
        ).card)
    }

    private func makeSameAccountRow(candidate: BearyLANDiscoveryCandidate, index: Int) -> UIView {
        let nameLabel = BearySettingsUI.makeLabel(
            font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0,
            lineBreakMode: .byTruncatingTail
        )
        // 候选没有可展示的设备名（只有随机标识）：多台时带序号，
        // 视觉与读屏都能分清点的是哪一台。
        let deviceName = NSLocalizedString("settings.lan_sync.same_account_device", comment: "")
        let ordinalSuffix = discoveryCandidates.count > 1 ? " \(index + 1)" : ""
        nameLabel.text = deviceName + ordinalSuffix
        let connectButton = UIButton(type: .custom)
        connectButton.translatesAutoresizingMaskIntoConstraints = false
        let isConnecting = connectingCandidateRand == candidate.rand
        connectButton.setTitle(
            NSLocalizedString(
                isConnecting
                    ? "settings.lan_sync.same_account_connecting"
                    : "settings.lan_sync.same_account_connect",
                comment: ""
            ),
            for: .normal
        )
        connectButton.setTitleColor(BearyColors.ink, for: .normal)
        connectButton.setTitleColor(BearyColors.gray, for: .disabled)
        connectButton.titleLabel?.font = BearyDynamicType.smallActionFont()
        connectButton.titleLabel?.adjustsFontForContentSizeCategory = true
        // 点击即锁：connectingCandidateRand 在点击当下就置位，
        // discoveryBusy 要等服务异步回忙碌才到；只看后者的话
        // 第二下能点到别的候选、把「连接中」指向没在连的那台。
        connectButton.isEnabled = !discoveryBusy && connectingCandidateRand == nil
        connectButton.tag = index
        connectButton.addTarget(self, action: #selector(sameAccountConnectTapped(_:)), for: .touchUpInside)
        connectButton.bearyAddPressFeedback()
        connectButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        connectButton.accessibilityLabel = NSLocalizedString(
            isConnecting
                ? "settings.lan_sync.same_account_connecting"
                : "settings.lan_sync.same_account_connect",
            comment: ""
        ) + ordinalSuffix
        let row = UIStackView(arrangedSubviews: [nameLabel, connectButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        nameLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        connectButton.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        return row
    }

    @objc private func sameAccountConnectTapped(_ sender: UIButton) {
        guard discoveryCandidates.indices.contains(sender.tag),
              !discoveryBusy, connectingCandidateRand == nil else { return }
        let candidate = discoveryCandidates[sender.tag]
        connectingCandidateRand = candidate.rand
        render()
        discoveryService?.connect(to: candidate)
    }

    // MARK: - Same-account discovery wiring

    /// Starts discovery for the signed-in account. Guests never fetch
    /// keys and never advertise. An account change rebuilds the
    /// service so the old account's keys are cleared first.
    private func startDiscoveryIfNeeded() {
        // 第 1 步没打开就不找设备：关着时不广播、不拉发现钥匙。
        guard isPageVisible, BearyLANSyncEnabled.isEnabled, let accountId else {
            stopDiscovery()
            return
        }
        if discoveryAccountId != accountId {
            discoveryService?.stop()
            discoveryService = nil
            discoveryCandidates = []
            discoveryBusy = false
            connectingCandidateRand = nil
            discoveryAccountId = accountId
        }
        if discoveryService == nil {
            discoveryService = makeDiscoveryService(accountId: accountId)
        }
        if !discoveryPausedForPairingSheet {
            discoveryService?.start()
        }
    }

    private func stopDiscovery() {
        discoveryService?.stop()
        if !discoveryCandidates.isEmpty || discoveryBusy || connectingCandidateRand != nil {
            discoveryCandidates = []
            discoveryBusy = false
            connectingCandidateRand = nil
            render()
        }
    }

    private func makeDiscoveryService(accountId: Int) -> BearyLANDiscoveryService {
        let service = BearyLANDiscoveryService(accountId: accountId) { completion in
            let authEpoch = BearyAPI.shared.authEpoch
            BearyAPI.shared.request(
                "/api/account/lan-discovery",
                suppressUnauthorized: true, timeout: 15
            ) { (result: Result<BearyLANDiscoveryResponse, APIError>) in
                // The bundle is only valid for the account and auth
                // generation that asked for it.
                guard SessionManager.shared.currentUser?.id == accountId,
                      BearyAPI.shared.authEpoch == authEpoch else {
                    completion(.failure(APIError.network(URLError(.cancelled))))
                    return
                }
                switch result {
                case .success(let response):
                    if let bundle = response.bundle() {
                        completion(.success(bundle))
                    } else {
                        completion(.failure(APIError.network(URLError(.badServerResponse))))
                    }
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
        service.onCandidatesChanged = { [weak self] candidates in
            guard let self else { return }
            self.discoveryCandidates = candidates
            if self.renderKey() != self.lastRenderKey {
                self.render()
            }
        }
        service.onBusyChanged = { [weak self] busy in
            guard let self else { return }
            self.discoveryBusy = busy
            if !busy {
                self.connectingCandidateRand = nil
            }
            if self.renderKey() != self.lastRenderKey {
                self.render()
            }
        }
        service.onConfirmRequest = { [weak self] request, completion in
            guard let self else {
                completion(false)
                return
            }
            self.lastConfirmWasInitiator = request.isInitiator
            self.presentDiscoveryConfirm(request: request, completion: completion, attempts: 0)
        }
        service.onConfirmInvalidated = { [weak self] in
            guard let self, !self.lastConfirmWasInitiator else { return }
            // The initiator gets a failure toast from the event below;
            // the listener only hears about it here, since its sheet
            // may still be showing a code that no longer matters.
            BearyToast.show(
                in: hostViewController?.view ?? UIView(),
                message: NSLocalizedString("settings.lan_sync.same_account_failed", comment: "")
            )
        }
        service.onEvent = { [weak self] event in
            self?.handleDiscoveryEvent(event)
        }
        return service
    }

    private func presentDiscoveryConfirm(
        request: BearyLANDiscoveryService.ConfirmRequest,
        completion: @escaping (Bool) -> Void,
        attempts: Int
    ) {
        guard isPageVisible, hostViewController?.viewIfLoaded?.window != nil else {
            completion(false)
            return
        }
        if hostViewController?.presentedViewController != nil {
            // Another sheet is up or dismissing. Wait briefly for it to
            // clear; if it stays, refuse rather than stack sheets.
            guard attempts < 4 else {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else {
                    completion(false)
                    return
                }
                self.presentDiscoveryConfirm(
                    request: request, completion: completion, attempts: attempts + 1
                )
            }
            return
        }
        let name = request.peerDeviceName.nonBlank
            ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
        BearyConfirmSheet.show(
            from: hostViewController ?? UIViewController(),
            title: NSLocalizedString("settings.lan_sync.same_account_confirm_title", comment: ""),
            // 说清确认后开始同步的路径与剩余确认时间（批3 6E）：
            // 剩余秒数按弹窗出现时算（重试等 sheet 清空的几拍也
            // 扣掉），至少留 1 秒不显 0/负数。
            message: String(
                format: NSLocalizedString(
                    "settings.lan_sync.same_account_confirm_message", comment: ""
                ),
                name, request.sas,
                max(1, Int(ceil(request.deadline.timeIntervalSinceNow)))
            ),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.lan_sync.same_account_confirm", comment: ""),
                    style: .default,
                    handler: { completion(true) }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel,
                    handler: { completion(false) }
                ),
            ],
            onDismissWithoutAction: { completion(false) }
        )
    }

    private func handleDiscoveryEvent(_ event: BearyLANDiscoveryService.Event) {
        connectingCandidateRand = nil
        switch event {
        case .paired(let result, _):
            viewModel.refreshDevices()
            render()
            askAutoSync(result: result, attempts: 0)
        case .alreadyPaired(_, let isInitiator):
            render()
            if isInitiator {
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: NSLocalizedString(
                        "settings.lan_sync.same_account_already_paired", comment: ""
                    )
                )
            }
        case .failed(let isInitiator):
            render()
            if isInitiator {
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: NSLocalizedString("settings.lan_sync.same_account_failed", comment: "")
                )
            }
        }
    }

    /// After pairing, both sides are asked whether to turn auto sync
    /// on. Only a yes records the first-sync confirmation; dismissing
    /// the sheet counts as not now. When this page is not in the
    /// foreground the question is skipped and a toast is shown instead.
    private func askAutoSync(result: BearyLANPairingResult, attempts: Int) {
        let name = result.peerDeviceName.nonBlank
            ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
        guard isPageVisible, hostViewController?.viewIfLoaded?.window != nil else {
            BearyToast.show(
                in: hostViewController?.view ?? UIView(),
                message: String(
                    format: NSLocalizedString("settings.lan_sync.paired_with", comment: ""),
                    name
                )
            )
            return
        }
        if hostViewController?.presentedViewController != nil {
            guard attempts < 4 else {
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: String(
                        format: NSLocalizedString("settings.lan_sync.paired_with", comment: ""),
                        name
                    )
                )
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.askAutoSync(result: result, attempts: attempts + 1)
            }
            return
        }
        BearyConfirmSheet.show(
            from: hostViewController ?? UIViewController(),
            title: NSLocalizedString("settings.lan_sync.same_account_auto_sync_title", comment: ""),
            message: String(
                format: NSLocalizedString(
                    "settings.lan_sync.same_account_auto_sync_message", comment: ""
                ),
                name
            ),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString(
                        "settings.lan_sync.same_account_auto_sync_enable", comment: ""
                    ),
                    style: .default,
                    handler: { [weak self] in
                        guard let self else { return }
                        self.viewModel.markFirstSyncConfirmed(peerDeviceId: result.peerDeviceId)
                        BearyLANSyncEnabled.setEnabled(true)
                        self.viewModel.applyEnabledChange(isOn: true)
                        self.render()
                    }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString(
                        "settings.lan_sync.same_account_auto_sync_later", comment: ""
                    ),
                    style: .cancel,
                    handler: { [weak self] in
                        self?.showPairedPendingToast(name: name)
                    }
                ),
            ],
            onDismissWithoutAction: { [weak self] in
                // 下滑关掉与选「暂不」同口径：不静默，明示待同步篇数。
                self?.showPairedPendingToast(name: name)
            }
        )
    }

    /// 选「暂不」后明示待同步篇数（Li 2026-12-21 定 C：保留
    /// 询问、暂后不静默）。篇数与首页同步条同口径：outbox 中
    /// 待推 save 的数量，后台数、回主线程弹；0 篇也明示。
    private func showPairedPendingToast(name: String) {
        let accountId = SessionManager.shared.currentUser?.id
            ?? BearyGuestLANIdentity.accountId
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let count = BearySyncOutbox.load(accountId: accountId)
                .filter { $0.op == .save }.count
            DispatchQueue.main.async {
                guard let self,
                      let hostView = self.hostViewController?.view,
                      hostView.window != nil else { return }
                let paired = String(
                    format: NSLocalizedString(
                        "settings.lan_sync.paired_with", comment: ""),
                    name)
                let pending = String(
                    format: NSLocalizedString(
                        "settings.sync_seam.pending_count", comment: ""),
                    count)
                BearyToast.show(in: hostView, message: paired + ", " + pending)
            }
        }
    }

    // MARK: - 动作

    @objc private func switchChanged(_ sender: UISwitch) {
        BearyLANSyncEnabled.setEnabled(sender.isOn)
        viewModel.applyEnabledChange(isOn: sender.isOn)
        if sender.isOn {
            startDiscoveryIfNeeded()
        } else {
            stopDiscovery()
        }
        render()
    }

    @objc private func pairRowTapped() {
        BearyConfirmSheet.show(
            from: hostViewController ?? UIViewController(),
            title: NSLocalizedString("settings.lan_sync.pair_new", comment: ""),
            message: NSLocalizedString("settings.lan_sync.pair_choice_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.lan_sync.pair_show_code", comment: ""),
                    style: .default,
                    handler: { [weak self] in self?.startDisplaying() }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.lan_sync.pair_enter_code", comment: ""),
                    style: .default,
                    handler: { [weak self] in self?.startJoining() }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel
                ),
            ]
        )
    }

    private func startDisplaying() {
        viewModel.startDisplaying()
        guard case .showingCode = viewModel.flow else {
            BearyToast.show(
                in: hostViewController?.view ?? UIView(),
                message: NSLocalizedString("settings.lan_sync.pair_failed_hint", comment: "")
            )
            return
        }
        presentPairingSheet(mode: .display)
    }

    private func startJoining() {
        viewModel.startJoining()
        guard case .browsingJoin = viewModel.flow else {
            BearyToast.show(
                in: hostViewController?.view ?? UIView(),
                message: NSLocalizedString("settings.lan_sync.pair_failed_hint", comment: "")
            )
            return
        }
        presentPairingSheet(mode: .join)
    }

    private func presentPairingSheet(mode: BearyLANPairingSheetViewController.Mode) {
        // The pairing-code flow and same-account discovery never run
        // at the same time.
        discoveryPausedForPairingSheet = true
        discoveryService?.stop()
        let sheet = BearyLANPairingSheetViewController(mode: mode, viewModel: viewModel)
        sheet.onDismiss = { [weak self] in
            guard let self else { return }
            self.discoveryPausedForPairingSheet = false
            self.startDiscoveryIfNeeded()
        }
        sheet.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .paired(let deviceName):
                let name = deviceName.nonBlank
                    ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
                // 开关关着也能配对，但配完不会自动同步：明说，别让用户
                // 以为配完就已经在同步。
                let pairedKey = BearyLANSyncEnabled.isEnabled
                    ? "settings.lan_sync.paired_with"
                    : "settings.lan_sync.paired_switch_off"
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: String(
                        format: NSLocalizedString(pairedKey, comment: ""),
                        name
                    )
                )
            case .expired:
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: NSLocalizedString("settings.lan_sync.code_expired", comment: "")
                )
            case .voided:
                BearyToast.show(
                    in: hostViewController?.view ?? UIView(),
                    message: NSLocalizedString("settings.lan_sync.code_voided", comment: "")
                )
            }
            self.render()
        }
        if let hostViewController { BearySystemSheet.present(sheet, from: hostViewController) }
    }

    private func confirmUnpair(device: BearyLANPairedDevice) {
        let name = device.peerDeviceName.nonBlank
            ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
        BearyConfirmSheet.show(
            from: hostViewController ?? UIViewController(),
            title: String(
                format: NSLocalizedString("settings.lan_sync.unpair_title", comment: ""),
                name
            ),
            message: NSLocalizedString("settings.lan_sync.unpair_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.lan_sync.unpair", comment: ""),
                    style: .destructive,
                    handler: { [weak self] in
                        self?.viewModel.unpair(peerDeviceId: device.peerDeviceId)
                        guard let self else { return }
                        BearyToast.show(
                            in: hostViewController?.view ?? UIView(),
                            message: NSLocalizedString("settings.lan_sync.unpaired", comment: "")
                        )
                    }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel
                ),
            ]
        )
    }
}

// MARK: - 设备行（左滑露取消配对）

/// 已配对设备行：点行身进取消配对确认，左滑露出右侧“取消配对”；
/// 读屏走 accessibilityCustomActions 直接取消配对，不依赖手势。
final class BearyLANDeviceRowView: UIView {

    var onReveal: (() -> Void)?
    var onUnpair: (() -> Void)?

    private let contentView = UIView()
    private var contentLeading: NSLayoutConstraint?
    private let deleteButton = UIButton(type: .custom)
    private var isRevealed = false

    init(deviceName: String, detail: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        clipsToBounds = true

        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setTitle(
            NSLocalizedString("settings.lan_sync.unpair", comment: ""),
            for: .normal
        )
        deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        deleteButton.titleLabel?.font = BearyDynamicType.smallActionFont()
        deleteButton.titleLabel?.adjustsFontForContentSizeCategory = true
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        deleteButton.bearyAddPressFeedback()
        deleteButton.isAccessibilityElement = false
        addSubview(deleteButton)

        let nameLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
        nameLabel.text = deviceName
        let detailLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
        detailLabel.text = detail
        let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
        textStack.translatesAutoresizingMaskIntoConstraints = false
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.alignment = .fill

        // 行尾箭头明示可点：点行身进取消配对确认（左滑仍可用），
        // 不再只靠左滑无提示。
        let chevron = BearySettingsUI.makeRowChevron()
        let contentRow = UIStackView(arrangedSubviews: [textStack, chevron])
        contentRow.translatesAutoresizingMaskIntoConstraints = false
        contentRow.axis = .horizontal
        contentRow.spacing = BearySpace.md
        contentRow.alignment = .center

        contentView.translatesAutoresizingMaskIntoConstraints = false
        contentView.backgroundColor = BearyColors.surface1
        contentView.addSubview(contentRow)
        addSubview(contentView)

        contentLeading = contentView.leadingAnchor.constraint(equalTo: leadingAnchor)
        NSLayoutConstraint.activate([
            contentLeading!,
            contentView.topAnchor.constraint(equalTo: topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bottomAnchor),
            contentView.widthAnchor.constraint(equalTo: widthAnchor),
            contentRow.topAnchor.constraint(equalTo: contentView.topAnchor, constant: BearySpace.sm),
            contentRow.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            contentRow.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            contentRow.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -BearySpace.sm),
            deleteButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.md),
            deleteButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])

        let swipeLeft = UISwipeGestureRecognizer(target: self, action: #selector(swipedLeft))
        swipeLeft.direction = .left
        contentView.addGestureRecognizer(swipeLeft)
        let swipeRight = UISwipeGestureRecognizer(target: self, action: #selector(swipedRight))
        swipeRight.direction = .right
        contentView.addGestureRecognizer(swipeRight)
        let tap = UITapGestureRecognizer(target: self, action: #selector(contentTapped))
        contentView.addGestureRecognizer(tap)

        isAccessibilityElement = true
        accessibilityLabel = deviceName + " " + detail
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(
                name: NSLocalizedString("settings.lan_sync.unpair", comment: ""),
                target: self,
                selector: #selector(deleteTapped)
            ),
        ]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func swipedLeft() {
        revealDelete(animated: true)
    }

    @objc private func swipedRight() {
        hideDelete(animated: true)
    }

    @objc private func contentTapped() {
        if isRevealed {
            hideDelete(animated: true)
        } else {
            onUnpair?()
        }
    }

    @objc private func deleteTapped() {
        onUnpair?()
    }

    private func revealDelete(animated: Bool) {
        guard !isRevealed else { return }
        isRevealed = true
        deleteButton.isAccessibilityElement = true
        contentLeading?.constant = -deleteRevealWidth()
        animateLayout(animated: animated)
        onReveal?()
    }

    func hideDelete(animated: Bool) {
        guard isRevealed else { return }
        isRevealed = false
        deleteButton.isAccessibilityElement = false
        contentLeading?.constant = 0
        animateLayout(animated: animated)
    }

    /// 露出宽度：删除钮实宽 + 两侧留白；布局未完成时按标题估宽兜底。
    private func deleteRevealWidth() -> CGFloat {
        let buttonWidth = deleteButton.bounds.width > 0
            ? deleteButton.bounds.width
            : deleteButton.intrinsicContentSize.width
        return buttonWidth + BearySpace.lg + BearySpace.md
    }

    private func animateLayout(animated: Bool) {
        if animated {
            UIView.animate(withDuration: BearyMotion.micro) { self.layoutIfNeeded() }
        } else {
            layoutIfNeeded()
        }
    }
}

// MARK: - 配对 sheet（亮码 / 输码，两态一页）

/// 配对 sheet：走 BearySystemSheet（BearyInputSheet 同款结构——滚动表单区 +
/// 底部固定按钮组 + 停靠键盘顶升）。亮码态显 6 位大码与失败次数；
/// 输码态先找正在亮码的设备（通常一台，自动选中；多台点选），
/// 再输 6 位码配对；失败留在页内重试，不弹走。
final class BearyLANPairingSheetViewController: UIViewController, BearySystemSheetSizing {

    enum Mode { case display, join }
    enum Event {
        case paired(deviceName: String?)
        case expired
        case voided
    }

    var onEvent: ((Event) -> Void)?

    private let mode: Mode
    private let viewModel: BearyLANSyncViewModel

    private var resolved = false
    private var expiryTimer: Timer?
    private var buttonStackBottomConstraint: NSLayoutConstraint?
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let statusLabel = UILabel()
    private var lastAnnouncedPairingStatus: String?
    private let qrContainer = UIView()
    private let qrImageView = UIImageView()
    private let codeLabel = UILabel()
    private let failuresLabel = UILabel()
    private let endpointStack = UIStackView()
    private let codeField = UITextField()
    private var fieldContainer: BearyInputContainer?
    private let buttonStack = UIStackView()
    private let scanButton = BearyButton.make(
        style: .secondaryOutline(.regular),
        title: NSLocalizedString("settings.lan_sync.scan_action", comment: "")
    )
    private let actionButton = BearyButton.sheetPrimary()

    init(mode: Mode, viewModel: BearyLANSyncViewModel) {
        self.mode = mode
        self.viewModel = viewModel
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        // 表单区走纵向栈：隐藏的行自动折叠（亮码态藏输入框、输码态藏大码），
        // 不用显式约束算空隙。
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.lg
        contentStack.alignment = .fill
        scrollContentView.addSubview(contentStack)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        // 去大标题：配对码／输入配对码降靠左小灰字标签。
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        contentStack.addArrangedSubview(titleLabel)

        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.font = BearyDynamicType.secondaryFont()
        messageLabel.textColor = BearyColors.gray
        messageLabel.numberOfLines = 0
        contentStack.addArrangedSubview(messageLabel)

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = BearyDynamicType.secondaryFont()
        statusLabel.textColor = BearyColors.gray
        statusLabel.numberOfLines = 0
        contentStack.addArrangedSubview(statusLabel)

        // 二维码：黑白固定色（深色下也要能扫），白底留静区；
        // 载荷就是下方 6 位码＋设备名，扫码即输码。
        qrImageView.translatesAutoresizingMaskIntoConstraints = false
        qrImageView.backgroundColor = .white
        qrImageView.layer.cornerRadius = BearyCorners.groupedCard
        qrImageView.layer.masksToBounds = true
        qrImageView.contentMode = .scaleAspectFit
        qrImageView.isAccessibilityElement = true
        qrImageView.accessibilityLabel = NSLocalizedString("settings.lan_sync.code_title", comment: "")
        qrContainer.translatesAutoresizingMaskIntoConstraints = false
        qrContainer.addSubview(qrImageView)
        contentStack.addArrangedSubview(qrContainer)
        NSLayoutConstraint.activate([
            qrImageView.widthAnchor.constraint(equalToConstant: 180),
            qrImageView.heightAnchor.constraint(equalTo: qrImageView.widthAnchor),
            qrImageView.centerXAnchor.constraint(equalTo: qrContainer.centerXAnchor),
            qrImageView.topAnchor.constraint(equalTo: qrContainer.topAnchor),
            qrImageView.bottomAnchor.constraint(equalTo: qrContainer.bottomAnchor),
        ])

        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 34, weight: .bold)
        codeLabel.adjustsFontForContentSizeCategory = true
        codeLabel.textColor = BearyColors.ink
        codeLabel.textAlignment = .center
        codeLabel.numberOfLines = 1
        contentStack.addArrangedSubview(codeLabel)

        failuresLabel.translatesAutoresizingMaskIntoConstraints = false
        failuresLabel.font = BearyDynamicType.secondaryFont()
        failuresLabel.textColor = BearyColors.gray
        failuresLabel.textAlignment = .center
        failuresLabel.numberOfLines = 0
        contentStack.addArrangedSubview(failuresLabel)

        endpointStack.translatesAutoresizingMaskIntoConstraints = false
        endpointStack.axis = .vertical
        endpointStack.spacing = BearySpace.xs
        endpointStack.alignment = .fill
        contentStack.addArrangedSubview(endpointStack)

        BearyFormField.configure(
            codeField,
            placeholder: NSLocalizedString("settings.lan_sync.enter_code_placeholder", comment: ""),
            accessibilityLabel: NSLocalizedString("settings.lan_sync.enter_code_title", comment: ""),
            keyboardType: .numberPad,
            autocapitalizationType: .none,
            returnKeyType: .done,
            textContentType: .oneTimeCode,
            delegate: self,
            changeTarget: self,
            changeAction: #selector(codeFieldChanged)
        )
        let fieldContainer = BearyInputContainer(content: codeField)
        fieldContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 48).isActive = true
        self.fieldContainer = fieldContainer
        contentStack.addArrangedSubview(fieldContainer)

        // 扫一扫：输码的快捷路，扫到即填码选设备；扫不到仍可输码。
        scanButton.translatesAutoresizingMaskIntoConstraints = false
        if let scanImage = BearyIconImages.image(named: "icon_scan", pointSize: 24) {
            scanButton.setImage(scanImage, for: .normal)
            scanButton.tintColor = BearyColors.ink
            scanButton.imageEdgeInsets = UIEdgeInsets(
                top: 0, left: -BearySpace.sm, bottom: 0, right: BearySpace.sm
            )
        }
        scanButton.accessibilityLabel = NSLocalizedString("settings.lan_sync.scan_action", comment: "")
        scanButton.addTarget(self, action: #selector(scanTapped), for: .touchUpInside)
        scanButton.bearyAddPressFeedback()
        contentStack.addArrangedSubview(scanButton)

        // 初始显隐（refresh 再按 flow 校）：亮码态藏状态行与输入框，
        // 输码态藏大码与失败次数。
        contentStack.setCustomSpacing(BearySpace.sm, after: titleLabel)
        contentStack.setCustomSpacing(BearySpace.sm, after: codeLabel)
        statusLabel.isHidden = mode == .display
        qrContainer.isHidden = mode == .join
        scanButton.isHidden = mode == .display
        codeLabel.isHidden = mode == .join
        failuresLabel.isHidden = true
        fieldContainer.isHidden = mode == .display
        endpointStack.isHidden = true

        switch mode {
        case .display:
            titleLabel.text = NSLocalizedString("settings.lan_sync.code_title", comment: "")
            messageLabel.text = NSLocalizedString("settings.lan_sync.code_hint", comment: "")
            actionButton.setTitle(NSLocalizedString("common.cancel", comment: ""), for: .normal)
        case .join:
            titleLabel.text = NSLocalizedString("settings.lan_sync.enter_code_title", comment: "")
            messageLabel.text = NSLocalizedString("settings.lan_sync.enter_code_message", comment: "")
            actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
        }
        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.bearyAddPressFeedback()
        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySettingsActionSizing.groupSpacing
        buttonStack.addArrangedSubview(actionButton)
        BearySettingsActionSizing.preferSingleHeight(actionButton)
        actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: actionButton.style.height).isActive = true
        let actionScroll = BearySettingsActionSizing.scrollableActions(buttonStack, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)

        // 亮码态不跟键盘；输码态的按钮组由 keyboardAvoidance 按停靠键盘顶升。
        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, lift in
            guard let self = self else { return }
            self.buttonStackBottomConstraint?.constant = -BearySpace.sm - lift
            // 同通用输入弹窗：顶升只抬按钮组会压矮滚动视口，输码框在内容
            // 里可能被裁出视口；落位后把输码框整框滚入可见区（回调在键盘
            // 动画块内，先 layoutIfNeeded，滚动随键盘动画一起走）。
            guard keyboardTop != nil, self.mode == .join, let fieldContainer = self.fieldContainer,
                  fieldContainer.isHidden == false else { return }
            self.view.layoutIfNeeded()
            var fieldRect = fieldContainer.convert(fieldContainer.bounds, to: self.scrollContentView)
            fieldRect.origin.x += self.scrollContentView.frame.minX
            fieldRect.origin.y += self.scrollContentView.frame.minY
            self.scrollView.scrollRectToVisible(fieldRect.insetBy(dx: 0, dy: -BearySpace.md), animated: false)
        }

        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionScroll.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        let buttonBottom = actionScroll.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -BearySystemSheet.contentBottomPadding
        )
        buttonStackBottomConstraint = buttonBottom
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 16）：系统抓手
            // 占顶区，标题位置不动；一律不要 ×。
            contentStack.topAnchor.constraint(
                equalTo: scrollContentView.topAnchor,
                constant: BearySheetChrome.titleTopInset
            ),
            contentStack.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            contentStack.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -BearySpace.lg),

            actionScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            actionScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            buttonBottom,
        ])
        refresh()
    }

    private var didAutoFocusCode = false

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if mode == .join && !didAutoFocusCode {
            didAutoFocusCode = true
            codeField.becomeFirstResponder()
        } else if mode != .join {
            startExpiryTimer()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if mode == .join && !didAutoFocusCode && !codeField.isFirstResponder {
            didAutoFocusCode = true
            codeField.becomeFirstResponder()
        }
        // 码在开页前已过期：进场即收起，不留一张死码。
        if mode == .display, isDisplayCodeExpired() {
            dismissWithEvent(.expired)
        }
    }

    /// Fires when the sheet leaves the screen, however it was closed.
    var onDismiss: (() -> Void)?

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        onDismiss?()
        expiryTimer?.invalidate()
        expiryTimer = nil
        // 下滑关页：流程还停在配对态即取消（亮码停监听、输码停浏览），
        // 不留监听/浏览占着槽位；已配对/已作废时流程已终态，不再动。
        switch viewModel.flow {
        case .showingCode:
            viewModel.cancelDisplaying()
        case .browsingJoin, .enteringCode, .joining, .failed:
            viewModel.cancelJoining()
        case .paired, .codeVoided:
            // 终态复位：不复位同页再配一台会被 idle guard 静默挡下
            // （流程断点 10-5）。
            viewModel.resetTerminalFlow()
        default:
            break
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyFittingContentSize(
            for: self,
            segments: [BearySystemSheet.FittingSegment(scrollContentView),
                       BearySystemSheet.FittingSegment(buttonStack, widthInset: BearySpace.lg * 2)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    // MARK: - 刷新（父页在 view-model 状态变迁时调）

    /// 按当前 flow 刷文案与按钮态；配对成功/码作废即关页报事件（只报一次）。
    func refresh() {
        guard isViewLoaded else { return }
        switch viewModel.flow {
        case .paired(let deviceName):
            dismissWithEvent(.paired(deviceName: deviceName))
        case .codeVoided:
            dismissWithEvent(.voided)
        case .showingCode(let code, let failures):
            qrContainer.isHidden = false
            qrImageView.image = viewModel.currentDisplayQRPayload.flatMap(Self.qrImage(payload:))
            scanButton.isHidden = true
            codeLabel.isHidden = false
            codeLabel.text = code
            // 读屏逐位分组朗读（3+3），防整串数字连读听错；视觉文本不变。
            let digits = code.map { String($0) }
            let half = digits.count / 2
            let grouped = digits.prefix(half).joined(separator: " ")
                + ", " + digits.suffix(digits.count - half).joined(separator: " ")
            codeLabel.accessibilityLabel = NSLocalizedString("settings.lan_sync.code_title", comment: "") + ", " + grouped
            failuresLabel.isHidden = failures == 0
            if failures > 0 {
                failuresLabel.text = NSString.localizedStringWithFormat(
                    NSLocalizedString("settings.lan_sync.code_failures", comment: "") as NSString,
                    failures
                ) as String
            }
            statusLabel.isHidden = true
            fieldContainer?.isHidden = true
            endpointStack.isHidden = true
        case .browsingJoin:
            qrContainer.isHidden = true
            scanButton.isHidden = false
            rebuildEndpointRows(endpoints: [])
            codeLabel.isHidden = true
            failuresLabel.isHidden = true
            statusLabel.isHidden = false
            statusLabel.text = NSLocalizedString(
                viewModel.hasPendingScannedPairing
                    ? "settings.lan_sync.scan_waiting_device"
                    : "settings.lan_sync.pair_searching", comment: "")
            actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
            // 不真禁用：禁用态点按零反馈，用户以为按钮坏了；
            // 常开，点按由 actionTapped 明示还在找设备。
            actionButton.setEnabledVisual(true)
        case .enteringCode(let endpoints):
            qrContainer.isHidden = true
            scanButton.isHidden = false
            rebuildEndpointRows(endpoints: endpoints)
            codeLabel.isHidden = true
            failuresLabel.isHidden = true
            if let selected = viewModel.selectedJoinEndpoint {
                statusLabel.isHidden = false
                statusLabel.text = String(
                    format: NSLocalizedString("settings.lan_sync.pair_found_device", comment: ""),
                    selected.deviceName.nonBlank ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
                )
            } else if endpoints.count > 1 {
                statusLabel.isHidden = false
                statusLabel.text = NSString.localizedStringWithFormat(
                    NSLocalizedString("settings.lan_sync.pair_found_count", comment: "") as NSString,
                    endpoints.count
                ) as String
            } else {
                statusLabel.isHidden = true
            }
            actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
            updatePairButtonState()
        case .joining:
            qrContainer.isHidden = true
            scanButton.isHidden = true
            rebuildEndpointRows(endpoints: [])
            codeLabel.isHidden = true
            failuresLabel.isHidden = true
            statusLabel.isHidden = false
            statusLabel.text = NSLocalizedString("settings.lan_sync.joining", comment: "")
            actionButton.setEnabledVisual(false)
        case .failed(let failure):
            qrContainer.isHidden = true
            scanButton.isHidden = false
            rebuildEndpointRows(endpoints: [])
            codeLabel.isHidden = true
            failuresLabel.isHidden = true
            statusLabel.isHidden = false
            switch failure {
            case .noDeviceFound:
                statusLabel.text = NSLocalizedString("settings.lan_sync.pair_no_device", comment: "")
                actionButton.setTitle(NSLocalizedString("settings.lan_sync.retry_search", comment: ""), for: .normal)
                actionButton.setEnabledVisual(true)
            case .codeVoided:
                statusLabel.text = NSLocalizedString("settings.lan_sync.code_voided", comment: "")
                actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
                updatePairButtonState()
            default:
                statusLabel.text = NSLocalizedString("settings.lan_sync.pair_failed_hint", comment: "")
                actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
                updatePairButtonState()
            }
        case .idle:
            break
        }
        // 配对中间态播报：找到设备/失败时播 status 文案，同文案不重播；
        // searching/joining 不播防吵，成功/作废走关页 toast 已有声。
        switch viewModel.flow {
        case .enteringCode(_), .failed(_):
            if !statusLabel.isHidden, let text = statusLabel.text, !text.isEmpty,
               text != lastAnnouncedPairingStatus {
                lastAnnouncedPairingStatus = text
                UIAccessibility.post(notification: .announcement, argument: text)
            }
        default:
            lastAnnouncedPairingStatus = nil
        }
        updatePreferredContentSize()
    }

    private func rebuildEndpointRows(endpoints: [BearyLANPairingEndpoint]) {
        for view in endpointStack.arrangedSubviews {
            endpointStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        endpointStack.isHidden = endpoints.count <= 1
        guard endpoints.count > 1 else { return }
        for endpoint in endpoints {
            let name = endpoint.deviceName.nonBlank
                ?? NSLocalizedString("settings.lan_sync.unknown_device", comment: "")
            let isSelected = viewModel.selectedJoinEndpoint == endpoint
            let row = bearySettingsTappableRow(
                content: bearySettingsOptionContent(
                    title: name,
                    isSelected: isSelected
                ),
                accessibilityLabel: name,
                accessibilityValue: NSLocalizedString(
                    isSelected ? "tag_picker.selected" : "tag_picker.unselected", comment: ""),
                accessibilityTraits: isSelected ? [.button, .selected] : .button,
                tag: endpoints.firstIndex(of: endpoint) ?? 0,
                target: self, action: #selector(endpointRowTapped(_:))
            )
            endpointStack.addArrangedSubview(row)
        }
    }

    @objc private func endpointRowTapped(_ sender: UIButton) {
        guard case .enteringCode(let endpoints) = viewModel.flow,
              endpoints.indices.contains(sender.tag) else { return }
        viewModel.selectJoinEndpoint(endpoints[sender.tag])
        refresh()
        // 先填满码再选设备：选完即自动提交，与输满自动提交一致。
        if (codeField.text ?? "").count == BearyLANPairingPolicy.codeLength {
            actionTapped()
        }
    }

    private func updatePairButtonState() {
        // 配对钮常开：码不满／没选设备时点按由 actionTapped 报缺，
        // 不预禁用（在途 joining／searching 态仍由 refresh 禁用）。
        actionButton.setEnabledVisual(true)
    }

    @objc private func codeFieldChanged() {
        updatePairButtonState()
    }

    @objc private func actionTapped() {
        guard !resolved else { return }
        switch mode {
        case .display:
            // 亮码态的主按钮即取消：停监听、关页。
            viewModel.cancelDisplaying()
            dismiss(animated: BearyMotion.animated(true))
        case .join:
            // joining 在途防重：自动提交／回车／点按重复触发不重复 join。
            if case .joining = viewModel.flow { return }
            if case .failed(let failure) = viewModel.flow, failure == .noDeviceFound {
                actionButton.setTitle(NSLocalizedString("settings.lan_sync.pair_action", comment: ""), for: .normal)
                viewModel.retryJoining()
                return
            }
            let code = codeField.text ?? ""
            guard viewModel.selectedJoinEndpoint != nil else {
                BearyToast.show(in: view, message: NSLocalizedString(
                    viewModel.hasPendingScannedPairing
                        ? "settings.lan_sync.scan_waiting_device"
                        : "settings.lan_sync.pair_no_device", comment: ""))
                return
            }
            guard BearyLANPairingPolicy.isWellFormedCode(code) else {
                BearyToast.show(in: view, message: NSLocalizedString("settings.lan_sync.enter_code_message", comment: ""))
                codeField.becomeFirstResponder()
                return
            }
            viewModel.join(code: code)
        }
    }

    // MARK: - 扫码

    /// 二维码图：CIQRCodeGenerator 原生生成，放大不插值保锐边。
    private static func qrImage(payload: String) -> UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    @objc private func scanTapped() {
        guard AVCaptureDevice.default(for: .video) != nil else {
            BearyToast.show(
                in: view,
                message: NSLocalizedString("settings.lan_sync.scan_camera_denied", comment: "")
            )
            return
        }
        BearyCameraPermission.request(
            authorized: { [weak self] in self?.presentScanner() },
            denied: { [weak self] in self?.showCameraDenied() }
        )
    }

    private func showCameraDenied() {
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.lan_sync.scan_camera_denied", comment: "")
        )
    }

    private func presentScanner() {
        codeField.resignFirstResponder()
        let scanner = BearyLANPairingScannerViewController()
        scanner.modalPresentationStyle = .fullScreen
        scanner.onScanned = { [weak self] payload in
            guard let self else { return }
            // 扫到直接配对：view-model 对上设备即 join，还没浏览到
            // 就记下、浏览到自动配（见 applyScannedPairing）。码回填
            // 输入框作可见反馈，自动配没走通时点配对钮也能手动提交。
            self.codeField.text = payload.code
            self.viewModel.applyScannedPairing(payload)
            self.refresh()
        }
        present(scanner, animated: BearyMotion.animated(true))
    }

    // MARK: - 亮码过期

    private func isDisplayCodeExpired() -> Bool {
        guard let code = viewModel.currentDisplayCode else { return true }
        return Date().timeIntervalSince(code.createdAt) >= BearyLANPairingPolicy.codeValiditySeconds
    }

    private func startExpiryTimer() {
        guard let code = viewModel.currentDisplayCode else { return }
        let elapsed = Date().timeIntervalSince(code.createdAt)
        let remaining = BearyLANPairingPolicy.codeValiditySeconds - elapsed
        guard remaining > 0 else { return }
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: remaining, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.viewModel.cancelDisplaying()
            self.dismissWithEvent(.expired)
        }
    }

    private func dismissWithEvent(_ event: Event) {
        guard !resolved else { return }
        resolved = true
        expiryTimer?.invalidate()
        expiryTimer = nil
        let handler = onEvent
        dismiss(animated: BearyMotion.animated(true)) {
            handler?(event)
        }
    }
}

extension BearyLANPairingSheetViewController: UITextFieldDelegate {

    /// 只留数字、最多 6 位：粘贴带分隔符（空格／横线）自动过滤，
    /// 输满 6 位且已选设备时自动提交，不用再点配对。
    func textField(
        _ textField: UITextField,
        shouldChangeCharactersIn range: NSRange,
        replacementString string: String
    ) -> Bool {
        let current = textField.text ?? ""
        guard let swiftRange = Range(range, in: current) else { return false }
        let next = current.replacingCharacters(in: swiftRange, with: string)
        let digits = BearyLANPairingPolicy.inputDigits(next)
        textField.text = digits
        // 恢复插入点：直接赋值会把光标甩到末尾；按插入点之前
        // 保留下来的数字位数落位（过滤分隔符／截断 6 位后仍对齐）。
        let cursorUTF16 = range.location + (string as NSString).length
        let nextNSString = next as NSString
        let prefix = nextNSString.substring(to: min(cursorUTF16, nextNSString.length))
        let cursorOffset = min(prefix.filter(BearyLANPairingPolicy.isASCIIDigit).count, digits.count)
        if let position = textField.position(from: textField.beginningOfDocument, offset: cursorOffset) {
            textField.selectedTextRange = textField.textRange(from: position, to: position)
        }
        codeFieldChanged()
        // 只在本次编辑带来新数字、且码随之变化时自动提交：已满
        // 6 位再敲（被截断／分隔符）不重复提交。
        let currentDigits = BearyLANPairingPolicy.inputDigits(current)
        if BearyLANPairingPolicy.isWellFormedCode(digits),
           string.contains(where: BearyLANPairingPolicy.isASCIIDigit), digits != currentDigits,
           mode == .join, viewModel.selectedJoinEndpoint != nil {
            actionTapped()
        }
        return false
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        actionTapped()
        return false
    }
}


// MARK: - 扫码页（全屏取景＋扫码框，扫到直接配对）

/// 扫码页：AVFoundation 原生识别二维码，只认 Beary 配对载荷。
/// 四角扫码框＋框外压暗，识别区只认框内；扫到框变品牌橙、
/// 显官方对勾与「正在配对…」，随即回 sheet 直接配对，不填数字。
/// 非配对码轻提示继续扫，取消即回输码 sheet，输码路不受影响。
final class BearyLANPairingScannerViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {

    var onScanned: ((BearyLANPairingQRPayload) -> Void)?

    private let session = AVCaptureSession()
    /// 启停同一串行队列：快速取消时 stop 排在 start 之后，
    /// 不会出现页面已消失会话才启动、或启停并发乱序。
    private let sessionQueue = DispatchQueue(label: "com.beary.lan-pairing-scanner", qos: .userInitiated)
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var metadataOutput: AVCaptureMetadataOutput?
    private var resolved = false
    private let dimView = UIView()
    private let dimLayer = CAShapeLayer()
    private let frameLayer = CAShapeLayer()
    private let checkImageView = UIImageView()
    private let hintLabel = UILabel()
    private let cancelButton = BearyButton.sheetPrimary()

    /// 扫码框边长上限；窄屏按屏宽留边收。
    private static let frameMaxSide: CGFloat = 280
    private static let frameCornerLength: CGFloat = 28
    private static let frameLineWidth: CGFloat = 3

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        dimView.translatesAutoresizingMaskIntoConstraints = false
        dimView.isUserInteractionEnabled = false
        dimLayer.fillRule = .evenOdd
        dimLayer.fillColor = UIColor.black.withAlphaComponent(0.55).cgColor
        dimView.layer.addSublayer(dimLayer)
        view.addSubview(dimView)

        frameLayer.fillColor = UIColor.clear.cgColor
        frameLayer.strokeColor = UIColor.white.cgColor
        frameLayer.lineWidth = Self.frameLineWidth
        frameLayer.lineCap = .round
        view.layer.addSublayer(frameLayer)

        checkImageView.translatesAutoresizingMaskIntoConstraints = false
        checkImageView.contentMode = .scaleAspectFit
        checkImageView.tintColor = BearyColors.orange
        checkImageView.image = BearyIconImages.image(named: "icon_check", pointSize: 56)
        checkImageView.isHidden = true
        checkImageView.isAccessibilityElement = false
        view.addSubview(checkImageView)

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = BearyDynamicType.secondaryFont()
        hintLabel.textColor = .white
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 0
        hintLabel.text = NSLocalizedString("settings.lan_sync.scan_hint", comment: "")
        view.addSubview(hintLabel)

        cancelButton.translatesAutoresizingMaskIntoConstraints = false
        cancelButton.setTitle(NSLocalizedString("common.cancel", comment: ""), for: .normal)
        cancelButton.accessibilityLabel = NSLocalizedString("common.cancel", comment: "")
        cancelButton.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
        cancelButton.bearyAddPressFeedback()
        view.addSubview(cancelButton)

        NSLayoutConstraint.activate([
            dimView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dimView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dimView.topAnchor.constraint(equalTo: view.topAnchor),
            dimView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            checkImageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            checkImageView.centerYAnchor.constraint(
                equalTo: view.centerYAnchor, constant: -BearySpace.xxxl
            ),
            checkImageView.widthAnchor.constraint(equalToConstant: 56),
            checkImageView.heightAnchor.constraint(equalTo: checkImageView.widthAnchor),
            hintLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            hintLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            hintLabel.bottomAnchor.constraint(equalTo: cancelButton.topAnchor, constant: -BearySpace.lg),
            cancelButton.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            cancelButton.bottomAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.bottomAnchor,
                constant: -BearySpace.lg
            ),
        ])
        startSession()
    }

    /// 扫码框：居中略上（与对勾同心），边长取屏宽留边与上限的较小者。
    private var scanFrameRect: CGRect {
        let side = min(view.bounds.width - BearySpace.xxxl * 2, Self.frameMaxSide)
        return CGRect(
            x: (view.bounds.width - side) / 2,
            y: view.bounds.height / 2 - BearySpace.xxxl - side / 2,
            width: side,
            height: side
        )
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
        let frame = scanFrameRect
        let dimPath = UIBezierPath(rect: view.bounds)
        dimPath.append(UIBezierPath(roundedRect: frame, cornerRadius: BearyCorners.groupedCard))
        dimLayer.path = dimPath.cgPath
        frameLayer.path = Self.cornerPath(frame: frame).cgPath
        // 识别区只认框内：框外扫到的码不触发，框的指向才算数。
        if let previewLayer, let metadataOutput {
            metadataOutput.rectOfInterest = previewLayer.metadataOutputRectConverted(
                fromLayerRect: frame
            )
        }
    }

    /// 四角描边路径：每角两段，圆角过渡。
    private static func cornerPath(frame: CGRect) -> UIBezierPath {
        let path = UIBezierPath()
        let len = frameCornerLength
        let radius = BearyCorners.groupedCard
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: frame.minX, y: frame.minY), 1, 1),
            (CGPoint(x: frame.maxX, y: frame.minY), -1, 1),
            (CGPoint(x: frame.maxX, y: frame.maxY), -1, -1),
            (CGPoint(x: frame.minX, y: frame.maxY), 1, -1),
        ]
        for (corner, dx, dy) in corners {
            path.move(to: CGPoint(x: corner.x + dx * len, y: corner.y))
            path.addLine(to: CGPoint(x: corner.x + dx * radius, y: corner.y))
            path.addQuadCurve(
                to: CGPoint(x: corner.x, y: corner.y + dy * radius),
                controlPoint: corner
            )
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * len))
        }
        return path
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [session] in
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func startSession() {
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            return
        }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        metadataOutput = output

        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        preview.frame = view.bounds
        view.layer.insertSublayer(preview, at: 0)
        previewLayer = preview
        view.setNeedsLayout()

        sessionQueue.async { [session] in
            session.startRunning()
        }
    }

    func metadataOutput(
        _ output: AVCaptureMetadataOutput,
        didOutput metadataObjects: [AVMetadataObject],
        from connection: AVCaptureConnection
    ) {
        guard !resolved,
              let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let text = object.stringValue else {
            return
        }
        guard let payload = BearyLANPairingQRPayload.decode(text) else {
            hintLabel.text = NSLocalizedString("settings.lan_sync.scan_invalid", comment: "")
            return
        }
        resolved = true
        showScannedState()
        let handler = onScanned
        // 成功态短暂停留再回 sheet 直接配对；减动效时不停留。
        let delay = UIAccessibility.isReduceMotionEnabled ? 0 : BearyMotion.normal
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.dismiss(animated: BearyMotion.animated(true)) {
                handler?(payload)
            }
        }
    }

    /// 扫到态：框变品牌橙、对勾显、提示换「正在配对…」、取消收起。
    private func showScannedState() {
        frameLayer.strokeColor = BearyColors.orange.cgColor
        checkImageView.isHidden = false
        hintLabel.text = NSLocalizedString("settings.lan_sync.joining", comment: "")
        cancelButton.isHidden = true
        UIAccessibility.post(
            notification: .announcement,
            argument: NSLocalizedString("settings.lan_sync.joining", comment: "")
        )
    }

    @objc private func cancelTapped() {
        // 取消即终态：先封死扫码回调，dismiss 动画期间扫到的码
        // 不再触发配对，取消与扫码成功互斥。
        resolved = true
        onScanned = nil
        dismiss(animated: BearyMotion.animated(true))
    }
}
