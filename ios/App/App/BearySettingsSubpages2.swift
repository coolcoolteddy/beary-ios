import UIKit
import AuthenticationServices

// ===== 设置页重组（2026-11-19 七组版）：新子页 =====
// 语言／存储／数据用量／隐私／安全／通知各一页，
// 均走 BearySettingsSubpageViewController 壳（顶栏关闭＋居中标题＋滚动内容列）。
// 行样式与设置主页一致（卡内标题 12 灰、行上下 14、左右 16、行间 1px 线）。

// MARK: - 子页共用小件

/// 行按压视觉反馈（设置主页 settingsRowPressDown/Up 同款：只降透明度）。
/// 两段时长与全站按压口径一致：按下 0.1s、抬手 0.18s（BearyMotion.micro），
/// 与 ID 卡黑钮的 alpha 做法同款。
final class BearySettingsRowPressTarget: NSObject {
    static let shared = BearySettingsRowPressTarget()
    @objc func pressDown(_ sender: UIButton) {
        UIView.animate(withDuration: 0.1) { sender.superview?.alpha = 0.55 } // beary-lint: allow
    }
    @objc func pressUp(_ sender: UIButton) {
        UIView.animate(withDuration: BearyMotion.micro) { sender.superview?.alpha = 1 }
    }
}

