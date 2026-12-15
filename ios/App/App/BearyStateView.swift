import UIKit

// ===== BearyStateView 统一状态视图（B 批）=====
// 空态 / 加载态 / 错误重试态 / 未登录引导态共用一处组件，后续各页接入时只换本视图，
// 不动各页自身的显隐逻辑（本批示范接入见 BearyTrashViewController 的失败态）。
// 结构（竖向居中栈）：图标圆（56 圈 surface2 底＋28 图标；无图标时整行隐藏）
// ＋标题（18 semibold ink）＋副文案（15 gray，宽 ≤280、最多 2 行居中）＋
// 动作钮（BearyButton，高 ≥48 胶囊、左右内距 24；调用方可传其他工厂样式，
// 高取 max(48, 样式高)）。间距图标→标题 16／标题→副文 8／副文→钮 20。
// 2026-12-14 批1：与 BearyEmptyStateView 两套空态合一改档（旧标题 15／
// 副文 12／钮 44 圆角 12／图标 54），数值只改组件、调用点不动。
// 失败态统一重试钮：图标 icon_refresh 15pt＋标题「重试」（configure 传 actionIconName，
// 图标与间距见 applyActionIcon；不传则无图标，旧调用方不动）。
// 加载态：三点跳动（可见改动 B 组，Li 2026-12-12 点头；与信息流脚部
// 同一份 BearyThreeDotsView，橙色）；加载时动作钮隐藏。
// 边框重刷：动作钮边框是 CGColor，赋值时固化——traitCollectionDidChange 内重赋
// （钮自身也会重刷；本视图再兜底一层，空态按钮边框深浅切换不跟随的问题不再复发）。
// 调用：configure(...) 一次配齐；无标题/副文案/动作时对应行自动隐藏；动作走闭包 onAction。
// 宽度说明：本视图自身无固定宽，放在 center 对齐的栈内时宽由内容决定；
// 副文案自带 ≤280 且 ≤栈宽的上限约束，长文案按 280 换行、超 2 行截断。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// Word-wrap fallback for spaceless runs (long English word, URL): UILabel
/// word wrapping cuts such a run off instead of breaking it, so insert a
/// zero-width spaces inside spaceless runs longer than 12 ASCII word
/// characters, as break opportunities. Normal words and Chinese text are
/// untouched; callers keep the original string for accessibility labels.
private func bearyBreakableText(_ text: String?) -> String? {
    guard let text = text else { return nil }
    let wordChars = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=%")
    let chars = Array(text)
    var result = ""
    var index = 0
    while index < chars.count {
        if wordChars.contains(chars[index]) {
            var end = index
            while end < chars.count && wordChars.contains(chars[end]) { end += 1 }
            let run = Array(chars[index..<end])
            if run.count > 12 {
                for (offset, char) in run.enumerated() {
                    result.append(char)
                    if (offset + 1) % 6 == 0 && offset + 1 < run.count {
                        result.append("\u{200B}")
                    }
                }
            } else {
                result += String(run)
            }
            index = end
        } else {
            result.append(chars[index])
            index += 1
        }
    }
    return result
}

enum BearyStateKind {
    case empty
    case loading
    case error
    case login
}

final class BearyStateView: UIView {

    private let stack = UIStackView()
    private let iconCircle = UIView()
    private let iconView = UIImageView()
    private let loadingDots = BearyThreeDotsView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var actionButton: BearyButton = BearyButton(style: .secondaryOutline(.regular))
    private var actionButtonStyle: BearyButtonStyle = .secondaryOutline(.regular)
    private var actionHeightConstraint: NSLayoutConstraint?
    /// 动作钮图标在位时的最小宽下限（UIButton 固有宽不含 titleEdgeInsets，
    /// 见 applyActionIcon；样式重建时随旧钮一起清掉）。
    private var actionIconWidthConstraint: NSLayoutConstraint?
    private var actionHandler: (() -> Void)?
    private var visibilityGeneration = 0
    /// 目标显隐态（调用方最后一次要求的状态，与 super.isHidden 的实际值分开记，
    /// 淡出在途时两者会暂时不一致，靠它判断重显是不是“已经在目标态”）。
    private var targetHidden = false
    /// 淡出动画是否在途（在途时 super.isHidden 仍为 false，不能只凭它判断显隐）。
    private var fadeOutInFlight = false
    /// polish-p3-31：错误态播报去重（同一文案重复 configure 不重复播报）。
    private var lastAnnouncedErrorText: String?
    /// configure 时还没挂进 window 的错误文案：挂窗后补播报一次。
    /// 时间线失败态先 configure 再赋给 tableView.backgroundView，
    /// configure 当刻 window 为 nil，只靠当刻播报会被整段吞掉。
    private var pendingErrorAnnouncement: String?

