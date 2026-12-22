import UIKit
import AuthenticationServices
import CoreLocation

// ===== 设置页重组（2026-11-19 七组版）：新子页 =====
// 语言／存储／数据用量／隐私／安全／通知各一页，
// 均走 BearySettingsSubpageViewController 壳（顶栏关闭＋居中标题＋滚动内容列）。
// 行样式与设置主页一致（卡内标题 12 灰、行上下 14、左右 16、行间 1px 线）。

// MARK: - 子页共用小件

/// 子页共用小件一律走 BearySettingsUI 共享工厂（审查批3条47/48/50）；
/// 本文件只留同名薄委托，保各子页调用点不变。按压走 buttonAlpha 档
/// （alpha 0.55 现行值），与主页 rowGesture 档统一待预览。
func bearySettingsRowChevron() -> UIImageView {
    BearySettingsUI.makeRowChevron()
}

func bearySettingsRowSpacer() -> UIView {
    BearySettingsUI.makeRowSpacer()
}

func bearySettingsTappableRow(content: UIView, button: UIButton) -> UIView {
    BearySettingsUI.makeTappableRow(content: content, button: button, pressStyle: .buttonAlpha)
}

/// 可点行便捷重载（审查批3 G组 95）：覆盖钮在内部造，调用方只传
/// 内容、读屏标签／值／traits、tag 与动作，不再各抄裸钮样板。
/// 钮的形态与原手造一致（.custom、无标题），按压反馈由
/// bearySettingsTappableRow 统一挂。
func bearySettingsTappableRow(
    content: UIView,
    accessibilityLabel: String,
    accessibilityValue: String? = nil,
    accessibilityTraits: UIAccessibilityTraits? = nil,
    tag: Int = 0,
    target: Any?,
    action: Selector
) -> UIView {
    let button = UIButton(type: .custom)
    button.accessibilityLabel = accessibilityLabel
    button.accessibilityValue = accessibilityValue
    if let accessibilityTraits = accessibilityTraits {
        button.accessibilityTraits = accessibilityTraits
    }
    button.tag = tag
    button.addTarget(target, action: action, for: .touchUpInside)
    return bearySettingsTappableRow(content: content, button: button)
}

/// 导航行内容（标题＋行尾文案＋右箭头），供各子页复用。
func bearySettingsNavContent(title: String, detail: String?) -> UIStackView {
    BearySettingsUI.makeNavContent(title: title, detail: detail)
}

func bearySettingsSwitchContent(title: String, detail: String?, isOn: Bool, target: Any?, action: Selector) -> (row: UIStackView, toggle: UISwitch) {
    BearySettingsUI.makeSwitchRow(title: title, detail: detail, isOn: isOn, lineBreakMode: .byTruncatingTail, target: target, action: action)
}

func bearySettingsOptionContent(title: String, isSelected: Bool) -> UIStackView {
    BearySettingsUI.makeOptionContent(title: title, isSelected: isSelected)
}

// MARK: - 语言子页

/// 语言：跟随系统、中国大陆、English 三档；跟随系统即跟随系统语言，
/// 中国大陆即强制简体中文，English 即强制英文。切换即时生效（Bundle 覆盖＋重建根界面，
/// 见 BearyAppLanguage；SceneDelegate 监听广播重建）。
/// 设置页入口已改底部选择框（2026-12-15 五组版）；本页只留给
/// 截图测试路由（BearyChromePages .settingsLanguage），不删类
/// 是为不打破截图用例。
final class BearyLanguageSettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: NSLocalizedString("settings.language.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let mode = BearyAppLanguage.mode
        let systemRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: NSLocalizedString("settings.language.follow_system", comment: ""), isSelected: mode == .system), button: optionButton(title: NSLocalizedString("settings.language.follow_system", comment: ""), isSelected: mode == .system, action: #selector(systemTapped)))
        let mainlandRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: NSLocalizedString("settings.language.mainland_china", comment: ""), isSelected: mode == .mainland), button: optionButton(title: NSLocalizedString("settings.language.mainland_china", comment: ""), isSelected: mode == .mainland, action: #selector(mainlandTapped)))
        let englishRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: "English", isSelected: mode == .english), button: optionButton(title: "English", isSelected: mode == .english, action: #selector(englishTapped)))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [systemRow, mainlandRow, englishRow]))
        // 收尾说明：三行之后不再留大段空白（C-40/41），安静一行字收尾。
        let footerNote = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        footerNote.text = NSLocalizedString("settings.language.footer_note", comment: "")
        contentStack.addArrangedSubview(footerNote)
    }

    private func optionButton(title: String, isSelected: Bool, action: Selector) -> UIButton {
        // polish-p3-2：选项裸按钮绑标题标签，选中态加 selected trait（不只靠对勾）。
        let button = BearySettingsUI.makeCoverButton(accessibilityLabel: title, target: self, action: action)
        button.accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        return button
    }

    @objc private func systemTapped() {
        BearyAppLanguage.setMode(.system)
        render()
    }

    @objc private func mainlandTapped() {
        BearyAppLanguage.setMode(.mainland)
        render()
    }

    @objc private func englishTapped() {
        BearyAppLanguage.setMode(.english)
        render()
    }
}

// MARK: - 管理存储页

/// 彩色存储条：四段按各分类占 App 总量的比例排布（X 管理存储页同款）。
private final class BearyStorageBarView: UIView {
    private var segments: [(color: UIColor, fraction: CGFloat)] = []

