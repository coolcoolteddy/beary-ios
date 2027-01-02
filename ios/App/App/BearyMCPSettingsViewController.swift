import UIKit

/// 设置页「MCP」：管理给豆包等 MCP 客户端用的密钥（2026-12-09 Li 定，服务端已上线）。
/// 接入地址＋密钥列表＋新建／删除；完整密钥只在建好那一刻当页显示一次，
/// 离开本页即不再显示，不写盘、不记日志。
final class BearyMCPSettingsViewController: UIViewController, BearySystemSheetSizing {
    private let scrollStack = UIStackView()
    private let contentStack = UIStackView()
    private let heightCache = BearySystemSheet.HeightCache()
    private var lastCategory: UIContentSizeCategory?
    // A cache can be stale. Only a successful list response can opt into the
    // first-connection decoration; loading, failure and an existing key cannot.
    private var confirmedKeyList = false
    // Account keys remain memory-only. An unfinished device pairing is held in the device-only Keychain.
    private let ownerAccountId = BearyAPI.shared.authAccountId
    private let ownerAuthEpoch = BearyAPI.shared.authEpoch // local-first: allow local authority invalidation only
    private var isLeavingSheet = false
    private var didRetireSheet = false

    private var ownsCurrentSession: Bool {
        ownerAccountId == BearyAPI.shared.authAccountId && ownerAuthEpoch == BearyAPI.shared.authEpoch // local-first: allow local authority comparison only
    }
    private var canUseSheet: Bool { ownsCurrentSession && !isLeavingSheet && !didRetireSheet }

    /// key 列表（nil = 还没拉到；空数组 = 已确认没有）。
    private var keys: [MCPKeyItem]?
    private var keysFailed = false
    private var keyListTask: URLSessionDataTask?
    /// 请求代次：旧请求后返回不盖新结果、不误触发同步启停。
    private var keysGeneration = 0
    private var callsGeneration = 0
    /// 刚建好的完整 key（只留内存，离开本页即丢弃）。
    private var freshKey: String?
    /// 新建在途（防重复点按）。
    private var isCreatingKey = false
    /// 调用记录（nil = 还没拉到；只元数据 time/tool/status）。
    private var calls: [MCPCallItem]?
    private var callsFailed = false
    /// 「发给 Agent」pill 复制反馈态（放页面状态，render 重建后仍一致）。
    private var sendFlashSuccess: Bool?
    private var sendFlashToken = 0

