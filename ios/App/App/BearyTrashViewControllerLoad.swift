import UIKit

// O-2 拆分：加载（含下拉刷新／分页）（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    // MARK: - 加载

    /// 开发者模式变化：强制态切换直接置态渲染；清除后走一次正常重拉。
    @objc func handleDevModeChanged(_ note: Notification) {
        let kind = (note.userInfo?["kind"] as? String) ?? ""
        guard kind == "forcedTrash" else { return }
        applyDevForcedTrash()
    }

    /// 开发者模式回收站强制态（仅内存）：error / empty / loading 直接置旗渲染，不读桶、不发请求。
    func applyDevForcedTrash() {
        // 强制态是精确态：旧空缓存未确认态不带入。
        trashStaleEmpty = false
        switch BearyDevPreviewState.forcedTrash {
        case .none:
            loadFirstPage()
        case .error:
            trashLoading = false
            trashBucketLoading = false
            trashFirstLoadFailed = true
            trashLoginEmpty = false
            trashItems = []
            updateListRowsIncrementally()
            renderStateViews()
        case .empty:
            trashLoading = false
            trashBucketLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            trashItems = []
            updateListRowsIncrementally()
            renderStateViews()
        case .loading:
            trashLoading = true
            trashBucketLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            renderStateViews()
        }
    }

    func loadFirstPage() {
        // 开发者模式强制态（仅内存）：不读桶、不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedTrash != .none {
            applyDevForcedTrash()
            return
        }
        if trashLoading || trashBucketLoading || trashSilentRefreshing {
            return
        }
        // 首屏重拉 supersede 翻页失败态：新一桶到来前先撤尾部重试节，
        // 免得旧失败节挂在新列表底下（翻页成功/首屏重拉均撤节）。
        trashLoadMoreFailed = false
        loadMoreRetryWrap.isHidden = true
        // 回收站同步落盘：桶已存在时先读本地秒显（不转菊花），再静默整桶重拉对齐；
        // 桶不存在时走现行网络首拉（骨架 + 失败态口径一字不动）。
        // 开页读改走同步串行后台队列（与恢复/删除写、静默刷新写同一队列，
        // 读到的是写队列已落地的整桶，不会读到恢复在途的半截状态）：
        // 读桶期间不转菊花（旧口径：本地秒显本来就不转菊花），读完回主线程
        // 再渲染；静默刷新在途时不再重读旧桶——重读会把本轮已恢复/删除
        // 的行从旧桶里捞回内存，静默终态丢弃旧快照后它仍赖在内存里。
        if let uid = SessionManager.shared.currentUser?.id {
            trashBucketLoading = true
            BearyEntrySync.shared.runDiskWrite(accountId: uid) { [weak self] in
                let localItems = BearyTrashSyncStore.loadAll(accountId: uid)
                // C-P1-6：保存时间随桶同在后台读（文件属性，不占主线程）。
                let bucketSavedAt = BearyTrashSyncStore.lastSavedAt(accountId: uid)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    self.trashBucketLoading = false
                    // 开发者模式强制态：在途读桶回包不接受，按强制态渲染。
                    if BearyDevPreviewState.forcedTrash != .none {
                        self.applyDevForcedTrash()
                        return
                    }
                    // 读桶期间切号：丢弃本桶结果，不渲染、不静默刷新，
                    // 防跨账号显错桶（静默刷新启动时捕获的 accountId 同理）。
                    guard SessionManager.shared.currentUser?.id == uid else { return }
                    guard let localItems = localItems else {
                        self.loadFirstPageFromNetwork()
                        return
                    }
                    self.trashFirstLoadFailed = false
                    self.trashLoginEmpty = false
                    self.trashHasMore = false
                    self.trashItems = localItems
                    // C-P1-6：本次列表来自本地桶，立快照标注；随后静默刷新
                    // 成功提交时再摘掉（失败则保留，飞行模式下常驻）。
                    self.trashShowingLocalSnapshot = true
                    self.trashSnapshotSavedAt = bucketSavedAt
                    self.updateListRowsIncrementally()
                    self.renderStateViews()
                    self.silentRefreshTrash()
                }
            }
            return
        }
        // 本地免登：从未登录过时回收站没有服务端内容——不发网络首拉（401 只会
        // 弹出登录空态），直接按本地空桶渲染正常空态；会话过期时仍走网络首拉，
        // 401 保留登录空态。
        if !SessionManager.shared.hasPriorSession {
            trashLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            trashStaleEmpty = false
            trashHasMore = false
            trashItems = []
            renderStateViews()
            return
        }
        loadFirstPageFromNetwork()
    }

    /// 网络首拉（桶不存在/未登录时走这里；骨架 + 失败态口径与旧 loadFirstPage 一字不动）。
    func loadFirstPageFromNetwork() {
        trashLoading = true
        trashFirstLoadFailed = false
        trashLoginEmpty = false
        // 新一轮网络首拉即新的确认尝试：旧空缓存未确认态由本轮结果重新判定，
        // 失败走 trashFirstLoadFailed（「加载失败」）、成功即服务器已确认。
        trashStaleEmpty = false
        trashHasMore = false
        renderStateViews()
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（与恢复/彻底删除同款口径）；
        // 回包先比对，失配即旧登录态回包，直接丢弃：不写 trashItems、不渲染，
        // 401 也不弹登录（旧号 401 不能把新号界面踢向登录页）。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        BearyAPI.shared.fetchTrash(before: nil, beforeId: nil) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.trashLoading = false
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    return
                }
                switch result {
                case .success(let list):
                    // 防回插：首屏请求在途时恢复/彻底删除成功的 id 不得被
                    // 迟到回包写回（回包快照生成于恢复之前，仍含该篇）；
                    // 过滤后集合即消费——同 id 日后再次进桶时不再拦。
                    let filtered = list.items.filter { !self.trashRemovedDuringSilentRefresh.contains($0.id) }
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    self.trashItems = filtered
                    // C-P1-6：网络首拉成功即新鲜内容，快照标注不亮。
                    self.trashShowingLocalSnapshot = false
                    self.trashSnapshotSavedAt = nil
                    self.trashHasMore = list.hasMore
                    self.updateListRowsIncrementally()
                    self.renderStateViews()
                    // 内容不足一屏时滚不到底，主动续拉下一页（有更多页才触发）。
                    DispatchQueue.main.async {
                        if self.scrollView.contentSize.height <= self.scrollView.bounds.height {
                            self.loadMoreIfNeeded()
                        }
                    }
                case .failure(let error):
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                        // W7：401 单独出登录空态，不再与普通失败共用“加载失败”。
                        if self.trashItems.isEmpty {
                            self.trashLoginEmpty = true
                        } else {
                            self.showToast(message: "刷新失败，请重试")
                        }
                    } else if self.trashItems.isEmpty {
                        self.trashFirstLoadFailed = true
                    } else {
                        self.showToast(message: "刷新失败，请重试")
                    }
                    self.renderStateViews()
                }
            }
        }
    }

    /// 静默刷新对齐：整桶重拉（deleted_at DESC 游标翻页到空）后整批覆盖本地，
    /// 行变化走增量更新（无变化时各行原地不动，不碰表）；失败静默（401 仍走登录态），不弹 toast、不动菊花。
    func silentRefreshTrash() {
        if trashSilentRefreshing || trashLoading || trashLoadingMore {
            return
        }
        // 审计-时间线：拖动期间冻结增量刷新，拖动结束后再应用，拖动中途不重排；
        // 拖动取消时 transform 已由 resetTrashDragRow 复位（既有逻辑，本支不改）。
        if trashDraggingRow != nil {
            trashSilentRefreshDeferred = true
            return
        }
        trashSilentRefreshDeferred = false
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        trashSilentRefreshing = true
        // 代次基线：记下刷新开始时的回收站写盘代际（全量同步 trash 腿
        // kick 时同款记法）；终态比对，期间有写盘即旧快照过期。
        trashSilentRefreshStartSequence = BearyTrashSyncStore.currentWriteSequence()
        trashRemovedDuringSilentRefresh.removeAll()
        // 在途切号门：发起时捕获鉴权代际（账号 uid 已透传），与恢复/彻底删除
        // 同款口径；每页回包、发下一页前与提交快照前都比对，失配即旧登录态
        // 回包，整轮静默刷新作废。
        fetchTrashSilentPage(accountId: uid, requestAuthEpoch: BearyAPI.shared.authEpoch, before: nil, beforeId: nil, accumulated: [])
    }

    func fetchTrashSilentPage(accountId: Int, requestAuthEpoch: Int, before: String?, beforeId: String?, accumulated: [TrashItem]) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                // 在途切号门：每页回包先比对发起账号与鉴权代际，失配即旧登录态
                // 回包——整轮静默刷新作废：停刷、清代次与已移除集合，不写快照、
                // 不动内存/UI，401 也不弹登录。
                if self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashSilentRefreshing = false
                    self.trashSilentRefreshStartSequence = nil
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    return
                }
                switch result {
                case .failure(let error):
                    self.trashSilentRefreshing = false
                    self.trashSilentRefreshStartSequence = nil
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else if self.trashItems.isEmpty {
                        // 其他失败静默：有旧条目时保留本地显示（现行口径不动）；
                        // 旧空缓存时不把「空」当成当前结果——立未确认态，
                        // 原位显示「回收站内容暂时看不了」＋重试，下次进页重刷。
                        // 401 不进此态（走登录门，重试只会反复 401）。
                        self.trashStaleEmpty = true
                        self.renderStateViews()
                    }
                    // 其他失败静默：保留本地显示，下次进页重刷。
                case .success(let page):
                    let all = accumulated + page.items
                    if page.items.count < 50 {
                        self.trashSilentRefreshing = false
                        // 去重保底（游标页理论上不交叠；重复 id 进桶会在页内渲染成两行，故先清掉）。
                        var seen: Set<String> = []
                        let deduped = BearyCursorPageLoad.fresh(all, id: { $0.id }, seen: &seen)
                        // 代次 + 已移除双重守卫（旧快照回插修复，全量同步同款口径）：
                        // 刷新开始后发生过任何 trash.json 写盘，或本轮已恢复/删除
                        // 的 id 仍在迟到快照里——旧快照已过期，整批丢弃：
                        // 内存与落盘都保持现状（恢复/删除的内存移除已生效、
                        // 后台落盘随后落地；删帖进桶的新篇也不被旧快照抹掉），
                        // 不调用 updateListRowsIncrementally，下次进页重刷再对齐。
                        // 双重才够：恢复/删除写已改走后台队列，终态检查时那笔
                        // 写可能尚未执行、代际尚未 +1，只看代际会漏网；只看已移除
                        // 集合又拦不住删帖进桶/全量同步提交这类写盘。
                        let startSequence = self.trashSilentRefreshStartSequence
                        self.trashSilentRefreshStartSequence = nil
                        let removedDuringRefresh = self.trashRemovedDuringSilentRefresh
                        self.trashRemovedDuringSilentRefresh.removeAll()
                        let sequenceChanged = startSequence != nil && startSequence != BearyTrashSyncStore.currentWriteSequence()
                        let snapshotContainsRemoved = deduped.contains(where: { removedDuringRefresh.contains($0.id) })
                        // 提交快照前再验一次账号与代际（与回包入口守卫同一口径）：
                        // 终态提交是静默链唯一写盘/写内存点，在途切号必须在此拦下，
                        // 不把旧账号快照写进当前内存与当前桶。
                        let requestStale = self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch)
                        if sequenceChanged || snapshotContainsRemoved || requestStale {
                            return
                        }
                        // uid 启动时捕获一路透传：中途切号也不把旧账号数据写进新账号桶。
                        // 开发者模式强制态：在途静默刷新回包不接受，按强制态渲染。
                        if BearyDevPreviewState.forcedTrash != .none {
                            self.trashSilentRefreshing = false
                            self.applyDevForcedTrash()
                            return
                        }
                        // 落盘写走同步队列（不卡主线程）；内存态已同步更新，UI 不等落盘。
                        BearyEntrySync.shared.runDiskWrite(accountId: accountId) {
                            // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                            let ok = BearyTrashSyncStore.saveAll(accountId: accountId, items: deduped)
                            if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash saveAll failed account=%d", accountId) }
                        }
                        // 增量更新：无变化时各行原地不动（见 updateListRowsIncrementally）。
                        // 服务器已确认本轮列表：旧空缓存未确认态清掉——空即真空。
                        self.trashStaleEmpty = false
                        self.trashItems = deduped
                        // C-P1-6：静默刷新成功提交即内容已对齐，摘掉快照标注
                        //（提交守卫丢弃旧快照的分支不走到这里，标注保留）。
                        self.trashShowingLocalSnapshot = false
                        self.trashSnapshotSavedAt = nil
                        self.trashHasMore = false
                        self.updateListRowsIncrementally()
                        self.renderStateViews()
                    } else {
                        // 发下一页前再验一次账号与代际（与回包入口守卫同一口径）：
                        // 页满递归是静默链唯一的续发点，在途切号必须在此断链，
                        // 不拿旧游标向新登录态继续请求。
                        if self.isStaleTrashRequest(requestAccountId: accountId, requestAuthEpoch: requestAuthEpoch) {
                            self.trashSilentRefreshing = false
                            self.trashSilentRefreshStartSequence = nil
                            self.trashRemovedDuringSilentRefresh.removeAll()
                            return
                        }
                        guard let last = page.items.last, let lastDeletedAt = last.deletedAt else {
                            // 游标缺失无法续翻：丢弃半截结果，保留旧桶与旧显示。
                            self.trashSilentRefreshing = false
                            self.trashSilentRefreshStartSequence = nil
                            self.trashRemovedDuringSilentRefresh.removeAll()
                            return
                        }
                        self.fetchTrashSilentPage(accountId: accountId, requestAuthEpoch: requestAuthEpoch, before: "\(lastDeletedAt)", beforeId: last.id, accumulated: all)
                    }
                }
            }
        }
    }

    /// 翻页脚部显隐（广场同款三点）：仅翻页请求在途时亮 loading；
    /// 失败仍亮现有的 loadMoreRetryWrap 重试钮，脚部藏起；成功后藏起。
    func updateTrashFooter() {
        if trashLoadingMore {
            loadMoreFooterView.isHidden = false
            loadMoreFooterView.setState(.loading)
        } else {
            loadMoreFooterView.setState(.hidden)
            loadMoreFooterView.isHidden = true
        }
    }

    func loadMoreIfNeeded() {
        if trashLoading || trashLoadingMore || trashHasMore == false {
            return
        }
        // 静默刷新在途时不互动续拉（它本来就要拉全桶，续拉只会交错写表）。
        if trashSilentRefreshing {
            return
        }
        guard let lastItem = trashItems.last else { return }
        // G18：末项 deletedAt 缺失时服务端无法用 beforeId 单独分页
        //（无 before 时服务端直接回第一页，续拉只会原地打转），
        // 故 hasMore 置 false 结束分页，不再静默断流（B-G14：无尾部文案）。
        guard let lastDeletedAt = lastItem.deletedAt else {
            trashHasMore = false
            renderStateViews()
            return
        }
        // 新一轮翻页开始即撤旧重试节（滚动触发与点按触发同路）；
        // 本轮若再失败，失败分支会重新立节，不丢重试入口。
        // 静默重试旗同轮清掉：每轮翻页各有一次静默重试机会。
        trashLoadMoreFailed = false
        trashLoadMoreSilentRetried = false
        loadMoreRetryWrap.isHidden = true
        trashLoadingMore = true
        updateTrashFooter()
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（与恢复/彻底删除同款口径）；
        // 回包先比对，失配即旧登录态回包，直接丢弃：不 append、不渲染，
        // 401 也不弹登录。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        fetchTrashLoadMorePage(before: "\(lastDeletedAt)", beforeId: lastItem.entryIdentifier, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch)
    }

    /// 翻页单页请求（loadMoreIfNeeded 与静默重试共用）：游标即入参，
    /// 重试不改页码、不改游标；静默重试时加载态与转圈保持在途，
    /// 滚动守卫（trashLoadingMore）继续拦重复触发。
    func fetchTrashLoadMorePage(before: String, beforeId: String, requestAccountId: Int?, requestAuthEpoch: Int) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    return
                }
                switch result {
                case .success(let list):
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    var seenIdentifiers: Set<String> = []
                    for existing in self.trashItems {
                        seenIdentifiers.insert(existing.entryIdentifier)
                    }
                    var appended: [TrashItem] = []
                    for candidate in list.items {
                        if seenIdentifiers.contains(candidate.entryIdentifier) == false {
                            seenIdentifiers.insert(candidate.entryIdentifier)
                            appended.append(candidate)
                        }
                    }
                    self.trashItems.append(contentsOf: appended)
                    self.trashHasMore = list.hasMore
                    self.appendListRows(appended)
                    // 成功即撤重试节（本轮开始时已撤，此处再确一次）；
                    // hasMore=false 时列表直接结束，不另立“已到底”尾部（B-G14）。
                    self.trashLoadMoreFailed = false
                    self.loadMoreRetryWrap.isHidden = true
                    self.renderStateViews()
                case .failure(let error):
                    // 失败静默自动重试一次（2026-11-22 Li 定）：每轮首次瞬时失败
                    // 先静默重拉同一页，加载态与转圈保持；再失败才落失败分支。
                    if self.isTransientTrashLoadMoreError(error), self.trashLoadMoreSilentRetried == false {
                        self.trashLoadMoreSilentRetried = true
                        self.fetchTrashLoadMorePage(before: before, beforeId: beforeId, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch)
                        return
                    }
                    self.trashLoadingMore = false
                    self.updateTrashFooter()
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else {
                        self.showToast(message: "加载失败")
                        // 失败只立尾部重试节：不碰 trashItems、不重建行、
                        // 不动滚动位置；停在尾部无滚动余量时点此节即可重试，
                        // 不再只靠 scrollViewDidScroll 再次越过阈值。
                        self.trashLoadMoreFailed = true
                        self.loadMoreRetryWrap.isHidden = false
                    }
                }
            }
        }
    }

    /// 静默重试只认瞬时失败：取消、离线、鉴权失败、4xx/业务码/解码/
    /// 未找到都是确定性失败，重拉同一请求也不会成，直接走现有失败分支；
    /// 瞬时网络错与 5xx 才值得再拉一次。
    func isTransientTrashLoadMoreError(_ error: APIError) -> Bool {
        switch error {
        case .cancelled, .unauthorized, .authFailure, .decoding, .notFound, .server:
            return false
        case .http(let status, _):
            return status >= 500
        case .network(let underlying):
            if let urlError = underlying as? URLError,
               urlError.code == .notConnectedToInternet || urlError.code == .cancelled {
                return false
            }
            return true
        }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        updateCustomPullIndicator()
        let threshold = scrollView.contentSize.height - scrollView.bounds.height - 200
        if threshold > 0 && scrollView.contentOffset.y > threshold {
            loadMoreIfNeeded()
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // 自定义下拉触发：手指原始行程满 140pt 松手才刷新。
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        pullEngageTranslation = nil
        if fingerRaw >= 140 && !isCustomPullRefreshing && !trashLoading && !trashBucketLoading {
            // 自定义下拉触发（满 140pt 松手）给一次轻触觉；程序触发的刷新不走这里。
            BearyHaptics.press()
            beginCustomPullRefresh()
        }
    }

    /// 改 contentInset.top 或重载顶 offset，都会把阈值顶到手指下面，旧口径
    /// 一清锚点 fingerRaw 即归零、指示高塌掉，图标还没触发就缩回去。
    /// 锚点只在拖动结束清（scrollViewDidEndDragging 与下方 !isDragging 分支）。
    func updateCustomPullIndicator() {
        if isCustomPullRefreshing {
            return
        }
        if !scrollView.isDragging {
            pullEngageTranslation = nil
            pullView.frame = CGRect(x: 0, y: -116, width: scrollView.bounds.width, height: 116)
            pullIconView.setPullProgress(0)
            return
        }
        let contentRaw = max(0, -(scrollView.contentOffset.y + scrollView.contentInset.top))
        let panTranslation = scrollView.panGestureRecognizer.translation(in: scrollView).y
        if scrollView.contentOffset.y <= -scrollView.contentInset.top && pullEngageTranslation == nil {
            pullEngageTranslation = panTranslation
        }
        let fingerRaw = max(0, panTranslation - (pullEngageTranslation ?? panTranslation))
        let indicatorHeight = min(fingerRaw * 0.48, 116)
        pullView.frame = CGRect(x: 0, y: indicatorHeight - 116 - contentRaw, width: scrollView.bounds.width, height: 116)
        if indicatorHeight <= 0 {
            pullIconView.setPullProgress(0)
        } else {
            let progress = min(1, indicatorHeight / 67.2)
            pullIconView.setPullProgress(progress)
        }
    }

    func beginCustomPullRefresh() {
        if isCustomPullRefreshing || trashLoading || trashBucketLoading {
            return
        }
        isCustomPullRefreshing = true
        pullIconView.startSpinning()
        // 回程一次到位：先掐断松手后的表减速/回弹（位置不动、仅停掉动量）。
        // 否则表自带物理动画会与下面 easing 动画双路驱动 contentOffset：
        // 先随惯性多下一截、再被拉回 84 位，即“先下降一点再回去”。
        scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        let pullIn = {
            self.scrollView.contentInset.top = Self.pullInHeight
            self.scrollView.scrollIndicatorInsets.top = Self.pullInHeight
            self.scrollView.contentOffset = CGPoint(x: 0, y: -Self.pullInHeight)
            self.pullView.frame = CGRect(x: 0, y: -Self.pullInHeight, width: self.scrollView.bounds.width, height: Self.pullInHeight)
        }
        if UIAccessibility.isReduceMotionEnabled {
            pullIn()
        } else {
            UIView.animate(withDuration: BearyMotion.screen, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: pullIn)
        }
        pullRefreshCompletion = { [weak self] in self?.endCustomPullRefresh() }
        if trashSilentRefreshing {
            // 已在途的静默刷新跑完即调 completion 收指示器，不另起一轮。
            return
        }
        silentRefreshTrash()
        if !trashSilentRefreshing {
            // 未登录 / 行拖动中被 defer：本次静默刷新没跑起来，无终点会调 completion。
            pullRefreshCompletion = nil
            endCustomPullRefresh()
        }
    }

    func endCustomPullRefresh() {
        if !isCustomPullRefreshing || customPullEndInFlight {
            return
        }
        customPullEndInFlight = true
        // 收回动画全程仍持刷新旗：跟随侧不中途重写 pullView.frame。
        // 结束时只收指示器——若刷新在途用户已滑到深处（或仍按住拖动），
        // 不再把 contentOffset 拽回 0 顶部，只复位内边距、藏指示头，留在原位置；
        // 仍停在下拉位的才按旧口径回到 0（指示区须收掉）。
        // 下拉位 = -84（见 beginCustomPullRefresh）；8pt 容差内算仍在下拉位。
        let stillAtPullPosition = !self.scrollView.isDragging
            && self.scrollView.contentOffset.y <= -Self.pullInHeight + 8
        // 动量截断（进入侧同款）：只在仍停在下拉位时——此时收回动画要接管
        // offset；松手后的表减速若还在跑，会与收回 easing 双路驱动
        // contentOffset，图标先往下掉一下再上去；先掐断再播动画。
        // 用户已滑走时 offset 不参与收回动画，不碰他的滚动。
        if stillAtPullPosition {
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
        }
        let pullOut = {
            self.scrollView.contentInset.top = 0
            self.scrollView.scrollIndicatorInsets.top = 0
            if stillAtPullPosition {
                self.scrollView.contentOffset = CGPoint(x: 0, y: 0)
            }
            self.pullView.frame = CGRect(x: 0, y: -116, width: self.scrollView.bounds.width, height: 116)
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
}
