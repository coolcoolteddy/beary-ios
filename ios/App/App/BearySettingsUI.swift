import UIKit

/// 开关统一样式（2026-12-15 界面不一致第三组定版）：设置／分享成图／
/// 确认弹窗／开发者模式四处共用。标题 secondaryFont 15、说明 captionFont
/// 13、文字栈 spacing 2、行 spacing md、整行可点（点开关本体不重复触发）、
/// 可点行高最小 52。系统开关颜色：开态走墨色（墨＝行动与选中，底子黑白灰
/// 不用系统绿）、滑块走 bg（深浅反色）；关态保留系统灰轨。
enum BearySwitchStyle {
    static let rowMinHeight: CGFloat = 52

    static func apply(to toggle: UISwitch) {
        toggle.onTintColor = BearyColors.ink
        toggle.thumbTintColor = BearyColors.bg
    }
}

/// 设置页共享 UI 工厂（可复用资源第十六批第 4 项）。
///
/// 主设置页 `BearySettingsViewController` 与设置子页基类
/// `BearySettingsSubpageViewController` 各写一套的
/// `makeGroupCard`／`makeLabel`／`makeSectionTitle` 在此合一；
/// 两处内联同形的开关行也由此出（`makeSwitchRow`）。
/// 卡片体形以主设置页为准（surface1 底、cornerRadius single、
/// 标题 16／-8、行间 dividerHeight 0.5pt 分隔（左缩进 49）、行 wrap 内边距 14／16）；
/// 子页版与之一致，覆盖按钮同样重钉含留白（见 `repinCoverButtons`）。
enum BearySettingsUI {

    // MARK: - 标签

    static func makeLabel(font: UIFont, color: UIColor, lines: Int = 1, alignment: NSTextAlignment = .left, lineBreakMode: NSLineBreakMode = .byWordWrapping) -> UILabel {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        // P1-7：设置页正文 / 辅助 / 分组标题一律走动态字体入口（默认字号下
        // 与原值一致，大字号档跟随系统缩放）。
        // code-d：调用方直接传 BearyDynamicType 语义入口（已缩放），本工厂
        // 只接 adjusts，不再包 scaledFont，避免双倍缩放。
        // 非设置域增量迁入同走本工厂：alignment／lineBreakMode 默认值是
        // 设置口径（.left／.byWordWrapping），原站点为 UILabel 默认
        // （.natural／.byTruncatingTail）时须显式传原值，行为不变。
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = lines
        label.textAlignment = alignment
        label.lineBreakMode = lineBreakMode
        return label
    }

    /// F4：组标题改走网页 group-title 口径——12px 灰、放卡内（不再是卡外 14 粗体）。
    /// 字距 1px（网页 letter-spacing:1px）用 kern 复现。
    /// - Parameters:
    ///   - font: 直接采用的字（默认 `BearyDynamicType.captionFont()`；
    ///     code-d：makeLabel 不再包 scaledFont，调用方传已缩放的语义字。
    ///     反馈页传 `BearyDynamicType.secondaryFont()`，即其现行字）。
    ///   - kern: 字距（默认 1；传 nil 时用纯文本，不设 attributedText）。
    ///   - lines: 行数（默认 0，多行自适应；反馈页传 1，保持其现行单行）。
    static func makeSectionTitle(_ text: String, font: UIFont? = nil, kern: CGFloat? = 1, lines: Int = 0) -> UILabel {
        let label = makeLabel(font: font ?? BearyDynamicType.captionFont(), color: BearyColors.gray, lines: lines)
        // P1-7：分组标题多行自适应——大字号下可换行，卡内标题包容器
        // 上下约束已定，行高随文字自动撑开，不钉固定高度。
        if let kernValue = kern {
            label.attributedText = NSAttributedString(string: text, attributes: [.kern: kernValue, .font: label.font])
        } else {
            label.text = text
        }
        label.accessibilityTraits = .header
        return label
    }

    // MARK: - 法律链接行小件

    /// 法律链接小字钮（Plus 页底隐私／条款现行规格）：caption 灰字、
    /// 系统钮按压态；欢迎页整行链接文本与设置页导航行形态不同，
    /// 是否并成一组件属可见改动，待预览后再迁。
    static func makeLegalLinkButton(title: String, target: Any?, action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setTitle(title, for: .normal)
        button.setTitleColor(BearyColors.gray, for: .normal)
        button.titleLabel?.font = BearyDynamicType.captionFont()
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.addTarget(target, action: action, for: .touchUpInside)
        button.bearyAddPressFeedback()
        return button
    }

