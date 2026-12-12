import UIKit

// ===== 通用确认底 sheet（第四轮审计 12：居中 Alert 迁底部弹窗）=====
// 一处通用确认弹窗，走系统底部 sheet（UISheetPresentationController，见
// BearySystemSheet）。调用方只给标题/说明/按钮，不各自再写 UIAlertController。
// 按钮顺序：非取消按钮按调用方顺序在上，取消按钮永远垫底（iOS 动作表口径）。
// 点按按钮先关 sheet、关完再跑回调——回调里要再弹 sheet（如注销两步确认）
// 或出分享面板时，调用方仍是原 presenter，不会叠在正在退场的 sheet 上。
// 抓手下滑/遮罩点按关闭默认只关 sheet、不跑任何回调；调用方若有“必须给结论”
// 的回调（如可见性切换的 busy 清理，见 r16-16 引用门禁），传
// onDismissWithoutAction：未点任何按钮就关闭时调一次，且只调一次。
// 危险操作仍走二次确认（调用方原语义不动），本 sheet 只换呈现容器。
// 字号走规范语义入口：标题 sheet 档 15 bold（smallActionFont），
// 说明 15 regular（smallBodyFont）；按钮走 BearyButton 工厂（常规 16 semibold）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyConfirmSheet {

    struct Action {
        enum Style { case `default`, cancel, destructive }
        let title: String
        let style: Style
        let handler: (() -> Void)?
        /// 禁用态（默认 true）：详情页更多菜单的过期编辑／已举报两项置灰用；
        /// 后续菜单支（Timeline/Feed/Profile 卡片菜单）复用本扩展。
        let isEnabled: Bool
        /// 选中态（默认 false）：仅档位选择器这类“当前档”用，选中钮左侧挂
        /// 官方 icon_check 图标＋标题加粗（r21-A13：文字勾号“✓”改官方图标，
        /// 文字与选中状态分别表达）；其余确认弹窗不受影响。
        let isSelected: Bool
        /// 行首图标名（默认 nil）：菜单项用，收藏项传 icon_bookmark／
        /// icon_bookmark_fill（21pt，ink 色）；与 isSelected 的行尾
        /// icon_check 互斥——isSelected 为 true 时不渲染行首图标。
        let iconName: String?
        /// 行首图标着色（默认 nil）：nil 时图标随行字色 tint（原口径）；
        /// 有值时图标单独按此色 tint、标题仍走行字色。收藏行用：
        /// 已收藏传 bookmarkGold，未收藏传 nil（空心＋ink 不着色）。
        let iconTintColor: UIColor?
        init(title: String, style: Style = .default, handler: (() -> Void)? = nil, isEnabled: Bool = true, isSelected: Bool = false, iconName: String? = nil, iconTintColor: UIColor? = nil) {
            self.title = title
            self.style = style
            self.handler = handler
            self.isEnabled = isEnabled
            self.isSelected = isSelected
            self.iconName = iconName
            self.iconTintColor = iconTintColor
        }
    }

    /// 注销确认用的显式勾选项（第 5 条定版：默认不勾；只在调用方传 toggle
    /// 时出现，其余确认弹窗不受影响）。
    struct Toggle {
        let title: String
        let subtitle: String?
        let isOn: Bool
        let onChange: ((Bool) -> Void)?
        init(title: String, subtitle: String? = nil, isOn: Bool = false, onChange: ((Bool) -> Void)? = nil) {
            self.title = title
            self.subtitle = subtitle
            self.isOn = isOn
            self.onChange = onChange
        }
    }

    /// 从 presenter 弹出确认底 sheet（presenter 即原 alert 的 present 方）。
    /// - Parameter onDismissWithoutAction: 未点任何按钮就关闭（叉叉/遮罩/下滑）
    ///   时调一次；点过按钮后关闭不调；不传则关闭时什么都不做。
    static func show(from presenter: UIViewController, title: String, message: String?, actions: [Action], toggle: Toggle? = nil, onDismissWithoutAction: (() -> Void)? = nil) {
        // 有在途弹窗时不叠弹：presenter 已 present 另一弹窗时再 present 会被
        // 系统静默丢弃、点按无反应（草稿箱 exitWithUndoGuard 同款口径）；
        // 先到的弹窗为准，只跳过本次弹出，不动已有弹窗的关闭行为。
        let presenter = BearyPlusGate.topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else {
            presenter.transitionCoordinator?.animate(alongsideTransition: nil) { _ in
                show(from: presenter, title: title, message: message, actions: actions, toggle: toggle, onDismissWithoutAction: onDismissWithoutAction)
            }
            return
        }
        let sheet = BearyConfirmSheetViewController(title: title, message: message, actions: actions, toggle: toggle, onDismissWithoutAction: onDismissWithoutAction)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyConfirmSheetViewController: UIViewController, BearySystemSheetSizing {

    private let sheetTitle: String
    private let sheetMessage: String?
    private let sheetActions: [BearyConfirmSheet.Action]
    private let sheetToggle: BearyConfirmSheet.Toggle?
    private let onDismissWithoutAction: (() -> Void)?

    /// 只解析一次：点按行 / 关闭入口任一先到即定局，后到的直接丢弃，
    /// 防 onDismissWithoutAction 与按钮回调双跑。
    private var resolved = false

    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let buttonStack = UIStackView()

    /// 非取消在上、取消垫底（iOS 动作表口径；原 alert 的按钮文案与顺序语义不变）。
    private var orderedActions: [BearyConfirmSheet.Action] {
        let nonCancel = sheetActions.filter { $0.style != .cancel }
        let cancel = sheetActions.filter { $0.style == .cancel }
        return nonCancel + cancel
    }

    init(title: String, message: String?, actions: [BearyConfirmSheet.Action], toggle: BearyConfirmSheet.Toggle? = nil, onDismissWithoutAction: (() -> Void)? = nil) {
        self.sheetTitle = title
        self.sheetMessage = message
        self.sheetActions = actions
        self.sheetToggle = toggle
        self.onDismissWithoutAction = onDismissWithoutAction
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.layer.cornerRadius = BearySheetChrome.topCornerRadius
        view.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        view.layer.masksToBounds = true

        // 空标题时标题行整个折叠：不建 label、不参与布局，首行直接贴顶距
        // （个人页 ••• 菜单等无标题调用方，上面不再空一大块）；有标题时原样。
        let hasTitle = !sheetTitle.isEmpty
        if hasTitle {
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.text = sheetTitle
            titleLabel.font = BearyDynamicType.smallActionFont()
            titleLabel.textColor = BearyColors.ink
            titleLabel.numberOfLines = 0
            view.addSubview(titleLabel)
        }

        let hasMessage = (sheetMessage?.isEmpty == false)
        if hasMessage {
            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            messageLabel.text = sheetMessage
            messageLabel.font = BearyDynamicType.smallBodyFont()
            messageLabel.textColor = BearyColors.gray
            messageLabel.numberOfLines = 0
            view.addSubview(messageLabel)
        }

        // 显式勾选项（调用方传 toggle 时才出现）：标题＋说明＋系统开关，默认不勾。
        // 开关行与选项组不同类，单独一张卡（2026-11-30 Li 定分组口径）。
        var toggleCard: BearySheetCardView?
        if let toggle = sheetToggle {
            let toggleTitleLabel = UILabel()
            toggleTitleLabel.text = toggle.title
            toggleTitleLabel.font = BearyDynamicType.smallBodyFont()
            toggleTitleLabel.textColor = BearyColors.ink
            toggleTitleLabel.numberOfLines = 0
            let toggleTextStack = UIStackView(arrangedSubviews: [toggleTitleLabel])
            toggleTextStack.axis = .vertical
            toggleTextStack.spacing = 2
            if let subtitle = toggle.subtitle, !subtitle.isEmpty {
                let toggleSubtitleLabel = UILabel()
                toggleSubtitleLabel.text = subtitle
                toggleSubtitleLabel.font = BearyDynamicType.smallBodyFont()
                toggleSubtitleLabel.textColor = BearyColors.gray
                toggleSubtitleLabel.numberOfLines = 0
                toggleTextStack.addArrangedSubview(toggleSubtitleLabel)
            }
            let toggleSwitch = UISwitch()
            toggleSwitch.isOn = toggle.isOn
            toggleSwitch.setContentHuggingPriority(.required, for: .horizontal)
            toggleSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
            toggleSwitch.accessibilityLabel = toggle.title
            toggleSwitch.addTarget(self, action: #selector(toggleValueChanged(_:)), for: .valueChanged)
            let row = UIStackView(arrangedSubviews: [toggleTextStack, toggleSwitch])
            row.axis = .horizontal
            row.spacing = BearySpace.md
            row.alignment = .center
            // 卡内留白：上下 12、左右 16（内容不贴卡边）。
            row.isLayoutMarginsRelativeArrangement = true
            row.layoutMargins = UIEdgeInsets(top: BearySpace.md, left: BearySpace.lg, bottom: BearySpace.md, right: BearySpace.lg)
            let card = BearySheetCardView()
            card.addRow(row)
            toggleCard = card
        }

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.lg
        // 136 同款旧 bug：默认 .fill 会把多余高度全塞给最后一个按钮（破坏性按钮
        // 常垫底，136 上实测被拉到约 74pt，应为 44pt）；改 .equalSpacing 自称修掉，
        // 但 138 截图实证：只有一个 arranged subview（分组卡）时 .equalSpacing
        // 照样拉伸卡片、卡内 .fill 再把多余全塞给末行，删除行仍约 74pt。
        // 真正的修法在底锚（下）：改 lessThanOrEqualTo，栈贴内容高、不拉伸卡片；
        // .equalSpacing 保留（toggle＋卡片两子视图时只拉大间距）。
        buttonStack.distribution = .equalSpacing
        if let toggleCard {
            buttonStack.addArrangedSubview(toggleCard)
        }
        // 操作钮（2026-11-30 Li 定：底部弹窗分组卡片口径）：
        // 只有一个操作时保持单独主按钮（Threads 式「完成」口径，sheetPrimary
        // 带 1pt ink 25% 描边）；两个及以上时全部进一张分组卡，原顺序、原样式
        // 区分（default／取消 ink 字、destructive 红字、选中行加粗＋右侧 ✓ 图标，
        // 取消仍垫底）。
        if orderedActions.count == 1, let only = orderedActions.first {
            let button: BearyButton
            switch only.style {
            case .default:
                button = BearyButton.sheetPrimary()
            case .destructive:
                button = BearyButton(style: .destructiveOutline(.regular))
            case .cancel:
                button = BearyButton(style: .secondaryOutline(.regular))
            }
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(only.title, for: .normal)
            button.tag = 0
            button.isEnabled = only.isEnabled
            // 选中态口径同原循环分支：官方 icon_check（15pt）＋标题加粗。
            if only.isSelected {
                button.titleLabel?.font = BearyDynamicType.scaledFont(for: UIFont.systemFont(ofSize: 16, weight: .bold))
                button.accessibilityTraits.insert(.selected)
                if let check = BearyIconImages.image(named: "icon_check", pointSize: 15) {
                    button.setImage(check, for: .normal)
                    button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 6)
                    button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.iconTextGap, bottom: 0, right: 0)
                }
            } else if let iconName = only.iconName, let icon = BearyIconImages.image(named: iconName, pointSize: 21) {
                // 行首图标（收藏项单操作分支）：与选中态的 icon_check 互斥。
                button.setImage(icon, for: .normal)
                button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: BearySpacing.iconTextGap)
                button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpacing.iconTextGap, bottom: 0, right: 0)
            }
            // 图标单独着色（默认随按钮 tint；收藏已收藏态传 bookmarkGold）。
            if let iconTintColor = only.iconTintColor {
                button.tintColor = iconTintColor
            }
            // 禁用项另降 alpha（站内同款 0.4），见原循环分支注释。
            button.alpha = only.isEnabled ? 1.0 : 0.4
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            buttonStack.addArrangedSubview(button)
            button.heightAnchor.constraint(equalToConstant: button.style.height).isActive = true
        } else {
            let card = BearySheetCardView()
            for (index, action) in orderedActions.enumerated() {
                let textColor: UIColor = action.style == .destructive ? BearyColors.destructiveText : BearyColors.ink
                let row = BearySheetCardView.makeActionRow(title: action.title, textColor: textColor, isSelected: action.isSelected, isEnabled: action.isEnabled, iconName: action.iconName, iconTintColor: action.iconTintColor)
                row.tag = index
                row.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
                row.bearyAddPressFeedback()
                card.addRow(row, height: BearyButtonStyle.primaryPill(.ink).height)
            }
            buttonStack.addArrangedSubview(card)
        }
        view.addSubview(buttonStack)

        // 顶距 30（抓手顶 10＋高 4＋间距 16）：标题在时标题贴此距，标题空时
        // 首行（说明／勾选行／按钮组）直接贴此距。
        let topInset = BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + 16
        if hasTitle {
            NSLayoutConstraint.activate([
                // 顶部留白与旧抓手区等高：系统抓手占顶区，标题位置不动；
                // 一律不要 ×，标题右缘放回内容边 -16。
                titleLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: topInset),
                titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            ])
        }
        if hasMessage {
            NSLayoutConstraint.activate([
                messageLabel.topAnchor.constraint(equalTo: hasTitle ? titleLabel.bottomAnchor : view.topAnchor, constant: hasTitle ? 8 : topInset),
                messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
                messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            ])
        }
        // 按钮组顶缘：贴说明（无说明贴标题；标题空时贴顶距）。勾选行已进卡、
        // 随按钮组走，不再单独锚点。
        let aboveButtons: UIView? = hasMessage ? messageLabel : (hasTitle ? titleLabel : nil)
        NSLayoutConstraint.activate([
            buttonStack.topAnchor.constraint(equalTo: aboveButtons?.bottomAnchor ?? view.topAnchor, constant: aboveButtons == nil ? topInset : 16),
        ])
        NSLayoutConstraint.activate([
            buttonStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            buttonStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            // 底锚用 ≤ 不用 ==：sheet 高常被高估约 25–30pt（2026-12-06 138 截图
            // 实测：内容 204pt、sheet 约 229pt），== 会把多余高度塞进按钮栈、
            // 再塞进分组卡末行（删除行约 74pt）；≤ 让栈贴内容高，多余只留
            // 底部空白，各行保持 44pt。
            buttonStack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : bearyFallbackWidth(for: view)
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let size = view.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let height = ceil(size.height) + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    @objc private func toggleValueChanged(_ sender: UISwitch) {
        sheetToggle?.onChange?(sender.isOn)
    }

    @objc private func actionTapped(_ sender: UIButton) {
        let index = sender.tag
        guard index >= 0 && index < orderedActions.count else { return }
        let action = orderedActions[index]
        resolved = true
        // 先关 sheet、关完再跑回调（回调里再弹 sheet 或出分享面板时不叠层）。
        dismiss(animated: BearyMotion.animated(true)) {
            action.handler?()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 抓手下滑/遮罩点按关闭是系统 dismiss，不经过按钮回调；
        // 退场完成时 isBeingDismissed 为真，在此补一次回调。
        // 被其他弹窗盖住时 isBeingDismissed 为假，不触发。
        if isBeingDismissed {
            resolveDismissWithoutAction()
        }
    }

    /// 未点任何按钮就关闭时调一次 onDismissWithoutAction；点过按钮后不调。
    private func resolveDismissWithoutAction() {
        guard !resolved else { return }
        resolved = true
        onDismissWithoutAction?()
    }
}

extension UIViewController {
    /// 无标题＋说明＋单个「知道了」钮的底部确认弹窗。
    /// （编辑资料页与个人页两处逐字相同的 presentSimpleAlert 收敛到此；
    /// 文案与按钮样式不变。）
    func presentSimpleAlert(message: String) {
        BearyConfirmSheet.show(from: self, title: "", message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("common.got_it", comment: ""), style: .default),
        ])
    }
}
