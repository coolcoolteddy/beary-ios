import UIKit

// 快照列表（2026-11-14 Li 定版，照截图改成底部弹窗两层中的列表层）：
// 详情页 ••• 菜单「快照」进入，仅作者本人可见；只列最近 30 天内产生的文字版本，
// 星标版长期保留。排序沿用服务端口径：created_at 倒序，星标不置顶（只豁免 30 天清理）。
// 行：首行绝对时间（yyyy-MM-dd HH:mm:ss，等宽数字）＋星标（官方图标），次行正文首句
// （开头与上一版本相同时取本版第一句有变化的那一句；正文为空沿用旧固定文案
// 「纯文本 · 保存成功」）；点行进预览层。右上「清空快照」删全部（含已加星标），先弹确认、不可撤销。
// 字号照截图实测：标题 pageTitleFont 20 粗体、说明与副行 captionFont 13、行时间 17 半粗。

final class BearySnapshotListViewController: UIViewController, BearySystemSheetSizing {
    /// 恢复到编辑器：预览层点「恢复到编辑器」后经本层透传给详情页
    /// （快照文字载入编辑器，手动保存；不调 POST restore、不直接写库）。
    var onRestoreSnapshotToEditor: ((BearyEntrySnapshot) -> Void)?

    private let entry: Entry
    private var snapshots: [BearyEntrySnapshot] = []
    private var loadFailed = false
    /// 本地缓存先画（批3支11）：进页先显 BearySnapshotCache 里按账号桶
    /// + entryId 落盘的列表，后台拉服务端回填；拉不到继续显缓存。
    /// accountId 在每次 load 时捕获，回包先核账号没换、代次没过期，
    /// 防换号后旧回包把上一个号的快照正文画到新号页面／写进新号桶。
    private var accountId: Int?
    private var loadSeq = 0
    /// 本地缓存已载入的代次：服务端回包必须等本代次缓存（含离线
    /// 待同步账）载入后才回填对账，fetch 先回时先扣住（见
    /// heldServerResult），不许拿未载入的空账回填并落盘覆盖账本、
    /// 把已离线清空的列表画回来。
    private var cacheLoadedSeq = 0
    private var heldServerResult: (seq: Int, result: Result<[BearyEntrySnapshot], APIError>)?
    /// 非云路线本地收尾代次：缓存载入后只显本地真源，不等服务器。
    private var localOnlySeq = 0
    private var hasCache = false
    /// 离线待同步（随缓存记录落盘）：星标目标态与待清空，下次拉到
    /// 服务端列表时对账重放（见 reconcile）。
    private var pendingStarred: [Int: Bool] = [:]
    private var pendingClear = false
    /// 本轮加载期间用户在预览层改过的星标：服务端列表可能是改星标
    /// 之前拉的，回填时不许把刚改的星标盖回旧值。
    private var localStarredOverrides: [Int: Bool] = [:]

    private let clearButton = BearyButton.destructiveInline(title: NSLocalizedString("snapshot.clear_all", comment: ""), iconName: "icon_trash")
    private let descriptionLabel = UILabel()
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyStateView = BearyStateView()
    private let loadingIndicator = BearyThreeDotsView()
    private var isLoading = false
    /// 清空在途守卫：确认后到回包前不重复触发、不重复弹确认。
    private var isClearing = false
    private var tableHeightConstraint: NSLayoutConstraint?

    /// 量高缓存（快照弹窗卡顿根因，见 updatePreferredContentSize）：
    /// viewDidLayoutSubviews 每轮布局都会进，高度动画期间也会反复进；
    /// 只有宽／表高／底安全区变了才重算 systemLayoutSizeFitting，
    /// 否则直接用上次量到的内容高，动画帧不再整树量一遍。
    private var sheetHeightCache = BearySystemSheet.HeightCache()

    /// 行高随字号算：上留白 11＋时间行高＋行距 3＋副行行高＋下留白 11，
    /// 常态不低于双行下限；表最多露 6 行，超出滚动。
    private static var rowHeight: CGFloat {
        let time = BearyDynamicType.tabularDigitsFont(ofSize: 17, weight: .semibold).lineHeight
        let caption = BearyDynamicType.captionFont().lineHeight
        return BearySheetSizing.adaptiveRowHeight(
            lineHeights: [time, caption], spacing: 3, verticalInset: 11, minimumHeight: BearySheetChrome.listRowTwoLineMinHeight) // beary-lint: allow (既有快照行几何，不改定版数值)
    }
    private static let maxVisibleRows = 6

