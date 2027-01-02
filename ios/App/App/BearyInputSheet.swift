import UIKit

// ===== 输入型底 sheet（编辑器气温输入框迁移，2026-11-11）=====
// 仓内首个带输入框的底 sheet：走系统底部 sheet（UISheetPresentationController，
// 见 BearySystemSheet）。结构照抄 BearyAnnouncementSheet（enum show(from:...) ＋
// ViewController、进场前算内容高＋updatePreferredContentSize）。
// 键盘：系统 sheet 不跟键盘，按钮组改由 BearySheetKeyboardAvoidance 顶升：
// 只跟停靠键盘（帧须与视图相交且触到底边），按钮组贴键盘顶边；浮动/分屏键盘
// 不动 sheet。输入框在 viewWillAppear 里 becomeFirstResponder（键盘通知先于
// 进场动画落位；viewDidLoad 时 view 尚未挂窗、首次响应者可能静默失败，
// 见 BearyComposerPickers；viewDidAppear 再补一次当兜底）。键盘 Return（.done）
// 走确定同款路径。
// 按钮组：确定在上，清除钮只在传了 onClear 时出现；点按按钮先关 sheet、关完再跑
// 回调（回调里再弹 sheet 或出 toast 时不叠在正在退场的 sheet 上）；
// 抓手下滑/遮罩点按关闭只关 sheet、不跑任何回调。
// 滚动结构：表单区走 UIScrollView＋内容容器（标题→说明→输入框在滚动区内，
// 确定/清除按钮组固定在底部），超高时表单纵向滚动、按钮组贴底不动；
// updatePreferredContentSize 改为滚动内容高＋按钮组高分别相加（滚动区无固有高，
// 整体系 fitting 算不出高）。
// 输入框走共享 BearyInputContainer（surface2 底、圆角 12、48 最小高、聚焦阴影，
// 与登录页字段同款）；字号走规范语义入口：标题 sheet 档 15 bold
// （smallActionFont），说明 15 regular（secondaryFont），输入字 16
// （scaledFont）；按钮走 BearyButton 工厂（常规 16 semibold）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyInputSheet {

    /// 从 presenter 弹出输入型底 sheet（presenter 即原 alert 的 present 方）。
    /// - Parameters:
    ///   - title: 标题（如“气温”）；message: 说明（如输入口径）。
    ///   - placeholder: 输入框占位；initialText: 预填值，nil 即空。
    ///   - onConfirm: 点确定时调一次，收到输入框原始文本（调用方自行 trim 与校验）。
    ///   - onClear: 点清除时调一次；不传则不显示清除钮。
    /// 审查批2-36：keyboardType 由调用方按用途传（模板起名走 .default，
    /// 不再写死数字键盘）；emptyTextMessage 非 nil 时空名拦下不关页并报因；
    /// 输入框读屏标签默认取 title。
    static func show(from presenter: UIViewController, title: String, message: String, placeholder: String, initialText: String?, keyboardType: UIKeyboardType = .default, autocapitalizationType: UITextAutocapitalizationType = .none, textContentType: UITextContentType? = nil, emptyTextMessage: String? = nil, onConfirm: @escaping (String) -> Void, onClear: (() -> Void)? = nil) {
        let sheet = BearyInputSheetViewController(title: title, message: message, placeholder: placeholder, initialText: initialText, keyboardType: keyboardType, autocapitalizationType: autocapitalizationType, textContentType: textContentType, emptyTextMessage: emptyTextMessage, onConfirm: onConfirm, onClear: onClear)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyInputSheetViewController: UIViewController, BearySystemSheetSizing {

    private let sheetTitle: String
    private let sheetMessage: String
    private let fieldPlaceholder: String
    private let fieldInitialText: String?
    private let fieldKeyboardType: UIKeyboardType
    private let fieldAutocapitalizationType: UITextAutocapitalizationType
    private let fieldTextContentType: UITextContentType?
    private let emptyTextMessage: String?
    private let onConfirm: (String) -> Void
    private let onClear: (() -> Void)?

    /// 只解析一次：点按任一按钮即定局，后到的直接丢弃，防确定/清除双跑。
    private var resolved = false

    /// 按钮组底边约束：停靠键盘时由 BearySheetKeyboardAvoidance 按键盘顶升改常量。
    private var buttonStackBottomConstraint: NSLayoutConstraint?
    /// 停靠键盘顶升（只跟停靠键盘，浮动/分屏不动，见 BearySystemSheet）。
    private var keyboardAvoidance: BearySheetKeyboardAvoidance?

    private let heightCache = BearySystemSheet.HeightCache()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let messageLabel = UILabel()
    private let inputField = UITextField()
    /// 输入框容器：键盘顶升后把整框滚入滚动视口（只存引用，布局仍在 viewDidLoad）。
    private var fieldContainer: BearyInputContainer?
    private let buttonStack = UIStackView()

    init(title: String, message: String, placeholder: String, initialText: String?, keyboardType: UIKeyboardType = .default, autocapitalizationType: UITextAutocapitalizationType = .none, textContentType: UITextContentType? = nil, emptyTextMessage: String? = nil, onConfirm: @escaping (String) -> Void, onClear: (() -> Void)? = nil) {
        self.sheetTitle = title
        self.sheetMessage = message
        self.fieldPlaceholder = placeholder
        self.fieldInitialText = initialText
        self.fieldKeyboardType = keyboardType
        self.fieldAutocapitalizationType = autocapitalizationType
        self.fieldTextContentType = textContentType
        self.emptyTextMessage = emptyTextMessage
        self.onConfirm = onConfirm
        self.onClear = onClear
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        // 表单区滚动容器：标题→说明→输入框挂内容容器内纵向滚动，
        // 按钮组留在 view 上固定底部。
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)

        // 去大标题（2026-12-20）：只留说明作靠左小灰字；标题语义保留在
        // 输入框 accessibilityLabel 与说明读屏「标题。说明」+header。
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        messageLabel.text = sheetMessage
        messageLabel.accessibilityLabel = sheetTitle + "。" + sheetMessage
        messageLabel.accessibilityTraits.insert(.header)
        messageLabel.font = BearyDynamicType.secondaryFont()
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.textColor = BearyColors.gray
        messageLabel.numberOfLines = 0
        scrollContentView.addSubview(messageLabel)

        // 字段规格与 BearyFormField 工厂等值（16 scaled／ink／灰占位），走工厂。
        BearyFormField.configure(
            inputField,
            placeholder: fieldPlaceholder,
            accessibilityLabel: sheetTitle,
            keyboardType: fieldKeyboardType,
            autocapitalizationType: fieldAutocapitalizationType,
            returnKeyType: .done,
            textContentType: fieldTextContentType,
            clearButtonMode: .whileEditing,            delegate: self)
        inputField.text = fieldInitialText
        let fieldContainer = BearyInputContainer(content: inputField)
        fieldContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyInputMetrics.standardHeight).isActive = true
        self.fieldContainer = fieldContainer
        scrollContentView.addSubview(fieldContainer)

        buttonStack.translatesAutoresizingMaskIntoConstraints = false
        buttonStack.axis = .vertical
        buttonStack.spacing = BearySettingsActionSizing.groupSpacing
        // 清除行与确定钮不同类：清除进一张单行 destructive 卡，放在确定钮上方；
        // 确定钮是底部单独主按钮（sheetPrimary，带 1pt ink 25% 描边）。
        if onClear != nil {
            let clearCard = BearySheetCardView()
            clearCard.backgroundColor = BearyColors.sheetCard
            let clearRow = BearySheetCardView.makeActionRow(title: NSLocalizedString("common.clear", comment: ""), textColor: BearyColors.destructiveText, isSelected: false, isEnabled: true)
            clearRow.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
            clearRow.bearyAddPressFeedback()
            clearCard.addRow(clearRow)
            BearySettingsActionSizing.preferSingleHeight(clearRow)
            buttonStack.addArrangedSubview(clearCard)
        }
        let confirmButton = BearyButton.sheetPrimary()
        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.setTitle(NSLocalizedString("common.confirm", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        BearySettingsActionSizing.preferSingleHeight(confirmButton)
        buttonStack.addArrangedSubview(confirmButton)
        let actionArea = BearySettingsActionSizing.scrollableActions(buttonStack, in: view)
        BearySettingsActionSizing.preferVisibleHeader(scrollView)

        // 滚动区底边贴按钮组顶边（999：横屏小屏键盘顶过低、按钮组本身已超出
        // 封顶高时先断这条，按钮组仍贴底可见，滚动区塌到 0 高，不动按钮高）。
        let scrollBottom = scrollView.bottomAnchor.constraint(equalTo: actionArea.topAnchor)
        scrollBottom.priority = UILayoutPriority(rawValue: 999)
        SheetScrollPin.pin(scrollView: scrollView, contentView: scrollContentView, in: view, bottom: scrollBottom)
        // 按钮组底边：贴安全区底边 -16；停靠键盘时由 keyboardAvoidance 按键盘顶升改常量。
        let buttonBottom = actionArea.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySystemSheet.contentBottomPadding)
        buttonStackBottomConstraint = buttonBottom
        NSLayoutConstraint.activate([
            // 顶部留白与旧抓手区等高（抓手顶 10＋高 4＋标题间距 16）：系统抓手
            // 占顶区，标题位置不动；一律不要 ×，标题右缘放回内容边 -16。
            messageLabel.topAnchor.constraint(equalTo: scrollContentView.topAnchor, constant: BearySheetChrome.titleTopInset),
            messageLabel.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            messageLabel.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),

            fieldContainer.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 16),
            fieldContainer.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor, constant: 16),
            fieldContainer.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor, constant: -16),
            fieldContainer.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor, constant: -16),

            actionArea.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            actionArea.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            buttonBottom,
        ])

        // 停靠键盘顶升按钮组（只跟停靠键盘，浮动/分屏不动；顶升量＝键盘盖住安全区底边的部分）。
        keyboardAvoidance = BearySheetKeyboardAvoidance(view: view) { [weak self] keyboardTop, lift in
            guard let self = self else { return }
            self.buttonStackBottomConstraint?.constant = -16 - lift
            // 顶升只抬按钮组会把滚动视口压矮，输入框在内容底部可能被裁出
            // 视口：落位后把输入框整框滚入可见区（回调在键盘动画块内，
            // 先 layoutIfNeeded 让新视口生效，滚动随键盘动画一起走）。
            guard keyboardTop != nil, let fieldContainer = self.fieldContainer else { return }
            self.view.layoutIfNeeded()
            var fieldRect = fieldContainer.convert(fieldContainer.bounds, to: self.scrollContentView)
            fieldRect.origin.x += self.scrollContentView.frame.minX
            fieldRect.origin.y += self.scrollContentView.frame.minY
            self.scrollView.scrollRectToVisible(fieldRect.insetBy(dx: 0, dy: -BearySpace.md), animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 微明度分组只换色（2026-12-14 首期）：灰底衬清除行白/亮卡；
        // present 后写 surface3，故在 willAppear 覆盖。
        view.backgroundColor = BearyColors.groupedSheetBackground
        // 键盘与面板同一次入场：进场即请求焦点，键盘通知先于进场动画落位；
        // 旧版在 viewDidAppear 才请求焦点，面板先落屏底、进场结束才被键盘
        // 抬上去，两步分开可见停顿。
        inputField.becomeFirstResponder()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 兜底：viewWillAppear 时焦点请求若静默失败（极少数时序），这里再补一次；
        // 已是首次响应者时调用无副作用。
        if !inputField.isFirstResponder {
            inputField.becomeFirstResponder()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 滚动区无固有高，整体系 fitting 算不出高：改为滚动内容高（已含内容底
    /// 16 留白）＋按钮组高＋底边 8＋安全区底边分别相加；与改前总高一致，
    /// 超高时表单在滚动区内纵向滚动、按钮组贴底不动（系统 sheet 封顶 88%）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = BearySystemSheet.sheetWidth(for: self)
        let measured = heightCache.fittingHeight(
            width: width,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize * 10000 + CGFloat(messageLabel.text?.count ?? 0),
            safeBottom: view.safeAreaInsets.bottom
        ) {
            let content = BearySystemSheet.fittingHeights(
                for: [BearySystemSheet.FittingSegment(scrollContentView)], sheetWidth: width)
            let actions = BearySheetSizing.stackedFittingHeight(
                arrangedSubviews: buttonStack.arrangedSubviews, spacing: buttonStack.spacing,
                width: max(width - 32, 0))
            return (content + [actions]).reduce(0) { $0 + ceil($1) }
        }
        BearySystemSheet.applyComposedContentSize(
            for: self, fittingHeights: [measured], bottomPadding: BearySystemSheet.contentBottomPadding,
            extraBottomInset: extraBottomInset)
    }

    @objc private func confirmTapped() {
        guard !resolved else { return }
        let text = inputField.text ?? ""
        // 审查批2-36：空名拦下不关页，说明行改报因＋读屏播报。
        if let emptyTextMessage = emptyTextMessage,
           text.trimmed.isEmpty {
            messageLabel.text = emptyTextMessage
            messageLabel.textColor = BearyColors.destructiveText
            UIAccessibility.post(notification: .announcement, argument: emptyTextMessage)
            return
        }
        resolved = true
        let handler = onConfirm
        // 先关 sheet、关完再跑回调（回调里再弹 sheet 或出 toast 时不叠层）。
        dismiss(animated: BearyMotion.animated(true)) {
            handler(text)
        }
    }

    @objc private func clearTapped() {
        guard !resolved else { return }
        resolved = true
        let handler = onClear
        dismiss(animated: BearyMotion.animated(true)) {
            handler?()
        }
    }
}

extension BearyInputSheetViewController: UITextFieldDelegate {

    /// 键盘 Return（.done）走确定同款路径。
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        confirmTapped()
        return false
    }
}
