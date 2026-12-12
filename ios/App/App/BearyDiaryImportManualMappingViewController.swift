import UIKit

/// 手动对字段页（PR-B）：自动识别认不出、或 AI 不可用／置信度低时，让用户
/// 把检测到的字段／列对应到日期、标题、正文、标签、地点；确认后按该映射导入。
/// suggestion 非空时预填 AI 的建议（可改）；noteKey 非空时顶上显示一行提示。
final class BearyDiaryImportManualMappingViewController: UIViewController {

    enum Role: CaseIterable {
        case date
        case title
        case body
        case tags
        case location

        var localizationKey: String {
            switch self {
            case .date: return "settings.import.manual_role_date"
            case .title: return "settings.import.manual_role_title"
            case .body: return "settings.import.manual_role_body"
            case .tags: return "settings.import.manual_role_tags"
            case .location: return "settings.import.manual_role_location"
            }
        }
    }

    var onConfirm: ((BearyDiaryImport.FieldMapping) -> Void)?
    var onCancel: (() -> Void)?

    /// 是否已回报退出（确认／取消任一）：左边缘滑出不走关闭钮，
    /// viewDidDisappear 靠它补报取消，防导入行锁死（D11-2）。
    private var didReportExit = false

    private let structure: BearyDiaryImport.UnrecognizedStructure
    private let noteKey: String?
    private var selections: [Role: String] = [:]

    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let titleLabel = UILabel()
    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let hintLabel = UILabel()
    private let noteLabel = UILabel()
    private let confirmButton = BearyButton(style: .primaryPill(.orange))
    private var contentColumnWidth: NSLayoutConstraint?
    private var rowViews: [Role: (container: UIView, valueLabel: UILabel, sampleLabel: UILabel)] = [:]

    init(
        structure: BearyDiaryImport.UnrecognizedStructure,
        suggestion: BearyDiaryImport.FieldMapping?,
        noteKey: String?
    ) {
        self.structure = structure
        self.noteKey = noteKey
        super.init(nibName: nil, bundle: nil)
        self.title = ""
        if let suggestion = suggestion {
            let fields = Set(structure.fields)
            if let value = suggestion.dateField, fields.contains(value) { selections[.date] = value }
            if let value = suggestion.titleField, fields.contains(value) { selections[.title] = value }
            if let value = suggestion.bodyField, fields.contains(value) { selections[.body] = value }
            if let value = suggestion.tagsField, fields.contains(value) { selections[.tags] = value }
            if let value = suggestion.locationField, fields.contains(value) { selections[.location] = value }
        }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildLayout()
        refreshRows()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnWidth()
    }

