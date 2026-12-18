import UIKit

// ===== WebDAV 同步设置专页（层层递进，Li 2026-12-14 定）=====
// 设置 → 存储与数据 → WebDAV 同步。页面只显示当前一步：
// ① 未选服务商：只有一行，点开底部选择框选服务商；
// ② 选完展开填账号卡（自定义才有服务器地址行），右下小胶囊
//    「测试连接」，填完才亮，失败原地报错可改了重测；
// ③ 测试通过才出现同步卡（开启同步开关／上次同步／立即同步／
//    断开连接）。已配好后进页直接显示③，点服务商行可更换重走②；
//    开关关着时拨开会先自动测一遍，通过才弹开启确认。
// 只显示日记同步状态：草稿/日记本/设置同步还没落地，不建死行。
// 密码只存钥匙串（进页时读出来填进密码框，掩码显示；内存里不留痕——
// 本页关掉即释放）。游客也能用（同步不要求登录 beary）。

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

    /// 本机已有落盘配置（测通保存过）；有则进页直接进同步卡。
    private var hasSavedConfig = false
    /// 用户在本页亲手选过服务商（未选且无落盘配置时只显示第一步）。
    private var providerChosen = false
    /// 从同步卡点「更换」回到填账号步（取消可退回同步卡）。
    private var editingConfig = false
    /// 开关拨开时自动测试，测通后接着弹开启确认。
    private var pendingEnableAfterTest = false

    private enum TestState: Equatable {
        case idle
        case testing
        case success
        case failed(BearyWebDAVTestError)
    }

    private var testState: TestState = .idle
    private var lastSyncDate: Date?

    private enum Step {
        case pickProvider
        case fillAccount
        case connected
    }

    private var step: Step {
        if editingConfig { return .fillAccount }
        if testState == .success || hasSavedConfig { return .connected }
        return providerChosen ? .fillAccount : .pickProvider
    }

    /// 测试结果行与测试钮（render 后重指；字段一改即原地刷新，
    /// 不整页重刷——重刷会丢输入框焦点）。
    private weak var testResultLabel: UILabel?
    private weak var testButton: BearyButton?

    /// 状态行与立即同步行的原地刷新引用：同步状态回包只换文案与
    /// 可用态，不全量重建打断正在输入的字段（丢焦点）。
    private weak var statusDetailLabel: UILabel?
    private weak var syncNowRow: UIView?
    private weak var syncNowDetailLabel: UILabel?
    private weak var passwordField: UITextField?

    override func viewDidLoad() {
        super.viewDidLoad()
        if let saved = BearyWebDAVSettings.load() {
            provider = saved.provider
            address = saved.address
            account = saved.account
            hasSavedConfig = true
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
        if let row = syncNowRow {
            let isSyncing = BearyEntrySync.shared.currentSyncState == .syncing
            let enabled = BearyWebDAVEnabled.isEnabled && !isSyncing
            row.alpha = enabled ? 1 : BearyButton.disabledAlpha
            row.isUserInteractionEnabled = enabled
            syncNowDetailLabel?.text = isSyncing
                ? NSLocalizedString("settings.webdav_sync.sync_started", comment: "")
                : nil
        }
    }

    @objc private func webdavSwitchChangedElsewhere() {
        // 填账号步没有开关可刷新，整页重建只会丢输入焦点；其余步重画。
        guard step != .fillAccount else { return }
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

    /// 账号掩码（同步卡摘要行）：首字 + *** + 域名，非邮箱只留首字。
    private var maskedAccount: String {
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return trimmed }
        if let atIndex = trimmed.firstIndex(of: "@") {
            return "\(first)***\(trimmed[atIndex...])"
        }
        return "\(first)***"
    }

    // MARK: - 渲染（按步全量重建，数据用量页同款）

    private func render() {
        guard isViewLoaded else { return }
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        switch step {
        case .pickProvider:
            renderPickProviderCard()
        case .fillAccount:
            renderAccountCard()
            if editingConfig {
                renderCancelEditRow()
            } else if hasSavedConfig {
                renderDisconnectCard()
            }
            renderPrivacyNote()
        case .connected:
            renderConnectedCard()
            renderPrivacyNote()
        }
    }

    // MARK: 第一步：选服务商

    private func renderPickProviderCard() {
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString("settings.webdav_sync.provider_title", comment: ""),
                    detail: NSLocalizedString("settings.webdav_sync.provider_not_selected", comment: "")
                ),
                accessibilityLabel: NSLocalizedString("settings.webdav_sync.provider_title", comment: ""),
                accessibilityValue: NSLocalizedString("settings.webdav_sync.provider_not_selected", comment: ""),
                target: self, action: #selector(providerRowTapped)
            ),
        ]))
    }

    /// 服务商选择框：底部弹窗逐家列，当前家挂勾；选完原地展开下一步。
    @objc private func providerRowTapped() {
        guard testState != .testing else { return }
        var actions: [BearyConfirmSheet.Action] = BearyWebDAVProvider.allCases.map { option in
            BearyConfirmSheet.Action(
                title: NSLocalizedString(option.nameKey, comment: ""),
                handler: { [weak self] in self?.selectProvider(option) },
                isSelected: (providerChosen || hasSavedConfig) && option == provider
            )
        }
        actions.append(BearyConfirmSheet.Action(
            title: NSLocalizedString("common.cancel", comment: ""),
            style: .cancel
        ))
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("settings.webdav_sync.provider_title", comment: ""),
            message: nil,
            actions: actions
        )
    }

    private func selectProvider(_ selected: BearyWebDAVProvider) {
        if selected != provider {
            let oldDefault = provider.defaultAddress
            provider = selected
            // 地址空着、或还是旧服务商的默认地址时，跟新默认地址走；
            // 用户自己改过的地址不动。
            if address.isEmpty || (oldDefault != nil && address == oldDefault) {
                address = selected.defaultAddress ?? ""
            }
            testState = .idle
        }
        providerChosen = true
        render()
    }

    // MARK: 第二步：填账号 + 测试连接

    private func renderAccountCard() {
        var rows: [UIView] = [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString(provider.nameKey, comment: ""),
                    detail: NSLocalizedString("settings.webdav_sync.provider_change", comment: "")
                ),
                accessibilityLabel: NSLocalizedString(provider.nameKey, comment: ""),
                accessibilityValue: NSLocalizedString("settings.webdav_sync.provider_change", comment: ""),
                target: self, action: #selector(providerRowTapped)
            ),
        ]
        if let noteKey = provider.limitNoteKey {
            rows.append(BearySettingsUI.makeFullWidthRow(text: NSLocalizedString(noteKey, comment: "")))
        }
        // 预置服务商地址已定，不占一行；自定义才让用户填。
        // （预置家改过地址的存量配置仍按 address 原值测与存，不被覆盖。）
        if provider == .custom {
            rows.append(makeField(
                titleKey: "settings.webdav_sync.address_title",
                placeholderKey: "settings.webdav_sync.address_placeholder",
                text: address,
                keyboardType: .URL,
                textContentType: .URL,
                isSecure: false,
                changeAction: #selector(addressChanged(_:))
            ))
        }
        rows.append(makeField(
            titleKey: "settings.webdav_sync.account_title",
            placeholderKey: "settings.webdav_sync.account_placeholder",
            text: account,
            keyboardType: .emailAddress,
            textContentType: .username,
            isSecure: false,
            changeAction: #selector(accountChanged(_:))
        ))
        rows.append(makeField(
            titleKey: "settings.webdav_sync.password_title",
            placeholderKey: "settings.webdav_sync.password_placeholder",
            text: password,
            keyboardType: .default,
            textContentType: .password,
            isSecure: true,
            changeAction: #selector(passwordChanged(_:))
        ))
        rows.append(BearySettingsUI.makeFullWidthRow(text: NSLocalizedString("settings.webdav_sync.password_hint", comment: "")))
        rows.append(renderTestRow())
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    /// 测试行：左错误文案、右小胶囊钮（不再整宽大钮）。
    private func renderTestRow() -> UIView {
        let resultLabel = makeLabel(
            font: BearyDynamicType.secondaryFont(),
            color: BearyColors.destructiveText,
            lines: 0
        )
        if case .failed(let error) = testState {
            resultLabel.text = testErrorText(error)
        }
        testResultLabel = resultLabel

        let button = BearyButton(style: .secondaryOutline(.compact))
        button.translatesAutoresizingMaskIntoConstraints = false
        let titleKey: String
        switch testState {
        case .testing:
            titleKey = "settings.webdav_sync.testing"
        case .failed:
            titleKey = "settings.webdav_sync.test_retry"
        case .idle, .success:
            titleKey = "settings.webdav_sync.test_button"
        }
        button.setTitle(NSLocalizedString(titleKey, comment: ""), for: .normal)
        button.addTarget(self, action: #selector(testTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: button.style.height).isActive = true
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        testButton = button
        refreshTestButtonEnabled()

        let stack = UIStackView(arrangedSubviews: [resultLabel, button])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = BearySpace.md
        return stack
    }

    /// 填完才亮：地址（自定义）／账号／密码任一为空、或测试中，置灰。
    private func refreshTestButtonEnabled() {
        guard let button = testButton else { return }
        let filled = !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && (provider != .custom || !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        button.setEnabledVisual(filled && testState != .testing)
    }

    /// 一行输入：标题＋输入框（上下排布；框走共享 BearyInputContainer：
    /// surface2 底、通用最小高 48、聚焦阴影，与通用输入框同口径）。
    private func makeField(
        titleKey: String, placeholderKey: String, text: String,
        keyboardType: UIKeyboardType, textContentType: UITextContentType?,
        isSecure: Bool, changeAction: Selector
    ) -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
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
        // 测试中锁定表单，免得测的是旧值、存的是新值。
        field.isEnabled = testState != .testing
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
        let fieldContainer = BearyInputContainer(content: field, fixedHeight: BearyInputMetrics.standardHeight)
        let stack = UIStackView(arrangedSubviews: [titleLabel, fieldContainer])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        return stack
    }

    private func testErrorText(_ error: BearyWebDAVTestError) -> String {
        switch error {
        case .invalidAddress:
            return NSLocalizedString("settings.webdav_sync.test_invalid_address", comment: "")
        case .emptyAccount:
            return NSLocalizedString("settings.webdav_sync.test_empty_account", comment: "")
        case .emptyPassword:
            return NSLocalizedString("settings.webdav_sync.test_empty_password", comment: "")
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

    private func renderCancelEditRow() {
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString("common.cancel", comment: ""),
                    detail: nil
                ),
                accessibilityLabel: NSLocalizedString("common.cancel", comment: ""),
                target: self, action: #selector(cancelEditTapped)
            ),
        ]))
    }

    @objc private func cancelEditTapped() {
        // 退回同步卡，表单改动丢弃、恢复落盘配置。
        if let saved = BearyWebDAVSettings.load() {
            provider = saved.provider
            address = saved.address
            account = saved.account
        }
        password = BearyWebDAVKeychainPasswordStore().load() ?? ""
        editingConfig = false
        testState = .idle
        render()
    }

    // MARK: 第三步：同步卡（测试通过后才出现）

    private func renderConnectedCard() {
        var rows: [UIView] = [
            bearySettingsTappableRow(
                content: bearySettingsNavContent(
                    title: NSLocalizedString(provider.nameKey, comment: ""),
                    detail: NSLocalizedString("settings.webdav_sync.test_success", comment: "")
                ),
                accessibilityLabel: NSLocalizedString(provider.nameKey, comment: ""),
                accessibilityValue: NSLocalizedString("settings.webdav_sync.provider_change", comment: ""),
                target: self, action: #selector(editConfigTapped)
            ),
        ]
        let accountRow = BearySettingsUI.makeStatusRow(
            title: NSLocalizedString("settings.webdav_sync.account_title", comment: ""),
            detail: maskedAccount
        )
        rows.append(accountRow.row)

        let (switchRow, _) = bearySettingsSwitchContent(
            title: NSLocalizedString("settings.webdav_sync.enable_sync", comment: ""),
            detail: NSLocalizedString("settings.webdav_sync.switch_detail", comment: ""),
            isOn: BearyWebDAVEnabled.isEnabled,
            target: self,
            action: #selector(switchChanged(_:))
        )
        rows.append(switchRow)

        let lastText = lastSyncDate.map {
            BearyText.monthDayHourMinuteFormatter.string(from: $0)
        } ?? NSLocalizedString("settings.webdav_sync.never_synced", comment: "")
        let statusRow = BearySettingsUI.makeStatusRow(
            title: NSLocalizedString("settings.webdav_sync.last_sync", comment: ""),
            detail: lastText
        )
        statusDetailLabel = statusRow.detailLabel
        rows.append(statusRow.row)

        rows.append(renderSyncNowRow())

        let sync = BearyEntrySync.shared
        // 700 预警行：某目录原始资源数接近坚果云 750 上限时才出现
        // （标记由 BearyWebDAVSync.notePropfindCount 落盘）。
        let warningAccountId = SessionManager.shared.currentUser?.id ?? -1
        if UserDefaults.standard.string(
            forKey: BearyWebDAVSync.propfindWarningKeyPrefix + String(warningAccountId)) != nil {
            rows.append(BearySettingsUI.makeFullWidthRow(
                text: NSLocalizedString("settings.webdav_sync.folder_near_limit", comment: "")
            ))
        }
        if sync.currentSyncState == .failed {
            rows.append(BearySettingsUI.makeFullWidthRow(
                text: BearyLANSyncStatusText.failureHint(failedLegs: sync.currentFailedLegTitles)
            ))
        }
        rows.append(renderDisconnectRow())
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        refreshStatusInPlace()
    }

    /// 立即同步是卡内一行，不再整宽大钮；开关关着或同步中整行置灰不可点。
    private func renderSyncNowRow() -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.text = NSLocalizedString("settings.webdav_sync.sync_now", comment: "")
        let detailLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        syncNowDetailLabel = detailLabel
        let content = UIStackView(arrangedSubviews: [
            titleLabel, bearySettingsRowSpacer(), detailLabel, bearySettingsRowChevron(),
        ])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = BearySpace.sm
        let row = bearySettingsTappableRow(
            content: content,
            accessibilityLabel: NSLocalizedString("settings.webdav_sync.sync_now", comment: ""),
            target: self, action: #selector(syncNowTapped)
        )
        syncNowRow = row
        return row
    }

    private func renderDisconnectRow() -> UIView {
        let titleLabel = makeLabel(
            font: BearyDynamicType.secondaryFont(),
            color: BearyColors.destructiveText
        )
        titleLabel.text = NSLocalizedString("settings.webdav_sync.disconnect", comment: "")
        return bearySettingsTappableRow(
            content: titleLabel,
            accessibilityLabel: NSLocalizedString("settings.webdav_sync.disconnect", comment: ""),
            target: self, action: #selector(disconnectTapped)
        )
    }

    private func renderDisconnectCard() {
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [renderDisconnectRow()]))
    }

    private func renderPrivacyNote() {
        contentStack.addArrangedSubview(BearySettingsUI.makeFullWidthRow(
            text: NSLocalizedString("settings.webdav_sync.privacy_note", comment: "")
        ))
    }

    @objc private func editConfigTapped() {
        guard testState != .testing else { return }
        editingConfig = true
        providerChosen = true
        testState = .idle
        render()
    }

    // MARK: - 动作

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

    /// 配置一改，测试结果即作废；只清结果行文案、刷新测试钮可用态，
    /// 不整页重刷（输入中重刷会丢焦点）。
    private func resetTestState() {
        if testState != .idle && testState != .testing {
            testState = .idle
            testResultLabel?.text = nil
        }
        refreshTestButtonEnabled()
    }

    @objc private func testTapped() {
        guard testState != .testing else { return }
        let config = currentConfig
        let testedPassword = password
        let validationError: BearyWebDAVTestError?
        if !config.isAddressValid {
            validationError = .invalidAddress
        } else if config.account.isEmpty {
            validationError = .emptyAccount
        } else if testedPassword.isEmpty {
            validationError = .emptyPassword
        } else {
            validationError = nil
        }
        if let validationError {
            testState = .failed(validationError)
            if pendingEnableAfterTest {
                // 开关拨开触发的自动测试没过：展开表单让用户改。
                pendingEnableAfterTest = false
                editingConfig = true
                providerChosen = true
            }
            render()
            return
        }
        testState = .testing
        render()
        BearyWebDAVSettings.testConnection(config: config, password: testedPassword) { [weak self] result in
            guard let self else { return }
            DispatchQueue.main.async {
                // 测试途中配置被改过（表单已锁定，防御性核对）：结果作废。
                guard self.currentConfig == config, self.password == testedPassword else {
                    self.testState = .idle
                    self.pendingEnableAfterTest = false
                    self.render()
                    return
                }
                switch result {
                case .success:
                    self.testState = .success
                    // 测通了即把配置与密码落盘（用户直接退出本页也不丢）；
                    // 已开着同步时换了配置，让新配置立刻接管。
                    BearyWebDAVSettings.save(config)
                    _ = BearyWebDAVKeychainPasswordStore().save(testedPassword)
                    self.hasSavedConfig = true
                    self.editingConfig = false
                    if BearyWebDAVEnabled.isEnabled {
                        BearySyncRouter.invalidateWebDAVRuns()
                        BearyEntrySync.shared.kickForCurrentUser()
                    }
                    self.render()
                    if self.pendingEnableAfterTest {
                        self.pendingEnableAfterTest = false
                        self.showEnableConfirm()
                    }
                case .failure(let error):
                    self.testState = .failed(error)
                    if self.pendingEnableAfterTest {
                        self.pendingEnableAfterTest = false
                        self.editingConfig = true
                        self.providerChosen = true
                    }
                    self.render()
                }
            }
        }
    }

    @objc private func switchChanged(_ sender: UISwitch) {
        if sender.isOn {
            // 本页测通过才直接确认；已配好重进页没测过时先自动测一遍，
            // 通过再弹确认，失败展开表单报错——不让开关拨了没反应。
            if testState == .success {
                showEnableConfirm()
            } else {
                sender.setOn(false, animated: BearyMotion.animated(true))
                pendingEnableAfterTest = true
                testTapped()
            }
        } else {
            applyDisable()
        }
    }

    private func showEnableConfirm() {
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
                    handler: { [weak self] in self?.render() }
                ),
            ]
        )
    }

    private func applyEnable() {
        BearyWebDAVSettings.save(currentConfig)
        _ = BearyWebDAVKeychainPasswordStore().save(password)
        hasSavedConfig = true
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
        hasSavedConfig = false
        providerChosen = false
        editingConfig = false
        pendingEnableAfterTest = false
        testState = .idle
        render()
        BearyToast.show(
            in: view,
            message: NSLocalizedString("settings.webdav_sync.disconnected", comment: "")
        )
    }
}