    init() { super.init(nibName: nil, bundle: nil) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let scroll = BearyCancellableScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.delaysContentTouches = false
        view.addSubview(scroll)
        scrollStack.translatesAutoresizingMaskIntoConstraints = false
        scrollStack.axis = .vertical
        scrollStack.spacing = BearySpace.lg
        scrollStack.isLayoutMarginsRelativeArrangement = true
        scrollStack.insetsLayoutMarginsFromSafeArea = false
        scroll.addSubview(scrollStack)
        let titleLabel = UILabel()
        BearySheetChrome.configureConsequenceTitle(titleLabel)
        titleLabel.text = NSLocalizedString("settings.security.mcp_title", comment: "")
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        if !deviceMode { scrollStack.addArrangedSubview(titleLabel) }
        contentStack.axis = .vertical
        contentStack.spacing = deviceMode ? BearySpace.md : BearySpace.lg
        scrollStack.addArrangedSubview(contentStack)
        SheetScrollPin.pin(scrollView: scroll, contentView: scrollStack, in: view,
                           bottom: scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor))
        // 本地化批4支21：先画本账号上次的 key 元数据缓存，后台刷新
        // 回填（viewWillAppear 的 refreshKeys）；完整 key 不在缓存里。
        if !deviceMode, keys == nil, ownsCurrentSession {
            keys = BearyMCPKeyMetadataCache.load(accountId: ownerAccountId)
        }
        for name in [Notification.Name.bearyUserDidChange, BearyAPI.authEpochDidChange] { // local-first: allow local authority invalidation only
            NotificationCenter.default.addObserver(self, selector: #selector(ownerChanged), name: name, object: nil)
        }
        if MCPDevicePilot.enabled {
            NotificationCenter.default.addObserver(self, selector: #selector(deviceChanged),
                                                  name: BearyMCPDeviceConnection.changed, object: nil)
            for name in [UIApplication.willResignActiveNotification, BearyAppLockManager.didInstallLock,
                         BearyAppLockManager.privateReadsRetired, UIScreen.capturedDidChangeNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(hideSecret), name: name, object: nil)
            }
        }
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 离开本页再回来：刚建好的 key 不再显示（只出现一次）。
        guard ownsCurrentSession, !didRetireSheet else { return }
        let returningFromCancelledDismissal = isLeavingSheet
        isLeavingSheet = false
        if !returningFromCancelledDismissal { freshKey = nil }
        if deviceMode { render(); return }
        confirmedKeyList = false
        refreshKeys()
        refreshCalls()
        render()
    }

    /// 拉 key 列表（进页与返回时都刷新；失败只记态、不弹 toast，新建行照常可用）。
    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if deviceMode { device.leavePairing(); hideSecret() }
        if isBeingDismissed || presentingViewController?.isBeingDismissed == true {
            isLeavingSheet = true
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isLeavingSheet || presentingViewController == nil { retireSheet() }
    }

    private func retireSheet() {
        didRetireSheet = true
        freshKey = nil
        keys = nil
        calls = nil
        confirmedKeyList = false
        keysGeneration += 1
        callsGeneration += 1
        sendFlashToken += 1
        keyListTask?.cancel()
        keyListTask = nil
        if isViewLoaded { render() }
    }

    @objc private func ownerChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.ownerChanged() }
            return
        }
        if deviceMode, ownsCurrentSession, !didRetireSheet {
            if !canPairHere { freshKey = nil }
            render()
            return
        }
        guard !ownsCurrentSession, !didRetireSheet else { return }
        retireSheet()
        dismiss(animated: BearyMotion.animated(true))
    }

    private func refreshKeys() {
        guard canUseSheet else { return }
        keysGeneration += 1
        let generation = keysGeneration
        keyListTask?.cancel()
        keyListTask = BearyAPI.shared.mcpKeyList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.canUseSheet, generation == self.keysGeneration else { return }
                self.keyListTask = nil
                switch result {
                case .success(let resp):
                    self.keys = (resp.keys ?? []).filter { $0.revokedAt == nil }
                    self.confirmedKeyList = resp.keys != nil
                    self.keysFailed = false
                    // 本机刚确认 key 态：统一 kick——有未吊销 key
                    // 补拉收件箱／恢复轮询（其他设备新建 key 时
                    // 本机缓存为空，靠进页刷新后 kick）；已确认无
                    // 未吊销 key（别端吊销最后一把等）停拉队列、
                    // 停轮询、清待拉（专家48第三批5）。
                    if let uid = SessionManager.shared.currentUser?.id {
                        BearyMCPInboxSync.shared.kick(userId: uid)
                    }
                case .failure:
                    self.confirmedKeyList = false
                    // 本地刚确认无 key（吊销最后一把）时不被刷新
                    // 失败盖掉，未连接明示保留。
                    if self.keys?.isEmpty != true {
                        self.keysFailed = true
                    }
                }
                self.render()
            }
        }
    }

    /// 拉调用记录（失败只记态、不弹 toast，key 区照常可用）。
    private func refreshCalls() {
        guard canUseSheet else { return }
        callsGeneration += 1
        let generation = callsGeneration
        BearyAPI.shared.mcpCallList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.canUseSheet, generation == self.callsGeneration else { return }
                switch result {
                case .success(let items):
                    self.calls = items
                    self.callsFailed = false
                case .failure:
                    self.callsFailed = true
                }
                self.render()
            }
        }
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let safe = view.safeAreaInsets
        let margins = UIEdgeInsets(top: max(safe.top, BearySheetChrome.titleTopInset),
                                   left: safe.left + BearySpace.lg,
                                   bottom: deviceMode ? max(BearySystemSheet.contentBottomPadding, 28 - safe.bottom) : BearySystemSheet.contentBottomPadding,
                                   right: safe.right + BearySpace.lg)
        if scrollStack.layoutMargins != margins {
            scrollStack.layoutMargins = margins
            heightCache.invalidate()
        }
        if lastCategory != traitCollection.preferredContentSizeCategory {
            lastCategory = traitCollection.preferredContentSizeCategory
            heightCache.invalidate()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache, contentKey: 0,
            segments: [.init(scrollStack)], extraBottomInset: extraBottomInset
        )
    }

    override func accessibilityPerformEscape() -> Bool {
        guard presentingViewController != nil, presentedViewController == nil, !isCreatingKey,
              (!deviceMode || device.state != "revoking"),
              !BearyMotion.isPageTransitionActive(self) else { return false }
        if deviceMode { closeDeviceSheet() } else { dismiss(animated: BearyMotion.animated(true)) }
        return true
    }

    private func makeGroupCard(title: String?, rows: [UIView]) -> UIView {
        let card = BearySettingsUI.makeGroupCard(title: title, rows: rows).card
        card.backgroundColor = BearyColors.sheetCard
        return card
    }

    private func makeLabel(font: UIFont, color: UIColor, lines: Int = 1,
                           lineBreakMode: NSLineBreakMode = .byCharWrapping) -> UILabel {
        BearySettingsUI.makeLabel(font: font, color: color, lines: lines, lineBreakMode: lineBreakMode)
    }

    private var device: BearyMCPDeviceConnection { .shared }
    // The legacy account route remains available for existing account sessions.
    private let deviceMode = MCPDevicePilot.local ||
        (MCPDevicePilot.hasDevice && !MCPDevicePilot.accountReady)
    private var canPairHere: Bool {
        deviceMode && MCPDevicePilot.local && !device.legacy && ownsCurrentSession
    }
    private var deviceWrite = false

    // Only an admitted real TestFlight build can offer a new beta proof.
    // The server still determines whether the tester is eligible.
    private var canOfferBetaProof: Bool {
        #if DEBUG || targetEnvironment(simulator) || BEARY_INTERNAL_MCP_DEVICE
        return false
        #else
        return canPairHere && device.canEnrollDevice &&
            BearyDistributionChannel.isAppStore(channel: BearyDistributionChannel.current) &&
            BearyDistributionChannel.isCurrentTestFlight &&
            Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }
    private var pendingRevocation: String?
    private var lastDevicePresentation: String?
    private var startsAfterRevocation = false
    private var devicePrimaryButton: UIButton?
    private var deviceBetaButton: UIButton?
    private var deviceScopeButtons: [UIButton] = []

    private func deviceText(_ id: String) -> String {
        NSLocalizedString("settings.mcp_device.\(id)", comment: "")
    }

    @objc private func hideSecret() {
        guard freshKey != nil else { return }
        freshKey = nil
        render()
    }

    @objc private func deviceChanged() {
        guard isViewLoaded, !didRetireSheet else { return }
        guard ownsCurrentSession else { ownerChanged(); return }
        if deviceMode {
            if !canPairHere || device.state != "online" || device.hasCompletedFirstRequest {
                freshKey = nil
            }
            if let target = pendingRevocation, target != device.revocationTarget {
                pendingRevocation = nil
            }
        }
        render()
    }

    private func deviceAction(_ id: String, action: Selector) -> UIView {
        let title = deviceText(id)
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: title, target: self, action: action)
        return bearySettingsTappableRow(content: bearySettingsNavContent(title: title, detail: nil), button: button)
    }

    private func deviceHeading(_ title: String, _ message: String, robot: Bool = false, icon: String? = nil) {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        if robot {
            let slot = UIView()
            if let art = BearyIllustration.mcpRobot.install(in: slot) {
                art.topAnchor.constraint(equalTo: slot.topAnchor).isActive = true
                art.bottomAnchor.constraint(equalTo: slot.bottomAnchor).isActive = true
                stack.addArrangedSubview(slot)
            }
        } else if let icon {
            let badge = UIImageView(image: UIImage(systemName: icon))
            badge.contentMode = .scaleAspectFit
            badge.tintColor = BearyColors.deepOrangeText
            badge.isAccessibilityElement = false
            let slot = UIView()
            badge.translatesAutoresizingMaskIntoConstraints = false
            slot.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.centerXAnchor.constraint(equalTo: slot.centerXAnchor),
                badge.topAnchor.constraint(equalTo: slot.topAnchor),
                badge.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
                badge.widthAnchor.constraint(equalToConstant: 42),
                badge.heightAnchor.constraint(equalToConstant: 42),
            ])
            stack.addArrangedSubview(slot)
        }
        let heading = UILabel()
        BearySheetChrome.configureConsequenceTitle(heading)
        heading.text = title
        heading.textAlignment = .center
        heading.numberOfLines = 0
        heading.accessibilityTraits.insert(.header)
        stack.addArrangedSubview(heading)
        let detail = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        detail.text = message
        detail.textAlignment = .center
        stack.addArrangedSubview(detail)
        contentStack.addArrangedSubview(stack)
    }

    private func deviceNote(_ text: String) {
        let label = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        label.text = text
        contentStack.addArrangedSubview(label)
    }

    private func deviceButton(_ title: String, action: Selector, primary: Bool = true,
                              destructive: Bool = false, enabled: Bool = true) {
        let button: UIButton
        if primary {
            button = BearyButton.make(style: destructive ? .destructiveOutline(.regular) : .primaryPill(.orange), title: title)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true
            devicePrimaryButton = button
        } else {
            let plain = BearyHit44Button(type: .system)
            plain.setTitle(title, for: .normal)
            plain.setTitleColor(destructive ? BearyColors.destructiveText : BearyColors.gray, for: .normal)
            plain.titleLabel?.font = BearyDynamicType.secondaryFont()
            plain.titleLabel?.adjustsFontForContentSizeCategory = true
            plain.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button = plain
        }
        button.titleLabel?.numberOfLines = 0
        button.titleLabel?.textAlignment = .center
        button.isEnabled = enabled
        button.addTarget(self, action: action, for: .touchUpInside)
        if action == #selector(pairBetaDevice) { deviceBetaButton = button }
        button.bearyAddPressFeedback()
        contentStack.addArrangedSubview(button)
    }

    private func deviceScopeRow(write: Bool, selected: Bool, enabled: Bool) -> UIView {
        let title = deviceText(write ? "write" : "read")
        let detail = deviceText(write ? "sheet_write_note" : "sheet_read_note")
        let titleLabel = makeLabel(font: BearyDynamicType.buttonFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = title
        let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        detailLabel.text = detail
        let words = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        words.axis = .vertical
        words.spacing = BearySpace.xs
        let tick = UIImageView(image: UIImage(systemName: selected ? "checkmark.circle.fill" : "circle"))
        tick.tintColor = selected ? BearyColors.deepOrangeText : BearyColors.gray
        tick.contentMode = .scaleAspectFit
        tick.widthAnchor.constraint(equalToConstant: 20).isActive = true
        tick.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let row = UIStackView(arrangedSubviews: [words, tick])
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 52).isActive = true
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: title + " " + detail, target: self, action: #selector(selectDeviceScope(_:)))
        button.tag = write ? 1 : 0
        button.isEnabled = enabled
        deviceScopeButtons.append(button)
        if selected { button.accessibilityTraits.insert(.selected) }
        row.accessibilityElementsHidden = true
        return bearySettingsTappableRow(content: row, button: button)
    }

    private func renderDevice() {
        let state = device.state
        devicePrimaryButton = nil
        deviceBetaButton = nil
        deviceScopeButtons = []
        // Once the server has received a successful revocation request, do not
        // let a sheet dismissal interrupt the visible confirmation flow.
        isModalInPresentation = state == "revoking"
        if let target = pendingRevocation, target == device.revocationTarget, state != "revoking" {
            deviceHeading(deviceText("sheet_revoke_title"), deviceText("sheet_revoke_note"), icon: "exclamationmark.circle")
            deviceButton(deviceText("sheet_revoke_confirm"), action: #selector(confirmDeviceRevocation), destructive: true)
            deviceButton(NSLocalizedString("common.cancel", comment: ""), action: #selector(cancelDeviceRevocation), primary: false)
            return
        }
        if state == "revoking" {
            deviceHeading(deviceText("revoking"), deviceText("sheet_revoking_note"), icon: "clock")
            return
        }
        if device.needsRevokeCleanup {
            deviceHeading(deviceText("revoked"), deviceText("sheet_revoke_cleanup"), icon: "checkmark.circle")
            if device.revocationTarget != nil {
                deviceButton(NSLocalizedString("common.retry", comment: ""), action: #selector(retryDeviceCleanup))
            }
            deviceButton(NSLocalizedString("common.close", comment: ""), action: #selector(closeDeviceSheet), primary: false)
            return
        }
        if state == "revoked", !device.hasKey, !startsAfterRevocation {
            deviceHeading(deviceText("revoked"), deviceText("sheet_revoked_note"), icon: "checkmark.circle")
            deviceButton(NSLocalizedString("common.done", comment: ""), action: #selector(closeDeviceSheet))
            if canPairHere && device.canEnrollDevice { deviceButton(deviceText("sheet_restart"), action: #selector(startAfterRevocation), primary: false) }
            return
        }

        guard canPairHere, let base = MCPDevicePilot.sandbox else {
            freshKey = nil
            let known = ["unknown", "storage", "rebind", "retired", "paused", "membership", "denied", "failed"]
            let message = known.contains(state) ? deviceText(state) :
                (device.hasKey ? deviceText("manage") : NSLocalizedString("common.operation_unavailable", comment: ""))
            deviceHeading(deviceText("device"), message, icon: "exclamationmark.circle")
            if device.hasKey {
                deviceButton(deviceText("revoke"), action: #selector(revokeDevice), destructive: true)
            }
            deviceButton(NSLocalizedString("common.close", comment: ""), action: #selector(closeDeviceSheet), primary: false)
            return
        }
        if state == "online", device.displayUID != nil {
            if device.hasCompletedFirstRequest {
                freshKey = nil
                deviceHeading(deviceText("sheet_connected"), deviceText("sheet_connected_note"), icon: "checkmark.circle")
                let info = BearySettingsUI.makeStatusRow(
                    title: deviceText("sheet_scope"), detail: deviceText(device.scope ?? "read"), lines: 0).row
                contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [info]))
            } else {
                deviceHeading(deviceText("sheet_waiting"), deviceText("sheet_waiting_note"), icon: "arrow.up.right.circle")
                let endpoint = BearySettingsUI.makeCopyRow(text: base.absoluteString,
                    target: self, action: #selector(endpointCopyTapped(_:)))
                contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_endpoint_title", comment: ""), rows: [endpoint]))
                if let freshKey {
                    let key = BearySettingsUI.makeCopyRow(text: freshKey, target: self, action: #selector(freshKeyCopyTapped(_:)))
                    contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_new_key", comment: ""), rows: [key]))
                    deviceNote(deviceText("once"))
                } else {
                    deviceNote(deviceText("sheet_key_hidden"))
                }
                contentStack.addArrangedSubview(makeGroupCard(title: deviceText("sheet_steps_title"), rows: [
                    BearySettingsUI.makeFullWidthRow(text: deviceText("sheet_steps"))
                ]))
            }
            deviceButton(NSLocalizedString("common.done", comment: ""), action: #selector(closeDeviceSheet))
            deviceButton(deviceText("revoke"), action: #selector(revokeDevice), primary: false, destructive: true)
            return
        }

        let pairing = state == "pairing"
        if !device.canEnrollDevice, !device.hasKey || device.awaitingReveal {
            deviceHeading(deviceText("sheet_unavailable"), deviceText("sheet_unavailable_note"), icon: "exclamationmark.circle")
            if device.hasKey { deviceButton(deviceText("revoke"), action: #selector(revokeDevice), destructive: true) }
            deviceButton(NSLocalizedString("common.close", comment: ""), action: #selector(closeDeviceSheet), primary: false)
            return
        }
        if pairing || (!device.hasKey && ["idle", "failed", "membership", "denied", "revoked"].contains(state)) || (device.awaitingReveal && !["unknown", "storage", "rebind", "retired"].contains(state)) {
            let lockedScope = pairing || device.awaitingReveal
            let write = lockedScope ? (device.scope.map { $0 == "write" } ?? deviceWrite) : deviceWrite
            if !pairing && state == "membership" {
                deviceHeading(deviceText("sheet_membership"), deviceText("membership"), icon: "exclamationmark.circle")
            } else if !pairing && ["failed", "denied"].contains(state) {
                deviceHeading(deviceText("sheet_failed"), deviceText(state), icon: "exclamationmark.circle")
            } else {
                deviceHeading(deviceText("sheet_first"), deviceText("sheet_first_note"), robot: true)
            }
            contentStack.addArrangedSubview(makeGroupCard(title: deviceText("sheet_scope"), rows: [
                deviceScopeRow(write: false, selected: !write, enabled: !lockedScope),
                deviceScopeRow(write: true, selected: write, enabled: !lockedScope)
            ]))
            deviceNote(deviceText(write ? "write_confirm" : "read_confirm"))
            let beta = device.awaitingReveal && device.useBeta
            deviceNote(deviceText(beta ? "verify_beta" : "verify"))
            deviceButton(pairing ? deviceText("pairing") : deviceText("sheet_allow"),
                         action: #selector(pairDevice), enabled: !device.busy)
            // An interrupted registration may have consumed its one-use attestation.
            // Keep the pending credential until the server confirms revocation.
            if device.awaitingReveal, device.hasKey, !device.busy {
                deviceButton(deviceText("revoke"), action: #selector(revokeDevice), primary: false, destructive: true)
            }
            // The tester may choose the separately disclosed beta proof directly.
            // It never silently substitutes for the Plus purchase proof.
            if canOfferBetaProof, !device.hasKey, !device.busy {
                deviceNote(deviceText("verify_beta"))
                deviceButton(deviceText("beta"), action: #selector(pairBetaDevice), primary: false)
            }
            deviceButton(NSLocalizedString("common.cancel", comment: ""), action: #selector(closeDeviceSheet), primary: false)
            return
        }

        let known = ["unknown", "storage", "rebind", "retired", "paused", "membership", "denied", "failed", "checking"]
        deviceHeading(deviceText("device"), deviceText(known.contains(state) ? state : "failed"), icon: "exclamationmark.circle")
        if state != "unknown", device.canResume, !device.awaitingReveal {
            deviceButton(deviceText("resume"), action: #selector(resumeDevice))
        }
        if device.hasKey {
            deviceButton(deviceText("revoke"), action: #selector(revokeDevice), primary: false, destructive: true)
        } else if state != "storage" {
            deviceButton(NSLocalizedString("common.retry", comment: ""), action: #selector(pairDevice), enabled: !device.busy)
        }
        deviceButton(NSLocalizedString("common.close", comment: ""), action: #selector(closeDeviceSheet), primary: false)
    }

    @objc private func startAfterRevocation() {
        guard canUseSheet, canPairHere, device.canEnrollDevice, !device.hasKey, device.state == "revoked" else { return }
        startsAfterRevocation = true
        deviceWrite = false
        render()
    }

    @objc private func selectDeviceScope(_ button: UIButton) {
        guard canUseSheet, canPairHere, device.canEnrollDevice, !device.busy, !device.hasKey else { return }
        deviceWrite = button.tag == 1
        render()
    }

    @objc private func pairDevice() { confirmDevice(beta: device.awaitingReveal && device.useBeta) }
    @objc private func pairBetaDevice() {
        guard canOfferBetaProof, !device.hasKey else { return }
        confirmDevice(beta: true)
    }

    private func confirmDevice(beta: Bool) {
        guard canUseSheet, canPairHere, device.canEnrollDevice, !device.busy, presentedViewController == nil,
              let window = view.window, !window.screen.isCaptured else { return }
        let scope = device.scope ?? (deviceWrite ? "write" : "read")
        // The permission, processing disclosure and proof text are in the same
        // sheet as the action: this tap alone grants the chosen scope.
        device.pair(scope: scope, beta: beta, on: window) { [weak self] secret in
            guard let self, self.canUseSheet, self.canPairHere, self.view.window === window,
                  self.presentedViewController == nil, !window.screen.isCaptured else { return false }
            self.freshKey = secret
            return true
        }
    }

    @objc private func closeDeviceSheet() {
        guard canUseSheet, device.state != "revoking", presentedViewController == nil,
              !BearyMotion.isPageTransitionActive(self) else { return }
        isLeavingSheet = true
        hideSecret()
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func resumeDevice() {
        guard canUseSheet, canPairHere, let window = view.window else { return }
        device.resume(on: window)
    }

    @objc private func revokeDevice() {
        guard canUseSheet, presentedViewController == nil, let target = device.revocationTarget else { return }
        if deviceMode {
            pendingRevocation = target
            freshKey = nil
            render()
            return
        }
        // Existing account mode retains its original management interaction.
        let alert = UIAlertController(title: deviceText("revoke"), message: deviceText("again"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        alert.addAction(UIAlertAction(title: deviceText("revoke"), style: .destructive) { [weak self] _ in
            guard let self, self.canUseSheet else { return }
            self.device.revoke(target)
        })
        present(alert, animated: BearyMotion.animated(true))
    }

    @objc private func retryDeviceCleanup() {
        guard canUseSheet, device.needsRevokeCleanup, let target = device.revocationTarget else { return }
        freshKey = nil
        device.retryRevokeCleanup(target)
    }

    @objc private func cancelDeviceRevocation() {
        pendingRevocation = nil
        render()
    }

    @objc private func confirmDeviceRevocation() {
        guard canUseSheet, let target = pendingRevocation, target == device.revocationTarget else {
            pendingRevocation = nil
            render()
            return
        }
        pendingRevocation = nil
        startsAfterRevocation = false
        freshKey = nil
        device.revoke(target)
    }

    private func render() {
        let previousPresentation = lastDevicePresentation
        if deviceMode, !didRetireSheet, ownsCurrentSession {
            let presentation = [device.state, device.scope ?? "", String(device.hasKey),
                String(device.awaitingReveal), String(device.hasCompletedFirstRequest),
                String(device.busy), String(canPairHere), String(device.canEnrollDevice), String(canOfferBetaProof),
                String(device.needsRevokeCleanup), String(device.displayUID != nil),
                String(freshKey != nil), String(deviceWrite), String(startsAfterRevocation),
                String(pendingRevocation != nil)].joined(separator: "|")
            guard presentation != previousPresentation else { return }
            lastDevicePresentation = presentation
            // Keep the first panel in place during the real authorization check.
            if device.state == "pairing", canPairHere, device.canEnrollDevice, !deviceScopeButtons.isEmpty,
               let button = devicePrimaryButton, pendingRevocation == nil {
                button.setTitle(deviceText("pairing"), for: .normal)
                button.isEnabled = false
                deviceBetaButton?.isEnabled = false
                deviceScopeButtons.forEach { $0.isEnabled = false }
                return
            }
        }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        defer {
            heightCache.invalidate()
            view.setNeedsLayout()
        }
        guard !didRetireSheet, ownsCurrentSession else { return }
        if deviceMode {
            renderDevice()
            // Animate only the newly laid out content. Never snapshot a client
            // key when it must be hidden, or defer clearing it until an animation ends.
            if previousPresentation != nil, freshKey == nil,
               !UIAccessibility.isReduceMotionEnabled, view.window != nil,
               !isLeavingSheet, !BearyMotion.isPageTransitionActive(self) {
                contentStack.alpha = 0.82
                UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                               options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.contentStack.alpha = 1
                }
            } else {
                contentStack.alpha = 1
            }
            return
        }
        if MCPDevicePilot.enabled, device.hasKey {
            contentStack.addArrangedSubview(makeGroupCard(title: deviceText("device"), rows: [
                deviceAction("revoke", action: #selector(revokeDevice))
            ]))
        }
        let firstConnection = BearyIllustration.mcpFirstConnection(
            confirmedEmpty: confirmedKeyList && keys?.isEmpty == true,
            isCreating: isCreatingKey, hasFreshKey: freshKey != nil)
        if let illustration = firstConnection {
            let artSlot = UIView()
            if let art = illustration.install(in: artSlot) {
                art.topAnchor.constraint(equalTo: artSlot.topAnchor).isActive = true
                art.bottomAnchor.constraint(equalTo: artSlot.bottomAnchor).isActive = true
                contentStack.addArrangedSubview(artSlot)
            }
        }

        // 刚建好的完整 key（只显示一次，附复制按钮）。
        if let freshKey = freshKey {
            let keyRow = BearySettingsUI.makeCopyRow(text: freshKey, target: self, action: #selector(freshKeyCopyTapped(_:)))
            contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_new_key", comment: ""), rows: [keyRow]))
        }

        // 密钥列表：新建行＋每行一把密钥（名字／前缀／创建时间／最后使用／权限；调用次数只在下方调用记录看）。
        var keyRows: [UIView] = []
        let createDetail: String?
        if keysFailed {
            createDetail = nil
            let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
            label.text = NSLocalizedString("settings.security.mcp_list_failed", comment: "")
            let retry = BearyButton.retryInline()
            retry.isEnabled = keyListTask == nil
            retry.addTarget(self, action: #selector(keysRetryTapped), for: .touchUpInside)
            retry.bearyAddPressFeedback()
            retry.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
            keyRows.append(label)
            keyRows.append(retry)
        } else if let keys = keys {
            // 已确认一把未吊销 key 都没有：明示未连接（刚建好
            // key 当页展示期间不算未连接）。
            createDetail = keys.isEmpty
                ? NSLocalizedString(freshKey == nil
                    ? "settings.security.mcp_not_connected"
                    : "settings.security.mcp_empty", comment: "")
                : nil
        } else {
            createDetail = nil
        }
        let createTitle = NSLocalizedString(firstConnection != nil
            ? "settings.security.mcp_connect_assistant" : "settings.security.mcp_create", comment: "")
        let createButton = BearySettingsUI.makeCoverButton(accessibilityLabel: createTitle, target: self, action: #selector(createTapped))
        createButton.isEnabled = !isCreatingKey
        let createRowIndex = keyRows.count
        keyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: createTitle,
            detail: firstConnection != nil ? nil : createDetail), button: createButton))
        if let keys = keys {
            for item in keys where item.revokedAt == nil {
                let nameLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                nameLabel.text = item.name.nonBlank ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let prefix = item.keyPrefix, !prefix.isEmpty {
                    details.append(prefix + "…")
                }
                if let createdAt = item.createdAt, createdAt > 0 {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_created_on", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: createdAt))))
                }
                if let lastUsedAt = item.lastUsedAt, lastUsedAt > 0 {
                    details.append(String(format: NSLocalizedString("settings.security.mcp_last_used", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: lastUsedAt))))
                } else {
                    details.append(NSLocalizedString("settings.security.mcp_never_used", comment: ""))
                }
                details.append(NSLocalizedString(item.scope == "read" ? "settings.security.mcp_scope_read" : "settings.security.mcp_scope_write", comment: ""))
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                detailLabel.text = details.joined(separator: "\n")
                let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                let deleteButton = UIButton(type: .custom)
                deleteButton.setTitle(NSLocalizedString("settings.security.mcp_delete", comment: ""), for: .normal)
                deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
                deleteButton.titleLabel?.font = BearyDynamicType.secondaryFont()
                deleteButton.titleLabel?.adjustsFontForContentSizeCategory = true
                deleteButton.accessibilityLabel = NSLocalizedString("settings.security.mcp_delete", comment: "")
                if let id = item.id {
                    deleteButton.accessibilityIdentifier = String(id)
                }
                deleteButton.addTarget(self, action: #selector(deleteTapped(_:)), for: .touchUpInside)
                // 长名字／详情不得把删除钮挤出卡外（同复制行口径）。
                deleteButton.setContentCompressionResistancePriority(.required, for: .horizontal)
                deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
                let row = UIStackView(arrangedSubviews: [textStack, bearySettingsRowSpacer(), deleteButton])
                row.translatesAutoresizingMaskIntoConstraints = false
                row.axis = .horizontal
                row.spacing = BearySpace.md
                row.alignment = .center
                keyRows.append(row)
            }
        }
        let keyGroup = BearySettingsUI.makeGroupCard(
            title: firstConnection == nil ? NSLocalizedString("settings.security.mcp_keys_title", comment: "") : nil, rows: keyRows)
        keyGroup.card.backgroundColor = BearyColors.sheetCard
        // Only the full-row create/connect action is resized. Existing key
        // metadata rows and their accessory delete buttons retain their layout.
        if keyGroup.wrappers.indices.contains(createRowIndex) {
            let createRow = keyGroup.wrappers[createRowIndex]
            let minimum = firstConnection == nil && !(createDetail ?? "").isEmpty
                ? BearySettingsActionSizing.detailed : BearySettingsActionSizing.single
            createRow.heightAnchor.constraint(greaterThanOrEqualToConstant: minimum).isActive = true
        }
        contentStack.addArrangedSubview(keyGroup.card)
        if firstConnection != nil {
            let note = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            note.text = NSLocalizedString("settings.security.mcp_connect_note", comment: "")
            if let keyCard = contentStack.arrangedSubviews.last {
                contentStack.setCustomSpacing(BearySpace.sm, after: keyCard)
            }
            contentStack.addArrangedSubview(note)
        }

        // 接入地址及本地复制行为保留。
        let endpointRow = BearySettingsUI.makeCopyRow(text: NSLocalizedString("settings.security.mcp_endpoint", comment: ""), target: self, action: #selector(endpointCopyTapped(_:)))
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.security.mcp_endpoint_title", comment: ""),
            rows: [endpointRow]))

        // 发给 Agent（2026-12-15 Li 定预览 v3）：一句话＋指南链接＋密钥，
        // 复制后发给 agent 照指南接入。刚新建时复制带完整密钥（只在内存），
        // 平时密钥另行发；一把可用密钥都没有时 pill 先引导新建，不复制占位。
        if firstConnection == nil {
            contentStack.addArrangedSubview(makeSendToAgentSection())
        }

        // 调用记录：最近在前，只显时间／工具／状态（元数据）。
        var callRows: [UIView] = []
        if callsFailed {
            let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
            label.text = NSLocalizedString("settings.security.mcp_calls_failed", comment: "")
            let retryButton = BearyButton.retryInline()
            retryButton.addTarget(self, action: #selector(callsRetryTapped), for: .touchUpInside)
            retryButton.bearyAddPressFeedback()
            retryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
            callRows.append(label)
            callRows.append(retryButton)
        } else if let calls = calls {
            if calls.isEmpty, firstConnection == nil {
                let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                label.text = NSLocalizedString("settings.security.mcp_calls_empty", comment: "")
                callRows.append(label)
            }
            for call in calls.prefix(50) {
                let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byTruncatingTail)
                titleLabel.text = call.tool.nonBlank ?? NSLocalizedString("settings.security.mcp_title", comment: "")
                var details: [String] = []
                if let time = call.time, time > 0 {
                    details.append(BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: time)))
                }
                if let status = call.status.nonBlank {
                    details.append(Self.localizedCallStatus(status))
                }
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, lineBreakMode: .byTruncatingTail)
                detailLabel.text = details.joined(separator: " · ")
                let textStack = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                callRows.append(textStack)
            }
        }
        if !callRows.isEmpty {
            contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.mcp_calls_title", comment: ""), rows: callRows))
        }
    }

    /// 调用状态本地化：服务端英文状态词映射中文，未知原样显示
    /// 不编造。
    private static func localizedCallStatus(_ status: String) -> String {
        switch status.lowercased() {
        case "ok", "success", "succeeded", "completed":
            return NSLocalizedString("settings.security.mcp_call_status_ok", comment: "")
        case "error", "failed", "failure":
            return NSLocalizedString("settings.security.mcp_call_status_failed", comment: "")
        case "pending", "queued":
            return NSLocalizedString("settings.security.mcp_call_status_pending", comment: "")
        default:
            return status
        }
    }

    @objc private func keysRetryTapped() {
        guard canUseSheet, keyListTask == nil else { return }
        refreshKeys()
        render()
    }

    @objc private func callsRetryTapped() {
        callsFailed = false
        calls = nil
        render()
        refreshCalls()
    }

    // MARK: - 发给 Agent

    /// 有没有可用密钥（未作废）；列表还没拉到时按有处理，避免误导新建。
    private var hasUsableKey: Bool {
        if freshKey != nil { return true }
        guard let keys = keys else { return true }
        return keys.contains { $0.revokedAt == nil }
    }

    private func makeSendToAgentSection() -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        titleLabel.text = NSLocalizedString("settings.security.mcp_send_title", comment: "")

        // pill 视觉高 28，触达区撑到 44（背景层内缩 8 上下）。
        let pillButton = UIButton(type: .custom)
        pillButton.translatesAutoresizingMaskIntoConstraints = false
        let pillTitle: String
        if let sendFlashSuccess = sendFlashSuccess {
            pillTitle = NSLocalizedString(sendFlashSuccess ? "settings.security.mcp_send_copied" : "settings.security.mcp_send_copy_failed", comment: "")
        } else if hasUsableKey {
            pillTitle = NSLocalizedString("common.copy", comment: "")
        } else {
            pillTitle = NSLocalizedString("settings.security.mcp_send_create_first", comment: "")
        }
        pillButton.setTitle(pillTitle, for: .normal)
        pillButton.setTitleColor(sendFlashSuccess == true ? BearyColors.onBrand : BearyColors.deepOrangeText, for: .normal)
        pillButton.titleLabel?.font = BearyDynamicType.captionFont()
        pillButton.titleLabel?.adjustsFontForContentSizeCategory = true
        pillButton.accessibilityLabel = pillTitle
        pillButton.addTarget(self, action: #selector(sendToAgentTapped(_:)), for: .touchUpInside)
        pillButton.bearyAddPressFeedback()
        let pillVisualHeight: CGFloat = 28
        let pillBackground = UIView()
        pillBackground.translatesAutoresizingMaskIntoConstraints = false
        pillBackground.backgroundColor = sendFlashSuccess == true ? BearyColors.orange : BearyColors.alpha(BearyColors.orange, 0.14)
        pillBackground.layer.cornerRadius = pillVisualHeight / 2
        pillBackground.isUserInteractionEnabled = false
        pillButton.insertSubview(pillBackground, at: 0)
        NSLayoutConstraint.activate([
            pillButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            pillBackground.topAnchor.constraint(equalTo: pillButton.topAnchor, constant: 8),
            pillBackground.bottomAnchor.constraint(equalTo: pillButton.bottomAnchor, constant: -8),
            pillBackground.leadingAnchor.constraint(equalTo: pillButton.leadingAnchor),
            pillBackground.trailingAnchor.constraint(equalTo: pillButton.trailingAnchor),
        ])
        pillButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.md, bottom: 0, right: BearySpace.md)

        let titleRow = UIStackView(arrangedSubviews: [titleLabel, bearySettingsRowSpacer(), pillButton])
        titleRow.axis = .horizontal
        titleRow.spacing = BearySpace.md
        titleRow.alignment = .center

        // 引用块：显示的与复制的一致，密钥只露掩码末 4 位。
        let bodyLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        bodyLabel.text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
        let urlLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        urlLabel.text = NSLocalizedString("settings.security.mcp_send_guide_display", comment: "")
        let keyLineLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        if let freshKey = freshKey {
            keyLineLabel.text = String(format: NSLocalizedString("settings.security.mcp_send_key_masked", comment: ""), String(freshKey.suffix(4)))
        } else {
            keyLineLabel.text = NSLocalizedString("settings.security.mcp_send_key_later", comment: "")
        }
        let quoteStack = UIStackView(arrangedSubviews: [bodyLabel, urlLabel, keyLineLabel])
        quoteStack.translatesAutoresizingMaskIntoConstraints = false
        quoteStack.axis = .vertical
        quoteStack.spacing = BearySpace.xs
        quoteStack.setCustomSpacing(BearySpace.md, after: urlLabel)
        // 引用框与本页分组卡同款（surface1 底、连续圆角 groupedCard、无描边）：
        // 此前 surface2＋small＋描边与上下分组卡不一致（2026-12-17 Li 报）。
        let quoteBlock = BearySettingsUI.makeGroupedCardView()
        quoteBlock.addSubview(quoteStack)
        NSLayoutConstraint.activate([
            quoteStack.topAnchor.constraint(equalTo: quoteBlock.topAnchor, constant: BearySpace.lg),
            quoteStack.leadingAnchor.constraint(equalTo: quoteBlock.leadingAnchor, constant: BearySpace.lg),
            quoteStack.trailingAnchor.constraint(equalTo: quoteBlock.trailingAnchor, constant: -BearySpace.lg),
            quoteStack.bottomAnchor.constraint(equalTo: quoteBlock.bottomAnchor, constant: -BearySpace.lg),
        ])

        let section = UIStackView(arrangedSubviews: [titleRow, quoteBlock])
        section.axis = .vertical
        section.spacing = BearySpace.sm
        return section
    }

    @objc private func sendToAgentTapped(_ sender: UIButton) {
        guard canUseSheet else { return }
        guard hasUsableKey else {
            createTapped()
            return
        }
        let keyLine = freshKey.map { NSLocalizedString("settings.security.mcp_send_key_prefix", comment: "") + $0 }
            ?? NSLocalizedString("settings.security.mcp_send_key_later", comment: "")
        let text = NSLocalizedString("settings.security.mcp_send_body", comment: "")
            + NSLocalizedString("settings.security.mcp_send_guide_url", comment: "")
            + "\n" + keyLine
        // 整段含完整 key 时走密钥档（120 秒过期）；无 key 的
        // 引导文案不含密钥，普通复制不变。
        if freshKey != nil {
            BearyClipboard.copySecretExpiring(text)
        } else {
            BearyClipboard.copyLocalOnly(text)
        }
        let copied = BearyClipboard.copiedTextEquals(text)
        if copied { BearyHaptics.selection() }
        flashSendPill(sender, success: copied)
    }

    /// pill 内联反馈约 1.2 秒：成功变实心橙「✓ 已复制」，失败变「复制失败」，
    /// 不弹 toast。状态放页面模型，render 重建后仍一致；token 防旧定时器误清。
    private func flashSendPill(_ button: UIButton, success: Bool) {
        sendFlashSuccess = success
        sendFlashToken += 1
        let token = sendFlashToken
        UIAccessibility.post(notification: .announcement, argument: NSLocalizedString(success ? "settings.security.mcp_send_copied" : "settings.security.mcp_send_copy_failed", comment: ""))
        render()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self = self, self.sendFlashToken == token else { return }
            self.sendFlashSuccess = nil
            if self.view.window != nil { self.render() }
        }
    }

    // MARK: - 接口地址／新 key 复制

    @objc private func endpointCopyTapped(_ sender: UIButton) {
        let endpoint: String
        if deviceMode {
            guard canUseSheet, canPairHere, let base = MCPDevicePilot.sandbox else { return }
            endpoint = base.absoluteString
        } else {
            endpoint = NSLocalizedString("settings.security.mcp_endpoint", comment: "")
        }
        BearyClipboard.copyLocalOnly(endpoint)
        confirmCopy(endpoint, on: sender)
    }

    @objc private func freshKeyCopyTapped(_ sender: UIButton) {
        guard canUseSheet, !deviceMode || (canPairHere && device.displayUID != nil), let freshKey = freshKey else { return }
        BearyClipboard.copySecretExpiring(freshKey)
        confirmCopy(freshKey, on: sender)
    }

    private func confirmCopy(_ text: String, on sender: UIButton) {
        guard BearyClipboard.copiedTextEquals(text) else {
            BearyToast.show(in: view, message: NSLocalizedString("settings.security.mcp_send_copy_failed", comment: ""))
            return
        }
        BearyCopyFlash.flashCopied(on: sender, originalTitle: NSLocalizedString("common.copy", comment: ""), announce: NSLocalizedString("common.copied", comment: ""))
    }

    // MARK: - 新建／删除

    /// 新建 key：站内底 sheet 输入名字（默认“豆包”，留空也按默认建）
    /// ＋选只读（默认）／读写，建好后当页展示只出现一次的完整 key。
    @objc private func createTapped() {
        guard canUseSheet, !isCreatingKey else { return }
        // MCP 建 key 是 Plus 权益：免费撞门直跳 Plus 页；存量 key
        // 列表/作废照常（调用侧权益校验在服务端）。
        guard BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) else {
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        let sheet = BearyMCPCreateKeySheetViewController { [weak self] name, scope in
            self?.createKey(name: name, scope: scope)
        }
        BearySystemSheet.present(sheet, from: self)
    }

    private func createKey(name: String?, scope: String, didRetryAfter403: Bool = false) {
        guard canUseSheet, !isCreatingKey else { return }
        // 名称只占位不预填；留空按默认名建（与占位一致）。
        let name = (name?.nonBlank) ?? NSLocalizedString("settings.security.mcp_default_name", comment: "")
        isCreatingKey = true
        isModalInPresentation = true
        render()
        BearyAPI.shared.mcpKeyCreate(name: name, scope: scope) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.ownsCurrentSession else { return }
                // 刚买 Plus 的时序窗：客户端认 RevenueCat 已放行，服务端
                // 只认 plus_until 靠 webhook 落库，未到时回 403 not_plus。
                // 先 refreshMe 对齐权益再重试一次（只一次，不循环）；
                // isCreatingKey 全程不放开，防重试期间连点重复建 key。
                if case .failure(let error) = result, error.isPermissionDenied,
                   !didRetryAfter403, self.canUseSheet {
                    SessionManager.shared.refreshMe { [weak self] _ in
                        guard let self = self, self.canUseSheet else { return }
                        self.isCreatingKey = false
                        self.createKey(name: name, scope: scope, didRetryAfter403: true)
                    }
                    return
                }
                self.isCreatingKey = false
                self.isModalInPresentation = false
                defer { self.render() }
                switch result {
                case .success(let resp):
                    if resp.ok == true, let key = resp.key, !key.isEmpty {
                        // 完整 key 只在内存里留着、当页展示，不写盘、不记日志。
                        // 元数据直接并入本机缓存并 kick：重新加 key
                        // 立即恢复拉队列/轮询，不等列表刷新成功。
                        var cached = BearyMCPKeyMetadataCache.load(accountId: self.ownerAccountId) ?? []
                        cached.removeAll { $0.id == resp.id }
                        cached.append(MCPKeyItem(id: resp.id, keyPrefix: resp.keyPrefix,
                                                 name: resp.name, createdAt: resp.createdAt,
                                                 lastUsedAt: nil, callCount: 0,
                                                 revokedAt: nil, scope: resp.scope))
                        BearyMCPKeyMetadataCache.save(items: cached, accountId: self.ownerAccountId)
                        if self.canUseSheet { self.freshKey = key }
                        self.confirmedKeyList = false
                        if let uid = SessionManager.shared.currentUser?.id {
                            BearyMCPInboxSync.shared.kick(userId: uid)
                        }
                        self.refreshKeys()
                    } else {
                        BearyToast.showError(in: self.view, message: resp.message, error: resp.error, fallback: NSLocalizedString("settings.security.mcp_create_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    BearyToast.show(in: self.view, message: message)
                case .failure(.network):
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                case .failure:
                    BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_create_failed", comment: ""))
                }
            }
        }
    }

    /// 删除 key：先确认（删后这个 key 立即失效，可重新建一个），再调接口刷新列表。
    @objc private func deleteTapped(_ sender: UIButton) {
        guard canUseSheet, let idString = sender.accessibilityIdentifier, let id = Int(idString) else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.security.mcp_delete_confirm_title", comment: ""), message: NSLocalizedString("settings.security.mcp_delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.security.mcp_delete", comment: ""), style: .default) { [weak self] in
                guard let self = self, self.canUseSheet else { return }
                BearyAPI.shared.mcpKeyRevoke(id: id) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self, self.ownsCurrentSession else { return }
                        switch result {
                        case .success(let resp):
                            if resp.ok == true {
                                // 本机缓存直接写成剩余未吊销 key：
                                // 非最后一把时不留缓存空窗误停在途
                                // 链；最后一把时缓存为空，立即 kick
                                // 停拉队列／停轮询／清待拉，不等刷
                                // 新列表回来才停。
                                let remaining = (self.keys ?? [])
                                    .filter { $0.revokedAt == nil && $0.id != id }
                                if self.keys != nil {
                                    BearyMCPKeyMetadataCache.save(items: remaining, accountId: self.ownerAccountId)
                                } else {
                                    BearyMCPKeyMetadataCache.invalidate(accountId: self.ownerAccountId)
                                }
                                // 本地列表同步落地：刷新失败也明示
                                // 未连接；最后一把连刚建 key 的当页
                                // 展示一并清掉。
                                if self.keys != nil {
                                    self.keys = remaining
                                    self.keysFailed = false
                                }
                                // 刚建 key 当页展示与本次吊销无关
                                // 与否无从分辨（不存 id），吊销成功
                                // 一律清，避免已失效 key 继续展示。
                                self.freshKey = nil
                                if self.keys != nil, remaining.isEmpty {
                                    if let uid = SessionManager.shared.currentUser?.id {
                                        BearyMCPInboxSync.shared.kick(userId: uid)
                                    }
                                }
                                self.render()
                                BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_deleted", comment: ""))
                                self.refreshKeys()
                            } else {
                                BearyToast.showError(in: self.view, message: resp.message, error: resp.error, fallback: NSLocalizedString("settings.security.mcp_delete_failed", comment: ""))
                            }
                        case .failure(.cancelled):
                            break
                        case .failure(.server(let message, _)):
                            BearyToast.show(in: self.view, message: message)
                        case .failure(.network):
                            BearyToast.show(in: self.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                        case .failure:
                            BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.mcp_delete_failed", comment: ""))
                        }
                    }
                }
            },
        ])
    }
}

// ===== 新建 key 底 sheet（UI 审查第二轮 17：系统 alert 带输入框迁移）=====
// 一张底 sheet 内完成：名称输入（只占位“豆包”，留空按默认名建）
// ＋只读（默认）／读写两行选择，点行即按该 scope 建。无底部「取消」，
// 抓手下滑／遮罩点按即取消。结构仿 BearyInputSheet（滚动表单区＋
// 底部固定卡、键盘顶升、进场聚焦）。

private final class BearyMCPCreateKeySheetViewController: UIViewController, BearySystemSheetSizing {

    private let onCreate: (String?, String) -> Void
    private var resolved = false
    private var cardBottomConstraint: NSLayoutConstraint?
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?
    private var fieldContainer: BearyInputContainer?

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    private let nameField = UITextField()
    private let scopeCard = BearyGroupedSheetCardView()
    /// 卡下方弹性余高出口（同 BearyConfirmSheet bottomSpacer）：
    /// 键盘升档／detent 偏高时余高落这里，不撑 scope 卡。
    private let bottomSpacer = UIView()

    init(onCreate: @escaping (String?, String) -> Void) {
        self.onCreate = onCreate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = NSLocalizedString("settings.security.mcp_create", comment: "")
        BearySheetChrome.configureTitle(titleLabel)
        titleLabel.numberOfLines = 0
        scrollContentView.addSubview(titleLabel)

        BearyFormField.configure(
            nameField,
            placeholder: NSLocalizedString("settings.security.mcp_default_name", comment: ""),
            keyboardType: .default,
            autocapitalizationType: .none,
            returnKeyType: .done,
            delegate: self)
        nameField.clearButtonMode = .whileEditing
        nameField.accessibilityLabel = NSLocalizedString("settings.security.mcp_create", comment: "")
        let container = BearyInputContainer(content: nameField)
        container.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.standardHeight).isActive = true
        fieldContainer = container
        scrollContentView.addSubview(container)

        // scope 选择：默认只读在前（隐私优先，2026-12-19 Li 定），
        // 读写须显式点选；只读只能查、读写可改删（服务端按 scope 过滤工具）。
        var scopeRows: [UIView] = []
        for (index, titleKey) in ["settings.security.mcp_create_read",
                                  "settings.security.mcp_create_write"].enumerated() {
            let row = BearySheetCardView.makeActionRow(
                title: NSLocalizedString(titleKey, comment: ""),
                textColor: BearyColors.ink, isSelected: false, isEnabled: true, isChoice: true)
            row.tag = index
            row.addTarget(self, action: #selector(scopeTapped(_:)), for: .touchUpInside)
            row.bearyAddPressFeedback()
            scopeCard.addRow(row, height: BearySettingsActionSizing.single)
            row.setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
            scopeRows.append(row)
        }
        if let first = scopeRows.first {
            for row in scopeRows.dropFirst() {
                let equalHeight = row.heightAnchor.constraint(equalTo: first.heightAnchor)
                // The input sheet still yields to the keyboard before clipping content.
                equalHeight.priority = UILayoutPriority(rawValue: 970)
                equalHeight.isActive = true
            }
        }
        // 卡高由行数定，不吃键盘升档多出的高度（2026-12-18 Li
        // 真机：两行被 fillEqually 拉成巨大行高）。同
        // BearyConfirmSheet 去拉伸口径：卡 hugging required、
        // 余高走卡下方弹性出口（旧底锚等式 900 比卡内 spacer
        // 归零钉 200 贵，余高会撑卡，2026-12-21 同源修）。
        scopeCard.setContentHuggingPriority(.required, for: .vertical)
        let actionStack = UIStackView(arrangedSubviews: [scopeCard])
        actionStack.translatesAutoresizingMaskIntoConstraints = false
        actionStack.axis = .vertical
        let actionScroll = BearySettingsActionSizing.scrollableActions(actionStack, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)
        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        bottomSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        view.addSubview(bottomSpacer)

        // 键盘顶升改的是出口底锚常数，卡随出口顶上移、卡高不动。
        let cardBottom = bottomSpacer.bottomAnchor.constraint(
            equalTo: view.safeAreaLayoutGuide.bottomAnchor,
            constant: -BearySystemSheet.contentBottomPadding)
        cardBottomConstraint = cardBottom
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionScroll.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        // 950 同 BearyConfirmSheet：键盘升档 detent 高于内容时
        // 先断本条，多余高度进卡下方弹性出口、不进选项卡行高。
        let scrollHeight = scrollView.heightAnchor.constraint(equalTo: scrollContentView.heightAnchor)
        scrollHeight.priority = UILayoutPriority(rawValue: 950)
        scrollHeight.isActive = true
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            container.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.lg),
            container.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: BearySpace.lg),
            container.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -BearySpace.lg),
            container.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -BearySpace.lg),
            actionScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.lg),
            actionScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            bottomSpacer.topAnchor.constraint(equalTo: actionScroll.bottomAnchor),
            bottomSpacer.leadingAnchor.constraint(equalTo: actionScroll.leadingAnchor),
            bottomSpacer.trailingAnchor.constraint(equalTo: actionScroll.trailingAnchor),
            cardBottom,
        ])

        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, lift in
            guard let self = self else { return }
            self.cardBottomConstraint?.constant = -BearySystemSheet.contentBottomPadding - lift
            guard keyboardTop != nil, let fieldContainer = self.fieldContainer else { return }
            self.view.layoutIfNeeded()
            var fieldRect = fieldContainer.convert(fieldContainer.bounds, to: self.scrollContentView)
            fieldRect.origin.x += self.scrollContentView.frame.minX
            fieldRect.origin.y += self.scrollContentView.frame.minY
            self.scrollView.scrollRectToVisible(fieldRect.insetBy(dx: 0, dy: -BearySpace.md), animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.backgroundColor = BearyColors.groupedSheetBackground
        nameField.becomeFirstResponder()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !nameField.isFirstResponder {
            nameField.becomeFirstResponder()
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
                       BearySystemSheet.FittingSegment(scopeCard, widthInset: BearySpace.lg * 2)],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func scopeTapped(_ sender: UIButton) {
        guard !resolved else { return }
        resolved = true
        let scope = sender.tag == 0 ? "read" : "write"
        let name = nameField.text?.trimmed
        let handler = onCreate
        dismiss(animated: BearyMotion.animated(true)) {
            handler(name, scope)
        }
    }
}

extension BearyMCPCreateKeySheetViewController: UITextFieldDelegate {
    /// 键盘 Return 只收键盘，建 key 仍须点只读／读写行选 scope。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return false
    }
}