    /// 法律链接行分隔点（caption 灰「·」）。
    static func makeLegalSeparator() -> UILabel {
        let separator = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, alignment: .natural, lineBreakMode: .byTruncatingTail)
        separator.text = "·"
        return separator
    }

    /// 导航行右箭头（合集行／标签行现行规格）：icon_chevron_right 16 灰、
    /// 装饰性不单独停靠读屏。
    static func makeChevron() -> UIImageView {
        let chevron = UIImageView(image: BearyIconImages.image(named: "icon_chevron_right", pointSize: 16))
        chevron.tintColor = BearyColors.gray
        chevron.isAccessibilityElement = false
        chevron.translatesAutoresizingMaskIntoConstraints = false
        return chevron
    }

    // MARK: - 分组卡

    static func makeCardView(cornerRadius: CGFloat = BearyCorners.single) -> UIView {
        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        // 卡片底色走 surface1（页上卡片层；2026-11-07 微明度定版：1px 外框已去掉）。
        card.backgroundColor = BearyColors.surface1
        card.layer.borderWidth = 0
        card.layer.cornerRadius = cornerRadius
        card.clipsToBounds = true
        return card
    }

    /// A real cutout card has its background alone masked. The row, icons,
    /// separator and accessibility/touch tree stay on the original card.
    static func makeCutoutCardView(cornerRadius: CGFloat = BearyCorners.single) -> UIView {
        let card = BearyIconCutoutCardView(frame: .zero)
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = BearyColors.surface1
        card.layer.borderWidth = 0
        card.layer.cornerRadius = cornerRadius
        card.clipsToBounds = true
        return card
    }

    /// Settings row-group surfaces alone use the shared continuous corner style.
    static func makeGroupedCardView(paperStyle: Bool = false) -> UIView {
        let card = makeCutoutCardView(cornerRadius: BearyCorners.groupedCard)
        card.layer.cornerCurve = .continuous
        if paperStyle { card.backgroundColor = BearyColors.diaryPaper }
        return card
    }

    /// F4：页面分组卡（网页 .group 口径）：标题在卡内、surface1 底、无边框、
    /// 圆角 groupedCard 16，连续曲线（2026-12-28 Li 定）、行间 0.5pt 分隔线（分隔线左缩 49 与选项弹窗统一，行内容左右 16、上下 14）。
    /// 返回卡片与每行的包容器（包容器用于显隐整行：隐藏行本身仍会留 28pt 内边距，
    /// 故 Plus「内测限免」行须改藏包容器，见 fillPlusDetail）。
    /// 一并返回行间分隔线：separators[i] 位于 wrappers[i] 与 wrappers[i + 1] 之间；
    /// 隐藏第 i（i > 0）行时须连同其前分隔线 separators[i - 1] 一并藏，否则留 stray 线
    /// （第十一轮审计 1：通知提示行与开发者模式行只藏 row，残留 wrap 内边距与分隔线）。
    /// - Parameter repinCoverButtons: 默认 true：可点行的覆盖按钮改钉外层
    ///   wrap 四边（含留白）；传 false 的调用方（如导入映射行自挂手势）保持原样。
    static func makeGroupCard(title: String?, rows: [UIView], repinCoverButtons: Bool = true, paperStyle: Bool = false, captureTitle: ((UILabel) -> Void)? = nil) -> (card: UIView, wrappers: [UIView], separators: [UIView]) {
        let card = makeGroupedCardView(paperStyle: paperStyle)
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 0
        stack.alignment = .fill
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        if let titleText = title {
            let titleLabelValue = makeSectionTitle(titleText, kern: paperStyle ? nil : 1)
            captureTitle?(titleLabelValue)
            titleLabelValue.translatesAutoresizingMaskIntoConstraints = false
            let titleWrap = UIView()
            titleWrap.translatesAutoresizingMaskIntoConstraints = false
            titleWrap.addSubview(titleLabelValue)
            NSLayoutConstraint.activate([
                titleLabelValue.topAnchor.constraint(equalTo: titleWrap.topAnchor, constant: paperStyle ? 14 : 16),
                titleLabelValue.leadingAnchor.constraint(equalTo: titleWrap.leadingAnchor, constant: 16),
                titleLabelValue.trailingAnchor.constraint(equalTo: titleWrap.trailingAnchor, constant: -16),
                titleLabelValue.bottomAnchor.constraint(equalTo: titleWrap.bottomAnchor, constant: -8),
            ])
            stack.addArrangedSubview(titleWrap)
        }
        let grouped = appendGroupRows(to: stack, rows: rows, repinCoverButtons: repinCoverButtons, paperStyle: paperStyle)
        return (card, grouped.wrappers, grouped.separators)
    }

    /// 分组卡行列搭建（makeGroupCard 与披露卡体共用，审查批3条49）：
    /// 行间 0.5pt 分隔、行 wrap 内边距 14／16、覆盖钮按需重钉 wrap 四边。
    /// 逐行数值与原 makeGroupCard 内联实现一致，只抽共用、不改视觉。
    @discardableResult
    static func appendGroupRows(to stack: UIStackView, rows: [UIView], repinCoverButtons: Bool, paperStyle: Bool = false) -> (wrappers: [UIView], separators: [UIView]) {
        var wrappers: [UIView] = []
        var separators: [UIView] = []
        for (index, row) in rows.enumerated() {
            if index > 0 {
                let separator = BearyDividerView.make()
                // 左缩 49 与选项弹窗分组卡统一：包一层容器承接缩进，
                // 分隔线本体 dividerHeight 高、右缘贴卡边；显隐按容器走，
                // 容器高由线本身上下钉满撑起。
                let separatorWrap = UIView()
                separatorWrap.translatesAutoresizingMaskIntoConstraints = false
                separatorWrap.addSubview(separator)
                NSLayoutConstraint.activate([
                    separator.topAnchor.constraint(equalTo: separatorWrap.topAnchor),
                    separator.leadingAnchor.constraint(equalTo: separatorWrap.leadingAnchor, constant: paperStyle ? 64 : 49),
                    separator.trailingAnchor.constraint(equalTo: separatorWrap.trailingAnchor),
                    separator.bottomAnchor.constraint(equalTo: separatorWrap.bottomAnchor),
                ])
                stack.addArrangedSubview(separatorWrap)
                separators.append(separatorWrap)
            }
            let wrap = UIView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            row.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(row)
            NSLayoutConstraint.activate([
                row.topAnchor.constraint(equalTo: wrap.topAnchor, constant: paperStyle ? 8 : BearySpace.cardInset),
                row.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 16),
                row.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -16),
                row.bottomAnchor.constraint(equalTo: wrap.bottomAnchor, constant: paperStyle ? -8 : -BearySpace.cardInset),
            ])
            if paperStyle {
                // Hidden arranged rows must be able to collapse without fighting a required minimum.
                let minimumRowHeight = wrap.heightAnchor.constraint(greaterThanOrEqualToConstant: 52)
                minimumRowHeight.priority = .defaultHigh
                minimumRowHeight.isActive = true
            }
            if repinCoverButtons {
                // 审计三轮第 4 项：可点行的覆盖按钮改钉外层 wrap 四边（含 14pt 留白），
                // 视觉内边距仍由内容容器控制。判定标准：按钮已零边距钉满内层四边
                // （即整行覆盖钮）；居中独立钮（退出/注销）、带 -52 避让的切号钮
                // 一律不动。开关行整行可点切换（含 wrap 留白），见下方安装。
                // 外层 wrap 每行只包一行，按钮原已盖满整行，扩到外框只多出留白区，
                // 不会盖住任何同行控件；按钮目标与按压反馈跟随按钮本身。
                let coverButtons = row.subviews.compactMap { $0 as? UIButton }.filter { button in
                    let edgeAttrs: [NSLayoutConstraint.Attribute] = [.top, .leading, .trailing, .bottom]
                    return edgeAttrs.allSatisfy { attr in
                        row.constraints.contains { c in
                            (c.firstItem as? UIButton) === button && c.firstAttribute == attr
                                && (c.secondItem as? UIView) === row && c.constant == 0
                        }
                    }
                }
                if coverButtons.count == 1, let button = coverButtons.first {
                    NSLayoutConstraint.deactivate(row.constraints.filter { ($0.firstItem as? UIButton) === button || ($0.secondItem as? UIButton) === button })
                    wrap.addSubview(button)
                    if paperStyle {
                        // After repinning, button and inner row are siblings. Keep the existing
                        // noncancelling press observer on their common ancestor (target stays row).
                        for press in row.gestureRecognizers ?? [] where press is BearyPressGestureRecognizer {
                            wrap.addGestureRecognizer(press)
                        }
                    }
                    NSLayoutConstraint.activate([
                        button.topAnchor.constraint(equalTo: wrap.topAnchor),
                        button.leadingAnchor.constraint(equalTo: wrap.leadingAnchor),
                        button.trailingAnchor.constraint(equalTo: wrap.trailingAnchor),
                        button.bottomAnchor.constraint(equalTo: wrap.bottomAnchor),
                    ])
                }
            }
            // 开关行整行可点：把切换手势装到 wrap 上，14pt 留白区也算行内；
            // 点开关本体由开关自己处理，手势按位置排除不重复触发。
            if let switchRow = row as? BearySettingsSwitchRowStackView {
                switchRow.bearyInstallSwitchTap(on: wrap)
            }
            stack.addArrangedSubview(wrap)
            wrappers.append(wrap)
        }
        return (wrappers, separators)
    }

    // MARK: - 开关行

    /// 开关行（审查批3条48：主页 makeSwitchRow／子页 bearySettingsSwitchContent／
    /// 音效行／生物锁行四处合一）。标题 15 + 说明 13 灰 + UISwitch（样式见
    /// BearySwitchStyle 定版）；纵向栈
    /// spacing 2、横向栈 spacing md、居中对齐，各现行数值不变。
    /// - detail: nil 时不建说明标签（子页／生物锁可用态现行）；传字符串（含空串）
    ///   建标签，与旧 makeSwitchRow 非可选口径一致。
    /// - iconName: 非 nil 时走主页音效行形态（图标＋标题＋spacer＋开关，detail 应为 nil）。
    /// - lineBreakMode: 主页／生物锁标签走 makeLabel 的 byCharWrapping（默认）；
    ///   子页原手工标签为默认断行，传 .byTruncatingTail 保现行。
    static func makeSwitchRow(title: String, detail: String?, isOn: Bool, isEnabled: Bool = true, iconName: String? = nil, titleLines: Int = 0, lineBreakMode: NSLineBreakMode = .byCharWrapping, paperStyle: Bool = false, target: Any?, action: Selector) -> (row: UIStackView, toggle: UISwitch) {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.text = title
        titleLabel.numberOfLines = titleLines // P1-7：开关行正文标题多行（生物锁现行单行传 1）
        titleLabel.lineBreakMode = lineBreakMode
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let toggle = UISwitch()
        BearySwitchStyle.apply(to: toggle)
        // polish-p3-1：开关工厂内绑标题，调用方丢弃 toggle 时读屏也报得出是哪个开关。
        toggle.accessibilityLabel = title
        toggle.isOn = isOn
        toggle.isEnabled = isEnabled
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        toggle.setContentCompressionResistancePriority(.required, for: .horizontal)
        if let target = target {
            toggle.addTarget(target, action: action, for: .valueChanged)
        }
        let parts: [UIView]
        if let iconName = iconName {
            parts = [makeRowIcon(iconName, paperStyle: paperStyle), titleLabel, makeRowSpacer(), toggle]
        } else {
            var textParts: [UIView] = [titleLabel]
            if let detail = detail {
                let detailLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
                detailLabel.text = detail
                detailLabel.lineBreakMode = lineBreakMode
                textParts.append(detailLabel)
            }
            let textStack = UIStackView(arrangedSubviews: textParts)
            textStack.axis = .vertical
            textStack.spacing = 2 // beary-lint: allow
            textStack.alignment = .fill
            parts = [textStack, toggle]
        }
        let row = BearySettingsSwitchRowStackView(arrangedSubviews: parts)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        row.bearySwitchToggle = toggle
        // 整行可点切换：手势由 appendGroupRows 装到 wrap（含上下留白）；
        // 只装一处，行身与 wrap 双装会双触发。点开关本体不重复触发。
        return (row, toggle)
    }

    // MARK: - 行小件（审查批3条47/50/51：主页／子页／Plus 三套收一份）

    /// 行按压口径两档并存、数值各保现行（统一到一档属可见改动，待预览）：
    /// rowGesture＝主页／Plus 的 bearyAddRowPressFeedback（alpha 0.9）；
    /// buttonAlpha＝子页的 BearySettingsRowPressTarget（alpha 0.55）。
    enum RowPressStyle {
        case rowGesture
        case buttonAlpha
    }

    static func makeRowChevron() -> UIImageView {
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

    static func makeRowSpacer() -> UIView {
        let spacer = UIView()
        spacer.setContentHuggingPriority(UILayoutPriority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(UILayoutPriority(1), for: .horizontal)
        return spacer
    }

    /// 行图标容器（主页 makeRowIcon 原样收口：36 圆角 single、bg 底、内 18 灰图标）。
    static func makeRowIcon(_ iconName: String, paperStyle: Bool = false, onIconImageView: ((UIImageView) -> Void)? = nil) -> UIView {
        let container = BearyRowIconCutoutView(ordinaryColor: paperStyle ? .clear : BearyColors.bg)
        container.translatesAutoresizingMaskIntoConstraints = false
        container.layer.cornerRadius = BearyCorners.single
        container.clipsToBounds = true
        let imageViewValue = BearyIconImageView.make(
            image: BearyIconImages.image(named: iconName, pointSize: 18))
        if paperStyle { imageViewValue.tintColor = BearyColors.ink }
        container.addSubview(imageViewValue)
        onIconImageView?(imageViewValue)
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: 36),
            container.heightAnchor.constraint(equalToConstant: 36),
            imageViewValue.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            imageViewValue.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            imageViewValue.widthAnchor.constraint(equalToConstant: 18),
            imageViewValue.heightAnchor.constraint(equalToConstant: 18),
        ])
        return container
    }

    /// 整行覆盖钮（条51：建钮＋读屏名／值＋动作四行样板收口）。
    static func makeCoverButton(accessibilityLabel: String?, accessibilityValue: String? = nil, target: Any?, action: Selector) -> UIButton {
        let button = UIButton(type: .custom)
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityValue = accessibilityValue
        button.addTarget(target, action: action, for: .touchUpInside)
        return button
    }

    /// 可点行包容器：内容＋全幅透明覆盖钮，按压口径由 pressStyle 选现行档。
    static func makeTappableRow(content: UIView, button: UIButton, pressStyle: RowPressStyle) -> UIView {
        let wrap = UIView()
        wrap.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(content)
        button.translatesAutoresizingMaskIntoConstraints = false
        wrap.addSubview(button)
        switch pressStyle {
        case .rowGesture:
            wrap.bearyAddRowPressFeedback()
        case .buttonAlpha:
            button.addTarget(BearySettingsRowPressTarget.shared, action: #selector(BearySettingsRowPressTarget.pressDown(_:)), for: .touchDown)
            button.addTarget(BearySettingsRowPressTarget.shared, action: #selector(BearySettingsRowPressTarget.pressUp(_:)), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        }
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

    /// 可点行一行版（条51）：覆盖钮由工厂建，调用方只给内容与读屏名／动作。
    /// 钮不外露——需持有钮刷读屏值／禁用态的调用方走 makeCoverButton 版。
    static func makeTappableRow(content: UIView, accessibilityLabel: String?, accessibilityValue: String? = nil, target: Any?, action: Selector, pressStyle: RowPressStyle) -> UIView {
        makeTappableRow(
            content: content,
            button: makeCoverButton(accessibilityLabel: accessibilityLabel, accessibilityValue: accessibilityValue, target: target, action: action),
            pressStyle: pressStyle
        )
    }

    /// 导航行内容（条50：主页带图标行与子页无图标行合一）。
    /// 两套现行差异以参数保留、不改视觉：主页 detailLabel 由调用方持有刷新、
    /// spacer 只在箭头前、标签走 makeLabel 的 byCharWrapping；子页 detail 为
    /// 字符串、spacer 在 detail 前、标签默认断行（传 .byTruncatingTail）。
    static func makeNavContent(title: String, detailLabel: UILabel? = nil, iconName: String? = nil, showChevron: Bool = true, spacerBeforeDetail: Bool = false, paperStyle: Bool = false, lineBreakMode: NSLineBreakMode = .byCharWrapping, onIconImageView: ((UIImageView) -> Void)? = nil) -> UIStackView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.text = title
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = lineBreakMode
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        if let detailLabel = detailLabel {
            detailLabel.numberOfLines = 0
            detailLabel.textAlignment = .right
            if paperStyle { detailLabel.font = BearyDynamicType.captionFont() }
        }
        var parts: [UIView] = []
        if let iconName = iconName {
            parts.append(makeRowIcon(iconName, paperStyle: paperStyle, onIconImageView: onIconImageView))
        }
        parts.append(titleLabel)
        if spacerBeforeDetail {
            parts.append(makeRowSpacer())
            if let detailLabel = detailLabel {
                parts.append(detailLabel)
            }
        } else {
            if let detailLabel = detailLabel {
                parts.append(detailLabel)
            }
            if showChevron {
                parts.append(makeRowSpacer())
            }
        }
        if showChevron {
            parts.append(makeRowChevron())
        }
        let row = UIStackView(arrangedSubviews: parts)
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return row
    }

    /// 导航行内容（子页字符串版）：detail 非 nil 才建行尾标签。
    static func makeNavContent(title: String, detail: String?) -> UIStackView {
        var detailLabel: UILabel?
        if let detail = detail {
            let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
            label.lineBreakMode = .byTruncatingTail
            label.text = detail
            detailLabel = label
        }
        return makeNavContent(title: title, detailLabel: detailLabel, spacerBeforeDetail: true, lineBreakMode: .byTruncatingTail)
    }

    /// 导航行内容（标题区为自建视图版，如安全页登录设备行标题＋说明竖栈）。
    static func makeNavContent(titleView: UIView) -> UIStackView {
        let row = UIStackView(arrangedSubviews: [titleView, makeRowSpacer(), makeRowChevron()])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return row
    }

    /// 选项行内容（标题＋选中打勾，子页原样收口）。
    static func makeOptionContent(title: String, isSelected: Bool) -> UIStackView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.numberOfLines = 0
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        var parts: [UIView] = [titleLabel, makeRowSpacer()]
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
        stack.spacing = BearySpace.md
        stack.alignment = .center
        return stack
    }

    // MARK: - 状态 pill／图例／尺寸行（审查批3条54，原样收口）

    /// 状态 pill：与 BearyStatusPill 同一长相（可见改动 B 组统一几何）。
    static func makeStatusPill(text: String, color: UIColor) -> UIView {
        BearyStatusPill(text: text, style: .device, textColor: color, borderColor: color)
    }

    /// 图例行（色点＋名＋右对齐大小，存储页现行几何原样）。
    static func makeLegendRow(title: String, color: UIColor, sizeText: String) -> UIView {
        let dot = UIView()
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.backgroundColor = color
        dot.layer.cornerRadius = 4 // beary-lint: allow（8pt 色点的半高圆，现行值）
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),
        ])
        let label = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        label.text = title
        label.lineBreakMode = .byWordWrapping
        let sizeLabel = makeLabel(font: BearyDynamicType.captionFont(), color: BearyColors.gray, lines: 0)
        sizeLabel.text = sizeText
        sizeLabel.textAlignment = .right
        sizeLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        sizeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [dot, label, sizeLabel])
        row.axis = .horizontal
        row.spacing = BearySpace.sm
        row.alignment = .center
        return row
    }

    /// 尺寸行（标题＋右对齐大小，存储页现行几何原样）。
    static func makeValueRow(title: String, sizeText: String) -> UIView {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink)
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let sizeLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray, lines: 0)
        sizeLabel.text = sizeText
        sizeLabel.textAlignment = .right
        let row = UIStackView(arrangedSubviews: [titleLabel, sizeLabel])
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return row
    }

    // MARK: - 复制行（审查批3条56，MCP 两处逐字重复收口）

    /// 文本＋复制钮行（MCP 接口地址／新 key）。
    /// 长无空格串（新 key）须按字断行、复制钮抗压缩拉满：两者默认同档
    /// 时求解器压钮保标签，钮被挤到卡右缘只露残字（2026-12-22 真机）。
    static func makeCopyRow(text: String, target: Any?, action: Selector) -> UIStackView {
        let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: 0, lineBreakMode: .byCharWrapping)
        label.text = text
        let copyButton = BearyHit44Button(type: .system)
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        copyButton.setTitle(NSLocalizedString("common.copy", comment: ""), for: .normal)
        copyButton.setTitleColor(BearyColors.ink, for: .normal)
        copyButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        copyButton.titleLabel?.adjustsFontForContentSizeCategory = true
        copyButton.accessibilityLabel = NSLocalizedString("common.copy", comment: "")
        copyButton.addTarget(target, action: action, for: .touchUpInside)
        let row = UIStackView(arrangedSubviews: [label, makeRowSpacer(), copyButton])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return row
    }

    // MARK: - 列宽与状态行（审查批3 G组 96/99/101/106/107）

    /// 内容列宽唯一口径：宽屏（≥821）锁 600 居中，其余屏宽 −32。
    /// 设置子页壳／导入两页／数据状态页原各抄一份公式，现统一取本值。
    static func columnWidth(forViewWidth width: CGFloat) -> CGFloat {
        BearyDesktop.isWide(width) ? BearyDesktop.columnWidth : max(width - 32, 0)
    }

    /// 分项状态行：标题 15 左、说明 14 灰右、间距 md、居中对齐。
    /// LAN／WebDAV／数据状态三页原各一份；行数与断行口径各保现行
    /// （LAN／WebDAV 单行按字断，数据状态多行尾截，调用方传参）。
    static func makeStatusRow(
        title: String, detail: String,
        lines: Int = 1, lineBreakMode: NSLineBreakMode = .byCharWrapping
    ) -> (row: UIView, detailLabel: UILabel) {
        let titleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.ink, lines: lines, lineBreakMode: lineBreakMode)
        titleLabel.text = title
        titleLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let detailLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.gray, lines: lines, alignment: .right, lineBreakMode: lineBreakMode)
        detailLabel.text = detail
        let row = UIStackView(arrangedSubviews: [titleLabel, detailLabel])
        row.translatesAutoresizingMaskIntoConstraints = false
        row.axis = .horizontal
        row.spacing = BearySpace.md
        row.alignment = .center
        return (row, detailLabel)
    }

    /// 整行文案（提示／失败说明这类非键值行）：secondary 灰字、多行。
    static func makeFullWidthRow(text: String) -> UIView {
        let label = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lines: 0)
        label.text = text
        return label
    }

    /// 标题＋右值＋副行行（导入手动对字段行变体）：标题与右值同行
    /// （14 regular，右值尾截、先于标题被压），副行 15 灰单行尾截。
    /// 整行读屏成按钮元素；点按手势与文案刷新由调用方挂。
    static func makeTitleValueSubtitleRow(
        title: String
    ) -> (row: BearyActivateView, valueLabel: UILabel, subtitleLabel: UILabel) {
        let container = BearyActivateView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.isAccessibilityElement = true
        container.accessibilityTraits = .button
        let titleLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.ink, lineBreakMode: .byTruncatingTail)
        titleLabel.text = title
        let valueLabel = makeLabel(font: BearyDynamicType.buttonRegularFont(), color: BearyColors.ink, alignment: .right, lineBreakMode: .byTruncatingTail)
        let subtitleLabel = makeLabel(font: BearyDynamicType.secondaryFont(), color: BearyColors.gray, lineBreakMode: .byTruncatingTail)
        container.addSubview(titleLabel)
        container.addSubview(valueLabel)
        container.addSubview(subtitleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: container.topAnchor),
            titleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: BearySpace.md),
            valueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: BearySpace.xs),
            subtitleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return (container, valueLabel, subtitleLabel)
    }
}

