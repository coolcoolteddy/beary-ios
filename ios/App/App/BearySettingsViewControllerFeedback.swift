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

    /// 帮助与反馈（2026-12-15 五组版）：反馈置顶；使用指南与常见
    /// 问题合一行（点开选择框直达）；致谢／诊断日志／开发者模式
    /// 收进组底折叠，不再与常用行同级平铺。
    func buildDataFeedbackSection() {
        let feedbackContent = makeRow(title: NSLocalizedString("feedback.title", comment: ""), iconName: "icon_comment", showChevron: true)
        let feedbackButton = UIButton(type: .custom)
        feedbackButton.accessibilityLabel = NSLocalizedString("feedback.title", comment: "")
        feedbackButton.addTarget(self, action: #selector(openFeedbackPage), for: .touchUpInside)
        let guideFAQContent = makeRow(title: NSLocalizedString("settings.guide_faq.title", comment: ""), iconName: "icon_compass", showChevron: true)
        let guideFAQButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.guide_faq.title", comment: ""), target: self, action: #selector(guideFAQRowTapped))
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.help_feedback.title", comment: ""), rows: [
            makeSettingsTappableRow(content: feedbackContent, button: feedbackButton),
            makeSettingsTappableRow(content: guideFAQContent, button: guideFAQButton),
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

    @objc func guideFAQRowTapped() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.guide_faq.title", comment: ""), message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.guide.title", comment: ""), style: .default, handler: { [weak self] in
                self?.tutorialButtonTapped()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.faq.title", comment: ""), style: .default, handler: { [weak self] in
                self?.openFAQPage()
            }),
        ])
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
