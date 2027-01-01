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
// 字号走规范语义入口：标题小灰字 15 regular 左对齐（危险确认后果
// 15 semibold 墨，有说明非危险时标题折叠），说明 15 regular
// （secondaryFont）；按钮走 BearyButton 工厂（常规 16 semibold）。无 ×。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

@MainActor
enum BearySettingsActionSizing {
    static let single: CGFloat = BearySheetChrome.listRowMinHeight
    static let detailed: CGFloat = BearySheetChrome.listRowTwoLineMinHeight
    // All app-owned action sheets use the same independently scrolling action area.
    // Keep the frame fit below Dynamic Type's label compression priority.
    static func scrollableActions(_ stack: UIStackView, in host: UIView) -> UIScrollView {
        let viewport = UIScrollView()
        viewport.translatesAutoresizingMaskIntoConstraints = false
        viewport.contentInsetAdjustmentBehavior = .never
        viewport.delaysContentTouches = false
        host.addSubview(viewport)
        viewport.addSubview(stack)
        let content = viewport.contentLayoutGuide
        let fit = viewport.heightAnchor.constraint(equalTo: stack.heightAnchor)
        fit.priority = UILayoutPriority(rawValue: 740)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: viewport.frameLayoutGuide.widthAnchor),
            viewport.heightAnchor.constraint(lessThanOrEqualTo: stack.heightAnchor),
            fit,
        ])
        let floor = viewport.heightAnchor.constraint(greaterThanOrEqualToConstant: single)
        floor.priority = UILayoutPriority(rawValue: 985)
        floor.isActive = true
        return viewport
    }

    static func preferVisibleHeader(_ scrollView: UIScrollView) {
        let floor = scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: single)
        floor.priority = UILayoutPriority(rawValue: 980)
        floor.isActive = true
    }

    // Input sheets can be squeezed by a keyboard. Text and the original
    // minimum tap area have priority over this extra vertical padding.
    static func preferSingleHeight(_ row: UIView) {
        let preferred = row.heightAnchor.constraint(greaterThanOrEqualToConstant: single)
        preferred.priority = UILayoutPriority(rawValue: 970)
        preferred.isActive = true
    }
}

enum BearyConfirmSheet {