/// 子页行按压视觉反馈（审查批3条47 自 BearySettingsSubpages2 迁入共享工厂旁）：
/// 只降透明度到 0.55，与主页 rowGesture 的 0.9 是两档现行值，统一待预览。
/// 两段时长与全站按压口径一致：按下 0.1s、抬手 0.16s（BearyMotion.micro）。
final class BearySettingsRowPressTarget: NSObject {
    static let shared = BearySettingsRowPressTarget()
    @objc func pressDown(_ sender: UIButton) {
        UIView.animate(withDuration: 0.1) { sender.superview?.alpha = 0.55 } // beary-lint: allow
    }
    @objc func pressUp(_ sender: UIButton) {
        UIView.animate(withDuration: BearyMotion.micro) { sender.superview?.alpha = 1 }
    }

}

/// 状态 pill：小号描边状态标的唯一实现，只展示、不可点
/// （isUserInteractionEnabled=false）；与可点的标签 chip 分清长相——
/// pill 透明底＋描边，chip 实底无描边（2026-12-12 与 Muse 复核修订）。
/// 两档同一几何（captionSemibold、内边距 xs/sm、半高圆角），只分语义名；
/// 字色与边色分开传（许愿墙橙边深橙字、设备同色）。
final class BearyStatusPill: UIView {
    enum Style {
        case done
        case device
    }

