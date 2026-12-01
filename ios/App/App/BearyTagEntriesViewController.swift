import UIKit

// ===== 标签聚合页（2026-11-18 标签完整版）=====
// 卡片上点标签进来：该标签的日记列表，复用首页列表同款卡片
// （BearyDiaryCardCell 首页模式）与同款分页口径（20/页、before 游标、
// 倒数第 3 行预取下一页）。⋯ 菜单与表情添加不在本页做——点 ⋯ 或表情
// 加号、行点按都进详情页（完整菜单在详情页）；分享走系统分享单（只分享正文）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyTagEntriesViewController: UIViewController {

    var tag: String

    /// 行点按／图片／九宫格／引用卡进详情（容器接线：首页 onEntrySelected、个人页 onOpenEntry）。
    var onOpenEntry: ((Entry) -> Void)?
    /// 作者头像／昵称点按进个人页。
    var onOpenUser: ((Int) -> Void)?
    /// 未登录时点赞/收藏等互动走游客登录门（容器接线）。
    var onRequireLogin: (() -> Void)?
    /// 根页顶栏返回走容器（关整个标签 modal）；嵌套标签页的返回由本页
    /// 先 pop，不走到这里（见 backButtonTapped）。
    var onBack: (() -> Void)?

    private var entries: [Entry] = []
    private var loading = false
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
    private let stateLabel = UILabel()

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；Feed 同款）。
    private var tagColCapConstraint: NSLayoutConstraint?

    /// 自有顶栏（本页只进 SceneDelegate 的标签 modal nav，系统导航栏隐藏；
    /// 与个人页 modal 顶栏同款：44pt＋返回钮＋居中标题）。
    private let topBarView: UIView = {
        let viewValue = UIView()
        viewValue.translatesAutoresizingMaskIntoConstraints = false
        viewValue.backgroundColor = BearyColors.surface1
        return viewValue
    }()

    private lazy var topBackButton: UIButton = {
        let buttonValue = UIButton(type: .system)
        buttonValue.translatesAutoresizingMaskIntoConstraints = false
        buttonValue.setImage(BearyIconImages.image(named: "icon_back", pointSize: 24), for: .normal)
        buttonValue.tintColor = BearyColors.ink
        buttonValue.accessibilityLabel = "返回"
        buttonValue.addTarget(self, action: #selector(backButtonTapped), for: .touchUpInside)
        buttonValue.bearyAddPressFeedback()
        return buttonValue
    }()

    private let topTitleLabel: UILabel = {
        let labelValue = UILabel()
        labelValue.translatesAutoresizingMaskIntoConstraints = false
        labelValue.font = BearyDynamicType.cappedFont(for: UIFont.systemFont(ofSize: 17, weight: .bold))
        labelValue.adjustsFontForContentSizeCategory = true
        labelValue.textColor = BearyColors.ink
        labelValue.textAlignment = .center
        return labelValue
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
        title = "#" + tag
        topTitleLabel.text = "#" + tag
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
        tableView.register(BearySkeletonCell.self, forCellReuseIdentifier: BearySkeletonCell.reuseIdentifier)
        view.addSubview(tableView)

        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = UIFont.systemFont(ofSize: 15)
        stateLabel.textColor = BearyColors.gray
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 0
        stateLabel.isHidden = true
        let retryTap = UITapGestureRecognizer(target: self, action: #selector(stateLabelTapped))
        stateLabel.addGestureRecognizer(retryTap)
        stateLabel.bearyAddRowPressFeedback()
        stateLabel.isUserInteractionEnabled = true
        view.addSubview(stateLabel)

        // iPad 600 列上限（Feed 同款）：宽 ≥821 时 600 居中，≤820 全宽；
        // 上限只在 ≥821 激活，开关在 viewDidLayoutSubviews。
        let tagColWidth = tableView.widthAnchor.constraint(equalTo: view.widthAnchor)
        tagColWidth.priority = .defaultHigh
        let tagColCap = tableView.widthAnchor.constraint(lessThanOrEqualToConstant: 600)
        tagColCapConstraint = tagColCap
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            tableView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor),
            tableView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tagColCap,
            tagColWidth,

            stateLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stateLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stateLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xl),
            stateLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xl),
        ])

        loadMoreFooterView.onRetry = { [weak self] in self?.retryLoadMore() }

        NotificationCenter.default.addObserver(self, selector: #selector(handleTagUserChanged), name: .bearyUserDidChange, object: nil)

        loadTagSnapshotOrRefresh()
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
        topBarView.addSubview(topBackButton)
        topBarView.addSubview(topTitleLabel)
        NSLayoutConstraint.activate([
            topBarView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBarView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBarView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBarView.heightAnchor.constraint(equalToConstant: 44),
            topBackButton.leadingAnchor.constraint(equalTo: topBarView.leadingAnchor, constant: BearySpace.lg),
            topBackButton.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
            topBackButton.widthAnchor.constraint(equalToConstant: 44),
            topBackButton.heightAnchor.constraint(equalToConstant: 44),
            topTitleLabel.centerXAnchor.constraint(equalTo: topBarView.centerXAnchor),
            topTitleLabel.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
            topTitleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: topBackButton.trailingAnchor, constant: 8),
            topTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: topBarView.trailingAnchor, constant: -BearySpace.lg),
        ])
    }

    @objc private func backButtonTapped() {
        // 嵌套标签页（栈内第 2 层起）先 pop 回上一级标签页；
        // 根页走容器 onBack 关整个标签 modal。
        if let nav = navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: true)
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
        guard let ownerBucket = BearyFeedCache.confirmedBucket() else {
            loadFirstPage()
            return
        }
        let bucket = BearyFeedCache.tagBucket(ownerBucket: ownerBucket, tag: tag)
        tagCacheBucket = bucket
        BearyFeedCache.load(bucket: bucket) { [weak self] snap in
            guard let self = self, self.tagCacheBucket == bucket else { return }
            if let snap = snap {
                let head = BearyFeedCache.visibleHead(snap.entries)
                if !head.isEmpty {
                    self.entries = head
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
        let bucket = BearyFeedCache.tagBucket(ownerBucket: BearyFeedCache.bucket(userId: SessionManager.shared.currentUser?.id), tag: tag)
        guard bucket != tagCacheBucket else { return }
        tagCacheBucket = bucket
        entries = []
        hasMore = true
        loadFailed = false
        loadMoreFailed = false
        tableView.reloadData()
        refreshStateLabel()
        updateLoadMoreFooter()
        loadTagSnapshotOrRefresh()
    }

    private func loadFirstPage(silent: Bool = false) {
        guard !loading else { return }
        loading = true
        loadFailed = false
        loadMoreFailed = false
        updateLoadMoreFooter()
        stateLabel.isHidden = true
        // 首屏改骨架屏：大转圈撤掉；只有表里尚无内容（无快照可画）且非静默
        // 刷新时才出 3 行骨架卡，快照已画出／静默刷新不盖真实内容。
        if !silent && entries.isEmpty {
            showingSkeleton = true
            tableView.reloadData()
        }
        BearyAPI.shared.fetchEntries(scope: .tag(tag), limit: Self.pageSize) { [weak self] result in
            // 回包在 URLSession 后台队列（非主线程）：脚部／reload／指示器
            // 都是 UIKit 调用，须先切回主线程（广场／个人页同款口径）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loading = false
                let wasShowingSkeleton = self.showingSkeleton
                self.showingSkeleton = false
                switch result {
                case .success(let list):
                    // 整表更新前记下首个可见日记，reload 后按它恢复滚动位置。
                    let anchor = self.captureScrollAnchor()
                    self.entries = list.entries ?? []
                    self.hasMore = (list.entries ?? []).count >= Self.pageSize
                    // 首拉成功即写盘：按标签分桶的快照只存首屏窗口
                    // （save 内截断为 12 条并修正 hasMore），下次进页先画。
                    BearyFeedCache.save(bucket: self.tagCacheBucket, entries: self.entries, hasMore: self.hasMore)
                    self.reloadDataPreservingScrollPosition(anchor: anchor)
                    self.refreshStateLabel()
                    self.updateLoadMoreFooter()
                case .failure:
                    // 静默刷新失败留快照、不亮失败态；首拉失败才亮失败态。
                    if !silent {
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
        guard !loading, hasMore, let last = entries.last else { return }
        loading = true
        loadMoreFailed = false
        updateLoadMoreFooter()
        BearyAPI.shared.fetchEntries(scope: .tag(tag), limit: Self.pageSize, before: last.createdAt, beforeId: last.id) { [weak self] result in
            // 回包在 URLSession 后台队列（非主线程）：脚部／插行／reload
            // 都是 UIKit 调用，须先切回主线程（广场／个人页同款口径）。
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.loading = false
                switch result {
                case .success(let list):
                    let page = list.entries ?? []
                    // 页间可能重叠：按日记 ID 去重，只追加本页没出现过的新篇。
                    let anchor = self.captureScrollAnchor()
                    var seenIds = Set(self.entries.compactMap { $0.id })
                    let fresh = BearyCursorPageLoad.fresh(page, id: { $0.id }, seen: &seenIds)
                    self.hasMore = page.count >= Self.pageSize
                    self.updateLoadMoreFooter()
                    guard !fresh.isEmpty else { return }
                    let startIndex = self.entries.count
                    self.entries.append(contentsOf: fresh)
                    BearyLoadingUX.appendRowsIfConsistent(tableView: self.tableView, oldCount: startIndex, insert: {
                        // 纯追加只插新行：旧 cell 不重建，头像/图片不闪。
                        let indexPaths = (startIndex..<(startIndex + fresh.count)).map { IndexPath(row: $0, section: 0) }
                        self.tableView.insertRows(at: indexPaths, with: .none)
                    }, fallback: {
                        // 表行数与模型对不上时才整表重载，并按首个可见日记恢复滚动。
                        self.reloadDataPreservingScrollPosition(anchor: anchor)
                    })
                case .failure:
                    // 翻页失败亮脚部重试态：已有内容可看，不弹 toast；
                    // 点脚部“加载失败，重试”再拉一次，下一轮滑到底也会再试。
                    self.loadMoreFailed = true
                    self.updateLoadMoreFooter()
                }
            }
        }
    }

    /// 翻页脚部（首页同款 BearyLoadMoreFooterView）：加载中三点、
    /// 到底“没有更多了”、失败可点重试。首屏加载／空列表时不挂脚部。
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
            if tableView.tableFooterView != nil { tableView.tableFooterView = nil }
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
            stateLabel.text = "加载失败，点按重试"
            stateLabel.isHidden = false
        } else if entries.isEmpty {
            stateLabel.text = "这个标签下还没有日记"
            stateLabel.isHidden = false
        } else {
            stateLabel.isHidden = true
        }
    }

    @objc private func stateLabelTapped() {
        if loadFailed && entries.isEmpty {
            loadFirstPage()
        }
    }

    /// 卡片互动失败与首页同款：确认弹窗「操作失败，请重试」。
    private func presentActionFailedAlert() {
        if presentedViewController != nil { return }
        BearyConfirmSheet.show(from: self, title: "", message: "操作失败，请重试", actions: [
            BearyConfirmSheet.Action(title: "确定", style: .default),
        ])
    }

    /// 引用卡点按：只给引用 id，先拉单篇再进详情；拉失败 toast，不进空详情。
    private func openQuotedEntry(quoteId: String) {
        BearyAPI.shared.fetchEntry(id: quoteId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let entry):
                self.onOpenEntry?(entry)
            case .failure:
                BearyToast.show(in: self.view, message: "加载失败，请重试")
            }
        }
    }

    /// 本页卡片接线（与首页 wireCell 同款回调集；⋯ 菜单与表情添加不在本页做，
    /// 点 ⋯ 或表情加号进详情页）。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry) {
        cell.onAuthorTapped = { [weak self] in
            guard let self = self, let authorId = entry.authorId else { return }
            self.onOpenUser?(authorId)
        }
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.openQuotedEntry(quoteId: quoteId)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onNineGridTapped = { [weak self] _ in
            self?.onOpenEntry?(entry)
        }
        cell.onMoreRequested = { [weak self] _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onPublishTapped = { [weak self] in
            self?.onOpenEntry?(entry)
        }
        cell.onInteractionChanged = { [weak self] changedEntryId, likeCount, likedByMe, bookmarkedByMe in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }) else { return }
            // 只写回调中有值的字段（与首页 applyInteraction 同口径）：收藏回包
            // 只带收藏值，点赞两字段为 nil——全量赋值会把模型 likeCount 清成
            // nil，滑走再回来 configure 按 ??0 显示，赞数消失。
            if let v = likeCount { self.entries[index].likeCount = v }
            if let v = likedByMe { self.entries[index].likedByMe = v }
            if let v = bookmarkedByMe { self.entries[index].bookmarkedByMe = v }
            guard let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            visible.syncInteraction(entryId: changedEntryId, likeCount: likeCount, likedByMe: likedByMe, bookmarkedByMe: bookmarkedByMe, emotes: nil)
        }
        cell.onEmoteChanged = { [weak self] changedEntryId, emotes in
            guard let self = self,
                  let index = self.entries.firstIndex(where: { $0.id == changedEntryId }),
                  let visible = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) as? BearyDiaryCardCell else { return }
            self.entries[index].emotes = emotes
            visible.syncInteraction(entryId: changedEntryId, likeCount: nil, likedByMe: nil, bookmarkedByMe: nil, emotes: emotes)
        }
        cell.onEmoteAddRequested = { [weak self] in
            self?.onOpenEntry?(entry)
        }
        cell.onShareRequested = { [weak self] _ in
            guard let self = self else { return }
            let sheet = UIActivityViewController(activityItems: [entry.content ?? ""], applicationActivities: nil)
            // 标签页此前未设 iPad popover 锚点，iPad 上弹分享面板会崩溃；
            // 锚点取触发分享的 cell，不可见时退回本页中心零尺寸 rect。
            if let index = self.entries.firstIndex(where: { $0.id == entry.id }),
               let cellView = self.tableView.cellForRow(at: IndexPath(row: index, section: 0)) {
                BearyShareSheet.present(sheet, from: self, sourceView: cellView, sourceRect: cellView.bounds)
            } else {
                BearyShareSheet.present(sheet, from: self, sourceView: self.view, sourceRect: CGRect(x: self.view.bounds.midX, y: self.view.bounds.midY, width: 0, height: 0), permittedArrowDirections: [])
            }
        }
        cell.onActionFailed = { [weak self] in
            self?.presentActionFailedAlert()
        }
        cell.onEmoteFailed = { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: "操作失败，请重试")
        }
        cell.onRequireLogin = { [weak self] in
            self?.onRequireLogin?()
        }
        cell.onTagTapped = { [weak self] tappedTag in
            guard let self = self, tappedTag.lowercased() != self.tag.lowercased() else { return }
            let next = BearyTagEntriesViewController(tag: tappedTag)
            next.onOpenEntry = self.onOpenEntry
            next.onOpenUser = self.onOpenUser
            next.onRequireLogin = self.onRequireLogin
            next.onBack = self.onBack
            self.navigationController?.pushViewController(next, animated: true)
        }
    }
}

extension BearyTagEntriesViewController: UITableViewDataSource, UITableViewDelegate {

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

    /// 估算用表宽：布局前 bounds 仍为 0 时按 view 宽、再按屏宽回落
    /// （iPad 600 列上限只在布局后体现在 bounds 上，布局前回落值会偏大，
    /// 估算行数偏少，真实布局后自动修正，不影响可见行）。
    private func estimationTableWidth(using tableView: UITableView) -> CGFloat {
        if tableView.bounds.width > 0 { return tableView.bounds.width }
        if view.bounds.width > 0 { return view.bounds.width }
        return UIScreen.main.bounds.width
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
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        // 骨架行点按不进详情（此时 entries 为空，越界会崩）。
        guard !showingSkeleton, indexPath.row >= 0, indexPath.row < entries.count else { return }
        onOpenEntry?(entries[indexPath.row])
    }

    func tableView(_ tableView: UITableView, willDisplay cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        // 倒数第 3 行预取下一页（与首页同款分页口径）。
        if indexPath.row == entries.count - 3 {
            loadMore()
        }
    }
}
