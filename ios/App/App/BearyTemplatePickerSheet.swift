import UIKit

// ===== 日记模板选择底 sheet（2026-12-07 模板功能）=====
// 写日记页工具栏模板钮弹出：预置模板 5 套＋我的模板（自定义）；点一行即选定、
// 面板收起后回调；自定义行末 ••• 可改名／删除、左滑删除（与草稿箱／回收站
// 同 BearySwipeDrag 口径）；右上角「存为模板」钮回调给编辑器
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

final class BearyTemplatePickerViewController: UIViewController, BearySystemSheetSizing, UIGestureRecognizerDelegate {

    private let accountId: Int
    private let onSelect: (BearyDiaryTemplate) -> Void
    private let onSaveAsTemplate: () -> Void

    /// 只解析一次：点按任一按钮即定局，后到的直接丢弃，防选定/存为模板双跑。
    private var resolved = false

    private let heightCache = BearySystemSheet.HeightCache()
    private let scrollView = UIScrollView()
    private let scrollContentView = UIView()
    private let contentStack = UIStackView()
    private let presetStack = UIStackView()
    /// 自定义行左滑删除登记：容器 → 模板（拖动手势反查，与草稿箱同口径）。
    private var customTemplatesByRow: [ObjectIdentifier: BearyDiaryTemplate] = [:]
    private weak var draggingRow: UIView?
    private let customSectionContainer = UIView()
    private let customSectionLabel = UILabel()
    private let customStack = UIStackView()

