import UIKit

// O-2 拆分：设置页新增三区（通用/存储/隐私）（自 BearySettingsViewController.swift 纯搬移，零行为变化）

extension BearySettingsViewController {

    // MARK: - 设置页新增三区（2026-10-26，第二阶段）


    /// 内层可点行包容器（沿用退出登录行的 wrap 口径：内容 + 全幅透明按钮）。
    /// 2026-10-29 第 7、11 项：行尾官方包右箭头（icon_chevron_right 16pt 灰，
    /// pickers/search 同款），不要自绘；配 makeRowSpacer 吸剩余宽度、把箭头顶到行尾。
    func makeRowChevron() -> UIImageView {
        BearySettingsUI.makeRowChevron()
    }

    func makeRowSpacer() -> UIView {
        BearySettingsUI.makeRowSpacer()
    }

    func makeSettingsTappableRow(content: UIView, button: UIButton) -> UIView {
        BearySettingsUI.makeTappableRow(content: content, button: button, pressStyle: .rowGesture)
    }


    /// 通用卡——编辑器／通知／音效／振动／语言（语言走底部
    /// 选择框，不占子页）。
    func buildGeneralSection() {
        // 语言行：点开底部选择框（跟随系统、简体中文、English 三档）。
        // 图标用官方包的 language（双文种字形）；地球 icon_globe 是公开可见性图标，一图两义，2026-11-19 Li 定改掉。
        let languageDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        languageDetail.text = languageRowDetailText()
        languageDetailLabel = languageDetail
        let languageContent = makeRow(title: NSLocalizedString("settings.language.title", comment: ""), detailLabel: languageDetail, iconName: "icon_language_precise", showChevron: true)
        let languageButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.language.title", comment: ""), accessibilityValue: languageDetail.text, target: self, action: #selector(openLanguageSettingsPage))
        languageRowButton = languageButton
        // 2026-10-29 音效包接入：音效开关行（默认开，关后全部音效静默；只门控音效，不动震动）。
        // 图标走其余行同款 makeRow(iconName:)（icon_volume，手绘包现有款）。
        let soundSwitch = BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.sound.title", comment: ""), detail: nil, isOn: BearySoundPlayer.isEnabled, iconName: "icon_volume", paperStyle: true, target: self, action: #selector(soundSwitchValueChanged(_:)))
        soundToggle = soundSwitch.toggle
        let soundSwitchRow = soundSwitch.row
        // 2026-12-13 Li 定：振动开关与音效同组（默认开，关后全部触感反馈停，
        // 见 BearyHaptics 门控）。官方手绘包无振动图标，2026-12-14 Li 指出行缺图标，
        // 按手绘包笔触定版 icon_haptics_refined（窄手机＋两侧震动弧，与音效/铃铛/设备手机不撞）。
        let hapticsSwitch = BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.haptics.title", comment: ""), detail: nil, isOn: BearyHaptics.isEnabled, iconName: "icon_haptics_refined", paperStyle: true, target: self, action: #selector(hapticsSwitchValueChanged(_:)))
        hapticsToggle = hapticsSwitch.toggle
        let hapticsSwitchRow = hapticsSwitch.row
        // 通知行：点进通知子页（写日记提醒、那年今日、
        // 回收站到期三个开关＋通知权限未开启提示）。
        // 图标用官方包的 bell（铃铛）。
        let notificationContent = makeRow(title: NSLocalizedString("settings.notifications.title", comment: ""), iconName: "icon_bell", showChevron: true)
        let notificationButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.notifications.title", comment: ""), target: self, action: #selector(openNotificationSettingsPage))
        // 2026-10-29 第 10 项：通用组版本行已删，版本只留页底脚注一处
        // （见 buildVersionFooter，Bundle 动态读，不写死）。
        let editorContent = makeRow(title: NSLocalizedString("settings.editor.title", comment: ""), iconName: "icon_edit", showChevron: true)
        let editorButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.editor.title", comment: ""), target: self, action: #selector(openEditorSettingsPage))
        let rows: [UIView] = [
            makeSettingsTappableRow(content: editorContent, button: editorButton),
            makeSettingsTappableRow(content: notificationContent, button: notificationButton),
            soundSwitchRow,
            hapticsSwitchRow,
            makeSettingsTappableRow(content: languageContent, button: languageButton),
        ]
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.general_group", comment: ""), rows: rows, paperStyle: true)
        generalNotifyWrap.addArrangedSubview(group.card)
    }

