import UIKit

// ===== 本内日记列表（2026-12-06 Li 定，本地优先改造）=====
// 日记本行点按进来：只展示本地已落盘的日记（完整快照优先，
// 不完整时退回可读日并集），不走网络、不分页。卡片复用标签页同款
// BearyDiaryCardCell（首页模式）；行点按／图片／九宫格／引用卡进详情页
// （容器接线）；详情返回不做滚动锚点恢复——列表本身不重拉，原位不动。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

/// 本内页封面位度量（裸数值收这里；纵横比与抽屉封面格同口径 4:3 高）。
private enum BearyDiaryBookEntriesMetrics {
    static let coverWidth: CGFloat = 56
    static let coverAspectRatio: CGFloat = 4.0 / 3.0
    static let spineWidth: CGFloat = 6
    static let spineAlpha: CGFloat = 0.14
    static let spineLineWidth: CGFloat = 1
    static let spineLineAlpha: CGFloat = 0.25
    static let collapsedHeight: CGFloat = 0
}

final class BearyDiaryBookEntriesViewController: UIViewController {
    private var lockMenu = BearyDiaryLock.LockMenu()

    /// 封面飞入落点（抽屉点本共享转场；仅 .book 时可见）。
    var coverFlightTargetView: UIView { headerCoverView }

    /// 行点按／图片／九宫格／引用卡进详情（容器接线）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 引用卡点按：按引用 id 进详情（容器接线）。
    var onOpenEntryById: ((String) -> Void)?
    /// 根页返回走容器（同 nav 内 pop 回日记本列表）。
    var onBack: (() -> Void)?
    /// 编辑内容（容器接线：时间线同款 presentComposerForEdit）。
    var onEditEntry: ((Entry) -> Void)?
    /// 删除（容器接线：时间线同款 confirmAndDeleteEntry，含本页摘行）。
    var onDeleteEntry: ((Entry) -> Void)?
    /// 本页置顶／归档成功后，页退出时通知容器刷新时间线（容器接线）。
    var onEntriesChanged: (() -> Void)?
    /// 快照恢复（容器接线：时间线同款 presentComposerForEdit 预填快照文字）。
    var onRestoreSnapshotToEditor: ((Entry, BearyEntrySnapshot) -> Void)?
    /// 隐私页变化（容器接线：时间线 applyVaultChanged＋个人页重刷，
    /// 与时间线 onVaultChanged 同款；本页列表先就地对齐）。
    var onVaultChanged: ((Entry) -> Void)?

    private let filter: BearyDiaryBookFilter
    private var entries: [Entry] = [] {
        didSet {
            lockMenu.revalidate { source in
                entries.contains { $0.id == source.id && BearyEntrySyncStore.sameDisplayedRow($0, source) }
            }
            batchSelect?.scheduleSourceChange()
        }
    }
    /// 置顶在途守卫（按篇记）。
    private var pinBusyIds = Set<String>()
    /// 本页置顶／归档成功过：页退出时通知容器刷新时间线（删除已由容器
    /// 删除流程同步时间线，不经这里）。
    private var didChangeEntries = false

    private lazy var topBarView: BearyTopBar = {
        // UI 审查二轮第 33 项：本名可长，改自适应顶栏（最小 60、标题换行长高）。
        BearyTopBar(title: Self.title(for: filter), adaptiveHeight: true, onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private let headerView = UIView()
    private let headerCoverView = BearyDiaryBookCoverView()
    private let headerNameLabel = UILabel()
    private let headerCountLabel = UILabel()
    private var headerCollapsedConstraint: NSLayoutConstraint?
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyContainer = UIView()
    /// 空态走统一 BearyStateView（规范 §9：图标圆＋一行标题、无副文无按钮）。
    private let emptyStateView = BearyStateView()
    private var batchSelect: BearyBatchSelectController?

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；标签页同款）。
    private var colCapConstraint: NSLayoutConstraint?

    init(filter: BearyDiaryBookFilter) {
        self.filter = filter
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func title(for filter: BearyDiaryBookFilter) -> String {
        switch filter {
        case .all:
            return NSLocalizedString("books.all", comment: "")
        case .uncategorized:
            return NSLocalizedString("books.uncategorized", comment: "")
        case .book(let book):
            return book.name.nonBlank ?? NSLocalizedString("books.title", comment: "")
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.title(for: filter)
        view.backgroundColor = BearyColors.bg
        buildTopBar()
        buildHeader()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 240
        tableView.register(BearyDiaryCardCell.self, forCellReuseIdentifier: "BearyDiaryCardCell")
        view.addSubview(tableView)
        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        // 空态进表尾滚动层（与时间线同口径）：容器高＝表高，中心坐
        // 上三分之一，下拉回弹同拍；不再覆盖层居中贴屏。
        emptyContainer.backgroundColor = BearyColors.bg
        emptyContainer.addSubview(emptyStateView)
        // 与标签页同走 BearyDesktop 断点：required 内边界是范围而非满宽等式，
        // 999 全宽只在未限宽时胜出；封面与列表共享一条内容列。
        let colWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        colWidth.priority = UILayoutPriority(999)
        let colCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        colCapConstraint = colCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: headerView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            colWidth,
            headerView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            headerView.widthAnchor.constraint(equalTo: tableView.widthAnchor),
            emptyStateView.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: emptyContainer),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -BearySpace.lg),
        ])
        colCap.isActive = BearyDesktop.isWide(view.bounds.width)
        reload()
        installBatchSelect()
    }