    private func applyRowMetrics() {
        let height = Self.rowHeight
        tableView.rowHeight = height
        tableView.estimatedRowHeight = height
    }
    /// 空态表高下限：加载态即按此预留，面板打开就不以 0 高亮相；空态
    /// 回包后按空态实测高撑开（大字号标题换行时不溢出压说明文字），
    /// 有行时再按行数长（走底 sheet 同一次尺寸动画）。
    private static let emptyTableHeight: CGFloat = 116
    /// 失败态表高下限：StateView 多一行重试钮（间距 12＋钮高 44）。
    private static let failedTableHeight: CGFloat = 172

    init(entry: Entry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        BearySheetChrome.applyTopCorners(to: view)

        // 去大标题：只留说明小灰字，标题语义进说明读屏。

        clearButton.addTarget(self, action: #selector(clearTapped), for: .touchUpInside)
        view.addSubview(clearButton)

        descriptionLabel.translatesAutoresizingMaskIntoConstraints = false
        BearySheetChrome.configureTitle(descriptionLabel)
        descriptionLabel.numberOfLines = 0
        descriptionLabel.text = NSLocalizedString("snapshot_list.description", comment: "")
        descriptionLabel.accessibilityLabel = NSLocalizedString("snapshot_list.title", comment: "") + "。" + NSLocalizedString("snapshot_list.description", comment: "")
        descriptionLabel.accessibilityTraits.insert(.header)
        view.addSubview(descriptionLabel)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = .clear
        // 列表 sheet 统一无分隔线（2026-11-18，规范 §1）。
        tableView.separatorStyle = .none
        tableView.showsVerticalScrollIndicator = false
        applyRowMetrics()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(BearySnapshotRowCell.self, forCellReuseIdentifier: "BearySnapshotRowCell")
        view.addSubview(tableView)

        emptyStateView.translatesAutoresizingMaskIntoConstraints = false
        emptyStateView.isHidden = true
        view.addSubview(emptyStateView)

        // 加载态：三点（可见改动 B 组，空/加载/失败成套）。
        loadingIndicator.isHidden = true
        view.addSubview(loadingIndicator)

        let tableHeight = tableView.heightAnchor.constraint(equalToConstant: Self.emptyTableHeight)
        tableHeightConstraint = tableHeight
        NSLayoutConstraint.activate([
            clearButton.centerYAnchor.constraint(equalTo: descriptionLabel.centerYAnchor),
            descriptionLabel.heightAnchor.constraint(greaterThanOrEqualTo: clearButton.heightAnchor),
            clearButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            clearButton.heightAnchor.constraint(greaterThanOrEqualToConstant: BearySheetChrome.listRowMinHeight),

            descriptionLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: BearySheetChrome.titleTopInset),
            descriptionLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            descriptionLabel.trailingAnchor.constraint(lessThanOrEqualTo: clearButton.leadingAnchor, constant: -8),

            tableView.topAnchor.constraint(equalTo: descriptionLabel.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableHeight,
            tableView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -BearySheetChrome.listBottomPadding),

            emptyStateView.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            // 局部区内居中（#4148 去整页上移量），上下界钉在表内：
            // 空态整块不许探出表顶压说明文字，表高按实测高撑开见
            // updateTableHeight。
            emptyStateView.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
            emptyStateView.topAnchor.constraint(greaterThanOrEqualTo: tableView.topAnchor),
            emptyStateView.bottomAnchor.constraint(lessThanOrEqualTo: tableView.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: BearySpace.lg),
            emptyStateView.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -BearySpace.lg),

            loadingIndicator.centerXAnchor.constraint(equalTo: tableView.centerXAnchor),
            loadingIndicator.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),

        ])
        loadSnapshots()
    }

    @objc private func retryTapped() {
        loadSnapshots()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // 空／失败态表高随宽与字号走（标题换行高变）：布局轮次重算，
        // 高没变 updateTableHeight 不动约束，不成环。
        if !emptyStateView.isTargetHidden {
            updateTableHeight()
        }
        updatePreferredContentSize()
    }

    /// 字号档变化时量高缓存失效，下一帧按新字号重算。
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if isViewLoaded, previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory {
            sheetHeightCache.invalidate()
            // 同一次字体变化刷新实际行高和 sheet 高，保持同一个首个可见版本。
            let anchor = tableView.indexPathsForVisibleRows?.first
            let intraRowOffset = anchor.map { tableView.contentOffset.y - tableView.rectForRow(at: $0).minY }
            applyRowMetrics()
            tableView.reloadData()
            updateTableHeight()
            view.setNeedsLayout()
            if let anchor, let intraRowOffset, anchor.row < snapshots.count,
               tableView.window != nil, !tableView.isTracking, !tableView.isDragging, !tableView.isDecelerating {
                view.layoutIfNeeded()
                let row = tableView.rectForRow(at: anchor)
                let top = -tableView.adjustedContentInset.top
                let bottom = max(top, tableView.contentSize.height - tableView.bounds.height + tableView.adjustedContentInset.bottom)
                let offset = row.minY + min(intraRowOffset, row.height)
                tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: min(max(top, offset), bottom)), animated: false)
            }
        }
    }

    /// 按当前宽度算内容高，推给系统 sheet 当 detent 高；宽/字号档变化时跟帧补齐。
    /// extraBottomInset 只在进场前（未进窗口、安全区为 0）用调用方的安全区补齐。
    /// 卡顿根因：此前每轮 viewDidLayoutSubviews 都整树跑一遍
    /// systemLayoutSizeFitting；高度一变，容器 preferredContentSizeDidChange
    /// 又开 0.26s 动画跑 layoutIfNeeded，动画期间布局反复进、每帧都重算一遍。
    /// 现只有宽／表高／底安全区变了才重算，其余布局轮次直接复用上次量到的高。
    func updatePreferredContentSize(extraBottomInset: CGFloat = 0) {
        // 整 view 带缓存量高收一处（BearySystemSheet）：三键
        // 宽／表高／底安全区不变复用上次 fitting 高。
        BearySystemSheet.applyWholeViewContentSize(
            for: self,
            cache: sheetHeightCache,
            contentKey: tableHeightConstraint?.constant ?? 0,
            extraBottomInset: extraBottomInset
        )
    }

    private func loadSnapshots() {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 快照预览（开发者模式难触发）：假篇只显内存假快照，
        // 不读缓存、不发请求；清空只清内存（见 clearSnapshots）。
        if entryId == "dev-fake-snapshot" {
            loadSeq += 1
            cacheLoadedSeq = loadSeq
            accountId = SessionManager.shared.currentUser?.id
            isLoading = false
            loadFailed = false
            snapshots = (0..<3).map { index in
                var snapshot = BearyEntrySnapshot()
                snapshot.id = -100 - index
                snapshot.entryId = entryId
                snapshot.content = String(format: NSLocalizedString("devmode.trigger.snapshot_fake_content", comment: ""), index + 1)
                snapshot.createdAt = Date.nowMs - index * 3600 * 1000
                snapshot.starred = index == 0 ? 1 : 0
                return snapshot
            }
            refreshEmptyState()
            updateTableHeight()
            tableView.reloadData()
            return
        }
        loadSeq += 1
        localStarredOverrides = [:]
        let seq = loadSeq
        let capturedAccountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        accountId = capturedAccountId
        // 已有内容（缓存先画／重试）时不转圈盖住列表，只在空手时显加载态。
        isLoading = snapshots.isEmpty && !hasCache
        loadFailed = false
        if isLoading { loadingIndicator.startAnimating() }
        refreshEmptyState()
        heldServerResult = nil
        // 先画本地：缓存与 fetch 并发发起，但回填对账必须等缓存
        // （含待同步账）载入——fetch 先回先扣住，缓存回包载入账、
        // 画完缓存再消费扣住的结果；缓存先回则 fetch 回来直接回填。
        BearySnapshotCache.load(accountId: capturedAccountId, entryId: entryId) { [weak self] record in
            guard let self = self, self.loadSeq == seq,
                  (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == capturedAccountId else { return }
            self.cacheLoadedSeq = seq
            if let record = record {
                self.hasCache = true
                self.pendingClear = record.pendingClear == true
                // 合并待同步账：磁盘账为底，本轮加载期间用户已
                // 动过的星标以内存现值为准（含已销账的缺席），
                // 缓存回包不把刚改的星标账盖回旧值。
                var mergedPending = Dictionary(uniqueKeysWithValues: (record.pendingStarred ?? [:]).compactMap { key, value in
                    Int(key).map { ($0, value) }
                })
                for snapshotId in self.localStarredOverrides.keys {
                    mergedPending[snapshotId] = self.pendingStarred[snapshotId]
                }
                self.pendingStarred = mergedPending
                var cached = BearySnapshotCache.pruned(
                    record.snapshots, nowMs: Date.nowMs)
                // 待清空只藏服务端正 id：清空后新生成的本地快照
                // （负 id）不在清空范围内，保留显示且不被落盘抹掉。
                if self.pendingClear {
                    cached = cached.filter { ($0.id ?? 0) < 0 }
                }
                for (snapshotId, starred) in self.localStarredOverrides {
                    if let row = cached.firstIndex(where: { $0.id == snapshotId }) {
                        cached[row].starred = starred ? 1 : 0
                    }
                }
                self.snapshots = cached
            }
            if self.localOnlySeq == seq {
                // 本地真源收尾：待清空只藏正 id（服务器副本待云路
                // 恢复时重放 DELETE），负 id 本地新快照保留。
                if self.pendingClear {
                    self.snapshots = self.snapshots.filter { ($0.id ?? 0) < 0 }
                }
                // 本地缓存回包与本地收尾是同一次展示提交。
                // 先合账、过滤，再统一结束加载/量高/刷新；有缓存保留淡入。
                self.presentLoadedSnapshots(crossfade: record != nil)
                self.saveCache(entryId: entryId)
            } else {
                // 云路线仍先画已读缓存，再消费同代次扣住的服务端结果。
                if record != nil { self.presentLoadedSnapshots(crossfade: true) }
                if let held = self.heldServerResult, held.seq == seq {
                    self.heldServerResult = nil
                    self.handleServerResult(held.result, entryId: entryId, seq: seq, capturedAccountId: capturedAccountId)
                }
            }
        }
        // 路线门（本地化批3 C）：非 Beary 云路线不直连服务器拉
        // 快照，本地真源直接出列表；本地没有即空态，不显失败。
        // 本地已生成快照不因断网/权益过期被扣（入口 Plus 门另算）。
        // 游客本地篇／只留本机篇服务端无此篇，同样只读本地真源。
        guard capturedAccountId != SessionManager.localAccountId,
              !entry.isDeviceOnly,
              BearySyncRouter.allowsBearyServerSync(accountId: capturedAccountId) else {
            localOnlySeq = seq
            if cacheLoadedSeq >= seq {
                if pendingClear {
                    snapshots = snapshots.filter { ($0.id ?? 0) < 0 }
                }
                presentLoadedSnapshots(crossfade: false)
            }
            return
        }
        BearyAPI.shared.fetchSnapshots(entryId: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.loadSeq == seq,
                      (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == capturedAccountId else { return }
                // 缓存还没载入：扣住服务端结果，等缓存回包载入
                // 待同步账后再对账回填，不拿空账覆盖账本。
                guard self.cacheLoadedSeq >= seq else {
                    self.heldServerResult = (seq: seq, result: result)
                    return
                }
                self.handleServerResult(result, entryId: entryId, seq: seq, capturedAccountId: capturedAccountId)
            }
        }
    }

    /// 同一批已确定的列表只结束一次加载态并提交一次 UI。
    /// 保持现有空态、实际表高和缓存淡入口径，不改变数据读写。
    private func presentLoadedSnapshots(crossfade: Bool) {
        isLoading = false
        loadingIndicator.stopAnimating()
        loadFailed = false
        refreshEmptyState()
        updateTableHeight()
        if crossfade {
            BearyMotion.crossfade(tableView) { self.tableView.reloadData() }
        } else {
            tableView.reloadData()
        }
    }

    /// 服务端列表结果处理（缓存载入后才调，见 loadSnapshots）：
    /// 成功走 reconcile 对账回填；失败有缓存继续显缓存。
    private func handleServerResult(_ result: Result<[BearyEntrySnapshot], APIError>, entryId: String, seq: Int, capturedAccountId: Int?) {
        guard loadSeq == seq, (SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId) == capturedAccountId else { return }
        isLoading = false
        loadingIndicator.stopAnimating()
        switch result {
        case .success(let serverSnapshots):
            loadFailed = false
            reconcile(serverSnapshots: serverSnapshots, entryId: entryId, seq: seq)
        case .failure:
            // 有缓存继续显缓存（离线先画），失败空态只留给
            // 从没拉到过、本地也没有的篇。
            if hasCache {
                loadFailed = false
                // 加载期间改过的星标账在此统一落盘（缓存载入前
                // saveCache 被守卫跳过，见 saveCache）。
                saveCache(entryId: entryId)
            } else {
                loadFailed = true
                snapshots = []
            }
            refreshEmptyState()
            updateTableHeight()
            tableView.reloadData()
        }
    }

    /// 服务端列表回填 + 离线待同步对账：待清空先重放 DELETE（成功才
    /// 显空、离线失败继续藏列表等下次、非离线失败销账显服务端列表）；
    /// 待星标逐条比对——服务端已是目标态直接销账（不重复取反），
    /// 不是才调取反接口，离线失败留账、其余失败销账回服务端值。
    private func reconcile(serverSnapshots: [BearyEntrySnapshot], entryId: String, seq: Int) {
        if pendingClear {
            // 只藏服务端正 id；清空后新生成的负 id 本地快照保留，
            // DELETE 成功／失败落盘都不得把它抹掉。
            let localOnly = snapshots.filter { ($0.id ?? 0) < 0 }
            snapshots = localOnly
            refreshEmptyState()
            updateTableHeight()
            tableView.reloadData()
            BearyAPI.shared.clearSnapshots(entryId: entryId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self, self.loadSeq == seq else { return }
                    switch result {
                    case .success:
                        self.pendingClear = false
                        self.pendingStarred = [:]
                        self.saveCache(entryId: entryId)
                    case .failure(let error) where error.isOffline:
                        self.saveCache(entryId: entryId)
                    case .failure:
                        self.pendingClear = false
                        self.snapshots = BearySnapshotCache.pruned(
                            serverSnapshots + localOnly,
                            nowMs: Date.nowMs)
                            .sorted { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
                        self.refreshEmptyState()
                        self.updateTableHeight()
                        self.tableView.reloadData()
                        self.saveCache(entryId: entryId)
                    }
                }
            }
            return
        }
        var merged = serverSnapshots
        // 本地生成快照（负 id）服务器没有，合并时保留不删
        // （本地化批3 C 本地真源）；按时间倒序并回列表。
        let localOnly = snapshots.filter { ($0.id ?? 0) < 0 }
        if !localOnly.isEmpty {
            merged = BearySnapshotCache.pruned(
                merged + localOnly, nowMs: Date.nowMs)
            merged.sort { ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
        }
        var replay: [(snapshotId: Int, target: Bool, serverValue: Bool)] = []
        for (snapshotId, target) in Array(pendingStarred) {
            guard let row = merged.firstIndex(where: { $0.id == snapshotId }) else {
                // 服务端已无这条（过期清理／别端清空）：待同步无对象，销账。
                pendingStarred.removeValue(forKey: snapshotId)
                continue
            }
            if merged[row].isStarred == target {
                pendingStarred.removeValue(forKey: snapshotId)
            } else {
                replay.append((snapshotId, target, merged[row].isStarred))
                merged[row].starred = target ? 1 : 0
            }
        }
        for (snapshotId, starred) in localStarredOverrides {
            if let row = merged.firstIndex(where: { $0.id == snapshotId }) {
                merged[row].starred = starred ? 1 : 0
            }
        }
        snapshots = merged
        refreshEmptyState()
        updateTableHeight()
        tableView.reloadData()
        saveCache(entryId: entryId)
        for item in replay {
            BearyAPI.shared.toggleSnapshotStar(entryId: entryId, snapshotId: item.snapshotId) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self, self.loadSeq == seq else { return }
                    switch result {
                    case .success(let resp):
                        let starred = (resp.starred ?? 0) == 1
                        self.pendingStarred.removeValue(forKey: item.snapshotId)
                        if let row = self.snapshots.firstIndex(where: { $0.id == item.snapshotId }) {
                            self.snapshots[row].starred = starred ? 1 : 0
                            self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: BearyMotion.rowAnimation)
                        }
                        self.saveCache(entryId: entryId)
                    case .failure(let error) where error.isOffline:
                        // 留账等下次对账，界面保持目标态。
                        self.saveCache(entryId: entryId)
                    case .failure:
                        self.pendingStarred.removeValue(forKey: item.snapshotId)
                        if let row = self.snapshots.firstIndex(where: { $0.id == item.snapshotId }) {
                            self.snapshots[row].starred = item.serverValue ? 1 : 0
                            self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: BearyMotion.rowAnimation)
                        }
                        self.saveCache(entryId: entryId)
                    }
                }
            }
        }
    }

    /// 当前列表 + 待同步账落盘（账号桶隔离；无登录账号不写）。
    private func saveCache(entryId: String) {
        // 假篇快照不落缓存文件。
        guard entryId != "dev-fake-snapshot" else { return }
        guard let accountId = accountId else { return }
        // 本轮缓存还没载入时内存账不全（磁盘账未读入），此时落盘
        // 会把磁盘上的离线星标/清空账覆盖掉；等缓存载入、回填或
        // 失败处理时再统一落盘。
        guard cacheLoadedSeq >= loadSeq else { return }
        hasCache = true
        BearySnapshotCache.save(accountId: accountId, entryId: entryId, record: BearySnapshotCache.Record(
            savedAt: Date().timeIntervalSince1970,
            snapshots: snapshots,
            pendingStarred: Dictionary(uniqueKeysWithValues: pendingStarred.map { (String($0.key), $0.value) }),
            pendingClear: pendingClear
        ))
    }

    /// 清空钮只在有快照且不在途时可用：空态／加载／失败隐藏，
    /// 清空在途禁用（忙碌态），不给假入口。
    private func refreshClearButton() {
        clearButton.isHidden = snapshots.isEmpty || isLoading || loadFailed
        clearButton.isEnabled = !isClearing
        BearyMotion.animateAlpha(clearButton, to: isClearing ? 0.4 : 1)
    }

    private func refreshEmptyState() {
        refreshClearButton()
        if isLoading {
            emptyStateView.isHidden = true
        } else if loadFailed {
            emptyStateView.configure(
                kind: .error,
                title: NSLocalizedString("snapshot.load_failed", comment: ""),
                subtitle: nil,
                iconName: "icon_history",
                actionTitle: NSLocalizedString("common.retry", comment: ""),
                actionIconName: "icon_refresh",
                onAction: { [weak self] in self?.retryTapped() }
            )
            emptyStateView.isHidden = false
        } else if snapshots.isEmpty {
            emptyStateView.configure(
                kind: .empty,
                title: NSLocalizedString("snapshot.empty", comment: ""),
                subtitle: nil,
                iconName: "icon_history",
                actionTitle: nil
            )
            emptyStateView.isHidden = false
        } else {
            emptyStateView.isHidden = true
        }
    }

    /// 清空落定：行交叉淡出、表高与空态同钟让位（旧写法高度瞬跳、
    /// 空态硬上）；减动效/未进窗口直设终值。
    private func applyClearedSnapshots() {
        refreshEmptyState()
        updateTableHeight()
        BearyMotion.crossfade(tableView) { self.tableView.reloadData() }
        if BearyMotion.animated(true), view.window != nil {
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction],
                           animations: { self.view.layoutIfNeeded() })
        }
    }

    private func updateTableHeight() {
        // 空态/失败态表高取下限与空态实测高＋上下留白的较大者
        //（标签选择器同款）：写死高在大字号标题换行时会溢出压说明；
        // 有行时按行数算、最多露 6 行。调用前 refreshEmptyState
        // 已 configure 到目标态（各回包路径同序）。
        let height: CGFloat
        if loadFailed || snapshots.isEmpty {
            let baseHeight = loadFailed ? Self.failedTableHeight : Self.emptyTableHeight
            let availableWidth = view.bounds.width > 0
                ? view.bounds.width - BearySpace.xxxl
                : max(bearyFallbackWidth(for: view) - BearySpace.xxxl, 0)
            height = max(baseHeight, emptyStateView.fittingHeight(forWidth: availableWidth) + BearySpace.lg)
        } else {
            height = CGFloat(min(snapshots.count, Self.maxVisibleRows)) * tableView.rowHeight
        }
        if tableHeightConstraint?.constant != height {
            tableHeightConstraint?.constant = height
        }
    }

    @objc private func clearTapped() {
        guard !isClearing, !snapshots.isEmpty else { return }
        BearyConfirmSheet.show(from: self, title: NSLocalizedString("snapshot.clear_title", comment: ""), message: NSLocalizedString("snapshot.clear_message", comment: ""), actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("snapshot.clear", comment: ""), style: .destructive, handler: { [weak self] in
                self?.clearSnapshots()
            }),
        ])
    }

    private func clearSnapshots() {
        guard let entryId = entry.id, !entryId.isEmpty, !isClearing else { return }
        // 假篇清空只清内存列表，不发请求。
        if entryId == "dev-fake-snapshot" {
            snapshots = []
            applyClearedSnapshots()
            return
        }
        // 作废在途的列表加载：清空前拉的服务端列表晚到不许把已清
        // 的快照画回来（缓存先画后清空可在刷新完成前点）。
        loadSeq += 1
        // 清空作废在途加载后缓存状态以当前内存为准，清空自己的
        // 落盘不被 saveCache 的未载入守卫挡下；扣住的服务端结果
        // 一并作废。
        cacheLoadedSeq = loadSeq
        heldServerResult = nil
        // 非云路线清空只清本地真源 + 记待清空账（云路恢复时
        // reconcile 重放 DELETE），不直连服务器（本地化批3 C）。
        // 游客本地篇／只留本机篇服务端无副本：纯本地清空不记
        // 无谓墓碑，之后新生成的本地快照照常显示。
        if let accountId,
           accountId == SessionManager.localAccountId || entry.isDeviceOnly
            || !BearySyncRouter.allowsBearyServerSync(accountId: accountId) {
            snapshots = []
            pendingClear = accountId != SessionManager.localAccountId && !entry.isDeviceOnly
            pendingStarred = [:]
            saveCache(entryId: entryId)
            applyClearedSnapshots()
            return
        }
        isClearing = true
        refreshClearButton()
        BearyAPI.shared.clearSnapshots(entryId: entryId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.isClearing = false
                switch result {
                case .success:
                    self.loadFailed = false
                    self.snapshots = []
                    self.pendingClear = false
                    self.pendingStarred = [:]
                    self.saveCache(entryId: entryId)
                    self.applyClearedSnapshots()
                case .failure(let error) where error.isOffline:
                    // 离线清空先本地生效、记待同步账，下次拉到服务端
                    // 列表时重放 DELETE（见 reconcile）。
                    self.loadFailed = false
                    self.snapshots = []
                    self.pendingClear = true
                    self.pendingStarred = [:]
                    self.saveCache(entryId: entryId)
                    self.applyClearedSnapshots()
                case .failure:
                    self.refreshClearButton()
                    BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                }
            }
        }
    }
}

