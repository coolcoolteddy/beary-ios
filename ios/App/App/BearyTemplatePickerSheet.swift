import UIKit

// ===== 日记模板选择底 sheet（2026-12-07 模板功能）=====
// 写日记页工具栏模板钮弹出：预置模板 5 套＋我的模板（自定义）；点一行即选定、
// 面板收起后回调；自定义行末 ••• 可改名／删除；底部「存为模板」行回调给编辑器
// 存当前正文。走系统底部 sheet（UISheetPresentationController，见
// BearySystemSheet），结构照抄 BearyLocationPickerSheet（滚动区＋内容容器、
// 进场前算内容高＋updatePreferredContentSize）。
// 部署目标 iOS 16.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

enum BearyTemplatePicker {

    /// 从 presenter 弹出模板选择面板（presenter 已 present 另一弹窗时跳过，不叠弹）。
    /// - Parameters:
    ///   - accountId: 当前账号（游客 -1），自定义模板按账号分桶读。
    ///   - onSelect: 点行选定模板时调一次（面板已收起后）。
    ///   - onSaveAsTemplate: 点「存为模板」行时调一次（面板已收起后）。
    static func show(from presenter: UIViewController, accountId: Int, onSelect: @escaping (BearyDiaryTemplate) -> Void, onSaveAsTemplate: @escaping () -> Void) {
        guard presenter.presentedViewController == nil else { return }
        let sheet = BearyTemplatePickerViewController(accountId: accountId, onSelect: onSelect, onSaveAsTemplate: onSaveAsTemplate)
        BearySystemSheet.present(sheet, from: presenter)
    }
}

final class BearyTemplatePickerViewController: UIViewController, BearySystemSheetSizing {

    private let accountId: Int
    private let onSelect: (BearyDiaryTemplate) -> Void
    private let onSaveAsTemplate: () -> Void

    /// 只解析一次：点按任一按钮即定局，后到的直接丢弃，防选定/存为模板双跑。
    private var resolved = false

    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let contentStack = UIStackView()
    private let presetSectionContainer = UIView()
    private let presetSectionLabel = UILabel()
    private let presetStack = UIStackView()
    private let customSectionContainer = UIView()
    private let customSectionLabel = UILabel()
    private let customStack = UIStackView()

    private static let rowHeight: CGFloat = 56