    private func installBatchSelect() {
        let controller = BearyBatchOperations.makeController(
            host: self, actions: BearyBatchOperations.standardActions(),
            allowsSelectAll: true,
            entries: { [weak self] in self?.entries ?? [] },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                return BearyBatchOperations.tableVisibleRows(
                    tableView: self.tableView, hostView: self.view) { indexPath in
                    indexPath.row < self.entries.count ? self.entries[indexPath.row].id : nil
                }
            },
            reload: { [weak self] in self?.reload() })
        batchSelect = controller
        controller.installEntryGesture()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if colCapConstraint?.isActive != wantColCap {
            colCapConstraint?.isActive = wantColCap
        }
        resizeEmptyFooter()
    }

    /// 空态表尾高重算（高＝表高）；同值 no-op。
    private func resizeEmptyFooter() {
        guard tableView.tableFooterView === emptyContainer else { return }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        guard width > 0, tableView.bounds.height > 0 else { return }
        let frame = CGRect(x: 0, y: 0, width: width, height: tableView.bounds.height)
        guard emptyContainer.frame != frame else { return }
        emptyContainer.frame = frame
        tableView.tableFooterView = emptyContainer
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从详情回来时篇目可能变了（删篇／新写），重读本地。
        reload()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        lockMenu.leave()
        if isMovingFromParent || isBeingDismissed { batchSelect?.deactivate() }
        // 真正离开本页（pop／modal 关）且本页置顶／归档成功过时，通知容器
        // 刷新时间线（置顶徽标／归档行的时间线侧模型不在本页手里）；
        // 推详情盖住本页时不触发（仍在栈内，isMovingFromParent 与
        // isBeingDismissed 皆为 false）。
        if didChangeEntries && (isMovingFromParent || isBeingDismissed) {
            didChangeEntries = false
            onEntriesChanged?()
        }
    }

    /// 封面位行（仅某一本时显示：封面＋本名＋篇数，抽屉封面飞入落点；
    /// 全部/未分类无封面，整行收起高度 0，列表位置与原来一致）。
    private func buildHeader() {
        headerView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(headerView)
        headerNameLabel.font = BearyDynamicType.secondaryFont()
        headerNameLabel.adjustsFontForContentSizeCategory = true
        headerNameLabel.textColor = BearyColors.ink
        headerNameLabel.numberOfLines = 1
        headerNameLabel.lineBreakMode = .byTruncatingTail
        headerNameLabel.translatesAutoresizingMaskIntoConstraints = false
        headerCountLabel.font = BearyDynamicType.captionFont()
        headerCountLabel.adjustsFontForContentSizeCategory = true
        headerCountLabel.textColor = BearyColors.gray
        headerCountLabel.translatesAutoresizingMaskIntoConstraints = false
        // 顶栏标题已读本名，封面行不重复进读屏焦点。
        headerCoverView.isAccessibilityElement = false
        headerNameLabel.isAccessibilityElement = false
        headerCountLabel.isAccessibilityElement = false
        let spine = UIView()
        spine.backgroundColor = BearyColors.alpha(BearyColors.ink, BearyDiaryBookEntriesMetrics.spineAlpha)
        spine.translatesAutoresizingMaskIntoConstraints = false
        let spineLine = UIView()
        spineLine.backgroundColor = BearyColors.alpha(BearyColors.bg, BearyDiaryBookEntriesMetrics.spineLineAlpha)
        spineLine.translatesAutoresizingMaskIntoConstraints = false
        headerCoverView.addSubview(spine)
        headerCoverView.addSubview(spineLine)
        headerView.addSubview(headerCoverView)
        headerView.addSubview(headerNameLabel)
        headerView.addSubview(headerCountLabel)
        let collapsed = headerView.heightAnchor.constraint(equalToConstant: BearyDiaryBookEntriesMetrics.collapsedHeight)
        headerCollapsedConstraint = collapsed
        let coverBottom = headerCoverView.bottomAnchor.constraint(equalTo: headerView.bottomAnchor, constant: -BearySpace.sm)
        coverBottom.priority = .defaultHigh
        NSLayoutConstraint.activate([
            headerView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            headerCoverView.topAnchor.constraint(equalTo: headerView.topAnchor, constant: BearySpace.sm),
            headerCoverView.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: BearySpace.lg),
            headerCoverView.widthAnchor.constraint(equalToConstant: BearyDiaryBookEntriesMetrics.coverWidth),
            headerCoverView.heightAnchor.constraint(equalTo: headerCoverView.widthAnchor, multiplier: BearyDiaryBookEntriesMetrics.coverAspectRatio),
            coverBottom,
            spine.topAnchor.constraint(equalTo: headerCoverView.topAnchor),
            spine.bottomAnchor.constraint(equalTo: headerCoverView.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: headerCoverView.leadingAnchor),
            spine.widthAnchor.constraint(equalToConstant: BearyDiaryBookEntriesMetrics.spineWidth),
            spineLine.topAnchor.constraint(equalTo: headerCoverView.topAnchor),
            spineLine.bottomAnchor.constraint(equalTo: headerCoverView.bottomAnchor),
            spineLine.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            spineLine.widthAnchor.constraint(equalToConstant: BearyDiaryBookEntriesMetrics.spineLineWidth),
            headerNameLabel.topAnchor.constraint(equalTo: headerCoverView.topAnchor),
            headerNameLabel.leadingAnchor.constraint(equalTo: headerCoverView.trailingAnchor, constant: BearySpace.md),
            headerNameLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -BearySpace.lg),
            headerCountLabel.topAnchor.constraint(equalTo: headerNameLabel.bottomAnchor, constant: BearySpace.xs),
            headerCountLabel.leadingAnchor.constraint(equalTo: headerNameLabel.leadingAnchor),
            headerCountLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerView.trailingAnchor, constant: -BearySpace.lg),
        ])
        if case .book(let book) = filter {
            headerNameLabel.text = book.name.nonBlank ?? NSLocalizedString("books.title", comment: "")
            headerCoverView.configure(book: book, accountId: SessionManager.shared.currentUser?.id ?? -1)
            headerView.isHidden = false
            collapsed.isActive = false
        } else {
            headerView.isHidden = true
            collapsed.isActive = true
        }
    }

    private func buildTopBar() {
        view.addSubview(topBarView)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    @objc private func backButtonTapped() {
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: BearyMotion.animated(true))
            return
        }
        onBack?()
    }

    private func reload() {
        lockMenu = lockMenu.bound(to: BearyBookmarkStore.currentOwner())
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        let all = BearyDiaryBookStore.visibleLocalEntries(accountId: accountId)
        switch filter {
        case .all:
            entries = all
        case .uncategorized:
            let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
            entries = all.filter({ entry in
                guard let id = entry.id else { return true }
                return assignments[id] == nil
            })
        case .book(let book):
            let assignments = BearyDiaryBookStore.loadState(accountId: accountId).assignments
            entries = all.filter({ entry in
                guard let id = entry.id else { return false }
                return assignments[id] == book.id
            })
        }
        entries = pinnedFirstOrder(entries)
        headerCountLabel.text = NSString.localizedStringWithFormat(NSLocalizedString("books.count", comment: "") as NSString, entries.count) as String
        refreshEmptyState()
        tableView.reloadData()
    }

    private func refreshEmptyState() {
        if entries.isEmpty {
            let emptyTitle: String
            switch filter {
            case .all:
                emptyTitle = NSLocalizedString("books.empty_all", comment: "")
            case .uncategorized, .book:
                emptyTitle = NSLocalizedString("books.empty_entries", comment: "")
            }
            emptyStateView.configure(kind: .empty, title: emptyTitle, subtitle: nil, iconName: "icon_diary", actionTitle: nil)
            emptyStateView.isHidden = false
            if tableView.tableFooterView !== emptyContainer {
                tableView.tableFooterView = emptyContainer
            }
            resizeEmptyFooter()
        } else {
            emptyStateView.isHidden = true
            if tableView.tableFooterView === emptyContainer {
                tableView.tableFooterView = nil
            }
        }
    }

    /// 卡片互动接线（标签页同款子集：作者行是本人，不接 onAuthorTapped；
    /// 回应只改本页模型与可见行，不刷整表）。
    /// 卡片 ⋯ 菜单：共用 BearyDiaryMoreMenu，与时间线／详情同一份
    /// 8 行带图标菜单（暗格走隐私页，不再一键直达）。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry, at indexPath: IndexPath) {
        // Resolve against the controller's current model. Never capture a
        // locked diary in a callback owned by a reusable cell.
        let binding = entry.cardCallbackBinding
        let resolve: () -> Entry? = { [weak self] in
            guard binding.isFaceLocked else { return binding }
            guard let id = binding.id else { return nil }
            return self?.entries.first {
                $0.id == id && $0.isFaceLocked && $0.faceLockedAt == binding.faceLockedAt
            }
        }
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.onOpenEntryById?(quoteId)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            guard let entry = resolve(), !BearyDiaryLock.isLockedUnrevealed(entry: entry) else { return }
            self?.onOpenEntry?(entry)
        }
        let proof = BearyEntrySyncStore.LockCardProof(entry, binding: binding, row: indexPath.row,
                                                       generation: cell.lockBlurView.menuGeneration)
        cell.onMoreRequested = { [weak self, weak lockMenu, weak cell] callback, _ in
            guard let self = self else { return }
            guard let lockMenu, self.lockMenu === lockMenu, let cell else { return }
            guard cell.lockBlurView.consumeMenuPress() else {
                BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                return
            }
            let entry: Entry
            if binding.isFaceLocked || callback.isFaceLocked {
                guard BearyDiaryLock.LockMenu.currentCard(cell, in: self.tableView, at: indexPath),
                      let exact = proof?.resolve(self.entries, at: indexPath.row,
                          generation: cell.lockBlurView.menuGeneration, callback: callback) else {
                    BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                    return
                }
                entry = exact
            } else {
                entry = binding
            }
            let handleLockToggle = lockMenu.handler(for: entry, isCurrent: { [weak self] source in
                guard let self, self.viewIfLoaded?.window != nil else { return false }
                if source.isFaceLocked {
                    return self.entries.indices.contains(indexPath.row) &&
                        BearyEntrySyncStore.sameDisplayedRow(self.entries[indexPath.row], source)
                }
                return self.entries.contains { $0.id == source.id && BearyEntrySyncStore.sameDisplayedRow($0, source) }
            }, completion: { [weak self] updated in
                self?.applyLockChange(updated, original: entry)
            })
            let groups = BearyDiaryMoreMenu.groupedActions(for: entry, in: self, config: BearyDiaryMoreMenu.Config(
                onPinToggle: { [weak self] in self?.handlePinToggle(entry: entry) },
                onEdit: { [weak self] in self?.onEditEntry?(entry) },
                showSnapshot: true, // 暗格篇照常用快照（2026-12-10 Li 定，与详情一致；打开前过暗格 Face ID 门，见 presentSnapshotList）
                onSnapshot: { [weak self] in self?.presentSnapshotList(entry: entry) },
                onVaultSheet: { [weak self] in self?.presentVaultSheet(entry: entry) },
                isLocked: entry.isFaceLocked,
                onLockToggle: { handleLockToggle(entry) },
                onSaveAsImage: { [weak self] in
                    guard let self = self else { return }
                    BearyShareImageOptionsViewController.show(from: self, entry: entry)
                },
                onDelete: { [weak self] in self?.onDeleteEntry?(entry) }
            ))
            // 审计-时间线同款守卫：已有弹窗时不叠页。
            guard presentedViewController == nil else { return }
            BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)
        }
        cell.onEmoteChanged = { [weak self] changedEntryId, emotes in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }),
                  let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            self.entries[index].emotes = emotes
            visible.syncInteraction(entryId: changedEntryId, emotes: emotes)
        }
        cell.onEmoteAddRequested = { [weak self] in
            guard let entry = resolve(), !BearyDiaryLock.isLockedUnrevealed(entry: entry) else { return }
            self?.presentEmotePicker(entry: entry)
        }
        cell.onEmoteFailed = { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
        }
    }

    /// 小熊回应弹窗（与时间线／详情同口径）：单贴，点新替换、点已贴
    /// 的取消；选定回 cell.chooseEmote 先行渲染＋落盘，模型经
    /// onEmoteChanged 回写本页。弹窗期间行已复用／滑走时按 id 找回
    /// 可见 cell，找不到只落盘不渲染（滑回 configure 取新值）。
    private func presentEmotePicker(entry: Entry) {
        guard presentedViewController == nil, let entryId = entry.id, !entryId.isEmpty else { return }
        let sheet = BearyEmotePickerSheetViewController()
        sheet.selectedKey = BearyBearResponse.currentKey(entry: entry)
        sheet.onPick = { [weak self] pickedKey in
            guard let self = self else { return }
            self.dismiss(animated: BearyMotion.animated(true)) { [weak self] in
                guard let self = self else { return }
                if let index = self.entries.firstIndex(where: { $0.id == entryId }),
                   let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell {
                    visible.handleEmoteSheetPick(entryIdValue: entryId, key: pickedKey)
                } else if let index = self.entries.firstIndex(where: { $0.id == entryId }) {
                    let previous = self.entries[index]
                    let updated = BearyBearResponse.applying(key: pickedKey, to: previous)
                    self.entries[index] = updated
                    BearyBearResponse.persist(entry: updated)
                    BearyHaptics.selection()
                    BearyBearResponse.submit(previous: previous, updated: updated) { [weak self] rollback in
                        guard let self = self, let rollback = rollback,
                              let index = self.entries.firstIndex(where: { $0.id == entryId }) else { return }
                        self.entries[index].emotes = rollback.emotes
                        BearyBearResponse.persist(entry: rollback)
                        BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                    }
                }
            }
        }
        BearySystemSheet.present(sheet, from: self)
    }

    /// 菜单置顶入口（时间线 handlePinToggle 同款：只对本人篇；已满 3 篇时
    /// 只弹 toast，不调接口；上限判断用本页列表＋共享置顶记忆）。
    private func handlePinToggle(entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyDiaryPin.isOwn(entry) else { return }
        guard !pinBusyIds.contains(entryId) else { return }
        if entry.isPinned {
            performPinToggle(entry: entry, pinning: false)
        } else if BearyDiaryPin.isAtPinLimit(excluding: entryId, in: entries) {
            // 置顶达上限 warning（时间线同口径）：与上限 toast 同发，只震一次。
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: view, message: NSLocalizedString("diary_pin.limit_reached", comment: ""))
        } else {
            performPinToggle(entry: entry, pinning: true)
        }
    }

    /// 置顶执行（时间线 performPinToggle 同款：乐观更新＋离线排队＋
    /// 失败回滚复核；只改本页模型与可见行）。
    private func performPinToggle(entry: Entry, pinning: Bool) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 发起时捕获账号，回包先复核仍是同一账号——切号后旧号的置顶回包
        // 不得改新号页面的列表与置顶记忆（时间线同款口径）。
        let requestAccountId = SessionManager.shared.currentUser?.id
        pinBusyIds.insert(entryId)
        let originalTarget = entry
        var optimistic = entry
        optimistic.pinned = pinning ? 1 : 0
        optimistic.pinnedAt = pinning ? Date.nowMs : nil
        updatePinLocally(entry: optimistic)
        if !BearyDiaryPin.needsServer(entry) {
            pinBusyIds.remove(entryId)
            BearyDiaryPin.notePinResult(entryId: entryId, pinned: pinning)
            // 置顶/取消落地 selection（与收藏同档，时间线同口径）：四路终态
            // 各震一次，失败回滚不震。
            BearyHaptics.selection()
            didChangeEntries = true
            return
        }
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            pinBusyIds.remove(entryId)
            BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
            BearyHaptics.selection()
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        let completion: (Result<BearyAPI.PinResponse, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.pinBusyIds.remove(entryId)
                guard SessionManager.shared.currentUser?.id == requestAccountId else { return }
                switch result {
                case .success(let resp):
                    var updated = optimistic
                    if let pinned = resp.pinned { updated.pinned = pinned ? 1 : 0 }
                    if let pinnedAt = resp.pinnedAt { updated.pinnedAt = pinnedAt } else if !pinning { updated.pinnedAt = nil }
                    self.updatePinLocally(entry: updated)
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                    BearyHaptics.selection()
                    self.didChangeEntries = true
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
                        BearyHaptics.selection()
                        BearyToast.show(in: self.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                    } else {
                        self.updatePinLocally(entry: originalTarget)
                        if case .unauthorized = err {
                            // 401：全局 onUnauthorized 已清态并走统一登录门，
                            // 只回滚，不弹 toast、不摇头。
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈（时间线同款口径）。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.isPinned == pinning }
                            ) { [weak self] server in
                                guard let self = self, SessionManager.shared.currentUser?.id == requestAccountId else { return }
                                if let server = server {
                                    var updated = optimistic
                                    updated.pinned = server.isPinned ? 1 : 0
                                    updated.pinnedAt = server.pinnedAt
                                    self.updatePinLocally(entry: updated)
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                                    BearyHaptics.selection()
                                    self.didChangeEntries = true
                                } else {
                                    self.updatePinLocally(entry: originalTarget)
                                    BearyToast.show(in: self.view, message: BearyDiaryPin.errorMessage(for: err, pinning: pinning))
                                }
                            }
                        }
                    }
                }
            }
        }
        if pinning {
            BearyAPI.shared.pinEntry(id: entryId, completion: completion)
        } else {
            BearyAPI.shared.unpinEntry(id: entryId, completion: completion)
        }
    }

    /// 只改置顶两字段（pinned／pinnedAt）：本页模型同改、行飞到置顶区／
    /// 原日期位置（animatePinRowMove；不整表重载）。
    private func updatePinLocally(entry: Entry) {
        guard let entryId = entry.id else { return }
        let oldIndex = entries.firstIndex(where: { $0.id == entryId })
        let wasPinned = oldIndex.map { entries[$0].isPinned } ?? false
        for index in entries.indices where entries[index].id == entryId {
            entries[index].pinned = entry.pinned
            entries[index].pinnedAt = entry.pinnedAt
        }
        // 置顶本地先行落盘（2026-12-13）：只改 pinned 两字段补丁，
        // 盘上无此篇回落整篇 upsert；乐观／成功／回滚三路都经本函数，
        // 落盘态与内存态恒一致，重启不丢、本地读侧看得到。
        let pinAccount = BearyDiaryPin.pinAccountId(for: entry)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: pinAccount) {
            if !BearyEntrySyncStore.patchPinned(accountId: pinAccount, entryId: entryId, pinned: entry.pinned, pinnedAt: entry.pinnedAt) {
                _ = BearyEntrySyncStore.upsertEntry(accountId: pinAccount, entry: entry)
            }
        }
        guard let oldIndex = oldIndex else { return }
        entries = pinnedFirstOrder(entries)
        animatePinRowMove(entryId: entryId, oldIndex: oldIndex, wasPinned: wasPinned)
    }

    /// 置顶区顺序（预览定版①，本页与时间线同口径）：置顶篇排列表最前，
    /// 按置顶时间倒序；其余按创建时间倒序（取消置顶即飞回原日期位置）。
    /// 数据顺序与 UI 顺序恒一致——重载／分页／详情返回都经本函数，
    /// 行不会飞过去又在下一次重载跳回来。
    private func pinnedFirstOrder(_ list: [Entry]) -> [Entry] {
        let pinned = list.filter { $0.isPinned }.sorted { a, b in
            if (a.pinnedAt ?? 0) != (b.pinnedAt ?? 0) { return (a.pinnedAt ?? 0) > (b.pinnedAt ?? 0) }
            return (a.createdAt ?? 0) > (b.createdAt ?? 0)
        }
        // 降档口径与时间线置顶区一致：免费档只留最近置顶 3 篇在前，
        // 超额篇保留置顶标记、回原日期位置，续费后自动恢复。
        let shownPinned = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
            ? pinned : Array(pinned.prefix(BearyDiaryPin.maxPinnedCount))
        let rest = (Array(pinned.dropFirst(shownPinned.count)) + list.filter { !$0.isPinned }).sorted { a, b in
            if (a.createdAt ?? 0) != (b.createdAt ?? 0) { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
        return shownPinned + rest
    }

    /// 置顶／取消置顶行迁移（预览定版①，normal 档）：源行与目标位
    /// 都在屏时 moveRow 真飞、标记同批淡入；只有一端在屏或正在拖动／
    /// 减速时 delete+insert .fade 原地淡出淡入，不飞出屏外、不拽滚动；
    /// 减动效／多选态／不在窗／两端都不在屏时无动画瞬时落终值。
    /// 调用前 entries 已是 pinnedFirstOrder 新序、行数不变。
    private func animatePinRowMove(entryId: String, oldIndex: Int, wasPinned: Bool) {
        guard let newIndex = entries.firstIndex(where: { $0.id == entryId }) else { return }
        let oldPath = IndexPath(row: oldIndex, section: 0)
        let newPath = IndexPath(row: newIndex, section: 0)
        if oldIndex == newIndex {
            // 原地只换标记；成功回包对齐、标记没变时不重播。
            if wasPinned != entries[newIndex].isPinned,
               tableView.indexPathsForVisibleRows?.contains(newPath) == true {
                tableView.reloadRows(at: [newPath], with: BearyMotion.rowAnimation)
            }
            return
        }
        guard tableView.numberOfRows(inSection: 0) == entries.count else {
            tableView.reloadData()
            return
        }
        let visiblePaths = Set(tableView.indexPathsForVisibleRows ?? [])
        let sourceVisible = visiblePaths.contains(oldPath)
        let destVisible = visiblePaths.contains(newPath)
        let canAnimate = BearyMotion.animated(true)
            && tableView.window != nil && !view.isHidden
            && batchSelect?.isActive != true
        let fly = canAnimate && sourceVisible && destVisible
            && !tableView.isDragging && !tableView.isDecelerating
        let fade = canAnimate && !fly && (sourceVisible || destVisible)
            && !tableView.isDragging && !tableView.isDecelerating
        let applyBatch = {
            self.tableView.performBatchUpdates({
                if fly {
                    // 同批 move+reload 同一行计数口径不稳，标记重刷
                    // 挪到 completion 落位后。
                    self.tableView.moveRow(at: oldPath, to: newPath)
                } else {
                    let animation: UITableView.RowAnimation = fade ? .fade : .none
                    self.tableView.deleteRows(at: [oldPath], with: animation)
                    self.tableView.insertRows(at: [newPath], with: animation)
                }
            }, completion: { [weak self] _ in
                if fly { self?.reloadVisibleRow(entryId: entryId) }
            })
        }
        if fly || fade {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction],
                           animations: applyBatch)
        } else {
            UIView.performWithoutAnimation(applyBatch)
        }
    }

    /// 可见行单行重刷（.fade 让位，减动效 .none）：行在视野内时刷，不在不刷。
    private func reloadVisibleRow(entryId: String) {
        guard let row = entries.firstIndex(where: { $0.id == entryId }) else { return }
        let path = IndexPath(row: row, section: 0)
        if tableView.indexPathsForVisibleRows?.contains(path) == true {
            tableView.reloadRows(at: [path], with: BearyMotion.rowAnimation)
        }
    }

    /// 快照列表（时间线 presentSnapshotList 同款）：暗格篇照常用
    /// 快照（2026-12-10 Li 定，与详情一致），列表入口先过暗格
    /// Face ID 门（查盘 fail-closed），已上锁的篇再过 Face ID；
    /// 恢复时先关列表再经 onRestoreSnapshotToEditor 交容器开编辑器
    /// （快照文字预填、手动保存）。
    private func presentSnapshotList(entry: Entry) {
        guard entry.id?.isEmpty == false else { return }
        if BearyDiaryVaultGate.isArchived(entry: entry) {
            BearyDiaryVaultGate.requestAccess { [weak self] granted in
                guard granted, let self = self else { return }
                self.presentSnapshotListAfterVaultGate(entry: entry)
            }
            return
        }
        presentSnapshotListAfterVaultGate(entry: entry)
    }

    private func presentSnapshotListAfterVaultGate(entry: Entry) {
        if entry.isFaceLocked {
            BearyDiaryLock.requestAccessIfLocked(entry: entry) { [weak self] granted in
                guard let self = self else { return }
                guard granted else { return }
                self.presentSnapshotListVerified(entry: entry)
            }
            return
        }
        presentSnapshotListVerified(entry: entry)
    }

    /// 快照列表本体（presentSnapshotList 验锁后的落点）。
    private func presentSnapshotListVerified(entry: Entry) {
        BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
            self?.dismiss(animated: BearyMotion.animated(true)) {
                self?.onRestoreSnapshotToEditor?(entry, snapshot)
            }
        }
    }

    /// 暗格隐私页（时间线 presentVaultSheet 同款入口）：移入选同步范围／移出／改同步范围；
    /// 变化先就地对齐本页列表（放进暗格即从本页拿走），再经 onVaultChanged
    /// 交容器刷新时间线＋个人页。
    private func presentVaultSheet(entry: Entry) {
        guard entry.id?.isEmpty == false else { return }
        BearyDiaryVaultSheetViewController.show(from: self, entry: entry) { [weak self] updated in
            guard let self = self else { return }
            self.applyVaultChanged(updated)
            self.onVaultChanged?(updated)
        }
    }

    /// 隐私页变化就地对齐本页：放进暗格的篇从本页列表拿走（旧一键归档
    /// 同款退场），其余只改标记刷可见行；页退出时经 onEntriesChanged
    /// 通知容器刷新时间线。
    private func applyVaultChanged(_ updated: Entry) {
        guard let entryId = updated.id, !entryId.isEmpty else { return }
        didChangeEntries = true
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return }
        if updated.isArchived {
            entries.remove(at: index)
            tableView.deleteRows(at: [IndexPath(row: index, section: 0)], with: BearyMotion.rowAnimation)
            refreshEmptyState()
        } else {
            entries[index].archived = updated.archived
            entries[index].archivedAt = updated.archivedAt
            entries[index].deviceOnly = updated.deviceOnly
            reloadVisibleRow(entryId: entryId)
        }
    }

    private func applyLockChange(_ updated: Entry?, original: Entry) {
        guard let updated, let entryId = updated.id else {
            BearyToast.show(in: view, message: BearyRepeatedCopy.operationFailedRetry)
            return
        }
        for index in entries.indices where entries[index].id == entryId {
            guard updated.isFaceLocked || BearyEntrySyncStore.sameDisplayedRow(entries[index], original)
            else { continue }
            entries[index].faceLocked = updated.faceLocked
            entries[index].faceLockedAt = updated.faceLockedAt
            entries[index].updatedAt = updated.updatedAt
        }
        didChangeEntries = true
        if let row = entries.firstIndex(where: { $0.id == entryId }),
           row < tableView.numberOfRows(inSection: 0) {
            BearyLockRowUpdate.reconfigure(tableView, paths: [IndexPath(row: row, section: 0)])
        }
    }

    /// 乐观删除摘行（容器删除流程调用）：模型里去掉该篇、行退场；返回回滚
    /// 记录，失败时容器调 restore 把该篇插回原位。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> BearyChromeViewController.ListPageDeleteRemoval? {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return nil }
        let entry = entries[index]
        entries.remove(at: index)
        tableView.deleteRows(at: [IndexPath(row: index, section: 0)], with: BearyMotion.rowAnimation)
        refreshEmptyState()
        return BearyChromeViewController.ListPageDeleteRemoval(restore: { [weak self] in
            guard let self = self, !self.entries.contains(where: { $0.id == entryId }) else { return }
            let at = min(index, self.entries.count)
            self.entries.insert(entry, at: at)
            self.tableView.insertRows(at: [IndexPath(row: at, section: 0)], with: BearyMotion.rowAnimation)
            self.refreshEmptyState()
        })
    }
}

