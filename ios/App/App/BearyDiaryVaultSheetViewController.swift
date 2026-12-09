import UIKit

// ===== 暗格隐私页（2026-12-09 暗格）=====
// 详情页 ⋯ 菜单「隐私」开的一页，两个开关上下排；编辑器不加东西。
// 放进暗格＝从时间线拿走＋Face ID 才能打开，默认照常上云；「只留在这台手机」
// 是独立开关，打开后这篇不上云；两个开关可叠加，也可单独使用；不用进暗格
// 也能只留本机。已归档日记留在云上，只改名叫暗格。
// 开关即时生效：放进暗格走服务端 archive/unarchive（乐观先改本地＋落盘，
// 失败回滚＋toast）；只留本机是纯本地标记，只写本机日文件，不发任何请求。
// 容器（详情页）接 onChanged：更新本页 entry、刷新时间线；放进暗格后容器关详情。
// 呈现走 BearySystemSheet（快照列表同款底 sheet）；部署目标 iOS 15.0、
// Swift 5.0——只用闭包回调，不用 async/await。

/// 暗格隐私页度量（裸数值一律收这里，不散落各处）。
private enum BearyDiaryVaultSheetMetrics {
    /// 开关行最小高（44pt 命中目标之上，留余量；抽屉行 52 同档）。
    static let rowMinHeight: CGFloat = 52
}

final class BearyDiaryVaultSheetViewController: UIViewController {

    /// 变化后通知容器（详情页接：更新本页 entry、刷新时间线、放进暗格后关详情）。
    var onChanged: ((Entry) -> Void)?

    private var entry: Entry
    private var archiveBusy = false

    private let scrollView = UIScrollView()
    private let contentStack = UIStackView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let cardView = UIView()
    private let cardStack = UIStackView()
    private let archiveTitleLabel = UILabel()
    private let archiveDescLabel = UILabel()
    private let archiveSwitch = UISwitch()
    private let deviceOnlyTitleLabel = UILabel()
    private let deviceOnlyDescLabel = UILabel()
    private let deviceOnlySwitch = UISwitch()
    private let noteLabel = UILabel()
    private let warningLabel = UILabel()
    private var lastMeasuredWidth: CGFloat = -1
    private var lastMeasuredSafeAreaBottom: CGFloat = -1
    private var lastWarningHidden = true

