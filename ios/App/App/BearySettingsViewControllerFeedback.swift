import UIKit

// O-2 拆分：反馈与建议＋开发者模式＋法律文本入口（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    @objc func openDeveloperModePage() {
        let vc = BearyDeveloperModeViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    func refreshDeveloperModeRow() {
        let hidden = !BearyDeveloperMode.shared.isEnabled
        developerModeRow?.isHidden = hidden
        developerModeWrapper?.isHidden = hidden
        developerModeSeparator?.isHidden = hidden
    }

    /// 帮助与反馈（2026-12-15 五组版）：
    /// 反馈置顶；许愿墙、常见问题各一行。诊断日志／
    /// 开发者模式收进组底折叠，不再与常用行同级平铺。致谢入口在页底致谢块。
    func buildDataFeedbackSection() {
        let feedbackContent = makeRow(title: NSLocalizedString("feedback.title", comment: ""), iconName: "icon_comment", showChevron: true)
        let feedbackButton = UIButton(type: .custom)
        feedbackButton.accessibilityLabel = NSLocalizedString("feedback.title", comment: "")
        feedbackButton.addTarget(self, action: #selector(openFeedbackPage), for: .touchUpInside)
        // 许愿墙（第四批第 9 条）：与反馈分开——许愿是功能建议投递＋投票，
        // 反馈是带诊断信息排障。入口恢复到帮助与反馈组，点开原生许愿墙页
        // （自有后端、非第三方页）；状态只显服务端真实列表，不做本地假状态。
        let wishContent = makeRow(title: NSLocalizedString("wishwall.title", comment: ""), iconName: "icon_sparkles", showChevron: true)
        let wishButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("wishwall.title", comment: "") + " · " + NSLocalizedString("wishwall.subtitle", comment: ""), target: self, action: #selector(openWishWallPage))
        let faqContent = makeRow(title: NSLocalizedString("settings.faq.title", comment: ""), iconName: "icon_help", showChevron: true)
        let faqButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.faq.title", comment: ""), target: self, action: #selector(openFAQPage))
        // 分享 Beary（D27）：官方包 icon_share 与年度报告／反馈日志分享同义，不撞义；
        // 点按开系统分享面板（非进子页），故不带行尾箭头，与开发者模式行同口径。
        let shareContent = makeRow(title: NSLocalizedString("settings.share_beary.title", comment: ""), iconName: "icon_share")
        let shareButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.share_beary.title", comment: ""), target: self, action: #selector(shareBearyTapped(_:)))
        var helpRows: [UIView] = [
            makeSettingsTappableRow(content: feedbackContent, button: feedbackButton),
            makeSettingsTappableRow(content: wishContent, button: wishButton),
            makeSettingsTappableRow(content: faqContent, button: faqButton),
            makeSettingsTappableRow(content: shareContent, button: shareButton),
        ]
        // 操作按钮写日记：意图已随快速记录注册为 App Shortcut
        // （快捷指令里叫「写一笔」），系统操作按钮只能由用户在系统
        // 设置里绑定，App 内给一行引导、点按弹绑定步骤。iPad 无
        // 操作按钮，不显此行；icon_plus 与右下角写作入口同义。
        if UIDevice.current.userInterfaceIdiom == .phone {
            let actionContent = makeRow(title: NSLocalizedString("settings.action_button.title", comment: ""), iconName: "icon_plus")
            let actionButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.action_button.title", comment: ""), target: self, action: #selector(openActionButtonGuide))
            helpRows.append(makeSettingsTappableRow(content: actionContent, button: actionButton))
        }
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.help_feedback.title", comment: ""), rows: helpRows)
        dataFeedbackWrap.addArrangedSubview(group.card)
        // 组底折叠：诊断记录开关／诊断日志查看／开发者模式。
        let diagSwitchRow = BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.diagnostics.record_title", comment: ""), detail: NSLocalizedString("settings.diagnostics.record_detail", comment: ""), isOn: DiagFile.isEnabled, target: self, action: #selector(diagSwitchValueChanged(_:))).row
        let diagContent = makeRow(title: NSLocalizedString("settings.diagnostics.view_title", comment: ""), iconName: "icon_list", showChevron: true)
        let diagButton = UIButton(type: .custom)
        diagButton.accessibilityLabel = NSLocalizedString("settings.diagnostics.view_title", comment: "")
        diagButton.addTarget(self, action: #selector(openDiagnosticsPage), for: .touchUpInside)
        let devDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        devDetail.text = NSLocalizedString("settings.devmode_enabled_detail", comment: "")
        let devContent = makeRow(title: NSLocalizedString("devmode.title", comment: ""), detailLabel: devDetail, iconName: "icon_sliders")
        let devButton = UIButton(type: .custom)
        devButton.accessibilityLabel = NSLocalizedString("settings.devmode_enabled_accessibility", comment: "")
        devButton.addTarget(self, action: #selector(openDeveloperModePage), for: .touchUpInside)
        let devRow = makeSettingsTappableRow(content: devContent, button: devButton)
        devRow.isHidden = !BearyDeveloperMode.shared.isEnabled
        developerModeRow = devRow
        let moreRows: [UIView] = [
            diagSwitchRow,
            makeSettingsTappableRow(content: diagContent, button: diagButton),
            devRow,
        ]
        let moreDisclosure = makeDisclosureCard(title: NSLocalizedString("settings.help.more_title", comment: ""), rows: moreRows)
        moreDisclosure.headerButton.addTarget(self, action: #selector(helpMoreDisclosureTapped), for: .touchUpInside)
        helpMoreDisclosure = moreDisclosure
        dataFeedbackWrap.addArrangedSubview(moreDisclosure.card)
        if let devIndex = moreRows.firstIndex(where: { $0 === devRow }) {
            developerModeWrapper = moreDisclosure.bodyWrappers[devIndex]
            developerModeWrapper?.isHidden = devRow.isHidden
            if devIndex > 0 {
                developerModeSeparator = moreDisclosure.bodySeparators[devIndex - 1]
                developerModeSeparator?.isHidden = devRow.isHidden
            }
        }
    }

    @objc func openFeedbackPage() {
        let vc = BearyFeedbackViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 许愿墙：原生底部 sheet（自带量高），不走全屏子页路。
    /// 远程开关关停时只 toast、不打开（与旧入口 presentWishWall
    /// 同口径）；API perform 收口再兜一层停发。
    @objc func openWishWallPage() {
        if BearyForceUpdateCenter.shared.isFeatureDisabled(.wishwall) {
            BearyToast.show(in: view, message: NSLocalizedString("common.feature_maintenance", comment: ""))
            return
        }
        BearySystemSheet.present(BearyWishWallViewController(), from: self)
    }

    /// 常见问题子页（子页壳自带全屏 modal + fadeRise；经 presentSettingsPage 走 EdgeDismiss）。
    @objc func openFAQPage() {
        presentSettingsPage(BearyFAQViewController())
    }

    /// 分享 Beary：系统分享面板带品牌句＋公开下载链接（无邀请
    /// 奖励）；链接按渠道自切换（商店安装给商店页、其余给公开
    /// TestFlight，见 BearyDistributionChannel）。呈现走
    /// BearyShareSheet（iPad 锚点同年度报告）。
    @objc func shareBearyTapped(_ sender: UIButton) {
        guard let url = URL(string: BearyDistributionChannel.currentPublicAppURLString) else { return }
        let activity = UIActivityViewController(activityItems: [NSLocalizedString("settings.share_beary.message", comment: ""), url], applicationActivities: nil)
        BearyShareSheet.present(activity, from: self, sourceView: sender, sourceRect: sender.bounds) { _, _, _, _ in }
    }

    /// 操作按钮绑定引导：绑定动作在系统设置里完成，App 只能说明步骤。
    @objc func openActionButtonGuide() {
        BearyConfirmSheet.show(from: self,
                               title: NSLocalizedString("settings.action_button.title", comment: ""),
                               message: NSLocalizedString("settings.action_button.guide", comment: ""),
                               actions: [BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""))])
    }

    @objc func editProfileTapped() {
        onEditProfile?()
    }

    @objc func openPlusPage() {
        let page = BearyPlusPageViewController(isPlus: isPlusMember, sharedLoad: plusDetailLoad)
        page.modalPresentationStyle = .fullScreen
        page.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(page)
    }


    @objc func openPrivacyText() {
        presentLegalText(title: NSLocalizedString("login.welcome.legal_privacy_title", comment: ""), doc: .privacy)
    }

    @objc func openTermsText() {
        presentLegalText(title: NSLocalizedString("login.welcome.legal_terms_title", comment: ""), doc: .terms)
    }

    func presentLegalText(title: String, doc: BearyLegalServerText.Doc) {
        // 先显示缓存（或包内兜底），页面立刻打开不阻塞；后台刷新到最新版后只换文字与更新日期。
        let vc = BearyLegalTextViewController(pageTitle: title, pageText: BearyLegalServerText.displayText(for: doc), pageVersion: BearyLegalServerText.cachedUpdatedAt(for: doc))
        vc.modalPresentationStyle = .fullScreen
        // 审计 P2-16：全屏 modal 补 fadeRise。
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
        BearyLegalServerText.refresh(doc: doc) { [weak vc] text in
            guard let text = text, let vc = vc, vc.isViewLoaded else { return }
            vc.updateText(text)
            vc.updateVersionText(BearyLegalServerText.cachedUpdatedAt(for: doc))
        }
    }
}