    struct Action {
        enum Style { case `default`, cancel, destructive }
        let title: String
        /// 副标题（默认 nil）：档位选择器用，如原图「支持 HDR」／
        /// 压缩「省空间」；有值时行内标题下挂一行小字。
        let subtitle: String?
        let style: Style
        let handler: (() -> Void)?
        /// 禁用态（默认 true）：详情页更多菜单的过期编辑／已举报两项置灰用；
        /// 后续菜单支（Timeline/Feed/Profile 卡片菜单）复用本扩展。
        let isEnabled: Bool
        /// 选中态（默认 false）：仅档位选择器这类“当前档”用，选中行挂
        /// 官方 icon_check 图标（分组行不加粗、单操作分支加粗）；
        /// 其余确认弹窗不受影响。
        let isSelected: Bool
        /// 行首图标名（默认 nil）：菜单项用，收藏项传 icon_bookmark／
        /// icon_bookmark_fill（21pt，ink 色）；与 isSelected 的行尾
        /// icon_check 互斥——isSelected 为 true 时不渲染行首图标。
        let iconName: String?
        /// 行首图标着色（默认 nil）：nil 时图标随行字色 tint（原口径）；
        /// 有值时图标单独按此色 tint、标题仍走行字色。收藏行用：
        /// 已收藏传 bookmarkGold，未收藏传 nil（空心＋ink 不着色）。
        let iconTintColor: UIColor?
        /// Only the appearance picker previews the new style before dismissal.
        var previewStyle: UIUserInterfaceStyle? = nil
        init(title: String, subtitle: String? = nil, style: Style = .default, handler: (() -> Void)? = nil, isEnabled: Bool = true, isSelected: Bool = false, iconName: String? = nil, iconTintColor: UIColor? = nil) {
            self.title = title
            self.subtitle = subtitle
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

    /// Optional inline scroll content for a confirmation, never a second sheet.
    final class InlineContent {
        let view: UIView
        var layoutDidChange: (() -> Void)?
        init(view: UIView) { self.view = view }
    }

    /// 从 presenter 弹出确认底 sheet（presenter 即原 alert 的 present 方）。
    /// - Parameter onDismissWithoutAction: 未点任何按钮就关闭（遮罩/下滑，无 ×）
    ///   时调一次；点过按钮后关闭不调；不传则关闭时什么都不做。
    static func show(from presenter: UIViewController, title: String, message: String?, actions: [Action], toggle: Toggle? = nil, illustration: BearyIllustration? = nil, inlineContent: InlineContent? = nil, onDismissWithoutAction: (() -> Void)? = nil) {
        // 有在途弹窗时不叠弹：presenter 已 present 另一弹窗时再 present 会被
        // 系统静默丢弃、点按无反应（草稿箱 exitWithUndoGuard 同款口径）；
        // 先到的弹窗为准，只跳过本次弹出，不动已有弹窗的关闭行为。
        let presenter = BearyPlusGate.topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else {
            presenter.transitionCoordinator?.animate(alongsideTransition: nil) { _ in
                show(from: presenter, title: title, message: message, actions: actions, toggle: toggle, illustration: illustration, inlineContent: inlineContent, onDismissWithoutAction: onDismissWithoutAction)
            }
            return
        }
        let sheet = BearyConfirmSheetViewController(title: title, message: message, actions: actions, toggle: toggle, illustration: illustration, onDismissWithoutAction: onDismissWithoutAction)
        sheet.inlineContent = inlineContent
        BearySystemSheet.present(sheet, from: presenter)
    }

    /// 分组版入口（2026-12-14 Li 定微明度分组）：同类操作一组、组间留空，
    /// 危险组由调用方显式排最后；取消动作无论传在哪组都抽出垫底单独一组。
    /// 空组自动滤掉。旧 actions: 入口保留兼容（非取消一组＋取消一组）。
    static func showGrouped(from presenter: UIViewController, title: String, message: String?, groups: [[Action]], toggle: Toggle? = nil, onDismissWithoutAction: (() -> Void)? = nil) {
        let presenter = BearyPlusGate.topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else {
            presenter.transitionCoordinator?.animate(alongsideTransition: nil) { _ in
                showGrouped(from: presenter, title: title, message: message, groups: groups, toggle: toggle, onDismissWithoutAction: onDismissWithoutAction)
            }
            return
        }
        let sheet = BearyConfirmSheetViewController(title: title, message: message, groups: groups, toggle: toggle, onDismissWithoutAction: onDismissWithoutAction)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyConfirmSheetViewController: UIViewController, BearySystemSheetSizing {

    private let sheetTitle: String
    private let sheetMessage: String?
    /// 分组后的操作（取消已抽出垫底单独一组，空组已滤）。
    private let sheetGroups: [[BearyConfirmSheet.Action]]
    /// 分组入口恒走卡片行（只剩一行时也一样，如批量移动无日记本只剩
    /// 未分类）；旧入口单操作保持主按钮口径。
    private let forceGroupedCards: Bool
    private let sheetToggle: BearyConfirmSheet.Toggle?
    fileprivate var inlineContent: BearyConfirmSheet.InlineContent?
    private let onDismissWithoutAction: (() -> Void)?

    /// 只解析一次：点按行 / 关闭入口任一先到即定局，后到的直接丢弃，
    /// 防 onDismissWithoutAction 与按钮回调双跑。
    private var resolved = false

    private var illustration: BearyIllustration?
    private var themeMarks: [Int: UIImageView] = [:]
    private var finishThemePreview: (() -> Void)?
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let heightCache = BearySystemSheet.HeightCache()
    private let buttonStack = UIStackView()
    /// 按钮组下方弹性余高出口：detent 比内容高时余高落这里，
    /// 不进第一张分组卡的 spacer（2026-12-21 Li 真机：编辑内容
    /// 单行卡被余高撑到约 75pt）。量高不计本段，常态高为 0。
    private let bottomSpacer = UIView()
    /// 2026-12-14 键盘/减动效批（C-59）：标题/说明/勾选卡走滚动区，
    /// 按钮组固定贴底——长说明/大字号下内容在滚动区内纵滚，操作钮
    /// 不再被封顶高度挤出或裁掉（公告 sheet 同款结构）。
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()

    /// 全部操作摊平（tag 索引用；顺序即分组顺序，取消垫底）。
    private var orderedActions: [BearyConfirmSheet.Action] {
        sheetGroups.flatMap { $0 }
    }

    /// 旧入口：非取消一组、取消单独一组垫底（确认弹窗两卡口径）。
    convenience init(title: String, message: String?, actions: [BearyConfirmSheet.Action], toggle: BearyConfirmSheet.Toggle? = nil, illustration: BearyIllustration? = nil, onDismissWithoutAction: (() -> Void)? = nil) {
        let nonCancel = actions.filter { $0.style != .cancel }
        let cancel = actions.filter { $0.style == .cancel }
        self.init(title: title, message: message, groups: [nonCancel, cancel], toggle: toggle, onDismissWithoutAction: onDismissWithoutAction, forceGroupedCards: false)
        self.illustration = illustration
    }

    init(title: String, message: String?, groups: [[BearyConfirmSheet.Action]], toggle: BearyConfirmSheet.Toggle? = nil, onDismissWithoutAction: (() -> Void)? = nil, forceGroupedCards: Bool = true) {
        self.sheetTitle = title
        self.sheetMessage = message
        // 取消抽出垫底单独一组，其余组序原样；空组滤掉。
        var cleaned = groups.map { $0.filter { $0.style != .cancel } }.filter { !$0.isEmpty }
        let cancels = groups.flatMap { $0 }.filter { $0.style == .cancel }
        if !cancels.isEmpty { cleaned.append(cancels) }
        self.sheetGroups = cleaned
        self.forceGroupedCards = forceGroupedCards
        self.sheetToggle = toggle
        self.onDismissWithoutAction = onDismissWithoutAction
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)
        // 微明度分组底在 viewWillAppear 设（present 访问 view 触发
        // viewDidLoad 后又写 surface3，viewDidLoad 里设会被覆盖）。

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        // 去大标题（2026-12-20 Li 定）：有说明且非危险确认时标题行整个
        // 折叠，只留说明作靠左小灰字（图片画质类）；无说明时标题降小灰字
        // 标签；危险确认（非分组菜单含 destructive）保留 15 semibold
        // 墨色小标题＋后果说明。分组菜单标题只是分组名，恒小灰字。
        // 空标题照旧折叠。读屏：标题被折叠时说明读「标题。说明」+header。
        let hasMessage = (sheetMessage?.isEmpty == false)
        let isDangerConfirm = !forceGroupedCards && orderedActions.contains { $0.style == .destructive }
        let hasTitle = !sheetTitle.isEmpty && (forceGroupedCards || isDangerConfirm || !hasMessage)
        if hasTitle {
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.text = sheetTitle
            if isDangerConfirm {
                BearySheetChrome.configureConsequenceTitle(titleLabel)
            } else {
                BearySheetChrome.configureTitle(titleLabel)
            }
            titleLabel.numberOfLines = 0
            scrollContentView.addSubview(titleLabel)
        }

        if hasMessage {
            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            messageLabel.text = sheetMessage
            if !hasTitle && !sheetTitle.isEmpty {
                messageLabel.accessibilityLabel = sheetTitle + "。" + (sheetMessage ?? "")
                messageLabel.accessibilityTraits.insert(.header)
            }
            messageLabel.font = BearyDynamicType.secondaryFont()
            messageLabel.adjustsFontForContentSizeCategory = true
            messageLabel.textColor = BearyColors.gray
            messageLabel.numberOfLines = 0
            scrollContentView.addSubview(messageLabel)
        }

        // 显式勾选项（调用方传 toggle 时才出现）：标题＋说明＋系统开关，默认不勾。
        // 开关行与选项组不同类，单独一张卡（2026-11-30 Li 定分组口径）。
        var toggleCard: BearySheetCardView?
        if let toggle = sheetToggle {
            let toggleTitleLabel = UILabel()
            toggleTitleLabel.text = toggle.title
            toggleTitleLabel.font = BearyDynamicType.secondaryFont()
            toggleTitleLabel.adjustsFontForContentSizeCategory = true
            toggleTitleLabel.textColor = BearyColors.ink
            toggleTitleLabel.numberOfLines = 0
            let toggleTextStack = UIStackView(arrangedSubviews: [toggleTitleLabel])
            toggleTextStack.axis = .vertical
            toggleTextStack.spacing = 2
            if let subtitle = toggle.subtitle, !subtitle.isEmpty {
                let toggleSubtitleLabel = UILabel()
                toggleSubtitleLabel.text = subtitle
                // 开关说明统一定版 captionFont 13（原 secondaryFont 15，与设置开关行不一致）。
                toggleSubtitleLabel.font = BearyDynamicType.captionFont()
                toggleSubtitleLabel.adjustsFontForContentSizeCategory = true
                toggleSubtitleLabel.textColor = BearyColors.gray
                toggleSubtitleLabel.numberOfLines = 0
                toggleTextStack.addArrangedSubview(toggleSubtitleLabel)
            }
            let toggleSwitch = UISwitch()
            BearySwitchStyle.apply(to: toggleSwitch)
            toggleSwitch.isOn = toggle.isOn
            toggleSwitch.setContentHuggingPriority(.required, for: .horizontal)
            toggleSwitch.setContentCompressionResistancePriority(.required, for: .horizontal)
            toggleSwitch.accessibilityLabel = toggle.title
            toggleSwitch.addTarget(self, action: #selector(toggleValueChanged(_:)), for: .valueChanged)
            // 整行可点拨开关（与设置／分享成图同口径）：行身走开关行栈，
            // 手势装到整张卡（含上下留白），点开关本体不重复触发。
            let row = BearySettingsSwitchRowStackView(arrangedSubviews: [toggleTextStack, toggleSwitch])
            row.axis = .horizontal
            row.spacing = BearySpace.md
            row.alignment = .center
            row.bearySwitchToggle = toggleSwitch
            let toggleFloor = (toggle.subtitle ?? "").isEmpty ? BearySettingsActionSizing.single : BearySettingsActionSizing.detailed
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: max(toggleFloor, BearySwitchStyle.rowMinHeight)).isActive = true
            // 卡内留白：上下 12、左右 16（内容不贴卡边）。
            row.isLayoutMarginsRelativeArrangement = true
            row.layoutMargins = UIEdgeInsets(top: BearySpace.md, left: BearySpace.lg, bottom: BearySpace.md, right: BearySpace.lg)
            let card = BearySheetCardView()
            card.backgroundColor = BearyColors.sheetCard
            card.addRow(row)
            row.bearyInstallSwitchTap(on: card)
            toggleCard = card
        }

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        // 组间距定版 BearySpace.lg（16，2026-12-17 Li 定用定版，
        // 不收紧）。此前实测间隙约 24 是被拉伸放大：#3618 滚动区
        // 贴内容高后，detent 多出的高度无处去、被 .equalSpacing
        // 均分进组间隙。只修根因去拉伸：distribution 回 .fill
        // 固定间距，余高走按钮组下方弹性出口（见下 bottomSpacer）、
        // 不再进组间隙，间隙回定版 16；136/138 末行被拉高同源，
        // 多余高度不进栈即解。
        buttonStack.spacing = BearySpace.lg
        buttonStack.distribution = .fill
        if let toggleCard {
            toggleCard.translatesAutoresizingMaskIntoConstraints = false
            scrollContentView.addSubview(toggleCard)
        }
        // 操作钮（2026-11-30 Li 定：底部弹窗分组卡片口径）：
        // 只有一个操作时保持单独主按钮（Threads 式「完成」口径，sheetPrimary
        // 带 1pt ink 25% 描边）；两个及以上时全部进一张分组卡，原顺序、原样式
        // 区分（default／取消 ink 字、destructive 红字、选中行右侧官方
        // icon_check 图标不加粗（单操作分支才加粗），
        // 取消仍垫底）。
        if !forceGroupedCards, orderedActions.count == 1, let only = orderedActions.first {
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
                    button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
                }
            } else if let iconName = only.iconName, let icon = BearyIconImages.image(named: iconName, pointSize: 24) {
                // 行首图标（收藏项单操作分支）：与选中态的 icon_check 互斥。
                button.setImage(icon, for: .normal)
                button.imageEdgeInsets = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: BearySpace.iconTextGap)
                button.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.iconTextGap, bottom: 0, right: 0)
            }
            // 图标单独着色（默认随按钮 tint；收藏已收藏态传 bookmarkGold）。
            if let iconTintColor = only.iconTintColor {
                button.tintColor = iconTintColor
            }
            // 禁用项另降 alpha（站内同款 0.4），见原循环分支注释。
            button.alpha = only.isEnabled ? 1.0 : 0.4
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            // 单钮不吃栈的多余高度（去拉伸，见上）：余高走按钮组
            // 下方弹性出口，钮高不动；最小高与内边距同由组件自带，
            // 大字号随字长高。
            button.setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySettingsActionSizing.single).isActive = true
            buttonStack.addArrangedSubview(button)
        } else {
            // 微明度分组（2026-12-14 Li 定）：一组一张卡，组间距走
            // buttonStack.spacing（BearySpace.lg＝16 定版）；卡圆角 16、
            // 卡底 surface3，分隔线左缩 49 与文字对齐（16 边距＋
            // 21 图标＋12 间距）。tag 仍是摊平后的下标，回调路子不变。
            var flatIndex = 0
            for group in sheetGroups {
                let card = BearyGroupedSheetCardView()
                // 卡高由行数定，不吃栈的多余高度（去拉伸，见上）。
                card.setContentHuggingPriority(.required, for: .vertical)
                // Align sibling choices even if only one of them has a subtitle.
                var firstRoomyRow: UIView?
                let minimum = group.contains { !($0.subtitle ?? "").isEmpty } ? BearySettingsActionSizing.detailed : BearySettingsActionSizing.single
                for action in group {
                    let textColor: UIColor = action.style == .destructive ? BearyColors.destructiveText : BearyColors.ink
                    let previewsTheme = illustration == .theme && action.previewStyle != nil
                    let index = flatIndex
                    var captureMark: ((UIImageView) -> Void)?
                    if previewsTheme {
                        captureMark = { [weak self] mark in self?.themeMarks[index] = mark }
                    }
                    let row = BearySheetCardView.makeActionRow(
                        title: action.title, subtitle: action.subtitle, textColor: textColor,
                        isSelected: action.isSelected, isEnabled: action.isEnabled,
                        iconName: action.iconName, iconTintColor: action.iconTintColor,
                        selectionMark: captureMark)
                    row.tag = flatIndex
                    flatIndex += 1
                    let tap = previewsTheme ? #selector(themeTapped(_:event:)) : #selector(actionTapped(_:))
                    row.addTarget(self, action: tap, for: .touchUpInside)
                    row.bearyAddPressFeedback()
                    let defaultHeight = BearyButtonStyle.primaryPill(.ink).height + (action.subtitle == nil ? 0 : BearySpace.lg)
                    card.addRow(row, height: max(minimum, defaultHeight))
                    // Match the tallest sibling, without imposing one height on
                    // unrelated groups or preventing Dynamic Type from wrapping.
                    if let first = firstRoomyRow {
                        let match = row.heightAnchor.constraint(equalTo: first.heightAnchor)
                        match.priority = UILayoutPriority(rawValue: 990)
                        match.isActive = true
                    } else {
                        firstRoomyRow = row
                    }
                    row.setContentHuggingPriority(UILayoutPriority(rawValue: 960), for: .vertical)
                }
                buttonStack.addArrangedSubview(card)
            }
        }
        // Keep short controls stationary. On a short screen the action list
        // itself can scroll instead of pushing its last choices offscreen.
        let actionArea: UIView
        if !orderedActions.isEmpty {
            actionArea = BearySettingsActionSizing.scrollableActions(buttonStack, in: view)
            if hasTitle || hasMessage || toggleCard != nil || inlineContent != nil {
                BearySettingsActionSizing.preferVisibleHeader(scrollView)
            }
        } else {
            view.addSubview(buttonStack)
            actionArea = buttonStack
        }
        bottomSpacer.translatesAutoresizingMaskIntoConstraints = false
        bottomSpacer.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        bottomSpacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        view.addSubview(bottomSpacer)

        // 顶距 30（抓手顶 10＋高 4＋间距 16）：标题在时标题贴此距，标题空时
        // 首行（说明／勾选行）直接贴此距。滚动内容底留 16 与按钮组隔开；
        // 无标题无说明无勾选（纯菜单）时滚动区内容高只剩顶距+底留白，
        // 与改前按钮组贴顶距的占位一致。
        let topInset = BearySheetChrome.titleTopInset
        var aboveButtons: UIView?
        if hasTitle {
            NSLayoutConstraint.activate([
                BearySheetChrome.titleTop(titleLabel, in: scrollContentView, illustration: illustration),
                titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
                titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            ])
            aboveButtons = titleLabel
        } else if hasMessage, !sheetTitle.isEmpty, let art = illustration?.install(in: scrollContentView) {
            // Message-only reminders intentionally hide their title. The explicitly
            // supplied drawing still belongs above the message in the scroll area.
            art.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: topInset).isActive = true
            aboveButtons = art
        }
        if hasMessage {
            NSLayoutConstraint.activate([
                messageLabel.topAnchor.constraint(equalTo: aboveButtons?.bottomAnchor ?? scrollContentView.topAnchor, constant: aboveButtons == nil ? topInset : 8),
                messageLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
                messageLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            ])
            aboveButtons = messageLabel
        }
        if let toggleCard {
            NSLayoutConstraint.activate([
                toggleCard.topAnchor.constraint(equalTo: aboveButtons?.bottomAnchor ?? scrollContentView.topAnchor, constant: aboveButtons == nil ? topInset : 16),
                toggleCard.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
                toggleCard.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            ])
            aboveButtons = toggleCard
        }
        if let inlineContent {
            let extra = inlineContent.view
            extra.translatesAutoresizingMaskIntoConstraints = false
            scrollContentView.addSubview(extra)
            NSLayoutConstraint.activate([
                extra.topAnchor.constraint(equalTo: aboveButtons?.bottomAnchor ?? scrollContentView.topAnchor, constant: aboveButtons == nil ? topInset : 16),
                extra.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
                extra.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            ])
            aboveButtons = extra
            inlineContent.layoutDidChange = { [weak self] in
                self?.heightCache.invalidate()
                self?.view.setNeedsLayout()
            }
        }
        if let aboveButtons {
            aboveButtons.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16).isActive = true
        } else {
            // 纯菜单：滚动内容只占顶距，按钮组位置与改前一致。
            scrollContentView.heightAnchor.constraint(equalToConstant: topInset).isActive = true
        }
        // 滚动区底边贴按钮组顶边（999：容器封顶压短 sheet 时先断这条，
        // 按钮组仍贴底可见，滚动区塌短、内容纵滚，不动按钮高）。
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionArea.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        // 滚动区高贴内容高（2026-12-16 Li 真机：说明与选项卡中间
        // 空一大块）：detent 若比内容高一截，多出的高度原先全堆进
        // 滚动区成空隙。贴住后多余高度改落按钮组下方弹性出口
        // （见下），组间隙固定定版 16 不再被均分拉大
        // （2026-12-17 实测间隙约 24 即此源）。封顶压短时本条
        // 950 断、滚动区塌短纵滚，按钮组仍贴底不溢出，长内容
        // 口径不变。
        let scrollHeight = scrollView.heightAnchor.constraint(equalTo: scrollContentView.heightAnchor)
        scrollHeight.priority = UILayoutPriority(rawValue: 730)
        scrollHeight.isActive = true
        // 按钮组贴底走弹性出口：出口底钉安全区底减底边距、顶贴
        // 按钮组底，常态高 0。detent 偏高时余高全进出口（hugging
        // 1、无归零钉，比分组卡 spacer 的归零钉 200 便宜），不进
        // 第一张卡；旧底锚等式 900 比归零钉贵，余高宁可撑卡也
        // 不断底锚，即 2026-12-21 编辑内容卡过高根因。封顶压短
        // 时出口塌到 0、按钮组贴底不溢出，短缺由滚动区塌短吸收。
        NSLayoutConstraint.activate([
            actionArea.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionArea.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            bottomSpacer.topAnchor.constraint(equalTo: actionArea.bottomAnchor),
            bottomSpacer.leadingAnchor.constraint(equalTo: actionArea.leadingAnchor),
            bottomSpacer.trailingAnchor.constraint(equalTo: actionArea.trailingAnchor),
            bottomSpacer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding),
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.backgroundColor = BearyColors.groupedSheetBackground
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // 滚动区无固有高，整体系 fitting 算不出高：滚动内容高（已含底
        // 16 留白）＋按钮组高＋底边距＋安全区分别相加（公告 sheet 同款）；
        // 封顶 0.88 由容器做，超高时标题/说明/勾选在滚动区内纵滚、
        // 按钮组贴底不动，大字号不裁。按钮组逐卡量高再加组间距，
        // 不整栈在位 fitting：预排时栈已被 800 高宿主拉伸，整栈
        // fitting 会把已拉伸的第一卡 spacer 自锁进量高（多约 32pt，
        // 2026-12-21 Li 真机）；逐卡 fitting 时每卡 spacer 归零钉
        // 生效，量高只剩行高。栈宽为 sheet 宽减左右边距各 16。
        let width = BearySystemSheet.sheetWidth(for: self)
        let measured = heightCache.fittingHeight(
            width: width, contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize,
            safeBottom: view.safeAreaInsets.bottom
        ) {
            let scrollHeight = BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(scrollContentView)],
                sheetWidth: width
            )
            let stackHeight = BearySheetSizing.stackedFittingHeight(
                arrangedSubviews: buttonStack.arrangedSubviews,
                spacing: buttonStack.spacing,
                width: max(width - 32, 0)
            )
            return (scrollHeight + [stackHeight]).reduce(0) { $0 + ceil($1) }
        }
        BearySystemSheet.applyComposedContentSize(
            for: self,
            fittingHeights: [measured],
            bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset
        )
    }

    @objc private func toggleValueChanged(_ sender: UISwitch) {
        sheetToggle?.onChange?(sender.isOn)
    }

    /// The old cover is only this picker (never a window or a diary). The real
    /// preference still commits once in the original post-dismissal callback.
    @objc private func themeTapped(_ sender: UIButton, event: UIEvent?) {
        guard !resolved, finishThemePreview == nil, !isBeingDismissed,
              orderedActions.indices.contains(sender.tag) else { return }
        let action = orderedActions[sender.tag]
        guard !action.isSelected, let choice = action.previewStyle,
              let scene = view.window?.windowScene, scene.activationState == .foregroundActive,
              BearyMotion.animated(true), !UIAccessibility.isReduceMotionEnabled,
              !UIAccessibility.isVoiceOverRunning, !view.bounds.isEmpty else {
            actionTapped(sender)
            return
        }
        let target = choice == .unspecified ? scene.traitCollection.userInterfaceStyle : choice
        guard target != .unspecified, target != view.traitCollection.userInterfaceStyle,
              let cover = view.snapshotView(afterScreenUpdates: false) else {
            actionTapped(sender)
            return
        }
        let touches = event?.touches(for: sender)
        let point = touches?.first?.location(in: view)
            ?? sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: view)
        cover.frame = view.bounds
        cover.isUserInteractionEnabled = true
        cover.accessibilityElementsHidden = true
        let previousModal = isModalInPresentation
        isModalInPresentation = true
        let originalStyle = overrideUserInterfaceStyle
        view.addSubview(cover)
        let center = cover.convert(point, from: view)
        let bounds = cover.bounds
        let radius = hypot(max(center.x, bounds.width - center.x),
                           max(center.y, bounds.height - center.y)) + 1
        func outside(_ r: CGFloat) -> CGPath {
            let path = UIBezierPath(rect: bounds)
            path.append(UIBezierPath(ovalIn: CGRect(x: center.x - r, y: center.y - r,
                                                     width: 2 * r, height: 2 * r)))
            return path.cgPath
        }
        let mask = CAShapeLayer()
        mask.frame = bounds
        mask.fillRule = .evenOdd
        let reveal = CABasicAnimation(keyPath: "path")
        reveal.fromValue = outside(0.1)
        let finalPath = outside(radius)
        reveal.toValue = finalPath
        reveal.duration = 0.42
        reveal.timingFunction = CAMediaTimingFunction(controlPoints: 0.24, 0.62, 0.37, 1)
        UIView.performWithoutAnimation {
            self.overrideUserInterfaceStyle = target
            for (index, mark) in self.themeMarks { mark.isHidden = index != sender.tag }
            self.view.layoutIfNeeded()
        }
        finishThemePreview = { [weak self, weak scene] in
            guard let self else { return }
            self.finishThemePreview = nil
            NotificationCenter.default.removeObserver(self, name: UIScene.willDeactivateNotification, object: scene)
            cover.layer.mask = nil
            cover.removeFromSuperview()
            self.isModalInPresentation = previousModal
            guard self.viewIfLoaded?.window != nil, !self.isBeingDismissed,
                  self.presentingViewController != nil, self.presentedViewController == nil else {
                self.overrideUserInterfaceStyle = originalStyle
                for (index, mark) in self.themeMarks {
                    mark.isHidden = !self.orderedActions[index].isSelected
                }
                return
            }
            self.actionTapped(sender)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(themeSceneLeaving(_:)),
                                               name: UIScene.willDeactivateNotification, object: scene)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak self, weak cover] in
            guard cover?.superview != nil else { return }
            self?.finishThemePreview?()
        }
        mask.path = finalPath
        cover.layer.mask = mask
        mask.add(reveal, forKey: "beary.theme.iris")
        CATransaction.commit()
    }

    @objc private func themeSceneLeaving(_ note: Notification) {
        finishThemePreview?()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        finishThemePreview?()
    }

    @objc private func actionTapped(_ sender: UIButton) {
        // 退场动画窗内连点只认第一次（与 BearyInputSheet 同口径），防双回调。
        guard !resolved else { return }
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

/// 微明度分组卡（2026-12-14 Li 定）：与 BearySheetCardView 同构，
/// 差三处——卡底 surface3（浅白／深 surface3）、圆角 16、
/// 分隔线左缩 49 与行文字对齐。单独成类不改 BearySheetCardView，
/// 免得输入/网格等第二期页面被连带翻色。行高最小高口径同原卡。
final class BearyGroupedSheetCardView: UIView {

    private let stackView = UIStackView()
    private let spacerView = UIView()
    private var rowCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        backgroundColor = BearyColors.sheetCard
        layer.cornerRadius = BearyCorners.groupedCard
        clipsToBounds = true
        stackView.translatesAutoresizingMaskIntoConstraints = false
        stackView.axis = .vertical
        stackView.spacing = 0
        // 行高各自钉常态：余高由底部弹性 spacer 吃掉，不均分拉高各行，
        // 一行长高（副标题／大字号）也不拖高同组行。
        stackView.distribution = .fill
        setContentHuggingPriority(.required, for: .vertical)
        addSubview(stackView)
        spacerView.translatesAutoresizingMaskIntoConstraints = false
        spacerView.setContentHuggingPriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacerView.setContentCompressionResistancePriority(UILayoutPriority(rawValue: 1), for: .vertical)
        spacerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 0).isActive = true
        BearySheetSizing.pinSpacerHeightToZeroForFitting(spacerView)
        stackView.addArrangedSubview(spacerView)
        NSLayoutConstraint.activate([
            stackView.topAnchor.constraint(equalTo: topAnchor),
            stackView.leadingAnchor.constraint(equalTo: leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: trailingAnchor),
            stackView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func addRow(_ row: UIView, height: CGFloat? = nil) {
        row.translatesAutoresizingMaskIntoConstraints = false
        if rowCount > 0 {
            let separator = BearyDividerView.make()
            row.addSubview(separator)
            NSLayoutConstraint.activate([
                separator.topAnchor.constraint(equalTo: row.topAnchor),
                separator.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 49),
                separator.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            ])
        }
        row.setContentHuggingPriority(.required, for: .vertical)
        row.setContentCompressionResistancePriority(.required, for: .vertical)
        stackView.insertArrangedSubview(row, at: rowCount)
        if let height {
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: height).isActive = true
        }
        rowCount += 1
    }
}

