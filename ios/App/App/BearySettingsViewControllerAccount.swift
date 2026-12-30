import UIKit

// O-2 拆分：账号卡＋账号操作区＋版本脚部（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 账号卡（单账号，2026-12-07 多账号切换去掉）

    /// /me 可能由其他页面发起或替换本页请求。确认新归属后补拉，重复广播同轮去重。
    @objc func handleUserChanged() {
        reconcileAuxOwner()
        refreshAccountCard()
        refreshSettingsSearchAvailability()
        loadPlusDetail()
    }

    var profileGroupKey: String {
        SessionManager.shared.currentUser?.id == nil ? "settings.profile_privacy" : "settings.account_privacy_group"
    }

    func refreshAccountCard() {
        for subview in accountRowsStack.arrangedSubviews {
            accountRowsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        // /me 的旧回包不能在退出后重新显示上一个账号。
        let user = SessionManager.shared.currentUser
        profileGroupTitle?.text = NSLocalizedString(profileGroupKey, comment: "")
        let hasLiveAccount = user?.id != nil
        if let mcpRowWrapper { setSettingsWrapHidden(mcpRowWrapper, !hasLiveAccount) }
        if let mcpRowSeparator { setSettingsWrapHidden(mcpRowSeparator, !hasLiveAccount) }
        if let deleteAccountRowWrapper { setSettingsWrapHidden(deleteAccountRowWrapper, !hasLiveAccount) }
        if let deleteAccountRowSeparator { setSettingsWrapHidden(deleteAccountRowSeparator, !hasLiveAccount) }
        setSettingsWrapHidden(accountActionWrap, !hasLiveAccount)
        if hasLiveAccount, let handle = user?.handle, !handle.isEmpty {
            uidFooterLabel.text = String(format: NSLocalizedString("settings.uid_format", comment: ""), handle)
            uidFooterLabel.isHidden = false
        } else {
            uidFooterLabel.text = nil
            uidFooterLabel.isHidden = true
        }
        if let user = user, user.id != nil {
            let text = Self.accountCardText(user: user)
            let edit = NSLocalizedString("editprofile.title", comment: "")
            let row = makeAccountCardRow(user: user, title: text.name ?? edit, email: text.email)
            let content = UIStackView(arrangedSubviews: [row, makeRowSpacer(), makeRowChevron()])
            content.accessibilityElementsHidden = true
            content.translatesAutoresizingMaskIntoConstraints = false
            content.axis = .horizontal
            content.spacing = BearySpace.md
            content.alignment = .center
            let value = [text.name, text.email].compactMap { $0 }.joined(separator: ", ")
            let button = BearySettingsUI.makeCoverButton(accessibilityLabel: edit, accessibilityValue: value,
                                                         target: self, action: #selector(editProfileTapped))
            accountRowsStack.addArrangedSubview(makeSettingsTappableRow(content: content, button: button))
            return
        }
        let title = NSLocalizedString("editprofile.name_label", comment: "")
        let local = SessionManager.shared.isConfirmedLocalGuest
        let name = local ? BearyLocalDisplayName.value : ""
        let detail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        detail.text = name
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let content = makeRow(title: title, detailLabel: name.isEmpty ? nil : detail, iconName: "icon_user", showChevron: true)
        detail.numberOfLines = 1
        detail.lineBreakMode = .byTruncatingTail
        content.accessibilityElementsHidden = true
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: title,
            accessibilityValue: name.isEmpty ? nil : name, target: self, action: #selector(editLocalProfile))
        button.accessibilityIdentifier = "settings.localName"
        button.isEnabled = local
        accountRowsStack.addArrangedSubview(makeSettingsTappableRow(content: content, button: button))
    }

    /// 账号行和读屏共用同一份文案。不能用邮箱前缀补昵称，否则两行可拼回原地址。
    private static func accountCardText(user: MeUser) -> (name: String?, email: String?) {
        let email = user.email?.trimmed
        let masked = BearyAccountVault.maskedEmail(email)
        if let name = user.displayName?.trimmed, !name.isEmpty, !name.dropFirst().contains("@"),
           name.lowercased() != email?.components(separatedBy: "@").first?.lowercased() {
            return (name, masked)
        }
        return (nil, masked)
    }

    private func makeAccountCardRow(user: MeUser, title: String, email: String?) -> UIView {
        let avatarContainer = UIView()
        avatarContainer.translatesAutoresizingMaskIntoConstraints = false
        avatarContainer.backgroundColor = BearyColors.surface2
        avatarContainer.layer.cornerRadius = 18 // beary-lint: allow
        avatarContainer.clipsToBounds = true
        let avatarImageView = UIImageView()
        avatarImageView.translatesAutoresizingMaskIntoConstraints = false
        avatarImageView.contentMode = .scaleAspectFill
        avatarImageView.clipsToBounds = true
        let avatarInitialLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.smallActionFont(), color: BearyColors.ink, alignment: .center, lineBreakMode: .byTruncatingTail)
        avatarInitialLabel.text = String(title.drop(while: { $0 == "@" }).prefix(1)).uppercased()
        avatarContainer.addSubview(avatarImageView)
        // 黄脸动态层（Li 2026-12-18）：本人已选黄脸时盖静态图播。
        let animatedAvatarView = BearyWinkfoldAnimatedAvatarView()
        animatedAvatarView.translatesAutoresizingMaskIntoConstraints = false
        animatedAvatarView.isHidden = true
        avatarContainer.addSubview(animatedAvatarView)
        avatarContainer.addSubview(avatarInitialLabel)
        NSLayoutConstraint.activate([
            avatarContainer.widthAnchor.constraint(equalToConstant: 36),
            avatarContainer.heightAnchor.constraint(equalToConstant: 36),
            avatarImageView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            avatarImageView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            avatarImageView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            avatarImageView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            animatedAvatarView.topAnchor.constraint(equalTo: avatarContainer.topAnchor),
            animatedAvatarView.leadingAnchor.constraint(equalTo: avatarContainer.leadingAnchor),
            animatedAvatarView.trailingAnchor.constraint(equalTo: avatarContainer.trailingAnchor),
            animatedAvatarView.bottomAnchor.constraint(equalTo: avatarContainer.bottomAnchor),
            avatarInitialLabel.centerXAnchor.constraint(equalTo: avatarContainer.centerXAnchor),
            avatarInitialLabel.centerYAnchor.constraint(equalTo: avatarContainer.centerYAnchor),
        ])
        if let slug = BearyAvatarLocal.ownDoodlesSlug(accountId: user.id) {
            avatarInitialLabel.isHidden = true
            avatarImageView.image = UIImage(named: BearyWinkfoldAvatars.assetName(packTitle: "Doodles", slug: slug))
            animatedAvatarView.configure(slug: slug)
        } else if let url = BearyAvatarLocal.ownAvatarURL(serverPath: user.avatar, accountId: user.id) {
            // 有头像 URL 时先藏首字母（图到了只显图）；bearySetImage 无成功
            // 回调，加载失败时靠 onFailure 把字母放回来继续兜底。
            avatarInitialLabel.isHidden = true
            avatarImageView.bearySetImage(url: url, onFailure: { [weak avatarInitialLabel] _ in
                avatarInitialLabel?.isHidden = false
            })
        }
        let nameLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        nameLabel.text = title
        let detailLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        detailLabel.text = email
        detailLabel.isHidden = email == nil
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

    /// 注销行（账号与隐私卡末行灰字）＋退出登录独立块（帮助与
    /// 反馈组下、页脚上方）。账号行与编辑资料入口在账号与隐私
    /// 组首行，不单独成卡。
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
        // 退出登录独立块（2026-11-29 Li 定：移出账号卡独立成块；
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
        // 注销末行塞进账号与隐私卡的容器（容器在
        // buildPrivacySecuritySection 先建好占末行）。
        deleteAccountRowContainer.addSubview(deleteRow)
        NSLayoutConstraint.activate([
            deleteRow.topAnchor.constraint(equalTo: deleteAccountRowContainer.topAnchor),
            deleteRow.leadingAnchor.constraint(equalTo: deleteAccountRowContainer.leadingAnchor),
            deleteRow.trailingAnchor.constraint(equalTo: deleteAccountRowContainer.trailingAnchor),
            deleteRow.bottomAnchor.constraint(equalTo: deleteAccountRowContainer.bottomAnchor),
        ])
        NSLayoutConstraint.activate([
            logoutRow.topAnchor.constraint(equalTo: accountActionWrap.topAnchor),
            logoutRow.leadingAnchor.constraint(equalTo: accountActionWrap.leadingAnchor),
            logoutRow.trailingAnchor.constraint(equalTo: accountActionWrap.trailingAnchor),
            logoutRow.bottomAnchor.constraint(equalTo: accountActionWrap.bottomAnchor),
        ])
        refreshAccountCard()
    }


    /// 设置页底部致谢（2026-12-17 Li 定 v18，片尾字幕式）：版本行下接
    /// 原版 logo（压暗水印感，不随圣诞换帽）、普通字体的 CRAFTED BY 与
    /// 泡泡涂鸦字 HUMANS & AI（边边轻融合、静态淡橙光晕以泡泡字为中心，
    /// 无动态），网址与第三方声明可点、无下划线；隐私／协议链接保留在
    /// 致谢块下方。版本动态读。
    func buildVersionFooter() {
        versionFooterWrap.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = BearySpace.lg
        // 淡橙光晕：静态径向渐变，中心钉在泡泡字上（约束在下方激活）。
        let glowView = UIView()
        glowView.translatesAutoresizingMaskIntoConstraints = false
        glowView.isUserInteractionEnabled = false
        glowView.isAccessibilityElement = false
        let glowLayer = CAGradientLayer()
        glowLayer.type = .radial
        glowLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 1)
        glowLayer.colors = [
            BearyColors.orange.withAlphaComponent(0.16).cgColor,
            BearyColors.orange.withAlphaComponent(0).cgColor,
        ]
        glowLayer.locations = [0, 1]
        glowLayer.frame = CGRect(x: 0, y: 0, width: 352, height: 200)
        glowView.layer.addSublayer(glowLayer)
        versionFooterWrap.addSubview(glowView)
        versionFooterWrap.addSubview(stack)

        func creditLabel(_ key: String) -> UILabel {
            let label = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, alignment: .center, lineBreakMode: .byTruncatingTail)
            label.text = NSLocalizedString(key, comment: "")
            return label
        }

        let versionLabel = creditLabel("settings.credits.version_format")
        let versionShort = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        let versionBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "–"
        // 脚注两值与反馈设备信息同口径：版本 短版本（构建号 NNN）。
        let versionTwoValues = String(format: NSLocalizedString("feedback.app_version_format", comment: ""), versionShort, versionBuild)
        versionLabel.text = String(format: NSLocalizedString("settings.credits.version_format", comment: ""), versionTwoValues)
        // 开发者模式入口：版本号连点 5 次进入，仅 DEBUG／测试版保留。
        // UID 行（#3763）在版本行与致谢块上方，只读；未登录时隐藏，栈内自动收起。
        uidFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        uidFooterLabel.font = BearyDynamicType.captionFont()
        uidFooterLabel.adjustsFontForContentSizeCategory = true
        uidFooterLabel.numberOfLines = 0
        uidFooterLabel.textColor = BearyColors.gray
        uidFooterLabel.textAlignment = .center
        uidFooterLabel.isHidden = true
        stack.addArrangedSubview(uidFooterLabel)
        if BearyDeveloperMode.isAvailable {
            let devTap = UITapGestureRecognizer(target: self, action: #selector(versionFooterTapped))
            versionLabel.isUserInteractionEnabled = true
            versionLabel.addGestureRecognizer(devTap)
        }
        stack.addArrangedSubview(versionLabel)

        // 品牌审查 2026-12-18：撤半透明 logo 水印，署名只留 CRAFTED BY＋泡泡字。

        // CRAFTED BY 普通字体、无框无字距，与下方页脚文字同大小同颜色。
        let craftedByLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, alignment: .center, lineBreakMode: .byTruncatingTail)
        craftedByLabel.isAccessibilityElement = false
        craftedByLabel.text = NSLocalizedString("settings.credits.crafted_by_label", comment: "")
        stack.addArrangedSubview(craftedByLabel)

        // 泡泡涂鸦字（边边轻融合版素材，原色）。
        let bubbleView = UIImageView(image: UIImage(named: "CreditsHumansAI"))
        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        bubbleView.contentMode = .scaleAspectFit
        bubbleView.isAccessibilityElement = true
        bubbleView.accessibilityLabel = NSLocalizedString("settings.credits.crafted_by", comment: "")
        stack.addArrangedSubview(bubbleView)

        let websiteButton = UIButton(type: .system)
        websiteButton.translatesAutoresizingMaskIntoConstraints = false
        websiteButton.setAttributedTitle(NSAttributedString(
            string: NSLocalizedString("settings.credits.website", comment: ""),
            attributes: [
                .font: BearyDynamicType.captionFont(),
                .foregroundColor: BearyColors.gray,
            ]), for: .normal)
        websiteButton.titleLabel?.adjustsFontForContentSizeCategory = true
        websiteButton.accessibilityLabel = NSLocalizedString("settings.credits.website", comment: "")
        websiteButton.addTarget(self, action: #selector(openCreditsWebsite), for: .touchUpInside)
        stack.addArrangedSubview(websiteButton)
        // 按钮最小高 44 自带上下留白，组内间距收零免得过宽松。
        stack.setCustomSpacing(0, after: websiteButton)

        let brandLabel = creditLabel("settings.credits.brand_line")
        stack.addArrangedSubview(brandLabel)

        let thirdPartyButton = UIButton(type: .system)
        thirdPartyButton.translatesAutoresizingMaskIntoConstraints = false
        thirdPartyButton.setAttributedTitle(NSAttributedString(
            string: NSLocalizedString("settings.credits.third_party", comment: ""),
            attributes: [
                .font: BearyDynamicType.captionFont(),
                .foregroundColor: BearyColors.gray,
            ]), for: .normal)
        thirdPartyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        thirdPartyButton.addTarget(self, action: #selector(acknowledgementsRowTapped), for: .touchUpInside)
        stack.addArrangedSubview(thirdPartyButton)
        stack.setCustomSpacing(0, after: thirdPartyButton)
        let withoutYouLabel = creditLabel("settings.credits.without_you")
        stack.addArrangedSubview(withoutYouLabel)

        let copyrightLabel = creditLabel("settings.credits.copyright_format")
        let year = Calendar.current.component(.year, from: Date())
        copyrightLabel.text = String(format: NSLocalizedString("settings.credits.copyright_format", comment: ""), year)
        stack.addArrangedSubview(copyrightLabel)

        let privacyButton = UIButton(type: .system)
        privacyButton.translatesAutoresizingMaskIntoConstraints = false
        privacyButton.setTitle(NSLocalizedString("login.welcome.legal_privacy_title", comment: ""), for: .normal)
        privacyButton.setTitleColor(BearyColors.gray, for: .normal)
        privacyButton.titleLabel?.font = BearyDynamicType.captionFont()
        privacyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        privacyButton.addTarget(self, action: #selector(openPrivacyText), for: .touchUpInside)
        let termsButton = UIButton(type: .system)
        termsButton.translatesAutoresizingMaskIntoConstraints = false
        termsButton.setTitle(NSLocalizedString("login.welcome.legal_terms_title", comment: ""), for: .normal)
        termsButton.setTitleColor(BearyColors.gray, for: .normal)
        termsButton.titleLabel?.font = BearyDynamicType.captionFont()
        termsButton.titleLabel?.adjustsFontForContentSizeCategory = true
        termsButton.addTarget(self, action: #selector(openTermsText), for: .touchUpInside)
        let linksRow = UIStackView(arrangedSubviews: [privacyButton, termsButton])
        linksRow.translatesAutoresizingMaskIntoConstraints = false
        linksRow.axis = .horizontal
        linksRow.spacing = BearySpace.xxl
        linksRow.alignment = .center
        stack.addArrangedSubview(linksRow)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: versionFooterWrap.topAnchor),
            stack.leadingAnchor.constraint(equalTo: versionFooterWrap.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: versionFooterWrap.trailingAnchor, constant: -BearySpace.lg),
            stack.bottomAnchor.constraint(equalTo: versionFooterWrap.bottomAnchor, constant: -BearySpace.sm),
            bubbleView.widthAnchor.constraint(equalToConstant: 208),
            bubbleView.heightAnchor.constraint(equalToConstant: 39),
            glowView.centerXAnchor.constraint(equalTo: bubbleView.centerXAnchor),
            glowView.centerYAnchor.constraint(equalTo: bubbleView.centerYAnchor),
            glowView.widthAnchor.constraint(equalToConstant: 352),
            glowView.heightAnchor.constraint(equalToConstant: 200),
            websiteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            thirdPartyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            privacyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            termsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @objc func openCreditsWebsite() {
        guard let url = URL(string: "https://teddyhn.com/app") else { return }
        UIApplication.shared.open(url)
    }
}
