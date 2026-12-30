import UIKit
import MapKit
import CoreLocation

// O-2 拆分：取数：共用入口／翻页／静默重试（自 BearyDiaryMapViewController.swift 纯搬移，零行为变化）

extension BearyDiaryMapViewController {

    /// 续拉入口（脚部重试与滑到底自动续拉共用，原状态行旁重试按钮
    /// 的三路逻辑一字不动）：只重拉数据，不动地图视角（不调
    /// setRegion/showAnnotations、不重置 didInitialGeocode）、不动列表偏移、
    /// 不清地理编码缓存与已选组，因此重试前后视角与列表位置自然保留。
    /// 分页中断并解（#784）：中断且续拉游标还在时从游标续拉，已收页
    /// 与去重集保留、成功后整批成表，不从头重拉、不丢已收页；无游标
    /// 时（首页面失败）仍从头重拉。
    /// 触顶续拉（审计新一轮 03）：触顶且游标还在时从第 10 页末尾游标续拉
    /// 新一批（page 从 1 重新计、最多再 10 页），已收页保留、
    /// 成功后整批成表；失败时走失败分支保留已加载内容（fetchInterrupted
    /// 优先于 fetchCapped，下次重试即从中断处续拉）。
    /// 续拉在途置 isLoadingMore，脚部亮三点；回包由 applySharedLoad 的
    /// defer 清旗并切脚部态。
    func loadMoreEntries() {
        guard mapSource.isCurrent else { mapSource.requestIfNeeded(); return }
        if fetchInterrupted, let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            // 中断续拉走共用入口的 resume（从游标续翻，合并已收页，不从头重拉）。
            isLoadingMore = true
            fetchFailedWithData = false
            updateMapFooter()
            fetchSilentRetried = false
            fetchLastResumePage = fetchResumePage
            fetchLoadEpoch = BearyAPI.shared.authEpoch
            fetchLoadViewerId = SessionManager.shared.currentUser?.id
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: fetchResumePage, existing: fetchCollected, cacheResult: false
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else if fetchCapped, let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            // 触顶续拉走共用入口的 resume（从第 10 页末尾游标续拉新一批，
            // page 从 1 重新计、最多再 10 页；已收页保留，不从头重拉）。
            isLoadingMore = true
            fetchFailedWithData = false
            updateMapFooter()
            fetchSilentRetried = false
            fetchLastResumePage = 1
            fetchLoadEpoch = BearyAPI.shared.authEpoch
            fetchLoadViewerId = SessionManager.shared.currentUser?.id
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: 1, existing: fetchCollected, cacheResult: false
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else {
            // 有数据时才留“加载中…”作刷新提示（旧列表即占位）；无数据时
            // fetchAllEntries 走骨架，状态行留空。
            if !allEntries.isEmpty { setStatusTextFaded(BearyRepeatedCopy.loading) }
            fetchAllEntries()
        }
    }

