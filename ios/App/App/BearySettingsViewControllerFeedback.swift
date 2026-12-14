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

    /// 帮助与反馈卡（2026-12-13 Li 定设置整合）：使用指南（自通用组挪来）／
    /// 常见问题／反馈与改进／致谢（自关于组并入底部）／开发者模式（隐藏），
    /// 另加诊断日志折叠。各行跳转行为一字不动。

    func buildDataFeedbackSection() {
        let tutorialContent = makeRow(title: NSLocalizedString("settings.guide.title", comment: ""), iconName: "icon_compass", showChevron: true)
        let tutorialButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.guide.title", comment: ""), target: self, action: #selector(tutorialButtonTapped))
        let feedbackContent = makeRow(title: NSLocalizedString("feedback.title", comment: ""), iconName: "icon_comment", showChevron: true)
        let feedbackButton = UIButton(type: .custom)
        feedbackButton.accessibilityLabel = NSLocalizedString("feedback.title", comment: "")
        feedbackButton.addTarget(self, action: #selector(openFeedbackPage), for: .touchUpInside)
        let devDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        devDetail.text = NSLocalizedString("settings.devmode_enabled_detail", comment: "")
        let devContent = makeRow(title: NSLocalizedString("devmode.title", comment: ""), detailLabel: devDetail, iconName: "icon_sliders")
        let devButton = UIButton(type: .custom)
        devButton.accessibilityLabel = NSLocalizedString("settings.devmode_enabled_accessibility", comment: "")
        devButton.addTarget(self, action: #selector(openDeveloperModePage), for: .touchUpInside)
        let devRow = makeSettingsTappableRow(content: devContent, button: devButton)
        devRow.isHidden = !BearyDeveloperMode.shared.isEnabled
        developerModeRow = devRow
        let faqContent = makeRow(title: NSLocalizedString("settings.faq.title", comment: "FAQ: row title"), iconName: "icon_help", showChevron: true)
        let faqButton = UIButton(type: .custom)
        faqButton.accessibilityLabel = NSLocalizedString("settings.faq.title", comment: "FAQ: row title")
        faqButton.addTarget(self, action: #selector(openFAQPage), for: .touchUpInside)
        let faqRow = makeSettingsTappableRow(content: faqContent, button: faqButton)
        let acknowledgementsContent = makeRow(title: NSLocalizedString("settings.acknowledgements.title", comment: ""), iconName: "icon_info", showChevron: true)
        let acknowledgementsButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.acknowledgements.title", comment: ""), target: self, action: #selector(acknowledgementsRowTapped))
        var rows: [UIView] = [makeSettingsTappableRow(content: tutorialContent, button: tutorialButton)]
        rows.append(faqRow)
        rows.append(makeSettingsTappableRow(content: feedbackContent, button: feedbackButton))
        rows.append(makeSettingsTappableRow(content: acknowledgementsContent, button: acknowledgementsButton))
        rows.append(devRow)
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.help_feedback.title", comment: ""), rows: rows)
        dataFeedbackWrap.addArrangedSubview(group.card)
        // 第十一轮审计 1：开发者模式行是组内末行——只藏 row 会留 wrap 的 28pt
        // 内边距与其前分隔线；改藏 wrapper＋separator＋row 三者（Plus 限免行同款口径）。
        if let devIndex = rows.firstIndex(where: { $0 === devRow }) {
            developerModeWrapper = group.wrappers[devIndex]
            developerModeWrapper?.isHidden = devRow.isHidden
            if devIndex > 0 {
                developerModeSeparator = group.separators[devIndex - 1]
                developerModeSeparator?.isHidden = devRow.isHidden
            }
        }
        // D2：诊断日志开关行（复用消息角标开关行样式：标题 + 说明 + UISwitch；
        // 放在诊断日志查看行正上方，开关关闭时 DiagFile 不再写入，默认开）。
        let diagSwitchRow = BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.diagnostics.record_title", comment: ""), detail: NSLocalizedString("settings.diagnostics.record_detail", comment: ""), isOn: DiagFile.isEnabled, target: self, action: #selector(diagSwitchValueChanged(_:))).row
        // 94 包：诊断日志行（点进专门页面看全部日志，不再只给 20 行尾巴）。
        let diagContent = makeRow(title: NSLocalizedString("settings.diagnostics.view_title", comment: ""), iconName: "icon_list", showChevron: true)
        let diagButton = UIButton(type: .custom)
        diagButton.accessibilityLabel = NSLocalizedString("settings.diagnostics.view_title", comment: "")
        diagButton.addTarget(self, action: #selector(openDiagnosticsPage), for: .touchUpInside)
        let diagRow = makeSettingsTappableRow(content: diagContent, button: diagButton)
        // 2026-10-29 第 12 项（合并 A）：诊断日志两行（开关 + 查看）抽出并成
        // 独立的「诊断日志」卡片，列在反馈与建议卡之后（顺序由 buildLayout 的
        // wrap 顺序定）。视觉批：渐进披露——该卡改点按展开的折叠（标题沿用
        // 原卡名，两行本身与跳转／开关行为一字不动）。
        let diagDisclosureValue = makeDisclosureCard(title: NSLocalizedString("settings.diagnostics.title", comment: ""), rows: [diagSwitchRow, diagRow])
        diagDisclosureValue.headerButton.addTarget(self, action: #selector(diagDisclosureTapped), for: .touchUpInside)
        diagDisclosure = diagDisclosureValue
        dataFeedbackWrap.addArrangedSubview(diagDisclosureValue.card)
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
