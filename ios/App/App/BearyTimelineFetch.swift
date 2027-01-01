import UIKit

// O-2 拆分：时间线时间线拉取（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 时间线拉取


    /// 开发者模式变化：日期 / 假日记改动走整页重拉（锚点按假日重算）；
    /// 强制态直接置态渲染；字号只重载表（字号在 configure 时重算）。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        switch kind {
        case "date", "fakeEntries":
            reloadTimeline(keepSelectedDay: false)
        case "forcedTimeline":
            applyDevForcedTimeline()
        case "font":
            tableView.reloadData()
        case "festivalFall":
            // 开发者改指定节日：本页旧层当场收（关掉即停、换节日免得
            // 回页被旧层挡住不飘新节日）；打开时开发者页已当场飘，
            // 时间线等回页触发，不在设置页底下空飘。
            festivalFallOverlay?.onFinished = nil
            festivalFallOverlay?.dismiss()
            festivalFallOverlay = nil
        default:
            break
        }
    }

    /// 开发者模式时间线强制态（仅内存）：error / empty / loading 直接置态渲染，不发请求；
    /// 清除后走一次正常重拉。
    func applyDevForcedTimeline() {
        switch BearyDevPreviewState.forcedTimeline {
        case .none:
            reloadTimeline(keepSelectedDay: false)
        case .error:
            timelineState = .failed
            timelineUnauthorized = false
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        case .empty:
            timelineState = .loaded
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        case .loading:
            timelineState = .loading
            timelineEntries = []
            dayEntries = []
            tableView.reloadData()
            updateChrome()
        }
    }

    /// MCP 收编落本地后静默刷新首屏（退役账号读本地、未退役走增量）。
    @objc func handleMCPInboxDidLand() {
        guard isViewLoaded, SessionManager.shared.currentUser != nil else { return }
        loadTimelineFirstPage()
    }

    func loadTimelineFirstPage(completion: (() -> Void)? = nil, force: Bool = false, paperKeys: Set<String>? = nil) {
        // 截图测试种子：只画缓存快照，不发首拉——种子态网络模拟为离线，首拉必失败，
        // 失败态会顶掉已落表的种子内容；静默对齐／下拉／重载都走这里，种子态一律跳过。
        // 只在 -BearyScreenshotSeed 启动参数下生效，产品行为不动。
        if BearyScreenshotSeed.isSeedEnabled {
            // 矩阵空／失败态（截图测试 53／54）：缓存快照已落表，
            // 强制态在此顶掉种子内容置空／失败态；无强制态照旧跳过。
            if BearyDevPreviewState.forcedTimeline != .none {
                applyDevForcedTimeline()
            }
            completion?()
            return
        }
        // 账号隔离：任何一次真实取数即结束首帧身份待确认态（见 identityPendingFirstLoad）。
        identityPendingFirstLoad = false
        // 112：在途跳过（force 除外）——跳过时不 bump seq、不改状态，
        // 在途回包自会渲染；completion 暂存、在途匹配完成时补调。
        if timelineFirstPageInFlight && force == false {
            if let completion = completion {
                timelineFirstPagePendingCompletions.append(completion)
            }
            return
        }
        // 本次刷新真正启动：旧失败条收起，本次结果自会再定。
        setRefreshFailedBannerVisible(false)
        // 开发者模式强制态（仅内存）：不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedTimeline != .none {
            applyDevForcedTimeline()
            completion?()
            return
        }
        timelineFirstPageSeq += 1
        // 审计 r16 第 17 项：首拉重开即清分页退避（新一轮分页从头计）。
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        let seq = timelineFirstPageSeq
        timelineFirstPageInFlight = true
        timelineState = .loading
        updateChrome()
        // M2：已有行只更新变化行——刷新前记下旧分区，成功后若分区结构（日期键序列）
        // 不变则按行 diff 插删改，否则回落整表 reloadData（首屏旧表为空时同样 reloadData）。
        let oldSections = currentSections()
        let hadOldRows = timelineEntries.isEmpty == false
        // Resolve known local routes first. Their terminal page already
        // performs the local read, so no provisional repaint/merge is needed.
        let authEpoch = SessionManager.shared.currentAuthEpoch
        if oldestPaperFirst && !BearyDevPreviewState.fakeEntriesEnabled {
            timelineLoadingMore = false
            readPaperPage(first: true, completion: completion, keys: paperKeys)
            return
        }
        if BearyDevPreviewState.fakeEntriesEnabled {
            fetchTimelineFirstPageFromServer(
                seq: seq, oldSections: oldSections, hadOldRows: hadOldRows,
                force: force, completion: completion)
            return
        }
        guard let uid = SessionManager.shared.currentUser?.id else {
            loadTimelineLocalFirstPage(
                seq: seq, userId: SessionManager.localAccountId, authEpoch: authEpoch,
                oldSections: oldSections, hadOldRows: hadOldRows,
                completion: completion)
            return
        }
        if BearyMCPInboxSync.isServerListRetired(userId: uid)
            || BearyEntrySync.shared.roadKind(for: uid) == .local {
            loadTimelineLocalFirstPage(
                seq: seq, userId: uid, authEpoch: authEpoch,
                oldSections: oldSections, hadOldRows: hadOldRows,
                completion: completion)
            return
        }
        dayDiskReadQueue.async { [weak self] in
            let bucket = SessionManager.localAccountId
            let revision = BearyEntrySyncStore.archiveRevision(accountId: bucket)
            let localComplete = BearyEntrySyncStore.loadAllEntries(accountId: bucket)
            let stable = revision > 0 && BearyEntrySyncStore.archiveRevision(accountId: bucket) == revision
            DispatchQueue.main.async {
                guard let self else { return }
                guard seq == self.timelineFirstPageSeq,
                      SessionManager.shared.currentUser?.id == uid,
                      SessionManager.shared.currentAuthEpoch == authEpoch else {
                    self.endCustomPullRefresh()
                    return
                }
                if let localComplete {
                    // Complete and readable readers enumerate the same day files,
                    // decode via loadDay and deduplicate with the same ordering.
                    // Reuse only this actual complete snapshot; if the archive
                    // changed, the terminal reader obtains fresh data as before.
                    self.loadTimelineLocalFirstPage(
                        seq: seq, userId: uid, authEpoch: authEpoch,
                        completeSnapshot: stable ? localComplete : nil,
                        snapshotRevision: stable ? revision : nil,
                        oldSections: oldSections, hadOldRows: hadOldRows,
                        completion: completion)
                } else {
                    // Only the server fallback needs a provisional local paint.
                    // Finish it before selecting the server cursor, preserving
                    // the old queue ordering and old section diff semantics.
                    let startServer = { [weak self] in
                        guard let self else { return }
                        guard seq == self.timelineFirstPageSeq,
                              SessionManager.shared.currentUser?.id == uid,
                              SessionManager.shared.currentAuthEpoch == authEpoch else {
                            self.endCustomPullRefresh()
                            return
                        }
                        self.fetchTimelineFirstPageFromServer(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows,
                            force: force, completion: completion)
                    }
                    if self.timelineEntries.isEmpty {
                        self.paintLocalFirstPageIfEmpty(seq: seq, completion: startServer)
                    } else {
                        self.mergeLocalOnlyIntoTimeline(seq: seq, completion: startServer)
                    }
                }
            }
        }
    }

    /// 服务器首拉（仅本地不完整存量）：常规刷新先走 since 增量，
    /// 空表／force／游标取不到走全量；成功整表替换后本地 overlay
    /// 再并一次（幂等），失败保留本地合并结果不进失败态。
    private func fetchTimelineFirstPageFromServer(seq: Int, oldSections: [DaySection], hadOldRows: Bool, force: Bool, completion: (() -> Void)?) {
        if force == false,
           let head = timelineEntries.first,
           let cursor = head.createdAt,
           let headId = head.id, !headId.isEmpty {
            loadTimelineSince(
                seq: seq, oldSections: oldSections, hadOldRows: hadOldRows,
                cursor: cursor, headId: headId, completion: completion
            )
        } else {
            fetchTimelineFirstPageFull(
                seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
            )
        }
    }

    /// 113：首屏全量取数（原 loadTimelineFirstPage 的取数体，不动口径；
    /// since 失败/无新条目时同一 seq/在途标记内续发本函数，不再过在途守卫）。
    func fetchTimelineFirstPageFull(seq: Int, oldSections: [DaySection], hadOldRows: Bool, completion: (() -> Void)? = nil) {
        // A4：回包处理（自发请求与接手预取共用；BearyAPI 回调不在主线程，
        // 先回主线程；旧回包凭 seq 丢弃，丢弃时仍结束刷新指示）。
        let handleResult: (Result<EntryList, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 旧回包直接丢弃（见 timelineFirstPageSeq 注释）：表与模型均已由新加载接管。
                // 卡死路径修法：丢弃时仍结束刷新指示（只跳过模型更新），不让
                // “旧请求被取代”等于“刷新头永不结束”；后续新加载的完成分支
                // 因旗标已清而 no-op，不会二次复位。
                // 112：在途标记归新请求所有，丢弃分支不动标记（新请求完成时清）；
                // 暂存的 completion 同样归新请求完成时补调，此处不补调。
                guard seq == strongSelf.timelineFirstPageSeq else {
                    strongSelf.endCustomPullRefresh()
                    return
                }
                strongSelf.timelineFirstPageInFlight = false
                // 开发者模式强制态（仅内存）：真实回包（成功或失败）一律不接受，按强制态渲染。
                if BearyDevPreviewState.forcedTimeline != .none {
                    strongSelf.applyDevForcedTimeline()
                    strongSelf.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
                    return
                }
                switch result {
                case .success(let list):
                    strongSelf.timelineEntries = BearyCursorPageLoad.dedupedById(list.entries ?? [], id: { $0.id })
                    // B-G7: patch the day-panel copy from the fresh timeline copy
                    // before diff/reload, so both copies render the same state.
                    strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                    strongSelf.trashCountValue = max(0, list.trashCount ?? 0)
                    strongSelf.trashCountKnown = true
                    strongSelf.countsValue = list.tlCounts
                    strongSelf.timelineHasMore = (list.entries ?? []).count >= strongSelf.firstPageLimit
                    // 110：首屏成功即写时间线缓存（下次冷启动缓存优先；
                    // 只在已登录时写，避免游客态写 guest 桶；失败不写）。
                    if let uid = SessionManager.shared.currentUser?.id {
                        BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: strongSelf.timelineEntries, hasMore: strongSelf.timelineHasMore, trashCount: strongSelf.trashCountValue, counts: strongSelf.countsValue)
                    }
                    // 开发者模式 1000 篇假日记（仅内存）：快照已存真实首屏，
                    // 此处再替换内存模型、停分页；当日面板随假模型派生（不写日缓存，见 derive 内守卫）。
                    if BearyDevPreviewState.fakeEntriesEnabled {
                        strongSelf.timelineEntries = BearyDeveloperMode.shared.makeFakeEntries(count: 1000)
                        strongSelf.timelineHasMore = false
                        if let key = strongSelf.selectedDayKey {
                            strongSelf.deriveDayPanelFromFirstPageIfCovered(key: key, source: .server)
                        }
                    }
                    strongSelf.lastTimelineFirstPageSuccessAt = Date()
                    // 112：keepDay 刷新的增量当日面板——首屏已覆盖选中日时
                    // 直接派生，不再另发当日请求；未覆盖或失败时回落正向拉取。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        strongSelf.deriveDayPanelFromFirstPageIfCovered(key: deferredKey, source: .server)
                    }
                    strongSelf.timelineState = .loaded
                    strongSelf.timelinePageFailed = false
                    strongSelf.updateCountsLabel()
                    // 同上：计数写入后重算表头高度，防统计行被压缩裁剪。
                    strongSelf.refreshHeaderHeight()
                    // 140 止血：首屏整表替换成服务端旧列表后，把本地
                    // 独有篇并回模型（后台读桶，seq 守卫防旧回包）。
                    if !BearyDevPreviewState.fakeEntriesEnabled {
                        strongSelf.mergeLocalOnlyIntoTimeline(seq: seq)
                    }
                case .failure(let error):
                    // 游客本地日记：从未登录过的游客首拉 401 不算失败——本地行
                    // 已在表里（见 applyGuestLocalTimeline），或 reloadTimeline 清表
                    // 后可从本地 −1 桶恢复（见 restoreGuestLocalTimelineIfNeeded），
                    // 不亮失败条、不置失败态、不清已有行（与 fetchDayEntries
                    // 的游客口径一致）；无本地日记的游客仍走旧失败态。
                    if SessionManager.shared.currentUser == nil,
                       !SessionManager.shared.hasPriorSession {
                        strongSelf.restoreGuestLocalTimelineIfNeeded()
                    }
                    if !strongSelf.timelineEntries.isEmpty {
                        // 本地先画/旧行在屏：服务器失败不置失败态、不清行，
                        // 只亮刷新失败条；hasMore 按本地首屏宽估，翻页走
                        // 现有本地存档切页兜底。
                        strongSelf.timelineState = .loaded
                        strongSelf.timelinePageFailed = false
                        strongSelf.timelineHasMore = strongSelf.timelineEntries.count >= strongSelf.firstPageLimit
                        strongSelf.setRefreshFailedBannerVisible(true)
                        strongSelf.refreshHeaderHeight()
                    } else {
                        strongSelf.timelineState = .failed
                        // 已有内容时首拉失败不 toast、不清列表，改由列表顶的原位失败条提示
                        //（私信会话列表／广场同款）；空表仍走 updateChrome 的居中失败态。
                        if hadOldRows {
                            strongSelf.setRefreshFailedBannerVisible(true)
                        }
                    }
                    if case .unauthorized = error, strongSelf.timelineEntries.isEmpty {
                        strongSelf.timelineUnauthorized = true
                    }
                    if case .network = error {
                        strongSelf.timelineFailureIsNetwork = true
                    } else {
                        strongSelf.timelineFailureIsNetwork = false
                    }
                    // 112：首屏失败时暂存的当日面板仍需刷新——回落正向拉取，
                    // 面板失败态与旧口径一致（面板不被首屏失败拖空）。
                    // 选区已切走时不回落（新日的正向拉取自有面板归属）。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        if strongSelf.selectedDayKey == deferredKey {
                            strongSelf.fetchDayEntries(key: deferredKey, clear: false)
                        }
                    }
                }
                let diffEligible: Bool
                if case .success = result { diffEligible = true } else { diffEligible = false }
                strongSelf.finishTimelineFirstPage(
                    diffEligible: diffEligible, oldSections: oldSections,
                    hadOldRows: hadOldRows, completion: completion
                )
            }
        }
        // A4：接手在途预取——同账号的首屏请求已在途时
        // 不再另发一份，复用同一份回包走同一套首拉渲染；seq 与在途标记
        // 归本函数所有，预取回包到时按首拉口径渲染并清标记。
        if let uid = SessionManager.shared.currentUser?.id,
           BearyTimelinePrefetch.adoptFirstPageIfInFlight(userId: uid, vis: nil, completion: handleResult) {
            return
        }
        BearyAPI.shared.fetchTimelineFirstPage(completion: handleResult)
    }

    /// 113：首屏收尾（原 loadTimelineFirstPage 的尾巴，全量与 since 共用）——
    /// diff 成功即插删改、否则整表重载；结束下拉头/菊花；补调 completion
    /// 与在途暂存的 completion。
    func finishTimelineFirstPage(diffEligible: Bool, oldSections: [DaySection], hadOldRows: Bool, completion: (() -> Void)?) {
        // 动效 A2：分区结构变了（新日期分区／空表首篇）首屏行 diff
        // 必回落，改走分区 diff 局部插删；骨架首载仍走下方整表＋
        // 错峰入场，不被分区 diff 抢。空表无骨架（空态在屏）时
        // 首篇以 insertSections fade 落点，空态由 updateChrome 退场。
        if diffEligible, tableView.window != nil,
           applyFirstPageDiff(oldSections: oldSections)
            || applySectionDiff(oldSections: oldSections) {
            // diff 已插删改，跳过整表重载。
        } else {
            // 纯本地直接显示：整表重载直接落位，不播骨架淡出后的错峰入场。
            tableView.reloadData()
        }
        // 首屏已落表：之后重载恢复 60ms/8px 入场错峰；本次是否错峰
        // 由上面分支在置位前判定，故首进直接落位、之后仍错峰。
        if !timelineEntries.isEmpty || !dayEntries.isEmpty {
            hasShownTimelineRows = true
        }
        updateChrome()
        if isCustomPullRefreshing {
            // 自定义下拉回包到即收回（第 2 项后无 0.5 秒最低展示，消息页同款已同步去掉）。
            self.endCustomPullRefresh()
        } else {
        }
        completion?()
        // 112：在途跳过时暂存的 completion 在此补调（匹配完成才调；
        // 失败同样补调——调用方按失败快照处理，不静默吞掉）。
        let pendingFirstPageCompletions = timelineFirstPagePendingCompletions
        timelineFirstPagePendingCompletions.removeAll()
        for pendingCompletion in pendingFirstPageCompletions {
            pendingCompletion()
        }
        // 刷新跑完后栏回到可见（下拉刷新/首拉均经此收口）。
        restoreChromeAfterTimelineAction()
        if timelineState == .loaded { refreshPaperPins() }
    }

    /// 113 since 增量刷新：只拉比首条新的时间线条目，前插合并，不动
    /// hasMore、不重置滚动位置（diff 插行在顶部，旧行下推不跳顶）。
    /// 失败或无新条目时同一 seq/在途标记内回落全量；计数只在回包带值时
    /// 更新（since 回包不含 recent_published，计数仍在）。
    func loadTimelineSince(seq: Int, oldSections: [DaySection], hadOldRows: Bool, cursor: Int, headId: String, completion: (() -> Void)? = nil) {
        let knownIds = Set(timelineEntries.compactMap { $0.id })
        BearyAPI.shared.fetchEntriesSince(
            scope: .timeline, since: cursor, sinceId: headId,
            sortKey: { $0.createdAt }, knownIds: knownIds,
        ) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 旧回包直接丢弃（全量同款）：只结束刷新指示，不动模型。
                guard seq == strongSelf.timelineFirstPageSeq else {
                    strongSelf.endCustomPullRefresh()
                    return
                }
                // 开发者模式强制态（仅内存）：在途增量回包不接受，按强制态渲染。
                if BearyDevPreviewState.forcedTimeline != .none {
                    strongSelf.timelineFirstPageInFlight = false
                    strongSelf.applyDevForcedTimeline()
                    strongSelf.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
                    return
                }
                switch result {
                case .failure:
                    strongSelf.fetchTimelineFirstPageFull(
                        seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                    )
                case .success(let result):
                    // 补拉带缺口：不谎报成功，走失败同款回落全量首拉。
                    if result.hasGap {
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    let fresh = result.entries
                    let firstList = result.firstList
                    // 开发者模式 1000 篇假日记：增量前插不混入假模型，走全量由注入点统一处理。
                    if BearyDevPreviewState.fakeEntriesEnabled {
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    // 发布后插顶竞态：静默 since 请求发出后、回包前，refreshAfterPublish
                    // 的单篇回包可能已把新篇插进模型；knownIds 是请求发出时拍的，不含它，
                    // 服务端会把它再吐回来——此处凭当前模型二次去重，否则模型里出现重复行
                    //（diff 的 newIndexById 守卫会回落 reloadData，但重复行本身已进模型）。
                    let currentIds = Set(strongSelf.timelineEntries.compactMap { $0.id })
                    let newItems = BearyCursorPageLoad.dedupedById(fresh, id: { $0.id }).filter { entry in
                        guard let entryId = entry.id else { return false }
                        return !knownIds.contains(entryId) && !currentIds.contains(entryId)
                    }
                    if newItems.isEmpty {
                        // 无新条目：仍走全量 diff 口径对齐一次互动态等字段，
                        // 模型与表结构不变（diff 无变化即不动表），故不闪、不丢。
                        strongSelf.fetchTimelineFirstPageFull(
                            seq: seq, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion
                        )
                        return
                    }
                    strongSelf.timelineFirstPageInFlight = false
                    strongSelf.timelineEntries = newItems + strongSelf.timelineEntries
                    // B-G7 同款：先 patch 当日面板的旧行互动态，再前插选中日新篇。
                    strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                    if let selectedKey = strongSelf.selectedDayKey, strongSelf.dayEntriesKey == selectedKey {
                        let dayNew = newItems.filter { entry in
                            guard let created = entry.createdAt else { return false }
                            return BearyBeijingDay.dayKey(ofMs: created, tzName: entry.tzName) == selectedKey
                        }
                        if !dayNew.isEmpty {
                            let dayKnown = Set(strongSelf.dayEntries.compactMap { $0.id })
                            let dayFresh = dayNew.filter { entry in
                                guard let entryId = entry.id else { return false }
                                return !dayKnown.contains(entryId)
                            }
                            if !dayFresh.isEmpty {
                                strongSelf.dayEntries = dayFresh + strongSelf.dayEntries
                                if let cachedDay = strongSelf.dayEntriesCache[selectedKey] {
                                    strongSelf.cacheDayEntries(key: selectedKey, entries: dayFresh + cachedDay)
                                }
                            }
                        }
                    }
                    if let trashCount = firstList.trashCount {
                        strongSelf.trashCountValue = max(0, trashCount)
                        strongSelf.trashCountKnown = true
                    }
                    if let counts = firstList.tlCounts { strongSelf.countsValue = counts }
                    // hasMore 不动：since 只补头部，旧页分页游标不受影响。
                    if let uid = SessionManager.shared.currentUser?.id {
                        BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: strongSelf.timelineEntries, hasMore: strongSelf.timelineHasMore, trashCount: strongSelf.trashCountValue, counts: strongSelf.countsValue)
                    }
                    strongSelf.lastTimelineFirstPageSuccessAt = Date()
                    // 112 keepDay 同款：首屏已覆盖选中日时直接派生当日面板。
                    if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                        strongSelf.deferredDayKeyForFirstPage = nil
                        strongSelf.deriveDayPanelFromFirstPageIfCovered(key: deferredKey, source: .server)
                    }
                    strongSelf.timelineState = .loaded
                    strongSelf.timelinePageFailed = false
                    strongSelf.updateCountsLabel()
                    strongSelf.refreshHeaderHeight()
                    // 140 止血：增量前插后同样并回本地独有篇（模型里
                    // 已有则合并无变化、不动表）。
                    strongSelf.mergeLocalOnlyIntoTimeline(seq: seq)
                    strongSelf.finishTimelineFirstPage(
                        diffEligible: true, oldSections: oldSections,
                        hadOldRows: hadOldRows, completion: completion
                    )
                }
            }
        }
    }

    /// 首屏刷新行 diff：分区键序列必须全等、每行必须有唯一 id，
    /// 任一异常即返回 false 由调用方回落 reloadData，绝不带病插删。
    func applyFirstPageDiff(oldSections: [DaySection]) -> Bool {
        // 纵深校验：diff 的前提是表当前仍显示 oldSections。首屏加载与分页追加/
        // 选日重载交错时，模型新旧快照可能一致但表已被改写（计数对不上即
        // Invalid_Batch_Updates）；计数不符一律回落 reloadData，绝不带病批更新。
        // numberOfSections/numberOfRows 取表当前已渲染态（非数据源实时查询），
        // 故能反映 reloadData/批更新后的表状态。
        guard tableView.numberOfSections == oldSections.count else { return false }
        for section in 0..<oldSections.count {
            guard tableView.numberOfRows(inSection: section) == expectedRowCount(for: section, entriesCount: oldSections[section].entries.count) else { return false }
        }
        let newSections = currentSections()
        guard newSections.count == oldSections.count else { return false }
        for index in 0..<oldSections.count {
            guard oldSections[index].dayKey == newSections[index].dayKey else { return false }
        }
        var deletes: [IndexPath] = []
        var inserts: [IndexPath] = []
        var reloads: [IndexPath] = []
        for section in 0..<oldSections.count {
            let oldRows = oldSections[section].entries
            let newRows = newSections[section].entries
            var oldIndexById: [String: Int] = [:]
            var newIndexById: [String: Int] = [:]
            for (row, entry) in oldRows.enumerated() {
                guard let entryId = entry.id, oldIndexById[entryId] == nil else { return false }
                oldIndexById[entryId] = row
            }
            for (row, entry) in newRows.enumerated() {
                guard let entryId = entry.id, newIndexById[entryId] == nil else { return false }
                newIndexById[entryId] = row
            }
            for (entryId, oldRow) in oldIndexById {
                if newIndexById[entryId] == nil {
                    deletes.append(tableIndexPath(forEntryRow: oldRow, section: section))
                }
            }
            for (entryId, newRow) in newIndexById {
                if let oldRow = oldIndexById[entryId] {
                    if entrySignature(oldRows[oldRow]) != entrySignature(newRows[newRow]) {
                        reloads.append(tableIndexPath(forEntryRow: oldRow, section: section))
                    }
                } else {
                    inserts.append(tableIndexPath(forEntryRow: newRow, section: section))
                }
            }
        }
        if deletes.isEmpty && inserts.isEmpty && reloads.isEmpty { return true }
        // 80 包 A2-3①：首屏 diff 新增行同样走错峰队列（willDisplay 起播），故插行
        // 动画用 .none、由 willDisplay 统一入场；减动效时 rowAnimation 为 .none 直达终值。
        let staggerFirstPage = UIAccessibility.isReduceMotionEnabled == false && !inserts.isEmpty
        if staggerFirstPage {
            // 只首屏前 6 行排错峰（性能口径批 24），其余行直显。
            staggerInsertOrder = Dictionary(uniqueKeysWithValues: inserts.prefix(BearyEntranceConfig.maxStaggeredRows).enumerated().map { ($0.element, $0.offset) })
            staggerInsertFirstLoad = true
            staggerQueueGeneration = staggerGeneration
        }
        tableView.performBatchUpdates({
            if !deletes.isEmpty { self.tableView.deleteRows(at: deletes, with: BearyMotion.rowAnimation) }
            if !inserts.isEmpty { self.tableView.insertRows(at: inserts, with: staggerFirstPage ? .none : BearyMotion.rowAnimation) }
            if !reloads.isEmpty { self.tableView.reloadRows(at: reloads, with: BearyMotion.rowAnimation) }
        }, completion: nil)
        return true
    }

    /// 行内容签名：用于 diff 判定“变化行”。须覆盖行实际绘制的全部字段，
    /// 审计 5：此前只含正文/公开态/互动/定位——只改图片/尺寸/天气/气温/
    /// 心情/标题/引用/作者时会被判“无变化”而跳过重载，行恒显旧值。
    /// 变化行的更新仍走既有批更新（delete/insert/reloadRows）：未变化
    /// 的行不动表、不整表 reloadData，滚动位置不受影响；本函数只修
    /// “判不判得出变化”这一环，不另起更新机制。
    // 审计-时间线：签名计入 visibility（仅好友与私密的 isPublic 同为 false，缺它则切换后 diff 判无变化）。
    func entrySignature(_ entry: Entry) -> String {
        var emoteParts: [String] = []
        for emote in entry.emotes ?? [] {
            emoteParts.append("\(emote.emote ?? ""):\(emote.count ?? 0):\(emote.mine ?? false)")
        }
        let images = (entry.images ?? []).joined(separator: ",")
        // 审计第 8 轮补正（时间线同款）：标签参与卡片绘制（BearyDiaryCardCell 按 entry.tags 出标签行），仅标签变化时签名必须变化，否则 applyFirstPageDiff / dayUnchanged / timelinePatchChanged 均判无变化、卡片恒显旧标签。顺序即服务端顺序，换序亦判为变化（与个人页 #1955 同口径）。
        let tagsPart = (entry.tags ?? []).joined(separator: ",")
        let dims = (entry.imgDims ?? [:]).map { "\($0.key):\($0.value.map(String.init).joined(separator: "x"))" }.sorted().joined(separator: ",")
        let live = (entry.liveVideos ?? [:]).map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
        let quote = entry.quote
        // 引用签名须覆盖全部参与引用卡绘制的字段：只比 id/正文/删除/锁定/
        // 公开时，引用只换图片、作者信息或可见性会被 dayUnchanged 误判为没变
        // （与详情页、个人页回填的签名覆盖口径一致；imgDims 现阶段服务端
        // 恒为 nil，仍先行纳入，透传后直接生效）。
        let quoteImages = (quote?.images ?? []).joined(separator: ",")
        let quoteDims = (quote?.imgDims ?? [:]).map { "\($0.key):\($0.value.map(String.init).joined(separator: "x"))" }.sorted().joined(separator: ",")
        let quotePart = "\(entry.quoteId ?? "")|\(quote?.id ?? "")|\(quote?.content ?? "")|\(quote?.gone ?? false)|\(quote?.locked ?? false)|\(quote?.isPublic ?? false)|\(quoteImages)|\(quoteDims)|\(quote?.authorName ?? "")|\(quote?.authorAvatar ?? "")|\(quote?.authorHandle ?? "")|\(quote?.visibility ?? "")|\(quote?.publishedAt ?? 0)"
        return "\(entry.pinned ?? 0)|\(entry.pinnedAt ?? 0)|\(entry.content ?? "")|\(entry.isPublic ?? false)|\(entry.visibility ?? "")|\(emoteParts.joined(separator: ","))|\(entry.locationName ?? "")|\(entry.locationDistrict ?? "")|\(images)|\(tagsPart)|\(dims)|\(live)|\(entry.weather ?? "")|\(entry.temperatureC.map(String.init) ?? "")|\(entry.title ?? "")|\(quotePart)|\(entry.authorName ?? "")|\(entry.authorAvatar ?? "")|\(entry.mentionedName ?? "")|\(entry.createdAt ?? 0)|\(entry.publishedAt ?? 0)"
    }

    /// 140 新发日记不见止血：服务端首屏／增量／分页列表不含本地
    /// 新篇（localOrigin／deviceOnly），整表替换后把桶内本地独有篇
    /// 并回 timelineEntries 显示。后台逐日读桶（不占主线程），回主
    /// 线程凭首屏 seq＋账号守卫落模型——删帖会推进 seq，旧合并
    /// 直接作废、不复活已删篇。只并入当前已加载覆盖范围
    /// （hasMore 时不早于尾条）：更旧的本地篇等分页尾巴下移或
    /// 当日面板显示，免得尾条变成旧本地篇、分页游标跳过中间
    /// 服务端篇。无新增时不动模型与表。
    /// 空表本地先画：seq 守卫 + 仍为空才落模型，服务器回包先到时
    /// 晚到本地回调直接丢弃，不覆盖已合并列表；不结束在途标记/
    /// completion/下拉（归服务器回包收尾），hasMore 暂关防本地游标
    /// 触发服务器分页跳页，服务器成败分支再定 hasMore。
    private func paintLocalFirstPageIfEmpty(seq: Int, completion: (() -> Void)? = nil) {
        let accountId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let authEpoch = SessionManager.shared.currentAuthEpoch
        dayDiskReadQueue.async { [weak self] in
            let local = self?.retiredLocalEntries(userId: accountId) ?? []
            DispatchQueue.main.async {
                defer { completion?() }
                guard let strongSelf = self,
                      seq == strongSelf.timelineFirstPageSeq,
                      SessionManager.shared.currentAuthEpoch == authEpoch,
                      SessionManager.shared.currentUser?.id == accountId,
                      strongSelf.timelineEntries.isEmpty,
                      !local.isEmpty,
                      BearyDevPreviewState.forcedTimeline == .none else { return }
                strongSelf.timelineEntries = Array(local.prefix(strongSelf.firstPageLimit))
                strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                strongSelf.timelineHasMore = false
                strongSelf.timelineState = .loaded
                strongSelf.timelinePageFailed = false
                strongSelf.tableView.reloadData()
                strongSelf.updateChrome()
                strongSelf.refreshHeaderHeight()
            }
        }
    }

    func mergeLocalOnlyIntoTimeline(seq: Int, completion: (() -> Void)? = nil, retryCount: Int = 0) {
        guard !oldestPaperFirst, let uid = SessionManager.shared.currentUser?.id else { completion?(); return }
        let authEpoch = SessionManager.shared.currentAuthEpoch
        // 合并裁决（overlay＋签名）整段移后台（专家 E 组 07-3）：
        // 入参快照已加载 entries 与模型代际，主线程只 diff 落表。
        // 期间模型被分页／刷新改过（代际变）则以新模型重算，
        // 不拿旧快照盖掉新页；重算封顶 3 轮，超限跳过本轮合并
        // （下一次首屏／增量／翻页触发自会再并），completion 照调。
        let currentEntries = timelineEntries
        let currentVersion = timelineEntriesVersion
        let hasMore = timelineHasMore
        dayDiskReadQueue.async { [weak self] in
            // 本地先行：读全桶而非只读本地独有——写操作已不直写
            // 服务器，服务器旧版同 id 篇的置顶/暗格/标签是旧态，
            // 本地 updatedAt 更新者胜、本地已暗格者从时间线摘掉，
            // 防后台合并把本地改动盖回去/暗格篇复活。
            let localAll = BearyEntrySyncStore.loadReadableEntries(accountId: uid, requireCompletionMarker: false) ?? []
            let localOnly = localAll.filter { $0.isLocalOnlyEntry }
            let tailCreatedAt = hasMore ? currentEntries.last?.createdAt : nil
            let candidates = localOnly.filter { entry in
                guard let tailCreatedAt = tailCreatedAt else { return true }
                return (entry.createdAt ?? 0) >= tailCreatedAt
            }
            var localById: [String: Entry] = [:]
            for entry in localAll {
                if let entryId = entry.id, !entryId.isEmpty, localById[entryId] == nil {
                    localById[entryId] = entry
                }
            }
            let overlaid = currentEntries.compactMap { server -> Entry? in
                guard let entryId = server.id, let local = localById[entryId] else { return server }
                if local.isArchived, (local.updatedAt ?? 0) >= (server.updatedAt ?? 0) { return nil }
                guard (local.updatedAt ?? 0) > (server.updatedAt ?? 0) else { return server }
                // 内容指纹相同只是元标记改动（置顶/标签）：字段级
                // 叠回本地标记，服务器正文不被整条旧版覆盖；
                // 指纹不同是本地真编辑，本地整条胜。
                if BearyEntrySyncStore.contentFingerprint(local)
                    == BearyEntrySyncStore.contentFingerprint(server) {
                    var winner = server
                    winner.pinned = local.pinned
                    winner.pinnedAt = local.pinnedAt
                    winner.tags = local.tags
                    winner.updatedAt = local.updatedAt
                    return winner
                }
                return local
            }
            let merged = BearyEntrySyncStore.mergingLocalOnlyEntries(
                into: overlaid, existing: candidates)
            // MCP 止血：同 id 本地已编辑版替换服务端旧版时篇数
            // 不变，须按 id＋内容指纹判变化，不能只比 count。
            let mergedSignature = merged.map {
                "\($0.id ?? ""):\(BearyEntrySyncStore.contentFingerprint($0))"
            }
            let currentSignature = currentEntries.map {
                "\($0.id ?? ""):\(BearyEntrySyncStore.contentFingerprint($0))"
            }
            let changed = mergedSignature != currentSignature
            DispatchQueue.main.async {
                guard let self = self,
                      seq == self.timelineFirstPageSeq,
                      SessionManager.shared.currentUser?.id == uid,
                      SessionManager.shared.currentAuthEpoch == authEpoch else {
                    completion?()
                    return
                }
                guard self.timelineEntriesVersion == currentVersion else {
                    if retryCount < 3 {
                        self.mergeLocalOnlyIntoTimeline(
                            seq: seq, completion: completion, retryCount: retryCount + 1)
                    } else {
                        completion?()
                    }
                    return
                }
                defer { completion?() }
                guard changed else { return }
                // 动效 A2：已并入本地篇走分区 diff 局部插入（含新
                // 日期分区），不再整表 reloadData 硬出现。
                let oldSections = self.currentSections()
                self.timelineEntries = merged
                // 当日面板同款并入（选中日已加载时），面板与时间线
                // 两副本一致；buildSections 对选中日只显面板一份。
                if let key = self.selectedDayKey, self.dayEntriesKey == key {
                    self.dayEntries = self.mergingDiskLocalOnly(key: key, entries: self.dayEntries)
                    self.cacheProjectedDay(key: key, entries: self.dayEntries)
                }
                BearyTimelineCache.save(
                    bucket: BearyLocalBucket.bucket(userId: uid),
                    entries: self.timelineEntries,
                    hasMore: self.timelineHasMore,
                    trashCount: self.trashCountValue,
                    counts: self.countsValue)
                if !self.applySectionDiff(oldSections: oldSections) {
                    self.tableView.reloadData()
                }
                self.updateChrome()
            }
        }
    }

    // MARK: - MCP 收编退役后本地读（本地化批4支20）

    /// 本地存档时间线口径：暗格篇不进时间线（与服务器 scope=timeline
    /// 不含暗格同口径），createdAt DESC、id DESC 与服务器排序一致。
    private func retiredLocalEntries(userId: Int) -> [Entry] {
        BearyEntrySyncStore.loadReadableEntries(accountId: userId)?.filter { !$0.isArchived } ?? []
    }

    private func loadTimelineLocalFirstPage(seq: Int, userId: Int, authEpoch: Int,
                                            completeSnapshot: [Entry]? = nil, snapshotRevision: Int? = nil,
                                            oldSections: [DaySection], hadOldRows: Bool, completion: (() -> Void)?) {
        let sourceOwner = BearyBookmarkStore.currentOwner()
        dayDiskReadQueue.async { [weak self] in
            let local: [Entry]
            let reusedRevision: Int?
            if let completeSnapshot, let snapshotRevision, snapshotRevision > 0,
               BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId) == snapshotRevision {
                // Both archive readers already return identical descending
                // cursor order after resolving duplicate IDs.
                local = completeSnapshot.filter { !$0.isArchived }
                reusedRevision = snapshotRevision
            } else {
                local = self?.retiredLocalEntries(userId: userId) ?? []
                reusedRevision = nil
            }
            // 计数本地派生（补审 6）：总／私密／公开按本地非暗格篇
            // 现算，回收站数按本地桶现算（桶缺失不谎报、保留旧值），
            // 不再靠服务器回包带计数。
            let pubCount = local.filter { $0.isPublic == true }.count
            let localCounts = TlCounts(
                total: local.count, priv: local.count - pubCount,
                pub: pubCount, nextPub: nil)
            let purgedIds = BearyTombstoneStore.ids(.purge, accountId: userId)
            let localTrashCount = BearyTrashSyncStore.loadAll(
                accountId: SessionManager.localAccountId)?
                .filter { !purgedIds.contains($0.id) }.count
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                guard seq == strongSelf.timelineFirstPageSeq,
                      SessionManager.shared.currentAuthEpoch == authEpoch,
                      (SessionManager.shared.currentUser?.id == userId ||
                       (SessionManager.shared.currentUser == nil && userId == SessionManager.localAccountId)) else {
                    strongSelf.endCustomPullRefresh()
                    return
                }
                if BearyDevPreviewState.forcedTimeline == .none, let reusedRevision,
                   BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId) != reusedRevision {
                    // Reuse was invalidated after the worker derived its page.
                    // Retry once via the original terminal reader, without a
                    // captured snapshot/reuse guard, so refresh cannot loop.
                    strongSelf.loadTimelineLocalFirstPage(seq: seq, userId: userId, authEpoch: authEpoch,
                                                           oldSections: oldSections, hadOldRows: hadOldRows,
                                                           completion: completion)
                    return
                }
                strongSelf.timelineFirstPageInFlight = false
                if BearyDevPreviewState.forcedTimeline != .none {
                    strongSelf.applyDevForcedTimeline()
                    strongSelf.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
                    return
                }
                strongSelf.timelineEntries = Array(local.prefix(strongSelf.firstPageLimit))
                if sourceOwner.accountId == userId, sourceOwner.authEpoch == authEpoch {
                    strongSelf.registerFooterCorpus(entries: strongSelf.timelineEntries, owner: sourceOwner, replacing: true)
                }
                strongSelf.dayEntries = strongSelf.patchedEntries(strongSelf.dayEntries, withFresh: strongSelf.timelineEntries)
                strongSelf.timelineHasMore = local.count > strongSelf.firstPageLimit
                strongSelf.timelineState = .loaded
                strongSelf.timelinePageFailed = false
                strongSelf.lastTimelineFirstPageSuccessAt = Date()
                strongSelf.countsValue = localCounts
                if let localTrashCount = localTrashCount {
                    strongSelf.trashCountValue = localTrashCount
                    strongSelf.trashCountKnown = true
                }
                if SessionManager.shared.currentUser?.id == userId {
                    BearyTimelineCache.save(
                        bucket: BearyLocalBucket.bucket(userId: userId),
                        entries: strongSelf.timelineEntries,
                        hasMore: strongSelf.timelineHasMore,
                        trashCount: strongSelf.trashCountValue,
                        counts: strongSelf.countsValue)
                }
                if let deferredKey = strongSelf.deferredDayKeyForFirstPage {
                    strongSelf.deferredDayKeyForFirstPage = nil
                    strongSelf.deriveDayPanelFromFirstPageIfCovered(key: deferredKey, source: .localArchive)
                }
                strongSelf.updateCountsLabel()
                strongSelf.refreshHeaderHeight()
                strongSelf.finishTimelineFirstPage(diffEligible: true, oldSections: oldSections, hadOldRows: hadOldRows, completion: completion)
            }
        }
    }

    private func loadTimelineLocalNextPage(userId: Int, completeSnapshot: [Entry]? = nil,
                                           snapshotRevision: Int? = nil,
                                           snapshotProof: BearyEntrySyncStore.RowSnapshot? = nil) {
        guard let last = timelineEntries.last,
              let lastId = last.id, let lastCreated = last.createdAt else {
            timelineLoadingMore = false
            return
        }
        let displayed = timelineEntries
        let limit = pageLimit
        let nextPageSeq = timelineFirstPageSeq
        let sourceOwner = BearyBookmarkStore.currentOwner()
        let version = timelineEntriesVersion
        guard let bucket = BearyLocalBucket.confirmedBucket(),
              let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)),
              sourceOwner.accountId == userId else {
            timelineLoadingMore = false
            updateChrome()
            return
        }
        // 首页卡修（2026-12-22）：本地分页落表走插行 diff（与服务器页
        // applyTimelineNextPage 同口径），不再整表 reloadData——可见行
        // 全部重配/重测高/图片 Lottie 重建正是滚动中一顿的来源。
        // 本地篇本就在桶里，不需要 applyTimelineNextPage 尾部的
        // mergeLocalOnlyIntoTimeline 全桶合并，故只借 diff 落表一段。
        let oldSections = currentSections()
        dayDiskReadQueue.async { [weak self] in
            let knownIds = Set(displayed.compactMap { $0.id })
            let local: [Entry]
            let reusedRevision: Int?
            if let completeSnapshot, let snapshotRevision, snapshotRevision > 0,
               snapshotProof?.current() == true,
               BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId) == snapshotRevision {
                local = completeSnapshot
                reusedRevision = snapshotRevision
            } else {
                local = BearyEntrySyncStore.loadReadableEntries(accountId: userId) ?? []
                reusedRevision = nil
            }
            let page = BearyEntrySyncStore.retiredTimelinePage(orderedArchive: local,
                beforeCreatedAt: lastCreated, beforeId: lastId, limit: limit, seenIds: knownIds)
            let nextRows = page.entries
            let hasMore = !page.exhaustedArchive
            DispatchQueue.main.async { [nextRows, hasMore] in
                guard let strongSelf = self,
                      nextPageSeq == strongSelf.timelineFirstPageSeq,
                      sourceOwner == BearyBookmarkStore.currentOwner() else { return }
                strongSelf.timelineLoadingMore = false
                guard strongSelf.view.window != nil, strongSelf.view.isHidden == false,
                      (SessionManager.shared.currentUser?.id == userId || (SessionManager.shared.currentUser == nil && userId == SessionManager.localAccountId)),
                      authority.admits(strongSelf.timelineReadContext(bucket)),
                      strongSelf.timelineEntriesVersion == version,
                      strongSelf.timelineEntries.last?.id == lastId,
                      strongSelf.timelineEntries.last?.createdAt == lastCreated else {
                    strongSelf.updateChrome()
                    return
                }
                if let reusedRevision,
                   (snapshotProof?.current() != true ||
                    BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId) != reusedRevision) {
                    // Only the optimization was invalidated. Resample once
                    // through the original reader, not another complete probe.
                    strongSelf.timelineLoadingMore = true
                    strongSelf.loadTimelineLocalNextPage(userId: userId)
                    return
                }
                strongSelf.timelineEntries.append(contentsOf: nextRows)
                if sourceOwner.accountId == userId {
                    strongSelf.registerFooterCorpus(entries: nextRows, owner: sourceOwner)
                }
                strongSelf.timelineHasMore = hasMore
                strongSelf.timelinePageFailed = false
                strongSelf.timelinePageFailureCount = 0
                strongSelf.timelinePageRetryNotBefore = nil
                if let diff = strongSelf.appendedPageDiff(oldSections: oldSections),
                   strongSelf.tableView.window != nil {
                    strongSelf.staggerInsertOrder.removeAll()
                    strongSelf.staggerInsertFirstLoad = false
                    strongSelf.staggerQueueGeneration = strongSelf.staggerGeneration
                    strongSelf.tableView.performBatchUpdates({
                        if !diff.sections.isEmpty { strongSelf.tableView.insertSections(diff.sections, with: .none) }
                        if !diff.rows.isEmpty { strongSelf.tableView.insertRows(at: diff.rows, with: .none) }
                    }, completion: nil)
                } else {
                    strongSelf.tableView.reloadData()
                }
                strongSelf.updateChrome()
            }
        }
    }

    func loadTimelineNextPage(manual: Bool = false) {
        if timelineLoadingMore || !timelineHasMore { return }
        // 审计 r16 第 17 项：失败退避窗口内不发新请求（自动触发与手动重试同拦，
        // 防低速网络下滑动中连续触发分页；窗口到时自动恢复）。
        if let notBefore = timelinePageRetryNotBefore, ProcessInfo.processInfo.systemUptime < notBefore {
            // 手动点按被拦时给一句提示；自动触发被拦时静默，不刷 toast。
            if manual { showTimelineToast(message: NSLocalizedString("common.network_unstable", comment: "")) }
            return
        }
        if oldestPaperFirst && !BearyDevPreviewState.fakeEntriesEnabled {
            guard !timelineFirstPageInFlight else { return }
            timelineLoadingMore = true
            timelinePageFailed = false
            updateChrome()
            readPaperPage(first: false, completion: nil)
            return
        }
        guard let last = timelineEntries.last else { return }
        guard let lastEntryIdValue = last.id, let lastCreated = last.createdAt else { return }
        timelineLoadingMore = true
        timelinePageFailed = false
        updateChrome()
        // 功能本地化补审 6：翻页同首拉门控——本地完整／游客／
        // 本地路／MCP 退役读本地存档分页，不发 Beary API；
        // 仅本地不完整存量才走服务器翻页并集。
        let nextPageSeq = timelineFirstPageSeq
        guard let uid = SessionManager.shared.currentUser?.id else {
            loadTimelineLocalNextPage(userId: SessionManager.localAccountId)
            return
        }
        if BearyMCPInboxSync.isServerListRetired(userId: uid)
            || BearyEntrySync.shared.roadKind(for: uid) == .local {
            loadTimelineLocalNextPage(userId: uid)
            return
        }
        let owner = BearyBookmarkStore.currentOwner()
        let version = timelineEntriesVersion
        guard let bucket = BearyLocalBucket.confirmedBucket(),
              let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)) else {
            timelineLoadingMore = false
            updateChrome()
            return
        }
        dayDiskReadQueue.async { [weak self] in
            let revision = BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId)
            let proof = BearyEntrySyncStore.RowSnapshot.capture()
            let localComplete = BearyEntrySyncStore.loadAllEntries(accountId: SessionManager.localAccountId)
            let stable = proof?.current() == true && revision > 0
                && BearyEntrySyncStore.archiveRevision(accountId: SessionManager.localAccountId) == revision
            DispatchQueue.main.async {
                guard let self, nextPageSeq == self.timelineFirstPageSeq,
                      owner == BearyBookmarkStore.currentOwner() else { return }
                guard SessionManager.shared.currentUser?.id == uid,
                      authority.admits(self.timelineReadContext(bucket)),
                      self.timelineEntriesVersion == version,
                      self.timelineEntries.last?.id == lastEntryIdValue,
                      self.timelineEntries.last?.createdAt == lastCreated else {
                    self.timelineLoadingMore = false
                    self.updateChrome()
                    return
                }
                if let localComplete {
                    let reuse = stable && proof?.current() == true
                    self.loadTimelineLocalNextPage(userId: uid,
                        completeSnapshot: reuse ? localComplete : nil,
                        snapshotRevision: reuse ? revision : nil,
                        snapshotProof: reuse ? proof : nil)
                } else {
                    self.fetchTimelineNextPageFromServer(
                        lastCreated: lastCreated,
                        lastEntryIdValue: lastEntryIdValue,
                        nextPageSeq: nextPageSeq)
                }
            }
        }
    }

    /// 服务器翻页（仅本地不完整存量）：在线页与已显示按 id 去重
    /// 并集，失败回落本地存档切页（原口径不动）。
    private func fetchTimelineNextPageFromServer(lastCreated: Int, lastEntryIdValue: String, nextPageSeq: Int) {
        // M2：分页新增行走 insertRows + 错峰滑入（willDisplay 起播），不再整表 reloadData。
        let oldSections = currentSections()
        BearyAPI.shared.fetchEntries(scope: .timeline, limit: pageLimit, before: lastCreated, beforeId: lastEntryIdValue) { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                // 80 包 A3：离页（容器切页改 isHidden）或首屏已重拉时丢弃分页回包，
                // 只复位 loading 标记，不动模型与表。
                guard strongSelf.view.window != nil, strongSelf.view.isHidden == false,
                      nextPageSeq == strongSelf.timelineFirstPageSeq else {
                    strongSelf.timelineLoadingMore = false
                    return
                }
                switch result {
                case .success(let list):
                    strongSelf.timelineLoadingMore = false
                    let rawPage = list.entries ?? []
                    // 在线页与已显示（含此前离线本地页）按 id 去重合并，
                    // 重叠篇不重复出；hasMore 按原始页宽算。
                    var known = Set(strongSelf.timelineEntries.compactMap { $0.id })
                    var fresh: [Entry] = []
                    for entry in rawPage {
                        guard let entryIdValue = entry.id, !known.contains(entryIdValue) else { continue }
                        fresh.append(entry)
                        known.insert(entryIdValue)
                    }
                    strongSelf.applyTimelineNextPage(
                        fresh: fresh,
                        hasMore: rawPage.count >= strongSelf.pageLimit,
                        oldSections: oldSections, seq: nextPageSeq)
                    strongSelf.updateChrome()
                case .failure:
                    // 本地化批3支9：翻页失败先按尾条游标从本地存档切一页
                    // （离线也能往下翻已同步的旧篇），切不到才走原失败态。
                    // 读盘期间 timelineLoadingMore 保持 true，防重复触发。
                    strongSelf.loadTimelineNextPageFromLocalArchive(
                        cursorCreatedAt: lastCreated, cursorId: lastEntryIdValue,
                        oldSections: oldSections, seq: nextPageSeq)
                }
            }
        }
    }

    /// 分页一页落表（在线页与离线本地页共用）：追加已去重的新篇、
    /// 定 hasMore、清失败退避、插行 diff（对不上回落 reloadData），
    /// 尾巴下移后并回新覆盖范围内的本地独有篇。
    func applyTimelineNextPage(fresh: [Entry], hasMore: Bool, oldSections: [DaySection], seq: Int) {
        timelineEntries.append(contentsOf: fresh)
        timelineHasMore = hasMore
        timelinePageFailed = false
        // 审计 r16 第 17 项：分页成功即清退避计数与窗口。
        timelinePageFailureCount = 0
        timelinePageRetryNotBefore = nil
        if let diff = appendedPageDiff(oldSections: oldSections),
           tableView.window != nil {
            // 分页加载取消错峰（性能口径批 24）：不排队列、清残留，
            // 新行插行即终值，滚动到哪显到哪。
            staggerInsertOrder.removeAll()
            staggerInsertFirstLoad = false
            staggerQueueGeneration = staggerGeneration
            tableView.performBatchUpdates({
                if !diff.sections.isEmpty { self.tableView.insertSections(diff.sections, with: .none) }
                if !diff.rows.isEmpty { self.tableView.insertRows(at: diff.rows, with: .none) }
            }, completion: nil)
        } else {
            tableView.reloadData()
        }
        // 140 止血：分页尾巴下移后，新覆盖范围内的本地
        // 独有篇并回模型（seq 守卫同首屏）。
        mergeLocalOnlyIntoTimeline(seq: seq)
    }

    /// 服务端翻页失败后的本地存档切页：账号桶为登录账号、从未登录的
    /// 游客为 -1 桶；登录过又退出的身份不读 -1（游客篇不串给旧账号态）。
    /// 暗格篇不进时间线（分区渲染同口径，先滤掉免得一页全是不可见行）；
    /// 上锁篇留行走卡片遮罩，与在线页一致。本地切到篇即按成功落表；
    /// 切不到（无存档/游标后无匹配篇）才走原失败 toast＋退避，
    /// hasMore 不动、联网后仍可重试服务端续拉。
    func loadTimelineNextPageFromLocalArchive(cursorCreatedAt: Int, cursorId: String, oldSections: [DaySection], seq: Int) {
        let accountId = SessionManager.shared.currentUser?.id
            ?? (SessionManager.shared.hasPriorSession ? nil : BearyEntrySyncStore.localBucketAccountId)
        guard let accountId = accountId else {
            finishTimelineNextPageFailure()
            return
        }
        let seenIds = Set(timelineEntries.compactMap { $0.id })
        let limit = pageLimit
        dayDiskReadQueue.async { [weak self] in
            let page = BearyEntrySyncStore.localArchivePage(
                accountId: accountId,
                beforeCreatedAt: cursorCreatedAt, beforeId: cursorId,
                limit: limit, seenIds: seenIds,
                include: { !$0.isArchived })
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.timelineLoadingMore = false
                // 读盘期间首屏重拉/离页/切号/尾条已变：本地页作废，
                // 不动模型与表（新一轮加载自会渲染）。
                let currentAccountId = SessionManager.shared.currentUser?.id
                    ?? (SessionManager.shared.hasPriorSession ? nil : BearyEntrySyncStore.localBucketAccountId)
                guard seq == strongSelf.timelineFirstPageSeq,
                      strongSelf.view.window != nil, strongSelf.view.isHidden == false,
                      currentAccountId == accountId,
                      strongSelf.timelineEntries.last?.id == cursorId else { return }
                guard let page = page, !page.entries.isEmpty else {
                    strongSelf.finishTimelineNextPageFailure()
                    return
                }
                // 完整存档切到底才关 hasMore；半截盘切完保留，
                // 联网后下一次翻页走服务端、按 id 去重合并。
                strongSelf.applyTimelineNextPage(
                    fresh: page.entries,
                    hasMore: !page.exhaustedArchive,
                    oldSections: oldSections, seq: seq)
                strongSelf.updateChrome()
            }
        }
    }

    /// 翻页彻底失败（服务端失败且本地也切不到）：原失败态一字不动——
    /// toast、脚部可重试、指数退避。调用方须已复位 timelineLoadingMore
    /// （无账号桶直达时本函数一并复位）。
    func finishTimelineNextPageFailure() {
        timelineLoadingMore = false
        // G15：分页失败 toast，并保持脚部可重试（hasMore 不动、
        // updateFooter 出“加载失败，重试”）。
        timelinePageFailed = true
        // 审计 r16 第 17 项：指数退避 2s 起、翻倍、上限 30s。
        timelinePageFailureCount += 1
        let backoff = min(2.0 * pow(2.0, Double(timelinePageFailureCount - 1)), 30.0)
        timelinePageRetryNotBefore = ProcessInfo.processInfo.systemUptime + backoff
        showTimelineToast(message: NSLocalizedString("common.load_failed", comment: ""))
        updateChrome()
    }

    /// 分页追加的行 diff：追加页只能出现在尾部分区（旧分区键序列必须是新分区的前缀，
    /// 旧分区内旧行 id 顺序不变且新增行只在分区尾部），否则返回 nil 回落 reloadData。
    /// 分页追加 diff：返回旧分区尾部追加行 + 新增分区 + 全部新增行（供错峰映射）。
    /// 88 包 H3：新分区必须先插区、其行随区而来，不再单独插行——只插行属非法更新。
    func appendedPageDiff(oldSections: [DaySection]) -> (rows: [IndexPath], sections: IndexSet, stagger: [IndexPath])? {
        let newSections = currentSections()
        guard newSections.count >= oldSections.count else { return nil }
        var rows: [IndexPath] = []
        var stagger: [IndexPath] = []
        for section in 0..<oldSections.count {
            guard oldSections[section].dayKey == newSections[section].dayKey else { return nil }
            let oldRows = oldSections[section].entries
            let newRows = newSections[section].entries
            guard newRows.count >= oldRows.count else { return nil }
            for row in 0..<oldRows.count {
                guard oldRows[row].id != nil, oldRows[row].id == newRows[row].id else { return nil }
            }
            for row in oldRows.count..<newRows.count {
                let ip = tableIndexPath(forEntryRow: row, section: section)
                rows.append(ip)
                stagger.append(ip)
            }
        }
        var sections = IndexSet()
        for section in oldSections.count..<newSections.count {
            sections.insert(section)
            for row in 0..<newSections[section].entries.count {
                stagger.append(tableIndexPath(forEntryRow: row, section: section))
            }
        }
        return (rows, sections, stagger)
    }
}