    /// 列宽与设置页同口径：仅 iPad 且宽 ≥821 锁 600，其余屏宽 −32 撑满。
    private func updateColumnWidth() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = BearyDesktop.isWide(w) ? 600 : max(w - 32, 0)
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
    }

    private func buildLayout() {
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        closeButton.setTitle(nil, for: .normal)
        closeButton.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeButtonTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        titleLabel.textAlignment = .center
        titleLabel.text = NSLocalizedString("settings.import.manual_title", comment: "")

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.addSubview(closeButton)
        topBar.addSubview(titleLabel)
        let topBarContentHeight = topBar.heightAnchor.constraint(equalTo: titleLabel.heightAnchor, constant: 12)
        topBarContentHeight.priority = .defaultHigh
        NSLayoutConstraint.activate([
            topBar.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            topBarContentHeight,
            topBar.heightAnchor.constraint(lessThanOrEqualToConstant: 88),
            closeButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 0),
            closeButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            titleLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 44),
            closeButton.heightAnchor.constraint(equalToConstant: 44),
            closeButton.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 0),
            closeButton.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: 0),
            titleLabel.topAnchor.constraint(greaterThanOrEqualTo: topBar.topAnchor, constant: 6),
            titleLabel.bottomAnchor.constraint(lessThanOrEqualTo: topBar.bottomAnchor, constant: -6),
        ])

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xl
        contentStack.alignment = .fill

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = BearyDynamicType.smallBodyFont()
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = BearyColors.gray
        hintLabel.numberOfLines = 0
        hintLabel.text = NSLocalizedString("settings.import.manual_hint", comment: "")

        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = BearyDynamicType.smallBodyFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.numberOfLines = 0
        if let noteKey = noteKey {
            noteLabel.text = NSLocalizedString(noteKey, comment: "")
        }

        let rolesCard = UIView()
        rolesCard.translatesAutoresizingMaskIntoConstraints = false
        rolesCard.backgroundColor = BearyColors.surface1
        rolesCard.layer.cornerRadius = BearyCorners.single
        rolesCard.clipsToBounds = true
        let rolesStack = UIStackView()
        rolesStack.translatesAutoresizingMaskIntoConstraints = false
        rolesStack.axis = .vertical
        rolesStack.spacing = BearySpace.md
        rolesStack.alignment = .fill
        for role in Role.allCases {
            rolesStack.addArrangedSubview(makeRow(for: role))
        }
        rolesCard.addSubview(rolesStack)
        NSLayoutConstraint.activate([
            rolesStack.topAnchor.constraint(equalTo: rolesCard.topAnchor, constant: 16),
            rolesStack.leadingAnchor.constraint(equalTo: rolesCard.leadingAnchor, constant: 16),
            rolesStack.trailingAnchor.constraint(equalTo: rolesCard.trailingAnchor, constant: -16),
            rolesStack.bottomAnchor.constraint(equalTo: rolesCard.bottomAnchor, constant: -16),
        ])

        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.setTitle(NSLocalizedString("settings.import.manual_next", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmButtonTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()
        NSLayoutConstraint.activate([
            confirmButton.heightAnchor.constraint(equalToConstant: BearyButtonStyle.primaryPill(.orange).height),
        ])

        view.addSubview(topBar)
        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(hintLabel)
        if noteKey != nil {
            contentStack.addArrangedSubview(noteLabel)
        }
        contentStack.addArrangedSubview(rolesCard)
        contentStack.addArrangedSubview(confirmButton)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            // 内容栈钉 contentLayoutGuide（钉 scrollView 本体会把内容压进一屏高、滚不动）；
            // 最小高 = 框架高 -24，短内容时与旧版同高，长样例/大字号时内容长高可滚。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
            contentStack.heightAnchor.constraint(greaterThanOrEqualTo: scrollView.frameLayoutGuide.heightAnchor, constant: -24),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        updateColumnWidth()
    }

    private func makeRow(for role: Role) -> UIView {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        container.isAccessibilityElement = true
        container.accessibilityTraits = .button

        let roleLabel = UILabel()
        roleLabel.translatesAutoresizingMaskIntoConstraints = false
        roleLabel.font = BearyDynamicType.buttonRegularFont()
        roleLabel.adjustsFontForContentSizeCategory = true
        roleLabel.textColor = BearyColors.ink
        roleLabel.text = NSLocalizedString(role.localizationKey, comment: "")

        let valueLabel = UILabel()
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.font = BearyDynamicType.buttonRegularFont()
        valueLabel.adjustsFontForContentSizeCategory = true
        valueLabel.textAlignment = .right
        valueLabel.lineBreakMode = .byTruncatingTail

        let sampleLabel = UILabel()
        sampleLabel.translatesAutoresizingMaskIntoConstraints = false
        sampleLabel.font = BearyDynamicType.smallBodyFont()
        sampleLabel.adjustsFontForContentSizeCategory = true
        sampleLabel.textColor = BearyColors.gray
        sampleLabel.numberOfLines = 1
        sampleLabel.lineBreakMode = .byTruncatingTail

        container.addSubview(roleLabel)
        container.addSubview(valueLabel)
        container.addSubview(sampleLabel)
        NSLayoutConstraint.activate([
            roleLabel.topAnchor.constraint(equalTo: container.topAnchor),
            roleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            valueLabel.centerYAnchor.constraint(equalTo: roleLabel.centerYAnchor),
            valueLabel.leadingAnchor.constraint(greaterThanOrEqualTo: roleLabel.trailingAnchor, constant: 12),
            valueLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            sampleLabel.topAnchor.constraint(equalTo: roleLabel.bottomAnchor, constant: 4),
            sampleLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            sampleLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            sampleLabel.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        // valueLabel 太长时先压它，不压左侧角色名。
        roleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        valueLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
        container.addGestureRecognizer(tap)
        container.tag = Role.allCases.firstIndex(of: role) ?? 0
        rowViews[role] = (container, valueLabel, sampleLabel)
        return container
    }

    private func refreshRows() {
        for role in Role.allCases {
            guard let row = rowViews[role] else { continue }
            let roleTitle = NSLocalizedString(role.localizationKey, comment: "")
            if let field = selections[role] {
                row.valueLabel.text = field
                row.valueLabel.textColor = BearyColors.ink
                row.sampleLabel.text = structure.sampleValue(for: field)
                row.container.accessibilityLabel = roleTitle + "，" + field
            } else {
                row.valueLabel.text = NSLocalizedString("settings.import.manual_none", comment: "")
                row.valueLabel.textColor = BearyColors.gray
                row.sampleLabel.text = nil
                row.container.accessibilityLabel = roleTitle + "，" + NSLocalizedString("settings.import.manual_none", comment: "")
            }
        }
        confirmButton.isEnabled = selections[.date] != nil && selections[.body] != nil
    }

    @objc private func rowTapped(_ sender: UITapGestureRecognizer) {
        guard let container = sender.view,
              Role.allCases.indices.contains(container.tag) else { return }
        presentFieldPicker(for: Role.allCases[container.tag], from: container)
    }

    private func presentFieldPicker(for role: Role, from sourceView: UIView) {
        let sheet = UIAlertController(
            title: NSLocalizedString(role.localizationKey, comment: ""),
            message: nil,
            preferredStyle: .actionSheet)
        // 已被别的行占用的字段不再列出，避免同一列对应两个角色。
        // 文本结构例外：一个行种类可同时承担两个角色（标题行既是日期
        // 又是标题），这类结构不隐藏已被占用的字段。
        let taken = Set(selections.compactMap { $0.key == role ? nil : $0.value })
        for field in structure.fields where field == selections[role] || structure.allowsSharedFields || !taken.contains(field) {
            sheet.addAction(UIAlertAction(title: field, style: .default) { [weak self] _ in
                self?.selections[role] = field
                self?.refreshRows()
            })
        }
        sheet.addAction(UIAlertAction(
            title: NSLocalizedString("settings.import.manual_none", comment: ""),
            style: .default
        ) { [weak self] _ in
            self?.selections[role] = nil
            self?.refreshRows()
        })
        sheet.addAction(UIAlertAction(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = sourceView
            popover.sourceRect = sourceView.bounds
        }
        present(sheet, animated: true)
    }

    @objc private func closeButtonTapped() {
        didReportExit = true
        onCancel?()
        dismiss(animated: true)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 左边缘滑出绕过关闭钮：补报取消，设置页复位导入行（D11-2）。
        if isBeingDismissed, !didReportExit {
            didReportExit = true
            onCancel?()
        }
    }

    @objc private func confirmButtonTapped() {
        guard selections[.date] != nil, selections[.body] != nil else { return }
        didReportExit = true
        onConfirm?(BearyDiaryImport.FieldMapping(
            dateField: selections[.date],
            titleField: selections[.title],
            bodyField: selections[.body],
            tagsField: selections[.tags],
            locationField: selections[.location]))
    }
}