    private let style: Style
    private let label = UILabel()

    init(text: String, style: Style, textColor: UIColor, borderColor: UIColor) {
        self.style = style
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        layer.borderWidth = 1
        layer.bearyDynamicBorderColor = borderColor
        clipsToBounds = true
        isUserInteractionEnabled = false
        setContentHuggingPriority(.defaultHigh, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = BearyDynamicType.captionSemiboldFont()
        label.adjustsFontForContentSizeCategory = true
        label.textColor = textColor
        label.text = text
        addSubview(label)
        let verticalInset: CGFloat = BearySpace.xs
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: BearySpace.sm),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -BearySpace.sm),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }
}

/// 设置开关行行身：点行身即拨开关，点开关本身由开关自己处理、行手势
/// 按位置排除不重复触发（分享成图 BearySheetSwitchRowView 同款口径）。
final class BearySettingsSwitchRowStackView: UIStackView {
    weak var bearySwitchToggle: UISwitch?

    func bearyInstallSwitchTap(on view: UIView) {
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(bearySwitchRowTapped(_:))))
    }

    @objc private func bearySwitchRowTapped(_ gesture: UITapGestureRecognizer) {
        guard let toggle = bearySwitchToggle, toggle.isEnabled, let host = gesture.view else { return }
        let location = gesture.location(in: host)
        let toggleFrame = toggle.convert(toggle.bounds, to: host)
        guard !toggleFrame.contains(location) else { return }
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
    }
}