    func setSegments(_ segments: [(color: UIColor, fraction: CGFloat)]) {
        self.segments = segments
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        subviews.forEach { $0.removeFromSuperview() }
        guard bounds.width > 0 else { return }
        var x: CGFloat = 0
        for segment in segments where segment.fraction > 0 {
            let width = bounds.width * segment.fraction
            let view = UIView(frame: CGRect(x: x, y: 0, width: width, height: bounds.height))
            view.backgroundColor = segment.color
            addSubview(view)
            x += width
        }
    }
}

/// 存储空间：顶部“已使用 / 总容量”＋彩色存储条＋图例，下面带
/// 真实大小的行，红色“清除缓存”（点按有后果确认），底部修复
/// 数据（2026-12-15 收进本页；上传画质／自动播放实况已挪到
/// 设置页数据与同步组）。
final class BearyStorageSettingsViewController: BearySettingsSubpageViewController {
    private var measurement: BearyStorageMeter.Measurement?
    private var isClearing = false
    private var isRepairing = false
    private let repairButton = UIButton(type: .custom)
    private var repairEdgeDismiss: BearyEdgeDismissController?

    init() { super.init(title: NSLocalizedString("settings.storage_space.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let measured = BearyStorageMeter.measure()
            DispatchQueue.main.async {
                self?.measurement = measured
                self?.render()
            }
        }
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let m = measurement
        let usedText = m.map { BearyStorageMeter.formatted(bytes: $0.appTotal) } ?? "–"
        let totalText = m.map { BearyStorageMeter.formatted(bytes: $0.deviceTotal) } ?? "–"
        let usedTitle = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        usedTitle.text = NSLocalizedString("settings.storage.used_label", comment: "")
        usedTitle.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let usedValue = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        usedValue.text = "\(usedText) / \(totalText)"
        usedValue.textAlignment = .right
        let usedRow = UIStackView(arrangedSubviews: [usedTitle, usedValue])
        usedRow.axis = .horizontal
        usedRow.spacing = BearySpace.md
        usedRow.alignment = .center
        let bar = BearyStorageBarView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.backgroundColor = BearyColors.surface2
        bar.layer.cornerRadius = 4
        bar.clipsToBounds = true
        NSLayoutConstraint.activate([bar.heightAnchor.constraint(equalToConstant: 8)])
        // 用量条按 App 内三类占比画满，与条下标注一致；「已使用」行仍报
        // App 用量／设备总量。
        if let m = m, m.appTotal > 0 {
            let total = CGFloat(m.appTotal)
            bar.setSegments([
                (BearyColors.blue, CGFloat(m.media) / total),
                (BearyColors.orange, CGFloat(m.data) / total),
                (BearyColors.gray, CGFloat(m.other) / total),
            ])
            // polish-p3-4: the bar reports the three shares to VoiceOver.
            bar.isAccessibilityElement = true
            bar.accessibilityLabel = NSLocalizedString("settings.storage.in_app_share", comment: "")
            bar.accessibilityValue = [(NSLocalizedString("settings.storage.media", comment: ""), m.media), (NSLocalizedString("settings.storage.data", comment: ""), m.data), (NSLocalizedString("settings.storage.other", comment: ""), m.other)]
                .map { "\($0.0) \(Int((Double($0.1) / Double(m.appTotal) * 100).rounded()))%" }
                .joined(separator: "，")
        }
        let legend = legendStack(segments: [
            (NSLocalizedString("settings.storage.media", comment: ""), BearyColors.blue),
            (NSLocalizedString("settings.storage.data", comment: ""), BearyColors.orange),
            (NSLocalizedString("settings.storage.other", comment: ""), BearyColors.gray),
        ], bytes: [m?.media ?? 0, m?.data ?? 0, m?.other ?? 0], sizeTexts: [
            m.map { BearyStorageMeter.formatted(bytes: $0.media) } ?? "–",
            m.map { BearyStorageMeter.formatted(bytes: $0.data) } ?? "–",
            m.map { BearyStorageMeter.formatted(bytes: $0.other) } ?? "–",
        ])
        // 条下标：色段的相对比例是 App 内三类的占比，不是设备总量的占比。
        let shareCaption = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        shareCaption.text = NSLocalizedString("settings.storage.in_app_share", comment: "")
        let topStack = UIStackView(arrangedSubviews: [usedRow, bar, shareCaption, legend])
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topStack.axis = .vertical
        topStack.spacing = BearySpace.md
        topStack.alignment = .fill
        let topCard = UIView()
        topCard.translatesAutoresizingMaskIntoConstraints = false
        topCard.backgroundColor = BearyColors.surface1
        topCard.layer.cornerRadius = BearyCorners.single
        topCard.clipsToBounds = true
        topCard.addSubview(topStack)
        NSLayoutConstraint.activate([
            topStack.topAnchor.constraint(equalTo: topCard.topAnchor, constant: 16),
            topStack.leadingAnchor.constraint(equalTo: topCard.leadingAnchor, constant: 16),
            topStack.trailingAnchor.constraint(equalTo: topCard.trailingAnchor, constant: -16),
            topStack.bottomAnchor.constraint(equalTo: topCard.bottomAnchor, constant: -16),
        ])
        contentStack.addArrangedSubview(topCard)
        let rows: [UIView] = [
            sizeRow(title: NSLocalizedString("settings.storage.media", comment: ""), sizeText: m.map { BearyStorageMeter.formatted(bytes: $0.media) } ?? "–"),
            sizeRow(title: NSLocalizedString("settings.storage.data", comment: ""), sizeText: m.map { BearyStorageMeter.formatted(bytes: $0.data) } ?? "–"),
            sizeRow(title: NSLocalizedString("settings.storage.other", comment: ""), sizeText: m.map { BearyStorageMeter.formatted(bytes: $0.other) } ?? "–"),
        ]
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        let clearButton = BearyHit44Button(type: .system)
        clearButton.translatesAutoresizingMaskIntoConstraints = false
        clearButton.setTitle(NSLocalizedString("settings.storage.clear_all_title", comment: ""), for: .normal)
        clearButton.setTitleColor(BearyColors.destructiveText, for: .normal)
        clearButton.titleLabel?.font = BearyDynamicType.buttonSmallFont()
        clearButton.titleLabel?.adjustsFontForContentSizeCategory = true
        clearButton.layer.borderWidth = 0
        clearButton.backgroundColor = BearyColors.surface2
        clearButton.layer.cornerRadius = BearyCorners.single
        clearButton.addTarget(self, action: #selector(clearButtonTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        clearButton.isEnabled = !isClearing && (m?.appTotal ?? 0) > 0
        clearButton.alpha = clearButton.isEnabled ? 1 : 0.5
        // UI 审查二轮 A4：固定 36 改最小 36＋竖向内边距，大字号随字长高；
        // 默认 intrinsic（13pt 行高约 16＋上下 xs）小于 36，视觉不变，热区仍由 Hit44 扩到 44。
        clearButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.xs, left: 0, bottom: BearySpace.xs, right: 0)
        NSLayoutConstraint.activate([clearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)])
        contentStack.addArrangedSubview(clearButton)
        // 修复数据收进存储子页底部（2026-12-15 五组版）：点按先确认
        // 再跑，确认框写清后果；修复中行禁用，修完才解锁。
        let repairTitle = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0)
        repairTitle.text = NSLocalizedString("settings.repair.title", comment: "")
        let repairSubtitle = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        repairSubtitle.text = NSLocalizedString("settings.repair.subtitle", comment: "")
        let repairText = UIStackView(arrangedSubviews: [repairTitle, repairSubtitle])
        repairText.axis = .vertical
        repairText.spacing = BearySpace.xs
        repairText.alignment = .fill
        let repairContent = UIStackView(arrangedSubviews: [BearySettingsUI.makeRowIcon("icon_file_check"), repairText, bearySettingsRowSpacer(), bearySettingsRowChevron()])
        repairContent.axis = .horizontal
        repairContent.spacing = BearySpace.md
        repairContent.alignment = .center
        repairButton.accessibilityLabel = NSLocalizedString("settings.repair.title", comment: "")
        repairButton.removeTarget(self, action: #selector(repairRowTapped), for: .touchUpInside)
        repairButton.addTarget(self, action: #selector(repairRowTapped), for: .touchUpInside)
        repairButton.isEnabled = !isRepairing
        repairButton.alpha = isRepairing ? 0.5 : 1
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [bearySettingsTappableRow(content: repairContent, button: repairButton)]))
    }

    @objc private func repairRowTapped() {
        guard !isRepairing else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.repair.title", comment: ""), message: NSLocalizedString("settings.repair.confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.repair.confirm_action", comment: ""), style: .default, handler: { [weak self] in
                self?.startRepair()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    private func startRepair() {
        guard !isRepairing else { return }
        isRepairing = true
        render()
        let vc = BearyRepairDataViewController()
        vc.onFinished = { [weak self] in
            self?.isRepairing = false
            self?.render()
        }
        repairEdgeDismiss = bearyAttachFullscreenEdgeDismiss(to: vc)
        present(vc, animated: BearyMotion.animated(true))
    }

    /// Legend, one row per category: dot and name on the left, size
    /// right-aligned. bytes and sizeTexts line up with segments; zero-size
    /// categories are left out, and when all are zero (not measured yet)
    /// all three rows show so the legend is never empty. The name wraps
    /// instead of truncating at large text sizes; the size keeps its
    /// width and stays right-aligned.
    private func legendStack(segments: [(title: String, color: UIColor)], bytes: [Int64], sizeTexts: [String]) -> UIStackView {
        var rows: [UIView] = []
        let shown = bytes.indices.filter { bytes[$0] > 0 }
        let visible = shown.isEmpty ? Array(segments.indices) : shown
        for index in visible {
            let segment = segments[index]
            rows.append(BearySettingsUI.makeLegendRow(title: segment.title, color: segment.color, sizeText: sizeTexts[index]))
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        stack.alignment = .fill
        return stack
    }

    private func sizeRow(title: String, sizeText: String) -> UIView {
        BearySettingsUI.makeValueRow(title: title, sizeText: sizeText)
    }

    @objc private func clearButtonTapped() {
        guard !isClearing else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.storage.clear_all_title", comment: ""), message: NSLocalizedString("settings.storage.clear_all_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.clear", comment: ""), style: .destructive, handler: { [weak self] in
                self?.confirmClear()
            }),
        ])
    }

    private func confirmClear() {
        isClearing = true
        render()
        BearyStorageMeter.clearAllCaches { [weak self] measurement in
            guard let self = self else { return }
            self.isClearing = false
            self.measurement = measurement
            self.render()
        }
    }
}

