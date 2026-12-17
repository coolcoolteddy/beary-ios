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

    /// 帮助与反馈（2026-12-15 五组版；2026-12-17 使用指南 v3）：
    /// 反馈置顶；使用指南独立成页（六节直达）；2 页新手引导降为
    /// 独立「新手引导重播」行；常见问题独立一行。致谢／诊断日志／
    /// 开发者模式收进组底折叠，不再与常用行同级平铺。
    func buildDataFeedbackSection() {
        let feedbackContent = makeRow(title: NSLocalizedString("feedback.title", comment: ""), iconName: "icon_comment", showChevron: true)
        let feedbackButton = UIButton(type: .custom)
        feedbackButton.accessibilityLabel = NSLocalizedString("feedback.title", comment: "")
        feedbackButton.addTarget(self, action: #selector(openFeedbackPage), for: .touchUpInside)
        let guideContent = makeRow(title: NSLocalizedString("settings.guide.title", comment: ""), iconName: "icon_compass", showChevron: true)
        let guideButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.guide.title", comment: ""), target: self, action: #selector(openGuidePage))
        let replayContent = makeRow(title: NSLocalizedString("settings.guide.replay_title", comment: ""), iconName: "icon_play", showChevron: true)
        let replayButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.guide.replay_title", comment: ""), target: self, action: #selector(tutorialButtonTapped))
        let faqContent = makeRow(title: NSLocalizedString("settings.faq.title", comment: ""), iconName: "icon_help", showChevron: true)
        let faqButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.faq.title", comment: ""), target: self, action: #selector(openFAQPage))
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.help_feedback.title", comment: ""), rows: [
            makeSettingsTappableRow(content: feedbackContent, button: feedbackButton),
            makeSettingsTappableRow(content: guideContent, button: guideButton),
            makeSettingsTappableRow(content: replayContent, button: replayButton),
            makeSettingsTappableRow(content: faqContent, button: faqButton),
        ])
        dataFeedbackWrap.addArrangedSubview(group.card)
        // 组底折叠：致谢／诊断记录开关／诊断日志查看／开发者模式。
        let acknowledgementsContent = makeRow(title: NSLocalizedString("settings.acknowledgements.title", comment: ""), iconName: "icon_info", showChevron: true)
        let acknowledgementsButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.acknowledgements.title", comment: ""), target: self, action: #selector(acknowledgementsRowTapped))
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
            makeSettingsTappableRow(content: acknowledgementsContent, button: acknowledgementsButton),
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

    /// 使用指南页（子页壳全屏 modal；经 presentSettingsPage 走 EdgeDismiss）。
    /// 点节直达：同步／导入导出／MCP 走设置页内既有行动作；写一笔／
    /// 暗格／回顾先关设置页再交容器（onGuideDestination 接线）。
    /// MCP 行游客本就隐藏，指南里点到时游客改走登录门，不开无账号页。
    @objc func openGuidePage() {
        let vc = BearyGuideViewController(onDestination: { [weak self] destination in
            guard let self = self else { return }
            switch destination {
            case .sync:
                self.openSyncSettingsPage()
            case .importExport:
                self.openImportExportPage()
            case .agent:
                if SessionManager.shared.isLoggedIn {
                    self.openMCPSettingsPage()
                } else {
                    self.onRequireLogin?()
                }
            case .write, .vault, .review:
                self.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                    self?.onGuideDestination?(destination)
                }
            }
        })
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func openFeedbackPage() {
        let vc = BearyFeedbackViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    /// 常见问题子页（子页壳自带全屏 modal + fadeRise；经 presentSettingsPage 走 EdgeDismiss）。
    @objc func openFAQPage() {
        presentSettingsPage(BearyFAQViewController())
    }

    @objc func editProfileTapped() {
        onEditProfile?()
    }

    @objc func openPlusPage() {
        guard !BearyPlusGate.hidePlusForLaunch else { return }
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