    /// 个性化卡——主题／桌面图标／图片排版／图片画质／自动播放
    /// 实况／节日飘落（主题改底部选择框，桌面图标横排点击就换）。
    func buildPersonalizeSection() {
        // 主题行：点开底部选择框（跟随系统／浅色／深色三档）。
        // 图标随档位切（跟随系统 theme_auto 半明半暗圆／浅色 sun／深色 moon），
        // 子页返回时与行尾文案一起刷新（refreshPersonalizeRowDetails）。
        let themeDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        themeDetail.text = themeRowDetailText()
        themeDetailLabel = themeDetail
        let themeContent = makeRow(title: NSLocalizedString("settings.theme.title", comment: ""), detailLabel: themeDetail, iconName: themeRowIconName(), showChevron: true, onIconImageView: { [weak self] iconView in
            self?.themeRowIconView = iconView
        })
        let themeButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.theme.title", comment: ""), accessibilityValue: themeDetail.text, target: self, action: #selector(openThemeSettingsPage))
        themeRowButton = themeButton
        // 图片排版行：点开选横列／九宫格／轮播（2026-12-07 Li 定全局生效，多图日记
        // 含老篇一律按此档排版；轮播档 2026-12-07 Li 定加）；图标用官方包的网格 icon_grid。
        let imageLayoutDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        imageLayoutDetail.text = imageLayoutRowDetailText()
        imageLayoutDetailLabel = imageLayoutDetail
        let imageLayoutContent = makeRow(title: NSLocalizedString("settings.image_layout.title", comment: ""), detailLabel: imageLayoutDetail, iconName: "icon_grid", showChevron: true)
        let imageLayoutButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.image_layout.title", comment: ""), accessibilityValue: imageLayoutDetail.text, target: self, action: #selector(imageLayoutRowTapped))
        imageLayoutRowButton = imageLayoutButton
        var rows: [UIView] = [
            makeSettingsTappableRow(content: themeContent, button: themeButton),
        ]
        // 自定义图标（2026-12-14 Li 定）：个性化卡内横排左右滑，默认第一、
        // 风格名，点击就换（无确认行）；不支持换图标的设备不显示这一行。
        if UIApplication.shared.supportsAlternateIcons {
            rows.append(makeAppIconRow())
        }
        rows.append(makeSettingsTappableRow(content: imageLayoutContent, button: imageLayoutButton))
        let weekTitle = NSLocalizedString("settings.week_start.title", comment: "")
        let weekDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        weekDetail.text = weekStartName(BearyBeijingDay.weekStartChoice)
        let weekContent = makeRow(title: weekTitle, detailLabel: weekDetail, iconName: "icon_calendar", showChevron: true)
        let weekButton = BearySettingsUI.makeCoverButton(accessibilityLabel: weekTitle, accessibilityValue: weekDetail.text, target: self, action: #selector(weekStartTapped))
        weekStartButton = weekButton
        weekStartDetail = weekDetail
        rows.append(makeSettingsTappableRow(content: weekContent, button: weekButton))
        NotificationCenter.default.addObserver(self, selector: #selector(refreshWeekChoice), name: BearyBeijingDay.weekChoiceChanged, object: nil)
        // 图片画质／自动播放实况（2026-12-23 设置整合：媒体组并入
        // 个性化，行／动作／存储键不变，动作在 Layout 文件）。
        let qualityDetail = BearySettingsUI.makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray)
        qualityDetail.text = uploadQualityDetailText()
        uploadQualityDetailLabel = qualityDetail
        let qualityContent = makeRow(title: NSLocalizedString("settings.upload_quality.title", comment: ""), detailLabel: qualityDetail, iconName: "icon_image_quality", showChevron: true)
        let qualityButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.upload_quality.title", comment: ""), accessibilityValue: qualityDetail.text, target: self, action: #selector(uploadQualityRowTapped))
        uploadQualityRowButton = qualityButton
        rows.append(makeSettingsTappableRow(content: qualityContent, button: qualityButton))
        rows.append(BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.autoplay_live_photo", comment: ""), detail: NSLocalizedString("settings.livephoto_autoplay_detail", comment: ""), isOn: BearyLivePhotoAutoplay.isEnabled, iconName: "icon_play", paperStyle: true, target: self, action: #selector(autoplaySwitchChanged(_:))).row)
        // 节日飘落开关（2026-12-15 Li 定版）：默认开，节日当天首次进
        // 时间线飘一次；无现成图标不硬凑（图标须先与现有对过再定）。
        let festivalFallSwitch = BearySettingsUI.makeSwitchRow(title: NSLocalizedString("settings.festival_fall.title", comment: ""), detail: NSLocalizedString("settings.festival_fall.detail", comment: ""), isOn: BearyFestivalFallSettings.isEnabled, paperStyle: true, target: self, action: #selector(festivalFallSwitchChanged(_:)))
        festivalFallToggle = festivalFallSwitch.toggle
        rows.append(festivalFallSwitch.row)
        // 恢复默认（D9 增量）：个性化卡末行，也能搜到；只覆盖
        // 个性化／通用一组，确认后才动（见 restoreDefaultsTapped）。
        rows.append(makeRestoreDefaultsRow())
        let group = BearySettingsUI.makeGroupCard(title: NSLocalizedString("settings.personalize.title", comment: ""), rows: rows, paperStyle: true)
        personalizeWrap.addArrangedSubview(group.card)
    }

    @objc func festivalFallSwitchChanged(_ sender: UISwitch) {
        BearyFestivalFallSettings.setEnabled(sender.isOn)
    }

    // MARK: - 恢复默认（D9 增量，只覆盖个性化／通用一组）

    /// 个性化卡末行入口：不借 icon_refresh（它在设置页表同步，借来
    /// 会撞义），与清除本机数据行同口径无图标。
    func makeRestoreDefaultsRow() -> UIView {
        let content = makeRow(title: NSLocalizedString("settings.restore_defaults.title", comment: ""), showChevron: true)
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.restore_defaults.title", comment: ""), target: self, action: #selector(restoreDefaultsTapped))
        return makeSettingsTappableRow(content: content, button: button)
    }

    @objc func restoreDefaultsTapped() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.restore_defaults.title", comment: ""), message: NSLocalizedString("settings.restore_defaults.message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.restore_defaults.action", comment: ""), style: .default, handler: { [weak self] in
                self?.performRestoreDefaults()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel, handler: nil),
        ])
    }

    /// 只动个性化／通用：主题跟随系统、桌面图标默认（圣诞期回戴帽
    /// 默认）、图片排版横列、节日飘落开；通知三项回默认（写日记
    /// 提醒与回收站到期开、那年今日关，与设置同步默认值同口径）、
    /// 音效开、振动开、语言跟随系统。账号／同步／隐私／数据一律
    /// 不碰。原行开关与桌面图标选中态就地刷新，不重建卡；语言
    /// 切换会重建根界面，放最后做。
    private func performRestoreDefaults() {
        guard !BearySettingsIconChange.shared.isPending else { return }
        applyWeekChoice(0)
        BearyTheme.apply(mode: "system", window: view.window)
        BearyImageLayout.setCurrent(.row)
        BearyFestivalFallSettings.setEnabled(true)
        festivalFallToggle?.setOn(true, animated: false)
        for kind in BearyLocalNotifications.Kind.allCases {
            BearyLocalNotifications.shared.setEnabled(kind.defaultEnabled, for: kind)
        }
        BearySoundPlayer.setEnabled(true)
        soundToggle?.setOn(true, animated: false)
        BearyHaptics.setEnabled(true)
        hapticsToggle?.setOn(true, animated: false)
        refreshPersonalizeRowDetails()
        refreshGeneralRowDetails()
        let current = UIApplication.shared.alternateIconName
        // Preserve the existing default/seasonal equivalence; a custom icon
        // requires an actual system receipt before the full restore succeeds.
        let target: String? = (current == nil || current == BearyChristmasHat.alternateIconName)
            ? current : (BearyChristmasHat.isChristmasPeriod ? BearyChristmasHat.alternateIconName : nil)
        let window = view.window
        let scene = window?.windowScene
        requestSettingsIcon(target) { [weak window, weak scene] outcome in
            // Language may have rebuilt the root by the time the icon receipt
            // arrives. Show the actual result in the initiating scene only.
            DispatchQueue.main.async {
                guard let window, let scene, window.windowScene === scene,
                      scene.activationState == .foregroundActive || scene.activationState == .foregroundInactive else { return }
                let message = outcome == .failed
                    ? NSLocalizedString("common.operation_failed_retry", comment: "")
                    : NSLocalizedString("settings.restore_defaults.done", comment: "")
                BearyToast.show(in: window, message: message)
            }
        }
        if BearyAppLanguage.mode != .system {
            BearyAppLanguage.setMode(.system)
        }
    }

    /// Shared path for the two manual Settings actions. Receipt bookkeeping
    /// must not depend on the prior controller surviving a language rebuild.
    private func requestSettingsIcon(_ target: String?, completion: @escaping (BearySettingsIconChange.Outcome) -> Void) {
        let app = UIApplication.shared
        let scene = viewIfLoaded?.window?.windowScene
        BearySettingsIconChange.shared.start(target: target, current: { app.alternateIconName },
             canChange: app.supportsAlternateIcons,
             request: { name, reply in app.setAlternateIconName(name, completionHandler: reply) }) { [weak scene] outcome in
            if outcome == .changed { BearyChristmasHat.noteManualIconSelection() }
            // Only a currently visible Settings page in the initiating scene
            // may refresh. The event carries no old icon payload: re-read UIKit.
            if let scene { BearyBroadcast.post(name: BearySettingsIconChange.didFinishNotification, object: scene) }
            completion(outcome)
        }
    }

    /// 自定义图标款式表：alternateName 为 nil 即默认官方图标；
    /// previewName 是设置页预览图（appiconset 本身读不回 UIImage）；
    /// 默认与蜡笔水粉免费，其余 Plus（2026-12-22 Li 定：名称后不加 Plus，
    /// 未开通时预览模糊＋居中锁，点按进 Plus 页；开通后清晰无锁）。
    private var appIconOptions: [(alternateName: String?, previewName: String, titleKey: String, isPlus: Bool)] {
        [
            (nil, "app_icon_preview_default", "settings.app_icon.default", false),
            ("AppIconCrayon", "app_icon_preview_crayon", "settings.app_icon.crayon", false),
            ("AppIconBlueprint", "app_icon_preview_blueprint", "settings.app_icon.blueprint", true),
            ("AppIconPixel", "app_icon_preview_pixel", "settings.app_icon.pixel", true),
            ("AppIconDoodle", "app_icon_preview_doodle", "settings.app_icon.doodle", true),
            ("AppIconKids", "app_icon_preview_kids", "settings.app_icon.kids", true),
            ("AppIconSticker", "app_icon_preview_sticker", "settings.app_icon.sticker", true),
            // 圣诞不是手动款（2026-12-17 Li 定）：节日期间默认图标
            // 自动戴帽、节后自动摘，列表里不挂圣诞项；自动戴帽时
            // 默认格保持选中、预览换戴帽版（见 isCurrentAppIcon）。
        ]
    }

    /// 当前图标是否算这一格选中：自动戴帽期间 alternate 名是圣诞款，
    /// 仍算默认格选中，不出现无选中格。
    private func isCurrentAppIcon(_ option: (alternateName: String?, previewName: String, titleKey: String, isPlus: Bool), current: String?) -> Bool {
        option.alternateName == current
            || (option.alternateName == nil && current == BearyChristmasHat.alternateIconName)
    }

    /// 默认格预览图随实际图标走：正戴帽显戴帽版，否则默认版
    /// （圣诞期手动摘帽后立刻换回，不等重进设置页）。
    private func appIconPreviewName(_ option: (alternateName: String?, previewName: String, titleKey: String, isPlus: Bool), current: String?) -> String {
        if option.alternateName == nil, current == BearyChristmasHat.alternateIconName {
            return "app_icon_preview_christmas"
        }
        return option.previewName
    }

    /// 自定义图标行：标题＋横向滚动一排（图标 60、名称在下，选中橙描边）。
    /// 点击就换：直接 setAlternateIconName，系统自带确认弹窗删不掉；
    /// 成功才移描边，失败保持原选中态。
    func makeAppIconRow() -> UIView {
        let title = BearySettingsUI.makeLabel(font: BearyDynamicType.secondarySemiboldFont(), color: BearyColors.ink)
        title.text = NSLocalizedString("settings.app_icon.title", comment: "")
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = BearySpace.md
        stack.alignment = .top
        let current = UIApplication.shared.alternateIconName
        renderedAppIconName = current
        appIconButtons = appIconOptions.enumerated().map { index, option in
            makeAppIconItem(option, index: index, isCurrent: isCurrentAppIcon(option, current: current))
        }
        appIconButtons.forEach { stack.addArrangedSubview($0) }
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        let row = UIStackView(arrangedSubviews: [title, scroll])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .vertical
        row.spacing = BearySpace.md
        row.alignment = .fill
        return row
    }

    /// Plus 图标是否锁着：Plus 项且当前账号用不了 Plus 才锁（开通后
    /// 清晰无锁；已选 Plus 图标到期同理回锁态，点按进 Plus 页续费）。
    private func isAppIconLocked(_ option: (alternateName: String?, previewName: String, titleKey: String, isPlus: Bool)) -> Bool {
        option.isPlus && !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
    }

    private func appIconSubview(_ identifier: String, in view: UIView) -> UIView? {
        if view.accessibilityIdentifier == identifier { return view }
        for subview in view.subviews {
            if let hit = appIconSubview(identifier, in: subview) { return hit }
        }
        return nil
    }

    /// 锁态落到一格：模糊层与锁徽章同显同隐，无障碍名补已上锁＋
    /// 开通提示（可见名称只写风格名，不加 Plus 字）。
    private func applyAppIconLockState(to button: UIButton) {
        let option = appIconOptions[button.tag]
        let locked = isAppIconLocked(option)
        appIconSubview("appIconLockBlur", in: button)?.isHidden = !locked
        appIconSubview("appIconLockBadge", in: button)?.isHidden = !locked
        let name = NSLocalizedString(option.titleKey, comment: "")
        if locked {
            button.accessibilityLabel = [name, NSLocalizedString("diary.locked.accessibility_label", comment: "")].joined(separator: "，")
            button.accessibilityHint = NSLocalizedString("widget.locked.action", comment: "")
        } else {
            button.accessibilityLabel = name
            button.accessibilityHint = nil
        }
    }

    /// 回设置页重算锁态（刚开通／恢复购买／到期后不留旧模糊与锁）。
    func refreshAppIconLockStates() {
        appIconButtons.forEach { applyAppIconLockState(to: $0) }
    }

    private func makeAppIconItem(_ option: (alternateName: String?, previewName: String, titleKey: String, isPlus: Bool), index: Int, isCurrent: Bool) -> UIButton {
        let name = NSLocalizedString(option.titleKey, comment: "")
        let imageView = UIImageView(image: UIImage(named: appIconPreviewName(option, current: UIApplication.shared.alternateIconName)))
        imageView.translatesAutoresizingMaskIntoConstraints = false
        imageView.contentMode = .scaleAspectFill
        imageView.accessibilityIdentifier = "appIconPreviewImage"
        imageView.isAccessibilityElement = false
        // 预览容器：图＋模糊＋锁＋选中环分层，模糊盖图不盖环与锁。
        let preview = UIView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.clipsToBounds = true
        preview.layer.cornerRadius = BearyCorners.single
        preview.addSubview(imageView)
        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
        blur.translatesAutoresizingMaskIntoConstraints = false
        blur.accessibilityIdentifier = "appIconLockBlur"
        blur.isUserInteractionEnabled = false
        preview.addSubview(blur)
        let badge = UIView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.accessibilityIdentifier = "appIconLockBadge"
        badge.backgroundColor = BearyColors.imageScrim
        badge.layer.cornerRadius = 999
        badge.isUserInteractionEnabled = false
        let lock = BearyIconImageView.make(
            image: BearyFeedIconCache.image(named: "icon_lock", pointSize: 15),
            tintColor: .white)
        lock.isAccessibilityElement = false
        badge.addSubview(lock)
        preview.addSubview(badge)
        let ring = UIView()
        ring.translatesAutoresizingMaskIntoConstraints = false
        ring.accessibilityIdentifier = "appIconSelectionRing"
        ring.isUserInteractionEnabled = false
        ring.layer.cornerRadius = BearyCorners.single
        ring.layer.borderWidth = 2
        ring.layer.bearyDynamicBorderColor = isCurrent ? BearyColors.deepOrangeText : nil
        preview.addSubview(ring)
        let label = BearySettingsUI.makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, alignment: .center)
        label.text = name
        let content = UIStackView(arrangedSubviews: [preview, label])
        content.translatesAutoresizingMaskIntoConstraints = false
        content.axis = .vertical
        content.spacing = BearySpace.sm
        content.alignment = .center
        content.isUserInteractionEnabled = false
        let button = UIButton(type: .custom)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.tag = index
        if isCurrent { button.accessibilityTraits.insert(.selected) }
        button.addSubview(content)
        button.addTarget(self, action: #selector(appIconItemTapped(_:)), for: .touchUpInside)
        button.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 60),
            preview.heightAnchor.constraint(equalToConstant: 60),
            imageView.topAnchor.constraint(equalTo: preview.topAnchor),
            imageView.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            imageView.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            imageView.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
            blur.topAnchor.constraint(equalTo: preview.topAnchor),
            blur.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            blur.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
            badge.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            badge.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            badge.widthAnchor.constraint(equalToConstant: 28),
            badge.heightAnchor.constraint(equalToConstant: 28),
            lock.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            lock.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            lock.widthAnchor.constraint(equalToConstant: 15),
            lock.heightAnchor.constraint(equalToConstant: 15),
            ring.topAnchor.constraint(equalTo: preview.topAnchor),
            ring.leadingAnchor.constraint(equalTo: preview.leadingAnchor),
            ring.trailingAnchor.constraint(equalTo: preview.trailingAnchor),
            ring.bottomAnchor.constraint(equalTo: preview.bottomAnchor),
            content.topAnchor.constraint(equalTo: button.topAnchor),
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: button.bottomAnchor),
            // UI 审查二轮 A7：固定宽 76 改最小宽，名称 intrinsic 更宽时
            // （大字号／英文长名）入口随字变宽，横滚排布不挤爆；
            // 默认中文名宽小于 76，视觉不变。
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
        ])
        applyAppIconLockState(to: button)
        return button
    }

    @objc func appIconItemTapped(_ sender: UIButton) {
        guard !BearySettingsIconChange.shared.isPending else { return }
        let option = appIconOptions[sender.tag]
        if option.isPlus, !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            openPlusPage()
            return
        }
        // 已是这一格（含季节内默认格正戴帽）点按无动作，别先摘帽
        // 再被回前台对齐戴回、连弹两次系统弹窗。
        guard !isCurrentAppIcon(option, current: UIApplication.shared.alternateIconName) else { return }
        // 季节内选默认图标即戴帽（2026-12-18 Li 定）：直接切圣诞款，
        // 一次系统弹窗到位，不先切默认再自动戴帽连弹两次。
        let targetName = (option.alternateName == nil && BearyChristmasHat.isChristmasPeriod)
            ? BearyChristmasHat.alternateIconName
            : option.alternateName
        let scene = view.window?.windowScene
        requestSettingsIcon(targetName) { [weak self, weak scene] outcome in
            guard let self, let scene, let view = self.viewIfLoaded, view.window?.windowScene === scene else { return }
            if outcome == .failed {
                BearyToast.show(in: view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
            }
        }
    }

    @objc func handleSettingsIconReceipt(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene,
              viewIfLoaded?.window?.windowScene === scene else { return }
        refreshAppIconProjection()
    }

    /// Appearance and receipts share the fresh UIKit projection; skip image
    /// crossfades when the actual icon is unchanged, but always refresh locks.
    func refreshAppIconProjection() {
        guard let first = appIconButtons.first else { return }
        let current = UIApplication.shared.alternateIconName
        guard current != renderedAppIconName else {
            refreshAppIconLockStates()
            return
        }
        refreshAppIconSelection(from: first, current: current)
    }

    /// 换图标成功后把橙描边与选中无障碍态移到当前款（同排按钮逐个刷）。
    private func refreshAppIconSelection(from tapped: UIButton, current: String?) {
        guard let stack = tapped.superview as? UIStackView else { return }
        renderedAppIconName = current
        for case let button as UIButton in stack.arrangedSubviews {
            let option = appIconOptions[button.tag]
            let isCurrent = isCurrentAppIcon(option, current: current)
            if let imageView = appIconSubview("appIconPreviewImage", in: button) as? UIImageView {
                BearyMotion.crossfade(imageView) {
                    imageView.image = UIImage(named: self.appIconPreviewName(option, current: current))
                }
            }
            appIconSubview("appIconSelectionRing", in: button)?.layer.bearyDynamicBorderColor =
                isCurrent ? BearyColors.deepOrangeText : nil
            applyAppIconLockState(to: button)
            if isCurrent {
                button.accessibilityTraits.insert(.selected)
            } else {
                button.accessibilityTraits.remove(.selected)
            }
        }
    }

    /// 主题行图标名（随档位：跟随系统 theme_auto／浅色 sun／深色 moon）。
    func themeRowIconName() -> String {
        switch BearyTheme.mode {
        case "light": return "icon_sun"
        case "dark": return "icon_moon"
        default: return "icon_theme_auto"
        }
    }

    /// 主题行尾文案（与主题选择框选项同词：跟随系统／浅色模式／深色模式）。
    func themeRowDetailText() -> String {
        switch BearyTheme.mode {
        case "light": return NSLocalizedString("settings.theme.light_mode", comment: "")
        case "dark": return NSLocalizedString("settings.theme.dark_mode", comment: "")
        default: return NSLocalizedString("settings.theme.follow_system", comment: "")
        }
    }

    /// 语言行尾文案（与选择框选项同词：跟随系统／简体中文／English）。
    func languageRowDetailText() -> String {
        switch BearyAppLanguage.mode {
        case .system: return NSLocalizedString("settings.language.follow_system", comment: "")
        case .mainland: return NSLocalizedString("settings.language.mainland_china", comment: "")
        case .english: return "English"
        }
    }

    /// 刷新通用卡行尾文案（语言在选择框里改，选完即跟上）。
    func refreshGeneralRowDetails() {
        if let languageDetailLabel = languageDetailLabel { BearyLabelFade.setText(languageRowDetailText(), on: languageDetailLabel, duration: BearyMotion.micro) }
        languageRowButton?.accessibilityValue = languageDetailLabel?.text
    }

    /// 刷新个性化卡行尾文案（主题／图片排版在选择框里改，选完即跟上）。
    private func weekStartName(_ choice: Int) -> String {
        guard (1...7).contains(choice) else {
            return NSLocalizedString("settings.theme.follow_system", comment: "")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = BearyLocalizedDate.locale
        let names = BearyLocalizedDate.isChinese ? calendar.shortWeekdaySymbols : calendar.standaloneWeekdaySymbols
        return names[choice - 1]
    }

    @objc private func refreshWeekChoice() {
        let value = weekStartName(BearyBeijingDay.weekStartChoice)
        weekStartDetail?.text = value
        weekStartButton?.accessibilityValue = value
    }

    private func applyWeekChoice(_ choice: Int) {
        guard (0...7).contains(choice), choice != BearyBeijingDay.weekStartChoice else { return }
        if choice == 0 {
            UserDefaults.standard.removeObject(forKey: BearyBeijingDay.weekStartKey)
        } else {
            UserDefaults.standard.set(choice, forKey: BearyBeijingDay.weekStartKey)
        }
        BearyBroadcast.post(name: BearyBeijingDay.weekChoiceChanged, object: nil)
    }

    @objc private func weekStartTapped() {
        let current = BearyBeijingDay.weekStartChoice
        let actions = [0, 2, 3, 4, 5, 6, 7, 1].map { choice in
            BearyConfirmSheet.Action(title: weekStartName(choice), style: .default, handler: { [weak self] in
                self?.applyWeekChoice(choice)
            }, isSelected: choice == current)
        }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.week_start.title", comment: ""),
                               message: nil, actions: actions, illustration: .calendar)
    }

    func refreshPersonalizeRowDetails() {
        refreshWeekChoice()
        if let themeDetailLabel = themeDetailLabel { BearyLabelFade.setText(themeRowDetailText(), on: themeDetailLabel, duration: BearyMotion.micro) }
        themeRowIconView?.image = BearyIconImages.image(named: themeRowIconName(), pointSize: 18)
        if let imageLayoutDetailLabel = imageLayoutDetailLabel { BearyLabelFade.setText(imageLayoutRowDetailText(), on: imageLayoutDetailLabel, duration: BearyMotion.micro) }
        themeRowButton?.accessibilityValue = themeDetailLabel?.text
        imageLayoutRowButton?.accessibilityValue = imageLayoutDetailLabel?.text
        refreshUploadQualityRowDetail()
        refreshAppIconProjection()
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
                self?.imageLayoutRowButton?.accessibilityValue = self?.imageLayoutDetailLabel?.text
            }, isSelected: current == .row),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.image_layout.grid", comment: ""), style: .default, handler: { [weak self] in
                BearyImageLayout.setCurrent(.grid)
                self?.imageLayoutDetailLabel?.text = self?.imageLayoutRowDetailText()
                self?.imageLayoutRowButton?.accessibilityValue = self?.imageLayoutDetailLabel?.text
            }, isSelected: current == .grid),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.image_layout.carousel", comment: ""), style: .default, handler: { [weak self] in
                BearyImageLayout.setCurrent(.carousel)
                self?.imageLayoutDetailLabel?.text = self?.imageLayoutRowDetailText()
                self?.imageLayoutRowButton?.accessibilityValue = self?.imageLayoutDetailLabel?.text
            }, isSelected: current == .carousel),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.image_layout.title", comment: ""), message: NSLocalizedString("settings.image_layout.choose_message", comment: ""), actions: actions)
    }

    /// 主题改底部选择框（图片排版同款，选中橙勾），不再占子页。
    @objc func openThemeSettingsPage() {
        let mode = BearyTheme.mode
        let options: [(title: String, mode: String)] = [
            (NSLocalizedString("settings.theme.follow_system", comment: ""), "system"),
            (NSLocalizedString("settings.theme.light_mode", comment: ""), "light"),
            (NSLocalizedString("settings.theme.dark_mode", comment: ""), "dark"),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.theme.title", comment: ""), message: nil, actions: options.map { option in
            var action = BearyConfirmSheet.Action(title: option.title, style: .default, handler: { [weak self] in
                guard let self = self else { return }
                BearyTheme.apply(mode: option.mode, window: self.view.window)
                self.refreshPersonalizeRowDetails()
            }, isSelected: mode == option.mode)
            switch option.mode {
            case "dark": action.previewStyle = .dark
            case "light": action.previewStyle = .light
            default: action.previewStyle = .unspecified
            }
            return action
        }, illustration: .theme)
    }

    /// 语言改底部选择框（图片排版同款，选中橙勾），不再占子页；
    /// 切换即时生效口径不变（见 BearyAppLanguage）。
    @objc func openLanguageSettingsPage() {
        let mode = BearyAppLanguage.mode
        let options: [(title: String, mode: BearyAppLanguage.Mode)] = [
            (NSLocalizedString("settings.language.follow_system", comment: ""), .system),
            (NSLocalizedString("settings.language.mainland_china", comment: ""), .mainland),
            ("English", .english),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.language.title", comment: ""), message: NSLocalizedString("settings.language.footer_note", comment: ""), actions: options.map { option in
            BearyConfirmSheet.Action(title: option.title, style: .default, handler: { [weak self] in
                BearyAppLanguage.setMode(option.mode)
                self?.refreshGeneralRowDetails()
            }, isSelected: mode == option.mode)
        })
    }

    @objc func openEditorSettingsPage() {
        guard viewIfLoaded?.window != nil, !isPresentingSettingsPage,
              presentedViewController == nil, !BearyMotion.isPageTransitionActive(self) else { return }
        // 只挡加载、收键盘期间的同步重入。随后由 UIKit 的呈现关系挡连点，
        // 不依赖转场完成回调解锁，取消或呈现失败后仍能重试。
        isPresentingSettingsPage = true
        defer { isPresentingSettingsPage = false }
        BearySystemSheet.present(BearyEditorSettingsViewController(), from: self)
    }

    @objc func openNotificationSettingsPage() {
        let vc = BearyNotificationSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }

    func presentSettingsPage(_ vc: UIViewController) {
        guard viewIfLoaded?.window != nil, !isBeingDismissed,
              !isPresentingSettingsPage, presentedViewController == nil,
              !BearyMotion.isPageTransitionActive(self) else { return }
        isPresentingSettingsPage = true
        // 与编辑器设置一致：锁仅覆盖同步配置与 present 调用。
        // UIKit 可能拒绝呈现而不调用 completion；否则所有共用入口会永久锁住。
        // 呈现开始后由 presentedViewController/transition guard 阻止重复点击。
        defer { isPresentingSettingsPage = false }
        // 全站返回手势补齐：设置子页（诊断、反馈、许愿墙、Plus 明细、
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
        present(vc, animated: BearyMotion.animated(true)) { [weak vc] in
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

    @objc func hapticsSwitchValueChanged(_ sender: UISwitch) {
        BearyHaptics.setEnabled(sender.isOn)
        // 开启瞬间给一次 selection 确认手感（关时门控已关、自然无震）。
        if sender.isOn { BearyHaptics.selection() }
    }

    @objc func soundSwitchValueChanged(_ sender: UISwitch) {
        BearySoundPlayer.setEnabled(sender.isOn)
        // 第三轮审计 14：重新开启音效时补一次预热（启动时因关闭而跳过时，
        // 一次门控尚未消耗；已预热过时本调用是空操作）。
        if sender.isOn {
            BearySoundPlayer.prewarmAll()
        }
    }


    /// 94 包：诊断日志专门页（与设置页同款淡入 + 上移；chrome 不在时退系统过渡）。
    @objc func openDiagnosticsPage() {
        let vc = BearyDiagnosticsViewController()
        vc.modalPresentationStyle = .fullScreen
        vc.transitioningDelegate = SceneDelegate.chrome?.fadeRiseTransitionDelegate
        presentSettingsPage(vc)
    }
}