// MARK: - 隐私页

/// 隐私：隐私遮罩、自动获取定位、自动获取天气。
final class BearyPrivacySettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: NSLocalizedString("settings.privacy.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 买完 Plus 返回即刷新（opt-B10）。存量保留口径（阶段3对表第3项，
        // 与 BearyAppLock.installShield 注释一致）：免费/到期进本页不清
        // 存储值——显示态为开关值 && Plus（见 render），实际停遮由
        // installShield 的门控负责；开通 Plus 后按原开关值自动恢复。
        render()
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        // 隐私遮罩是 Plus 功能：非 Plus 行内明标 Plus，点开开关进
        // Plus 页时看得出是门控、不是坏了（桌面图标同款标记口径）。
        let canUsePlus = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
        let (maskRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.mask_title", comment: ""), detail: canUsePlus ? nil : "Plus", isOn: BearyAppLockSettings.isMaskEnabled && canUsePlus, target: self, action: #selector(maskSwitchChanged(_:)))
        // 自动定位没系统权限时不显假开：开关态 = 偏好 && 已授权；
        // 权限被撤时读偏好即自动关档（见 BearyAutoFetch），恢复权限
        // 不自动复活，须在此再开。
        let locationAuthorized = CLLocationManager().authorizationStatus == .authorizedWhenInUse
            || CLLocationManager().authorizationStatus == .authorizedAlways
        let (autoLocationRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.auto_location_title", comment: ""), detail: NSLocalizedString("settings.privacy.auto_location_detail", comment: ""), isOn: BearyAutoFetch.isLocationEnabled && locationAuthorized, target: self, action: #selector(autoLocationSwitchChanged(_:)))
        let (autoWeatherRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.auto_weather_title", comment: ""), detail: NSLocalizedString("settings.privacy.auto_weather_detail", comment: ""), isOn: BearyAutoFetch.isWeatherEnabled, target: self, action: #selector(autoWeatherSwitchChanged(_:)))
        let (widgetExcerptRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.widget_excerpt_title", comment: ""), detail: NSLocalizedString("settings.privacy.widget_excerpt_detail", comment: ""), isOn: BearyWidgetExcerpts.isEnabled, target: self, action: #selector(widgetExcerptSwitchChanged(_:)))
        var rows: [UIView] = [maskRow, autoLocationRow, autoWeatherRow]
        // 语音转录同意只对登录账号有意义：云端转录要登录并按账号计
        // 配额，同意也按账号存。游客拨了存不下、用不了，看着像已授权
        // 发送录音却什么都没发生，故游客态整行隐藏（与安全页未登录
        // 藏设备／Passkey 行同口径）；登录后首次点转录仍弹同意框，
        // 在此可撤销，关掉后下次点转录重新弹框。
        if let accountId = SessionManager.shared.currentUser?.id {
            let (transcriptRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.transcript_title", comment: ""), detail: NSLocalizedString("settings.privacy.transcript_detail", comment: ""), isOn: BearyTranscriptConsent.hasConsented(accountId: accountId), target: self, action: #selector(transcriptConsentSwitchChanged(_:)))
            rows.append(transcriptRow)
        }
        rows.append(widgetExcerptRow)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    @objc private func maskSwitchChanged(_ sender: UISwitch) {
        // 免费开遮罩撞门直跳 Plus 页，开关显示拨回关；存储值不清
        // （存量保留口径，见 viewWillAppear），开通后自动恢复。
        // 关遮罩人人可关（Plus 态下显示为开时拨关才写存储值）。
        if sender.isOn, !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            sender.setOn(false, animated: true)
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        BearyAppLockSettings.setMaskEnabled(sender.isOn)
    }

    @objc private func autoWeatherSwitchChanged(_ sender: UISwitch) {
        BearyAutoFetch.setWeatherEnabled(sender.isOn)
    }

    @objc private func autoLocationSwitchChanged(_ sender: UISwitch) {
        guard sender.isOn else {
            BearyAutoFetch.setLocationEnabled(false)
            return
        }
        // 打开时先验系统定位权限：已授权才记偏好；未决定发起系统
        // 授权框，答完再定；已拒绝／受限拨回开关并引导去系统设置，
        // 不假开。
        switch CLLocationManager().authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            BearyAutoFetch.setLocationEnabled(true)
        case .notDetermined:
            BearyOneShotLocation.request { [weak self, weak sender] _ in
                DispatchQueue.main.async {
                    let status = CLLocationManager().authorizationStatus
                    let granted = status == .authorizedWhenInUse || status == .authorizedAlways
                    BearyAutoFetch.setLocationEnabled(granted)
                    if !granted {
                        sender?.setOn(false, animated: true)
                        self?.presentLocationPermissionGuide()
                    }
                }
            }
        default:
            sender.setOn(false, animated: true)
            presentLocationPermissionGuide()
        }
    }

    private func presentLocationPermissionGuide() {
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.privacy.location_permission_title", comment: ""), message: NSLocalizedString("settings.privacy.location_permission_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.privacy.open_system_settings", comment: ""), style: .default, handler: {
                BearySystemSettings.open()
            }),
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    @objc private func widgetExcerptSwitchChanged(_ sender: UISwitch) {
        BearyWidgetExcerpts.setEnabled(sender.isOn)
        // 立即重写快照并 reload：关时旧摘录／缩略图当场剥离清理，不等回前台。
        BearyWidgetSnapshotWriter.refresh()
    }

    @objc private func transcriptConsentSwitchChanged(_ sender: UISwitch) {
        // 行只对登录账号渲染；回调再守一层，退出登录后残留的开关
        // 事件不写任何账号的同意状态。
        guard let accountId = SessionManager.shared.currentUser?.id else { return }
        BearyTranscriptConsent.setConsented(sender.isOn, accountId: accountId)
    }

}


// MARK: - 安全页

/// 安全：登录设备、生物识别锁、Passkey。
/// Passkey：添加／列表／删除（2026-12-01 Li 定，服务端已上线）。
final class BearySecuritySettingsViewController: BearySettingsSubpageViewController {
    /// 子页（登录设备页）的 EdgeDismiss 强持有（transitioningDelegate
    /// 弱引用；全页视差过渡，2026-11-30 Li 定所有页都这样改，此前是
    /// fadeRise、无左边缘右滑）。
    private var subpageEdgeDismiss: BearyEdgeDismissController?
    /// 设置页注入：已拉到的设备数据（nil = 还没取到，子页接共享加载）。
    var sessions: [BearyAccountSession]?
    var sessionsFailed = false
    var sessionsCountText: String?
    var sessionsLoad: BearySharedLoad<BearyAccountSessionsResponse>?
    /// 退出其他设备成功后，设置页重拉设备数。
    var onSessionsChanged: (() -> Void)?
    /// Passkey 列表（nil = 还没拉到；空数组 = 已确认没有）。
    private var passkeys: [PasskeyCredentialItem]?
    private var passkeysFailed = false
    private var passkeyListTask: URLSessionDataTask?
    /// 注册在途（防重复点按）。
    private var isRegisteringPasskey = false

    /// 未登录只显生物识别锁（纯本机功能）；登录设备/Passkey
    /// 是账号相关行，未登录时藏起来（2026-12-11 死 UI 二档）。
    private var isLoggedIn: Bool { SessionManager.shared.currentUser != nil }

    init() { super.init(title: NSLocalizedString("settings.security.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从设备页回来时经共享加载刷新设备数与列表（与设置页同一份在途
        // 结果共用；退出其他设备后设置页已 force 重拉，这里接同一份回包
        // 更新行尾；已有缓存时直接回缓存，不另发请求）。
        if isLoggedIn, let sharedLoad = sessionsLoad {
            sharedLoad.load { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let resp):
                    let list = resp.sessions ?? []
                    self.sessions = list
                    self.sessionsFailed = false
                    self.sessionsCountText = resp.deviceCountText
                case .failure:
                    // 已有列表时刷新失败留行，不置失败态。
                    if (self.sessions ?? []).isEmpty {
                        self.sessionsFailed = true
                    }
                }
                self.render()
            }
        }
        if isLoggedIn {
            refreshPasskeys()
        }
        render()
    }

    /// 拉 Passkey 列表（进页与返回时都刷新；失败只记态、不弹 toast，添加行照常可用）。
    private func refreshPasskeys() {
        passkeyListTask = BearyAPI.shared.passkeyList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.passkeyListTask = nil
                switch result {
                case .success(let resp):
                    self.passkeys = resp.credentials ?? []
                    self.passkeysFailed = false
                case .failure:
                    self.passkeysFailed = true
                }
                self.render()
            }
        }
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let deviceDetail = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        deviceDetail.text = sessionsCountText
        let deviceTitle = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        deviceTitle.text = NSLocalizedString("settings.devices.title", comment: "")
        let deviceTextStack = UIStackView(arrangedSubviews: [deviceTitle, deviceDetail])
        deviceTextStack.axis = .vertical
        deviceTextStack.spacing = 2
        deviceTextStack.alignment = .fill
        let deviceContent = BearySettingsUI.makeNavContent(titleView: deviceTextStack)
        let deviceButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.devices.title", comment: ""), accessibilityValue: sessionsCountText, target: self, action: #selector(devicesRowTapped))
        let deviceRow = bearySettingsTappableRow(content: deviceContent, button: deviceButton)
        // 生物识别锁（设置主页同款：开关默认关，未录入置灰并给原因；
        // 开启/关闭都要先验一次生物识别，验证失败开关视觉回滚）。
        let lockAvailability = BearyAppLockSettings.availability
        let lockTitleText = String(format: NSLocalizedString("settings.applock.biometry_unlock_title", comment: ""), BearyAppLockSettings.biometryName)
        let lockDetailText = BearyAppLockSettings.isEnabled ? NSLocalizedString("settings.security.lock_no_biometry_enabled", comment: "") : (lockAvailability.reason ?? NSLocalizedString("app_lock.biometry_unavailable", comment: ""))
        let lockRow = BearySettingsUI.makeSwitchRow(
            title: lockTitleText,
            detail: lockAvailability.available ? (BearyAppLockSettings.isEnabled ? BearyAppLockSettings.graceNote : nil) : lockDetailText,
            isOn: BearyAppLockSettings.isEnabled,
            isEnabled: lockAvailability.available || BearyAppLockSettings.isEnabled,
            titleLines: 1,
            target: self,
            action: #selector(lockSwitchChanged(_:))
        ).row
        var firstRows: [UIView] = isLoggedIn ? [deviceRow, lockRow] : [lockRow]
        // 回前台免验时长（2026-12-19 Li 定只两档：15 分钟默认／立即验证）：
        // 紧贴解锁开关下方，锁关时整行隐藏。
        if BearyAppLockSettings.isEnabled {
            let graceTitle = NSLocalizedString("settings.applock.grace_title", comment: "")
            let graceValue = BearyAppLockSettings.grace.title
            let graceButton = BearySettingsUI.makeCoverButton(accessibilityLabel: graceTitle, accessibilityValue: graceValue, target: self, action: #selector(lockGraceRowTapped))
            let graceRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: graceTitle, detail: graceValue), button: graceButton)
            firstRows.append(graceRow)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: firstRows))
        guard isLoggedIn else { return }

        // Passkey：添加行＋已绑列表（2026-12-01 Li 定，设置页“添加 Passkey”）。
        var passkeyRows: [UIView] = []
        let addDetail: String?
        if passkeysFailed {
            addDetail = NSLocalizedString("settings.security.passkey_list_failed", comment: "")
        } else if let passkeys = passkeys {
            addDetail = passkeys.isEmpty
                ? NSLocalizedString("settings.security.passkey_empty", comment: "")
                : String(format: NSLocalizedString("settings.security.passkey_count", comment: ""), passkeys.count)
        } else {
            addDetail = nil
        }
        let addButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("settings.security.passkey_add", comment: ""), accessibilityValue: addDetail, target: self, action: #selector(passkeyAddTapped))
        passkeyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.passkey_add", comment: ""), detail: addDetail), button: addButton))
        if let passkeys = passkeys {
            for item in passkeys {
                let nameLabel = UILabel()
                nameLabel.translatesAutoresizingMaskIntoConstraints = false
                nameLabel.font = BearyDynamicType.secondaryFont()
                nameLabel.adjustsFontForContentSizeCategory = true
                nameLabel.textColor = BearyColors.ink
                nameLabel.numberOfLines = 0
                nameLabel.text = item.name.nonBlank ?? NSLocalizedString("settings.security.passkey_title", comment: "")
                let textStack = UIStackView(arrangedSubviews: [nameLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                if let createdAt = item.createdAt, createdAt > 0 {
                    let detailLabel = UILabel()
                    detailLabel.translatesAutoresizingMaskIntoConstraints = false
                    detailLabel.font = BearyDynamicType.captionFont()
                    detailLabel.adjustsFontForContentSizeCategory = true
                    detailLabel.textColor = BearyColors.gray
                    detailLabel.numberOfLines = 0
                    detailLabel.text = String(format: NSLocalizedString("settings.security.passkey_added_on", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(millisecondsSince1970: createdAt)))
                    textStack.addArrangedSubview(detailLabel)
                }
                let deleteButton = UIButton(type: .custom)
                deleteButton.setTitle(NSLocalizedString("settings.security.passkey_delete", comment: ""), for: .normal)
                deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
                deleteButton.titleLabel?.font = BearyDynamicType.secondaryFont()
                deleteButton.titleLabel?.adjustsFontForContentSizeCategory = true
                // polish-p3-5：删除钮命中补 44，读屏标签带 Passkey 名称区分多个删除钮。
                deleteButton.accessibilityLabel = String(format: NSLocalizedString("settings.security.passkey_delete_named", comment: ""), nameLabel.text ?? NSLocalizedString("settings.security.passkey_title", comment: ""))
                NSLayoutConstraint.activate([
                    deleteButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 44),
                    deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
                ])
                deleteButton.accessibilityIdentifier = item.id
                deleteButton.addTarget(self, action: #selector(passkeyDeleteTapped(_:)), for: .touchUpInside)
                let row = UIStackView(arrangedSubviews: [textStack, bearySettingsRowSpacer(), deleteButton])
                row.translatesAutoresizingMaskIntoConstraints = false
                row.axis = .horizontal
                row.spacing = BearySpace.md
                row.alignment = .center
                passkeyRows.append(row)
            }
        }
        contentStack.addArrangedSubview(makeGroupCard(title: NSLocalizedString("settings.security.passkey_title", comment: ""), rows: passkeyRows))

    }

    @objc private func devicesRowTapped() {
        // 缓存优先第 19 条：[] 有两种意思——“已确认是空”与“还没拉到”。
        // 还没拉到时传 nil，让设备页接共享加载等回包，别先画“暂无登录设备”。
        let sessionsForDevices: [BearyAccountSession]? = {
            if let list = sessions, !list.isEmpty { return list }
            if sessionsFailed { return sessions }
            return nil
        }()
        let vc = BearyDevicesViewController(
            sessions: sessionsForDevices,
            failed: sessionsFailed,
            countText: sessionsCountText,
            sharedLoad: sessionsLoad)
        vc.onSessionsChanged = { [weak self] in self?.onSessionsChanged?() }
        // 全页视差过渡：此前是 fadeRise、无左边缘右滑；改走 EdgeDismiss
        // （设置页 presentSettingsPage 同款集中口径）。
        self.subpageEdgeDismiss = bearyAttachFullscreenEdgeDismiss(to: vc)
        present(vc, animated: BearyMotion.animated(true))
    }


    @objc private func lockSwitchChanged(_ sender: UISwitch) {
        let desired = sender.isOn
        let name = BearyAppLockSettings.biometryName
        let reasonKey = desired ? "settings.applock.verify_before_on" : "settings.applock.verify_before_off"
        BearyAppLockSettings.evaluate(reason: String(format: NSLocalizedString(reasonKey, comment: ""), name)) { [weak sender] success in
            guard let sender = sender else { return }
            if success {
                BearyAppLockSettings.setEnabled(desired)
                if !desired && !BearyAppLockSettings.availability.available {
                    sender.isEnabled = false
                }
                // 免验时长行随锁开关显隐，重渲染整页。
                self.render()
            } else {
                sender.setOn(!desired, animated: BearyMotion.animated(true))
                BearyToast.show(in: self.view, message: NSLocalizedString("settings.applock.verify_failed", comment: ""))
            }
        }
    }

    /// 免验时长选择（底部选择框，主题/语言同款，选中橙勾）：只两档。
    @objc private func lockGraceRowTapped() {
        let current = BearyAppLockSettings.grace
        let options: [BearyAppLockSettings.Grace] = [.fifteenMinutes, .immediate]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.applock.grace_title", comment: ""), message: nil, actions: options.map { option in
            BearyConfirmSheet.Action(title: option.title, style: .default, handler: { [weak self] in
                BearyAppLockSettings.setGrace(option)
                self?.render()
            }, isSelected: current == option)
        })
    }

    // MARK: - Passkey 添加／删除

    /// 添加 Passkey：先取 register-options，再弹系统验证框。
    /// 用户取消静默；其他失败走 toast。
    @objc private func passkeyAddTapped() {
        guard !isRegisteringPasskey else { return }
        isRegisteringPasskey = true
        BearyAPI.shared.passkeyRegisterOptions { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let resp):
                    guard let options = resp.options,
                          let challenge = options.challenge.flatMap({ Data(base64URLEncoded: $0) }),
                          let user = options.user,
                          let userId = user.id.flatMap({ Data(base64URLEncoded: $0) }) else {
                        self.isRegisteringPasskey = false
                        BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
                        return
                    }
                    let displayName = [user.displayName, user.name].compactMap { $0 }.first(where: { !$0.isEmpty }) ?? "Beary"
                    self.presentPasskeyRegistration(challenge: challenge, name: displayName, userId: userId, excludeCredentials: options.excludeCredentials ?? [])
                case .failure(.cancelled):
                    self.isRegisteringPasskey = false
                case .failure(.server(let message, _)):
                    self.isRegisteringPasskey = false
                    BearyToast.show(in: self.view, message: message)
                case .failure(.network):
                    self.isRegisteringPasskey = false
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                case .failure:
                    self.isRegisteringPasskey = false
                    BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
                }
            }
        }
    }

    /// 系统验证框：平台验证器创建凭证（已绑凭证走 excludeCredentials，iOS 17.4+ 才有）。
    private func presentPasskeyRegistration(challenge: Data, name: String, userId: Data, excludeCredentials: [PasskeyCredentialDescriptor]) {
        let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(relyingPartyIdentifier: "teddyhn.com")
        let request = provider.createCredentialRegistrationRequest(challenge: challenge, name: name, userID: userId)
        let descriptors = excludeCredentials.compactMap { item -> ASAuthorizationPlatformPublicKeyCredentialDescriptor? in
            guard let id = item.id, let data = Data(base64URLEncoded: id) else { return nil }
            return ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: data)
        }
        if !descriptors.isEmpty, #available(iOS 17.4, *) {
            request.excludedCredentials = descriptors
        }
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }

    /// 删除 Passkey：先确认（删后这台设备不能再用它登录，可重新添加），再调接口刷新列表。
    @objc private func passkeyDeleteTapped(_ sender: UIButton) {
        guard let credentialId = sender.accessibilityIdentifier, !credentialId.isEmpty else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.security.passkey_delete_confirm_title", comment: ""), message: NSLocalizedString("settings.security.passkey_delete_confirm_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.security.passkey_delete", comment: ""), style: .default) { [weak self] in
                guard let self = self else { return }
                BearyAPI.shared.passkeyDelete(credentialId: credentialId) { [weak self] result in
                    DispatchQueue.main.async {
                        guard let self = self else { return }
                        switch result {
                        case .success(let resp):
                            if resp.ok == true {
                                BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_deleted", comment: ""))
                                self.refreshPasskeys()
                            } else {
                                BearyToast.showError(in: self.view, message: resp.message, error: resp.error, fallback: NSLocalizedString("settings.security.passkey_delete_failed", comment: ""))
                            }
                        case .failure(.cancelled):
                            break
                        case .failure(.server(let message, _)):
                            BearyToast.show(in: self.view, message: message)
                        case .failure(.network):
                            BearyToast.show(in: self.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                        case .failure:
                            BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_delete_failed", comment: ""))
                        }
                    }
                }
            },
        ])
    }
}