    init(entry: Entry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.surface3
        buildViews()
        buildConstraints()
        refreshWarningVisibility()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePreferredContentSize()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            lastMeasuredWidth = -1
        }
    }

    // MARK: - 视图搭建

    private func buildViews() {
        scrollView.delaysContentTouches = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = BearySpace.md
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.text = NSLocalizedString("vault.sheet.title", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink

        subtitleLabel.text = NSLocalizedString("vault.sheet.subtitle", comment: "")
        subtitleLabel.font = BearyDynamicType.secondaryFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray

        cardView.backgroundColor = BearyColors.surface1
        cardView.layer.cornerRadius = BearyCorners.single
        cardView.translatesAutoresizingMaskIntoConstraints = false
        cardStack.axis = .vertical
        cardStack.spacing = BearySpace.md
        cardStack.translatesAutoresizingMaskIntoConstraints = false

        cardStack.addArrangedSubview(makeSwitchRow(
            titleLabel: archiveTitleLabel,
            descLabel: archiveDescLabel,
            toggle: archiveSwitch,
            titleKey: "diary.archive",
            desc: String(format: NSLocalizedString("vault.move_in.desc", comment: ""), BearyAppLockSettings.biometryName),
            isOn: entry.isArchived,
            action: #selector(archiveSwitchChanged(_:))))
        cardStack.addArrangedSubview(makeSwitchRow(
            titleLabel: deviceOnlyTitleLabel,
            descLabel: deviceOnlyDescLabel,
            toggle: deviceOnlySwitch,
            titleKey: "vault.device_only",
            desc: NSLocalizedString("vault.device_only.desc", comment: ""),
            isOn: entry.isDeviceOnly,
            action: #selector(deviceOnlySwitchChanged(_:))))

        noteLabel.text = NSLocalizedString("vault.note", comment: "")
        noteLabel.font = BearyDynamicType.secondaryFont()
        noteLabel.adjustsFontForContentSizeCategory = true
        noteLabel.textColor = BearyColors.gray
        noteLabel.numberOfLines = 0

        warningLabel.text = NSLocalizedString("vault.device_only.warning", comment: "")
        warningLabel.font = BearyDynamicType.secondaryFont()
        warningLabel.adjustsFontForContentSizeCategory = true
        warningLabel.textColor = BearyColors.gray
        warningLabel.numberOfLines = 0

        view.addSubview(scrollView)
        scrollView.addSubview(contentStack)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.addArrangedSubview(subtitleLabel)
        contentStack.addArrangedSubview(cardView)
        contentStack.addArrangedSubview(noteLabel)
        contentStack.addArrangedSubview(warningLabel)
        cardView.addSubview(cardStack)
    }

    private func buildConstraints() {
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: BearySpace.lg),
            contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -BearySpace.lg),
            contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: BearySpace.lg),
            contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -BearySpace.lg),
            contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -BearySpace.lg * 2),
            cardStack.topAnchor.constraint(equalTo: cardView.topAnchor, constant: BearySpace.lg),
            cardStack.bottomAnchor.constraint(equalTo: cardView.bottomAnchor, constant: -BearySpace.lg),
            cardStack.leadingAnchor.constraint(equalTo: cardView.leadingAnchor, constant: BearySpace.lg),
            cardStack.trailingAnchor.constraint(equalTo: cardView.trailingAnchor, constant: -BearySpace.lg),
        ])
        contentStack.setCustomSpacing(BearySpace.xs, after: titleLabel)
        contentStack.setCustomSpacing(BearySpace.md, after: subtitleLabel)
    }

    /// 开关行：标题＋说明左对齐、开关右对齐；行本身可点（点行身即拨开关，
    /// 点开关本身由开关自己处理，行手势不重复触发）。
    private func makeSwitchRow(titleLabel: UILabel, descLabel: UILabel, toggle: UISwitch, titleKey: String, desc: String, isOn: Bool, action: Selector) -> UIView {
        let rowView = UIView()
        titleLabel.text = NSLocalizedString(titleKey, comment: "")
        titleLabel.font = BearyDynamicType.diaryBodyFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        descLabel.text = desc
        descLabel.font = BearyDynamicType.secondaryFont()
        descLabel.adjustsFontForContentSizeCategory = true
        descLabel.textColor = BearyColors.gray
        descLabel.numberOfLines = 0
        toggle.isOn = isOn
        toggle.addTarget(self, action: action, for: .valueChanged)
        let textStack = UIStackView(arrangedSubviews: [titleLabel, descLabel])
        textStack.axis = .vertical
        textStack.spacing = BearySpace.xs
        textStack.translatesAutoresizingMaskIntoConstraints = false
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.setContentHuggingPriority(.required, for: .horizontal)
        rowView.addSubview(textStack)
        rowView.addSubview(toggle)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor),
            textStack.topAnchor.constraint(equalTo: rowView.topAnchor),
            textStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor),
            toggle.leadingAnchor.constraint(equalTo: textStack.trailingAnchor, constant: BearySpace.md),
            toggle.trailingAnchor.constraint(equalTo: rowView.trailingAnchor),
            toggle.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
            rowView.heightAnchor.constraint(greaterThanOrEqualToConstant: BearyDiaryVaultSheetMetrics.rowMinHeight),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(switchRowTapped(_:)))
        rowView.addGestureRecognizer(tap)
        return rowView
    }

    @objc private func switchRowTapped(_ gesture: UITapGestureRecognizer) {
        guard let rowView = gesture.view else { return }
        let location = gesture.location(in: rowView)
        // 点在开关上时由开关自己处理，行手势不重复拨动。
        if let toggle = rowView.subviews.compactMap({ $0 as? UISwitch }).first,
           toggle.frame.contains(location) {
            return
        }
        guard let toggle = rowView.subviews.compactMap({ $0 as? UISwitch }).first else { return }
        toggle.setOn(!toggle.isOn, animated: true)
        toggle.sendActions(for: .valueChanged)
    }

    // MARK: - 内容高（底 sheet detent 用）

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高（快照列表同款口径）；
    /// 宽／底安全区／警告显隐变了才重算，其余布局轮次直接复用上次量到的高。
    private func updatePreferredContentSize() {
        let width = view.bounds.width > 0 ? view.bounds.width : 375
        let safeBottom = view.safeAreaInsets.bottom
        guard width != lastMeasuredWidth || safeBottom != lastMeasuredSafeAreaBottom || warningLabel.isHidden != lastWarningHidden else { return }
        let contentWidth = width - BearySpace.lg * 2
        let target = CGSize(width: contentWidth, height: UIView.layoutFittingCompressedSize.height)
        let stackSize = contentStack.systemLayoutSizeFitting(target, withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        let height = ceil(stackSize.height) + BearySpace.lg * 2 + safeBottom
        lastMeasuredWidth = width
        lastMeasuredSafeAreaBottom = safeBottom
        lastWarningHidden = warningLabel.isHidden
        let preferred = CGSize(width: width, height: height)
        if preferredContentSize != preferred {
            preferredContentSize = preferred
            BearySystemSheet.refreshDetentsIfNeeded(for: self)
        }
    }

    // MARK: - 开关

    @objc private func archiveSwitchChanged(_ sender: UISwitch) {
        setArchived(sender.isOn)
    }

    @objc private func deviceOnlySwitchChanged(_ sender: UISwitch) {
        setDeviceOnly(sender.isOn)
    }

    /// 放进／移出暗格：乐观先改本地态＋落盘，服务端回包为准，失败回滚＋toast。
    /// 未登录（游客）时服务端调用会 401，走登录提示（与时间线归档同款口径）。
    private func setArchived(_ target: Bool) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard !archiveBusy else { return }
        archiveBusy = true
        archiveSwitch.isEnabled = false
        let originalArchived = entry.archived
        let originalArchivedAt = entry.archivedAt
        entry.archived = target ? 1 : 0
        entry.archivedAt = target ? Date.nowMs : nil
        persistLocally()
        onChanged?(entry)
        // ArchiveResponse 嵌在 BearyAPI 类内（BearyAPI.ArchiveResponse），顶层文件须全限定名。
        let completion: (Result<BearyAPI.ArchiveResponse, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.archiveBusy = false
                self.archiveSwitch.isEnabled = true
                switch result {
                case .success(let resp):
                    self.entry.archived = resp.archived == true ? 1 : 0
                    self.entry.archivedAt = resp.archivedAt
                    self.persistLocally()
                    self.onChanged?(self.entry)
                case .failure(let err):
                    self.entry.archived = originalArchived
                    self.entry.archivedAt = originalArchivedAt
                    self.persistLocally()
                    self.onChanged?(self.entry)
                    self.archiveSwitch.setOn(originalArchived == 1, animated: true)
                    self.showToast(message: Self.archiveErrorMessage(for: err, target: target))
                }
            }
        }
        if target {
            BearyAPI.shared.archiveEntry(id: entryId, completion: completion)
        } else {
            BearyAPI.shared.unarchiveEntry(id: entryId, completion: completion)
        }
    }

    /// 只留在这台手机：纯本地标记，只写本机日文件，不发任何请求。
    private func setDeviceOnly(_ target: Bool) {
        entry.deviceOnly = target
        persistLocally()
        onChanged?(entry)
        refreshWarningVisibility()
    }

    private func refreshWarningVisibility() {
        warningLabel.isHidden = !entry.isDeviceOnly
    }

    /// 本地落盘：按当前账号（未登录走本地 -1 桶）写日文件；与编辑保存
    /// 的 upsertEdited 不同——后者有登录态守卫，游客写盘会被丢掉。
    private func persistLocally() {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let entryToSave = entry
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            _ = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entryToSave)
        }
    }

    /// 放进／移出暗格失败 toast 文案（时间线归档同款：未登录走登录提示，其余通用失败）。
    private static func archiveErrorMessage(for error: APIError, target: Bool) -> String {
        if case .unauthorized = error {
            return BearyRepeatedCopy.loginRequired
        }
        return NSLocalizedString(target ? "diary.archive.failed" : "diary.unarchive.failed", comment: "")
    }

    private func showToast(message: String) {
        BearyToast.show(in: view, message: message)
    }

    // MARK: - 弹出

    static func show(from presenter: UIViewController, entry: Entry, onChanged: ((Entry) -> Void)?) {
        let sheet = BearyDiaryVaultSheetViewController(entry: entry)
        sheet.onChanged = onChanged
        BearySystemSheet.present(sheet, from: presenter)
    }
}