    init(accountId: Int, onSelect: @escaping (BearyDiaryTemplate) -> Void, onSaveAsTemplate: @escaping () -> Void) {
        self.accountId = accountId
        self.onSelect = onSelect
        self.onSaveAsTemplate = onSaveAsTemplate
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        buildLayout()
        reloadCustomRows()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（与选地点同款公式：
    /// 滚动内容高＋安全区底边；系统 sheet 封顶 88%）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        let width = view.bounds.width > 0 ? view.bounds.width : 375
        let target = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        let contentHeight = scrollContentView.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel).height
        let height = ceil(contentHeight) + view.safeAreaInsets.bottom + extraBottomInset
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    // MARK: - 布局

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollContentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            scrollContentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            scrollContentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            scrollContentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            scrollContentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
        ])

        contentStack.axis = .vertical
        contentStack.isLayoutMarginsRelativeArrangement = true
        contentStack.layoutMargins = UIEdgeInsets(top: BearySpace.lg, left: 0, bottom: BearySpace.lg, right: 0)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollContentView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor),
        ])

        let titleLabel = UILabel()
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.textColor = BearyColors.ink
        titleLabel.text = NSLocalizedString("template.picker.title", comment: "")
        let titleContainer = wrapLabel(titleLabel)
        contentStack.addArrangedSubview(titleContainer)
        contentStack.setCustomSpacing(BearySpace.md, after: titleContainer)

        presetSectionLabel.font = BearyDynamicType.captionFont()
        presetSectionLabel.textColor = BearyColors.gray
        presetSectionLabel.text = NSLocalizedString("template.picker.preset_section", comment: "")
        presetSectionContainer.addSubview(presetSectionLabel)
        presetSectionLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            presetSectionLabel.leadingAnchor.constraint(equalTo: presetSectionContainer.leadingAnchor, constant: BearySpace.lg),
            presetSectionLabel.trailingAnchor.constraint(equalTo: presetSectionContainer.trailingAnchor, constant: -BearySpace.lg),
            presetSectionLabel.topAnchor.constraint(equalTo: presetSectionContainer.topAnchor),
            presetSectionLabel.bottomAnchor.constraint(equalTo: presetSectionContainer.bottomAnchor),
        ])
        contentStack.addArrangedSubview(presetSectionContainer)
        contentStack.setCustomSpacing(BearySpace.sm, after: presetSectionContainer)

        presetStack.axis = .vertical
        contentStack.addArrangedSubview(presetStack)
        for preset in BearyDiaryTemplateStore.presets {
            presetStack.addArrangedSubview(makeRow(template: preset, isCustom: false))
        }
        contentStack.setCustomSpacing(BearySpace.lg, after: presetStack)

        customSectionLabel.font = BearyDynamicType.captionFont()
        customSectionLabel.textColor = BearyColors.gray
        customSectionLabel.text = NSLocalizedString("template.picker.custom_section", comment: "")
        customSectionContainer.addSubview(customSectionLabel)
        customSectionLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            customSectionLabel.leadingAnchor.constraint(equalTo: customSectionContainer.leadingAnchor, constant: BearySpace.lg),
            customSectionLabel.trailingAnchor.constraint(equalTo: customSectionContainer.trailingAnchor, constant: -BearySpace.lg),
            customSectionLabel.topAnchor.constraint(equalTo: customSectionContainer.topAnchor),
            customSectionLabel.bottomAnchor.constraint(equalTo: customSectionContainer.bottomAnchor),
        ])
        contentStack.addArrangedSubview(customSectionContainer)
        contentStack.setCustomSpacing(BearySpace.sm, after: customSectionContainer)

        customStack.axis = .vertical
        contentStack.addArrangedSubview(customStack)
        contentStack.setCustomSpacing(BearySpace.lg, after: customStack)

        // 存为模板行：与模板行同款 56 高，图标走 icon_file_add。
        let saveRow = makeRowButton(iconName: "icon_file_add", title: NSLocalizedString("template.picker.save_as", comment: ""), subtitle: nil, showsMore: false)
        saveRow.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        saveRow.addAction(UIAction { [weak self] _ in self?.didTapSaveAsTemplate() }, for: .touchUpInside)
        saveRow.bearyAddPressFeedback()
        contentStack.addArrangedSubview(saveRow)
    }

    /// 标题／分区头包一层容器：label 左 16（行内图标左 16 同口径）。
    private func wrapLabel(_ label: UILabel) -> UIView {
        let container = UIView()
        label.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.lg),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.lg),
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    /// 模板行：图标 24 ＋ 名字 16 ＋副行 13 灰；自定义行末尾挂 •••（44 热区）。
    private func makeRow(template: BearyDiaryTemplate, isCustom: Bool) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        let button = makeRowButton(iconName: "icon_file_text", title: template.name, subtitle: BearyDiaryTemplateStore.previewSubtitle(for: template), showsMore: isCustom)
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            button.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            button.topAnchor.constraint(equalTo: container.topAnchor),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let captured = template
        button.addAction(UIAction { [weak self] _ in self?.selectTemplate(captured) }, for: .touchUpInside)
        button.bearyAddPressFeedback()
        if isCustom {
            let moreButton = BearyHit44Button(type: .system)
            moreButton.setImage(BearyIconImages.image(named: "icon_more", pointSize: 24), for: .normal)
            moreButton.tintColor = BearyColors.ink
            moreButton.accessibilityLabel = NSLocalizedString("template.picker.manage_template", comment: "")
            moreButton.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(moreButton)
            NSLayoutConstraint.activate([
                moreButton.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.sm),
                moreButton.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                moreButton.widthAnchor.constraint(equalToConstant: 44),
                moreButton.heightAnchor.constraint(equalToConstant: 44),
            ])
            moreButton.bearyAddPressFeedback()
            moreButton.addAction(UIAction { [weak self] _ in self?.showCustomTemplateMenu(captured) }, for: .touchUpInside)
            // ••• 盖在行按钮之上：行按钮整行可点，••• 处只触发菜单。
            container.bringSubviewToFront(moreButton)
        }
        return container
    }

    /// 行按钮本体：图标＋两行文案；副行无内容时只显名字一行。
    private func makeRowButton(iconName: String, title: String, subtitle: String?, showsMore: Bool) -> UIButton {
        let button = UIButton(type: .system)
        button.translatesAutoresizingMaskIntoConstraints = false
        let iconView = UIImageView(image: BearyIconImages.image(named: iconName, pointSize: 24))
        iconView.tintColor = BearyColors.ink
        iconView.contentMode = .scaleAspectFit
        iconView.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(iconView)
        let nameLabel = UILabel()
        nameLabel.font = BearyDynamicType.smallBodyFont()
        nameLabel.textColor = BearyColors.ink
        nameLabel.text = title
        nameLabel.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(nameLabel)
        let trailingInset: CGFloat = showsMore ? -56 : -BearySpace.lg
        var constraints: [NSLayoutConstraint] = [
            iconView.leadingAnchor.constraint(equalTo: button.leadingAnchor, constant: BearySpace.lg),
            iconView.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            nameLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: BearySpace.md),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: trailingInset),
        ]
        if let subtitle = subtitle, !subtitle.isEmpty {
            let subtitleLabel = UILabel()
            subtitleLabel.font = BearyDynamicType.captionFont()
            subtitleLabel.textColor = BearyColors.gray
            subtitleLabel.text = subtitle
            subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(subtitleLabel)
            constraints.append(contentsOf: [
                nameLabel.topAnchor.constraint(equalTo: button.topAnchor, constant: 10),
                subtitleLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
                subtitleLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
                subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: button.trailingAnchor, constant: trailingInset),
            ])
        } else {
            constraints.append(nameLabel.centerYAnchor.constraint(equalTo: button.centerYAnchor))
        }
        NSLayoutConstraint.activate(constraints)
        return button
    }

    // MARK: - 自定义模板列表

    /// 自定义模板重读重建：空时整段（分区头＋列表）隐藏、不占位、不写提示文案。
    private func reloadCustomRows() {
        for view in customStack.arrangedSubviews {
            customStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let customs = BearyDiaryTemplateStore.loadTemplates(accountId: accountId)
        let hasCustoms = !customs.isEmpty
        customSectionContainer.isHidden = !hasCustoms
        customStack.isHidden = !hasCustoms
        for template in customs {
            customStack.addArrangedSubview(makeRow(template: template, isCustom: true))
        }
        updatePreferredContentSize()
    }

    // MARK: - 点按

    private func selectTemplate(_ template: BearyDiaryTemplate) {
        guard !resolved else { return }
        resolved = true
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self else { return }
            self.onSelect(template)
        }
    }

    private func didTapSaveAsTemplate() {
        guard !resolved else { return }
        resolved = true
        dismiss(animated: BearyMotion.animated(true)) { [weak self] in
            guard let self = self else { return }
            self.onSaveAsTemplate()
        }
    }

    /// 自定义行 ••• 菜单：改名／删除／取消（BearyConfirmSheet，先关 sheet 再跑回调）。
    private func showCustomTemplateMenu(_ template: BearyDiaryTemplate) {
        BearyConfirmSheet.show(from: self, title: template.name, message: nil, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("template.picker.rename_title", comment: ""), style: .default) { [weak self] in
                self?.showRenameSheet(template)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("template.picker.delete_title", comment: ""), style: .destructive) { [weak self] in
                self?.showDeleteConfirm(template)
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }

    private func showRenameSheet(_ template: BearyDiaryTemplate) {
        BearyInputSheet.show(from: self, title: NSLocalizedString("template.picker.rename_title", comment: ""), message: NSLocalizedString("template.picker.rename_message", comment: ""), placeholder: NSLocalizedString("template.picker.save_placeholder", comment: ""), initialText: template.name, keyboardType: .default, emptyTextMessage: NSLocalizedString("template.picker.name_required", comment: ""), onConfirm: { [weak self] raw in
            guard let self = self else { return }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            _ = BearyDiaryTemplateStore.renameTemplate(accountId: self.accountId, templateId: template.id, name: name)
            self.reloadCustomRows()
        })
    }

    /// 删除是不可逆操作：二次确认，文案写清删掉就找不回来。
    private func showDeleteConfirm(_ template: BearyDiaryTemplate) {
        let message = String(format: NSLocalizedString("template.picker.delete_message", comment: ""), template.name)
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("template.picker.delete_title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("template.picker.delete_title", comment: ""), style: .destructive) { [weak self] in
                guard let self = self else { return }
                _ = BearyDiaryTemplateStore.deleteTemplate(accountId: self.accountId, templateId: template.id)
                self.reloadCustomRows()
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }
}
