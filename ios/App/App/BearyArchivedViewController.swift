import UIKit

// ===== 暗格列表页（2026-12-09 暗格；原已归档列表改名）=====
// 整理抽屉「暗格」行的落点：列出暗格里的日记，每篇可移出暗格、回到时间线。
// 视觉复用回收站页（BearyTrashViewController）：同款顶栏（返回钮＋标题）、
// 同款 surface1 卡片行（摘要＋写于日期＋描边操作钮）、同款 BearyStateView 空态、
// 同款列宽（宽 ≥821 取 600 居中、其余全宽减 32）。不另造一套视觉。
// 数据走本地：BearyEntrySyncStore.loadAllEntries（全量同步已把 archived 字段
// 整行 upsert 下来，iPhone 归档后 iPad 同步后这里同样列出）；不发网络请求，
// 离线也能看。移出暗格经本地原行比对及回读，成功后移除。
// 进页先过 Face ID 门（容器 presentArchived 里验，见 BearyChromePostRegistration）；
// 行点按开详情（容器 presentDetail，走本地 Entry，离线可用）；切后台即关，
// 回来须重新验证才进（详情页暗格篇同款重锁）。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyArchivedViewController: UIViewController {

    // MARK: - 对外 API（调用方按此接线，勿改名）

    /// 关闭钮回调；为 nil 时点按走默认 dismiss，不留无出口页（回收站同口径）。
    var onClose: (() -> Void)?
    /// 取消归档成功后通知容器（容器应刷新时间线，让该篇重新出现；与回收站
    /// onRestored → refreshAfterDetailChange 同口径）。
    var onUnarchived: ((Entry) -> Void)?
    /// 行点按开详情（容器 presentDetail，走本地 Entry，离线可用）；
    /// 列表打开已由容器 presentArchived 的 Face ID 门控住，行点按不再二次验证。
    var onOpenEntry: ((Entry) -> Void)?

    // MARK: - 状态

    var vaultScope: BearyDiaryVaultGate.Grant?
    private var page: BearyDiaryLock.MutationPage?
    private var archivedEntries: [Entry] = [] {
        didSet { batchSelect?.scheduleSourceChange() }
    }
    private var batchSelect: BearyBatchSelectController?
    private var archivedLoading = false
    private var vaultEmptyReadConfirmed = false
    /// 本地读盘失败（文件在却读不出来）：显失败态＋重试，不冒充真空。
    private var archivedLoadFailed = false
    private var unarchiveBusyIds: Set<String> = []
    private var unarchiveButtons: [(button: UIButton, entry: Entry)] = []
    private var rowViewsByIdentifier: [String: UIView] = [:]
    private var renderedPublication: Int?
    private var rowSignatures: [String: String] = [:]
    /// 行摘要内联 GIF 覆盖层（卡片同款）：按行视图登记，行移除时一并清理。
    private var rowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    private var archivedColWidthConstraint: NSLayoutConstraint?

    // MARK: - 视图

    private let scrollView = UIScrollView()
    private let contentWrap = UIView()
    private let contentStack = UIStackView()
    private let headerRow = UIStackView()
    private let titleLabel = UILabel()
    private let closeButton = BearyGlassButton.navCircle(type: .custom)
    private let listStack = UIStackView()
    private let stateWrap = UIView()
    private let emptyStateView = BearyStateView()
    private let emptyStateStack = UIStackView()
    private let vaultArtSlot = UIView()
    private let vaultArtImage = UIImageView()
    private let failureStateView = BearyStateView()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildViews()
        buildConstraints()
        installBatchSelect()
        // 暗格重锁（2026-12-09 暗格）：暗格列表切后台即关，回来须重新
        // 走 Face ID 门；Face ID 提示出现在 present 之前，此时列表页尚未建，
        // 不会误触发。
        NotificationCenter.default.addObserver(self, selector: #selector(handleVaultWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
    }

    /// 暗格列表切后台即关（回来重新验证才进暗格）。
    @objc private func handleVaultWillResignActive() {
        closeTapped()
    }

    private func retireLoad() {
        page?.invalidate()
        page = nil
        unarchiveBusyIds.removeAll()
        archivedLoading = false
        vaultEmptyReadConfirmed = false
        setVaultIllustration(nil)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        renderedPublication = nil
        retireLoad()
    }

    deinit {
        page?.invalidate()
        vaultScope?.invalidate()
        NotificationCenter.default.removeObserver(self, name: UIApplication.willResignActiveNotification, object: nil)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        closeButton.isHidden = false
        loadArchived()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnWidth()
        for overlay in rowGIFOverlays.values { overlay.update() }
    }

    // MARK: - 视图搭建

    private func buildViews() {
        scrollView.delaysContentTouches = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = BearySpace.sm
        titleLabel.text = NSLocalizedString("drawer.archived", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        closeButton.isHidden = false
        // 返回玻璃圆（icon_back 24pt、墨色、44×44 玻璃圆；回收站同款，
        // 资产缺失时补文字回退，不留空白热区）。
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            closeButton.setImage(backImage, for: .normal)
        } else {
            closeButton.setTitle(NSLocalizedString("topbar.back", comment: ""), for: .normal)
            closeButton.setTitleColor(BearyColors.ink, for: .normal)
            // 文字回退落在 44 玻璃圆内（固定高容器）：cappedFont 封顶 20
            // 防行高撑破圆，再缩字适配圆宽（下限 0.8）；图标路径不受影响。
            closeButton.titleLabel?.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 15)) // beary-lint: allow
            closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
            closeButton.titleLabel?.adjustsFontSizeToFitWidth = true
            closeButton.titleLabel?.minimumScaleFactor = 0.8
        }
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()

        listStack.axis = .vertical
        listStack.spacing = BearySpace.sm
        listStack.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        configureVaultEmptyState(hasIllustration: false)
        buildVaultIllustrationSlot()
        emptyStateView.isHidden = true
        // 失败态照回收站现行样式：.error＋icon_cloud_off＋带刷新图标的重试钮。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("local.load_failed.title", comment: ""), subtitle: NSLocalizedString("local.load_failed.subtitle", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.loadArchived() })
        failureStateView.isHidden = true

        view.addSubview(scrollView)
        scrollView.addSubview(contentWrap)
        contentWrap.addSubview(contentStack)
        let headerSpacer = UIView()
        headerSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerRow.addArrangedSubview(closeButton)
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(headerSpacer)
        contentStack.addArrangedSubview(headerRow)
        contentStack.addArrangedSubview(listStack)
        // 空／失败态进滚动栈（与时间线同口径）：wrap 撑满视口剩余高
        //（视口高－顶留 8－头行 44－间距－底留 16），中心坐 wrap
        // 上三分之一，下拉回弹与头行同拍；不再覆盖层贴屏。
        stateWrap.translatesAutoresizingMaskIntoConstraints = false
        stateWrap.isHidden = true
        contentStack.addArrangedSubview(stateWrap)
        let stateWrapHeight = stateWrap.heightAnchor.constraint(
            equalTo: scrollView.frameLayoutGuide.heightAnchor, constant: -76)
        stateWrapHeight.priority = UILayoutPriority(999)
        stateWrapHeight.isActive = true
        stateWrap.addSubview(emptyStateStack)
        NSLayoutConstraint.activate([
            emptyStateStack.centerXAnchor.constraint(equalTo: stateWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateStack, in: stateWrap),
            emptyStateStack.leadingAnchor.constraint(greaterThanOrEqualTo: stateWrap.leadingAnchor, constant: BearySpace.lg),
            emptyStateStack.trailingAnchor.constraint(lessThanOrEqualTo: stateWrap.trailingAnchor, constant: -BearySpace.lg),
            emptyStateStack.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor),
            emptyStateStack.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor),
        ])
        stateWrap.addSubview(failureStateView)
        NSLayoutConstraint.activate([
            failureStateView.centerXAnchor.constraint(equalTo: stateWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: failureStateView, in: stateWrap),
            failureStateView.leadingAnchor.constraint(greaterThanOrEqualTo: stateWrap.leadingAnchor, constant: BearySpace.lg),
            failureStateView.trailingAnchor.constraint(lessThanOrEqualTo: stateWrap.trailingAnchor, constant: -BearySpace.lg),
            failureStateView.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor),
            failureStateView.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor),
        ])
        contentStack.setCustomSpacing(BearySpace.xs, after: headerRow)
        contentStack.setCustomSpacing(BearySpace.sm, after: listStack)
    }

    // A local decorative slot around the existing state view, not a second state
    // renderer. Keep the original 56pt slot and title spacing; the approved
    // 72pt art extends 8pt above/below it without moving the title.
    private func buildVaultIllustrationSlot() {
        emptyStateStack.axis = .vertical
        emptyStateStack.alignment = .fill
        emptyStateStack.spacing = BearySpace.lg
        emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
        vaultArtSlot.isHidden = true
        vaultArtSlot.isUserInteractionEnabled = false
        vaultArtSlot.isAccessibilityElement = false
        vaultArtSlot.accessibilityElementsHidden = true
        vaultArtImage.translatesAutoresizingMaskIntoConstraints = false
        vaultArtImage.contentMode = .scaleAspectFit
        vaultArtImage.isUserInteractionEnabled = false
        vaultArtImage.isAccessibilityElement = false
        vaultArtImage.accessibilityElementsHidden = true
        emptyStateStack.addArrangedSubview(vaultArtSlot)
        emptyStateStack.addArrangedSubview(emptyStateView)
        vaultArtSlot.addSubview(vaultArtImage)
        let slotHeight = vaultArtSlot.heightAnchor.constraint(equalToConstant: 56)
        slotHeight.priority = UILayoutPriority(999)
        NSLayoutConstraint.activate([
            slotHeight,
            vaultArtSlot.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            vaultArtImage.centerXAnchor.constraint(equalTo: vaultArtSlot.centerXAnchor),
            vaultArtImage.centerYAnchor.constraint(equalTo: vaultArtSlot.centerYAnchor),
            vaultArtImage.widthAnchor.constraint(equalToConstant: 72),
            vaultArtImage.heightAnchor.constraint(equalToConstant: 72),
        ])
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitDisplayScale.self]) {
            (controller: BearyArchivedViewController, _: UITraitCollection) in
            controller.refreshVaultIllustration()
        }
    }

    private func configureVaultEmptyState(hasIllustration: Bool) {
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("archived.empty.title", comment: ""),
                                 subtitle: nil, iconName: hasIllustration ? nil : "icon_archive",
                                 actionTitle: nil, mood: .vault)
    }

    private func setVaultIllustration(_ image: UIImage?) {
        // Clear the asset immediately (no fade or stale image on retirement).
        let hasIllustration = image != nil
        let changesSlot = vaultArtSlot.isHidden == hasIllustration
        vaultArtImage.image = image
        guard changesSlot else { return }
        UIView.performWithoutAnimation {
            vaultArtSlot.isHidden = !hasIllustration
            configureVaultEmptyState(hasIllustration: hasIllustration)
        }
    }

    private func refreshVaultIllustration() {
        guard vaultEmptyReadConfirmed, !archivedLoading, !archivedLoadFailed,
              archivedEntries.isEmpty, vaultScope?.live == true,
              page?.snapshotCurrent == true else {
            setVaultIllustration(nil)
            return
        }
        setVaultIllustration(UIImage(named: "beary_art_vault", in: .main,
                                      compatibleWith: traitCollection)?.withRenderingMode(.alwaysOriginal))
    }

    private func buildConstraints() {
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        // 列宽 = 全宽减 32（两侧各 16），宽 ≥821 时取 600 居中；值由 updateColumnWidth
        // 在 viewDidLayoutSubviews 里按 bounds 直派（必需约束，回收站／设置页同款）。
        let archivedColWidth = contentStack.widthAnchor.constraint(equalTo: contentWrap.widthAnchor, constant: -32)
        archivedColWidthConstraint = archivedColWidth
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            contentWrap.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            contentWrap.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            contentWrap.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
            contentWrap.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
            contentWrap.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
            // 顶留 8 与共用顶栏同口径（60 栏高、44 圆居中）：返回玻璃圆按下扩张约 8pt，
            // 贴 scrollView 顶边会被其 clipsToBounds 裁平（2026-12-16 Li 真机回收站实证）。
            contentStack.topAnchor.constraint(equalTo: contentWrap.topAnchor, constant: 8), // beary-lint: allow（顶栏 60/44 居中余量）
            contentStack.bottomAnchor.constraint(equalTo: contentWrap.bottomAnchor, constant: -16),
            contentStack.centerXAnchor.constraint(equalTo: contentWrap.centerXAnchor),
            archivedColWidth,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrap.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrap.trailingAnchor, constant: -16),
        ])
    }

    /// 列宽直派：仅 iPad 且宽 ≥821 取 600 居中、其余取全宽减 32（回收站同款）。
    private func updateColumnWidth() {
        guard let widthConstraint = archivedColWidthConstraint else { return }
        let boundsWidth = view.bounds.width
        guard boundsWidth > 0 else { return }
        let constant = BearyDesktop.columnWidthConstant(boundsWidth: boundsWidth)
        if widthConstraint.constant != constant {
            widthConstraint.constant = constant
        }
    }

    // MARK: - 交互

    @objc private func closeTapped() {
        vaultScope?.invalidate()
        retireLoad()
        if let handler = onClose {
            handler()
        } else {
            dismiss(animated: UIAccessibility.isReduceMotionEnabled == false, completion: nil)
        }
    }

    // MARK: - 加载

    /// 读本地全量归档（同步读盘，放后台队列；会话过期未登录时即空列表，
    /// 从未登录过的游客读本地 −1 桶，审计 B4，与收藏/草稿同口径）。
    private func loadArchived() {
        guard !archivedLoading, unarchiveBusyIds.isEmpty else { return }
        retireLoad()
        guard let source = vaultScope?.openPage() else {
            archivedEntries = []
            archivedLoadFailed = true
            renderList()
            return
        }
        page = source
        let accountId = source.owner.accountId
        archivedLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Preserve the existing recoverable display path. Release the full
            // diary array before any strict proof or main-queue handoff.
            let (archived, loadFailed, hadReadableArchive): ([Entry], Bool, Bool) = {
                let loaded = BearyEntrySyncStore.loadAllEntries(accountId: accountId)
                    ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId)
                let failed = loaded == nil
                    && BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId, includeMissingMarker: true)
                return ((loaded ?? []).filter { $0.isArchived }, failed, loaded != nil)
            }()
            // Only an apparent empty display needs additional evidence.
            // Recoverable/fallback reads cannot authorize an empty-state illustration.
            let emptyReadConfirmed: Bool
            if loadFailed || !archived.isEmpty {
                emptyReadConfirmed = false
            } else if hadReadableArchive {
                if let strict = BearyEntrySyncStore.loadAllEntries(accountId: accountId, requireComplete: true) {
                    emptyReadConfirmed = !strict.contains(where: { $0.isArchived })
                } else {
                    emptyReadConfirmed = false
                }
            } else {
                emptyReadConfirmed = Self.hasVerifiedNoArchive(accountId: accountId)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.page === source else { return }
                let valid = source.snapshotCurrent
                self.archivedLoading = false
                self.archivedEntries = valid ? archived : []
                self.archivedLoadFailed = !valid || loadFailed
                self.vaultEmptyReadConfirmed = valid && emptyReadConfirmed
                self.renderList()
            }
        }
    }

    /// A missing marker is not sufficient proof of a new, empty local library.
    /// Require successful directory enumeration and reject any other archive
    /// artifacts (including staging, backup, state, or legacy account buckets).
    /// This is decorative-state evidence only; display fallback is unchanged.
    nonisolated private static func hasVerifiedNoArchive(accountId: Int) -> Bool {
        guard let live = BearyEntrySyncStore.accountDir(accountId: accountId),
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: live.deletingLastPathComponent().path) else { return false }
        let prefix = BearyEntrySyncStore.directoryPrefix + "_"
        let related = names.filter { $0.hasPrefix(prefix) }
        guard related.allSatisfy({ $0 == live.lastPathComponent }) else { return false }
        guard related.contains(live.lastPathComponent) else { return true }
        guard let files = try? FileManager.default.contentsOfDirectory(atPath: live.path) else { return false }
        return files.isEmpty
    }

    private func renderList() {
        // 行复用：签名未变的行原样保留，只新建/错峰新行；重复
        // render 不再整列重播错峰。复用行保留其移出按钮登记。
        let oldRows = rowViewsByIdentifier
        let oldOverlays = rowGIFOverlays
        let oldButtons = unarchiveButtons
        // Never transfer an old button or VoiceOver action to a new
        // publication, even when the row summary still looks identical.
        let previousSignatures = renderedPublication == page?.publication ? rowSignatures : [:]
        renderedPublication = page?.publication
        var newSignatures: [String: String] = [:]
        for entry in archivedEntries {
            if let entryId = entry.id { newSignatures[entryId] = rowSignature(entry) }
        }
        for rowView in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
        }
        rowViewsByIdentifier.removeAll()
        rowGIFOverlays.removeAll()
        unarchiveButtons.removeAll()
        rowSignatures = newSignatures
        var newRows: [UIView] = []
        for entry in archivedEntries {
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            if let reused = oldRows[entryId], previousSignatures[entryId] == newSignatures[entryId] {
                BearyBatchOperations.invalidateRowPresentation(reused)
                reused.alpha = 1
                reused.isHidden = false
                rowViewsByIdentifier[entryId] = reused
                if let overlay = oldOverlays[ObjectIdentifier(reused)] {
                    rowGIFOverlays[ObjectIdentifier(reused)] = overlay
                }
                unarchiveButtons.append(contentsOf: oldButtons.filter { $0.entry.id == entryId })
                listStack.addArrangedSubview(reused)
                batchSelect?.installAccessibilityEntry(on: reused, entryID: entryId)
                continue
            }
            guard let rowView = makeRowView(entry: entry) else { continue }
            newRows.append(rowView)
            listStack.addArrangedSubview(rowView)
            batchSelect?.installAccessibilityEntry(on: rowView, entryID: entryId)
        }
        let hasItems = !archivedEntries.isEmpty
        let emptyToggled = listStack.isHidden == hasItems
        // 整页转场期新行只落终值，逐行淡入错峰不与右滑入叠播。
        if !newRows.isEmpty, BearyMotion.animated(true), listStack.window != nil,
           BearyMotion.isPageTransitionActive(self) == false {
            for (index, row) in newRows.enumerated() {
                row.alpha = 0
                UIView.animate(withDuration: BearyMotion.normal, delay: min(Double(index) * 0.03, 0.24), options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: { row.alpha = 1 })
            }
        }
        listStack.isHidden = !hasItems
        refreshVaultIllustration()
        emptyStateView.isHidden = hasItems || archivedLoadFailed
        failureStateView.isHidden = hasItems || archivedLoadFailed == false
        stateWrap.isHidden = hasItems
        if BearyMotion.isPageTransitionActive(self) {
            // 转场期空/失败态自带淡入一并落终值，只留整页滑入一层。
            for stateView in [emptyStateView, failureStateView] where stateView.isHidden == false {
                stateView.layer.removeAllAnimations()
                stateView.alpha = 1
            }
        } else if emptyToggled, BearyMotion.animated(true), contentStack.window != nil {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: { self.contentStack.layoutIfNeeded() })
        }
    }

    private func rowSignature(_ entry: Entry) -> String {
        [entry.title ?? "", entry.content ?? "", String(entry.createdAt ?? 0),
         entry.tzName ?? "", (entry.images ?? []).joined(separator: ","),
         String(traitCollection.userInterfaceStyle.rawValue),
         traitCollection.preferredContentSizeCategory.rawValue].joined(separator: "\u{1}")
    }

    /// 行卡片（回收站 makeRowView 同款结构：摘要＋写于日期＋操作钮行）。
    private func makeRowView(entry: Entry) -> UIView? {
        guard let entryId = entry.id, !entryId.isEmpty else { return nil }
        let rowView = BearyArchivedRowView()
        rowView.backgroundColor = .clear
        BearyPaperFace.install(in: rowView, id: entryId)
        rowView.layer.borderWidth = 0
        rowView.layer.cornerRadius = BearyCorners.single
        rowView.translatesAutoresizingMaskIntoConstraints = false

        let innerStack = UIStackView()
        innerStack.axis = .vertical
        innerStack.spacing = 0
        innerStack.translatesAutoresizingMaskIntoConstraints = false

        let summaryLabel = UILabel()
        summaryLabel.numberOfLines = 2
        summaryLabel.font = BearyDynamicType.diaryBodyFont()
        summaryLabel.adjustsFontForContentSizeCategory = true
        summaryLabel.textColor = BearyColors.ink
        summaryLabel.lineBreakMode = .byCharWrapping
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        summaryStyle.lineBreakMode = .byCharWrapping
        summaryLabel.attributedText = BearyText.inlineAttributedText(from: archivedSummary(entry), font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: summaryStyle, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images ?? [])
        let gifOverlay = BearyInlineGIFOverlay()
        gifOverlay.attach(to: summaryLabel, gifKeys: entry.images ?? [])
        rowGIFOverlays[ObjectIdentifier(rowView)] = gifOverlay

        let metaLabel = UILabel()
        metaLabel.numberOfLines = 0
        metaLabel.font = BearyDynamicType.secondaryFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.text = archivedMetaLine(entry: entry)

        let buttonsRow = UIStackView()
        buttonsRow.axis = .horizontal
        buttonsRow.alignment = .center
        buttonsRow.spacing = BearySpace.sm

        let unarchiveButton = UIButton(type: .custom)
        unarchiveButton.setTitle(NSLocalizedString("diary.unarchive", comment: ""), for: .normal)
        unarchiveButton.setTitleColor(BearyColors.ink, for: .normal)
        if let archiveImage = BearyIconImages.image(named: "icon_vault_move_out_21", pointSize: 21) {
            unarchiveButton.setImage(archiveImage, for: .normal)
        }
        unarchiveButton.imageView?.contentMode = .scaleAspectFit
        unarchiveButton.tintColor = BearyColors.ink
        unarchiveButton.titleEdgeInsets = UIEdgeInsets(top: 0, left: BearySpace.xs, bottom: 0, right: 0)
        unarchiveButton.titleLabel?.font = BearyDynamicType.secondaryFont()
        unarchiveButton.titleLabel?.adjustsFontForContentSizeCategory = true
        unarchiveButton.layer.borderWidth = 0
        unarchiveButton.layer.cornerRadius = BearyCorners.single
        unarchiveButton.backgroundColor = BearyColors.surface2
        unarchiveButton.contentEdgeInsets = UIEdgeInsets(top: BearySpace.xs, left: BearySpace.lg, bottom: BearySpace.xs, right: BearySpace.lg)
        unarchiveButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        unarchiveButton.addTarget(self, action: #selector(unarchiveTapped(_:)), for: .touchUpInside)
        unarchiveButton.accessibilityLabel = NSLocalizedString("diary.unarchive", comment: "") + ", " + archivedRowTitle(entry: entry)
        unarchiveButton.bearyAddPressFeedback()

        let spacerView = UIView()
        spacerView.setContentHuggingPriority(.defaultLow, for: .horizontal)

        buttonsRow.addArrangedSubview(unarchiveButton)
        buttonsRow.addArrangedSubview(spacerView)
        innerStack.addArrangedSubview(summaryLabel)
        innerStack.addArrangedSubview(metaLabel)
        innerStack.addArrangedSubview(buttonsRow)
        innerStack.setCustomSpacing(BearySpace.xs, after: summaryLabel)
        innerStack.setCustomSpacing(BearySpace.sm, after: metaLabel)
        rowView.addSubview(innerStack)
        NSLayoutConstraint.activate([
            innerStack.topAnchor.constraint(equalTo: rowView.topAnchor, constant: BearySpace.md),
            innerStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -BearySpace.md),
            innerStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: BearySpace.lg),
            innerStack.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -BearySpace.lg),
        ])
        unarchiveButtons.append((button: unarchiveButton, entry: entry))
        rowViewsByIdentifier[entryId] = rowView
        // 行点按开详情（2026-12-09 暗格）：容器 presentDetail，走本地 Entry；
        // 点在「移出暗格」钮上时由按钮自己处理，行手势不重复开详情。
        let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
        rowView.addGestureRecognizer(tap)
        rowView.bearyAddRowPressFeedback()
        // 读屏整行一停：双击开详情（accessibilityActivate），移出暗格走自定义操作；
        // 行内摘要／meta／按钮不再单独停靠，标签带篇名＋日期。
        rowView.isAccessibilityElement = true
        rowView.accessibilityTraits = .button
        rowView.accessibilityLabel = archivedRowTitle(entry: entry) + ", " + archivedMetaLine(entry: entry)
        rowView.onActivate = { [weak self] in
            self?.onOpenEntry?(entry)
        }
        rowView.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: NSLocalizedString("diary.unarchive", comment: "")) { [weak self] _ in
                guard let self = self else { return false }
                self.unarchiveTapped(unarchiveButton)
                return true
            },
        ]
        return rowView
    }

    func installBatchSelect() {
        var actions = BearyBatchOperations.standardActions()
        actions[4] = BearyBatchAction(key: "unvault",
                                      title: NSLocalizedString("batch.unvault", comment: ""),
                                      iconName: "icon_vault_move_out_24")
        let controller = BearyBatchOperations.makeController(
            host: self, actions: actions, allowsSelectAll: true,
            entries: { [weak self] in self?.archivedEntries ?? [] },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                return BearyBatchOperations.stackVisibleRows(
                    rowViews: self.rowViewsByIdentifier, hostView: self.view)
            },
            reload: { [weak self] in self?.loadArchived() })
        batchSelect = controller
        controller.installEntryGesture()
    }

    @objc private func rowTapped(_ gesture: UITapGestureRecognizer) {
        if batchSelect?.isActive == true { return }
        guard let rowView = gesture.view,
              let entryId = rowViewsByIdentifier.first(where: { $0.value === rowView })?.key,
              let entry = archivedEntries.first(where: { $0.id == entryId }) else { return }
        let location = gesture.location(in: rowView)
        if let button = unarchiveButtons.first(where: { $0.entry.id == entryId })?.button {
            let buttonFrame = button.convert(button.bounds, to: rowView)
            if buttonFrame.contains(location) { return }
        }
        onOpenEntry?(entry)
    }

    /// 行摘要（回收站 trashSummary 同款：标题优先 → 正文 → 图片数 → 无文字）。
    private func archivedSummary(_ entry: Entry) -> String {
        let title = (entry.title ?? "").trimmed
        if !title.isEmpty { return title }
        let body = (entry.content ?? "").trimmed
        if !body.isEmpty { return body }
        if let count = entry.images?.count, count > 0 {
            return String(format: NSLocalizedString("diary.images_count", comment: ""), "\(count)")
        }
        return NSLocalizedString("diary.no_text", comment: "")
    }

    /// 行 meta：写于绝对日期（回收站 createdLabel 同款：同年 M/d、跨年带年，
    /// 按篇时区；2026-11-30 Li 定广场外一律绝对日期）。
    private func archivedMetaLine(entry: Entry) -> String {
        guard let createdAt = entry.createdAt else {
            return String(format: NSLocalizedString("trash.meta.created", comment: ""), "—")
        }
        let date = Date(millisecondsSince1970: createdAt)
        let label = BearyLocalizedDate.slashDateString(from: date, timeZone: entry.diaryTimeZone)
        return String(format: NSLocalizedString("trash.meta.created", comment: ""), label)
    }

    /// 读屏行标识：标题 → 净化后正文前 20 字 → 这篇日记（回收站同款命名顺序，
    /// 按钮文案本身不进读屏标识，取消归档动作由按钮角色读出）。
    private func archivedRowTitle(entry: Entry) -> String {
        // 本函数只进读屏 label：记号先净化（心情换名、动图去掉），
        // 正文截 20 字前先净化，截断口不留半个记号。
        let title = BearyText.accessibilityPlainText((entry.title ?? "").replacingOccurrences(of: "\n", with: " ")).trimmedWhitespace
        if !title.isEmpty { return title }
        let body = BearyText.accessibilityPlainText(String((entry.content ?? "").prefix(80)).replacingOccurrences(of: "\n", with: " ")).trimmedWhitespace
        if body.isEmpty { return NSLocalizedString("trash.recheck.this_entry", comment: "") }
        return String(body.prefix(20))
    }

    // MARK: - 取消归档

    @objc private func unarchiveTapped(_ sender: UIButton) {
        guard let entry = unarchiveButtons.first(where: { $0.button === sender })?.entry,
              let entryId = entry.id, !entryId.isEmpty else { return }
        guard !archivedLoading, unarchiveBusyIds.isEmpty, batchSelect?.isActive != true,
              let source = page, renderedPublication == source.publication else { return }
        unarchiveBusyIds.insert(entryId)
        source.unarchive(entry) { [weak self] saved in
            guard let self = self, self.page === source else { return }
            self.unarchiveBusyIds.remove(entryId)
            if let saved = saved {
                self.archivedEntries.removeAll { $0.id == entryId }
                self.removeRow(entryId: entryId)
                BearyEntrySync.shared.kickForCurrentUser(force: true)
                BearyLocalNotifications.shared.refreshAll(force: true)
                BearyWidgetSnapshotWriter.refresh()
                self.onUnarchived?(saved)
            } else {
                self.showToast(message: NSLocalizedString("diary.unarchive.failed", comment: ""))
            }
            if self.page === source { self.loadArchived() }
        }
    }

    private func removeRow(entryId: String) {
        unarchiveButtons.removeAll { $0.entry.id == entryId }
        rowSignatures.removeValue(forKey: entryId)
        let hasItems = !archivedEntries.isEmpty
        // 空态/列表显隐落定：最后一行淡出完成后再上空态，旧写法
        // listStack 瞬藏把淡出行一并藏掉、空态硬上重叠。
        let settleEmptyState = { [weak self] in
            guard let self = self, self.archivedEntries.isEmpty == !hasItems else { return }
            self.listStack.isHidden = !hasItems
            self.emptyStateView.isHidden = hasItems || self.archivedLoadFailed
            self.failureStateView.isHidden = hasItems || self.archivedLoadFailed == false
            self.stateWrap.isHidden = hasItems
            if BearyMotion.animated(true), self.contentStack.window != nil {
                UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                               options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                               animations: { self.contentStack.layoutIfNeeded() })
            }
        }
        if let rowView = rowViewsByIdentifier[entryId] {
            rowGIFOverlays.removeValue(forKey: ObjectIdentifier(rowView))
            rowViewsByIdentifier.removeValue(forKey: entryId)
            if BearyMotion.animated(true), rowView.window != nil {
                rowView.isUserInteractionEnabled = false
                UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
                    rowView.alpha = 0
                    rowView.isHidden = true
                    self.listStack.layoutIfNeeded()
                }, completion: { _ in
                    self.listStack.removeArrangedSubview(rowView)
                    rowView.removeFromSuperview()
                    settleEmptyState()
                })
                return
            }
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
        }
        settleEmptyState()
    }

    private func showToast(message: String) {
        BearyToast.show(in: view, message: message)
    }
}

/// 暗格行读屏激活：普通 UIView 双击不触发手势，子类把 accessibilityActivate
/// 转成开详情回调（视觉与手势路径不变）。
private final class BearyArchivedRowView: UIView {
    var onActivate: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        guard let onActivate = onActivate else { return false }
        onActivate()
        return true
    }
}
