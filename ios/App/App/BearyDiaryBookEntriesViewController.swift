import UIKit

// ===== 本内日记列表（2026-12-06 Li 定，本地优先改造）=====
// 日记本行点按进来：只展示本地已落盘的日记（完整快照优先，
// 不完整时退回可读日并集），不走网络、不分页。卡片复用标签页同款
// BearyDiaryCardCell（首页模式）；行点按／图片／九宫格／引用卡进详情页
// （容器接线）；详情返回不做滚动锚点恢复——列表本身不重拉，原位不动。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyDiaryBookEntriesViewController: UIViewController {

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

    private let filter: BearyDiaryBookFilter
    private var entries: [Entry] = []
    /// 置顶／归档在途守卫（时间线 archiveBusyIds 同款口径，按篇记）。
    private var pinBusyIds = Set<String>()
    private var archiveBusyIds = Set<String>()
    /// 本页置顶／归档成功过：页退出时通知容器刷新时间线（删除已由容器
    /// 删除流程同步时间线，不经这里）。
    private var didChangeEntries = false

    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(title: Self.title(for: filter), backgroundColor: BearyColors.surface1, onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let stateLabel = UILabel()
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
            return book.name
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = Self.title(for: filter)
        view.backgroundColor = BearyColors.bg
        buildTopBar()
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 240
        tableView.register(BearyDiaryCardCell.self, forCellReuseIdentifier: "BearyDiaryCardCell")
        view.addSubview(tableView)
        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = BearyDynamicType.smallBodyFont()
        stateLabel.adjustsFontForContentSizeCategory = true
        stateLabel.textColor = BearyColors.gray
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 0
        stateLabel.isHidden = true
        view.addSubview(stateLabel)
        let colWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        colWidth.priority = .defaultHigh
        let colCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        colCapConstraint = colCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            colCap,
            colWidth,
            stateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stateLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stateLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xl),
            stateLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xl),
        ])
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
        let entryButton = controller.makeEntryButton()
        topBarView.addSubview(entryButton)
        NSLayoutConstraint.activate([
            entryButton.trailingAnchor.constraint(equalTo: topBarView.trailingAnchor, constant: -BearySpace.lg),
            entryButton.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
        ])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if colCapConstraint?.isActive != wantColCap {
            colCapConstraint?.isActive = wantColCap
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 从详情回来时篇目可能变了（删篇／新写），重读本地。
        reload()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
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
            nav.popViewController(animated: true)
            return
        }
        onBack?()
    }

    private func reload() {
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
        refreshEmptyState()
        tableView.reloadData()
    }

    private func refreshEmptyState() {
        if entries.isEmpty {
            switch filter {
            case .all:
                stateLabel.text = NSLocalizedString("books.empty_all", comment: "")
            case .uncategorized, .book:
                stateLabel.text = NSLocalizedString("books.empty_entries", comment: "")
            }
            stateLabel.isHidden = false
        } else {
            stateLabel.isHidden = true
        }
    }

    /// 卡片互动接线（标签页同款子集：作者行是本人，不接 onAuthorTapped；
    /// 回应只改本页模型与可见行，不刷整表）。
    /// 卡片 ⋯ 菜单（2026-12-10 Li 定：所有日记卡片菜单统一）：与时间线
    /// 同款五项、顺序一致——置顶／收藏／编辑内容／放进暗格／删除。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry) {
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.onOpenEntryById?(quoteId)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onMoreRequested = { [weak self] _, _ in
            guard let self = self else { return }
            let actions = BearyDiaryCardMenu.actions(
                entry: entry,
                presenter: self,
                onPinToggle: { [weak self] in self?.handlePinToggle(entry: entry) },
                onEdit: { [weak self] in self?.onEditEntry?(entry) },
                onArchive: { [weak self] in self?.handleArchiveEntry(entry) },
                onDelete: { [weak self] in self?.onDeleteEntry?(entry) }
            )
            // 审计-时间线同款守卫：已有弹窗时不叠页。
            guard presentedViewController == nil else { return }
            BearyConfirmSheet.show(from: self, title: "", message: nil, actions: actions)
        }
        cell.onEmoteChanged = { [weak self] changedEntryId, emotes in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }),
                  let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            self.entries[index].emotes = emotes
            visible.syncInteraction(entryId: changedEntryId, emotes: emotes)
        }
        cell.onEmoteAddRequested = { [weak self] in
            self?.onOpenEntry?(entry)
        }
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
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            pinBusyIds.remove(entryId)
            BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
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
                    self.didChangeEntries = true
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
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

    /// 只改置顶两字段（pinned／pinnedAt）：本页模型同改、可见行重刷
    /// （不整表重载、不动滚动位置）。
    private func updatePinLocally(entry: Entry) {
        guard let entryId = entry.id else { return }
        for index in entries.indices where entries[index].id == entryId {
            entries[index].pinned = entry.pinned
            entries[index].pinnedAt = entry.pinnedAt
        }
        reloadVisibleRow(entryId: entryId)
    }

    /// 可见行单行重刷（.none，不播行动画）：行在视野内时刷，不在不刷。
    private func reloadVisibleRow(entryId: String) {
        guard let row = entries.firstIndex(where: { $0.id == entryId }) else { return }
        let path = IndexPath(row: row, section: 0)
        if tableView.indexPathsForVisibleRows?.contains(path) == true {
            tableView.reloadRows(at: [path], with: .none)
        }
    }

    /// 菜单放进暗格（时间线 handleArchiveEntry 同款：只藏时间线、不删除；
    /// 乐观更新：行即从本页消失，成功后以服务端回包为准，失败回滚＋toast）。
    private func handleArchiveEntry(_ entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 归档是作者动作——非作者不执行（时间线同款纵深门控）。
        let viewerId = SessionManager.shared.currentUser?.id
        guard entry.isMine == true || (entry.authorId != nil && viewerId != nil && entry.authorId == viewerId) else { return }
        if archiveBusyIds.contains(entryId) { return }
        archiveBusyIds.insert(entryId)
        let originalIndex = entries.firstIndex(where: { $0.id == entryId })
        // 先行：行即从本页消失。
        if let idx = originalIndex {
            entries.remove(at: idx)
            tableView.deleteRows(at: [IndexPath(row: idx, section: 0)], with: .none)
            refreshEmptyState()
        }
        BearyAPI.shared.archiveEntry(id: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.archiveBusyIds.remove(entryId)
                switch result {
                case .success:
                    self.didChangeEntries = true
                case .failure(let err):
                    // 回滚：按原位插回本页。
                    if let idx = originalIndex, !self.entries.contains(where: { $0.id == entryId }) {
                        let at = min(idx, self.entries.count)
                        self.entries.insert(entry, at: at)
                        self.tableView.insertRows(at: [IndexPath(row: at, section: 0)], with: .none)
                        self.refreshEmptyState()
                    }
                    BearyToast.show(in: self.view, message: BearyTimelineViewController.archiveErrorMessage(for: err))
                }
            }
        }
    }

    /// 乐观删除摘行（容器删除流程调用）：模型里去掉该篇、行退场；返回回滚
    /// 记录，失败时容器调 restore 把该篇插回原位。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> BearyChromeViewController.ListPageDeleteRemoval? {
        guard let index = entries.firstIndex(where: { $0.id == entryId }) else { return nil }
        let entry = entries[index]
        entries.remove(at: index)
        tableView.deleteRows(at: [IndexPath(row: index, section: 0)], with: .none)
        refreshEmptyState()
        return BearyChromeViewController.ListPageDeleteRemoval(restore: { [weak self] in
            guard let self = self, !self.entries.contains(where: { $0.id == entryId }) else { return }
            let at = min(index, self.entries.count)
            self.entries.insert(entry, at: at)
            self.tableView.insertRows(at: [IndexPath(row: at, section: 0)], with: .none)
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
        wireCell(cell, entry: entry)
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
        onOpenEntry?(entries[indexPath.row])
    }
}