    /// 状态切换淡入淡出（视觉清单 Grok 项 5.2）：只动本视图 alpha（0.18s
    /// curveEaseOut，BearyMotion.localStateDuration），各页显隐条件一字不动。减动效时直接设终值。
    /// 注意：隐藏不能先设 isHidden 再播动画（隐藏后动画不可见），故
    /// 隐藏时先淡出、动画完成后再真正隐藏；快速反复切换时以目标态＋代次为准：
    /// 淡出在途时重显不再被“实际 isHidden 仍为 false”提前返回吞掉，而是先
    /// 作废旧淡出（代次＋1、清在途旗、取消图层动画），再按最终态重新呈现。
    override var isHidden: Bool {
        get { super.isHidden }
        set {
            if newValue == targetHidden && super.isHidden == newValue && !fadeOutInFlight { return }
            targetHidden = newValue
            if !newValue {
                visibilityGeneration += 1
                fadeOutInFlight = false
                layer.removeAllAnimations()
                super.isHidden = false
                if BearyMotion.animated(true) {
                    alpha = 0
                    UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: .curveEaseOut, animations: { self.alpha = 1 }, completion: nil)
                } else {
                    alpha = 1
                }
            } else {
                if BearyMotion.animated(true) && alpha > 0 {
                    visibilityGeneration += 1
                    fadeOutInFlight = true
                    let generation = visibilityGeneration
                    UIView.animate(withDuration: BearyMotion.localStateDuration, delay: 0, options: .curveEaseOut, animations: { self.alpha = 0 }, completion: { [weak self] _ in
                        guard let self = self else { return }
                        self.fadeOutInFlight = false
                        guard self.visibilityGeneration == generation else { return }
                        self.hideAfterFade()
                    })
                } else {
                    visibilityGeneration += 1
                    fadeOutInFlight = false
                    super.isHidden = true
                    alpha = 1
                }
            }
        }
    }

    /// 淡出完成后的真正隐藏：super 调用不能留在显式捕获 self 的闭包里
    ///（Swift 6：using 'super' in a closure where 'self' is explicitly captured
    /// is not yet supported），故抽到本方法里，闭包内只调 self。
    /// 代次校验仍在闭包里做，本方法只做“隐藏 + alpha 复位”两件事。
    private func hideAfterFade() {
        super.isHidden = true
        alpha = 1
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        self.build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        self.build()
    }

    private func build() {
        stack.axis = .vertical
        stack.alignment = .center
        // 批1合一间距：图标→标题 16（栈默认），标题→副文 8、副文→钮 20 走 custom。
        stack.spacing = BearySpace.lg
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        iconCircle.backgroundColor = BearyColors.surface2
        iconCircle.layer.borderWidth = 0
        iconCircle.layer.cornerRadius = Self.iconCircleDiameter / 2
        iconCircle.layer.masksToBounds = true
        iconCircle.translatesAutoresizingMaskIntoConstraints = false

        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // polish-p3-31：图标与转圈是装饰，不单独停靠（状态由标题＋副文案合并播报）。
        iconCircle.isAccessibilityElement = false
        iconView.isAccessibilityElement = false
        loadingDots.isAccessibilityElement = false

        loadingDots.translatesAutoresizingMaskIntoConstraints = false
        loadingDots.isHidden = true

        titleLabel.font = BearyDynamicType.emptyStateTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = BearyDynamicType.smallBodyFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xxl, bottom: 0, right: BearySpace.xxl)
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.bearyAddPressFeedback()

        stack.addArrangedSubview(iconCircle)
        iconCircle.addSubview(iconView)
        stack.addArrangedSubview(loadingDots)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(actionButton)
        stack.setCustomSpacing(BearySpace.sm, after: titleLabel)
        stack.setCustomSpacing(BearySpace.xl, after: subtitleLabel)

        let heightConstraint = actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.actionButtonMinHeight)
        heightConstraint.isActive = true
        self.actionHeightConstraint = heightConstraint

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            iconCircle.widthAnchor.constraint(equalToConstant: Self.iconCircleDiameter),
            iconCircle.heightAnchor.constraint(equalToConstant: Self.iconCircleDiameter),
            iconView.centerXAnchor.constraint(equalTo: iconCircle.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconCircle.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconPointSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconPointSize),
            loadingDots.centerXAnchor.constraint(equalTo: stack.centerXAnchor),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.subtitleMaxWidth),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
        ])
    }

    /// 批1合一数值：图标圆 56／圆内图标 28／副文宽上限 280／动作钮高下限 48。
    private static let iconCircleDiameter: CGFloat = 56
    private static let iconPointSize: CGFloat = 28
    private static let subtitleMaxWidth: CGFloat = 280
    private static let actionButtonMinHeight: CGFloat = 48

    /// 动作钮胶囊圆角随实际高走半高（大字号高生长时仍是胶囊，
    /// 不写死 24）；BearyButton 只在 init 设样式圆角，此处覆写不被刷回
    /// （refreshChrome 只刷边框色）。
    override func layoutSubviews() {
        super.layoutSubviews()
        actionButton.layer.cornerRadius = actionButton.bounds.height / 2
    }

    /// configure 时未挂窗的错误态，挂进 window 后补播报一次（去重口径同 configure）。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, let pending = pendingErrorAnnouncement,
              pending != lastAnnouncedErrorText else { return }
        pendingErrorAnnouncement = nil
        lastAnnouncedErrorText = pending
        UIAccessibility.post(notification: .announcement, argument: pending)
    }

    /// 一次配齐。kind 只决定加载转圈与否（loading 时图标换转圈、动作钮隐藏）；
    /// 其余行一律按参数有无显隐：iconName 为 nil 则图标圆整行隐藏，actionTitle 为 nil
    /// 则动作钮隐藏；actionStyle 变化时动作钮按新样式重建（工厂钮样式在 init 后不可换）。
    /// actionIconName：动作钮左侧图标（失败态统一重试钮传 "icon_refresh"，其余态不传；
    /// 不传时动作钮无图标，旧调用方视觉一字不动）。
    func configure(kind: BearyStateKind, title: String?, subtitle: String?, iconName: String?, actionTitle: String?, actionStyle: BearyButtonStyle = .secondaryOutline(.regular), actionIconName: String? = nil, onAction: (() -> Void)? = nil) {
        // 已在屏时换态（加载→空→错误）：内容交叉淡化＋高度让位；
        // 同态重复 configure 不重播，未进窗口/减动效直设。
        let newSignature = "\(kind)|\(title ?? "")|\(subtitle ?? "")|\(iconName ?? "")|\(actionTitle ?? "")"
        let shouldCrossfade = window != nil && !isHidden && lastConfigureSignature != nil && lastConfigureSignature != newSignature
        lastConfigureSignature = newSignature
        if shouldCrossfade {
            // 换态高度同钟：先落新态再动画 superview 布局，高度
            // 让位与内容淡入同一 micro（旧 crossfade 只淡内容、
            // 高度瞬跳）。
            applyConfigure(kind: kind, title: title, subtitle: subtitle, iconName: iconName, actionTitle: actionTitle, actionStyle: actionStyle, actionIconName: actionIconName, onAction: onAction)
            stack.alpha = 0
            stack.transform = CGAffineTransform(translationX: 0, y: BearySpace.xs)
            UIView.animate(withDuration: BearyMotion.micro, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: {
                self.stack.alpha = 1
                self.stack.transform = .identity
                self.superview?.layoutIfNeeded()
            })
            return
        }
        applyConfigure(kind: kind, title: title, subtitle: subtitle, iconName: iconName, actionTitle: actionTitle, actionStyle: actionStyle, actionIconName: actionIconName, onAction: onAction)
    }

    private var lastConfigureSignature: String?

    private func applyConfigure(kind: BearyStateKind, title: String?, subtitle: String?, iconName: String?, actionTitle: String?, actionStyle: BearyButtonStyle = .secondaryOutline(.regular), actionIconName: String? = nil, onAction: (() -> Void)? = nil) {
        let isLoading = (kind == .loading)
        if let name = iconName, isLoading == false {
            iconCircle.isHidden = false
            iconView.isHidden = false
            loadingDots.isHidden = true
            loadingDots.stopAnimating()
            iconView.image = BearyIconImages.image(named: name, pointSize: Self.iconPointSize)
        } else if isLoading {
            iconCircle.isHidden = true
            iconView.isHidden = true
            loadingDots.isHidden = false
            loadingDots.startAnimating()
        } else {
            iconCircle.isHidden = true
            iconView.isHidden = true
            loadingDots.isHidden = true
            loadingDots.stopAnimating()
        }
        titleLabel.text = bearyBreakableText(title)
        titleLabel.isHidden = (title == nil)
        subtitleLabel.text = bearyBreakableText(subtitle)
        subtitleLabel.isHidden = (subtitle == nil)
        // 无副文时标题直达动作钮：标题后距改 20（有副文时 8 接副文、副文后 20 接钮）。
        stack.setCustomSpacing(subtitle == nil ? BearySpace.xl : BearySpace.sm, after: titleLabel)
        // polish-p3-31：标题＋副文案合并为一个读屏停靠；错误态变化时播报。
        // Word wrapping: English breaks at word boundaries and Chinese
        // wraps as before; spaceless long runs get break opportunities
        // from bearyBreakableText so they wrap instead of cutting off.
        let combinedParts = [title, subtitle].compactMap { $0 }.filter { !$0.isEmpty }
        let combinedText = combinedParts.count == 2
            ? String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), combinedParts[0], combinedParts[1])
            : (combinedParts.first ?? "")
        if title != nil {
            titleLabel.isAccessibilityElement = true
            titleLabel.accessibilityLabel = combinedText.isEmpty ? nil : combinedText
            subtitleLabel.isAccessibilityElement = false
            subtitleLabel.accessibilityLabel = nil
        } else {
            titleLabel.isAccessibilityElement = false
            titleLabel.accessibilityLabel = nil
            subtitleLabel.isAccessibilityElement = true
            subtitleLabel.accessibilityLabel = combinedText.isEmpty ? nil : combinedText
        }
        if kind == .error, !combinedText.isEmpty, combinedText != lastAnnouncedErrorText {
            if window != nil {
                lastAnnouncedErrorText = combinedText
                pendingErrorAnnouncement = nil
                UIAccessibility.post(notification: .announcement, argument: combinedText)
            } else {
                pendingErrorAnnouncement = combinedText
            }
        } else if kind != .error {
            lastAnnouncedErrorText = nil
            pendingErrorAnnouncement = nil
        }
        self.actionHandler = onAction
        if let actionTitle = actionTitle, isLoading == false {
            if actionStyle != self.actionButtonStyle {
                self.rebuildActionButton(style: actionStyle)
            }
            actionButton.setTitle(actionTitle, for: .normal)
            actionButton.isHidden = false
            self.actionHeightConstraint?.constant = max(Self.actionButtonMinHeight, actionStyle.height)
            // 失败态统一重试钮带官方 icon_refresh（调用方显式传图优先）；
            // 此前先设图再被 applyActionIcon(nil) 清掉，图标实际没显示。
            self.applyActionIcon(name: actionIconName ?? (kind == .error ? "icon_refresh" : nil), title: actionTitle)
        } else {
            actionButton.isHidden = true
            self.actionHandler = nil
            self.clearActionIcon()
        }
    }

    /// 动作钮图标（Feed 重试钮同款：icon_refresh 15pt、标题左留 6pt 间距）。
    /// UIButton 固有宽不含 titleEdgeInsets：图标在位时另给最小宽下限
    ///（图宽 + 6 间距 + 实测标题宽 + 左右内边距各 24），免标题被裁 6pt；
    /// 下限约束只保底，大字号时标题仍可向外生长。
    private func applyActionIcon(name: String?, title: String) {
        self.clearActionIcon()
        guard let name = name, let icon = BearyIconImages.image(named: name, pointSize: 15) else { return }
        actionButton.setImage(icon, for: .normal)
        // 图标与标题间距 6pt：Feed 重试钮同款固定光学间距，BearySpace 无 6pt 档
        //（xs 4／sm 8），不改走 token，行尾 allow。
        actionButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 6, bottom: 0, right: 0)  // beary-lint: allow
        let titleFont = actionButton.titleLabel?.font ?? actionButtonStyle.titleFont
        let titleWidth = ceil((title as NSString).size(withAttributes: [.font: titleFont]).width)
        let minWidth = icon.size.width + 6 + titleWidth + BearySpace.xxl * 2
        let constraint = actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: minWidth)
        constraint.isActive = true
        self.actionIconWidthConstraint = constraint
    }

    /// 清掉动作钮图标与随附的间距／最小宽约束（无图标态与样式重建前调）。
    private func clearActionIcon() {
        self.actionIconWidthConstraint?.isActive = false
        self.actionIconWidthConstraint = nil
        actionButton.setImage(nil, for: .normal)
        actionButton.titleEdgeInsets = .zero
    }

    /// 工厂钮样式在 init 后不可换：样式变化时拆旧建新，约束/动作/按压反馈随新钮重挂。
    private func rebuildActionButton(style: BearyButtonStyle) {
        let wasHidden = actionButton.isHidden
        // 图标最小宽约束挂在旧钮上：先清掉（图标本身由 configure 在新钮上重配）。
        self.actionIconWidthConstraint?.isActive = false
        self.actionIconWidthConstraint = nil
        stack.removeArrangedSubview(actionButton)
        actionButton.removeFromSuperview()
        self.actionHeightConstraint = nil
        let button = BearyButton(style: style)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xxl, bottom: 0, right: BearySpace.xxl)
        button.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        button.bearyAddPressFeedback()
        button.isHidden = wasHidden
        stack.addArrangedSubview(button)
        let heightConstraint = button.heightAnchor.constraint(greaterThanOrEqualToConstant: max(Self.actionButtonMinHeight, style.height))
        heightConstraint.isActive = true
        self.actionButton = button
        self.actionButtonStyle = style
        self.actionHeightConstraint = heightConstraint
    }

    @objc private func actionTapped() {
        self.actionHandler?()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            // CGColor 只在赋值时解析一次：深浅切换时重赋动作钮边框，
            // 空态按钮边框不再停留在旧主题色（钮自身 trait 处理之外再兜底一层）。
            self.actionButton.refreshChrome()
        }
    }
}