// MARK: - 弹出（公告底 sheet 同款容器口径）

extension BearySnapshotListViewController {
    static func show(from presenter: UIViewController, entry: Entry, onRestoreSnapshotToEditor: ((BearyEntrySnapshot) -> Void)?) {
        // 暗格篇照常用快照（2026-12-10 Li 定）：看内容先过 Face ID，
        // 门在打开日记那一步（暗格列表／回收站恢复均走 BearyDiaryVaultGate），此处不再二次拦。
        let sheet = BearySnapshotListViewController(entry: entry)
        sheet.onRestoreSnapshotToEditor = onRestoreSnapshotToEditor
        BearySystemSheet.present(sheet, from: presenter)
    }
}

// MARK: - 行

private final class BearySnapshotRowCell: UITableViewCell {
    private let timeLabel = UILabel()
    private let subtitleLabel = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = .clear
        accessoryType = .disclosureIndicator
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.font = BearyDynamicType.tabularDigitsFont(ofSize: 17, weight: .semibold)
        timeLabel.adjustsFontForContentSizeCategory = true
        timeLabel.textColor = BearyColors.ink
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        subtitleLabel.font = BearyDynamicType.captionFont()
        subtitleLabel.adjustsFontForContentSizeCategory = true
        subtitleLabel.textColor = BearyColors.gray
        // 审查批3-23：整行合并朗读并带星标状态；星标形/层级待预览。
        timeLabel.isAccessibilityElement = false
        subtitleLabel.isAccessibilityElement = false
        contentView.addSubview(timeLabel)
        contentView.addSubview(subtitleLabel)
        NSLayoutConstraint.activate([
            timeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 11),
            timeLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            timeLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            subtitleLabel.topAnchor.constraint(equalTo: timeLabel.bottomAnchor, constant: 3),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -16),
            subtitleLabel.bottomAnchor.constraint(lessThanOrEqualTo: contentView.bottomAnchor, constant: -11),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(with snapshot: BearyEntrySnapshot, previousSnapshot: BearyEntrySnapshot? = nil) {
        // timeLabel.font 在当前 SDK 下是 UIFont?，init 里已赋 tabularDigitsFont，兜底同款。
        let titleFont = timeLabel.font ?? BearyDynamicType.tabularDigitsFont(ofSize: 17, weight: .semibold)
        if snapshot.isStarred,
           let starImage = BearyIconImages.image(named: "icon_star_fill", pointSize: titleFont.pointSize * 1.2) {
            // 行内星标只用官方手绘图标（icon_star_fill），不用文字符号星标；
            // 尺寸与字号走内联附件同款 1.2 倍、基线按 descender 对齐（心情附件同口径），
            // 模板图由 timeLabel.tintColor 着色，与正文同墨色。
            let attachment = NSTextAttachment()
            attachment.image = starImage
            let starSize = titleFont.pointSize * 1.2
            attachment.bounds = CGRect(x: 0, y: titleFont.descender, width: starSize, height: starSize)
            attachment.accessibilityLabel = NSLocalizedString("snapshot_list.starred.accessibility", comment: "")
            let title = NSMutableAttributedString(string: snapshot.displayDateString + "  ", attributes: [.font: titleFont, .foregroundColor: BearyColors.ink])
            title.append(NSAttributedString(attachment: attachment))
            timeLabel.tintColor = BearyColors.ink
            timeLabel.attributedText = title
        } else {
            // cell 复用时清掉旧的 attributedText，避免未加星行残留星标。
            timeLabel.attributedText = nil
            timeLabel.text = snapshot.displayDateString
        }
        subtitleLabel.text = snapshot.listSubtitle(previousSnapshot: previousSnapshot)
        var accessibilityParts = [snapshot.displayDateString]
        if snapshot.isStarred {
            accessibilityParts.append(NSLocalizedString("snapshot_list.starred.accessibility", comment: ""))
        }
        if let subtitle = subtitleLabel.text, !subtitle.isEmpty {
            // 副行视觉留 [gif:] 原文是定版口径，读屏 label 仍须净化记号。
            let spokenSubtitle = BearyText.accessibilityPlainText(subtitle)
            if !spokenSubtitle.isEmpty { accessibilityParts.append(spokenSubtitle) }
        }
        accessibilityLabel = accessibilityParts.joined(separator: ", ")
    }
}