    private static let rowHeight: CGFloat = BearySheetChrome.listRowTwoLineMinHeight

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

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（滚动内容高
    /// ＋右上角「存为模板」钮占的顶栏高与底边距＋安全区底边；系统
    /// sheet 封顶 88%，超封顶时滚动区自己滚、存为钮始终可见）。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        BearySystemSheet.applyCachedFittingContentSize(
            for: self, cache: heightCache,
            contentKey: UIFont.preferredFont(forTextStyle: .body).pointSize * 10000 + CGFloat(presetStack.arrangedSubviews.count * 100 + customStack.arrangedSubviews.count),
            segments: [BearySystemSheet.FittingSegment(scrollContentView)],
            bottomPadding: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight
                + BearySpace.xs + BearySheetChrome.listRowMinHeight + BearySpace.xs + BearySpace.sm,
            extraBottomInset: extraBottomInset
        )
    }

    // MARK: - 布局

    private func buildLayout() {
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.showsVerticalScrollIndicator = false
        view.addSubview(scrollView)
        scrollContentView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.addSubview(scrollContentView)
        // 「存为模板」挪右上角（2026-12-22 Li 定）：钉顶不进滚动区，
        // 列表滚多长都看得见；无弹窗标题、无「预置模板」分区字，
        // 抓手下方直接是模板列表。图标走 icon_file_add。
        let saveButton = BearyHit44Button(type: .system)
        saveButton.setImage(BearyIconImages.image(named: "icon_file_add", pointSize: 20), for: .normal)
        saveButton.setTitle(NSLocalizedString("template.picker.save_as", comment: ""), for: .normal)
        saveButton.setTitleColor(BearyColors.ink, for: .normal)
        saveButton.tintColor = BearyColors.ink
        saveButton.titleLabel?.font = BearyDynamicType.secondarySemiboldFont()
        saveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        saveButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: 5, bottom: 0, right: 0) // beary-lint: allow
        saveButton.translatesAutoresizingMaskIntoConstraints = false
        saveButton.addAction(UIAction { [weak self] _ in self?.didTapSaveAsTemplate() }, for: .touchUpInside)
        saveButton.bearyAddPressFeedback()
        view.addSubview(saveButton)
        NSLayoutConstraint.activate([
            saveButton.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.grabberTop + BearySheetChrome.grabberHeight + BearySpace.xs),
            saveButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.lg),
            saveButton.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            saveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: saveButton.bottomAnchor, constant: BearySpace.xs),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySpace.sm),
            scrollContentView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
            scrollContentView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
            scrollContentView.topAnchor.constraint(equalTo: scrollView.topAnchor),
            scrollContentView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),
            scrollContentView.widthAnchor.constraint(equalTo: scrollView.widthAnchor),
        ])

        contentStack.axis = .vertical
        contentStack.isLayoutMarginsRelativeArrangement = true
        // 上下边距归零：顶距由右上角存为钮与滚动区顶约束给出、
        // 底距由滚动区底约束给出，不在栈里再留一份。
        contentStack.layoutMargins = UIEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        scrollContentView.addSubview(contentStack)
        NSLayoutConstraint.activate([
            contentStack.leadingAnchor.constraint(equalTo: scrollContentView.leadingAnchor),
            contentStack.trailingAnchor.constraint(equalTo: scrollContentView.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollContentView.topAnchor),
            contentStack.bottomAnchor.constraint(equalTo: scrollContentView.bottomAnchor),
        ])

        presetStack.axis = .vertical
        contentStack.addArrangedSubview(presetStack)
        for preset in BearyDiaryTemplateStore.presets {
            presetStack.addArrangedSubview(makeRow(template: preset, isCustom: false))
        }
        contentStack.setCustomSpacing(BearySpace.lg, after: presetStack)

        configureSection(customSectionLabel, in: customSectionContainer, titleKey: "template.picker.custom_section")
        contentStack.addArrangedSubview(customSectionContainer)
        contentStack.setCustomSpacing(BearySpace.sm, after: customSectionContainer)

        customStack.axis = .vertical
        contentStack.addArrangedSubview(customStack)
    }

    // audit batch3 H: section header single path (unchanged values)
    private func configureSection(_ label: UILabel, in container: UIView, titleKey: String) {
        label.font = BearyDynamicType.captionFont()
        label.textColor = BearyColors.gray
        label.text = NSLocalizedString(titleKey, comment: "")
        container.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: BearySpace.lg),
            label.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -BearySpace.lg),
            label.topAnchor.constraint(equalTo: container.topAnchor),
            label.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    /// 模板行：图标 24 ＋ 名字 16 ＋副行 13 灰；自定义行末尾挂 •••（44 热区）、左滑删除。
    private func makeRow(template: BearyDiaryTemplate, isCustom: Bool) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(greaterThanOrEqualToConstant: Self.rowHeight).isActive = true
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
            // 手势仲裁靠 tag 认 ••• 区（见 gestureRecognizerShouldBegin）。
            moreButton.tag = 7342
            // ••• 盖在行按钮之上：行按钮整行可点，••• 处只触发菜单。
            container.bringSubviewToFront(moreButton)
            // 左滑删除统一（2026-12-22 Li 定，与草稿箱同形）：删除图标
            // 藏行尾外侧（alpha 0），拖动随位移渐显、过阈值转红；
            // 松手过阈值弹原删除确认（无撤销兜底，不直接删）。
            let swipeDeleteIcon = UIImageView(image: BearyIconImages.image(named: "icon_trash", pointSize: 24))
            swipeDeleteIcon.contentMode = .center
            swipeDeleteIcon.tintColor = BearyColors.gray
            swipeDeleteIcon.alpha = 0
            swipeDeleteIcon.isAccessibilityElement = false
            swipeDeleteIcon.accessibilityIdentifier = "templateSwipeDeleteIcon"
            swipeDeleteIcon.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(swipeDeleteIcon)
            NSLayoutConstraint.activate([
                swipeDeleteIcon.leadingAnchor.constraint(equalTo: container.trailingAnchor, constant: BearySpace.xs),
                swipeDeleteIcon.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                swipeDeleteIcon.widthAnchor.constraint(equalToConstant: 44),
                swipeDeleteIcon.heightAnchor.constraint(equalToConstant: 44),
            ])
            customTemplatesByRow[ObjectIdentifier(container)] = captured
            let drag = UIPanGestureRecognizer(target: self, action: #selector(templateRowDragged(_:)))
            drag.name = "templateRowDrag"
            drag.delegate = self
            container.addGestureRecognizer(drag)
            scrollView.panGestureRecognizer.require(toFail: drag)
            // 读屏删除走行自定义动作一处（左滑对读屏不可达）。
            button.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: NSLocalizedString("template.picker.delete_title", comment: "")) { [weak self] _ in
                    guard let self = self else { return false }
                    self.showDeleteConfirm(captured)
                    return true
                },
            ]
        }
        return container
    }

    /// 行按钮本体：图标＋两行文案；副行无内容时只显名字一行。
    private func makeRowButton(iconName: String, title: String, subtitle: String?, showsMore: Bool) -> UIButton {
        BearyNavRow.makeIconSubtitleRow(iconName: iconName, title: title, subtitle: subtitle, showsMore: showsMore)
    }

    // MARK: - 自定义模板列表

    /// 自定义模板重读重建：空时整段（分区头＋列表）隐藏、不占位、不写提示文案。
    private func reloadCustomRows() {
        customTemplatesByRow.removeAll()
        draggingRow = nil
        for view in customStack.arrangedSubviews {
            customStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let customs = BearyDiaryTemplateStore.loadTemplates(accountId: accountId)
        let hasCustoms = !customs.isEmpty
        BearyMotion.setHidden(!hasCustoms, on: customSectionContainer)
        BearyMotion.setHidden(!hasCustoms, on: customStack)
        // 空自定义时预置段后不再留 lg 间距（栈尾隐藏段不该再撑出一截空白）。
        contentStack.setCustomSpacing(hasCustoms ? BearySpace.lg : 0, after: presetStack)
        for template in customs {
            let row = makeRow(template: template, isCustom: true)
            customStack.addArrangedSubview(row)
            BearyLabelFade.fadeIn(row, duration: BearyMotion.micro)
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

    // MARK: - 自定义行左滑删除（与草稿箱／回收站同 BearySwipeDrag 口径）

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // ••• 区域不触发左滑，点按只走菜单一条路。
        if gestureRecognizer.name == "templateRowDrag",
           let row = gestureRecognizer.view,
           let moreButton = row.subviews.first(where: { $0.tag == 7342 }),
           moreButton.frame.contains(gestureRecognizer.location(ofTouch: 0, in: row)) {
            return false
        }
        return BearySwipeDrag.shouldBegin(gestureRecognizer, scrollView: scrollView, in: view)
    }

    @objc private func templateRowDragged(_ sender: UIPanGestureRecognizer) {
        guard let row = sender.view,
              let template = customTemplatesByRow[ObjectIdentifier(row)] else { return }
        switch sender.state {
        case .began:
            if let previous = draggingRow, previous !== row {
                previous.transform = .identity
                swipeDeleteIcon(in: previous)?.alpha = 0
            }
            draggingRow = row
            row.layer.removeAllAnimations()
        case .changed:
            let offset = BearySwipeDrag.clampedOffset(translationX: sender.translation(in: view).x)
            row.transform = CGAffineTransform(translationX: offset, y: 0)
            if let icon = swipeDeleteIcon(in: row) {
                icon.alpha = min(1, -offset / BearySwipeDrag.threshold)
                icon.tintColor = offset <= -BearySwipeDrag.threshold ? BearyColors.destructiveText : BearyColors.gray
            }
        case .ended:
            draggingRow = nil
            let offset = row.transform.tx
            let springVelocity = BearySwipeDrag.springVelocity(offset: offset, velocityX: sender.velocity(in: view).x)
            resetDragRow(row, initialSpringVelocity: springVelocity)
            if offset <= -BearySwipeDrag.threshold {
                showDeleteConfirm(template)
            }
        case .cancelled, .failed:
            draggingRow = nil
            resetDragRow(row)
        default:
            break
        }
    }

    private func resetDragRow(_ row: UIView, initialSpringVelocity: CGFloat = 0) {
        if let icon = swipeDeleteIcon(in: row) {
            if UIAccessibility.isReduceMotionEnabled {
                icon.alpha = 0
            } else {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: .curveEaseOut, animations: {
                    icon.alpha = 0
                })
            }
        }
        BearySwipeDrag.reset(row, initialSpringVelocity: initialSpringVelocity)
    }

    private func swipeDeleteIcon(in row: UIView) -> UIImageView? {
        row.subviews.first(where: { $0.accessibilityIdentifier == "templateSwipeDeleteIcon" }) as? UIImageView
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
        BearyInputSheet.show(from: self, title: NSLocalizedString("template.picker.rename_title", comment: ""), message: NSLocalizedString("template.picker.rename_message", comment: ""), placeholder: NSLocalizedString("template.picker.save_placeholder", comment: ""), initialText: template.name, keyboardType: .default, autocapitalizationType: .sentences, emptyTextMessage: NSLocalizedString("template.picker.name_required", comment: ""), onConfirm: { [weak self] raw in
            guard let self = self else { return }
            let name = raw.trimmed
            guard !name.isEmpty else { return }
            if BearyDiaryTemplateStore.renameTemplate(accountId: self.accountId, templateId: template.id, name: name) {
                BearyTemplateSync.shared.noteLocalChange(accountId: self.accountId)
            }
            self.reloadCustomRows()
        })
    }

    /// 删除是不可逆操作：二次确认，文案写清删掉就找不回来。
    private func showDeleteConfirm(_ template: BearyDiaryTemplate) {
        let message = String(format: NSLocalizedString("template.picker.delete_message", comment: ""), template.name)
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("template.picker.delete_title", comment: ""), message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("template.picker.delete_title", comment: ""), style: .destructive) { [weak self] in
                guard let self = self else { return }
                if BearyDiaryTemplateStore.deleteTemplate(accountId: self.accountId, templateId: template.id) {
                    BearyTemplateSync.shared.noteLocalChange(accountId: self.accountId)
                }
                self.reloadCustomRows()
            },
            BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
        ])
    }
}