extension BearyDiaryBookEntriesViewController: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return entries.count
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.row >= 0, indexPath.row < entries.count else { return 240 }
        let entry = entries[indexPath.row]
        let expanded = BearyDiaryCardCell.expandedEntryIds.contains(entry.id ?? "")
        let width: CGFloat
        if tableView.bounds.width > 0 {
            width = tableView.bounds.width
        } else if view.bounds.width > 0 {
            width = view.bounds.width
        } else {
            width = bearyFallbackWidth(for: view)
        }
        return BearyDiaryCardCell.estimatedCardHeight(for: entry, mode: .feed, expanded: expanded, firstRow: false, tableWidth: width)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearyDiaryCardCell", for: indexPath) as? BearyDiaryCardCell else {
            return UITableViewCell()
        }
        let entry = entries[indexPath.row]
        cell.configure(with: entry)
        wireCell(cell, entry: entry, at: indexPath)
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if batchSelect?.isActive == true { tableView.deselectRow(at: indexPath, animated: false); return }
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row >= 0, indexPath.row < entries.count else { return }
        let cell = tableView.cellForRow(at: indexPath) as? BearyDiaryCardCell
        BearyDiaryLock.withTappedFoam(cell?.lockBlurView) {
            onOpenEntry?(entries[indexPath.row])
        }
    }
}
