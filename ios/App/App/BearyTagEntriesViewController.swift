import UIKit

// ===== 标签聚合页（2026-11-18 标签完整版）=====
// 卡片上点标签进来：该标签的日记列表，复用首页列表同款卡片
// （BearyDiaryCardCell 首页模式）与同款分页口径（20/页、before 游标、
// 倒数第 3 行预取下一页）。卡片 ⋯ 菜单与时间线同款五项（2026-12-10
// Li 定：所有日记卡片菜单统一）；表情添加不在本页做——点表情加号、
// 行点按都进详情页。分享走系统分享单（只分享正文）。
// 部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

final class BearyTagEntriesViewController: UIViewController {

    var tag: String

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

    private var entries: [Entry] = []
    /// 置顶／归档在途守卫（时间线 archiveBusyIds 同款口径，按篇记）。
    private var pinBusyIds = Set<String>()
    private var archiveBusyIds = Set<String>()
    /// 本页置顶／归档成功过：页退出时通知容器刷新时间线（删除已由容器
    /// 删除流程同步时间线，不经这里）。
    private var didChangeEntries = false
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

    // 下拉刷新：通知页同款自定义下拉头，复用 #2044 的实现（固定高 116、
    // 手指行程 ×0.48 阻尼、32pt 官方刷新图标），不用系统 UIRefreshControl。
    /// 自定义下拉指示器图标（32pt 官方刷新图标、灰色；平时 alpha 0，
    /// 下拉时淡入＋跟随旋转，刷新中常亮连续旋转）。
    private lazy var pullIconView = BearyRefreshIconView()

    /// 自定义下拉指示器（通知页同款）：固定高 116、藏在表内容上方
    /// （content y=-116..0），指示高按手指行程 ×0.48 阻尼（上限 116），
    /// 不拦截触摸；刷新中改固定 84 高。
    private lazy var pullView: UIView = {
        let pull = UIView()
        pull.backgroundColor = BearyColors.surface1
        pull.isUserInteractionEnabled = false
        pull.frame = CGRect(x: 0, y: -116, width: 0, height: 116)
        pull.addSubview(pullIconView)
        NSLayoutConstraint.activate([
            pullIconView.centerXAnchor.constraint(equalTo: pull.centerXAnchor),
            pullIconView.bottomAnchor.constraint(equalTo: pull.bottomAnchor, constant: -14),
            pullIconView.widthAnchor.constraint(equalToConstant: 32),
            pullIconView.heightAnchor.constraint(equalToConstant: 32),
        ])
        return pull
    }()

    private var isCustomPullRefreshing = false
    /// 下拉收回动画在途旗：收回动画全程仍持刷新旗，跟随侧不中途重写 pullView.frame。
    private var customPullEndInFlight = false
    /// 一次拖动的 engage 锚点：只锁一次，中途不再凭 offset/inset 阈值清掉。
    private var pullEngageTranslation: CGFloat?
    /// 下拉头拉入高度（指示固定 84 高，CustomPullRefreshController.pullInHeight 同款口径）。
    private static let pullInHeight: CGFloat = 84

    /// 失败态走统一 BearyStateView（图标＋标题＋副文案＋带图标重试钮）：
    /// 旧 stateLabel 只剩空态一句，失败不再挂手势纯文本。
    private let tagStateView = BearyStateView()

    /// iPad 600 列上限约束（宽 ≥821 才激活，开关在 viewDidLayoutSubviews；Feed 同款）。
    private var tagColCapConstraint: NSLayoutConstraint?

