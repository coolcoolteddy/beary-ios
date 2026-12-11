import UIKit

// O-2 拆分：设置页新增三区（通用/存储/隐私）（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 设置页新增三区（2026-10-26，第二阶段）


    /// 内层可点行包容器（沿用退出登录行的 wrap 口径：内容 + 全幅透明按钮）。
    /// 2026-10-29 第 7、11 项：行尾官方包右箭头（icon_chevron_right 16pt 灰，
    /// pickers/search 同款），不要自绘；配 makeRowSpacer 吸剩余宽度、把箭头顶到行尾。
    func makeRowChevron() -> UIImageView {
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.tintColor = BearyColors.gray
        chevron.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            chevron.widthAnchor.constraint(equalToConstant: 16),
            chevron.heightAnchor.constraint(equalToConstant: 16),
        ])
        return chevron
    }

    func makeRowSpacer() -> UIView {
        let spacer = UIView()
        spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        return spacer
    }

    func makeSettingsTappableRow(content: UIView, button: UIButton) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(content)
        button.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(button)
        wrap.bearyAddRowPressFeedback()
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: wrap.topAnchor),
            content.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
            button.topAnchor.constraint(equalTo: wrap.topAnchor),
            button.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
            button.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
        ])
        return wrap
    }


    /// 2026-11-19 七组版：通用卡——语言／使用指南／音效／通知。
    /// 语言点进子页（行尾文案随子页返回在 viewWillAppear 刷新）；
    /// 通知点进通知子页（四项开关＋权限未开启提示）；诊断日志已移到
    /// 反馈与建议卡的折叠里。
    func buildGeneralSection() {
        // 语言行：点进语言子页（跟随系统、中国大陆、English 三档）。
        // 图标用官方包的 language（双文种字形）；地球 icon_globe 是公开可见性图标，一图两义，2026-11-19 Li 定改掉。
        let languageDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        languageDetail.text = languageRowDetailText()
        languageDetailLabel = languageDetail
        let languageContent = makeRow(title: "语言", detailLabel: languageDetail, iconName: "icon_language", showChevron: true)
        let languageButton = UIButton(type: .custom)
        languageButton.accessibilityLabel = "语言"
        languageButton.addTarget(self, action: #selector(openLanguageSettingsPage), for: .touchUpInside)
        // C2：使用指南行（原齿轮菜单项，改由设置页承载；容器接线到教程重播页）。
        let tutorialContent = makeRow(title: "使用指南", iconName: "icon_help", showChevron: true)
        let tutorialButton = UIButton(type: .custom)
        tutorialButton.accessibilityLabel = "使用指南"
        tutorialButton.addTarget(self, action: #selector(tutorialButtonTapped), for: .touchUpInside)
        // 2026-10-29 音效包接入：音效开关行（默认开，关后全部音效静默；只门控音效，不动震动）。
        // 图标走其余行同款 makeRow(iconName:)（icon_volume，手绘包现有款）。
        let soundSwitch = UISwitch()
        soundSwitch.isOn = BearySoundPlayer.isEnabled
        soundSwitch.setContentHuggingPriority(.required, for: .horizontal)
        soundSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        soundSwitch.addTarget(self, action: #selector(soundSwitchValueChanged(_:)), for: .valueChanged)
        let soundSwitchRow = makeRow(title: NSLocalizedString("settings.sound.title", comment: ""), iconName: "icon_volume")
        soundSwitchRow.addArrangedSubview(makeRowSpacer())
        soundSwitchRow.addArrangedSubview(soundSwitch)
        // 搜索归档日记开关行（2026-12-07 Li 定：默认开；关时搜索结果不含已归档
        // 日记；开关状态走设置同步通道）。图标用官方包的搜索 icon_search。
        let searchArchivedSwitch = UISwitch()
        searchArchivedSwitch.isOn = BearySearchArchived.isEnabled
        searchArchivedSwitch.setContentHuggingPriority(.required, for: .horizontal)
        searchArchivedSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        searchArchivedSwitch.addTarget(self, action: #selector(searchArchivedSwitchValueChanged(_:)), for: .valueChanged)
        self.searchArchivedSwitch = searchArchivedSwitch
        let searchArchivedSwitchRow = makeRow(title: NSLocalizedString("settings.search_archived", comment: ""), iconName: "icon_search")
        searchArchivedSwitchRow.addArrangedSubview(makeRowSpacer())
        searchArchivedSwitchRow.addArrangedSubview(searchArchivedSwitch)
        // 通知行：点进通知子页（写日记提醒、那年今日、
        // 留给明年的自己三个开关＋通知权限未开启提示）。
        // 图标用官方包的 bell（铃铛）。
        let notificationContent = makeRow(title: "通知", iconName: "icon_bell", showChevron: true)
        let notificationButton = UIButton(type: .custom)
        notificationButton.accessibilityLabel = "通知"
        notificationButton.addTarget(self, action: #selector(openNotificationSettingsPage), for: .touchUpInside)
        // 2026-10-29 第 10 项：通用组版本行已删，版本只留页底脚注一处
        // （见 buildVersionFooter，Bundle 动态读，不写死）。
        let rows: [UIView] = [
            makeSettingsTappableRow(content: languageContent, button: languageButton),
            makeSettingsTappableRow(content: tutorialContent, button: tutorialButton),
            soundSwitchRow,
            searchArchivedSwitchRow,
            makeSettingsTappableRow(content: notificationContent, button: notificationButton),
        ]
        let group = BearySettingsUI.makeGroupCard(title: "通用", rows: rows)
        generalNotifyWrap.addArrangedSubview(group.card)
    }

    /// 个性化卡——主题／图片排版（2026-12-11 Li 定：新开一级大类，与通用同级，
    /// 放在通用之后；主题子页恢复，图片排版行由通用组搬来）。
    func buildPersonalizeSection() {
        // 主题行：点进主题子页（跟随系统／浅色／深色三档）。
        // 图标用官方包的 theme_auto（半明半暗圆＝跟随系统，删除前旧实现同款）。
        let themeDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        themeDetail.text = themeRowDetailText()
        themeDetailLabel = themeDetail
        let themeContent = makeRow(title: NSLocalizedString("settings.theme.title", comment: ""), detailLabel: themeDetail, iconName: "icon_theme_auto", showChevron: true)
        let themeButton = UIButton(type: .custom)
        themeButton.accessibilityLabel = NSLocalizedString("settings.theme.title", comment: "")
        themeButton.addTarget(self, action: #selector(openThemeSettingsPage), for: .touchUpInside)
        // 图片排版行：点开选横列／九宫格／轮播（2026-12-07 Li 定全局生效，多图日记
        // 含老篇一律按此档排版；轮播档 2026-12-07 Li 定加）；图标用官方包的网格 icon_grid。
        let imageLayoutDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        imageLayoutDetail.text = imageLayoutRowDetailText()
        imageLayoutDetailLabel = imageLayoutDetail
        let imageLayoutContent = makeRow(title: NSLocalizedString("settings.image_layout.title", comment: ""), detailLabel: imageLayoutDetail, iconName: "icon_grid", showChevron: true)
        let imageLayoutButton = UIButton(type: .custom)
        imageLayoutButton.accessibilityLabel = NSLocalizedString("settings.image_layout.title", comment: "")
        imageLayoutButton.addTarget(self, action: #selector(imageLayoutRowTapped), for: .touchUpInside)
        let rows: [UIView] = [
            makeSettingsTappableRow(content: themeContent, button: themeButton),
            makeSettingsTappableRow(content: imageLayoutContent, button: imageLayoutButton),
        ]
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.personalize.title", comment: ""), rows: rows)
        personalizeWrap.addArrangedSubview(group.card)
    }

    /// 主题行尾文案（与主题子页选项同词：跟随系统／浅色模式／深色模式）。
    func themeRowDetailText() -> String {
        switch BearyTheme.mode {
        case "light": return NSLocalizedString("settings.theme.light_mode", comment: "")
        case "dark": return NSLocalizedString("settings.theme.dark_mode", comment: "")
        default: return NSLocalizedString("settings.theme.follow_system", comment: "")
        }
    }

    /// 语言行尾文案（与语言子页选项同词：跟随系统／中国大陆／English）。
    func languageRowDetailText() -> String {
        switch BearyAppLanguage.mode {
        case .system: return NSLocalizedString("settings.language.follow_system", comment: "")
        case .mainland: return NSLocalizedString("settings.language.mainland_china", comment: "")
        case .english: return "English"
        }
    }

    /// 子页返回后刷新通用卡行尾文案（语言在子页里改，回来即跟上）。
    func refreshGeneralRowDetails() {
        languageDetailLabel?.text = languageRowDetailText()
        // 远端同步可能在别处改了搜索归档开关：回页时按当前档位同步开关态。
        if let searchArchivedSwitch = searchArchivedSwitch {
            searchArchivedSwitch.isOn = BearySearchArchived.isEnabled
        }
    }

    /// 子页返回后刷新个性化卡行尾文案（主题在子页里改，回来即跟上；图片排版同）。
    func refreshPersonalizeRowDetails() {
        themeDetailLabel?.text = themeRowDetailText()
        imageLayoutDetailLabel?.text = imageLayoutRowDetailText()
    }

    /// 图片排版行尾文案（与选择器选项同词：横列／九宫格／轮播）。
    func imageLayoutRowDetailText() -> String {
        switch BearyImageLayout.current {
        case .row: return NSLocalizedString("settings.image_layout.row", comment: "")
        case .grid: return NSLocalizedString("settings.image_layout.grid", comment: "")
        case .carousel: return NSLocalizedString("settings.image_layout.carousel", comment: "")
        }
    }

    /// 图片排版选择器（横列／九宫格／轮播三档，高画质图片行同款 BearyConfirmSheet；
    /// 选完写档发广播，各页当场重刷，行尾文案同步更新）。
    @objc func imageLayoutRowTapped() {
        let current = BearyImageLayout.current
        let actions: [BearyConfirmSheet.Action] = [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.image_layout.row", comment: ""), style: .default, handler: { [weak self] in
                BearyImageLayout.setCurrent(.row)
                self?.imageLayoutDetailLabel?.text = self?.imageLayoutRowDetailText()
            }, isSelected: current == .row),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.image_layout.grid", comment: ""), style: .default, handler: { [weak self] in
                BearyImageLayout.setCurrent(.grid)
                self?.imageLayoutDetailLabel?.text = self?.imageLayoutRowDetailText()
            }, isSelected: current == .grid),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.image_layout.carousel", comment: ""), style: .default, handler: { [weak self] in
                BearyImageLayout.setCurrent(.carousel)
                self?.imageLayoutDetailLabel?.text = self?.imageLayoutRowDetailText()
            }, isSelected: current == .carousel),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.image_layout.title", comment: ""), message: NSLocalizedString("settings.image_layout.choose_message", comment: ""), actions: actions)
    }

    @objc func openThemeSettingsPage() {
        let vc = BearyThemeSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func openLanguageSettingsPage() {
        let vc = BearyLanguageSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    @objc func openNotificationSettingsPage() {
        let vc = BearyNotificationSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    func presentSettingsPage(_ vc: UIViewController) {
        guard !isPresentingSettingsPage, presentedViewController == nil else { return }
        isPresentingSettingsPage = true
        // 全站返回手势补齐：设置子页（拉黑、诊断、反馈、许愿墙、Plus 明细、
        // 设备、法律文字、设置页路编辑资料）此前全是 fadeRise、没有左边缘右滑；
        // 在此集中改走 EdgeDismiss，各开页处原先设的 fadeRise 在此被覆盖，
        // 子页自身的关闭钮行为一字不动。
        // 设置页路编辑资料例外：容器路编辑资料（SceneDelegate.presentEditProfile）
        // 的手势接了 requestExit 未保存拦截；本路若不接，边缘滑会绕过未保存
        // 确认直接关页，故同款接上（无改动时返回 true，手势照常）。
        vc.loadViewIfNeeded()
        // 审计补漏（#829 回归）：仅原转场为 fadeRise 的子页改走 EdgeDismiss。
        // 登录页自带底 sheet 转场（BearyLoginSheet：尺寸/拖动条/点遮罩关闭），
        // 若在此被覆盖，底 sheet 会变成全屏滑入、叉叉落在全屏页上，故原样放行。
        let useEdgeDismiss: Bool
        if let fadeRise = SceneDelegate.chrome?.fadeRiseTransitionDelegate {
            useEdgeDismiss = (vc.transitioningDelegate === fadeRise)
        } else {
            useEdgeDismiss = false
        }
        if useEdgeDismiss {
            let settingsPageEdgeDismiss = BearyEdgeDismissController()
            if let editVC = vc as? BearyEditProfileViewController {
                settingsPageEdgeDismiss.shouldAllowInteractiveDismiss = { [weak editVC] in
                    editVC?.requestExit(interactive: true) ?? true
                }
            }
            if let feedbackVC = vc as? BearyFeedbackViewController {
                // 反馈页无 requestExit：shouldAllowInteractiveDismiss 只有允许/
                // 拒绝两种语义，返回 false 时手势在 .began 即被拦下、不弹确认；
                // 有内容（文字或附件）时拒绝滑走，用户走顶栏关闭钮弹
                // “放弃这份反馈？”确认（与编辑资料页同款取舍，见 PR 描述）。
                // 第 19 轮审计 A3：准备附件期间也拒绝滑走，与关闭钮共用
                // guardZipInFlightForExit（同一提示）；准备完成后退出与
                // 关闭钮走同一路径（有内容弹确认、无内容直接退出）。
                settingsPageEdgeDismiss.shouldAllowInteractiveDismiss = { [weak feedbackVC] in
                    guard let feedbackVC = feedbackVC else { return true }
                    guard feedbackVC.guardZipInFlightForExit() else { return false }
                    return !feedbackVC.hasFeedbackContent
                }
            }
            settingsPageEdgeDismiss.attach(to: vc)
            vc.transitioningDelegate = settingsPageEdgeDismiss
            self.settingsPageEdgeDismiss = settingsPageEdgeDismiss
            let preBounds = view.window?.bounds ?? view.bounds
            vc.view.frame = preBounds
            vc.view.setNeedsLayout()
            vc.view.layoutIfNeeded()
        }
        present(vc, animated: BearyMotion.animated(true)) { [weak self, weak vc] in
            self?.isPresentingSettingsPage = false
            guard useEdgeDismiss, let vc = vc, let window = vc.view.window else { return }
            let bounds = window.bounds
            if vc.view.frame != bounds || !vc.view.transform.isIdentity {
                vc.view.transform = .identity
                vc.view.frame = bounds
                vc.view.setNeedsLayout()
                vc.view.layoutIfNeeded()
            }
        }
    }

    @objc func soundSwitchValueChanged(_ sender: UISwitch) {
        BearySoundPlayer.setEnabled(sender.isOn)
        // 第三轮审计 14：重新开启音效时补一次预热（启动时因关闭而跳过时，
        // 一次门控尚未消耗；已预热过时本调用是空操作）。
        if sender.isOn {
            BearySoundPlayer.prewarmAll()
        }
    }

    /// 搜索归档日记开关：写档后走设置同步通道（2 秒防抖上传，见 BearySearchArchived）。
    @objc func searchArchivedSwitchValueChanged(_ sender: UISwitch) {
        BearySearchArchived.setEnabled(sender.isOn)
    }

    /// D2：诊断日志开关——只存档；DiagFile 每次写入时实时读档，关后新写入即停
    ///（关前已入队的一两条在途写入可能仍落盘，属队列时序，不新产生写入）。
    @objc func diagSwitchValueChanged(_ sender: UISwitch) {
        UserDefaults.standard.set(sender.isOn, forKey: DiagFile.enabledDefaultsKey)
    }

    /// 94 包：诊断日志专门页（与设置页同款淡入 + 上移；chrome 不在时退系统过渡）。
    @objc func openDiagnosticsPage() {
        let vc = BearyDiagnosticsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }
}
