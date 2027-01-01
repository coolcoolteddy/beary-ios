import UIKit

// ===== 标签聚合页（2026-11-18 标签完整版）=====
// 卡片上点标签进来：该标签的日记列表，复用首页列表同款卡片
// （BearyDiaryCardCell 首页模式）与同款分页口径（20/页、before 游标、
// 倒数第 3 行预取下一页）。卡片 ⋯ 菜单走共用 BearyDiaryMoreMenu，
// 与时间线／详情同一份 8 行带图标菜单；表情添加不在本页做——点表情加号、
// 行点按都进详情页。分享走系统分享单（只分享正文）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyTagEntriesViewController: UIViewController {
    private typealias BoundMenuAction = BearyConfirmSheet.Action
    private(set) var responsePicker = BearyBearResponse.Picker()
    private var lockMenu = BearyDiaryLock.LockMenu()

    var tag: String {
        didSet {
            if oldValue != tag {
                lockMenu.leave()
                responsePicker.leave()
            }
        }
    }

    /// 行点按／图片／九宫格／引用卡进详情（容器接线：首页 onEntrySelected、个人页 onOpenEntry）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 作者头像／昵称点按进个人页。
    /// 2026-12-06 本地优先收窄：跳他人页已删，本回调不再由本页内触发，
    /// 只留声明供 SceneDelegate 的接线编译通过；接线方清理后删。
    var onOpenUser: ((Int) -> Void)?
    /// 未登录时点赞/收藏等互动走游客登录门（容器接线）。
    var onRequireLogin: (() -> Void)?
    /// 根页顶栏返回走容器（关整个标签 modal）；嵌套标签页的返回由本页
    /// 先 pop，不走到这里（见 backButtonTapped）。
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
    private var loading = false
    private var hierarchicalLoadGeneration = 0
    private var hierarchicalProof: BearyEntrySyncStore.RowSnapshot?
    private var hierarchicalOwner: BearyBookmarkProjection.Owner?
    private var hierarchicalClear: BearyLocalClearDurableState.LocalMutationTicket?
    private var hierarchicalLocalRoute: Bool { BearyTagPath.components(tag) != nil }
    private var hierarchySourceIsCurrent: Bool {
        !hierarchicalLocalRoute || (hierarchicalProof?.current() == true
            && hierarchicalOwner == BearyBookmarkStore.currentOwner()
            && BearyLocalClearDurableState.acceptsLocalMutation(hierarchicalClear))
    }

    /// 本轮首拉服务器已成功：本地先画回调迟到时只叠加合并，
    /// 不拿本地完整集整表替换刚并集好的服务器行。
    private var firstPageNetworkSucceeded = false
    private var tagLoadStartedAtMs: Int = 0
    private var hasMore = true
    private var loadFailed = false
    private var loadMoreFailed = false
    /// 本标签首屏快照桶（账号＋标签分桶，不同标签互不串味；身份未确认
    /// 时为 nil，不读写快照，走旧的全屏转圈首拉）。
    private var tagCacheBucket: String?
    private let loadMoreFooterView = BearyLoadMoreFooterView()
    /// 脚部位置重挂守卫（标签页第 9 项）：每轮数据状态只重挂一次，防布局轮次成环；
    /// updateLoadMoreFooter 重算脚部状态时清零、给新状态一次机会。
    private var footerPositionRemountAttempted = false
    /// 首屏骨架：只覆盖首拉未回包且表里尚无内容时（广场／时间线／个人页同款
    /// BearySkeletonCell，3 行高矮搭配）；翻页与失败态不动。
    private var showingSkeleton = false
    private let skeletonRowCount = 3

    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyContainer = UIView()
    /// 空态走统一 BearyStateView（规范 §9：图标圆＋一行标题、无副文无按钮）。
    private let emptyStateView = BearyStateView()
    private var batchSelect: BearyBatchSelectController?

    /// 失败态走统一 BearyStateView（图标＋标题＋副文案＋带图标重试钮），
    /// 与空态 emptyStateView 同位互斥。
    private let tagStateView = BearyStateView()

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；Feed 同款）。
    private var tagColCapConstraint: NSLayoutConstraint?

    /// 顶栏走全站共享件 BearyTopBar（L-04 真正复用；unslop 06，不再手写灰底顶栏）：
    /// 60pt＋icon_back 24pt 墨色 44×44＋居中标题；底色 bg，与页面底一致（2026-12-06：surface1 比页面底亮一档，顶栏与内容色差已修掉）。
    /// 本页只进 SceneDelegate 的标签 modal nav，系统导航栏隐藏；
    /// 与个人页 modal 顶栏同款：60pt＋返回钮＋居中标题。
    private lazy var topBarView: BearyTopBar = {
        // UI 审查二轮第 33 项：标签名可长，改自适应顶栏（最小 60、标题换行长高）。
        BearyTopBar(title: tag, adaptiveHeight: true, onBack: { [weak self] in
            self?.backButtonTapped()
        })
    }()

    private static let pageSize = 20

    init(tag: String) {
        self.tag = tag
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = tag
        view.backgroundColor = BearyColors.bg

        buildTopBar()

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        tableView.backgroundColor = .clear
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 240
        tableView.register(BearyDiaryCardCell.self, forCellReuseIdentifier: "BearyDiaryCardCell")
        tableView.register(BearySkeletonCell.self, forCellReuseIdentifier: BearySkeletonCell.reuseIdentifier)
        view.addSubview(tableView)

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.configure(kind: .empty, title: NSLocalizedString("search.tag_empty", comment: ""), subtitle: nil, iconName: "icon_tag", actionTitle: nil)
        emptyStateView.isHidden = true
        // 空／失败态进表尾滚动层（与时间线同口径）：容器高＝表高，
        // 中心坐上三分之一，下拉回弹同拍；不再覆盖层贴屏。
        emptyContainer.backgroundColor = BearyColors.bg
        emptyContainer.addSubview(emptyStateView)

        // 失败态：统一 BearyStateView（与空态同位），
        // 重试走组件内描边钮（自带 button trait），不再给 label 挂手势。
        tagStateView.translatesAutoresizingMaskIntoConstraints = false
        tagStateView.isHidden = true
        emptyContainer.addSubview(tagStateView)

        // iPad 600 列上限（Feed 同款）：宽 ≥821 时 600 居中，≤820 全宽；
        // 上限只在 ≥821 激活，开关在 viewDidLayoutSubviews。
        let tagColWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        // 999 钉常态列宽（750 与标签压缩阻力同级会塌宽，同年报引言页）。
        tagColWidth.priority = UILayoutPriority(999)
        let tagColCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: BearyDesktop.columnWidth)
        tagColCapConstraint = tagColCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tagColCap,
            tagColWidth,

            emptyStateView.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: emptyStateView, in: emptyContainer),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -BearySpace.lg),

            tagStateView.centerXAnchor.constraint(equalTo: emptyContainer.centerXAnchor),
            BearyStateView.upperThirdCenterYConstraint(for: tagStateView, in: emptyContainer),
            tagStateView.leadingAnchor.constraint(greaterThanOrEqualTo: emptyContainer.leadingAnchor, constant: BearySpace.lg),
            tagStateView.trailingAnchor.constraint(lessThanOrEqualTo: emptyContainer.trailingAnchor, constant: -BearySpace.lg),
        ])

        loadMoreFooterView.onRetry = { [weak self] in self?.retryLoadMore() }

        NotificationCenter.default.addObserver(self, selector: #selector(handleTagUserChanged), name: .bearyUserDidChange, object: nil)
        for name in [BearyLocalClearDurableState.didBeginNotification, .bearyLocalDataDidClear,
                     .bearyPeoplePrivacySourcesDidChange, .bearyLocalEntriesDidChange,
                     BearyAPI.authEpochDidChange] { // local-first: allow local lifecycle invalidation only
            NotificationCenter.default.addObserver(self, selector: #selector(hierarchicalSourceChanged), name: name, object: nil)
        }


        loadTagSnapshotOrRefresh()
        installBatchSelect()
    }

    private func installBatchSelect() {
        var actions = BearyBatchOperations.standardActions()
        actions[1] = BearyBatchAction(key: "untag",
                                      title: NSLocalizedString("batch.untag", comment: ""),
                                      iconName: "icon_tag")
        let controller = BearyBatchOperations.makeController(
            host: self, actions: actions, allowsSelectAll: true,
            entries: { [weak self] in
                guard let self, self.hierarchySourceIsCurrent else { return [] }
                return self.entries
            },
            visibleRows: { [weak self] in
                guard let self = self, !self.showingSkeleton else { return [] }
                return BearyBatchOperations.tableVisibleRows(
                    tableView: self.tableView, hostView: self.view) { indexPath in
                    indexPath.row < self.entries.count ? self.entries[indexPath.row].id : nil
                }
            },
            contextTag: tag,
            reload: { [weak self] in self?.loadTagSnapshotOrRefresh() })
        batchSelect = controller
        controller.installEntryGesture()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 详情页置顶／取消后回本页：落盘态对齐（syncPinStateFromLocal）。
        if hierarchicalLocalRoute {
            if hierarchicalProof?.current() != true && !loading { loadHierarchicalLocalFirstPage() }
        } else {
            syncPinStateFromLocal()
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        BearyShareImageOptionsViewController.hostDidDisappear(self)
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        responsePicker.presenterWillDisappear()
        lockMenu.leave()
        if isMovingFromParent || isBeingDismissed { batchSelect?.deactivate() }
        // 真正离开本页（pop／modal 关）且本页置顶／归档成功过时，通知容器
        // 刷新时间线（置顶徽标／归档行的时间线侧模型不在本页手里）；
        // 推详情或嵌套标签页盖住本页时不触发（仍在栈内，
        // isMovingFromParent 与 isBeingDismissed 皆为 false）。
        if didChangeEntries && (isMovingFromParent || isBeingDismissed) {
            didChangeEntries = false
            onEntriesChanged?()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // iPad 600 列上限只在宽 ≥821 时激活，其余关掉、列走 750 全宽等式回满屏宽；
        // 状态不变不开关，避免布局循环（Feed 同款）。
        let wantColCap = BearyDesktop.isWide(view.bounds.width)
        if tagColCapConstraint?.isActive != wantColCap {
            tagColCapConstraint?.isActive = wantColCap
        }
        verifyLoadMoreFooterPosition()
        resizeEmptyFooter()
    }

    /// 空态表尾挂载／高重算：空或失败态在位才挂（高＝表高，中心坐
    /// 上三分之一）；两态全藏即摘，不留视口高空白。分页脚部与空态
    /// 表尾互斥（updateLoadMoreFooter 空列表不挂脚部）。
    private func syncEmptyFooter() {
        let showEmpty = emptyStateView.isTargetHidden == false || tagStateView.isTargetHidden == false
        if showEmpty {
            if tableView.tableFooterView !== emptyContainer {
                tableView.tableFooterView = emptyContainer
            }
            resizeEmptyFooter()
        } else if tableView.tableFooterView === emptyContainer {
            tableView.tableFooterView = nil
        }
    }

    private func resizeEmptyFooter() {
        guard tableView.tableFooterView === emptyContainer else { return }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        guard width > 0, tableView.bounds.height > 0 else { return }
        let frame = CGRect(x: 0, y: 0, width: width, height: tableView.bounds.height)
        guard emptyContainer.frame != frame else { return }
        emptyContainer.frame = frame
        tableView.tableFooterView = emptyContainer
    }

    /// 翻页脚部位置自检（标签页第 9 项）：脚部须贴在内容底（contentSize 高 − 脚高）；
    /// 若它盖住了行区（如挂在了内容顶附近），摘下重挂一次、令表按当前内容重算位置。
    /// 每轮数据状态只重挂一次——重挂后仍对不上也不再动手、不成环。
    private func verifyLoadMoreFooterPosition() {
        guard let footer = tableView.tableFooterView, !entries.isEmpty else { return }
        guard footer.frame.height > 0, tableView.contentSize.height > 0 else { return }
        let expectedTop = tableView.contentSize.height - footer.frame.height
        guard abs(footer.frame.minY - expectedTop) > 1 else { return }
        guard !footerPositionRemountAttempted else { return }
        footerPositionRemountAttempted = true
        tableView.tableFooterView = nil
        tableView.tableFooterView = loadMoreFooterView
    }

    private func buildTopBar() {
        view.addSubview(topBarView)
        // 返回钮＋标题在 BearyTopBar 内部已建好并布好约束；本页只钉外框
        //（安全区顶＋左右满宽，高 60 由件内 heightConstraint 定）。
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    @objc private func backButtonTapped() {
        // 嵌套标签页（栈内第 2 层起）先 pop 回上一级标签页；
        // 根页走容器 onBack 关整个标签 modal。
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: BearyMotion.animated(true))
            return
        }
        onBack?()
    }

    /// 详情打开时记下该篇相对视口的位置（行顶相对可见区顶）；不在展示行里时返回 nil。
    /// 与广场／个人页同款，供 SceneDelegate 的详情返回锚点恢复。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard let row = entries.firstIndex(where: { $0.id == entryId }) else { return nil }
        tableView.layoutIfNeeded()
        return tableView.rectForRow(at: IndexPath(row: row, section: 0)).origin.y - tableView.contentOffset.y
    }

    /// 详情关闭时把该篇放回打开时的视口位置；已在原位（±1pt）或不在展示行里时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let row = entries.firstIndex(where: { $0.id == entryId }) else { return }
        tableView.layoutIfNeeded()
        BearyScrollAnchor.restoreDetailReturn(in: tableView, rowTop: tableView.rectForRow(at: IndexPath(row: row, section: 0)).origin.y, viewportOffset: viewportOffset)
    }

    /// 缓存优先首屏：身份确认后先读本标签快照，有快照即先画、后台静默
    /// 刷新；无快照或身份未确认时走旧的全屏转圈首拉。
    private func loadTagSnapshotOrRefresh() {
        if hierarchicalLocalRoute {
            tagCacheBucket = nil
            loadHierarchicalLocalFirstPage()
            return
        }
        guard let ownerBucket = BearyTagCache.confirmedBucket() else {
            loadFirstPage()
            return
        }
        let bucket = BearyTagCache.tagBucket(ownerBucket: ownerBucket, tag: tag)
        tagCacheBucket = bucket
        BearyTagCache.load(bucket: bucket) { [weak self] snap in
            guard let self = self, self.tagCacheBucket == bucket else { return }
            if let snap = snap {
                let head = BearyTagCache.visibleHead(snap.entries)
                if !head.isEmpty {
                    self.entries = self.pinnedFirstOrder(head)
                    self.hasMore = snap.hasMore
                    self.loadFailed = false
                    self.loadMoreFailed = false
                    self.tableView.reloadData()
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                    self.silentRefreshFirstPage()
                    return
                }
            }
            self.loadFirstPage()
        }
    }

    /// 快照已画出后的后台静默刷新：不转圈、不清表，失败静默留快照。
    private func silentRefreshFirstPage() {
        guard !loading else { return }
        loadFirstPage(silent: true)
    }

    /// 切号（SceneDelegate onUserChanged 在 id 真变时广播）：桶一换，内存
    /// 列表立即换桶——新身份有快照即先画＋静默刷新，无快照则清表重拉；
    /// 旧身份的行绝不留给新身份当占位（磁盘旧桶保留、切回可复用，
    /// 与广场 handleFeedUserChanged 同口径）。
    @objc private func handleTagUserChanged() {
        guard isViewLoaded else { return }
        if hierarchicalLocalRoute {
            hierarchicalSourceChanged()
            return
        }
        let bucket = BearyTagCache.tagBucket(ownerBucket: BearyTagCache.bucket(userId: SessionManager.shared.currentUser?.id), tag: tag)
        guard bucket != tagCacheBucket else { return }
        tagCacheBucket = bucket
        lockMenu.leave()
        lockMenu = BearyDiaryLock.LockMenu()
        entries = []
        responsePicker.leave()
        responsePicker = BearyBearResponse.Picker()
        hasMore = true
        loadFailed = false
        loadMoreFailed = false
        tableView.reloadData()
        refreshStateLabel()
        updateLoadMoreFooter()
        loadTagSnapshotOrRefresh()
    }

    @objc private func hierarchicalSourceChanged() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.hierarchicalSourceChanged() }
            return
        }
        guard isViewLoaded, hierarchicalLocalRoute else { return }
        // Revoke the old list synchronously before a fresh local read; a
        // protected, removed or old-owner row cannot linger in this new route.
        hierarchicalLoadGeneration += 1
        hierarchicalProof = nil
        loading = false
        entries = []
        lockMenu.leave()
        responsePicker.leave()
        batchSelect?.deactivate()
        tableView.reloadData()
        if viewIfLoaded?.window != nil { loadHierarchicalLocalFirstPage() }
    }

    private func loadHierarchicalLocalFirstPage() {
        guard hierarchicalLocalRoute, !loading, !BearyScreenshotSeed.isSeedEnabled else { return }
        let owner = BearyBookmarkStore.currentOwner()
        let path = tag
        guard let clear = BearyLocalClearDurableState.captureLocalMutation(),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else {
            loadFailed = true
            hasMore = false
            refreshStateLabel()
            updateLoadMoreFooter()
            return
        }
        hierarchicalLoadGeneration += 1
        let generation = hierarchicalLoadGeneration
        loading = true
        loadFailed = false
        loadMoreFailed = false
        tagStateView.isHidden = true
        emptyStateView.isHidden = true
        updateLoadMoreFooter()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let local = BearyTagStats.strictProjection(accountId: owner.accountId, proof: proof)
            let rows = local?.entries.filter { entry in
                (entry.tags ?? []).contains { BearyTagPath.matches($0, query: path, includeDescendants: false) }
            } ?? []
            DispatchQueue.main.async { [weak self] in
                guard let self, self.hierarchicalLoadGeneration == generation else { return }
                self.loading = false
                guard self.tag == path, BearyBookmarkStore.currentOwner() == owner,
                      BearyLocalClearDurableState.acceptsLocalMutation(clear),
                      proof.current(), let local else {
                    self.hierarchicalProof = nil
                    self.entries = []
                    self.loadFailed = true
                    self.hasMore = false
                    self.tableView.reloadData()
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                    return
                }
                let anchor = self.captureScrollAnchor()
                self.hierarchicalProof = proof
                self.hierarchicalOwner = owner
                self.hierarchicalClear = clear
                self.entries = self.pinnedFirstOrder(rows)
                self.hasMore = !local.complete
                self.loadFailed = !local.complete && rows.isEmpty
                self.loadMoreFailed = !local.complete && !rows.isEmpty
                self.reloadDataPreservingScrollPosition(anchor: anchor)
                self.refreshStateLabel()
                self.updateLoadMoreFooter()
            }
        }
    }

    private func loadFirstPage(silent: Bool = false) {
        if hierarchicalLocalRoute { loadHierarchicalLocalFirstPage(); return }
        // 截图测试种子：只画标签快照，不发首拉——种子态离线必失败，失败态会顶掉快照内容；
        // 静默刷新与首拉都走这里，种子态一律跳过。只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled { return }
        guard !loading else { return }
        loading = true
        firstPageNetworkSucceeded = false
        tagLoadStartedAtMs = Date.nowMs
        loadFailed = false
        loadMoreFailed = false
        updateLoadMoreFooter()
        emptyStateView.isHidden = true
        tagStateView.isHidden = true
        syncEmptyFooter()
        // 首屏改骨架屏：大转圈撤掉；只有表里尚无内容（无快照可画）且非静默
        // 刷新时才出 3 行骨架卡，快照已画出／静默刷新不盖真实内容。
        // 纯本地直接显示（Li 2026-12-16）：首屏不出骨架行，
        // 数据回来直接画；showingSkeleton 恒 false。
        // 本地先行（批2 C，二三轮 D 全量纠正）：后台本地桶聚合
        // 先画，服务器后台并集合并；断网保留纠正后本地行。
        // 只滤暗格、上锁照显（与时间线统一，卡片显泡泡占位）。
        let paintTag = tag
        let paintBucket = tagCacheBucket
        let paintOwner = BearyBookmarkStore.currentOwner()
        let paintMenu = lockMenu.bound(to: paintOwner)
        let paintResponse = responsePicker.bound(to: paintOwner)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let localResult = BearyDiaryBookStore.visibleLocalEntriesWithCompleteness(
                accountId: SessionManager.localAccountId, includingFaceLocked: true)
            let local = localResult.entries.filter { ($0.tags ?? []).contains(paintTag) }
            DispatchQueue.main.async {
                guard let self = self, self.tag == paintTag,
                      self.tagCacheBucket == paintBucket else {
                    // 切号换桶后旧回调作废：释放 loading 并按新桶重拉，
                    // 免首拉被 guard 挡住后 loading 永久卡住。
                    if let self = self {
                        self.loading = false
                        self.loadTagSnapshotOrRefresh()
                    }
                    return
                }
                // 本地完整：首屏以本地为准，不打服务器（本地化第四批）；
                // 不完整才后台并集补旧篇。
                if !localResult.complete {
                    self.fetchTagFirstPageFromServer(silent: silent, paintTag: paintTag)
                } else {
                    self.loading = false
                    self.hasMore = false
                }
                let merged: [Entry]
                if localResult.complete, !self.firstPageNetworkSucceeded {
                    // 本地完整为准整表纠正：本地编辑、进暗格、去
                    // 标签的旧行断网即纠正（含本地已无此标签篇时
                    // 清空旧行）；服务器成功后迟到的本地回调不走
                    // 这里，免盖掉刚并集的服务器行。快照算完后刚插进
                    // 表的新篇（本地快照里还没有）保留。
                    let localIds = Set(local.compactMap { $0.id })
                    let justAdded = self.entries.filter { entry in
                        guard let entryId = entry.id else { return false }
                        return !localIds.contains(entryId)
                            && (entry.updatedAt ?? 0) >= self.tagLoadStartedAtMs
                    }
                    merged = self.pinnedFirstOrder(local + justAdded)
                } else {
                    // 本地不完整（或服务器已成功）只叠加：同 id
                    // 本地 updatedAt 更新者胜（本地编辑纠正旧行），
                    // 本地独有并入，本地缺席的旧行保留（部分集
                    // 缺席不等于已删/已去标签）。
                    var localById: [String: Entry] = [:]
                    for entry in local {
                        if let entryId = entry.id, !entryId.isEmpty, localById[entryId] == nil {
                            localById[entryId] = entry
                        }
                    }
                    let existingIds = Set(self.entries.compactMap { $0.id })
                    let existingNoIdFingerprints = Set(self.entries
                        .filter { ($0.id ?? "").isEmpty }
                        .map { BearyEntrySyncStore.contentFingerprint($0) })
                    let overlaid = self.entries.map { old -> Entry in
                        guard let entryId = old.id, let localEntry = localById[entryId],
                              (localEntry.updatedAt ?? 0) > (old.updatedAt ?? 0) else { return old }
                        return localEntry
                    }
                    let fresh = local.filter { entry in
                        guard let entryId = entry.id, !entryId.isEmpty else {
                            return !existingNoIdFingerprints.contains(
                                BearyEntrySyncStore.contentFingerprint(entry))
                        }
                        return !existingIds.contains(entryId)
                    }
                    merged = self.pinnedFirstOrder(overlaid + fresh)
                }
                // 无变化不重载（签名含 id/指纹/updatedAt/置顶，
                // 只改置顶或标签也算变化）。
                let signature: ([Entry]) -> [String] = { list in
                    list.map {
                        "\($0.id ?? ""):\(BearyEntrySyncStore.contentFingerprint($0)):\($0.updatedAt ?? 0):\($0.pinned ?? 0):\(($0.tags ?? []).joined(separator: ","))"
                    }
                }
                let ownerChanged = self.lockMenu !== paintMenu || self.responsePicker !== paintResponse
                self.lockMenu = paintMenu
                self.responsePicker = paintResponse
                guard ownerChanged || signature(merged) != signature(self.entries) else {
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                    return
                }
                let anchor = self.captureScrollAnchor()
                self.entries = merged
                self.loadFailed = false
                self.reloadDataPreservingScrollPosition(anchor: anchor)
                self.refreshStateLabel()
                self.updateLoadMoreFooter()
            }
        }
    }

    private func fetchTagFirstPageFromServer(silent: Bool, paintTag: String) {
        // 功能本地化续查 14：游客／本地路不打服务器，本地先行已画
        // 本地桶整表为准（本地完整口径由 #3722 覆盖，此处补其余非云路）；
        // 本地整表已全量画出，不留服务端分页。
        if SessionManager.shared.currentUser == nil
            || BearyEntrySync.shared.roadKind(
                for: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == .local {
            loading = false
            hasMore = false
            refreshStateLabel()
            updateLoadMoreFooter()
            return
        }
        BearyAPI.shared.fetchEntries(scope: .tag(tag), limit: Self.pageSize) { [weak self] result in
            // 回包在 URLSession 后台队列（非主线程）：脚部／reload／指示器
            // 都是 UIKit 调用，须先切回主线程（广场／个人页同款口径）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.tag == paintTag else { self.loading = false; return }
                self.loading = false
                let wasShowingSkeleton = self.showingSkeleton
                self.showingSkeleton = false
                switch result {
                case .success(let list):
                    self.firstPageNetworkSucceeded = true
                    // 整表更新前记下首个可见日记，reload 后按它恢复滚动位置。
                    let anchor = self.captureScrollAnchor()
                    // 暗格篇不进标签页（2026-12-09 暗格）：服务端标签
                    // scope 不保证滤暗格，客户端再挡一道（上锁篇留行、
                    // 卡片遮罩，口径同时间线）。
                    // 纯本地口径：快照先画的本地篇是终态，服务端列表只做
                    // 并集补充，不整表覆盖——本地篇服务端可能没有，覆盖
                    // 会让进页先看到的日记约一秒后消失（同回收站修复）。
                    let remoteEntries = BearyCursorPageLoad.dedupedById(list.entries ?? [], id: { $0.id }).filter { !$0.isArchived }
                    // 远端 id 集合取未过滤版：服务端已归档的同 id 篇不能
                    // 被误判本地独有、从快照加回绕过暗格过滤。
                    let remoteIds = Set((list.entries ?? []).compactMap { $0.id })
                    let localOnlyEntries = self.entries.filter { entry in
                        if entry.isArchived { return false }
                        guard let entryId = entry.id else { return true }
                        return !remoteIds.contains(entryId)
                    }
                    self.entries = self.pinnedFirstOrder(remoteEntries + localOnlyEntries)
                    self.hasMore = BearyPagination.hasMoreByPage(count: (list.entries ?? []).count, pageSize: Self.pageSize)
                    // 首拉成功即写盘：按标签分桶的快照只存首屏窗口
                    // （save 内截断为 12 条并修正 hasMore），下次进页先画。
                    BearyTagCache.save(bucket: self.tagCacheBucket, entries: self.entries, hasMore: self.hasMore)
                    self.reloadDataPreservingScrollPosition(anchor: anchor)
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                case .failure:
                    // 游客本地日记：从未登录过的游客标签页直接读本地 −1 桶——
                    // 本地标签点进来能看到本地篇，而不是失败态；
                    // 失败本身不亮失败态（静默刷新失败留快照口径一致）。
                    if SessionManager.shared.currentUser == nil || SessionManager.shared.cloudSessionExpired {
                        let local = BearyEntrySyncStore.loadReadableEntries(accountId: SessionManager.shared.currentUser?.id ?? BearySampleDiaries.guestAccountId, requireCompletionMarker: false) ?? []
                        self.entries = self.pinnedFirstOrder(local.filter { !$0.isArchived && ($0.tags ?? []).contains(self.tag) })
                        self.hasMore = false
                        if wasShowingSkeleton {
                            self.tableView.reloadData()
                        } else {
                            self.reloadDataPreservingScrollPosition(anchor: self.captureScrollAnchor())
                        }
                        self.refreshStateLabel()
                        self.updateLoadMoreFooter()
                        return
                    }
                    // 静默刷新失败留快照、不亮失败态；本地/快照已有行
                    // 时首拉失败也不亮失败态（批2 C）。
                    if !silent && self.entries.isEmpty {
                        self.loadFailed = true
                    }
                    // 骨架曾出过时须整表重载，否则 3 行骨架会一直留在失败态后。
                    if wasShowingSkeleton {
                        self.tableView.reloadData()
                    }
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                }
            }
        }
    }

    private func loadMore() {
        if hierarchicalLocalRoute { loadHierarchicalLocalFirstPage(); return }
        // 分页游标取已加载里最旧一篇（置顶区在列表最前，尾行不再
        // 恒为最旧；全置顶时尾行是置顶时间最旧者、非创建时间最旧者）。
        guard !loading, hasMore,
              let last = entries.min(by: { a, b in
                  if (a.createdAt ?? 0) != (b.createdAt ?? 0) { return (a.createdAt ?? 0) < (b.createdAt ?? 0) }
                  return (a.id ?? "") < (b.id ?? "")
              }) else { return }
        loading = true
        loadMoreFailed = false
        updateLoadMoreFooter()
        // 功能本地化续查 14：游客／本地路翻页读本地存档切页，不打服务器；
        // 本地切不到即到底（localOnly），不亮重试脚部。
        if SessionManager.shared.currentUser == nil
            || BearyEntrySync.shared.roadKind(
                for: SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == .local {
            loadMoreFromLocalArchive(cursor: last, localOnly: true)
            return
        }
        BearyAPI.shared.fetchEntries(scope: .tag(tag), limit: Self.pageSize, before: last.createdAt, beforeId: last.id) { [weak self] result in
            // 回包在 URLSession 后台队列（非主线程）：脚部／插行／reload
            // 都是 UIKit 调用，须先切回主线程（广场／个人页同款口径）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let list):
                    self.loading = false
                    // 暗格篇不进标签页（同首拉口径）；hasMore 仍按原始
                    // 页宽算，滤掉暗格不误判到底。
                    let rawPage = list.entries ?? []
                    let page = rawPage.filter { !$0.isArchived }
                    // 页间可能重叠（含此前离线本地页）：按日记 ID 去重，
                    // 只追加本页没出现过的新篇。
                    var seenIds = Set(self.entries.compactMap { $0.id })
                    let fresh = BearyCursorPageLoad.fresh(page, id: { $0.id }, seen: &seenIds)
                    self.hasMore = BearyPagination.hasMoreByPage(count: rawPage.count, pageSize: Self.pageSize)
                    self.appendTagPage(fresh)
                case .failure:
                    // 本地化批3支9：翻页失败先按尾条游标从本地存档切一页
                    // （快照只有首屏 12/36 条，离线往下翻靠存档按标签过滤
                    // 切页），切不到才亮脚部重试。读盘期间 loading 保持
                    // true，防 willDisplay 重复触发。
                    self.loadMoreFromLocalArchive(cursor: last)
                }
            }
        }
    }

    /// 标签翻页一页落表（在线页与离线本地页共用）：新页置顶篇并入
    /// 顶部置顶区、其余追加尾部，只插新行；表行数与模型对不上时
    /// 整表重载并恢复滚动锚点。置顶新行插在屏外顶部时系统保持
    /// 可见内容位置，不拽滚动（真机待验，见 NOTES）。
    private func appendTagPage(_ fresh: [Entry]) {
        updateLoadMoreFooter()
        guard !fresh.isEmpty else { return }
        let anchor = captureScrollAnchor()
        let oldCount = entries.count
        let oldIds = Set(entries.compactMap { $0.id })
        entries = pinnedFirstOrder(entries + fresh)
        let freshIds = Set(fresh.compactMap { $0.id })
        let insertPaths = entries.indices
            .filter { entries[$0].id.map { freshIds.contains($0) } ?? false }
            .map { IndexPath(row: $0, section: 0) }
        // 新页 id 须齐全、页内不重、且不与旧行相交，插行路径才
        // 一一对应新行（只比数量会把旧同 id 行误选成插入行）。
        guard fresh.allSatisfy({ $0.id != nil }),
              freshIds.count == fresh.count,
              freshIds.isDisjoint(with: oldIds),
              insertPaths.count == fresh.count else {
            // 新页有无 id／重 id 篇，插行计数对不齐：整表对齐保锚点。
            reloadDataPreservingScrollPosition(anchor: anchor)
            updateLoadMoreFooter()
            return
        }
        BearyLoadingUX.appendRowsIfConsistent(tableView: tableView, oldCount: oldCount, insert: {
            // 只插新行：旧 cell 不重建，头像/图片不闪。
            self.tableView.insertRows(at: insertPaths, with: BearyMotion.rowAnimation)
        }, fallback: {
            // 表行数与模型对不上时才整表重载，并按首个可见日记恢复滚动。
            self.reloadDataPreservingScrollPosition(anchor: anchor)
        })
        updateLoadMoreFooter()
    }

    /// 服务端翻页失败后的本地存档切页：账号桶为登录账号、从未登录的
    /// 游客为 -1 桶；登录过又退出的身份不读 -1。按本标签过滤、暗格篇
    /// 不进标签页（同首拉口径），上锁篇留行走卡片遮罩。本地切到篇即
    /// 按成功落表；切不到才走原脚部重试态，hasMore 不动、联网后仍可
    /// 重试服务端续拉并按 id 去重合并。
    private func loadMoreFromLocalArchive(cursor last: Entry, localOnly: Bool = false) {
        let accountId: Int? = SessionManager.shared.currentUser?.id
            ?? BearyEntrySyncStore.localBucketAccountId
        guard let accountId = accountId,
              let cursorCreatedAt = last.createdAt,
              let cursorId = last.id, !cursorId.isEmpty else {
            loading = false
            loadMoreFailed = true
            updateLoadMoreFooter()
            return
        }
        let seenIds = Set(entries.compactMap { $0.id })
        let tag = self.tag
        let bucket = tagCacheBucket
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let page = BearyEntrySyncStore.localArchivePage(
                accountId: accountId,
                beforeCreatedAt: cursorCreatedAt, beforeId: cursorId,
                limit: Self.pageSize, seenIds: seenIds,
                include: { !$0.isArchived && ($0.tags ?? []).contains(tag) })
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 读盘期间切号（桶已换）：新身份的加载自有 loading 标记，
                // 本地页直接作废、不碰标记与表。
                guard self.tagCacheBucket == bucket else { return }
                self.loading = false
                // 列表已换（尾条不是发起游标）：本地页作废，不动模型与表。
                let currentAccountId: Int? = SessionManager.shared.currentUser?.id
                    ?? BearyEntrySyncStore.localBucketAccountId
                guard currentAccountId == accountId,
                      self.entries.contains(where: { $0.id == cursorId }) else { return }
                guard let page = page, !page.entries.isEmpty else {
                    if localOnly {
                        // 非云路本地切不到即到底，不亮重试脚部。
                        self.hasMore = false
                        self.loadMoreFailed = false
                        self.updateLoadMoreFooter()
                        return
                    }
                    // 翻页失败亮脚部重试态：已有内容可看，不弹 toast；
                    // 点脚部“加载失败，重试”再拉一次，下一轮滑到底也会再试。
                    self.loadMoreFailed = true
                    self.updateLoadMoreFooter()
                    return
                }
                self.loadMoreFailed = false
                // 完整存档切到底才关 hasMore；半截盘切完保留，
                // 联网后下一次翻页走服务端、按 id 去重合并。
                self.hasMore = !page.exhaustedArchive
                self.appendTagPage(page.entries)
            }
        }
    }

    /// 翻页脚部（首页同款 BearyLoadMoreFooterView）：加载中三点、
    /// 失败可点重试、到底亮结束标记（与时间线／搜索／地图同口径）。
    /// 首屏加载／空列表时不挂脚部。
    /// 只改翻页失败展示，不动翻页触发逻辑（willDisplay 倒数第 3 行预取）与数据。
    private func updateLoadMoreFooter() {
        // 脚部状态重算 = 新一轮数据状态，位置重挂守卫清零。
        footerPositionRemountAttempted = false
        let state: BearyLoadMoreFooterView.State = {
            if entries.isEmpty { return .hidden }
            if loading { return .loading }
            if loadMoreFailed { return .failed }
            if !hasMore { return .end }
            return .hidden
        }()
        loadMoreFooterView.setState(state)
        guard state != .hidden else {
            // 空态表尾在位时不摘（空列表脚部本就 hidden，摘了空态就没了）。
            if tableView.tableFooterView != nil, tableView.tableFooterView !== emptyContainer {
                tableView.tableFooterView = nil
            }
            return
        }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        loadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        if tableView.tableFooterView !== loadMoreFooterView {
            tableView.tableFooterView = loadMoreFooterView
        }
    }

    private func retryLoadMore() {
        loadMore()
    }

    /// 整表 reload 前的首个可见锚点：日记 ID + 该行顶缘到视口顶的距离。
    private struct ScrollAnchor {
        let entryId: String
        let topOffset: CGFloat
    }

    private func captureScrollAnchor() -> ScrollAnchor? {
        guard let first = tableView.indexPathsForVisibleRows?.min(by: { $0.row < $1.row }),
              first.row >= 0, first.row < entries.count,
              let entryId = entries[first.row].id else { return nil }
        let rect = tableView.rectForRow(at: first)
        return ScrollAnchor(entryId: entryId, topOffset: rect.minY - tableView.contentOffset.y)
    }

    /// 整表 reload 后按锚点日记恢复滚动位置（找不到锚点日记时不动）。
    private func reloadDataPreservingScrollPosition(anchor: ScrollAnchor?) {
        tableView.reloadData()
        guard let anchor = anchor,
              let row = entries.firstIndex(where: { $0.id == anchor.entryId }) else { return }
        tableView.layoutIfNeeded()
        let rect = tableView.rectForRow(at: IndexPath(row: row, section: 0))
        let offsetY = BearyScrollAnchor.clampedOffsetY(in: tableView, rowTop: rect.minY, viewportOffset: anchor.topOffset, contentInset: tableView.adjustedContentInset)
        tableView.setContentOffset(CGPoint(x: 0, y: offsetY), animated: false)
    }

    private func refreshStateLabel() {
        if loadFailed && entries.isEmpty {
            // 失败态与空态同走统一 BearyStateView（失败带副文案＋重试钮，
            // 空态只有图标＋一行标题），同位互斥。
            tagStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString(hierarchicalLocalRoute ? "tag.local_source_incomplete" : "common.network_unstable", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.loadFirstPage() })
            tagStateView.isHidden = false
            emptyStateView.isHidden = true
        } else if entries.isEmpty {
            tagStateView.isHidden = true
            emptyStateView.isHidden = false
        } else {
            tagStateView.isHidden = true
            emptyStateView.isHidden = true
        }
        syncEmptyFooter()
    }

    /// 引用卡点按：只给引用 id，先拉单篇再进详情；拉失败 toast，不进空详情。
    private func openQuotedEntry(quoteId: String, isOriginalSourceCurrent: (() -> Bool)? = nil) {
        guard hierarchySourceIsCurrent, isOriginalSourceCurrent?() != false else { return }
        // 本地先行：本地桶有此篇（非暗格）直接进详情，不拉服务器。
        if let local = BearyEntrySyncStore.loadEntries(
            accountId: SessionManager.localAccountId, byIds: [quoteId])?
            .first(where: { $0.id == quoteId && !$0.isArchived }) {
            guard isOriginalSourceCurrent?() != false else { return }
            onOpenEntry?(local)
            return
        }
        BearyAPI.shared.fetchEntry(id: quoteId) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, isOriginalSourceCurrent?() != false else { return }
                switch result {
                case .success(let entry):
                    self.onOpenEntry?(entry)
                case .failure:
                    BearyToast.show(in: self.view, message: NSLocalizedString("common.load_failed", comment: ""))
                }
            }
        }
    }

    /// 本页卡片接线（与首页 wireCell 同款回调集；表情添加不在本页做，
    /// 点表情加号进详情页）。
    /// 卡片 ⋯ 菜单：共用 BearyDiaryMoreMenu，与时间线／详情同一份
    /// 8 行带图标菜单（暗格走隐私页，不再一键直达）。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry, at indexPath: IndexPath) {
        // 2026-12-06 本地优先收窄：作者行点按不再跳他人页（只剩本人页，
        // 详情页 authorTapped 的本人分支本就直接 return）；本页不接 onAuthorTapped。
        // Resolve against the controller's current model. Never capture a
        // locked diary in a callback owned by a reusable cell.
        let binding = entry.cardCallbackBinding
        let exactHierarchy = hierarchicalLocalRoute
        let boundGeneration = hierarchicalLoadGeneration
        let boundOwner = hierarchicalOwner
        let boundClear = hierarchicalClear
        let boundProof = hierarchicalProof
        let resolveHierarchy: () -> Entry? = { [weak self, weak cell] in
            guard let self, let cell, self.hierarchicalLocalRoute,
                  self.hierarchicalLoadGeneration == boundGeneration,
                  self.hierarchySourceIsCurrent,
                  boundOwner == BearyBookmarkStore.currentOwner(),
                  BearyLocalClearDurableState.acceptsLocalMutation(boundClear),
                  boundProof?.current() == true,
                  let current = cell.currentEntry,
                  BearyEntrySyncStore.sameDisplayedRow(current, entry),
                  let id = entry.id else { return nil }
            let rows = self.entries.filter { $0.id == id }
            guard rows.count == 1, let exact = rows.first,
                  exact.isContentExposable, BearyEntrySyncStore.sameDisplayedRow(exact, entry) else { return nil }
            return exact
        }
        let resolve: () -> Entry? = { [weak self] in
            guard let self else { return nil }
            if exactHierarchy { return resolveHierarchy() }
            guard binding.isFaceLocked else { return binding }
            guard let id = binding.id else { return nil }
            return self.entries.first {
                $0.id == id && $0.isFaceLocked && $0.faceLockedAt == binding.faceLockedAt
            }
        }
        cell.onQuoteSelected = { [weak self] quoteId in
            guard !exactHierarchy || resolveHierarchy() != nil else { return }
            self?.openQuotedEntry(quoteId: quoteId,
                isOriginalSourceCurrent: exactHierarchy ? { resolveHierarchy() != nil } : nil)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            guard let entry = resolve(), !BearyDiaryLock.isLockedUnrevealed(entry: entry) else { return }
            self?.onOpenEntry?(entry)
        }
        let proof = BearyEntrySyncStore.LockCardProof(entry, binding: binding, row: indexPath.row,
                                                       generation: cell.lockBlurView.menuGeneration)
        cell.onMoreRequested = { [weak self, weak lockMenu, weak cell] callback, _ in
            guard let self = self else { return }
            guard let lockMenu, self.lockMenu === lockMenu, let cell,
                  !exactHierarchy || resolveHierarchy() != nil else { return }
            guard cell.lockBlurView.consumeMenuPress() else {
                BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                return
            }
            let entry: Entry
            if binding.isFaceLocked || callback.isFaceLocked {
                guard !self.showingSkeleton,
                      BearyDiaryLock.LockMenu.currentCard(cell, in: self.tableView, at: indexPath),
                      let exact = proof?.resolve(self.entries, at: indexPath.row,
                          generation: cell.lockBlurView.menuGeneration, callback: callback) else {
                    BearyDiaryLock.LockMenu.refreshAfterRejectedTap(in: self.tableView)
                    return
                }
                entry = exact
            } else if exactHierarchy {
                guard let exact = resolveHierarchy() else { return }
                entry = exact
            } else {
                entry = binding
            }
            let handleLockToggle = lockMenu.handler(for: entry, isCurrent: { [weak self] source in
                guard let self, self.viewIfLoaded?.window != nil else { return false }
                if exactHierarchy {
                    guard let exact = resolveHierarchy(), BearyEntrySyncStore.sameDisplayedRow(exact, source)
                    else { return false }
                }
                if source.isFaceLocked {
                    return !self.showingSkeleton && self.entries.indices.contains(indexPath.row) &&
                        BearyEntrySyncStore.sameDisplayedRow(self.entries[indexPath.row], source)
                }
                return self.entries.contains { $0.id == source.id && BearyEntrySyncStore.sameDisplayedRow($0, source) }
            }, completion: { [weak self] updated in
                guard !exactHierarchy || resolveHierarchy() != nil else { return }
                self?.applyLockChange(updated, original: entry)
            })
            let originalGroups = BearyDiaryMoreMenu.groupedActions(for: entry, in: self, config: BearyDiaryMoreMenu.Config(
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
            // The shared menu includes bookmark as well as configured
            // actions. Gate the whole returned action list at execution time.
            let groups = exactHierarchy ? originalGroups.map { group in
                group.map { action -> BoundMenuAction in
                    guard let handler = action.handler else { return action }
                    return BoundMenuAction(title: action.title, subtitle: action.subtitle,
                        style: action.style, handler: {
                            guard let live = resolveHierarchy(),
                                  BearyEntrySyncStore.sameDisplayedRow(live, entry) else { return }
                            handler()
                        }, isEnabled: action.isEnabled, isSelected: action.isSelected,
                        iconName: action.iconName, iconTintColor: action.iconTintColor,
                        prefersRoomyActions: action.prefersRoomyActions)
                }
            } : originalGroups
            // 审计-时间线同款守卫：已有弹窗时不叠页。
            guard presentedViewController == nil else { return }
            BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)
        }
        cell.onEmoteChanged = { [weak self] original, saved in
            guard !exactHierarchy || resolveHierarchy() != nil else { return }
            guard let self, let index = self.entries.firstIndex(where: {
                $0.id == original.id && BearyEntrySyncStore.sameDisplayedRow($0, original)
            }) else { return }
            self.entries[index] = saved
            let path = IndexPath(row: index, section: 0)
            if let visible = self.tableView.cellForRow(at: path) as? BearyDiaryCardCell,
               let current = visible.currentEntry, BearyEntrySyncStore.sameDisplayedRow(current, original) {
                visible.syncInteraction(entry: saved, interactionDisabled: visible.profileDisabled, animatedEmoteLayout: true)
            }
        }
        cell.responsePicker = responsePicker
        cell.onEmoteAddRequested = { [weak self, weak cell] intent in
            guard let self, let apply = cell?.onEmoteChanged,
                  !exactHierarchy || resolveHierarchy() != nil else { return }
            self.responsePicker.present(intent, from: self, matches: { [weak self] in
                guard !exactHierarchy || resolveHierarchy() != nil else { return false }
                return self?.entries.contains(where: { intent.matches($0) }) == true
            }, apply: { saved in apply(intent.entry, saved) })
        }
        cell.onEmoteFailed = { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
        }
        cell.onRequireLogin = { [weak self] in
            self?.onRequireLogin?()
        }
        cell.onTagTapped = { [weak self] tappedTag in
            guard let self = self, tappedTag.lowercased() != self.tag.lowercased() else { return }
            if exactHierarchy {
                guard let exact = resolveHierarchy(), (exact.tags ?? []).contains(where: {
                    BearyTagPath.key($0) == BearyTagPath.key(tappedTag)
                }) else { return }
            }
            let next = BearyTagEntriesViewController(tag: tappedTag)
            next.onOpenEntry = self.onOpenEntry
            next.onRequireLogin = self.onRequireLogin
            next.onBack = self.onBack
            // 菜单回调照抄本页接线（编辑／刷新不绑页，直接转发；删除绑页，
            // 故只转发容器给本页的那份闭包——嵌套页删行时按父页摘行，
            // 嵌套页自身行待下拉刷新／重进时对齐，见 SUMMARY）。
            next.onEditEntry = self.onEditEntry
            next.onDeleteEntry = self.onDeleteEntry
            next.onEntriesChanged = self.onEntriesChanged
            next.onRestoreSnapshotToEditor = self.onRestoreSnapshotToEditor
            next.onVaultChanged = self.onVaultChanged
            self.navigationController?.pushViewController(next, animated: BearyMotion.animated(true))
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

    /// 详情页置顶后回本页对齐：详情置顶只通知时间线（容器接线），
    /// 本页模型里的置顶字段靠落盘态同步——回页时（pop 转场中）瞬时
    /// 对齐顺序与标记，不在转场上叠飞行动画；滚动锚点按篇恢复，
    /// 详情返回锚点随后按新位置落位。无变化不碰表。
    private func syncPinStateFromLocal() {
        guard !entries.isEmpty, !showingSkeleton else { return }
        let accountId = SessionManager.shared.currentUser?.id ?? -1
        let localById = Dictionary(
            BearyDiaryBookStore.localEntries(accountId: accountId)
                .compactMap { entry in entry.id.map { ($0, entry) } },
            uniquingKeysWith: { first, _ in first })
        var changed = false
        for index in entries.indices {
            guard let entryId = entries[index].id, let local = localById[entryId] else { continue }
            if entries[index].pinned != local.pinned || entries[index].pinnedAt != local.pinnedAt {
                entries[index].pinned = local.pinned
                entries[index].pinnedAt = local.pinnedAt
                changed = true
            }
        }
        guard changed else { return }
        let anchor = captureScrollAnchor()
        entries = pinnedFirstOrder(entries)
        reloadDataPreservingScrollPosition(anchor: anchor)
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
            refreshStateLabel()
            updateLoadMoreFooter()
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
        refreshStateLabel()
        updateLoadMoreFooter()
        return BearyChromeViewController.ListPageDeleteRemoval(restore: { [weak self] in
            guard let self = self, !self.entries.contains(where: { $0.id == entryId }) else { return }
            let at = min(index, self.entries.count)
            self.entries.insert(entry, at: at)
            self.tableView.insertRows(at: [IndexPath(row: at, section: 0)], with: BearyMotion.rowAnimation)
            self.refreshStateLabel()
            self.updateLoadMoreFooter()
        })
    }
}

extension BearyTagEntriesViewController: UITableViewDataSource, UITableViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        BearySealedMotion.shared.scrolled(tableView)
    }


    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        // 首拉未回包时先出 3 行骨架卡（与真实卡片同布局）。
        if showingSkeleton {
            return skeletonRowCount
        }
        return entries.count
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        if showingSkeleton {
            return indexPath.row % 2 == 0 ? BearySkeletonCell.estimatedHeightWithImage : BearySkeletonCell.estimatedHeightWithoutImage
        }
        // 固定 estimatedRowHeight 240 与真实卡高（纯文字约 150、有图 400+）差近
        // 200pt，滚动中 contentSize 不断修正会漂移；与首页同款，按模型逐行估算。
        guard indexPath.row >= 0, indexPath.row < entries.count else { return 240 }
        let entry = entries[indexPath.row]
        let expanded = BearyDiaryCardCell.expandedEntryIds.contains(entry.id ?? "")
        return BearyDiaryCardCell.estimatedCardHeight(for: entry, mode: .feed, expanded: expanded, firstRow: false, tableWidth: estimationTableWidth(using: tableView))
    }

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按窗口宽／trait 默认列宽回落
    /// （iPad 600 列上限只在布局后体现在 bounds 上，布局前回落值会偏大，
    /// 估算行数偏少，真实布局后自动修正，不影响可见行）。
    private func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return bearyFallbackWidth(for: view)
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        // 首屏骨架行（扫光在 cell 内自启动，减动效静态）。
        // 高矮搭配：0/2 行带图 370pt、1 行无图 154pt，夹住真实卡片高度区间。
        if showingSkeleton {
            if let cell = tableView.dequeueReusableCell(withIdentifier: BearySkeletonCell.reuseIdentifier) as? BearySkeletonCell {
                cell.configure(showsImage: indexPath.row % 2 == 0)
                return cell
            }
            let cell = BearySkeletonCell(style: .default, reuseIdentifier: BearySkeletonCell.reuseIdentifier)
            cell.configure(showsImage: indexPath.row % 2 == 0)
            return cell
        }
        guard hierarchySourceIsCurrent, entries.indices.contains(indexPath.row),
              let cell = tableView.dequeueReusableCell(withIdentifier: "BearyDiaryCardCell", for: indexPath) as? BearyDiaryCardCell else {
            return UITableViewCell()
        }
        let entry = entries[indexPath.row]
        cell.configure(with: entry)
        cell.showListPaper(for: entry)
        wireCell(cell, entry: entry, at: indexPath)
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < entries.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if batchSelect?.isActive == true { tableView.deselectRow(at: indexPath, animated: false); return }
        tableView.deselectRow(at: indexPath, animated: true)
        // 骨架行点按不进详情（此时 entries 为空，越界会崩）。
        guard hierarchySourceIsCurrent, !showingSkeleton, indexPath.row >= 0, indexPath.row < entries.count else { return }
        let cell = tableView.cellForRow(at: indexPath) as? BearyDiaryCardCell
        BearyDiaryLock.withTappedFoam(cell?.lockBlurView) {
            onOpenEntry?(entries[indexPath.row])
        }
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        if hierarchySourceIsCurrent, !showingSkeleton {
            batchSelect?.installAccessibilityEntry(on: cell, entryID: (cell as? BearyDiaryCardCell)?.currentEntry?.id)
        }
        // 倒数第 3 行预取下一页（与首页同款分页口径）。
        if !hierarchicalLocalRoute, indexPath.row == entries.count - 3 {
            loadMore()
        }
    }
}

