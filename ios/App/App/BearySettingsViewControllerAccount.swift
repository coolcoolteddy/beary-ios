import UIKit

// O-2 拆分：账号卡＋账号操作区＋版本脚部（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 账号卡（单账号，2026-12-07 多账号切换去掉）

    /// /me 可能由其他页面发起或替换本页请求。确认新归属后补拉，重复广播同轮去重。
    @objc func handleUserChanged() {
        reconcileAuxOwner()
        refreshAccountCard()
        loadPlusDetail()
    }

    var profileGroupKey: String { "settings.profile_privacy" }

    // Display only. Never a credential, purchase proof or diary owner.
    private static let installationUID: String = {
        let key = "beary.membership.installation.v1"
        if let saved = UserDefaults.standard.string(forKey: key), UUID(uuidString: saved) != nil {
            return saved
        }
        let fresh = UUID().uuidString
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }()

    private var visibleUID: String? {
        let manager = SessionManager.shared
        if manager.isConfirmedLocalGuest {
            if MCPDevicePilot.local, let verified = BearyMCPDeviceConnection.shared.displayUID {
                return verified
            }
            return "local-" + Self.installationUID
        }
        guard let owner = BearySettingsAuxOwner.current, owner.isCurrent,
              let user = manager.currentUser, user.id == owner.accountId else { return nil }
        return user.handle?.nonBlank
    }

    private func configureUID(_ button: UIButton) {
        button.menu = nil
        button.setTitle(nil, for: .normal)
        button.isHidden = true
        guard let uid = visibleUID else { return }
        let owner = BearyRevenueOwner.current
        button.setTitle(String(format: NSLocalizedString("settings.uid_format", comment: ""), uid), for: .normal)
        button.titleLabel?.lineBreakMode = .byCharWrapping
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(children: [UIAction(title: NSLocalizedString("settings.about.copy_uid", comment: "")) { [weak self] _ in
            guard owner == .current, owner.isCurrent, self?.visibleUID == uid else { return }
            UIPasteboard.general.setItems([["public.utf8-plain-text": uid]], options: [
                .localOnly: true, .expirationDate: Date().addingTimeInterval(120),
            ])
        }])
        button.isHidden = false
    }

    func refreshAccountCard() {
        identityHeader.refreshIdentity()
        for subview in accountRowsStack.arrangedSubviews {
            accountRowsStack.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }
        // /me 的旧回包不能在退出后重新显示上一个账号。
        let user = SessionManager.shared.localPresentationUser
        profileGroupTitle?.text = NSLocalizedString(profileGroupKey, comment: "")
        let hasLiveAccount = user?.id != nil
        let showMCP = hasLiveAccount || MCPDevicePilot.local || MCPDevicePilot.hasDevice
        if let mcpRowWrapper { setSettingsWrapHidden(mcpRowWrapper, !showMCP) }
        if let mcpRowSeparator { setSettingsWrapHidden(mcpRowSeparator, !showMCP) }
        if let deleteAccountRowWrapper { setSettingsWrapHidden(deleteAccountRowWrapper, !hasLiveAccount) }
        if let deleteAccountRowSeparator { setSettingsWrapHidden(deleteAccountRowSeparator, !hasLiveAccount) }
        if let logoutWrapper { setSettingsWrapHidden(logoutWrapper, !hasLiveAccount) }
        if let logoutSeparator { setSettingsWrapHidden(logoutSeparator, !hasLiveAccount) }
        // The header continues to edit avatar and nickname in place.
        let uid = UIButton(type: .system)
        uid.accessibilityIdentifier = "settings.profile.uid"
        uid.contentHorizontalAlignment = .leading
        uid.titleLabel?.font = BearyDynamicType.secondaryFont()
        uid.titleLabel?.numberOfLines = 0
        uid.titleLabel?.adjustsFontForContentSizeCategory = true
        uid.setTitleColor(BearyColors.ink, for: .normal)
        configureUID(uid)
        let minimum = uid.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        minimum.priority = .defaultHigh
        minimum.isActive = true
        accountRowsStack.addArrangedSubview(uid)
    }

    /// 账号行和读屏共用同一份文案。不能用邮箱前缀补昵称，否则两行可拼回原地址。
    static func accountCardText(user: MeUser) -> (name: String?, email: String?) {
        (user.settingsDisplayName, BearyAccountVault.maskedEmail(user.email?.trimmed))
    }

    func buildAccountActionSection() {
        deleteRowButton.translatesAutoresizingMaskIntoConstraints = false
        deleteRowButton.setTitle(NSLocalizedString("settings.account.delete_account", comment: ""), for: .normal)
        deleteRowButton.setTitleColor(BearyColors.gray, for: .normal)
        deleteRowButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        deleteRowButton.titleLabel?.adjustsFontForContentSizeCategory = true
        deleteRowButton.addTarget(self, action: #selector(deleteButtonTapped), for: .touchUpInside)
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
        refreshAccountCard()
    }


    func buildVersionFooter() {
        versionFooterWrap.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.alignment = .center
        versionFooterWrap.addSubview(stack)
        let versionLabel = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0, alignment: .center)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–"
        versionLabel.text = String(format: NSLocalizedString("settings.about.version", comment: ""), version)
        if BearyDeveloperMode.isAvailable {
            let devTap = UITapGestureRecognizer(target: self, action: #selector(versionFooterTapped))
            versionLabel.isUserInteractionEnabled = true
            versionLabel.addGestureRecognizer(devTap)
        }
        stack.addArrangedSubview(versionLabel)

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
        privacyButton.accessibilityIdentifier = "settings.footer.privacy"
        termsButton.accessibilityIdentifier = "settings.footer.terms"
        for button in [privacyButton, termsButton] {
            button.titleLabel?.numberOfLines = 0
            button.titleLabel?.textAlignment = .center
        }
        linksRow.distribution = .fillEqually
        linksRow.spacing = BearySpace.lg
        linksRow.alignment = .center
        stack.addArrangedSubview(linksRow)
        linksRow.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: versionFooterWrap.topAnchor),
            stack.leadingAnchor.constraint(equalTo: versionFooterWrap.leadingAnchor, constant: BearySpace.lg),
            stack.trailingAnchor.constraint(equalTo: versionFooterWrap.trailingAnchor, constant: -BearySpace.lg),
            stack.bottomAnchor.constraint(equalTo: versionFooterWrap.bottomAnchor, constant: -BearySpace.sm),
            privacyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            termsButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
    }

    @objc func openAboutPage() {
        guard !isPresentingSettingsPage, presentedViewController == nil else { return }
        let page = BearySettingsAboutPage(title: NSLocalizedString("settings.about.title", comment: ""))
        page.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        page.loadViewIfNeeded()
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
        page.contentStack.addArrangedSubview(stack)
        stack.insertSubview(glowView, at: 0)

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
        thirdPartyButton.accessibilityIdentifier = "settings.about.licenses"
        thirdPartyButton.addTarget(page, action: #selector(BearySettingsAboutPage.acknowledgementsRowTapped), for: .touchUpInside)
        stack.addArrangedSubview(thirdPartyButton)
        stack.setCustomSpacing(0, after: thirdPartyButton)
        let withoutYouLabel = creditLabel("settings.credits.without_you")
        stack.addArrangedSubview(withoutYouLabel)

        let copyrightLabel = creditLabel("settings.credits.copyright_format")
        let year = Calendar.current.component(.year, from: Date())
        copyrightLabel.text = String(format: NSLocalizedString("settings.credits.copyright_format", comment: ""), year)
        stack.addArrangedSubview(copyrightLabel)

        NSLayoutConstraint.activate([
            bubbleView.widthAnchor.constraint(equalToConstant: 208),
            bubbleView.heightAnchor.constraint(equalToConstant: 39),
            glowView.centerXAnchor.constraint(equalTo: bubbleView.centerXAnchor),
            glowView.centerYAnchor.constraint(equalTo: bubbleView.centerYAnchor),
            glowView.widthAnchor.constraint(equalToConstant: 352),
            glowView.heightAnchor.constraint(equalToConstant: 200),
            websiteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            thirdPartyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
        ])
        presentSettingsPage(page)
    }

    @objc func openCreditsWebsite() {
        guard let url = URL(string: "https://teddyhn.com/app") else { return }
        UIApplication.shared.open(url)
    }
}

private final class BearySettingsAboutPage: BearySettingsSubpageViewController {
    private let edge = BearyEdgeDismissController()

    @objc func acknowledgementsRowTapped() {
        guard presentedViewController == nil, !isBeingDismissed else { return }
        let page = BearyAcknowledgementsViewController()
        page.modalPresentationStyle = .fullScreen
        page.loadViewIfNeeded()
        edge.attach(to: page)
        page.transitioningDelegate = edge
        present(page, animated: true)
    }
}