func bearySettingsRowChevron() -> UIImageView {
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

func bearySettingsRowSpacer() -> UIView {
    let spacer = UIView()
    spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
    spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
    return spacer
}

/// 可点行包容器（设置主页 makeSettingsTappableRow 同款：内容＋全幅透明按钮，
/// 点按只降透明度，不缩放整行）。
func bearySettingsTappableRow(content: UIView, button: UIButton) -> UIView {
    let wrap = UIView()
    wrap.translatesAutoresizingMaskIntoConstraints = false
    content.translatesAutoresizingMaskIntoConstraints = false
    wrap.addSubview(content)
    button.translatesAutoresizingMaskIntoConstraints = false
    wrap.addSubview(button)
    button.addTarget(BearySettingsRowPressTarget.shared, action: #selector(BearySettingsRowPressTarget.pressDown(_:)), for: .touchDown)
    button.addTarget(BearySettingsRowPressTarget.shared, action: #selector(BearySettingsRowPressTarget.pressUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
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

/// 导航行内容（标题＋行尾文案＋右箭头），供各子页复用。
func bearySettingsNavContent(title: String, detail: String?) -> UIStackView {
    let titleLabel = UILabel()
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = BearyDynamicType.smallBodyFont()
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = BearyColors.ink
    titleLabel.numberOfLines = 0
    titleLabel.text = title
    titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    var parts: [UIView] = [titleLabel, bearySettingsRowSpacer()]
    if let detail = detail {
        let detailLabel = UILabel()
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = BearyDynamicType.secondaryFont()
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.gray
        detailLabel.numberOfLines = 0
        detailLabel.textAlignment = .right
        detailLabel.text = detail
        parts.append(detailLabel)
    }
    parts.append(bearySettingsRowChevron())
    let stack = UIStackView(arrangedSubviews: parts)
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .horizontal
    stack.spacing = 12
    stack.alignment = .center
    return stack
}

/// 开关行内容（标题＋说明＋开关），供各子页复用。
func bearySettingsSwitchContent(title: String, detail: String?, isOn: Bool, target: Any?, action: Selector) -> (row: UIStackView, toggle: UISwitch) {
    let titleLabel = UILabel()
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = BearyDynamicType.smallBodyFont()
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = BearyColors.ink
    titleLabel.numberOfLines = 0
    titleLabel.text = title
    var textParts: [UIView] = [titleLabel]
    if let detail = detail {
        let detailLabel = UILabel()
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.font = BearyDynamicType.captionFont()
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = BearyColors.gray
        detailLabel.numberOfLines = 0
        detailLabel.text = detail
        textParts.append(detailLabel)
    }
    let textStack = UIStackView(arrangedSubviews: textParts)
    textStack.axis = .vertical
    textStack.spacing = 2
    textStack.alignment = .fill
    let toggle = UISwitch()
    // polish-p3-1：开关工厂内绑标题，调用方丢弃 toggle 时读屏也报得出是哪个开关。
    toggle.accessibilityLabel = title
    toggle.isOn = isOn
    toggle.setContentHuggingPriority(.required, for: .horizontal)
    toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
    if let target = target {
        toggle.addTarget(target, action: action, for: .valueChanged)
    }
    let row = UIStackView(arrangedSubviews: [textStack, toggle])
    row.translatesAutoresizingMaskIntoConstraints = false
    row.axis = .horizontal
    row.spacing = 12
    row.alignment = .center
    return (row, toggle)
}

/// 选项行内容（标题＋选中打勾），供主题／语言子页复用。
func bearySettingsOptionContent(title: String, isSelected: Bool) -> UIStackView {
    let titleLabel = UILabel()
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = BearyDynamicType.smallBodyFont()
    titleLabel.adjustsFontForContentSizeCategory = true
    titleLabel.textColor = BearyColors.ink
    titleLabel.numberOfLines = 0
    titleLabel.text = title
    titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    var parts: [UIView] = [titleLabel, bearySettingsRowSpacer()]
    if isSelected {
        let check = UIImageView(image: BearyIconImages.image(named: "icon_check", pointSize: 18))
        check.translatesAutoresizingMaskIntoConstraints = false
        check.tintColor = BearyColors.ink
        check.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            check.widthAnchor.constraint(equalToConstant: 18),
            check.heightAnchor.constraint(equalToConstant: 18),
        ])
        parts.append(check)
    }
    let stack = UIStackView(arrangedSubviews: parts)
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .horizontal
    stack.spacing = 12
    stack.alignment = .center
    return stack
}

// MARK: - 主题子页

/// 主题：跟随系统开关默认开，关掉后下方出现浅色模式、深色模式两个选项。
/// 与旧三段滑块同款持久化与应用路径（beary_theme_mode + 窗口 override）。
final class BearyThemeSettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: NSLocalizedString("settings.theme.title", comment: "")) }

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
        let followOn = BearyTheme.mode == "system"
        let (followRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.theme.follow_system", comment: ""), detail: nil, isOn: followOn, target: self, action: #selector(followSwitchChanged(_:)))
        var rows: [UIView] = [followRow]
        if !followOn {
            let mode = BearyTheme.mode
            rows.append(bearySettingsTappableRow(content: bearySettingsOptionContent(title: NSLocalizedString("settings.theme.light_mode", comment: ""), isSelected: mode == "light"), button: optionButton(title: NSLocalizedString("settings.theme.light_mode", comment: ""), isSelected: mode == "light", action: #selector(lightTapped))))
            rows.append(bearySettingsTappableRow(content: bearySettingsOptionContent(title: NSLocalizedString("settings.theme.dark_mode", comment: ""), isSelected: mode == "dark"), button: optionButton(title: NSLocalizedString("settings.theme.dark_mode", comment: ""), isSelected: mode == "dark", action: #selector(darkTapped))))
        }
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    private func optionButton(title: String, isSelected: Bool, action: Selector) -> UIButton {
        let button = UIButton(type: .custom)
        // polish-p3-2：选项裸按钮绑标题标签，选中态加 selected trait（不只靠对勾）。
        button.accessibilityLabel = title
        button.accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    @objc private func followSwitchChanged(_ sender: UISwitch) {
        if sender.isOn {
            BearyTheme.apply(mode: "system", window: view.window)
        } else {
            // 关掉跟随后默认落浅色（当前外观是深色时落深色，不闪变）。
            let fallback = traitCollection.userInterfaceStyle == .dark ? "dark" : "light"
            BearyTheme.apply(mode: fallback, window: view.window)
        }
        render()
    }

    @objc private func lightTapped() {
        BearyTheme.apply(mode: "light", window: view.window)
        render()
    }

    @objc private func darkTapped() {
        BearyTheme.apply(mode: "dark", window: view.window)
        render()
    }
}


// MARK: - 语言子页

/// 语言：跟随系统、中国大陆、English 三档；跟随系统即跟随系统语言，
/// 中国大陆即强制简体中文，English 即强制英文。切换即时生效（Bundle 覆盖＋重建根界面，
/// 见 BearyAppLanguage；SceneDelegate 监听广播重建）。
/// 注意：App 自身文案目前是硬编码中文（工程里没有 .xcstrings/.lproj，
/// 没有任何 NSLocalizedString 调用），切换对 App 自身界面暂无可见变化，
/// 只对走 Bundle 的第三方文案生效；English 档下已迁进 Catalog 的批显示英文，
/// 未迁移的批仍显示中文原文；完整切换须先做全站文案抽取，见 PR 说明。
final class BearyLanguageSettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: "语言") }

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
        let systemRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: "跟随系统", isSelected: mode == .system), button: optionButton(title: "跟随系统", isSelected: mode == .system, action: #selector(systemTapped)))
        let mainlandRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: "中国大陆", isSelected: mode == .mainland), button: optionButton(title: "中国大陆", isSelected: mode == .mainland, action: #selector(mainlandTapped)))
        let englishRow = bearySettingsTappableRow(content: bearySettingsOptionContent(title: "English", isSelected: mode == .english), button: optionButton(title: "English", isSelected: mode == .english, action: #selector(englishTapped)))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [systemRow, mainlandRow, englishRow]))
        // 收尾说明：三行之后不再留大段空白（C-40/41），安静一行字收尾。
        let footerNote = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        footerNote.text = NSLocalizedString("settings.language.footer_note", comment: "")
        contentStack.addArrangedSubview(footerNote)
    }

    private func optionButton(title: String, isSelected: Bool, action: Selector) -> UIButton {
        let button = UIButton(type: .custom)
        // polish-p3-2：选项裸按钮绑标题标签，选中态加 selected trait（不只靠对勾）。
        button.accessibilityLabel = title
        button.accessibilityTraits = isSelected ? [.button, .selected] : [.button]
        button.addTarget(self, action: action, for: .touchUpInside)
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

/// 管理存储：顶部“已使用 / 总容量”＋彩色存储条＋图例，下面带真实大小的行，
/// 最下面红色“清除缓存”（点按有后果确认，清除真清对应缓存，
/// 草稿与日记数据不受影响）。
final class BearyStorageSettingsViewController: BearySettingsSubpageViewController {
    private var measurement: BearyStorageMeter.Measurement?
    private var isClearing = false

    init() { super.init(title: "管理存储") }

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
        let usedTitle = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        usedTitle.text = "已使用"
        usedTitle.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let usedValue = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink, lines: 0)
        usedValue.text = "\(usedText) / \(totalText)"
        usedValue.textAlignment = .right
        let usedRow = UIStackView(arrangedSubviews: [usedTitle, usedValue])
        usedRow.axis = .horizontal
        usedRow.spacing = 12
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
        topStack.spacing = 12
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
        clearButton.layer.borderWidth = 1
        clearButton.layer.bearyDynamicBorderColor = BearyColors.alpha(BearyColors.destructiveText, 0.45)
        clearButton.layer.cornerRadius = BearyCorners.single
        clearButton.addTarget(self, action: #selector(clearButtonTapped), for: .touchUpInside)
        clearButton.bearyAddPressFeedback()
        clearButton.isEnabled = !isClearing && (m?.appTotal ?? 0) > 0
        clearButton.alpha = clearButton.isEnabled ? 1 : 0.5
        NSLayoutConstraint.activate([clearButton.heightAnchor.constraint(equalToConstant: 36)])
        contentStack.addArrangedSubview(clearButton)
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
            let dot = UIView()
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.backgroundColor = segment.color
            dot.layer.cornerRadius = 4
            NSLayoutConstraint.activate([
                dot.widthAnchor.constraint(equalToConstant: 8),
                dot.heightAnchor.constraint(equalToConstant: 8),
            ])
            let label = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            label.text = segment.title
            label.lineBreakMode = .byWordWrapping
            let sizeLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
            sizeLabel.text = sizeTexts[index]
            sizeLabel.textAlignment = .right
            sizeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            sizeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            let row = UIStackView(arrangedSubviews: [dot, label, sizeLabel])
            row.axis = .horizontal
            row.spacing = BearySpace.sm
            row.alignment = .center
            rows.append(row)
        }
        let stack = UIStackView(arrangedSubviews: rows)
        stack.axis = .vertical
        stack.spacing = BearySpace.sm
        stack.alignment = .fill
        return stack
    }

    private func sizeRow(title: String, sizeText: String) -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let sizeLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray, lines: 0)
        sizeLabel.text = sizeText
        sizeLabel.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [titleLabel, sizeLabel])
        row.axis = .horizontal
        row.spacing = 12
        row.alignment = .center
        return row
    }

    @objc private func clearButtonTapped() {
        guard !isClearing else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.storage.clear_all_title", comment: ""), message: NSLocalizedString("settings.storage.clear_all_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: "清除", style: .destructive, handler: { [weak self] in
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

// MARK: - 数据用量页

/// 数据用量：上传画质行（照片与视频共用一档；照片原图人人可用，原图视频仍仅 Plus），
/// 自动播放实况开关。流量节省程序／高画质图片两行 2026-12-11 Li 定删（媒体全本地，
/// 服务器时代残留）；高画质视频／自动播放视频／1080p 视频上传／离线视频／网页存储一律不放。
final class BearyDataUsageSettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: "数据用量") }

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
        let qualityDetail = BearyUploadQuality.current == .original
            ? NSLocalizedString("settings.upload_quality.original", comment: "")
            : NSLocalizedString("settings.upload_quality.compressed", comment: "")
        let qualityButton = UIButton(type: .custom)
        qualityButton.accessibilityLabel = NSLocalizedString("settings.upload_quality.title", comment: "")
        qualityButton.accessibilityValue = qualityDetail
        qualityButton.addTarget(self, action: #selector(uploadQualityRowTapped), for: .touchUpInside)
        let qualityRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.upload_quality.title", comment: ""), detail: qualityDetail), button: qualityButton)
        let autoplayOn = BearyLivePhotoAutoplay.isEnabled
        let (autoplayRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.autoplay_live_photo", comment: ""), detail: NSLocalizedString("settings.livephoto_autoplay_detail", comment: ""), isOn: autoplayOn, target: self, action: #selector(autoplaySwitchChanged(_:)))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [qualityRow, autoplayRow]))
    }

    @objc private func autoplaySwitchChanged(_ sender: UISwitch) {
        BearyLivePhotoAutoplay.setEnabled(sender.isOn)
    }

    @objc private func uploadQualityRowTapped() {
        let current = BearyUploadQuality.current
        // 原图人人可选（2026-12-08 Li 定去掉 Plus 门），选项标题不带“（Plus）”。
        let originalTitle = NSLocalizedString("settings.upload_quality.original", comment: "")
        let actions: [BearyConfirmSheet.Action] = [
            BearyConfirmSheet.Action(title: originalTitle, style: .default, handler: { [weak self] in
                guard let self = self else { return }
                BearyUploadQuality.setCurrent(.original)
                self.render()
            }, isSelected: current == .original),
            BearyConfirmSheet.Action(title: NSLocalizedString("settings.upload_quality.compressed", comment: ""), style: .default, handler: { [weak self] in
                BearyUploadQuality.setCurrent(.compressed)
                self?.render()
            }, isSelected: current == .compressed),
        ]
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("settings.upload_quality.title", comment: ""), message: NSLocalizedString("settings.upload_quality.choose_message", comment: ""), actions: actions)
    }

}

// MARK: - 隐私页

/// 隐私：隐私遮罩、自动获取定位、自动获取天气。
final class BearyPrivacySettingsViewController: BearySettingsSubpageViewController {
    init() { super.init(title: "隐私") }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 买完 Plus 返回即刷新（opt-B10）；到期则清存储值（opt-B12），
        // 开关所见即所得、续费不自动复活。
        if SessionManager.shared.isLoggedIn, BearyAppLockSettings.isMaskEnabled,
           !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            BearyAppLockSettings.setMaskEnabled(false)
        }
        render()
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let (maskRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.mask_title", comment: ""), detail: nil, isOn: BearyAppLockSettings.isMaskEnabled && BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser), target: self, action: #selector(maskSwitchChanged(_:)))
        let (autoLocationRow, _) = bearySettingsSwitchContent(title: NSLocalizedString("settings.privacy.auto_location_title", comment: ""), detail: nil, isOn: BearyAutoFetch.isLocationEnabled, target: self, action: #selector(autoLocationSwitchChanged(_:)))
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [maskRow, autoLocationRow]))
    }

    @objc private func maskSwitchChanged(_ sender: UISwitch) {
        // 免费开遮罩撞门直跳 Plus 页，开关拨回关；关遮罩人人可关。
        if sender.isOn, !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            sender.setOn(false, animated: true)
            BearyAppLockSettings.setMaskEnabled(false)
            BearyPlusGate.presentPlusPage(from: self)
            return
        }
        BearyAppLockSettings.setMaskEnabled(sender.isOn)
    }

    @objc private func autoLocationSwitchChanged(_ sender: UISwitch) {
        BearyAutoFetch.setLocationEnabled(sender.isOn)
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
    /// MCP key 列表（nil = 还没拉到；空数组 = 已确认没有）。
    private var mcpKeys: [MCPKeyItem]?
    private var mcpKeysFailed = false
    private var mcpKeyListTask: URLSessionDataTask?
    /// 注册在途（防重复点按）。
    private var isRegisteringPasskey = false

    /// 未登录只显生物识别锁（纯本机功能）；登录设备/Passkey/MCP
    /// 是账号相关行，未登录时藏起来（2026-12-11 死 UI 二档）。
    private var isLoggedIn: Bool { SessionManager.shared.currentUser != nil }

    init() { super.init(title: "安全") }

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
            refreshMCPKeys()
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

    /// 拉 MCP key 列表（进页与返回时都刷新；失败只记态、不弹 toast，行尾显失败文案）。
    private func refreshMCPKeys() {
        mcpKeyListTask = BearyAPI.shared.mcpKeyList { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.mcpKeyListTask = nil
                switch result {
                case .success(let resp):
                    self.mcpKeys = resp.keys ?? []
                    self.mcpKeysFailed = false
                case .failure:
                    self.mcpKeysFailed = true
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
        let deviceTitle = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        deviceTitle.text = "登录设备"
        let deviceTextStack = UIStackView(arrangedSubviews: [deviceTitle, deviceDetail])
        deviceTextStack.axis = .vertical
        deviceTextStack.spacing = 2
        deviceTextStack.alignment = .fill
        let deviceContent = UIStackView(arrangedSubviews: [deviceTextStack, bearySettingsRowSpacer(), bearySettingsRowChevron()])
        deviceContent.translatesAutoresizingMaskIntoConstraints = false
        deviceContent.axis = .horizontal
        deviceContent.spacing = 12
        deviceContent.alignment = .center
        let deviceButton = UIButton(type: .custom)
        deviceButton.accessibilityLabel = "登录设备"
        deviceButton.accessibilityValue = sessionsCountText
        deviceButton.addTarget(self, action: #selector(devicesRowTapped), for: .touchUpInside)
        let deviceRow = bearySettingsTappableRow(content: deviceContent, button: deviceButton)
        // 生物识别锁（设置主页同款：开关默认关，未录入置灰并给原因；
        // 开启/关闭都要先验一次生物识别，验证失败开关视觉回滚）。
        let lockAvailability = BearyAppLockSettings.availability
        let lockTitle = makeLabel(font: BearyDynamicType.smallBodyFont(), color: BearyColors.ink)
        lockTitle.text = "\(BearyAppLockSettings.biometryName)解锁"
        let lockDetail = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        lockDetail.text = BearyAppLockSettings.isEnabled ? NSLocalizedString("settings.security.lock_no_biometry_enabled", comment: "") : (lockAvailability.reason ?? NSLocalizedString("app_lock.biometry_unavailable", comment: ""))
        let lockTextStack = UIStackView(arrangedSubviews: lockAvailability.available ? [lockTitle] : [lockTitle, lockDetail])
        lockTextStack.axis = .vertical
        lockTextStack.spacing = 2
        lockTextStack.alignment = .fill
        let lockSwitch = UISwitch()
        lockSwitch.accessibilityLabel = lockTitle.text
        lockSwitch.isOn = BearyAppLockSettings.isEnabled
        lockSwitch.isEnabled = lockAvailability.available || BearyAppLockSettings.isEnabled
        lockSwitch.setContentHuggingPriority(.required, for: .horizontal)
        lockSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
        lockSwitch.addTarget(self, action: #selector(lockSwitchChanged(_:)), for: .valueChanged)
        let lockRow = UIStackView(arrangedSubviews: [lockTextStack, lockSwitch])
        lockRow.translatesAutoresizingMaskIntoConstraints = false
        lockRow.axis = .horizontal
        lockRow.spacing = 12
        lockRow.alignment = .center
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: isLoggedIn ? [deviceRow, lockRow] : [lockRow]))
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
        let addButton = UIButton(type: .custom)
        addButton.accessibilityLabel = NSLocalizedString("settings.security.passkey_add", comment: "")
        addButton.accessibilityValue = addDetail
        addButton.addTarget(self, action: #selector(passkeyAddTapped), for: .touchUpInside)
        passkeyRows.append(bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.passkey_add", comment: ""), detail: addDetail), button: addButton))
        if let passkeys = passkeys {
            for item in passkeys {
                let nameLabel = UILabel()
                nameLabel.translatesAutoresizingMaskIntoConstraints = false
                nameLabel.font = BearyDynamicType.smallBodyFont()
                nameLabel.adjustsFontForContentSizeCategory = true
                nameLabel.textColor = BearyColors.ink
                nameLabel.numberOfLines = 0
                nameLabel.text = item.name ?? NSLocalizedString("settings.security.passkey_title", comment: "")
                let textStack = UIStackView(arrangedSubviews: [nameLabel])
                textStack.axis = .vertical
                textStack.spacing = BearySpace.xs
                textStack.alignment = .fill
                if let createdAt = item.createdAt {
                    let detailLabel = UILabel()
                    detailLabel.translatesAutoresizingMaskIntoConstraints = false
                    detailLabel.font = BearyDynamicType.captionFont()
                    detailLabel.adjustsFontForContentSizeCategory = true
                    detailLabel.textColor = BearyColors.gray
                    detailLabel.numberOfLines = 0
                    detailLabel.text = String(format: NSLocalizedString("settings.security.passkey_added_on", comment: ""), BearyLocalizedDate.shortDateTimeString(from: Date(timeIntervalSince1970: TimeInterval(createdAt) / 1000.0)))
                    textStack.addArrangedSubview(detailLabel)
                }
                let deleteButton = UIButton(type: .custom)
                deleteButton.setTitle(NSLocalizedString("settings.security.passkey_delete", comment: ""), for: .normal)
                deleteButton.setTitleColor(BearyColors.destructiveText, for: .normal)
                deleteButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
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

        // MCP：点进行子页管理 key（2026-12-09 Li 定，服务端已上线）。
        let mcpDetail: String?
        if mcpKeysFailed {
            mcpDetail = NSLocalizedString("settings.security.mcp_list_failed", comment: "")
        } else if let mcpKeys = mcpKeys {
            mcpDetail = mcpKeys.isEmpty
                ? NSLocalizedString("settings.security.mcp_empty", comment: "")
                : String(format: NSLocalizedString("settings.security.mcp_count", comment: ""), mcpKeys.count)
        } else {
            mcpDetail = nil
        }
        let mcpButton = UIButton(type: .custom)
        mcpButton.accessibilityLabel = NSLocalizedString("settings.security.mcp_title", comment: "")
        mcpButton.accessibilityValue = mcpDetail
        mcpButton.addTarget(self, action: #selector(mcpRowTapped), for: .touchUpInside)
        let mcpRow = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("settings.security.mcp_title", comment: ""), detail: mcpDetail), button: mcpButton)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: [mcpRow]))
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
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：此前是 fadeRise、无左边缘右滑；改走 EdgeDismiss
        // （设置页 presentSettingsPage 同款集中口径）。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func mcpRowTapped() {
        let vc = BearyMCPSettingsViewController()
        vc.modalPresentationStyle = .fullScreen
        // 全页视差过渡：devicesRowTapped 同款，走 EdgeDismiss。
        let subpageEdgeDismiss = BearyEdgeDismissController()
        subpageEdgeDismiss.attach(to: vc)
        vc.transitioningDelegate = subpageEdgeDismiss
        self.subpageEdgeDismiss = subpageEdgeDismiss
        present(vc, animated: BearyMotion.animated(true))
    }

    @objc private func lockSwitchChanged(_ sender: UISwitch) {
        let desired = sender.isOn
        let name = BearyAppLockSettings.biometryName
        let verb = desired ? "开启" : "关闭"
        BearyAppLockSettings.evaluate(reason: "\(verb)\(name)解锁前请先验证") { [weak sender] success in
            guard let sender = sender else { return }
            if success {
                BearyAppLockSettings.setEnabled(desired)
                if !desired && !BearyAppLockSettings.availability.available {
                    sender.isEnabled = false
                }
            } else {
                sender.isOn = !desired
                BearyToast.show(in: self.view, message: "验证未通过，设置未更改")
            }
        }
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
                    BearyToast.show(in: self.view, message: NSLocalizedString("login.welcome.network_error", comment: ""))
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
                                BearyToast.show(in: self.view, message: resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_delete_failed", comment: ""))
                            }
                        case .failure(.cancelled):
                            break
                        case .failure(.server(let message, _)):
                            BearyToast.show(in: self.view, message: message)
                        case .failure(.network):
                            BearyToast.show(in: self.view, message: NSLocalizedString("login.welcome.network_error", comment: ""))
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
                        BearyToast.show(in: self.view, message: resp.message ?? resp.error ?? NSLocalizedString("settings.security.passkey_add_failed", comment: ""))
                    }
                case .failure(.cancelled):
                    break
                case .failure(.server(let message, _)):
                    BearyToast.show(in: self.view, message: message)
                case .failure(.network):
                    BearyToast.show(in: self.view, message: NSLocalizedString("login.welcome.network_error", comment: ""))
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

/// 通知：写日记提醒、那年今日、留给明年的自己、回收站到期提醒四个开关＋
/// 通知权限未开启提示（设置主页同款逻辑整段搬过来）。
final class BearyNotificationSettingsViewController: BearySettingsSubpageViewController {
    private var notificationSwitches: [BearyLocalNotifications.Kind: UISwitch] = [:]
    private var pauseSwitch: UISwitch?
    private var hintRow: UIView?

    init() { super.init(title: "通知") }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        render()
        refreshHintRow()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshHintRow()
    }

    private func render() {
        for view in contentStack.arrangedSubviews {
            contentStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let items: [(kind: BearyLocalNotifications.Kind, title: String, detail: String?)] = [
            (.dailyReminder, BearyLocalNotifications.Kind.dailyReminder.title, nil),
            (.pastDay, BearyLocalNotifications.Kind.pastDay.title, NSLocalizedString("local_notifications.past_day.detail", comment: "")),
            (.pastSelfDelivery, "留给明年的自己", "留言送达当天早上 9:00（北京时间）提醒"),
            (.trashExpiry, BearyLocalNotifications.Kind.trashExpiry.title, NSLocalizedString("local_notifications.trash_expiry.detail", comment: "")),
        ]
        var rows: [UIView] = []
        for (index, item) in items.enumerated() {
            let (row, toggle) = bearySettingsSwitchContent(title: item.title, detail: item.detail, isOn: BearyLocalNotifications.shared.isEnabled(item.kind), target: self, action: #selector(notificationSwitchChanged(_:)))
            toggle.tag = index
            toggle.accessibilityLabel = item.title
            notificationSwitches[item.kind] = toggle
            rows.append(row)
        }
        // 留灯·暂停开关：紧跟写日记提醒行之后；主开关关时置灰（不与 Kind 共用 tag 映射）。
        let (pauseRow, pauseToggle) = bearySettingsSwitchContent(title: NSLocalizedString("local_notifications.daily_reminder.pause_title", comment: ""), detail: NSLocalizedString("local_notifications.daily_reminder.pause_detail", comment: ""), isOn: BearyLocalNotifications.shared.isDailyReminderPaused, target: self, action: #selector(pauseSwitchChanged(_:)))
        pauseToggle.accessibilityLabel = NSLocalizedString("local_notifications.daily_reminder.pause_title", comment: "")
        pauseToggle.isEnabled = BearyLocalNotifications.shared.isEnabled(.dailyReminder)
        pauseSwitch = pauseToggle
        rows.insert(pauseRow, at: 1)
        let hintButton = UIButton(type: .custom)
        hintButton.accessibilityLabel = NSLocalizedString("local_notifications.permission_off_title", comment: "")
        hintButton.accessibilityValue = NSLocalizedString("local_notifications.permission_off_detail", comment: "")
        hintButton.addTarget(self, action: #selector(hintTapped), for: .touchUpInside)
        let hintRowView = bearySettingsTappableRow(content: bearySettingsNavContent(title: NSLocalizedString("local_notifications.permission_off_title", comment: ""), detail: NSLocalizedString("local_notifications.permission_off_detail", comment: "")), button: hintButton)
        hintRowView.isHidden = true
        hintRow = hintRowView
        rows.append(hintRowView)
        contentStack.addArrangedSubview(makeGroupCard(title: nil, rows: rows))
    }

    @objc private func notificationSwitchChanged(_ sender: UISwitch) {
        let kinds = BearyLocalNotifications.Kind.allCases
        guard kinds.indices.contains(sender.tag) else { return }
        let kind = kinds[sender.tag]
        BearyLocalNotifications.shared.setEnabled(sender.isOn, for: kind)
        if kind == .dailyReminder {
            pauseSwitch?.isEnabled = sender.isOn
        }
        // 权限被拒时开关照常记偏好，只提示一次：进系统打开后即生效。
        // 提示行随即刷新（审计 C9-7）：被拒/未决定时当页就显出来，
        // 不等退出重进才知道开关开着却不会响。
        if sender.isOn {
            BearyLocalNotifications.shared.fetchAuthorizationStatus { [weak self] status in
                switch status {
                case .notDetermined:
                    // 尚未询问授权时：用户主动开开关即发起授权（首次引导关掉后仍有入口）。
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        BearyLocalNotifications.shared.requestAuthorizationIfNeeded(force: true, completion: { [weak self] _ in
                            self?.refreshHintRow()
                        }, onDenied: { [weak self] in
                            guard let self = self else { return }
                            BearyToast.show(in: self.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""))
                        })
                    }
                case .denied:
                    DispatchQueue.main.async { [weak self] in
                        guard let self = self else { return }
                        BearyToast.show(in: self.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""))
                        self.refreshHintRow()
                    }
                default:
                    break
                }
            }
        } else {
            // 关掉最后一个开着的开关后，未决定态的提示行随之收起。
            refreshHintRow()
        }
    }

    @objc private func pauseSwitchChanged(_ sender: UISwitch) {
        BearyLocalNotifications.shared.setDailyReminderPaused(sender.isOn)
    }

    @objc private func hintTapped() {
        // 未决定时系统设置里还没有通知开关可开：直接发起授权；
        // 已拒绝才去系统设置（审计 D12-3）。
        BearyLocalNotifications.shared.fetchAuthorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                if status == .notDetermined {
                    BearyLocalNotifications.shared.requestAuthorizationIfNeeded(force: true, completion: { [weak self] _ in
                        self?.refreshHintRow()
                    }, onDenied: { [weak self] in
                        guard let self = self else { return }
                        BearyToast.show(in: self.view, message: NSLocalizedString("local_notifications.permission_denied_toast", comment: ""))
                    })
                } else {
                    BearyLocalNotifications.shared.openSystemSettings()
                }
            }
        }
    }

    private func refreshHintRow() {
        BearyLocalNotifications.shared.fetchAuthorizationStatus { [weak self] status in
            DispatchQueue.main.async { [weak self] in
                guard let self, let hintRow = self.hintRow else { return }
                // 已拒绝恒显；未决定时只要有开关开着（每日提醒/回收站
                // 到期默认开）也显——否则开关显开、提醒永不响且无提示
                // （审计 D12-3）。全关时不显，不打扰。
                let anyEnabled = BearyLocalNotifications.Kind.allCases.contains {
                    BearyLocalNotifications.shared.isEnabled($0)
                }
                let showHint = (status == .denied)
                    || (status == .notDetermined && anyEnabled)
                hintRow.isHidden = !showHint
                // makeGroupCard 把每行包在 wrap 里、分隔线是独立的 arrangedSubview，
                // 只藏行本身不塌高度：行高＋上下 14 留白与两条分隔线全留着，就是
                // 最后一行开关与提示行之间那块带线的空白。连同 wrap 与
                // 它前面一条分隔线一起藏，UIStackView 才会把整行塌掉；权限被拒
                // 时三处一起恢复，行回到原来的位置。
                if let wrap = hintRow.superview,
                   let stack = wrap.superview as? UIStackView,
                   let index = stack.arrangedSubviews.firstIndex(of: wrap) {
                    wrap.isHidden = !showHint
                    if index > 0 {
                        stack.arrangedSubviews[index - 1].isHidden = !showHint
                    }
                }
            }
        }
    }
}