/// 标签页磁盘快照（原 BearyFeedCache 的标签分桶，广场页随本地版删除后收归此处）：
/// 桶按账号＋标签隔离，文件名沿用 beary_feed_cache_ 前缀，旧安装的快照继续可读、可清。
/// 只存有效公开篇（visibleHead）；快照上限沿用原 feed 缓存的扩容口径（默认 36）。
enum BearyTagCache {
    private static let filePrefix = "beary_feed_cache_"

    struct Snapshot: Codable {
        var savedAt: TimeInterval
        var entries: [Entry]
        var hasMore: Bool
    }

    static func bucket(userId: Int?) -> String {
        if let id = userId { return "\(id)" }
        return "local"
    }

    static func lastKnownUserId() -> Int? {
        let v = UserDefaults.standard.integer(forKey: BearyLocalBucket.lastUserIdKey)
        return v == 0 ? nil : v
    }

    static func confirmedBucket() -> String? {
        if let id = SessionManager.shared.currentUser?.id { return bucket(userId: id) }
        if SessionManager.shared.identityResolved { return bucket(userId: nil) }
        if lastKnownUserId() != nil { return nil }
        return bucket(userId: nil)
    }

    static func tagBucket(ownerBucket: String, tag: String) -> String {
        let encoded = tag.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return ownerBucket + "-tag-" + encoded
    }