// ===== 站内居中弹窗（UI 审查第二轮 15／16：系统 alert 迁移）=====
// 与 BearyConfirmSheet 共用 Action 口径，差别只在呈现：卡片居中、
// 背景压暗，点卡片外／读屏逃逸即取消（不跑任何回调），无「取消」钮。
// 点按钮先关弹窗、关完再跑回调（回调里再弹页不叠层）；危险操作
// 仍走 destructive 红钮。标题／说明走滚动区，大字号下不裁按钮。

enum BearyCenterDialog {

    static func show(from presenter: UIViewController, title: String, message: String?, actions: [BearyConfirmSheet.Action]) {
        let presenter = BearyPlusGate.topPresenter(from: presenter)
        guard presenter.presentedViewController == nil else {
            presenter.transitionCoordinator?.animate(alongsideTransition: nil) { _ in
                show(from: presenter, title: title, message: message, actions: actions)
            }
            return
        }
        let dialog = BearyCenterDialogViewController(title: title, message: message, actions: actions)
        dialog.modalPresentationStyle = .overFullScreen
        dialog.modalTransitionStyle = .crossDissolve
        presenter.present(dialog, animated: BearyMotion.animated(true))
    }
}

private final class BearyCenterDialogViewController: UIViewController {

    private let dialogTitle: String
    private let dialogMessage: String?
    private let dialogActions: [BearyConfirmSheet.Action]
    private var resolved = false

