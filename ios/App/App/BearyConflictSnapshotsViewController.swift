import UIKit

// ===== 冲突副本列表页（本地优先 P0-4）=====
// 同步冲突时输掉的本地版文字落盘在 BearySyncConflictSnapshotStore，
// 此前没有任何列表读它，用户看不到也恢复不了。本页是它的可见箱：
// 整理负一屏分组卡「冲突副本」行（有副本才显）打开，列出全部冲突副本
// （按冲突时间倒序），点行进快照预览、恢复到编辑器，行尾垃圾桶删单条。
// 视觉复用收藏页（BearyFavoritesViewController）：同款顶栏（返回钮＋标题）、
// 同款 surface1 卡片行（摘要＋时间）、同款 BearyStateView 空态、同款列宽。
// 数据全本地、不发网络：store 枚举全部副本，原篇按 id 本地取回；
// 现已暗格／上锁的篇，其副本不在此显示（保存时已排除，事后归档／上锁
// 也不从这里漏出，只隐藏不删除）；原篇已不在的副本仍显示可读可删，
// 恢复时提示原日记已不在。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

final class BearyConflictSnapshotsViewController: UIViewController {

    /// 可见分类（负一屏入口显隐与本页列表共用同一口径，防幻影行：
    /// 行显了点开却空、或有副本却没入口）。现已暗格／上锁的篇其副本
    /// 隐藏不删；原篇取不到的保留（可读可删）；本地存档读不出来时
    /// 取不到原篇的副本一并隐藏（fail-closed，不拿隐私内容冒充孤儿）。
    /// 同步读盘，调用方须在后台队列调（负一屏 reloadContent 已在主线程
    /// 扫 visibleLocalEntries，同级开销）。
    static func visibleConflicts(accountId: Int) -> (snapshots: [BearyEntrySnapshot], entriesById: [String: Entry]) {
        let all = BearySyncConflictSnapshotStore.loadAllConflictSnapshots(accountId: accountId)
        let entryIds = Set(all.compactMap { $0.entryId }.filter { !$0.isEmpty })
        let loaded = entryIds.isEmpty ? [] : (BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: entryIds)
            ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: entryIds)
            ?? [])
        var byId: [String: Entry] = [:]
        for entry in loaded {
            if let entryId = entry.id { byId[entryId] = entry }
        }
        let archiveUnreadable = byId.count < entryIds.count
            && BearyEntrySyncStore.hasUnreadableLocalArchive(accountId: accountId)
        let visible = all.filter { snapshot in
            guard let entryId = snapshot.entryId, let entry = byId[entryId] else {
                return !archiveUnreadable
            }
            return entry.isContentVisible
        }
        // 冲突副本预览（开发者模式难触发）：假副本只进内存列表与入口显隐，
        // 不落盘；删除走假 id 拦截（见 deleteTapped），恢复走原篇已不在路径。
        if BearyDevPreviewState.conflictPreview {
            var fake = BearyEntrySnapshot()
            fake.entryId = "dev-fake-conflict"
            fake.content = NSLocalizedString("devmode.trigger.conflict_fake_content", comment: "")
            fake.createdAt = Date.nowMs
            return ([fake] + visible, byId)
        }
        return (visible, byId)
    }

    // MARK: - 对外 API（调用方按此接线，勿改名）

    /// 关闭钮回调；为 nil 时点按走默认 dismiss，不留无出口页（收藏页同口径）。
    var onClose: (() -> Void)?
    /// 预览点「恢复到编辑器」且原篇还在：宿主关本页后开编辑器
    /// （presentComposerForEdit restoredSnapshot，手动保存才落盘）。
    var onRestoreConflict: ((Entry, BearyEntrySnapshot) -> Void)?

    // MARK: - 状态

    private var snapshots: [BearyEntrySnapshot] = []
    private var loading = false
    private var colWidthConstraint: NSLayoutConstraint?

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

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = BearyColors.bg
        buildViews()
        buildConstraints()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        closeButton.isHidden = false
        loadConflicts()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateColumnWidth()
    }

    // MARK: - 视图搭建

    private func buildViews() {
        scrollView.delaysContentTouches = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        contentWrap.translatesAutoresizingMaskIntoConstraints = false
        contentStack.axis = .vertical
        contentStack.spacing = 0
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        headerRow.axis = .horizontal
        headerRow.alignment = .center
        headerRow.spacing = BearySpace.sm
        titleLabel.text = NSLocalizedString("drawer.conflicts", comment: "")
        titleLabel.font = BearyDynamicType.pageTitleFont()
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = BearyColors.ink
        closeButton.isHidden = false
        // 返回玻璃圆（收藏页同款，资产缺失时补文字回退，不留空白热区）。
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
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("conflict.empty", comment: ""), subtitle: nil, iconName: "icon_history", actionTitle: nil)
        emptyStateView.isHidden = true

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
        contentStack.setCustomSpacing(BearySpace.xs, after: headerRow)
        contentStack.setCustomSpacing(BearySpace.sm, after: listStack)
    }

    private func buildConstraints() {
        closeButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 44).isActive = true
        headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        // 列宽 = 全宽减 32（两侧各 16），宽 ≥821 时取 600 居中（收藏页同款）。
        let colWidth = contentStack.widthAnchor.constraint(equalTo: contentWrap.widthAnchor, constant: -32)
        colWidthConstraint = colWidth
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
            contentStack.topAnchor.constraint(equalTo: contentWrap.topAnchor, constant: 0),
            contentStack.bottomAnchor.constraint(equalTo: contentWrap.bottomAnchor, constant: -16),
            contentStack.centerXAnchor.constraint(equalTo: contentWrap.centerXAnchor),
            colWidth,
            contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: contentWrap.leadingAnchor, constant: 16),
            contentStack.trailingAnchor.constraint(lessThanOrEqualTo: contentWrap.trailingAnchor, constant: -16),
        ])
    }

    /// 列宽直派：仅 iPad 且宽 ≥821 取 600 居中、其余取全宽减 32（收藏页同款）。
    private func updateColumnWidth() {
        guard let widthConstraint = colWidthConstraint else { return }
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

    /// 当前账号桶（游客 -1，与抽屉／收藏页同口径）。
    private var accountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 读全部冲突副本＋原篇（同步读盘，放后台队列；收藏页同款）。
    /// 现已暗格／上锁的篇，其副本隐藏不删；原篇取不到的副本保留显示。
    private func loadConflicts() {
        guard !loading else { return }
        loading = true
        let accountId = accountId
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let visible = Self.visibleConflicts(accountId: accountId).snapshots
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.loading = false
                self.snapshots = visible
                self.renderList()
            }
        }
    }

    private func renderList() {
        for rowView in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
        }
        for (index, snapshot) in snapshots.enumerated() {
            listStack.addArrangedSubview(makeRowView(snapshot: snapshot, index: index))
        }
        let hasItems = !snapshots.isEmpty
        BearyMotion.setHidden(!hasItems, on: listStack)
        emptyStateView.isHidden = hasItems
        stateWrap.isHidden = hasItems
    }

    /// 行卡片（收藏页同款结构：摘要＋时间；行尾垃圾桶删单条）。
    private func makeRowView(snapshot: BearyEntrySnapshot, index: Int) -> UIView {
        let rowView = BearyActivateView()
        rowView.backgroundColor = BearyColors.surface1
        rowView.layer.cornerRadius = BearyCorners.single
        rowView.translatesAutoresizingMaskIntoConstraints = false
        rowView.tag = index
        rowView.isAccessibilityElement = true
        rowView.accessibilityTraits = .button
        // 摘要视觉原文不动，读屏 label 净化 [mood:]/[gif:] 记号。
        rowView.accessibilityLabel = BearyText.accessibilityPlainText(conflictSummary(snapshot)) + ", " + snapshot.displayDateString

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
        // 摘要是日记正文，行距走全 App 正文统一口径（字号×1.41）。
        let summaryStyle = NSMutableParagraphStyle()
        summaryStyle.lineHeightMultiple = BearyDynamicType.bodyLineHeightMultiple
        summaryStyle.lineBreakMode = .byCharWrapping
        summaryLabel.attributedText = NSAttributedString(string: conflictSummary(snapshot), attributes: [
            .font: BearyDynamicType.diaryBodyFont(),
            .foregroundColor: BearyColors.ink,
            .paragraphStyle: summaryStyle,
        ])
        summaryLabel.isAccessibilityElement = false

        let metaLabel = UILabel()
        metaLabel.numberOfLines = 0
        metaLabel.font = BearyDynamicType.secondaryFont()
        metaLabel.adjustsFontForContentSizeCategory = true
        metaLabel.textColor = BearyColors.gray
        metaLabel.text = snapshot.displayDateString
        metaLabel.isAccessibilityElement = false

        innerStack.addArrangedSubview(summaryLabel)
        innerStack.addArrangedSubview(metaLabel)
        innerStack.setCustomSpacing(BearySpace.xs, after: summaryLabel)

        let deleteButton = UIButton(type: .custom)
        deleteButton.translatesAutoresizingMaskIntoConstraints = false
        deleteButton.setImage(BearyIconImages.image(named: "icon_trash", pointSize: 24), for: .normal)
        deleteButton.tintColor = BearyColors.gray
        deleteButton.accessibilityLabel = NSLocalizedString("conflict.delete", comment: "")
        deleteButton.tag = index
        deleteButton.addTarget(self, action: #selector(deleteTapped(_:)), for: .touchUpInside)
        deleteButton.bearyAddPressFeedback()

        rowView.addSubview(innerStack)
        rowView.addSubview(deleteButton)
        NSLayoutConstraint.activate([
            innerStack.topAnchor.constraint(equalTo: rowView.topAnchor, constant: BearySpace.md),
            innerStack.bottomAnchor.constraint(equalTo: rowView.bottomAnchor, constant: -BearySpace.md),
            innerStack.leadingAnchor.constraint(equalTo: rowView.leadingAnchor, constant: BearySpace.lg),
            innerStack.trailingAnchor.constraint(equalTo: deleteButton.leadingAnchor, constant: -BearySpace.sm),
            deleteButton.trailingAnchor.constraint(equalTo: rowView.trailingAnchor, constant: -BearySpace.sm),
            deleteButton.centerYAnchor.constraint(equalTo: rowView.centerYAnchor),
            deleteButton.widthAnchor.constraint(equalToConstant: 44),
            deleteButton.heightAnchor.constraint(equalToConstant: 44),
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(rowTapped(_:)))
        rowView.addGestureRecognizer(tap)
        rowView.bearyAddRowPressFeedback()
        rowView.onActivate = { [weak self, weak rowView] in
            guard let self = self, let rowView = rowView else { return false }
            self.openRow(rowView)
            return true
        }
        // 行元素会吞行尾删除钮，删除改挂自定义动作（暗格行同款）。
        rowView.accessibilityCustomActions = [UIAccessibilityCustomAction(
            name: NSLocalizedString("conflict.delete", comment: "")) { [weak self] _ in
            guard let self = self, index < self.snapshots.count else { return false }
            self.deleteTapped(deleteButton)
            return true
        }]
        return rowView
    }

    /// 行摘要：标题优先，否则正文首句（快照列表副行同口径，含空正文回落）。
    private func conflictSummary(_ snapshot: BearyEntrySnapshot) -> String {
        let title = (snapshot.title ?? "").trimmed
        if !title.isEmpty { return title }
        return snapshot.listSubtitle()
    }

    @objc private func rowTapped(_ gesture: UITapGestureRecognizer) {
        guard let rowView = gesture.view else { return }
        openRow(rowView)
    }

    private func openRow(_ rowView: UIView) {
        guard rowView.tag < snapshots.count else { return }
        let snapshot = snapshots[rowView.tag]
        // 点行进现有快照预览（本地副本 id 为 nil，预览页不显星标钮）；
        // 恢复时原篇还在才交宿主开编辑器，已不在则关预览 toast 说明。
        // 当前版只在原篇可读（未暗格／未上锁）时冻结传入对比；
        // 拿不到就只显快照原文，不把锁内文字带进预览。
        let currentEntry = (snapshot.entryId ?? "").isEmpty ? nil
            : (BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [snapshot.entryId ?? ""])
                ?? BearyEntrySyncStore.loadReadableEntries(accountId: accountId, byIds: [snapshot.entryId ?? ""]))?.first
        let readableCurrent = (currentEntry?.isContentVisible == true) ? currentEntry : nil
        BearySnapshotPreviewViewController.show(
            from: self,
            entryId: snapshot.entryId ?? "",
            snapshot: snapshot,
            currentTitle: readableCurrent?.title,
            currentContent: readableCurrent?.content,
            onStarChanged: nil,
            onRestoreToEditor: { [weak self] snapshot in
                guard let self = self else { return }
                // 恢复时复查原篇现态（列表打开后原篇可能已暗格／上锁／删除，
                // 不拿加载时的旧分类放行；Muse 核对 P0-4）。
                let entryId = snapshot.entryId ?? ""
                let fresh = entryId.isEmpty ? nil
                    : (BearyEntrySyncStore.loadEntries(accountId: self.accountId, byIds: [entryId])
                        ?? BearyEntrySyncStore.loadReadableEntries(accountId: self.accountId, byIds: [entryId]))?.first
                if let entry = fresh, entry.isContentVisible {
                    self.onRestoreConflict?(entry, snapshot)
                } else {
                    self.loadConflicts()
                    self.presentedViewController?.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                        guard let self = self else { return }
                        BearyToast.show(in: self.view, message: NSLocalizedString("conflict.entry_gone", comment: ""))
                    }
                }
            }
        )
    }

    @objc private func deleteTapped(_ sender: UIButton) {
        guard sender.tag < snapshots.count else { return }
        let snapshot = snapshots[sender.tag]
        BearyConfirmSheet.show(from: self,
                               title: NSLocalizedString("conflict.delete_title", comment: ""),
                               message: NSLocalizedString("conflict.delete_message", comment: ""),
                               actions: [
                                BearyConfirmSheet.Action(title: NSLocalizedString("conflict.delete", comment: ""), style: .destructive) { [weak self] in
                                    guard let self = self else { return }
                                    // 假冲突副本删除只关预览，不碰真实副本库。
                                    if snapshot.entryId == "dev-fake-conflict" {
                                        BearyDevPreviewState.conflictPreview = false
                                        self.loadConflicts()
                                        return
                                    }
                                    guard BearySyncConflictSnapshotStore.deleteConflictSnapshot(accountId: self.accountId, snapshot: snapshot) else {
                                        BearyToast.show(in: self.view, message: NSLocalizedString("common.operation_failed_retry", comment: ""))
                                        return
                                    }
                                    self.loadConflicts()
                                },
                                BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel),
                               ])
    }
}