extension BearyTimelineViewController {
    func paperSupplementKeys() -> Set<String> {
        var keys = Set(pinnedEntriesForTimelineSection().compactMap { row in
            row.createdAt.flatMap { BearyBeijingDay.dayKey(ofMs: $0, tzName: row.tzName) }
        })
        if let selectedDayKey { keys.insert(selectedDayKey) }
        return keys
    }

    func installPaperDays(_ days: [String: [Entry]]) {
        for (key, rows) in days {
            cacheProjectedDay(key: key, entries: rows)
            if key == selectedDayKey {
                dayEntries = rows
                dayEntriesKey = key
                dayState = .loaded
            }
        }
    }

    private func readPaperPage(first: Bool, completion: (() -> Void)?, keys: Set<String>? = nil) {
        let seq = timelineFirstPageSeq
        let version = timelineEntriesVersion
        let owner = BearyBookmarkStore.currentOwner()
        let bucket = BearyLocalBucket.confirmedBucket() ?? ""
        let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket))
        let extra: Set<String> = first ? (keys ?? paperSupplementKeys()) : []
        let proof = BearyEntrySyncStore.RowSnapshot.capture()
        let displayed: [Entry] = first ? [] : timelineEntries
        let limit = first ? max(firstPageLimit, timelineEntries.count) : pageLimit
        dayDiskReadQueue.async { [weak self] in
            let page = proof.flatMap {
                BearyEntrySyncStore.oldestPaperPage(accountId: owner.accountId, proof: $0,
                    after: displayed.last, seenIds: Set(displayed.compactMap { $0.id }), limit: limit, supplemental: extra)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.timelineFirstPageSeq == seq, self.oldestPaperFirst else { return }
                if first { self.timelineFirstPageInFlight = false }
                self.timelineLoadingMore = false
                guard owner == BearyBookmarkStore.currentOwner() else { return }
                let oldSections = self.currentSections()
                guard let page, proof?.current() == true,
                      authority?.admits(self.timelineReadContext(bucket)) == true, self.timelineEntriesVersion == version else {
                    if first {
                        self.timelineState = .failed
                        self.finishTimelineFirstPage(diffEligible: false, oldSections: oldSections,
                            hadOldRows: !self.timelineEntries.isEmpty, completion: completion)
                    } else {
                        self.finishTimelineNextPageFailure()
                    }
                    return
                }
                let hadRows = !self.timelineEntries.isEmpty
                if first { self.timelineEntries = page.entries }
                else { self.timelineEntries.append(contentsOf: page.entries) }
                self.registerFooterCorpus(entries: page.entries + page.days.values.flatMap { $0 }, owner: owner, replacing: first)
                self.dayEntries = self.patchedEntries(self.dayEntries, withFresh: page.entries)
                self.timelineState = .loaded
                self.timelineHasMore = !page.exhaustedArchive
                self.timelinePageFailed = false
                self.timelinePageFailureCount = 0
                self.timelinePageRetryNotBefore = nil
                if first {
                    self.lastTimelineFirstPageSuccessAt = Date()
                    self.deferredDayKeyForFirstPage = nil
                    self.installPaperDays(page.days)
                    self.updateCountsLabel()
                    self.refreshHeaderHeight()
                    self.finishTimelineFirstPage(diffEligible: true, oldSections: oldSections,
                        hadOldRows: hadRows, completion: completion)
                    return
                }
                if let diff = self.appendedPageDiff(oldSections: oldSections),
                   self.tableView.window != nil {
                    self.staggerInsertOrder.removeAll()
                    self.staggerInsertFirstLoad = false
                    self.staggerQueueGeneration = self.staggerGeneration
                    self.tableView.performBatchUpdates({
                        if !diff.sections.isEmpty { self.tableView.insertSections(diff.sections, with: .none) }
                        if !diff.rows.isEmpty { self.tableView.insertRows(at: diff.rows, with: .none) }
                    }, completion: nil)
                } else {
                    self.tableView.reloadData()
                }
                self.updateChrome()
            }
        }
    }
}
