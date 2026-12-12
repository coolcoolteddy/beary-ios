import UIKit

// ===== WebDAV 同步设置专页 =====
// 设置 → 存储与数据 → WebDAV 同步：服务商四选一、地址／账号／密码、
// 测试连接、总开关、状态、立即同步、断开连接。
// 只显示日记同步状态：草稿/日记本/设置同步还没落地，不建死行。
// 密码只存钥匙串（进页时读出来填进密码框，掩码显示；内存里不留痕——
// 本页关掉即释放）。游客也能用（同步不要求登录 beary）。
// 测试连接通过才能开开关（已开着时不强制重测；改了配置后 testState
// 回 idle，再开须重测——字段一改即清测试结果）。

final class BearyWebDAVSyncViewController: BearySettingsSubpageViewController {

    init() {
        super.init(title: NSLocalizedString("settings.webdav_sync.title", comment: ""))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: - 表单态（只活在本页）

    private var provider: BearyWebDAVProvider = .jianguoyun
    private var address: String = ""
    private var account: String = ""
    private var password: String = ""

    private enum TestState: Equatable {
        case idle
        case testing
        case success
        case failed(BearyWebDAVTestError)
    }

    private var testState: TestState = .idle
    private var lastSyncDate: Date?

    /// 测试结果行（render 后重指；字段一改即原地清掉，不整页重刷——
    /// 重刷会丢输入框焦点）。
    private weak var testResultLabel: UILabel?

    /// 状态卡与立即同步钮的原地刷新引用：同步状态回包只换文案与
    /// 可用态，不全量重建打断正在输入的字段（丢焦点）。
    private weak var statusDetailLabel: UILabel?
    private weak var syncNowButton: UIButton?
    private weak var syncNowReasonLabel: UILabel?
    private weak var passwordField: UITextField?

    override func viewDidLoad() {
        super.viewDidLoad()
        if let saved = BearyWebDAVSettings.load() {
            provider = saved.provider
            address = saved.address
            account = saved.account
        } else {
            provider = .jianguoyun
            address = BearyWebDAVProvider.jianguoyun.defaultAddress ?? ""
        }
        password = BearyWebDAVKeychainPasswordStore().load() ?? ""
        NotificationCenter.default.addObserver(
            self, selector: #selector(syncStateChanged),
            name: .bearySyncStateDidChange, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(webdavSwitchChangedElsewhere),
            name: BearyWebDAVEnabled.didChangeNotification, object: nil
        )
        refreshLastSyncDate()
        render()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 回页只刷新状态文案，不重建表单（输入内容与焦点都在字段里）。
        refreshLastSyncDate()
        refreshStatusInPlace()
    }

    @objc private func syncStateChanged() {
        refreshLastSyncDate()
        refreshStatusInPlace()
    }

    private func refreshStatusInPlace() {
        guard isViewLoaded else { return }
        if let label = statusDetailLabel {
            label.text = lastSyncDate.map {
                BearyText.monthDayHourMinuteFormatter.string(from: $0)
            } ?? NSLocalizedString("settings.webdav_sync.never_synced", comment: "")
        }
        if let button = syncNowButton {
            let isSyncing = BearyEntrySync.shared.currentSyncState == .syncing
            let enabled = BearyWebDAVEnabled.isEnabled && !isSyncing
            button.isEnabled = enabled
            button.alpha = enabled ? 1 : 0.4
            syncNowReasonLabel?.text = enabled ? nil : NSLocalizedString(
                isSyncing
                    ? "settings.webdav_sync.sync_started"
                    : "settings.webdav_sync.sync_now_disabled_hint",
                comment: ""
            )
            syncNowReasonLabel?.isHidden = enabled
        }
    }

    @objc private func webdavSwitchChangedElsewhere() {
        render()
    }

    private func refreshLastSyncDate() {
        BearyEntrySync.shared.lastCombinedSyncDate { [weak self] lastSync in
            guard let self else { return }
            self.lastSyncDate = lastSync
            self.refreshStatusInPlace()
        }
    }

    private var currentConfig: BearyWebDAVConfig {
        BearyWebDAVConfig(provider: provider, address: address.trimmingCharacters(in: .whitespacesAndNewlines), account: account.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - 渲染（全量重建，数据用量页同款）

    private func render() {
        guard isViewLoaded else { return }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        renderProviderCard()
        renderFieldsCard()
        renderTestButton()
        renderTestResultRow()
        renderSwitchCard()
        renderStatusCard()
        renderSyncNowButton()
        renderDisconnectRow()
        renderPrivacyNote()
    }

    private func renderProviderCard() {
        var rows: [UIView] = []
        for option in BearyWebDAVProvider.allCases {
            let button = UIButton(type: .custom)
            button.accessibilityLabel = NSLocalizedString(option.nameKey, comment: "")
            button.accessibilityTraits = option == provider ? [.button, .selected] : [.button]
            button.tag = BearyWebDAVProvider.allCases.firstIndex(of: option) ?? 0
            button.addTarget(self, action: #selector(providerTapped(_:)), for: .touchUpInside)
            rows.append(bearySettingsTappableRow(
                content: bearySettingsOptionContent(
                    title: NSLocalizedString(option.nameKey, comment: ""),
                    isSelected: option == provider
                ),
                button: button
            ))
        }
        if let noteKey = provider.limitNoteKey {
            rows.append(makeFullWidthRow(text: NSLocalizedString(noteKey, comment: "")))
        }
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.webdav_sync.provider_title", comment: ""),
            rows: rows
        ))
    }

    private func renderFieldsCard() {
        let addressField = makeField(
            titleKey: "settings.webdav_sync.address_title",
            placeholderKey: "settings.webdav_sync.address_placeholder",
            text: address,
            keyboardType: .URL,
            textContentType: .URL,
            isSecure: false,
            changeAction: #selector(addressChanged(_:))
        )
        let accountField = makeField(
            titleKey: "settings.webdav_sync.account_title",
            placeholderKey: "settings.webdav_sync.account_placeholder",
            text: account,
            keyboardType: .emailAddress,
            textContentType: .username,
            isSecure: false,
            changeAction: #selector(accountChanged(_:))
        )
        let passwordField = makeField(
            titleKey: "settings.webdav_sync.password_title",
            placeholderKey: "settings.webdav_sync.password_placeholder",
            text: password,
            keyboardType: .default,
            textContentType: .password,
            isSecure: true,
            changeAction: #selector(passwordChanged(_:))
        )
        var rows: [UIView] = [addressField, accountField, passwordField]
        rows.append(makeFullWidthRow(text: NSLocalizedString("settings.webdav_sync.password_hint", comment: "")))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    /// 一行输入：标题＋输入框（上下排布，框高 44pt 命中目标）。
    private func makeField(
        titleKey: String, placeholderKey: String, text: String,
        keyboardType: UIKeyboardType, textContentType: UITextContentType?,
        isSecure: Bool, changeAction: Selector
    ) -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        titleLabel.text = NSLocalizedString(titleKey, comment: "")
        let field = UITextField()
        // 字段自带读屏标签：标题 label 与输入框无关联时读屏只报占位符。
        field.accessibilityLabel = NSLocalizedString(titleKey, comment: "")
        if isSecure {
            passwordField = field
            let eyeButton = UIButton(type: .system)
            eyeButton.setImage(
                BearyIconImages.image(named: "icon_eye", pointSize: 20),
                for: .normal
            )
            eyeButton.tintColor = BearyColors.gray
            eyeButton.accessibilityLabel = NSLocalizedString(
                "settings.webdav_sync.password_show", comment: ""
            )
            eyeButton.addTarget(
                self, action: #selector(passwordVisibilityTapped(_:)),
                for: .touchUpInside
            )
            eyeButton.frame = CGRect(x: 0, y: 0, width: 44, height: 44)
            field.rightView = eyeButton
            field.rightViewMode = .always
        }
        field.translatesAutoresizingMaskIntoConstraints = false
        field.text = text
        field.isSecureTextEntry = isSecure
        field.heightAnchor.constraint(equalToConstant: 44).isActive = true
        BearyFormField.configure(
            field,
            placeholder: NSLocalizedString(placeholderKey, comment: ""),
            keyboardType: keyboardType,
            autocapitalizationType: .none,
            textContentType: textContentType,
            clearButtonMode: isSecure ? .never : .whileEditing,
            changeTarget: self,
            changeAction: changeAction
        )
        let stack = UIStackView(arrangedSubviews: [titleLabel, field])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        return stack
    }

    private func renderTestButton() {
        let button = BearyButton.sheetPrimary()
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(
            NSLocalizedString(
                testState == .testing ? "settings.webdav_sync.testing" : "settings.webdav_sync.test_button",
                comment: ""
            ),
            for: .normal
        )
        button.addTarget(self, action: #selector(testTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.isEnabled = testState != .testing
        button.alpha = testState == .testing ? 0.4 : 1
        button.heightAnchor.constraint(equalToConstant: button.style.height).isActive = true
        contentStack.addArrangedSubview(button)
    }

    private func renderTestResultRow() {
        let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        label.numberOfLines = 0
        switch testState {
        case .idle, .testing:
            label.text = nil
        case .success:
            label.text = NSLocalizedString("settings.webdav_sync.test_success", comment: "")
        case .failed(let error):
            label.text = testErrorText(error)
        }
        testResultLabel = label
        contentStack.addArrangedSubview(label)
    }

    private func testErrorText(_ error: BearyWebDAVTestError) -> String {
        switch error {
        case .authFailed:
            return NSLocalizedString("settings.webdav_sync.test_auth_failed", comment: "")
        case .notFound:
            return NSLocalizedString("settings.webdav_sync.test_not_found", comment: "")
        case .unreachable:
            return NSLocalizedString("settings.webdav_sync.test_unreachable", comment: "")
        case .serverError:
            return NSLocalizedString("settings.webdav_sync.test_server_error", comment: "")
        }
    }

    private func renderSwitchCard() {
        let (switchRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.webdav_sync.title", comment: ""),
            detail: NSLocalizedString("settings.webdav_sync.switch_detail", comment: ""),
            isOn: BearyWebDAVEnabled.isEnabled,
            target: self,
            action: #selector(switchChanged(_:))
        )
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [switchRow]))
    }

    private func renderStatusCard() {
        let sync = BearyEntrySync.shared
        var rows: [UIView] = []
        let lastText = lastSyncDate.map {
            BearyText.monthDayHourMinuteFormatter.string(from: $0)
        } ?? NSLocalizedString("settings.webdav_sync.never_synced", comment: "")
        let statusRow = makeStatusRow(
            title: NSLocalizedString("settings.webdav_sync.last_sync", comment: ""),
            detail: lastText
        )
        statusDetailLabel = statusRow.detailLabel
        rows.append(statusRow.row)
        if sync.currentSyncState == .failed {
            rows.append(makeFullWidthRow(
                text: BearyLANSyncStatusText.failureHint(failedLegs: sync.currentFailedLegTitles)
            ))
        }
        contentStack.addArrangedSubview(makeGroupCard(
            title: NSLocalizedString("settings.webdav_sync.status_title", comment: ""),
            rows: rows
        ))
    }

    private func renderSyncNowButton() {
        let syncButton = BearyButton.sheetPrimary()
        syncButton.translatesAutoresizingMaskIntoConstraints = false
        syncButton.setTitle(
            NSLocalizedString("settings.webdav_sync.sync_now", comment: ""),
            for: .normal
        )
        syncButton.addTarget(self, action: #selector(syncNowTapped), for: .touchUpInside)
        syncButton.bearyAddPressFeedback()
        // WebDAV 没开时点它会走别的路（iCloud／LAN），不撒谎：直接置灰；
        // 同步中连点只会重复报“开始同步”，同样置灰并说明原因。
        let isSyncing = BearyEntrySync.shared.currentSyncState == .syncing
        let enabled = BearyWebDAVEnabled.isEnabled && !isSyncing
        syncButton.isEnabled = enabled
        syncButton.alpha = enabled ? 1 : 0.4
        syncButton.heightAnchor.constraint(equalToConstant: syncButton.style.height).isActive = true
        syncNowButton = syncButton
        contentStack.addArrangedSubview(syncButton)
        let reasonLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        reasonLabel.numberOfLines = 0
        reasonLabel.text = enabled ? nil : NSLocalizedString(
            isSyncing
                ? "settings.webdav_sync.sync_started"
                : "settings.webdav_sync.sync_now_disabled_hint",
            comment: ""
        )
        reasonLabel.isHidden = enabled
        syncNowReasonLabel = reasonLabel
        contentStack.addArrangedSubview(reasonLabel)
    }

    private func renderDisconnectRow() {
        let button = UIButton(type: .custom)
        button.accessibilityLabel = NSLocalizedString("settings.webdav_sync.disconnect", comment: "")
        button.addTarget(self, action: #selector(disconnectTapped), for: .touchUpInside)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString("settings.webdav_sync.disconnect", comment: ""),
                    detail: nil
                ),
                button: button
            ),
        ]))
    }

    private func renderPrivacyNote() {
        contentStack.addArrangedSubview(makeFullWidthRow(
            text: NSLocalizedString("settings.webdav_sync.privacy_note", comment: "")
        ))
    }

    // MARK: - 行小件（LAN 专页同款字号口径）

    /// 分项行：标题 15 左、说明 14 灰右，多行自撑高。
    private func makeStatusRow(title: String, detail: String) -> (row: UIView, detailLabel: UILabel) {
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let detailLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray)
        detailLabel.text = detail
        detailLabel.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return (row, detailLabel)
    }

    /// 整行文案（限制说明／失败提示／隐私说明这类非键值行）：灰字、多行。
    private func makeFullWidthRow(text: String) -> UIView {
        let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        label.text = text
        label.numberOfLines = 0
        return label
    }

    // MARK: - 动作

    @objc private func providerTapped(_ sender: UIButton) {
        let selected = BearyWebDAVProvider.allCases[sender.tag]
        guard selected != provider else { return }
        let oldDefault = provider.defaultAddress
        provider = selected
        // 地址空着、或还是旧服务商的默认地址时，跟新默认地址走；
        // 用户自己改过的地址不动。
        if address.isEmpty || (oldDefault != nil && address == oldDefault) {
            address = selected.defaultAddress ?? ""
        }
        resetTestState()
        render()
    }

    @objc private func addressChanged(_ sender: UITextField) {
        address = sender.text ?? ""
        resetTestState()
    }

    @objc private func accountChanged(_ sender: UITextField) {
        account = sender.text ?? ""
        resetTestState()
    }

    @objc private func passwordVisibilityTapped(_ sender: UIButton) {
        guard let field = passwordField else { return }
        field.isSecureTextEntry.toggle()
        sender.setImage(
            BearyIconImages.image(
                named: field.isSecureTextEntry ? "icon_eye" : "icon_eye_off",
                pointSize: 20
            ),
            for: .normal
        )
        sender.accessibilityLabel = NSLocalizedString(
            field.isSecureTextEntry
                ? "settings.webdav_sync.password_show"
                : "settings.webdav_sync.password_hide",
            comment: ""
        )
    }

    @objc private func passwordChanged(_ sender: UITextField) {
        password = sender.text ?? ""
        resetTestState()
    }

    /// 配置一改，测试结果即作废（再开开关须重测）；只清结果行文案，
    /// 不整页重刷（输入中重刷会丢焦点）。
    private func resetTestState() {
        guard testState != .idle else { return }
        testState = .idle
        testResultLabel?.text = nil
    }

    @objc private func testTapped() {
        guard testState != .testing else { return }
        let config = currentConfig
        guard config.isAddressValid else {
            testState = .failed(.notFound)
            render()
            return
        }
        guard !config.account.isEmpty, !password.isEmpty else {
            testState = .failed(.authFailed)
            render()
            return
        }
        testState = .testing
        render()
        BearyWebDAVSettings.testConnection(config: config, password: password) { [weak self] result in
            guard let self else { return }
            DispatchQueue.main.async {
                switch result {
                case .success:
                    self.testState = .success
                    // 测通了即把配置与密码落盘（用户直接退出本页也不丢）。
                    BearyWebDAVSettings.save(self.currentConfig)
                    _ = BearyWebDAVKeychainPasswordStore().save(self.password)
                case .failure(let error):
                    self.testState = .failed(error)
                }
                self.render()
            }
        }
    }

    @objc private func switchChanged(_ sender: UISwitch) {
        if sender.isOn {
            // 没测通过不让开（已开着时重进本页不强制重测——开关本来就是开的，
            // switchChanged 只在用户亲手拨动时跑，关→开才进这里）。
            // 只把开关拨回去＋toast 提示，不动 testState（没测过不是测错了，
            // 别把结果行写成“账号或密码不对”误导人）。
            guard testState == .success else {
                sender.isOn = false
                BearyToast.show(
                    in: view,
                    message: NSLocalizedString("settings.webdav_sync.test_first", comment: "")
                )
                return
            }
            BearyConfirmSheet.show(
                from: self,
                title: NSLocalizedString("settings.webdav_sync.enable_title", comment: ""),
                message: NSLocalizedString("settings.webdav_sync.enable_message", comment: ""),
                actions: [
                    BearyConfirmSheet.Action(
                        title: NSLocalizedString("settings.webdav_sync.enable_confirm", comment: ""),
                        style: .default,
                        handler: { [weak self] in self?.applyEnable() }
                    ),
                    BearyConfirmSheet.Action(
                        title: NSLocalizedString("common.cancel", comment: ""),
                        style: .cancel,
                        handler: { sender.isOn = false }
                    ),
                ]
            )
        } else {
            applyDisable()
        }
    }

    private func applyEnable() {
        BearyWebDAVSettings.save(currentConfig)
        _ = BearyWebDAVKeychainPasswordStore().save(password)
        BearyWebDAVEnabled.setEnabled(true)
        BearySyncRouter.invalidateWebDAVRuns()
        BearyEntrySync.shared.kickForCurrentUser()
        render()
    }

    private func applyDisable() {
        BearyWebDAVEnabled.setEnabled(false)
        BearySyncRouter.invalidateWebDAVRuns()
        BearyEntrySync.shared.kickForCurrentUser()
        render()
    }

    @objc private func syncNowTapped() {
        guard BearyWebDAVEnabled.isEnabled,
              BearyEntrySync.shared.currentSyncState != .syncing else { return }
        BearyEntrySync.shared.syncNow()
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.webdav_sync.sync_started", comment: "")
        )
    }

    @objc private func disconnectTapped() {
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("settings.webdav_sync.disconnect_title", comment: ""),
            message: NSLocalizedString("settings.webdav_sync.disconnect_message", comment: ""),
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("settings.webdav_sync.disconnect", comment: ""),
                    style: .destructive,
                    handler: { [weak self] in self?.applyDisconnect() }
                ),
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    style: .cancel
                ),
            ]
        )
    }

    private func applyDisconnect() {
        BearyWebDAVSettings.clearAll()
        BearyWebDAVEnabled.setEnabled(false)
        BearySyncRouter.invalidateWebDAVRuns()
        BearyEntrySync.shared.kickForCurrentUser()
        provider = .jianguoyun
        address = BearyWebDAVProvider.jianguoyun.defaultAddress ?? ""
        account = ""
        password = ""
        testState = .idle
        render()
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.webdav_sync.disconnected", comment: "")
        )
    }
}