    static func visibleHead(_ entries: [Entry]) -> [Entry] {
        // 暗格篇不进标签快照渲染（旧快照同滤；上锁篇留行走卡片遮罩）。
        return entries.filter { $0.id != nil && !$0.id!.isEmpty && $0.isPublic == true && !$0.isArchived }
    }

    private static let snapshotExpansionFlagKey = "beary.feed.snapshotExpansionEnabled"
    static var isSnapshotExpansionEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: snapshotExpansionFlagKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: snapshotExpansionFlagKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: snapshotExpansionFlagKey) }
    }
    static let snapshotEntryLimitExpanded = 36
    static let snapshotEntryLimitLegacy = 12
    static var snapshotEntryLimit: Int {
        return isSnapshotExpansionEnabled ? snapshotEntryLimitExpanded : snapshotEntryLimitLegacy
    }

    private static let ioQueue = DispatchQueue(label: "beary.tagCache.io", qos: .utility)

    private static let generationLock = NSLock()
    private static var generations: [String: UInt64] = [:]

    private static func generation(for bucket: String) -> UInt64 {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generations[bucket] ?? 0
    }

    private static func bumpGeneration(for bucket: String) {
        generationLock.lock()
        generations[bucket, default: 0] += 1
        generationLock.unlock()
    }

    private static func fileURL(bucket: String) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    static func load(bucket: String, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = BearyJSON.decoder
                snap = try? decoder.decode(Snapshot.self, from: data)
            }
            // 旧快照是服务端副本：读盘时叠当前上锁／暗格态，首帧遮罩
            // 就在、暗格篇被 visibleHead 滤掉（见 BearyDiaryLock）。
            if var loaded = snap {
                loaded.entries = BearyDiaryLock.overlayLocalPrivacyState(
                    loaded.entries, accountId: BearyDiaryLock.currentAccountId)
                snap = loaded
            }
            let result = capturedGeneration == generation(for: bucket) ? snap : nil
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func save(bucket: String?, entries: [Entry], hasMore: Bool) {
        guard let bucket = bucket, !bucket.isEmpty else { return }
        let head = visibleHead(entries)
        let capped = Array(head.prefix(snapshotEntryLimit))
        let storedHasMore = hasMore || head.count > snapshotEntryLimit
        let snap = Snapshot(savedAt: Date().timeIntervalSince1970, entries: capped, hasMore: storedHasMore)
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            guard capturedGeneration == generation(for: bucket) else { return }
            guard let url = fileURL(bucket: bucket) else { return }
            let encoder = BearyJSON.encoder
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try? data.writeAtomically(to: url)
        }
    }

    static func purge(bucket: String) {
        bumpGeneration(for: bucket)
        ioQueue.async {
            guard let url = fileURL(bucket: bucket) else { return }
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func purgeTagBuckets(userId: Int?) {
        let prefix = filePrefix + bucket(userId: userId) + "-tag-"
        guard let base = BearyPaths.appSupport else { return }
        let names = FileManager.default.fileNames(in: base)
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let bucketName = String(name.dropFirst(filePrefix.count).dropLast(".json".count))
            purge(bucket: bucketName)
        }
    }
}
