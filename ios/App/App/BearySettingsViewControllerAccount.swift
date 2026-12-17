import UIKit

// O-2 拆分：账号卡＋账号操作区＋版本脚部（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 账号卡（单账号，2026-12-07 多账号切换去掉）

    /// 账号真变广播到达时补刷账号卡（见 viewDidLoad 的注释）。
    /// 第七轮审计 02：同账号的广播（/me 静默刷新成功、编辑资料改名改
    /// 头像）不动展示；登录／退出时屏上若还挂着旧号的 Plus／设备数据，
    /// 立即清掉，不等新请求返回。只清展示，不 bump 附属加载代次——
    /// 见 auxDataAccountId 注释，旧在途请求由回包三重门拦。
    @objc func handleUserChanged() {
        let currentAccountId = SessionManager.shared.currentUser?.id
        if let displayed = auxDataAccountId, displayed != currentAccountId {
            plusDetail = nil
            plusDetailFetchedAt = nil
            plusDetailFetchedAccountId = nil
            auxDataAccountId = nil
            plusEntryLabel.text = "–"
            plusEntryRowButton?.accessibilityValue = plusEntryLabel.text
            accountSessions = []
            sessionsLoadFailed = false
            // 设备计数文案初始即空（未拉到时子页不渲染该行），清展示时
            // 回空，不置"–"（子页会把 countText 原样当标题渲染）。
            deviceCountLabel.text = nil
        }
        refreshAccountCard()
        // 账号变化后旧号的上次同步时间失效：清缓存再刷行，行尾先只显状态，
        // 上次时间按当前账号异步重读（lastCombinedSyncDate 按当前账号读盘）。
        syncStatusLastSyncDate = nil
        refreshSyncStatusRow()
    }

    /// 重建账号与隐私组首行：登录态账号行点进编辑资料；游客只显
    /// 登录引导行。MCP 行、账号更多折叠、退出登录随登录态显隐（游客藏）。
    func refreshAccountCard() {
        for subview in accountRowsStack.arrangedSubviews {
            accountRowsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        let user = SessionManager.shared.currentUser ?? meUser
        let isLoggedIn = user?.id != nil
        if let mcpRowWrapper { setSettingsWrapHidden(mcpRowWrapper, !isLoggedIn) }
        if let mcpRowSeparator { setSettingsWrapHidden(mcpRowSeparator, !isLoggedIn) }
        if let accountDisclosureCard { setSettingsWrapHidden(accountDisclosureCard, !isLoggedIn) }
        setSettingsWrapHidden(accountActionWrap, !isLoggedIn)
        if let handle = user?.handle, !handle.isEmpty {
            uidFooterLabel.text = String(format: NSLocalizedString("settings.uid_format", comment: ""), handle)
            uidFooterLabel.isHidden = false
        } else {
            uidFooterLabel.text = nil
            uidFooterLabel.isHidden = true
        }
        if let user = user, user.id != nil {
            let content = UIStackView(arrangedSubviews: [makeAccountCardRow(user: user), makeRowSpacer(), makeRowChevron()])
            content.translatesAutoresizingMaskIntoConstraints = false
            content.axis = .horizontal
            content.spacing = BearySpace.md
            content.alignment = .center
            let button = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("editprofile.title", comment: ""), target: self, action: #selector(editProfileTapped))
            accountRowsStack.addArrangedSubview(makeSettingsTappableRow(content: content, button: button))
            return
        }
        let loginContent = makeRow(title: NSLocalizedString("common.login_action", comment: ""), detailLabel: nil, iconName: "icon_user", showChevron: true)
        let loginButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("common.login_action", comment: ""), target: self, action: #selector(loginButtonTapped))
        accountRowsStack.addArrangedSubview(makeSettingsTappableRow(content: loginContent, button: loginButton))
    }

    /// 账号行内容：头像＋名字＋打码邮箱（@handle · a***@x.com，
    /// 无 handle 时只显邮箱）；整行可点进编辑资料（见 refreshAccountCard）。
    func makeAccountCardRow(user: MeUser) -> UIView {
        let avatarContainer = UIView()
        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.backgroundColor = BearyColors.surface2
        avatarContainer.layer.cornerRadius = 18 // beary-lint: allow
        avatarContainer.clipsToBounds = true
        let avatarImageView = UIImageView()
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        let avatarInitialLabel = UILabel()
        avatarInitialLabel.translatesAutoresizingMaskIntoConstraints = false
        avatarInitialLabel.font = BearyDynamicType.smallActionFont()
        avatarInitialLabel.adjustsFontForContentSizeCategory = true
        avatarInitialLabel.textColor = BearyColors.ink
        avatarInitialLabel.textAlignment = .center
        let title = user.displayName ?? user.email ?? "ID \(user.id ?? 0)"
        avatarInitialLabel.text = String(title.prefix(1))
        avatarContainer.addSubview(avatarImageView)
        avatarContainer.addSubview(avatarInitialLabel)
        NSLayoutConstraint.activate([
            avatarContainer.widthAnchor.constraint(equalToConstant: 36),
            avatarContainer.heightAnchor.constraint(equalToConstant: 36),
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
        ])
        if let url = BearyAvatarLocal.ownAvatarURL(serverPath: user.avatar, accountId: user.id) {
            // 有头像 URL 时先藏首字母（图到了只显图）；bearySetImage 无成功
            // 回调，加载失败时靠 onFailure 把字母放回来继续兜底。
            avatarInitialLabel.isHidden = true
            avatarImageView.bearySetImage(url: url, onFailure: { [weak avatarInitialLabel] _ in
                avatarInitialLabel?.isHidden = false
            })
        }
        let nameLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        nameLabel.text = title
        let detailText = BearyAccountVault.maskedEmail(user.email) // UID 挪页底，账号行只显邮箱
        let detailLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        detailLabel.text = detailText
        let textStack = UIStackView(arrangedSubviews: [nameLabel, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 2 // beary-lint: allow
        textStack.translatesAutoresizingMaskIntoConstraints = false
        let rowContent = UIStackView(arrangedSubviews: [avatarContainer, textStack])
        rowContent.axis = .horizontal
        rowContent.spacing = BearySpace.md
        rowContent.alignment = .center
        rowContent.translatesAutoresizingMaskIntoConstraints = false
        let rowView = UIView()
        rowView.translatesAutoresizingMaskIntoConstraints = false
        rowView.addSubview(rowContent)
        NSLayoutConstraint.activate([
            rowContent.topAnchor.constraint(equalTo: rowView.topAnchor),
            rowContent.leadingAnchor.constraint(equalTo: rowView.leadingAnchor),
            rowContent.trailingAnchor.constraint(equalTo: rowView.trailingAnchor),
            rowContent.bottomAnchor.constraint(equalTo: rowView.bottomAnchor),
        ])
        return rowView
    }

    /// 账号更多折叠（导出数据／注销，挂账号与隐私组下）＋退出登录
    /// 独立块（帮助与反馈组下、页脚上方，预览口径）。账号行与编辑
    /// 资料入口已并入账号与隐私组首行，不再单独成卡。
    func buildAccountActionSection() {
        accountActionWrap.translatesAutoresizingMaskIntoConstraints = false
        accountActionWrap.isHidden = true
        logoutStandaloneButton.translatesAutoresizingMaskIntoConstraints = false
        logoutStandaloneButton.setTitle(NSLocalizedString("settings.logout_confirm_title", comment: ""), for: .normal)
        logoutStandaloneButton.addTarget(self, action: #selector(logoutButtonTapped), for: .touchUpInside)
        deleteRowButton.translatesAutoresizingMaskIntoConstraints = false
        deleteRowButton.setTitle(NSLocalizedString("settings.account.delete_account", comment: ""), for: .normal)
        deleteRowButton.setTitleColor(BearyColors.gray, for: .normal)
        deleteRowButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        deleteRowButton.titleLabel?.adjustsFontForContentSizeCategory = true
        deleteRowButton.addTarget(self, action: #selector(deleteButtonTapped), for: .touchUpInside)
        // 退出登录独立块（2026-11-29 Li 定：移出账号卡，放账号更多下方；
        // 位置约束见本函数末尾，按钮样式与宽度不动）。
        let logoutRow = UIView()
        logoutRow.translatesAutoresizingMaskIntoConstraints = false
        logoutRow.addSubview(logoutStandaloneButton)
        accountActionWrap.addSubview(logoutRow)
        NSLayoutConstraint.activate([
            logoutStandaloneButton.topAnchor.constraint(equalTo: logoutRow.topAnchor),
            logoutStandaloneButton.centerXAnchor.constraint(equalTo: logoutRow.centerXAnchor),
            logoutStandaloneButton.widthAnchor.constraint(equalToConstant: 220),
            logoutStandaloneButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyButtonStyle.secondaryOutline(.regular).height),
            logoutStandaloneButton.bottomAnchor.constraint(equalTo: logoutRow.bottomAnchor),
        ])
        let deleteRow = UIView()
        deleteRow.translatesAutoresizingMaskIntoConstraints = false
        deleteRow.addSubview(deleteRowButton)
        // 审计 E2 第 23 项：忙碌图标挂在注销行内、原入口右侧（不改标题、不新增弹窗）。
        deleteRow.addSubview(deleteSpinner)
        deleteRow.bearyAddRowPressFeedback()
        NSLayoutConstraint.activate([
            deleteRowButton.topAnchor.constraint(equalTo: deleteRow.topAnchor),
            deleteRowButton.centerXAnchor.constraint(equalTo: deleteRow.centerXAnchor),
            deleteRowButton.bottomAnchor.constraint(equalTo: deleteRow.bottomAnchor),
            deleteSpinner.widthAnchor.constraint(equalToConstant: 20),
            deleteSpinner.heightAnchor.constraint(equalToConstant: 20),
            deleteSpinner.leadingAnchor.constraint(equalTo: deleteRowButton.trailingAnchor, constant: 8),
            deleteSpinner.centerYAnchor.constraint(equalTo: deleteRowButton.centerYAnchor),
        ])
        // C2：导出我的数据行（视觉与行为不动；exportRowButton 的
        // isEnabled 仍由导出流程控制），承载在账号披露组内，与注销同组。
        let exportTitle = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        exportTitle.text = NSLocalizedString("settings.export_account_data.title", comment: "")
        exportTitle.numberOfLines = 0 // P1-7：行正文标题多行
        let exportDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        exportDetailLabel = exportDetail
        let exportStack = UIStackView(arrangedSubviews: [exportTitle, exportDetail])
        exportStack.axis = .vertical
        exportStack.spacing = BearySpace.xs
        exportRowButton.translatesAutoresizingMaskIntoConstraints = false
        exportRowButton.accessibilityLabel = NSLocalizedString("settings.export_account_data.title", comment: "")
        exportRowButton.addTarget(self, action: #selector(exportButtonTapped), for: .touchUpInside)
        let exportRow = UIStackView(arrangedSubviews: [makeRowIcon("icon_download"), exportStack])
        exportRow.translatesAutoresizingMaskIntoConstraints = false
        exportRow.axis = .horizontal
        exportRow.spacing = BearySpace.md
        exportRow.alignment = .center
        let exportRowWrap = UIView()
        exportRowWrap.translatesAutoresizingMaskIntoConstraints = false
        exportRowWrap.addSubview(exportRow)
        exportRowWrap.addSubview(exportRowButton)
        exportRowWrap.bearyAddRowPressFeedback()
        exportRow.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            exportRow.topAnchor.constraint(equalTo: exportRowWrap.topAnchor),
            exportRow.leadingAnchor.constraint(equalTo: exportRowWrap.leadingAnchor),
            exportRow.trailingAnchor.constraint(equalTo: exportRowWrap.trailingAnchor),
            exportRow.bottomAnchor.constraint(equalTo: exportRowWrap.bottomAnchor),
            exportRowButton.topAnchor.constraint(equalTo: exportRowWrap.topAnchor),
            exportRowButton.leadingAnchor.constraint(equalTo: exportRowWrap.leadingAnchor),
            exportRowButton.trailingAnchor.constraint(equalTo: exportRowWrap.trailingAnchor),
            exportRowButton.bottomAnchor.constraint(equalTo: exportRowWrap.bottomAnchor),
        ])
        // 视觉批：账号披露组——导出数据＋注销，体内排布为
        // [分隔线，导出行包容器，分隔线，注销行包容器]。
        let disclosureRows: [UIView] = [exportRowWrap, deleteRow]
        let accountDisclosureValue = makeDisclosureCard(title: NSLocalizedString("settings.account.more_title", comment: ""), rows: disclosureRows)
        accountDisclosureValue.headerButton.addTarget(self, action: #selector(accountDisclosureTapped), for: .touchUpInside)
        accountDisclosure = accountDisclosureValue
        accountDisclosureValue.card.translatesAutoresizingMaskIntoConstraints = false
        accountDisclosureCard = accountDisclosureValue.card
        accountSecurityWrap.addArrangedSubview(accountDisclosureValue.card)
        NSLayoutConstraint.activate([
            logoutRow.topAnchor.constraint(equalTo: accountActionWrap.topAnchor),
            logoutRow.leadingAnchor.constraint(equalTo: accountActionWrap.leadingAnchor),
            logoutRow.trailingAnchor.constraint(equalTo: accountActionWrap.trailingAnchor),
            logoutRow.bottomAnchor.constraint(equalTo: accountActionWrap.bottomAnchor),
        ])
        refreshAccountCard()
    }


    /// 2026-10-29 第 10 项：页底版本脚注——版本唯一出处（通用组版本行已删），
    /// Bundle 动态读，不写死；格式与旧行同值（对外版本 + 构建号）。
    /// 2026-11-19 七组版：版本行下方并排居中两个小字文字链接“隐私政策”
    /// “用户协议”，不再是卡片行。
    func buildVersionFooter() {
        versionFooterWrap.translatesAutoresizingMaskIntoConstraints = false
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        // P1-7：页底版本脚注辅助文案走动态字体 + 多行（默认 1 行会截断大字号）。
        label.font = BearyDynamicType.secondaryFont()
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textColor = BearyColors.gray
        label.textAlignment = .center
        let versionShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let versionBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        label.text = String(format: NSLocalizedString("settings.version_format", comment: ""), versionShort, versionBuild)
        uidFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        uidFooterLabel.font = BearyDynamicType.secondaryFont()
        uidFooterLabel.adjustsFontForContentSizeCategory = true
        uidFooterLabel.numberOfLines = 0
        uidFooterLabel.textColor = BearyColors.gray
        uidFooterLabel.textAlignment = .center
        uidFooterLabel.isHidden = true
        versionFooterWrap.addSubview(uidFooterLabel)
        versionFooterWrap.addSubview(label)
        // 开发者模式入口（2026-11-08 新增）：版本号连点 5 次进入，平时完全看不见；
        // 手势挂在版本行 label 上（不挂整条 wrap，避免点隐私／协议链接也计入连点）。
        // 上架合规审计 H3：仅 DEBUG／测试版保留该入口，商店版恒不存在。
        if BearyDeveloperMode.isAvailable {
            let devTap = UITapGestureRecognizer(target: self, action: #selector(versionFooterTapped))
            label.isUserInteractionEnabled = true
            label.addGestureRecognizer(devTap)
        }
        let privacyButton = UIButton(type: .system)
        privacyButton.translatesAutoresizingMaskIntoConstraints = false
        privacyButton.setTitle(NSLocalizedString("login.welcome.legal_privacy_title", comment: ""), for: .normal)
        privacyButton.setTitleColor(BearyColors.gray, for: .normal)
        privacyButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        privacyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        privacyButton.addTarget(self, action: #selector(openPrivacyText), for: .touchUpInside)
        let termsButton = UIButton(type: .system)
        termsButton.translatesAutoresizingMaskIntoConstraints = false
        termsButton.setTitle(NSLocalizedString("login.welcome.legal_terms_title", comment: ""), for: .normal)
        termsButton.setTitleColor(BearyColors.gray, for: .normal)
        termsButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        termsButton.titleLabel?.adjustsFontForContentSizeCategory = true
        termsButton.addTarget(self, action: #selector(openTermsText), for: .touchUpInside)
        let linksRow = UIStackView(arrangedSubviews: [privacyButton, termsButton])
        linksRow.translatesAutoresizingMaskIntoConstraints = false
        linksRow.axis = .horizontal
        linksRow.spacing = BearySpace.xxl
        linksRow.alignment = .center
        versionFooterWrap.addSubview(linksRow)
        NSLayoutConstraint.activate([
            uidFooterLabel.topAnchor.constraint(equalTo: versionFooterWrap.topAnchor, constant: 8),
            uidFooterLabel.leadingAnchor.constraint(equalTo: versionFooterWrap.leadingAnchor),
            uidFooterLabel.trailingAnchor.constraint(equalTo: versionFooterWrap.trailingAnchor),
            label.topAnchor.constraint(equalTo: uidFooterLabel.bottomAnchor, constant: 8),
            label.leadingAnchor.constraint(equalTo: versionFooterWrap.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: versionFooterWrap.trailingAnchor),
            linksRow.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
            linksRow.centerXAnchor.constraint(equalTo: versionFooterWrap.centerXAnchor),
            // 设置页底补画面（2026-11-29）：脚注 wrap 底内边距 16→8，配合内容栈
            // 底边距 12，滚到底时链接行底边在 854pt、贴在小横条上方 7pt。
            linksRow.bottomAnchor.constraint(equalTo: versionFooterWrap.bottomAnchor, constant: -8),
        ])
    }
}