// MARK: - Passkey 注册回调

extension BearySecuritySettingsViewController: ASAuthorizationControllerDelegate {
    func authorizationController(controller: ASAuthorizationController, didCompleteWithAuthorization authorization: ASAuthorization) {
        guard let credential = authorization.credential as? ASAuthorizationPlatformPublicKeyCredentialRegistration,
              let attestationObject = credential.rawAttestationObject else {
            isRegisteringPasskey = false
            BearyToast.show(in: view, message: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
            return
        }
        let clientDataJSON = credential.rawClientDataJSON
        let registration = PasskeyRegistration(
            id: credential.credentialID.base64URLEncodedString(),
            rawId: credential.credentialID.base64URLEncodedString(),
            attestationObject: attestationObject.base64URLEncodedString(),
            clientDataJSON: clientDataJSON.base64URLEncodedString(),
            transports: ["internal"]
        )
        BearyAPI.shared.passkeyRegister(registration: registration, name: BearyAPI.deviceModelName(), dev: ["model": BearyAPI.deviceModelName()]) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRegisteringPasskey = false
                switch result {
                case .success(let resp):
                    if resp.ok == true {
                        BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_added", comment: ""))
                        self.refreshPasskeys()
                    } else {
                        BearyToast.showError(in: self.view, message: resp.message, error: resp.error, fallback: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    BearyToast.show(in: self.view, message: message)
                case .failure(.network):
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.network_unstable", comment: ""))
                case .failure:
                    BearyToast.show(in: self.view, message: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
                }
            }
        }
    }

    func authorizationController(controller: ASAuthorizationController, didCompleteWithError error: Error) {
        isRegisteringPasskey = false
        // 用户在系统验证框里点了取消：静默，不弹失败提示。
        if (error as? ASAuthorizationError)?.code == .canceled { return }
        BearyToast.show(in: view, message: NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
    }
}

extension BearySecuritySettingsViewController: ASAuthorizationControllerPresentationContextProviding {
    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        return view.window ?? UIWindow()
    }
}

// MARK: - 通知子页

/// 通知：权限没开／被拒时开权限行在上，三个细项开关（写日记
/// 提醒、那年今日、回收站到期提醒）照常显示
/// 可拨（批3 6C）——拨动只存偏好、不发通知，授权后按所选
/// 偏好生效；脚注说清这一层，不显假开状态。
final class BearyNotificationSettingsViewController: BearySettingsSubpageViewController {
    /// 开关与通知种类的映射（不用 tag 索引 Kind.allCases，调序不拨错）。
    private var notificationKindsByToggle: [ObjectIdentifier: BearyLocalNotifications.Kind] = [:]
    private var isAuthorized = false
    private var hasLoadedStatus = false

    init() { super.init(title: NSLocalizedString("settings.notifications.title", comment: "")) }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        refreshAuthorization()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshAuthorization()
    }

    private func refreshAuthorization() {
        BearyLocalNotifications.shared.fetchAuthorizationStatus { [weak self] status in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let authorized = status == .authorized || status == .provisional || status == .ephemeral
                if self.hasLoadedStatus && authorized == self.isAuthorized { return }
                self.hasLoadedStatus = true
                self.isAuthorized = authorized
                self.render()
            }
        }
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if !isAuthorized {
            let hintButton = BearySettingsUI.makeCoverButton(accessibilityLabel: NSLocalizedString("local_notifications.permission_off_title", comment: ""), accessibilityValue: NSLocalizedString("local_notifications.permission_off_detail", comment: ""), target: self, action: #selector(hintTapped))
            let hintRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("local_notifications.permission_off_title", comment: ""), detail: NSLocalizedString("local_notifications.permission_off_detail", comment: "")), button: hintButton)
            contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [hintRow]))
        }
        let items: [(kind: BearyLocalNotifications.Kind, title: String, detail: String?)] = [
            (.dailyReminder, BearyLocalNotifications.Kind.dailyReminder.title, NSLocalizedString("local_notifications.daily_reminder.detail", comment: "")),
            (.pastDay, BearyLocalNotifications.Kind.pastDay.title, NSLocalizedString("local_notifications.past_day.detail", comment: "")),
            (.trashExpiry, BearyLocalNotifications.Kind.trashExpiry.title, NSLocalizedString("local_notifications.trash_expiry.detail", comment: "")),
        ]
        var rows: [UIView] = []
        notificationKindsByToggle = [:]
        for item in items {
            let (row, toggle) = bearySettingsSwitchContent(title: item.title, detail: item.detail, isOn: BearyLocalNotifications.shared.isEnabled(item.kind), target: self, action: #selector(notificationSwitchChanged(_:)))
            notificationKindsByToggle[ObjectIdentifier(toggle)] = item.kind
            toggle.accessibilityLabel = item.title
            // 未授权时开关显的是偏好不是生效态：VoiceOver 聚焦开关
            // 只读开/关，脚注是独立文本不关联，补 hint 说清权限未开
            // （复用顶部提示行标题，不新增文案、不改视觉）。
            toggle.accessibilityHint = isAuthorized
                ? nil
                : NSLocalizedString("local_notifications.permission_off_title", comment: "")
            rows.append(row)
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
        // 延迟批注不推送、只在回顾页提示，开关与通知同页但独立成组。
        let (delayedRow, delayedToggle) = bearySettingsSwitchContent(title: NSLocalizedString("settings.delayed_annotation.title", comment: ""), detail: NSLocalizedString("settings.delayed_annotation.detail", comment: ""), isOn: BearyDelayedAnnotation.isEnabled, target: self, action: #selector(delayedAnnotationSwitchChanged(_:)))
        delayedToggle.accessibilityLabel = NSLocalizedString("settings.delayed_annotation.title", comment: "")
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [delayedRow]))
        if !isAuthorized {
            let footnote = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            footnote.text = NSLocalizedString("local_notifications.permission_off_footnote", comment: "")
            contentStack.addArrangedSubview(footnote)
        }
    }

    @objc private func notificationSwitchChanged(_ sender: UISwitch) {
        guard let kind = notificationKindsByToggle[ObjectIdentifier(sender)] else { return }
        // 未授权时拨动只存偏好（setEnabled 落偏好、排程在授权后
        // refresh 时按偏好生效）；已授权照常即时生效（批3 6C）。
        BearyLocalNotifications.shared.setEnabled(sender.isOn, for: kind)
        refreshAuthorization()
    }

    @objc private func delayedAnnotationSwitchChanged(_ sender: UISwitch) {
        BearyDelayedAnnotation.setEnabled(sender.isOn)
    }

    @objc private func hintTapped() {
        // 未决定时系统设置里还没有通知开关可开：直接发起授权；
        // 已拒绝才去系统设置（审计 D12-3）。
        BearyLocalNotifications.shared.fetchAuthorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if status == .notDetermined {
                    BearyLocalNotifications.shared.requestAuthorizationIfNeeded(force: true, completion: { [weak self] _ in
                        self?.refreshAuthorization()
                    }, onDenied: { [weak self] in
                        guard let self = self else { return }
                        BearyToast.show(in: self.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""))
                        self.refreshAuthorization()
                    })
                } else {
                    BearyLocalNotifications.shared.openSystemSettings()
                }
            }
        }
    }
}