// MARK: - UITableViewDataSource / UITableViewDelegate

extension BearySnapshotListViewController: UITableViewDataSource, UITableViewDelegate {
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        snapshots.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "BearySnapshotRowCell", for: indexPath) as? BearySnapshotRowCell else {
            return UITableViewCell()
        }
        // 列表 created_at 倒序，上一版本即下一行（更旧一条）。
        let previous = indexPath.row + 1 < snapshots.count ? snapshots[indexPath.row + 1] : nil
        cell.configure(with: snapshots[indexPath.row], previousSnapshot: previous)
        return cell
    }

    func tableView(_ tableView: UITableView, didHighlightRowAt indexPath: IndexPath) {
        guard indexPath.row < snapshots.count else { return }
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressDown(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didUnhighlightRowAt indexPath: IndexPath) {
        guard let cell = tableView.cellForRow(at: indexPath) else { return }
        BearyIconMotion.rowPressUp(on: cell.contentView)
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: BearyMotion.animated(true))
        let snapshot = snapshots[indexPath.row]
        BearySnapshotPreviewViewController.show(
            from: self,
            entryId: entry.id ?? "",
            snapshot: snapshot,
            // 打开预览时冻结当前版供对比（弹窗内不再随原篇变化漂移）。
            currentTitle: entry.title,
            currentContent: entry.content ?? "",
            onStarChanged: { [weak self] snapshotId, starred in
                guard let self = self else { return }
                self.localStarredOverrides[snapshotId] = starred
                if let row = self.snapshots.firstIndex(where: { $0.id == snapshotId }) {
                    self.snapshots[row].starred = starred ? 1 : 0
                    self.tableView.reloadRows(at: [IndexPath(row: row, section: 0)], with: BearyMotion.rowAnimation)
                }
                // 星标变化（含乐观翻转／回滚／服务端确认）同步进缓存，
                // 离线重开列表星标不丢；待同步账由 onStarPending 单记。
                if let entryId = self.entry.id { self.saveCache(entryId: entryId) }
            },
            onStarPending: { [weak self] snapshotId, target in
                guard let self = self else { return }
                if let target = target {
                    self.pendingStarred[snapshotId] = target
                } else {
                    self.pendingStarred.removeValue(forKey: snapshotId)
                }
                if let entryId = self.entry.id { self.saveCache(entryId: entryId) }
            },
            onRestoreToEditor: { [weak self] snapshot in
                self?.onRestoreSnapshotToEditor?(snapshot)
            }
        )
    }
}
