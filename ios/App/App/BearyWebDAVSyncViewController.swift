import UIKit

// ===== WebDAV 同步设置专页（层层递进，Li 2026-12-14 定）=====
// 设置 → 存储与数据 → WebDAV 同步。页面只显示当前一步：
// ① 未选服务商：只有一行，点开底部选择框选服务商；
// ② 选完展开填账号卡（自定义才有服务器地址行），卡底整宽钮
//    三态（Li 2026-12-19 轻版定）：「测试连接」->「正在测试…」
//    -> 测通橙色「保存并开始同步」，失败「重新测试」；结果一行
//    测完才出现（绿勾「能同步」／红叹号「卡在X：原因」，地址／
//    登录／目录／写入分开），改任一字段结果消失、钮回测试连接。
//    测试含写入探针（临时文件写／读回／自动删除，不含日记），
//    卡下小字明说。测通不自动落盘，点保存钮才落盘并开同步。
// ③ 保存后出现同步卡（开启同步开关／上次同步／立即同步／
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
        // 测通仍停在填账号卡（结果行＋保存钮），保存后才进同步卡：
        // 保存／取消编辑时 providerChosen 与 editingConfig 一并清掉。
        if editingConfig || providerChosen { return .fillAccount }
        if hasSavedConfig { return .connected }
        return .pickProvider
    }

    /// 测试结果行与卡底钮（render 后重指；字段一改即原地刷新，
    /// 不整页重刷——重刷会丢输入框焦点）。
    private weak var testResultRow: UIView?
    private weak var testResultIcon: UIImageView?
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
            renderTestNote()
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
        rows.append(renderTestArea())
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    /// 卡底测试区：结果一行（测完才出现）＋整宽钮三态。
    /// 图标走官方资产 icon_check_circle／icon_alert_circle，
    /// template 染色，不自画。
    private func renderTestArea() -> UIView {
        let icon = UIImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
        ])
        testResultIcon = icon
        let resultLabel = makeLabel(
            font: BearyDynamicType.secondarySemiboldFont(),
            color: BearyColors.deepGreenText,
            lines: 0
        )
        testResultLabel = resultLabel
        let resultRow = UIStackView(arrangedSubviews: [icon, resultLabel])
        resultRow.translatesAutoresizingMaskIntoConstraints = false
        resultRow.axis = .horizontal
        resultRow.alignment = .center
        resultRow.spacing = BearySpace.sm
        testResultRow = resultRow

        let button = BearyButton(style: .primaryPill(.ink), minimumHeight: 52)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.addTarget(self, action: #selector(testAreaButtonTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        testButton = button

        let stack = UIStackView(arrangedSubviews: [resultRow, button])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = BearySpace.lg
        refreshTestAreaInPlace()
        return stack
    }

    /// 按 testState 原地刷新结果行与卡底钮（render 与字段改动共用，
    /// 不整页重刷丢焦点）：未测／测试中结果行藏起；测通绿勾
    /// 「能同步」＋橙钮「保存并开始同步」；失败红叹号
    /// 「卡在X：原因」＋钮「重新测试」。
    private func refreshTestAreaInPlace() {
        switch testState {
        case .idle, .testing:
            testResultRow?.isHidden = true
        case .success:
            testResultRow?.isHidden = false
            testResultIcon?.image = BearyIconImages.image(named: "icon_check_circle", pointSize: 20)
            testResultIcon?.tintColor = BearyColors.deepGreenText
            testResultLabel?.textColor = BearyColors.deepGreenText
            testResultLabel?.text = NSLocalizedString("settings.webdav_sync.test_can_sync", comment: "")
        case .failed(let error):
            testResultRow?.isHidden = false
            testResultIcon?.image = BearyIconImages.image(named: "icon_alert_circle", pointSize: 20)
            testResultIcon?.tintColor = BearyColors.destructiveText
            testResultLabel?.textColor = BearyColors.destructiveText
            testResultLabel?.text = testErrorText(error)
        }
        guard let button = testButton else { return }
        let titleKey: String
        switch testState {
        case .testing:
            titleKey = "settings.webdav_sync.testing"
        case .success:
            titleKey = "settings.webdav_sync.save_and_sync"
        case .failed:
            titleKey = "settings.webdav_sync.test_retry"
        case .idle:
            titleKey = "settings.webdav_sync.test_button"
        }
        button.setTitle(NSLocalizedString(titleKey, comment: ""), for: .normal)
        if testState == .success {
            button.backgroundColor = BearyColors.orange
            button.setTitleColor(BearyColors.onBrand, for: .normal)
            button.tintColor = BearyColors.onBrand
        } else {
            button.backgroundColor = BearyColors.surface2
            button.setTitleColor(BearyColors.ink, for: .normal)
            button.tintColor = BearyColors.ink
        }
        refreshTestButtonEnabled()
    }

    /// 填完才亮：地址（自定义）／账号／密码任一为空、或测试中，置灰；
    /// 测通后的保存钮恒亮（字段一改状态即复位，不会带着旧结果保存）。
    private func refreshTestButtonEnabled() {
        guard let button = testButton else { return }
        if testState == .success {
            button.setEnabledVisual(true)
            return
        }
        let filled = !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && (provider != .custom || !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        button.setEnabledVisual(filled && testState != .testing)
    }

    /// 卡下小字：测试只写一个临时文件，测完自动删除，不上传日记。
    private func renderTestNote() {
        contentStack.addArrangedSubview(BearySettingsUI.makeFullWidthRow(
            text: NSLocalizedString("settings.webdav_sync.test_note", comment: "")
        ))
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

    /// 结果行失败文案：「卡在X：大白话原因」，阶段与原因分开取词。
    private func testErrorText(_ error: BearyWebDAVTestError) -> String {
        let stage: BearyWebDAVTestStage
        let reasonKey: String
        switch error {
        case .invalidAddress:
            stage = .address
            reasonKey = "settings.webdav_sync.test_reason_invalid_address"
        case .emptyAccount:
            stage = .login
            reasonKey = "settings.webdav_sync.test_reason_empty_account"
        case .emptyPassword:
            stage = .login
            reasonKey = "settings.webdav_sync.test_reason_empty_password"
        case .authFailed(let failedStage):
            stage = failedStage
            reasonKey = failedStage == .login
                ? "settings.webdav_sync.test_reason_auth_failed"
                : "settings.webdav_sync.test_reason_no_permission"
        case .notFound(let failedStage):
            stage = failedStage
            switch failedStage {
            case .address, .login:
                reasonKey = "settings.webdav_sync.test_reason_not_found_address"
            case .directory:
                reasonKey = "settings.webdav_sync.test_reason_not_found_directory"
            case .write:
                reasonKey = "settings.webdav_sync.test_reason_not_found_write"
            }
        case .unreachable(let failedStage):
            stage = failedStage
            reasonKey = "settings.webdav_sync.test_reason_unreachable"
        case .serverError(let failedStage, _):
            stage = failedStage
            reasonKey = "settings.webdav_sync.test_reason_server_error"
        case .readBackMismatch:
            stage = .write
            reasonKey = "settings.webdav_sync.test_reason_read_back"
        }
        let stageKey: String
        switch stage {
        case .address:
            stageKey = "settings.webdav_sync.test_stage_address"
        case .login:
            stageKey = "settings.webdav_sync.test_stage_login"
        case .directory:
            stageKey = "settings.webdav_sync.test_stage_directory"
        case .write:
            stageKey = "settings.webdav_sync.test_stage_write"
        }
        return String(
            format: NSLocalizedString("settings.webdav_sync.test_failed_format", comment: ""),
            NSLocalizedString(stageKey, comment: ""),
            NSLocalizedString(reasonKey, comment: "")
        )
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
        providerChosen = false
        testState = .idle
        render()
    }

    // MARK: 第三步：同步卡（保存后才出现）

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

    /// 配置一改，测试结果即作废：结果行消失、钮回「测试连接」；
    /// 原地刷新，不整页重刷（输入中重刷会丢焦点）。
    private func resetTestState() {
        if testState != .idle && testState != .testing {
            testState = .idle
        }
        refreshTestAreaInPlace()
    }

    /// 卡底钮：测通时是「保存并开始同步」，其余状态是测试。
    @objc private func testAreaButtonTapped() {
        if testState == .success {
            saveAndStartSync()
        } else {
            testTapped()
        }
    }

    /// 保存并开始同步：配置与密码落盘、开关打开（已开着则换新
    /// 配置接管）、立刻踢一轮同步，进同步卡。
    private func saveAndStartSync() {
        guard testState == .success else { return }
        BearyWebDAVSettings.save(currentConfig)
        _ = BearyWebDAVKeychainPasswordStore().save(password)
        hasSavedConfig = true
        editingConfig = false
        providerChosen = false
        if !BearyWebDAVEnabled.isEnabled {
            BearyWebDAVEnabled.setEnabled(true)
        }
        BearySyncRouter.invalidateWebDAVRuns()
        BearyEntrySync.shared.kickForCurrentUser()
        render()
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
                    // 测通停在填账号卡：结果行「能同步」＋橙钮
                    // 「保存并开始同步」，点了才落盘（轻版定，
                    // 不再测通即自动保存跳同步卡）。
                    self.testState = .success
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
