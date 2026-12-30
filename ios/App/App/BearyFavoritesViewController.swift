import UIKit

// ===== 收藏列表页（2026-12-10 Li 定）=====
// 整理抽屉「收藏」行的落点：列出收藏的日记（书签，纯本地 UserDefaults，
// 按收藏时间倒序），每篇点按进详情；取消收藏后该篇从列表消失。
// 视觉复用暗格页（BearyArchivedViewController）：同款顶栏（返回钮＋标题）、
// 同款 surface1 卡片行（摘要＋写于日期）、同款 BearyStateView 空态、
// 同款列宽（宽 ≥821 取 600 居中、其余全宽减 32）。不另造一套视觉。
// 数据走本地：BearyBookmarkStore.bookmarkedEntryIds 取收藏顺序，
// BearyEntrySyncStore.loadEntries(accountId:byIds:) 按 id 取回 Entry
// （失败回落 loadReadableEntries）；不发网络请求，离线也能看。
// 行上不加取消收藏按钮（取消收藏走各页 ⋯ 菜单）；不走 Face ID 门；
// 游客用 -1 桶（与本地同步桶一致）；viewWillAppear 重读＋监听收藏变更通知。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyFavoritesViewController: UIViewController {

    // MARK: - 对外 API（调用方按此接线，勿改名）

    /// 关闭钮回调；为 nil 时点按走默认 dismiss，不留无出口页（回收站同口径）。
    var onClose: (() -> Void)?
    /// 行点按开详情（容器 presentDetail，走本地 Entry，离线可用）。
    var onOpenEntry: ((Entry) -> Void)?

    // MARK: - 状态

    private var favoriteEntries: [Entry] = [] {
        didSet { batchSelect?.scheduleSourceChange() }
    }
    private var batchSelect: BearyBatchSelectController?
    private var bookmarkProjectionObservation: BearyBookmarkStore.Observation?
    private var favoriteLoadGate = BearyBookmarkProjectionLoadGate()
    private var renderedBookmarkOwner: BearyBookmarkProjection.Owner?
    /// 本地读盘失败（收藏 id 在、文件却读不出来）：显失败态＋重试，不冒充真空。
    private var favoritesLoadFailed = false
    private var rowViewsByIdentifier: [String: UIView] = [:]
    private var rowSignatures: [String: String] = [:]
    /// 行摘要内联 GIF 覆盖层（卡片同款）：按行视图登记，行移除时一并清理。
    private var rowGIFOverlays: [ObjectIdentifier: BearyInlineGIFOverlay] = [:]
    private var favoritesColWidthConstraint: NSLayoutConstraint?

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
    private let failureStateView = BearyStateView()

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildViews()
        buildConstraints()
        installBatchSelect()
        bookmarkProjectionObservation = BearyBookmarkStore.Observation { [weak self] projection in
            self?.loadFavorites(projection: projection)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        closeButton.isHidden = false
        loadFavorites()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        // 字号档/粗体字切换：摘要富文本按新档重建（签名含两档，renderList
        // 只重建签名变了的行），滚动位按比例保住；不播逐行淡入。
        guard BearyDynamicType.richTextTraitsChanged(previous: previousTraitCollection,
                                                    current: traitCollection),
              isViewLoaded else { return }
        let oldHeight = scrollView.contentSize.height
        let ratio = oldHeight > 0 ? scrollView.contentOffset.y / oldHeight : 0
        renderList(animatedRows: false)
        view.layoutIfNeeded()
        let newHeight = scrollView.contentSize.height
        guard newHeight > 0, ratio > 0 else { return }
        let minY = -scrollView.adjustedContentInset.top
        let maxY = max(minY, newHeight - scrollView.bounds.height
            + scrollView.adjustedContentInset.bottom)
        scrollView.contentOffset.y = min(max(ratio * newHeight, minY), maxY)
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
        titleLabel.text = NSLocalizedString("drawer.favorites", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        closeButton.isHidden = false
        // 返回玻璃圆（icon_back 24pt、墨色、44×44 玻璃圆；暗格页同款，
        // 资产缺失时补文字回退，不留空白热区）。
        if let backImage = BearyIconImages.image(named: "icon_back", pointSize: 24) {
            closeButton.setImage(backImage, for: .normal)
        } else {
            closeButton.setTitle(NSLocalizedString("topbar.back", comment: ""), for: .normal)
            closeButton.setTitleColor(BearyColors.ink, for: .normal)
            closeButton.titleLabel?.font = BearyDynamicType.secondaryFont()
            closeButton.titleLabel?.adjustsFontForContentSizeCategory = true
        }
        closeButton.tintColor = BearyColors.ink
        closeButton.accessibilityLabel = NSLocalizedString("topbar.back", comment: "")
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.bearyAddPressFeedback()

        listStack.axis = .vertical
        listStack.spacing = BearySpace.sm
        listStack.translatesAutoresizingMaskIntoConstraints = false

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.configure(kind: .empty, title: BearyRepeatedCopy.emptyNoSavedEntries, subtitle: nil, iconName: "icon_bookmark", actionTitle: nil, mood: .favorites, illustration: .leaf)
        emptyStateView.isHidden = true
        // 失败态照回收站现行样式：.error＋icon_cloud_off＋带刷新图标的重试钮。
        failureStateView.translatesAutoresizingMaskIntoConstraints = false
        failureStateView.configure(kind: .error, title: NSLocalizedString("local.load_failed.title", comment: ""), subtitle: NSLocalizedString("local.load_failed.subtitle", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.loadFavorites() })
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
        stateWrap.addSubview(emptyStateView)
        NSLayoutConstraint.activate([
            emptyStateView.centerXAnchor.constraint(equalTo: stateWrap.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: stateWrap),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: stateWrap.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: stateWrap.trailingAnchor, constant: -BearySpace.lg),
            emptyStateView.topAnchor.constraint(greaterThanOrEqualTo: stateWrap.topAnchor),
            emptyStateView.bottomAnchor.constraint(lessThanOrEqualTo: stateWrap.bottomAnchor),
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

    private func buildConstraints() {
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        // 列宽 = 全宽减 32（两侧各 16），宽 ≥821 时取 600 居中；值由 updateColumnWidth
        // 在 viewDidLayoutSubviews 里按 bounds 直派（必需约束，回收站／设置页同款）。
        let favoritesColWidth = contentStack.widthAnchor.constraint(equalTo: contentWrap.widthAnchor, constant: -32)
        favoritesColWidthConstraint = favoritesColWidth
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
            favoritesColWidth,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrap.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrap.trailingAnchor, constant: -16),
        ])
    }

    /// 列宽直派：仅 iPad 且宽 ≥821 取 600 居中、其余取全宽减 32（回收站同款）。
    private func updateColumnWidth() {
        guard let widthConstraint = favoritesColWidthConstraint else { return }
        let boundsWidth = view.bounds.width
        guard boundsWidth > 0 else { return }
        let constant = BearyDesktop.columnWidthConstant(boundsWidth: boundsWidth)
        if widthConstraint.constant != constant {
            widthConstraint.constant = constant
        }
    }

    // MARK: - 交互

    @objc private func closeTapped() {
        if let handler = onClose {
            handler()
        } else {
            dismiss(animated: UIAccessibility.isReduceMotionEnabled == false, completion: nil)
        }
    }

    // MARK: - 加载

    /// 读本地收藏（同步读盘，放后台队列；游客用 -1 桶，删篇后 id 取不到即略过）。
    private func loadFavorites(projection: BearyBookmarkProjection = BearyBookmarkStore.currentProjection()) {
        applyBookmarkMembership(projection)
        if let request = favoriteLoadGate.request(projection) {
            startFavoriteRead(request)
        }
    }

    /// Drop removed bookmarks synchronously using only already displayed
    /// rows; an added bookmark needs the existing background entry read.
    private func applyBookmarkMembership(_ projection: BearyBookmarkProjection) {
        let sameOwner = renderedBookmarkOwner == projection.owner
        var existing: [String: Entry] = [:]
        if sameOwner {
            for entry in favoriteEntries {
                if let id = entry.id, entry.isContentVisible { existing[id] = entry }
            }
        }
        let retained = projection.orderedEntryIds.compactMap { existing[$0] }
        let changed = !sameOwner || retained.compactMap { $0.id } != favoriteEntries.compactMap { $0.id }
        renderedBookmarkOwner = projection.owner
        let clearsFailure = favoritesLoadFailed && (projection.live.isEmpty || !sameOwner)
        if clearsFailure { favoritesLoadFailed = false }
        guard changed || clearsFailure else { return }
        favoriteEntries = retained
        renderList()
    }

    private func startFavoriteRead(_ request: BearyBookmarkProjectionLoadGate.Request) {
        let orderedIds = request.projection.orderedEntryIds
        let accountId = request.projection.owner.accountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let idSet = Set(orderedIds)
            let loaded = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: idSet)
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: idSet)
                ?? []
            var byId: [String: Entry] = [:]
            for entry in loaded {
                if let entryId = entry.id { byId[entryId] = entry }
            }
            let ordered = orderedIds.compactMap { byId[$0] }.filter { $0.isContentVisible }
            let loadFailed = byId.isEmpty
                && BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let current = BearyBookmarkStore.currentProjection()
                guard let completion = self.favoriteLoadGate.finish(request, current: current) else { return }
                if completion.accepted {
                    self.renderedBookmarkOwner = current.owner
                    self.favoriteEntries = ordered
                    self.favoritesLoadFailed = loadFailed
                    self.renderList()
                } else {
                    // A local deletion or owner change beat this response.
                    self.applyBookmarkMembership(current)
                }
                if let next = completion.next {
                    self.startFavoriteRead(next)
                }
            }
        }
    }

    private func renderList(animatedRows: Bool = true) {
        // Same-signature rows stay attached. Removing a bookmark only removes
        // its row, rather than taking down the entire list and rebuilding it.
        var desiredSignatures: [String: String] = [:]
        for entry in favoriteEntries {
            if let entryId = entry.id { desiredSignatures[entryId] = rowSignature(entry) }
        }
        let obsoleteIDs = rowViewsByIdentifier.keys.filter { id in
            desiredSignatures[id] == nil || rowSignatures[id] != desiredSignatures[id]
        }
        for id in obsoleteIDs {
            guard let rowView = rowViewsByIdentifier.removeValue(forKey: id) else { continue }
            rowGIFOverlays.removeValue(forKey: ObjectIdentifier(rowView))
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
        }
        var newRows: [UIView] = []
        var targetIndex = 0
        for entry in favoriteEntries {
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            if let reused = rowViewsByIdentifier[entryId] {
                BearyBatchOperations.invalidateRowPresentation(reused)
                if let previousIndex = listStack.arrangedSubviews.firstIndex(where: { $0 === reused }),
                   previousIndex != targetIndex {
                    listStack.removeArrangedSubview(reused)
                    listStack.insertArrangedSubview(reused, at: targetIndex)
                }
                batchSelect?.installAccessibilityEntry(on: reused, entryID: entryId)
            } else {
                guard let rowView = makeRowView(entry: entry) else { continue }
                newRows.append(rowView)
                listStack.insertArrangedSubview(rowView, at: targetIndex)
                batchSelect?.installAccessibilityEntry(on: rowView, entryID: entryId)
            }
            targetIndex += 1
        }
        rowSignatures = desiredSignatures
        let hasItems = !favoriteEntries.isEmpty
        let emptyToggled = listStack.isHidden == hasItems
        // 整页转场期新行只落终值，逐行淡入错峰不与右滑入叠播。
        if animatedRows, !newRows.isEmpty, BearyMotion.animated(true), listStack.window != nil,
           BearyMotion.isPageTransitionActive(self) == false {
            for (index, row) in newRows.enumerated() {
                row.alpha = 0
                UIView.animate(withDuration: BearyMotion.normal, delay: min(Double(index) * 0.03, 0.24), options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: { row.alpha = 1 })
            }
        }
        listStack.isHidden = !hasItems
        emptyStateView.isHidden = hasItems || favoritesLoadFailed
        failureStateView.isHidden = hasItems || favoritesLoadFailed == false
        stateWrap.isHidden = hasItems
        // 空态进出：高度让位与 StateView 淡入同钟，不瞬跳。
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
         traitCollection.preferredContentSizeCategory.rawValue,
         String(traitCollection.legibilityWeight.rawValue)].joined(separator: "\u{1}")
    }

    /// 行卡片（暗格页 makeRowView 同款结构：摘要＋写于日期；无操作钮行，
    /// 取消收藏走各页 ⋯ 菜单，不在行上放按钮）。
    private func makeRowView(entry: Entry) -> UIView? {
        guard let entryId = entry.id, !entryId.isEmpty else { return nil }
        let rowView = BearyActivateView()
        rowView.backgroundColor = .clear
        BearyPaperFace.install(in: rowView, id: entryId)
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
        summaryLabel.attributedText = BearyText.inlineAttributedText(from: favoritesSummary(entry), font: BearyDynamicType.diaryBodyFont(), color: BearyColors.ink, paragraphStyle: summaryStyle, dark: traitCollection.userInterfaceStyle == .dark, gifImageKeys: entry.images ?? [])
        let gifOverlay = BearyInlineGIFOverlay()
        gifOverlay.attach(to: summaryLabel, gifKeys: entry.images ?? [])
        rowGIFOverlays[ObjectIdentifier(rowView)] = gifOverlay

        let metaLabel = UILabel()
        metaLabel.numberOfLines = 0
        metaLabel.font = BearyDynamicType.secondaryFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.text = favoritesMetaLine(entry: entry)

        innerStack.addArrangedSubview(summaryLabel)
        innerStack.addArrangedSubview(metaLabel)
        innerStack.setCustomSpacing(BearySpace.xs, after: summaryLabel)
        rowView.addSubview(innerStack)
        NSLayoutConstraint.activate([
            innerStack.topAnchor.constraint(equalTo: rowView.topAnchor, constant: BearySpace.md),
            innerStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -BearySpace.md),
            innerStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: BearySpace.lg),
            innerStack.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -BearySpace.lg),
        ])
        rowViewsByIdentifier[entryId] = rowView
        // 行点按开详情（容器 presentDetail，走本地 Entry，离线可用）。
        let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
        rowView.addGestureRecognizer(tap)
        rowView.bearyAddRowPressFeedback()
        rowView.isAccessibilityElement = true
        rowView.accessibilityTraits = .button
        // 摘要视觉走附件渲染原文不动，读屏 label 净化记号（心情换名、动图去掉）。
        rowView.accessibilityLabel = BearyText.accessibilityPlainText(favoritesSummary(entry)) + ", " + favoritesMetaLine(entry: entry)
        rowView.accessibilityHint = NSLocalizedString("year_review.fancy.open_entry", comment: "")
        rowView.onActivate = { [weak self] in
            self?.activateFavorite(entryId: entryId) ?? false
        }
        return rowView
    }

    private func installBatchSelect() {
        var actions = BearyBatchOperations.standardActions()
        actions[2] = BearyBatchAction(key: "unbookmark",
                                      title: NSLocalizedString("timeline.foot.unbookmark", comment: ""),
                                      iconName: "icon_bookmark_fill")
        let controller = BearyBatchOperations.makeController(
            host: self, actions: actions, allowsSelectAll: true,
            entries: { [weak self] in self?.favoriteEntries ?? [] },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                return BearyBatchOperations.stackVisibleRows(
                    rowViews: self.rowViewsByIdentifier, hostView: self.view)
            },
            reload: { [weak self] in self?.loadFavorites() })
        batchSelect = controller
        controller.installEntryGesture()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if isMovingFromParent || isBeingDismissed { batchSelect?.deactivate() }
    }

    @objc private func rowTapped(_ gesture: UITapGestureRecognizer) {
        guard let rowView = gesture.view,
              let entryId = rowViewsByIdentifier.first(where: { $0.value === rowView })?.key else { return }
        _ = activateFavorite(entryId: entryId)
    }

    private func activateFavorite(entryId: String) -> Bool {
        guard batchSelect?.isActive != true else { return false }
        let current = BearyBookmarkStore.currentProjection()
        guard current.owner == renderedBookmarkOwner, current.contains(entryId),
              let entry = favoriteEntries.first(where: { $0.id == entryId }), entry.isContentVisible else { return false }
        onOpenEntry?(entry)
        return true
    }

    /// 行摘要（暗格页 archivedSummary 同款：标题优先 → 正文 → 图片数 → 无文字）。
    private func favoritesSummary(_ entry: Entry) -> String {
        let title = (entry.title ?? "").trimmed
        if !title.isEmpty { return title }
        let body = (entry.content ?? "").trimmed
        if !body.isEmpty { return body }
        if let count = entry.images?.count, count > 0 {
            return String(format: NSLocalizedString("diary.images_count", comment: ""), "\(count)")
        }
        return NSLocalizedString("diary.no_text", comment: "")
    }

    /// 行 meta：写于绝对日期（暗格页 archivedMetaLine 同款：同年 M/d、跨年带年，
    /// 按篇时区；2026-11-30 Li 定广场外一律绝对日期）。
    private func favoritesMetaLine(entry: Entry) -> String {
        guard let createdAt = entry.createdAt else {
            return String(format: NSLocalizedString("trash.meta.created", comment: ""), "—")
        }
        let date = Date(millisecondsSince1970: createdAt)
        let label = BearyLocalizedDate.slashDateString(from: date, timeZone: entry.diaryTimeZone)
        return String(format: NSLocalizedString("trash.meta.created", comment: ""), label)
    }
}