    private let cardView = UIView()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let buttonStack = UIStackView()

    init(title: String, message: String?, actions: [BearyConfirmSheet.Action]) {
        self.dialogTitle = title
        self.dialogMessage = message
        self.dialogActions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // R2 viewIsModal：overFullScreen 居中弹窗捕获读屏焦点，
        // 不穿透到底层（底 sheet 由 BearySystemSheet 统一挂，此处补齐）。
        view.accessibilityViewIsModal = true
        view.backgroundColor = BearyColors.sheetScrim
        let tap = UITapGestureRecognizer(target: self, action: #selector(backgroundTapped(_:)))
        tap.delegate = self
        view.addGestureRecognizer(tap)

        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardView.backgroundColor = BearyColors.sheetBackground
        cardView.layer.cornerRadius = BearyCorners.groupedCard
        cardView.clipsToBounds = true
        view.addSubview(cardView)

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        cardView.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        // 去大标题同底 sheet 口径：有说明非危险折叠标题，危险保留小标题。
        let hasMessage = dialogMessage?.isEmpty == false
        let isDangerConfirm = dialogActions.contains { $0.style == .destructive }
        let hasTitle = !dialogTitle.isEmpty && (isDangerConfirm || !hasMessage)
        if hasTitle {
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.text = dialogTitle
            if isDangerConfirm {
                BearySheetChrome.configureConsequenceTitle(titleLabel)
            } else {
                BearySheetChrome.configureTitle(titleLabel)
            }
            titleLabel.numberOfLines = 0
            scrollContentView.addSubview(titleLabel)
        }
        if hasMessage {
            messageLabel.translatesAutoresizingMaskIntoConstraints = false
            messageLabel.text = dialogMessage
            if !hasTitle && !dialogTitle.isEmpty {
                messageLabel.accessibilityLabel = dialogTitle + "。" + (dialogMessage ?? "")
                messageLabel.accessibilityTraits.insert(.header)
            }
            messageLabel.font = BearyDynamicType.secondaryFont()
            messageLabel.adjustsFontForContentSizeCategory = true
            messageLabel.textColor = BearyColors.gray
            messageLabel.numberOfLines = 0
            scrollContentView.addSubview(messageLabel)
        }

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySpace.md
        let minimum = dialogActions.contains { !($0.subtitle ?? "").isEmpty }
            ? BearySettingsActionSizing.detailed : BearySettingsActionSizing.single
        var firstAction: UIView?
        for (index, action) in dialogActions.enumerated() {
            let button: BearyButton
            switch action.style {
            case .default:
                button = BearyButton.sheetPrimary()
            case .destructive:
                button = BearyButton(style: .destructiveOutline(.regular))
            case .cancel:
                button = BearyButton(style: .secondaryOutline(.regular))
            }
            button.translatesAutoresizingMaskIntoConstraints = false
            button.setTitle(action.title, for: .normal)
            button.tag = index
            button.isEnabled = action.isEnabled
            button.alpha = action.isEnabled ? 1.0 : 0.4
            button.addTarget(self, action: #selector(actionTapped(_:)), for: .touchUpInside)
            button.bearyAddPressFeedback()
            buttonStack.addArrangedSubview(button)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: minimum).isActive = true
            if let first = firstAction {
                let match = button.heightAnchor.constraint(equalTo: first.heightAnchor)
                match.priority = UILayoutPriority(rawValue: 990)
                match.isActive = true
            } else {
                firstAction = button
            }
        }
        let actionArea: UIView
        if !dialogActions.isEmpty {
            actionArea = BearySettingsActionSizing.scrollableActions(buttonStack, in: cardView)
            if hasTitle || hasMessage { BearySettingsActionSizing.preferVisibleHeader(scrollView) }
        } else {
            cardView.addSubview(buttonStack)
            actionArea = buttonStack
        }

        let widthCap = cardView.widthAnchor.constraint(equalToConstant: 340)
        widthCap.priority = UILayoutPriority(rawValue: 999)
        let scrollHeight = scrollView.heightAnchor.constraint(equalTo: scrollContentView.heightAnchor)
        scrollHeight.priority = UILayoutPriority(rawValue: 730)
        NSLayoutConstraint.activate([
            cardView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            cardView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            cardView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            cardView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),
            cardView.topAnchor.constraint(greaterThanOrEqualTo: view.safeAreaLayoutGuide.topAnchor, constant: BearySpace.xxl),
            cardView.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.xxl),
            widthCap,
            scrollView.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.xxl),
            scrollView.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: BearySpace.xxl),
            scrollView.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.xxl),
            scrollView.bottomAnchor.constraint(equalTo: actionArea.topAnchor, constant: -BearySpace.lg),
            scrollHeight,
            scrollContentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            scrollContentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            scrollContentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            scrollContentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            scrollContentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            actionArea.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: BearySpace.xxl),
            actionArea.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.xxl),
            actionArea.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -BearySpace.xxl),
        ])
        var above: UIView?
        if hasTitle {
            NSLayoutConstraint.activate([
                titleLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
                titleLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
                titleLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
            ])
            above = titleLabel
        }
        if hasMessage {
            NSLayoutConstraint.activate([
                messageLabel.topAnchor.constraint(equalTo: above?.bottomAnchor ?? scrollContentView.topAnchor, constant: above == nil ? 0 : BearySpace.sm),
                messageLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
                messageLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
            ])
            above = messageLabel
        }
        if let above = above {
            above.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor).isActive = true
        } else {
            scrollContentView.heightAnchor.constraint(equalToConstant: 0).isActive = true
        }
    }

    @objc private func backgroundTapped(_ sender: UITapGestureRecognizer) {
        let point = sender.location(in: view)
        guard !cardView.frame.contains(point) else { return }
        dismissWithoutAction()
    }

    override func accessibilityPerformEscape() -> Bool {
        dismissWithoutAction()
        return true
    }

    private func dismissWithoutAction() {
        guard !resolved else { return }
        resolved = true
        dismiss(animated: BearyMotion.animated(true))
    }

    @objc private func actionTapped(_ sender: UIButton) {
        guard !resolved, dialogActions.indices.contains(sender.tag) else { return }
        resolved = true
        let action = dialogActions[sender.tag]
        dismiss(animated: BearyMotion.animated(true)) {
            action.handler?()
        }
    }
}

extension BearyCenterDialogViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 卡片内触摸（按钮／滚动）不进背景点按，免得误关。
        !cardView.frame.contains(touch.location(in: view))
    }
}

extension BearySheetChrome {
    /// 连同标题一起参与原滚动区量高。无插图时保留原对齐和抓手间距。
    @MainActor
    static func titleTop(_ title: UILabel, in content: UIView, illustration: BearyIllustration?) -> NSLayoutConstraint {
        guard let art = illustration?.install(in: content) else {
            return title.topAnchor.constraint(equalTo: content.topAnchor, constant: titleTopInset)
        }
        art.topAnchor.constraint(equalTo: content.topAnchor, constant: titleTopInset).isActive = true
        title.textAlignment = .center
        return title.topAnchor.constraint(equalTo: art.bottomAnchor, constant: BearySpace.sm)
    }
}