    /// 顶栏走全站共享件 BearyTopBar（L-04 真正复用；unslop 06，不再手写灰底顶栏）：
    /// 44pt＋icon_back 24pt 墨色 44×44＋居中标题；底色 bg，与页面底一致（2026-12-06：surface1 比页面底亮一档，顶栏与内容色差已修掉）。
    /// 本页只进 SceneDelegate 的标签 modal nav，系统导航栏隐藏；
    /// 与个人页 modal 顶栏同款：44pt＋返回钮＋居中标题。
    private lazy var topBarView: BearyTopBar = {
        BearyTopBar(title: "#" + tag, onBack: { [weak self] in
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
        title = "#" + tag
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
        tableView.addSubview(pullView)

        stateLabel.translatesAutoresizingMaskIntoConstraints = false
        stateLabel.font = BearyDynamicType.smallBodyFont()
        stateLabel.adjustsFontForContentSizeCategory = true
        stateLabel.textColor = BearyColors.gray
        stateLabel.textAlignment = .center
        stateLabel.numberOfLines = 0
        stateLabel.isHidden = true
        view.addSubview(stateLabel)

        // 失败态：统一 BearyStateView（屏中居中，与 stateLabel 同位），
        // 重试走组件内描边钮（自带 button trait），不再给 label 挂手势。
        tagStateView.translatesAutoresizingMaskIntoConstraints = false
        tagStateView.isHidden = true
        view.addSubview(tagStateView)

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

            tagStateView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            tagStateView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            tagStateView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: BearySpace.xl),
            tagStateView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -BearySpace.xl),
        ])

        loadMoreFooterView.onRetry = { [weak self] in self?.retryLoadMore() }

        NotificationCenter.default.addObserver(self, selector: #selector(handleTagUserChanged), name: .bearyUserDidChange, object: nil)

        loadTagSnapshotOrRefresh()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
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
        if tableView.bounds.width > 0 && pullView.frame.width != tableView.bounds.width {
            pullView.frame.size.width = tableView.bounds.width
        }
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

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCustomPullIndicator()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !loading {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    private func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !tableView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: tableView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(tableView.contentOffset.y + tableView.contentInset.top))
        let panTranslation = tableView.panGestureRecognizer.translation(in: tableView).y
        if tableView.contentOffset.y <= -tableView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: tableView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    private func beginCustomPullRefresh() {
        if isCustomPullRefreshing || loading {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        tableView.setContentOffset(tableView.contentOffset, animated: false)
        let pullIn = {
            self.tableView.contentInset.top = Self.pullInHeight
            self.tableView.scrollIndicatorInsets.top = Self.pullInHeight
            self.tableView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.tableView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        loadFirstPage()
    }

    private func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.tableView.isDragging
            && self.tableView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            tableView.setContentOffset(tableView.contentOffset, animated: false)
        }
        let pullOut = {
            self.tableView.contentInset.top = 0
            self.tableView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.tableView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.tableView.bounds.width, height: 116)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullOut()
            self.isCustomPullRefreshing = false
            self.customPullEndInFlight = false
            self.pullIconView.stopSpinning()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullOut, completion: { _ in
                self.isCustomPullRefreshing = false
                self.customPullEndInFlight = false
                self.pullIconView.stopSpinning()
            })
        }
    }

    private func buildTopBar() {
        view.addSubview(topBarView)
        // 返回钮＋标题在 BearyTopBar 内部已建好并布好约束；本页只钉外框
        //（安全区顶＋左右满宽，高 44 由件内 heightConstraint 定）。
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
        let bucket = BearyTagCache.tagBucket(ownerBucket: BearyTagCache.bucket(userId: SessionManager.shared.currentUser?.id), tag: tag)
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
        // 截图测试种子：只画标签快照，不发首拉——种子态离线必失败，失败态会顶掉快照内容；
        // 静默刷新与首拉都走这里，种子态一律跳过。只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled { return }
        guard !loading else { return }
        loading = true
        loadFailed = false
        loadMoreFailed = false
        updateLoadMoreFooter()
        stateLabel.isHidden = true
        tagStateView.isHidden = true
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
                self.endCustomPullRefresh()
                self.loading = false
                let wasShowingSkeleton = self.showingSkeleton
                self.showingSkeleton = false
                switch result {
                case .success(let list):
                    // 整表更新前记下首个可见日记，reload 后按它恢复滚动位置。
                    let anchor = self.captureScrollAnchor()
                    self.entries = list.entries ?? []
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
                    if SessionManager.shared.currentUser == nil, !SessionManager.shared.hasPriorSession {
                        let local = BearyEntrySyncStore.loadReadableEntries(accountId: BearySampleDiaries.guestAccountId) ?? []
                        self.entries = local.filter { ($0.tags ?? []).contains(self.tag) }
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
                    self.hasMore = BearyPagination.hasMoreByPage(count: page.count, pageSize: Self.pageSize)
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
    /// 失败可点重试；到底不挂脚部，只留日记。首屏加载／空列表时不挂脚部。
    /// 只改翻页失败展示，不动翻页触发逻辑（willDisplay 倒数第 3 行预取）与数据。
    private func updateLoadMoreFooter() {
        // 脚部状态重算 = 新一轮数据状态，位置重挂守卫清零。
        footerPositionRemountAttempted = false
        let state: BearyLoadMoreFooterView.State = {
            if entries.isEmpty { return .hidden }
            if loading { return .loading }
            if loadMoreFailed { return .failed }
            if !hasMore { return .hidden }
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
            // 失败态：统一 BearyStateView（图标＋标题＋全站同一句副文案＋
            // 带图标重试钮）；空态仍走 stateLabel 一句，不进本视图。
            tagStateView.configure(kind: .error, title: NSLocalizedString("common.load_failed", comment: ""), subtitle: NSLocalizedString("common.network_seems_slow", comment: ""), iconName: "icon_cloud_off", actionTitle: NSLocalizedString("common.retry", comment: ""), actionIconName: "icon_refresh", onAction: { [weak self] in self?.loadFirstPage() })
            tagStateView.isHidden = false
            stateLabel.isHidden = true
        } else if entries.isEmpty {
            tagStateView.isHidden = true
            stateLabel.text = "这个标签下还没有日记"
            stateLabel.isHidden = false
        } else {
            tagStateView.isHidden = true
            stateLabel.isHidden = true
        }
    }

    /// 引用卡点按：只给引用 id，先拉单篇再进详情；拉失败 toast，不进空详情。
    private func openQuotedEntry(quoteId: String) {
        BearyAPI.shared.fetchEntry(id: quoteId) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let entry):
                self.onOpenEntry?(entry)
            case .failure:
                BearyToast.show(in: self.view, message: NSLocalizedString("common.load_failed", comment: ""))
            }
        }
    }

    /// 本页卡片接线（与首页 wireCell 同款回调集；表情添加不在本页做，
    /// 点表情加号进详情页）。
    /// 卡片 ⋯ 菜单（2026-12-10 Li 定：所有日记卡片菜单统一）：与时间线
    /// 同款五项、顺序一致——置顶／收藏／编辑内容／放进暗格／删除。
    private func wireCell(_ cell: BearyDiaryCardCell, entry: Entry) {
        // 2026-12-06 本地优先收窄：作者行点按不再跳他人页（只剩本人页，
        // 详情页 authorTapped 的本人分支本就直接 return）；本页不接 onAuthorTapped。
        cell.onQuoteSelected = { [weak self] quoteId in
            self?.openQuotedEntry(quoteId: quoteId)
        }
        cell.onImageTapped = { [weak self] _, _, _ in
            self?.onOpenEntry?(entry)
        }
        cell.onMoreRequested = { [weak self] _, _ in
            guard let self = self else { return }
            var actions: [BearyConfirmSheet.Action] = []
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString(entry.isPinned ? "diary.unpin" : "diary.pin", comment: ""), style: .default) { [weak self] in
                self?.handlePinToggle(entry: entry)
            })
            actions.append(BearyBookmarkStore.menuAction(for: entry, in: self))
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.edit_content", comment: ""), style: .default) { [weak self] in
                self?.onEditEntry?(entry)
            })
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.archive", comment: ""), style: .default) { [weak self] in
                self?.handleArchiveEntry(entry)
            })
            actions.append(BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""), style: .destructive) { [weak self] in
                self?.onDeleteEntry?(entry)
            })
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
        cell.onEmoteFailed = { [weak self] in
            guard let self = self else { return }
            BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
        }
        cell.onRequireLogin = { [weak self] in
            self?.onRequireLogin?()
        }
        cell.onTagTapped = { [weak self] tappedTag in
            guard let self = self, tappedTag.lowercased() != self.tag.lowercased() else { return }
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
            self.navigationController?.pushViewController(next, animated: true)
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
            refreshStateLabel()
            updateLoadMoreFooter()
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
                        self.refreshStateLabel()
                        self.updateLoadMoreFooter()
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
        refreshStateLabel()
        updateLoadMoreFooter()
        return BearyChromeViewController.ListPageDeleteRemoval(restore: { [weak self] in
            guard let self = self, !self.entries.contains(where: { $0.id == entryId }) else { return }
            let at = min(index, self.entries.count)
            self.entries.insert(entry, at: at)
            self.tableView.insertRows(at: [IndexPath(row: at, section: 0)], with: .none)
            self.refreshStateLabel()
            self.updateLoadMoreFooter()
        })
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

/// 标签页磁盘快照（原 BearyFeedCache 的标签分桶，广场页随本地版删除后收归此处）：
/// 桶按账号＋标签隔离，文件名沿用 beary_feed_cache_ 前缀，旧安装的快照继续可读、可清。
/// 只存有效公开篇（visibleHead）；快照上限沿用原 feed 缓存的扩容口径（默认 36）。
enum BearyTagCache {
    private static let filePrefix = "beary_feed_cache_"
    private static let lastUserIdKey = "beary.feed.lastUserId"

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
        let v = UserDefaults.standard.integer(forKey: lastUserIdKey)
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
        return entries.filter { $0.id != nil && !$0.id!.isEmpty && $0.isPublic == true }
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
        guard let base = FileManager.appSupportDirectory else { return nil }
        return base.appendingPathComponent("\(filePrefix)\(bucket).json")
    }

    static func load(bucket: String, completion: @escaping (Snapshot?) -> Void) {
        let capturedGeneration = generation(for: bucket)
        ioQueue.async {
            var snap: Snapshot?
            if let url = fileURL(bucket: bucket), let data = try? Data(contentsOf: url) {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                snap = try? decoder.decode(Snapshot.self, from: data)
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
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            guard let data = try? encoder.encode(snap) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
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
        guard let base = FileManager.appSupportDirectory else { return }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(".json") {
            let bucketName = String(name.dropFirst(filePrefix.count).dropLast(".json".count))
            purge(bucket: bucketName)
        }
    }
}