// MARK: - Real icon openings for grouped settings and drawer cards

/// Only the mask on the background view is punched out. Never mask the card's
/// layer: doing that would erase the icons as well as the fill.
private final class BearyIconCutoutCardView: UIView {
    private let paperFill = UIView()
    private let openingMask = CAShapeLayer()
    private var lastBounds = CGRect.null
    private var lastOpenings: [CGRect] = []

    override var backgroundColor: UIColor? {
        get { paperFill.backgroundColor }
        set {
            super.backgroundColor = .clear
            paperFill.backgroundColor = newValue
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        super.backgroundColor = .clear
        paperFill.isOpaque = false
        paperFill.isUserInteractionEnabled = false
        paperFill.isAccessibilityElement = false
        paperFill.accessibilityElementsHidden = true
        insertSubview(paperFill, at: 0)
        openingMask.fillRule = .evenOdd
        openingMask.fillColor = UIColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep the same continuous outer shape without clipping row contents
        // to the holes; only the independently coloured background is masked.
        paperFill.frame = bounds
        paperFill.layer.cornerRadius = layer.cornerRadius
        paperFill.layer.cornerCurve = layer.cornerCurve
        paperFill.clipsToBounds = true

        var openings: [CGRect] = []
        func collect(_ node: UIView, hidden: Bool) {
            if node === paperFill || (node !== self && node is BearyIconCutoutCardView) { return }
            let invisible = hidden || node.isHidden
            if let icon = node as? BearyRowIconCutoutView {
                icon.setCutoutActive(true)
                guard !invisible, !icon.bounds.isEmpty else { return }
                let rect = icon.convert(icon.bounds, to: paperFill)
                guard !rect.isEmpty, !rect.isInfinite, !rect.isNull,
                      paperFill.bounds.contains(rect) else { return }
                openings.append(rect)
                return
            }
            for child in node.subviews { collect(child, hidden: invisible) }
        }
        for child in subviews { collect(child, hidden: false) }
        guard lastBounds != paperFill.bounds || lastOpenings != openings else { return }
        lastBounds = paperFill.bounds
        lastOpenings = openings

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if openings.isEmpty {
            paperFill.layer.mask = nil
        } else {
            let path = UIBezierPath(rect: paperFill.bounds)
            for rect in openings {
                let radius = min(BearyCorners.single, rect.width / 2, rect.height / 2)
                path.append(UIBezierPath(roundedRect: rect, cornerRadius: radius))
            }
            openingMask.frame = paperFill.bounds
            openingMask.path = path.cgPath
            paperFill.layer.mask = openingMask
        }
        CATransaction.commit()
    }
}

/// Existing row factory creates this marker. Outside a cutout-aware group
/// the old container appearance stays exactly as before.
private final class BearyRowIconCutoutView: UIView {
    private let ordinaryColor: UIColor
    private weak var card: BearyIconCutoutCardView?
    private var lastRect = CGRect.null
    private var cutoutActive = false

    // A stack can move an unchanged-size icon after collapsing another row.
    // Origin-only changes do not necessarily call layoutSubviews.
    override var frame: CGRect {
        didSet { if oldValue != frame { card?.setNeedsLayout() } }
    }
    override var center: CGPoint {
        didSet { if oldValue != center { card?.setNeedsLayout() } }
    }

    init(ordinaryColor: UIColor) {
        self.ordinaryColor = ordinaryColor
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = ordinaryColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setCutoutActive(_ active: Bool) {
        guard cutoutActive != active else { return }
        cutoutActive = active
        backgroundColor = active ? .clear : ordinaryColor
    }

    private func updateCard() {
        var ancestor = superview
        var next: BearyIconCutoutCardView?
        while let candidate = ancestor {
            if let group = candidate as? BearyIconCutoutCardView {
                next = group
                break
            }
            ancestor = candidate.superview
        }
        if card !== next {
            card?.setNeedsLayout()
            card = next
            lastRect = .null
            next?.setNeedsLayout()
        }
        setCutoutActive(next != nil)
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        updateCard()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateCard()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateCard()
        if let card {
            let rect = convert(bounds, to: card)
            if rect != lastRect {
                lastRect = rect
                card.setNeedsLayout()
            }
        }
    }
}
