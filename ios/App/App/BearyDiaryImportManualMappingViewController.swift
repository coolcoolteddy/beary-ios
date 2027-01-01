import UIKit

/// 手动对字段页（预览 v2 第 3 步「认不出才手动」）：自动识别认不出、
/// 或 AI 不可用／置信度低时才到这里，让用户把检测到的字段／列对应到
/// 日期、标题、正文、标签、地点；确认后按该映射建篇进预览页再导。
/// suggestion 非空时预填 AI 的建议（可改）；noteKey 非空时顶上显示一行提示。
/// 日期／正文没选时确认钮上方黑胶囊明说缺哪项，不只靠钮变灰。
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
    private let cloudAuthorized: () -> Bool
    private var selections: [Role: String] = [:]

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let headingLabel = UILabel()
    private let hintLabel = UILabel()
    /// 缺选提示胶囊：日期／正文没选时显在确认钮上方。
    private let missingPill = UIView()
    private let missingLabel = UILabel()
    private let noteLabel = UILabel()
    /// AI 识别失败重试钮（仅字段映射模式 + AI 不可用/限流提示时出现；
    /// 纯文本切篇模式重试要重走脱敏切篇，不在本页盲目重跑映射）。
    private let aiRetryButton = BearyHit44Button(type: .system)
    /// 识别失败同一联系入口（2026-12-19）：手动也对不出来时，
    /// 直达反馈页预填「想导入的 App 是：」。
    private let contactButton = BearyHit44Button(type: .system)
    private var isRetryingAI = false
    private let confirmButton = BearyButton(style: .primaryPill(.orange))
    private var contentColumnWidth: NSLayoutConstraint?
    private var confirmColumnWidth: NSLayoutConstraint?
    private var rowViews: [Role: (container: BearyActivateView, valueLabel: UILabel, sampleLabel: UILabel)] = [:]

    init(
        structure: BearyDiaryImport.UnrecognizedStructure,
        suggestion: BearyDiaryImport.FieldMapping?,
        noteKey: String?,
        cloudAuthorized: @escaping () -> Bool
    ) {
        self.structure = structure
        self.noteKey = noteKey
        self.cloudAuthorized = cloudAuthorized
        super.init(nibName: nil, bundle: nil)
        self.title = ""
        if let suggestion = suggestion { applySuggestion(suggestion) }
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
        // 缺选胶囊圆角走半高药丸口径，随字号缩放。
        missingPill.layer.cornerRadius = missingPill.bounds.height / 2
    }

    /// 列宽与设置页同口径：仅 iPad 且宽 ≥821 锁 600，其余屏宽 −32 撑满。
    private func updateColumnWidth() {
        let w = view.bounds.width
        guard w > 0 else { return }
        let target = BearySettingsUI.columnWidth(forViewWidth: w)
        if contentColumnWidth?.constant != target {
            contentColumnWidth?.constant = target
        }
        if confirmColumnWidth?.constant != target {
            confirmColumnWidth?.constant = target
        }
    }

    private func buildLayout() {
        let topBar = BearyTopBar(title: NSLocalizedString("settings.import.manual_title", comment: ""), backLeadingInset: 0, adaptiveHeight: true) { [weak self] in self?.closeButtonTapped() }

        scrollView.translatesAutoresizingMaskIntoConstraints = false
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.xxl
        contentStack.alignment = .fill

        headingLabel.translatesAutoresizingMaskIntoConstraints = false
        headingLabel.font = BearyDynamicType.largeTitleFont()
        headingLabel.adjustsFontForContentSizeCategory = true
        headingLabel.textColor = BearyColors.ink
        headingLabel.numberOfLines = 0
        headingLabel.text = NSLocalizedString("settings.import.manual_heading", comment: "")

        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        hintLabel.font = BearyDynamicType.secondaryFont()
        hintLabel.adjustsFontForContentSizeCategory = true
        hintLabel.textColor = BearyColors.gray
        hintLabel.numberOfLines = 0
        hintLabel.text = NSLocalizedString("settings.import.manual_hint", comment: "")

        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.font = BearyDynamicType.secondaryFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.numberOfLines = 0
        if let noteKey = noteKey {
            noteLabel.text = NSLocalizedString(noteKey, comment: "")
        }

        aiRetryButton.translatesAutoresizingMaskIntoConstraints = false
        aiRetryButton.setTitle(NSLocalizedString("settings.import.ai_retry", comment: ""), for: .normal)
        aiRetryButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        aiRetryButton.setTitleColor(BearyColors.gray, for: .disabled)
        aiRetryButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        aiRetryButton.titleLabel?.adjustsFontForContentSizeCategory = true
        aiRetryButton.contentHorizontalAlignment = .leading
        aiRetryButton.accessibilityLabel = NSLocalizedString("settings.import.ai_retry", comment: "")
        aiRetryButton.addTarget(self, action: #selector(aiRetryButtonTapped), for: .touchUpInside)
        aiRetryButton.bearyAddPressFeedback()
        aiRetryButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).isActive = true

        contactButton.translatesAutoresizingMaskIntoConstraints = false
        contactButton.setTitle(NSLocalizedString("onboarding.import.contact_action", comment: ""), for: .normal)
        contactButton.setTitleColor(BearyColors.deepOrangeText, for: .normal)
        contactButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        contactButton.titleLabel?.adjustsFontForContentSizeCategory = true
        contactButton.contentHorizontalAlignment = .leading
        contactButton.accessibilityLabel = NSLocalizedString("onboarding.import.contact_action", comment: "")
        contactButton.addTarget(self, action: #selector(contactButtonTapped), for: .touchUpInside)
        contactButton.bearyAddPressFeedback()
        contactButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).isActive = true

        // 分组卡：行间分隔线＋统一内边距，卡高贴内容（五行紧凑排列）。
        let grouped = BearySettingsUI.makeGroupCard(
            title: nil,
            rows: Role.allCases.map { makeRow(for: $0) },
            repinCoverButtons: false
        )
        let rolesCard = grouped.card
        // 点按挂整行 wrap（含上下内边距，命中高约 54pt，满足 44 热区）。
        for (index, wrap) in grouped.wrappers.enumerated() {
            let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
            wrap.addGestureRecognizer(tap)
            wrap.bearyAddRowPressFeedback()
            wrap.tag = index
        }

        confirmButton.translatesAutoresizingMaskIntoConstraints = false
        confirmButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight).bearyPriority998().isActive = true
        confirmButton.setTitle(NSLocalizedString("settings.import.manual_next", comment: ""), for: .normal)
        confirmButton.addTarget(self, action: #selector(confirmButtonTapped), for: .touchUpInside)
        confirmButton.bearyAddPressFeedback()

        missingPill.translatesAutoresizingMaskIntoConstraints = false
        // 缺选胶囊是常驻提示不是瞬时 toast，走 toast 统一口径 surface3 底＋ink 字。
        missingPill.backgroundColor = BearyColors.surface3
        missingPill.clipsToBounds = true
        missingLabel.translatesAutoresizingMaskIntoConstraints = false
        missingLabel.font = BearyDynamicType.secondaryFont()
        missingLabel.adjustsFontForContentSizeCategory = true
        missingLabel.textColor = BearyColors.ink
        missingLabel.textAlignment = .center
        missingLabel.numberOfLines = 0
        missingPill.addSubview(missingLabel)
        NSLayoutConstraint.activate([
            missingLabel.topAnchor.constraint(equalTo: missingPill.topAnchor, constant: BearySpace.md),
            missingLabel.leadingAnchor.constraint(equalTo: missingPill.leadingAnchor, constant: BearySpace.xxl),
            missingLabel.trailingAnchor.constraint(equalTo: missingPill.trailingAnchor, constant: -BearySpace.xxl),
            missingLabel.bottomAnchor.constraint(equalTo: missingPill.bottomAnchor, constant: -BearySpace.md),
        ])

        // 底部栈：缺选胶囊（居中）＋确认钮吸底，不在滚动区内，
        // 内容短时卡片贴内容高，不被最小高撑满整屏。
        let bottomStack = UIStackView(arrangedSubviews: [missingPill, confirmButton])
        bottomStack.translatesAutoresizingMaskIntoConstraints = false
        bottomStack.axis = .vertical
        bottomStack.alignment = .center
        bottomStack.spacing = BearySpace.md
        confirmButton.widthAnchor.constraint(equalTo: bottomStack.widthAnchor).isActive = true
        missingPill.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        view.addSubview(topBar)
        view.addSubview(scrollView)
        view.addSubview(bottomStack)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(headingLabel)
        contentStack.addArrangedSubview(hintLabel)
        contentStack.setCustomSpacing(BearySpace.md, after: headingLabel)
        if noteKey != nil {
            contentStack.addArrangedSubview(noteLabel)
        }
        if (noteKey == "settings.import.ai_unavailable" || noteKey == "settings.import.ai_rate_limited"),
           structure.textLines == nil, structure.allowsCloudAnalysis {
            contentStack.addArrangedSubview(aiRetryButton)
        }
        contentStack.addArrangedSubview(rolesCard)
        contentStack.addArrangedSubview(contactButton)
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            topBar.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            scrollView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomStack.topAnchor, constant: -12),
            bottomStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            bottomStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 16),
            bottomStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -16),
            bottomStack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            // 内容栈钉 contentLayoutGuide（钉 scrollView 本体会把内容压进一屏高、滚不动）。
            // 不设最小高：旧版最小高 = 框架高 -24 把短内容撑满整屏，
            // 多余高度被字段卡吞掉、行距失控（2026-12-14 真机实证）。
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 12),
            contentStack.centerXAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerXAnchor),
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -12),
        ])
        contentColumnWidth = contentStack.widthAnchor.constraint(equalToConstant: 0)
        contentColumnWidth?.isActive = true
        confirmColumnWidth = bottomStack.widthAnchor.constraint(equalToConstant: 0)
        confirmColumnWidth?.isActive = true
        updateColumnWidth()
    }

    private func makeRow(for role: Role) -> UIView {
        let (container, valueLabel, sampleLabel) = BearySettingsUI.makeTitleValueSubtitleRow(
            title: NSLocalizedString(role.localizationKey, comment: "")
        )
        container.onActivate = { [weak self, weak container] in
            guard let self = self, let container = container else { return false }
            self.presentFieldPicker(for: role, from: container)
            return true
        }
        rowViews[role] = (container, valueLabel, sampleLabel)
        return container
    }

    private func applySuggestion(_ suggestion: BearyDiaryImport.FieldMapping) {
        let fields = Set(structure.fields)
        let candidates: [(Role, String?)] = [
            (.date, suggestion.dateField), (.body, suggestion.bodyField),
            (.title, suggestion.titleField), (.tags, suggestion.tagsField),
            (.location, suggestion.locationField),
        ]
        for (role, value) in candidates {
            guard selections[role] == nil, let value, fields.contains(value),
                  structure.allowsSharedFields || !selections.values.contains(value) else { continue }
            selections[role] = value
        }
    }

    private var selectionIsUsable: Bool {
        guard selections[.date] != nil, selections[.body] != nil else { return false }
        return structure.allowsSharedFields || BearyDiaryImportDesensitize.selectedFieldsAreUnique(Array(selections.values), among: structure.fields)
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
        confirmButton.setEnabledVisual(selectionIsUsable)
        // 缺选胶囊明说缺哪项；都选了就收起（栈自动塌陷）。
        if selections[.date] == nil && selections[.body] == nil {
            missingLabel.text = NSLocalizedString("settings.import.manual_missing_both", comment: "")
            missingPill.isHidden = false
        } else if selections[.date] == nil {
            missingLabel.text = NSLocalizedString("settings.import.manual_missing_date", comment: "")
            missingPill.isHidden = false
        } else if selections[.body] == nil {
            missingLabel.text = NSLocalizedString("settings.import.manual_missing_body", comment: "")
            missingPill.isHidden = false
        } else {
            missingPill.isHidden = true
        }
    }

    @objc private func rowTapped(_ sender: UITapGestureRecognizer) {
        guard let container = sender.view,
              Role.allCases.indices.contains(container.tag) else { return }
        presentFieldPicker(for: Role.allCases[container.tag], from: container)
    }

    /// 字段选择走列表式底 sheet（当前选择带选中态），无底部「取消」，
    /// 抓手下滑／遮罩点按即取消、不改原选择。
    private func presentFieldPicker(for role: Role, from sourceView: UIView) {
        var actions: [BearyConfirmSheet.Action] = []
        // 已被别的行占用的字段不再列出，避免同一列对应两个角色。
        // 文本结构例外：一个行种类可同时承担两个角色（标题行既是日期
        // 又是标题），这类结构不隐藏已被占用的字段。
        let taken = Set(selections.compactMap { $0.key == role ? nil : $0.value })
        for field in structure.fields where field == selections[role] || structure.allowsSharedFields || !taken.contains(field) {
            actions.append(BearyConfirmSheet.Action(title: field, style: .default, handler: { [weak self] in
                guard let self,
                      self.structure.allowsSharedFields
                        || !self.selections.contains(where: { $0.key != role && $0.value == field }) else { return }
                self.selections[role] = field
                self.refreshRows()
            }, isSelected: field == selections[role]))
        }
        actions.append(BearyConfirmSheet.Action(
            title: NSLocalizedString("settings.import.manual_none", comment: ""),
            style: .default,
            handler: { [weak self] in
                self?.selections[role] = nil
                self?.refreshRows()
            },
            isSelected: selections[role] == nil
        ))
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString(role.localizationKey, comment: ""),
            message: nil,
            actions: actions)
    }

    /// AI 识别重试：同结构同脱敏样本重跑映射；成功且可用就预填
    /// （只填用户还没选的行，不盖手动选择），失败 toast 说清，
    /// 不许点了没反应。重试中按钮禁用防连点双发。
    @objc private func aiRetryButtonTapped() {
        guard !isRetryingAI, structure.allowsCloudAnalysis, cloudAuthorized() else { return }
        isRetryingAI = true
        aiRetryButton.isEnabled = false
        aiRetryButton.setTitle(NSLocalizedString("settings.import.ai_analyzing", comment: ""), for: .normal)
        BearyDiaryImportAnalyze.analyze(structure: structure, authorized: cloudAuthorized) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isRetryingAI = false
                self.aiRetryButton.isEnabled = true
                self.aiRetryButton.setTitle(NSLocalizedString("settings.import.ai_retry", comment: ""), for: .normal)
                guard self.cloudAuthorized() else { return }
                switch result {
                case .success(let mapping)
                    where mapping.isUsable && mapping.confidence >= BearyDiaryImportAnalyze.lowConfidenceThreshold:
                    let suggestion = mapping.fieldMapping
                    self.applySuggestion(suggestion)
                    self.noteLabel.text = NSLocalizedString("settings.import.ai_suggestion", comment: "")
                    self.refreshRows()
                    self.showToast(message: NSLocalizedString("settings.import.ai_suggestion", comment: ""))
                case .success:
                    self.showToast(message: NSLocalizedString("settings.import.ai_unavailable", comment: ""))
                case .failure(let failure):
                    let key: String
                    switch failure {
                    case .rateLimited:
                        key = "settings.import.ai_rate_limited"
                    default:
                        key = "settings.import.ai_unavailable"
                    }
                    self.noteLabel.text = NSLocalizedString(key, comment: "")
                    self.showToast(message: NSLocalizedString(key, comment: ""))
                }
            }
        }
    }

    @objc private func contactButtonTapped() {
        BearyImportOnboarding.presentContactFeedback(from: self)
    }

    @objc private func closeButtonTapped() {
        didReportExit = true
        onCancel?()
        dismiss(animated: BearyMotion.animated(true))
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // 左边缘滑出绕过关闭钮：补报取消，设置页复位导入行（D11-2）。
        if isBeingDismissed, !didReportExit {
            didReportExit = true
            onCancel?()
        }
    }

    func showEmptyMapping(skipped: Int) {
        let hint = NSLocalizedString("settings.import.manual_empty", comment: "")
        let message = skipped > 0
            ? hint + " · " + String(format: NSLocalizedString("settings.import.skipped", comment: ""), skipped)
            : hint
        missingLabel.text = message
        missingPill.isHidden = false
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    func finishMapping(completion: (() -> Void)? = nil) {
        didReportExit = true
        dismiss(animated: BearyMotion.animated(true), completion: completion)
    }

    @objc private func confirmButtonTapped() {
        guard !didReportExit, selectionIsUsable else { return }
        onConfirm?(BearyDiaryImport.FieldMapping(
            dateField: selections[.date],
            titleField: selections[.title],
            bodyField: selections[.body],
            tagsField: selections[.tags],
            locationField: selections[.location]))
    }
}