// ===== BearyEmptyStateView 统一空态视图（审查 G16）=====
// 全站空态同一款：手绘熊脸线图标 icon_mood（56pt，墨色 tint）＋标题
// （18 semibold ink）＋可选副文案（15 灰，宽 ≤280、最多 2 行）＋可选 CTA
// （高 ≥48 胶囊、左右内距 24）。间距图标→标题 16／标题→副文 8／副文→钮 20。
// 2026-12-14 批1与 BearyStateView 合一改档，两套数值一致；区别只剩图标形态：
// 空态熊脸本身就是视觉、56pt 裸图标，失败／加载／登录态走 StateView 灰圆。
// 副文案可点：subtitleAction 非空时副文案改走文字钮（广场「写一篇」同款），
// 外观与副文案一致，只多一个按钮 trait。
final class BearyEmptyStateView: UIView {

    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    // polish-p3-30：副文案钮热区扩 44（BearyHit44Button）；可点样式区分待预览。
    private let subtitleButton = BearyHit44Button(type: .system)
    private var actionButton: BearyButton = BearyButton(style: .secondaryOutline(.regular))
    private var subtitleHandler: (() -> Void)?
    private var actionHandler: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        build()
    }

    private func build() {
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = BearySpace.lg
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        // polish-p3-31：熊脸图标是装饰，不单独停靠。
        iconView.isAccessibilityElement = false
        if let bear = BearyIconImages.image(named: "icon_mood", pointSize: Self.iconPointSize) {
            iconView.image = bear
        }

        titleLabel.font = BearyDynamicType.emptyStateTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 0
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = BearyDynamicType.smallBodyFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        subtitleLabel.textAlignment = .center
        subtitleLabel.numberOfLines = 0
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleButton.titleLabel?.font = BearyDynamicType.smallBodyFont()
        subtitleButton.titleLabel?.adjustsFontForContentSizeCategory = true
        subtitleButton.titleLabel?.numberOfLines = 0
        subtitleButton.titleLabel?.lineBreakMode = .byTruncatingTail
        subtitleButton.titleLabel?.textAlignment = .center
        subtitleButton.setTitleColor(BearyColors.gray, for: .normal)
        subtitleButton.translatesAutoresizingMaskIntoConstraints = false
        subtitleButton.addTarget(self, action: #selector(subtitleTapped), for: .touchUpInside)
        subtitleButton.bearyAddPressFeedback()

        actionButton.translatesAutoresizingMaskIntoConstraints = false
        actionButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xxl, bottom: 0, right: BearySpace.xxl)
        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.bearyAddPressFeedback()

        stack.addArrangedSubview(iconView)
        stack.addArrangedSubview(titleLabel)
        stack.addArrangedSubview(subtitleLabel)
        stack.addArrangedSubview(subtitleButton)
        stack.addArrangedSubview(actionButton)
        stack.setCustomSpacing(BearySpace.sm, after: titleLabel)
        stack.setCustomSpacing(BearySpace.xl, after: subtitleLabel)
        stack.setCustomSpacing(BearySpace.xl, after: subtitleButton)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Self.iconPointSize),
            iconView.heightAnchor.constraint(equalToConstant: Self.iconPointSize),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: Self.subtitleMaxWidth),
            subtitleLabel.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            subtitleButton.widthAnchor.constraint(lessThanOrEqualToConstant: Self.subtitleMaxWidth),
            subtitleButton.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor),
            actionButton.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.actionButtonMinHeight),
        ])
    }

    /// 批1合一数值（与 BearyStateView 同值）：熊脸 56／副文宽上限 280／钮高下限 48。
    private static let iconPointSize: CGFloat = 56
    private static let subtitleMaxWidth: CGFloat = 280
    private static let actionButtonMinHeight: CGFloat = 48

    /// 动作钮胶囊圆角随实际高走半高，同 BearyStateView。
    override func layoutSubviews() {
        super.layoutSubviews()
        actionButton.layer.cornerRadius = actionButton.bounds.height / 2
    }

    /// 一次配齐：标题必有；副文案与 CTA 按有无显隐；subtitleAction 非空时
    /// 副文案本身可点（不另占一行 CTA）。
    func configure(title: String, subtitle: String? = nil, subtitleAction: (() -> Void)? = nil, actionTitle: String? = nil, onAction: (() -> Void)? = nil) {
        titleLabel.text = bearyBreakableText(title)
        subtitleLabel.text = bearyBreakableText(subtitle)
        subtitleLabel.isHidden = subtitle == nil || subtitleAction != nil
        // 无副文（标签与可点钮都隐藏）时标题直达动作钮：标题后距改 20。
        stack.setCustomSpacing(subtitle == nil ? BearySpace.xl : BearySpace.sm, after: titleLabel)
        // polish-p3-31：标题＋副文案合并为一个读屏停靠；副文案可点时它本身是按钮、单独停靠。
        if subtitleAction == nil, let subtitle = subtitle, !subtitle.isEmpty {
            titleLabel.isAccessibilityElement = true
            titleLabel.accessibilityLabel = String(format: NSLocalizedString("state.combined.accessibility_label_format", comment: ""), title, subtitle)
            subtitleLabel.isAccessibilityElement = false
            subtitleLabel.accessibilityLabel = nil
        } else {
            titleLabel.isAccessibilityElement = true
            titleLabel.accessibilityLabel = title
        }
        subtitleButton.isHidden = subtitleAction == nil
        if let subtitle = subtitle, subtitleAction != nil {
            subtitleButton.setTitle(bearyBreakableText(subtitle), for: .normal)
            subtitleButton.accessibilityLabel = subtitle
        }
        self.subtitleHandler = subtitleAction
        self.actionHandler = onAction
        if let actionTitle = actionTitle {
            actionButton.setTitle(actionTitle, for: .normal)
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
            self.actionHandler = nil
        }
    }

    @objc private func subtitleTapped() {
        self.subtitleHandler?()
    }

    @objc private func actionTapped() {
        self.actionHandler?()
    }
}