    /// 开发者模式变化：强制态切换直接置态渲染；清除后走一次正常重拉。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedMap" else { return }
        applyDevForcedMap()
    }

    private func resetMapIllustration() {
        guard mapLoadCompleteForIllustration else { return }
        mapLoadCompleteForIllustration = false
        if groups.isEmpty, mapEmptyStateView != nil { configureMapEmptyContent() }
    }

    /// 开发者模式地图强制态（仅内存）：error 亮失败页、empty 走空回包路、
    /// loading 只显“加载中…”；不发请求。
    func applyDevForcedMap() {
        resetMapIllustration()
        switch BearyDevPreviewState.forcedMap {
        case .none:
            fetchAllEntries()
        case .error:
            showFailureState()
        case .empty:
            allEntries = []
            regroupAndGeocode()
        case .loading:
            setStatusTextFaded(BearyRepeatedCopy.loading)
        }
    }

    /// 无数据时的取数起步：列表改出骨架行、状态行留空；有数据时只后台刷新，
    /// 列表与状态行都不动（旧内容即占位）。
    func beginLoadingIfEmpty() {
        guard allEntries.isEmpty else { return }
        isLoadingEntries = true
        statusLabel.text = ""
        tableView.reloadData()
        refreshListSheetSizing()
    }

    func fetchAllEntries(resetSilentRetry: Bool = true) {
        guard mapSource.isCurrent else { mapSource.requestIfNeeded(); return }
        // 开发者模式强制态（仅内存）：不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedMap != .none {
            applyDevForcedMap()
            return
        }
        // 新一批取数开始：静默重试额度归零（静默重发本身调本方法时传 false，
        // 不把刚用掉的额度清回去）；同时快照会话供重试前重比。
        if resetSilentRetry { fetchSilentRetried = false }
        fetchLoadEpoch = BearyAPI.shared.authEpoch
        fetchLoadViewerId = SessionManager.shared.currentUser?.id
        // 扫荡 130：新一轮取数开始即记下当前视野——整批解析完成时只有
        // 用户没动过地图才整体调整（见 applyGeocodedGroups）。
        if !didInitialGeocode {
            regionBeforeFirstGeocode = mapView.region
        }
        resetMapIllustration()
        beginLoadingIfEmpty()
        fetchCapped = false
        isLoadingMore = false
        fetchFailedWithData = false
        if allEntries.isEmpty { updateMapFooter() }
        // C3：全量取数走共用入口（内存 → 完整存档 → 网络，在途共用）；
        // 本页只消费结果（成表/部分成表/失败态），分页与截断口径归加载器。
        // 起步（代次＋游标复位＋共用加载＋代次守卫分发）
        // BearySharedEntryLoader.startFreshLoad。
        BearySharedEntryLoader.startFreshLoad(
            scope: entriesScope,
            generation: &loadGeneration,
            collected: &fetchCollected,
            resumeBefore: &fetchResumeBefore,
            resumeBeforeId: &fetchResumeBeforeId,
            resumePage: &fetchResumePage,
            interrupted: &fetchInterrupted,
            isCurrentGeneration: { [weak self] generation in self?.loadGeneration == generation },
            apply: { [weak self] load in self?.applySharedLoad(load) }
        )
    }

    /// 共用取数回包应用（与旧 fetchEntriesPage 的终态分支一一对应）：
    /// 完整 → 整批成表；部分 → 按有无旧数据成表或保旧表 + 续拉游标；
    /// nil（首页面失败）→ 无数据走失败页、有数据保旧表。
    func applySharedLoad(_ load: BearySharedEntryLoader.SharedEntryLoad?) {
        guard mapSource.isCurrent, fetchLoadEpoch == BearyBookmarkStore.currentOwner().authEpoch,
              fetchLoadViewerId == SessionManager.shared.currentUser?.id else { return }
        // 续拉收尾（全部退出分支共用）：清在途旗、按最新取数态切脚部。
        defer {
            isLoadingMore = false
            updateMapFooter()
        }
        isLoadingEntries = false
        guard let load = load else {
            // 失败静默自动重试一次：首败重拉同一批（游标／页码不动），
            // 再败才落失败态；已重试过或会话已变时不重试。
            if trySilentRetry(isPartial: false) { return }
            if allEntries.isEmpty {
                showFailureState()
                setStatusTextFaded(NSLocalizedString("map.diary_load_failed", comment: ""))
                // 骨架已清旗，列表须重刷清掉骨架行（失败页在上层，
                // 骨架行不可继续留在它后面）。
                tableView.reloadData()
                refreshListSheetSizing()
            } else {
                fetchInterrupted = fetchResumeBefore != nil
                fetchFailedWithData = true
                setStatusTextFaded(NSLocalizedString("map.network_seems_slow_showing_loaded", comment: ""))
                // 半截存档先画时可能亮着骨架（无组），终态失败保图
                // 须重刷清骨架行，列表与视角位置不动。
                tableView.reloadData()
                refreshListSheetSizing()
            }
            return
        }
        guard mapSource.acceptPage(load.entries) else { return }
        fetchCollected = mapSource.project(load.entries)
        fetchResumeBefore = load.resumeBefore
        fetchResumeBeforeId = load.resumeBeforeId
        fetchResumePage = load.resumePage
        if load.isPartial {
            // 半截存档先画（本地化二三轮 A）：加载器 deliverKeepingFlight
            // 后网络终态仍在途、同 generation 再回包——partial 先落
            // allEntries 聚合出图（不置完整/截断标记），不走静默重试
            // （重试会换 generation 挂同一在途，终态失败时 partial 又
            // 没落表、整页落失败页）。已有旧数据时不覆盖（旧图不比
            // 半截存档旧），等终态全量替换；终态失败时 allEntries
            // 已有 partial 图，走下方保图分支不进失败页；partial 无
            // 可展示篇（全暗格/上锁滤掉）则保持骨架等终态，无
            // partial 可保留时终态失败照旧进失败页。迟到 partial
            // 由 startFreshLoad 的 generation 守卫丢弃，不盖新数据。
            if load.source == .archive {
                if allEntries.isEmpty, !fetchCollected.isEmpty {
                    fetchCapped = false
                    failureStateView.isHidden = true
                    allEntries = fetchCollected
                    regroupAndGeocode()
                }
                if groups.isEmpty {
                    // 无组先保持骨架等终态（不亮假空态），重刷表
                    // 让骨架行落位；终态分支再清骨架。
                    isLoadingEntries = true
                    tableView.reloadData()
                    refreshListSheetSizing()
                }
                return
            }
            // 中途失败同样先静默重拉失败页一次（已收页保留、游标即失败页），
            // 再败才按既有口径成表／保旧表＋留重试入口。
            if trySilentRetry(isPartial: true) { return }
            fetchInterrupted = true
            if allEntries.isEmpty {
                // 无旧数据、中途断了：部分页成表，不丢已收页；展示集是部分
                // 结果、不是截断的 500 篇，清截断标记。暂存结果里若一个
                // 可展示的地点组都没有，则仍走可重试的失败页。
                fetchCapped = false
                failureStateView.isHidden = true
                allEntries = fetchCollected
                regroupAndGeocode()
                if groups.isEmpty {
                    showFailureState()
                    setStatusTextFaded(NSLocalizedString("map.diary_load_failed", comment: ""))
                } else {
                    fetchFailedWithData = true
                    setStatusTextFaded(NSLocalizedString("map.status.partial", comment: ""))
                }
            } else {
                // 已有数据时网络失败不清空地图：保留已加载聚合，状态行明示；
                // 失败态亮脚部重试，列表与视角位置不动（重刷只清
                // 半截存档先画时可能亮着的骨架行）。
                fetchFailedWithData = true
                setStatusTextFaded(NSLocalizedString("map.network_seems_slow_showing_loaded", comment: ""))
                tableView.reloadData()
                refreshListSheetSizing()
            }
            return
        }
        failureStateView.isHidden = true
        fetchInterrupted = false
        fetchFailedWithData = false
        fetchCapped = load.isCapped
        mapLoadCompleteForIllustration = !load.isCapped
        // 触顶时不留行旁入口（审计新一轮 03 的入口已由脚部取代）：有续拉游标
        // 时滑到底自动续拉，无游标（末页满页却无 createdAt/id）则到头。
        allEntries = load.isCapped ? fetchCollected : mapSource.project(load.entries, includeMissingLocal: true)
        regroupAndGeocode()
        // 失败页收起过 sheet：取数成功后补弹回来（用户没手动收过时才有此旗）。
        if listSheetDismissedForFailure {
            listSheetDismissedForFailure = false
            presentListSheet()
        }
    }

    /// 列表底部脚部（广场／时间线同款 BearyLoadMoreFooterView，不另写一套）：
    /// 续拉在途亮 3 个跳动点；有内容取数失败亮 failed＋重试（点按走
    /// loadMoreEntries）；完整取完且有内容亮“没有更多了”；首屏骨架期、
    /// 触顶待拉（滑到底才拉，拉起才亮点）、无数据时不挂脚部。
    func updateMapFooter() {
        // sheet 内状态行重试钮与脚部失败态同步显隐：有内容取数失败时才亮。
        statusRetryButton.isHidden = !fetchFailedWithData
        let state: BearyLoadMoreFooterView.State = {
            if isLoadingEntries, groups.isEmpty { return .hidden }
            if isLoadingMore { return .loading }
            if fetchFailedWithData { return .failed }
            if fetchCapped { return .hidden }
            if !allEntries.isEmpty { return .end }
            return .hidden
        }()
        loadMoreFooterView.setState(state)
        loadMoreFooterView.onRetry = { [weak self] in self?.loadMoreEntries() }
        // 空态表尾在位时分页脚部不抢位（无组时脚部本就 hidden，
        // 摘表尾会把空态一起摘掉）；空态撤下后下轮重算自然接管。
        if tableView.tableFooterView != nil, tableView.tableFooterView !== loadMoreFooterView {
            lastMapFooterSignature = ""
            return
        }
        let width = tableView.bounds.width > 0 ? tableView.bounds.width : view.bounds.width
        let signature = "\(state)-\(Int(width))"
        if signature == lastMapFooterSignature, tableView.tableFooterView != nil { return }
        lastMapFooterSignature = signature
        guard state != .hidden else {
            tableView.tableFooterView = nil
            return
        }
        loadMoreFooterView.frame = CGRect(x: 0, y: 0, width: width, height: BearyLoadMoreFooterView.height)
        tableView.tableFooterView = loadMoreFooterView
    }

    /// 失败静默自动重试一次（2026-11-22 Li 定，盲盒 poolSilentRetried 同款）：
    /// 每批首次取数失败（nil 整批失败／isPartial 中途失败）先静默重拉同一页，
    /// 再失败才落失败态，点按重试入口保留。返回 true 表示已重发、调用方
    /// 不再应用本次回包。
    /// 重发口径：有游标时从当前游标续拉失败页——中途失败用刚落袋的
    /// fetchResumePage（失败页页码），首页面失败用本次请求的
    /// fetchLastResumePage；已收页（fetchCollected）原样带上，不丢已收页、
    /// 不改游标、不改三路续拉逻辑；无游标时重新全量（静默重发不重置额度）。
    /// 不重试：已重试过一次；会话已变（退出／切号／401 结算的 nil，发起时
    /// 的代次／账号与现值对不上）。被取消的旧回包已由代次门控丢弃，不会走到这里。
    /// 离线：加载器丢弃页错误，页内无法区分离线与 5xx，不单独设门；
    /// API 层 GET 网络错已先重试过一次，重试总次数仍封顶在一次。
    func trySilentRetry(isPartial: Bool) -> Bool {
        guard !fetchSilentRetried else { return false }
        guard fetchLoadEpoch == BearyAPI.shared.authEpoch,
              fetchLoadViewerId == SessionManager.shared.currentUser?.id else { return false }
        fetchSilentRetried = true
        if let before = fetchResumeBefore, let beforeId = fetchResumeBeforeId {
            loadGeneration += 1
            let generation = loadGeneration
            BearySharedEntryLoader.shared.loadResuming(
                scope: entriesScope, resumeBefore: before, resumeBeforeId: beforeId,
                resumePage: isPartial ? fetchResumePage : fetchLastResumePage,
                existing: fetchCollected, cacheResult: false
            ) { [weak self] load in
                DispatchQueue.main.async {
                    guard let self = self, generation == self.loadGeneration else { return }
                    self.applySharedLoad(load)
                }
            }
        } else {
            fetchAllEntries(resetSilentRetry: false)
        }
        // 重发在途时无内容仍亮骨架，不露假空态（有内容时旧列表即占位）。
        if groups.isEmpty { isLoadingEntries = true }
        return true
    }
}
