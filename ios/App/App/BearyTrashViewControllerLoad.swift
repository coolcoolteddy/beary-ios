import UIKit

// O-2 拆分：加载（含分页）（自 BearyTrashViewController.swift 纯搬移，零行为变化）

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


    /// purge 墓碑过滤：已彻底删除（含一键清空）的篇，服务端残留
    /// 列表／本地 .bak 回落都不许把它们捞回来。墓碑永久保留，
    /// 本地清空标记压过服务端列表（与同步腿 mergeTrashPage 同口径）。
    func filteringPurgedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        guard purgedIds.isEmpty == false else { return items }
        return items.filter { !purgedIds.contains($0.id) }
    }

    func loadFirstPage() {
        // 开发者模式强制态（仅内存）：不读桶、不发请求，按强制态渲染。
        if BearyDevPreviewState.forcedTrash != .none {
            applyDevForcedTrash()
            return
        }
        // 临到期预览（开发者模式难触发）：只显假条目，不读桶、
        // 不跑到期清理、不发请求；恢复／彻底删除只摘假行。
        if BearyDevPreviewState.trashExpiringPreview {
            trashLoading = false
            trashBucketLoading = false
            trashFirstLoadFailed = false
            trashLoginEmpty = false
            trashHasMore = false
            let retentionDays = BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)
                ? BearyPlusGate.plusTrashRetentionDays : BearyPlusGate.freeTrashRetentionDays
            let nowMs = Date.nowMs
            let dayMs = 24 * 3600 * 1000
            trashItems = [
                TrashItem(id: "dev-fake-trash-1",
                          content: NSLocalizedString("devmode.trigger.trash_fake_content_1", comment: ""),
                          createdAt: nowMs - (retentionDays + 6) * dayMs,
                          publishAt: nil,
                          deletedAt: nowMs - (retentionDays - 1) * dayMs,
                          daysLeft: 1),
                TrashItem(id: "dev-fake-trash-0",
                          content: NSLocalizedString("devmode.trigger.trash_fake_content_0", comment: ""),
                          createdAt: nowMs - (retentionDays + 7) * dayMs,
                          publishAt: nil,
                          deletedAt: nowMs - retentionDays * dayMs,
                          daysLeft: 0),
            ].filter { !BearyDevPreviewState.trashFakeRemovedIds.contains($0.id) }
            updateListRowsIncrementally()
            renderStateViews()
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
        // 开页读走独立后台队列先渲染（空态/列表不等同步串行写队列：
        // 同步在途时写队列积压会把首屏堵上数秒，页面只剩空白）；
        // 桶文件原子替换，读到的恒是完整旧版或新版。到期真删仍走
        // 同步串行队列在渲染后执行（见下方 purge 调度），首屏先按
        // 同一到期判定滤掉待清条目，不闪显。静默刷新在途时不再重读
        // 旧桶——重读会把本轮已恢复/删除的行从旧桶里捞回内存，
        // 静默终态丢弃旧快照后它仍赖在内存里。
        // 游客回收站读 −1 桶（审计 B4）：从未登录过的游客与登录态同走
        // 本地读桶路径，差异只在桶不存在不落网络、本地即权威不立快照
        // 标注、不静默刷新（见下方分支）；会话过期（hasPriorSession）
        // 不进本路径，仍走网络首拉保留登录空态。
        // 会话过期也读本地桶（纯本地定版），不走网络登录空态。
        let bucketUid: Int? = SessionManager.shared.currentUser?.id
            ?? SessionManager.localAccountId
        if let uid = bucketUid {
            let admission = BearyTombstonePropagation.CleanupAdmission.capture(uid)
            let isGuestBucket = SessionManager.shared.currentUser == nil
            // 本地过期清理（阶段3对表第7项）：加载本地桶时按门控保留
            // 天数（免费 30／Plus 90／已登录 Plus 态未知 fail-safe 90，
            // 绝不按 30 真删）清已超保留期的条目。游客桶本地即
            // 权威、整桶清；登录桶只清只留本机条目，服务端条目不动
            // （真删归服务端，静默刷新随后对齐）。天数在主线程先取好
            // 再进后台队列，免得切号后按新账号门态清旧桶。
            let retentionDays = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
            // Plus 过期降档保护（专家9 Plus P0）：已确认免费档时，
            // 31–90 天存量若有降档证据（账号 plusUntil 已过期，或条目
            // 进桶时 daysLeft 快照为 Plus 档 >30），本轮不清、进页先
            // 明确提示，用户确认清理／续费／恢复后才处置；满 90 天
            // 不再保护（Plus 档也已到期）。无降档证据的正常免费用户
            // 30 天清理、Plus 90 天清理均不变。只保护本地清理真会
            // 删的条目（游客整桶／登录只留本机与本地独有），服务端
            // 条目本地不动、并集刷新保留，不进提示计数。
            let hasExpiredPlus = BearyPlusGate.hasExpiredPlus(user: SessionManager.shared.currentUser)
            trashBucketLoading = true
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let nowMs = Date.nowMs
                let dayMs = 24 * 3600 * 1000
                let allItems = BearyTrashSyncStore.loadAll(accountId: uid)
                let protectedItems: [TrashItem] = retentionDays == BearyPlusGate.freeTrashRetentionDays
                    ? (allItems ?? []).filter { item in
                        guard isGuestBucket || item.isLocalOnly,
                              let deletedAt = item.deletedAt else { return false }
                        // D24：未来删除时间按现在计。
                        let startMs = Int(BearyClockClamp.retentionStartMs(
                            deletedAtMs: Int64(deletedAt),
                            nowMs: Int64(nowMs)))
                        guard nowMs >= startMs + BearyPlusGate.freeTrashRetentionDays * dayMs,
                              nowMs < startMs + BearyPlusGate.plusTrashRetentionDays * dayMs else { return false }
                        return hasExpiredPlus || (item.daysLeft ?? 0) > BearyPlusGate.freeTrashRetentionDays
                    }
                    : []
                // 首屏按到期判定唯一出处滤掉待清条目先渲染；真删
                // （记墓碑＋删附件）渲染后走同步串行队列补做。
                let protectedIds = Set(protectedItems.map { $0.id })
                let localItems = allItems?.filter { item in
                    !BearyTrashSyncStore.isExpiredLocalItem(
                        item, retentionDays: retentionDays,
                        deviceOnlyOnly: !isGuestBucket, nowMs: nowMs,
                        protectedIds: protectedIds)
                }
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
                    // 游客桶同理复验仍是游客态（期间登录即丢弃 −1 桶结果）。
                    let currentBucketUid: Int? = SessionManager.shared.currentUser?.id
                        ?? SessionManager.localAccountId
                    guard currentBucketUid == uid else { return }
                    self.trashBucketPresent = localItems != nil
                    guard let localItems = localItems else {
                        if isGuestBucket {
                            // 游客桶不存在即回收站为空——不发网络首拉
                            // （401 只会弹出登录空态），按正常空态渲染。
                            self.trashLoading = false
                            self.trashFirstLoadFailed = false
                            self.trashLoginEmpty = false
                            self.trashStaleEmpty = false
                            self.trashHasMore = false
                            self.trashItems = []
                            self.updateListRowsIncrementally()
                            self.renderStateViews()
                        } else {
                            self.loadFirstPageFromNetwork()
                        }
                        return
                    }
                    self.trashFirstLoadFailed = false
                    self.trashLoginEmpty = false
                    self.trashHasMore = false
                    self.trashItems = self.filteringPurgedTrashItems(BearyCursorPageLoad.dedupedById(localItems, id: { $0.id }), accountId: uid)
                    // 本地桶为准（功能本地化补审 5）：桶存在即权威，
                    // 不再静默翻服务器分页对齐，离线与在线同口径；
                    // 也不立快照标注（不是待对齐的旧快照）。
                    self.trashShowingLocalSnapshot = false
                    self.trashSnapshotSavedAt = nil
                    self.updateListRowsIncrementally()
                    self.renderStateViews()
                    // 到期真删走共享收尾（记墓碑＋删附件，与手动彻底
                    // 删除同路），在同步串行队列上与写盘互斥；首屏已
                    // 滤掉待清条目，这里只补落盘与图片缓存失效。
                    BearyEntrySync.shared.runDiskWrite(accountId: uid) { [weak self] in
                        guard let result = BearyTombstonePropagation.purgeExpiredTrash(
                            admission: admission,
                            accountId: uid, retentionDays: retentionDays,
                            deviceOnlyOnly: !isGuestBucket, nowMs: nowMs,
                            protectedIds: protectedIds) else { return }
                        DispatchQueue.main.async { [weak self] in
                            for item in result.purged {
                                BearyImageLoader.shared.evictEntryImages(
                                    keys: (item.imageKeys ?? [])
                                        + (item.entrySnapshot?.images ?? []))
                            }
                            if result.purged.contains(where: {
                                $0.isSyncable
                            }) {
                                BearyTombstonePropagation
                                    .propagatePending(accountId: uid)
                            }
                            guard let self = self else { return }
                            let currentUid: Int? = SessionManager.shared.currentUser?.id
                                ?? SessionManager.localAccountId
                            guard currentUid == uid else { return }
                            var changed = false
                            let purgedIds = Set(result.purged.map { $0.id })
                            if self.trashItems.contains(where: { purgedIds.contains($0.id) }) {
                                self.trashItems.removeAll { purgedIds.contains($0.id) }
                                changed = true
                            }
                            // 真删失败仍留在桶里的到期条目补回显示，
                            // 与旧口径（kept 整桶渲染）一致，下次进页重试。
                            let failedExpired = result.kept.filter { item in
                                BearyTrashSyncStore.isExpiredLocalItem(
                                    item, retentionDays: retentionDays,
                                    deviceOnlyOnly: !isGuestBucket, nowMs: nowMs,
                                    protectedIds: protectedIds)
                                    && !self.trashItems.contains(where: { $0.id == item.id })
                            }
                            if !failedExpired.isEmpty {
                                self.trashItems += self.filteringPurgedTrashItems(
                                    failedExpired, accountId: uid)
                                changed = true
                            }
                            if changed {
                                self.updateListRowsIncrementally()
                                self.renderStateViews()
                            }
                        }
                    }
                    // 受保护存量已随列表显示（可先恢复），再弹降档提示；
                    // 提示只报仍在列表里的受保护篇数（墓碑过滤后口径）。
                    let visibleProtected = protectedItems.filter { item in
                        self.trashItems.contains(where: { $0.id == item.id })
                    }
                    if visibleProtected.isEmpty == false {
                        self.presentDowngradeTrashPrompt(items: visibleProtected, accountId: uid)
                    }
                }
            }
            return
        }
        // 会话过期未登录：走网络首拉，401 保留登录空态（游客已在上方
        // 读 −1 桶路径处理，不到这里）。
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
                    let filtered = self.filteringPurgedTrashItems(list.items.filter { !self.trashRemovedDuringSilentRefresh.contains($0.id) }, accountId: requestAccountId ?? SessionManager.localAccountId)
                    self.trashRemovedDuringSilentRefresh.removeAll()
                    // 纯本地口径：本地桶条目是终态，服务端列表只做并集补充，
                    // 不整批覆盖——本地删进回收站的篇服务端可能根本没有，
                    // 覆盖会让进页先看到的日记约一秒后消失（2026-12-17 Li 报）。
                    self.trashItems = self.mergedTrashItems(
                        local: self.trashItems,
                        remote: BearyCursorPageLoad.dedupedById(filtered, id: { $0.id }))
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
                            self.showToast(message: NSLocalizedString("trash.refresh_failed_retry", comment: ""))
                        }
                    } else if self.trashItems.isEmpty {
                        self.trashFirstLoadFailed = true
                    } else {
                        self.showToast(message: NSLocalizedString("trash.refresh_failed_retry", comment: ""))
                    }
                    self.renderStateViews()
                }
            }
        }
    }

    /// 静默刷新对齐：整桶重拉（deleted_at DESC 游标翻页到空）后整批覆盖本地，
    /// 行变化走增量更新（无变化时各行原地不动，不碰表）；失败静默（401 仍走登录态），不弹 toast、不动菊花。
    func silentRefreshTrash() {
        // 同门控：本地桶存在即为准，不发服务器请求；仅桶缺失才补齐。
        if trashBucketPresent {
            trashSilentRefreshDeferred = false
            return
        }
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
                        let deduped = self.filteringPurgedTrashItems(BearyCursorPageLoad.fresh(all, id: { $0.id }, seen: &seen), accountId: accountId)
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
                        // 纯本地口径：本地桶条目是终态，静默刷新只做并集补充，
                        // 不整批覆盖。本地删进回收站的篇（只留本机／本地独有／
                        // 走同步路删除）服务端列表里可能没有，整批覆盖会让
                        // 进页先画出的日记约一秒后消失、落盘也一并抹掉
                        // （2026-12-17 Li 报；saveAll 只保带标记条目，内存
                        // 覆盖连带标记的一起刷没）。
                        let mergedItems = self.mergedTrashItems(local: self.trashItems, remote: deduped)
                        // 落盘写走同步队列（不卡主线程）；内存态已同步更新，UI 不等落盘。
                        BearyEntrySync.shared.runDiskWrite(accountId: accountId) {
                            // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                            let ok = BearyTrashSyncStore.saveAll(accountId: accountId, items: mergedItems)
                            if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash saveAll failed account=%d", accountId) }
                        }
                        // 增量更新：无变化时各行原地不动（见 updateListRowsIncrementally）。
                        // 本轮刷新已完成：旧空缓存未确认态清掉。
                        self.trashStaleEmpty = false
                        self.trashItems = mergedItems
                        // C-P1-6：静默刷新成功提交即内容已对齐，摘掉快照标注
                        //（提交守卫丢弃旧快照的分支不走到这里，标注保留）。
                        self.trashShowingLocalSnapshot = false
                        self.trashSnapshotSavedAt = nil
                        self.trashHasMore = false
                        // 补齐落盘后桶已存在，后续静默／翻页走本地门控。
                        self.trashBucketPresent = true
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

    /// 本地桶与服务端列表并集合并：同 id 以服务端版为底、本地纯本地
    /// 标记（暗格／上锁／只留本机／本地独有）与完整快照带回；本地
    /// 独有条目整条保留。刷新只增不减，本地条目不被服务端缺席刷没。
    func mergedTrashItems(local: [TrashItem], remote: [TrashItem]) -> [TrashItem] {
        var localById: [String: TrashItem] = [:]
        for item in local { localById[item.id] = item }
        var merged = remote.map { item -> TrashItem in
            guard let localItem = localById[item.id] else { return item }
            var copy = item
            if localItem.isVaulted { copy.isVaulted = true }
            if localItem.isFaceLocked { copy.isFaceLocked = true }
            if localItem.isDeviceOnly { copy.isDeviceOnly = true }
            if localItem.isLocalOrigin { copy.isLocalOrigin = true }
            if copy.entrySnapshot == nil { copy.entrySnapshot = localItem.entrySnapshot }
            return copy
        }
        let remoteIds = Set(remote.map { $0.id })
        for item in local where !remoteIds.contains(item.id) {
            merged.append(item)
        }
        merged.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
        return merged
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
        // 同门控：本地桶存在即全量在手，不翻服务器页。
        if trashBucketPresent {
            trashHasMore = false
            return
        }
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
                    for candidate in self.filteringPurgedTrashItems(list.items, accountId: requestAccountId ?? SessionManager.localAccountId) {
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
                        self.showToast(message: NSLocalizedString("common.load_failed", comment: ""))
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

    /// Plus 过期降档提示：写清篇数、30／90 天口径与永久删除后果。
    /// 稍后再说／下滑关闭不删任何一篇，下次进页再提示；续费走 Plus
    /// 页（恢复 Plus 后按 90 天保留）；确认清理含暗格／上锁篇时先
    /// Face ID 一次（与一键清空同口径），执行复用 executeEmptyAll
    /// 的墓碑＋媒体清理路，只清这批受保护存量。
    func presentDowngradeTrashPrompt(items: [TrashItem], accountId: Int) {
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(accountId)
        guard trashDowngradePromptShown == false, trashEmptying == false else { return }
        // 首屏读桶回包可能早于页面上窗：下一轮再试一次，不吞提示。
        guard view.window != nil else {
            DispatchQueue.main.async { [weak self] in
                self?.presentDowngradeTrashPrompt(items: items, accountId: accountId)
            }
            return
        }
        trashDowngradePromptShown = true
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("trash.downgrade_prompt.title", comment: ""),
            message: NSString.localizedStringWithFormat(
                NSLocalizedString("trash.downgrade_prompt.message_format", comment: "") as NSString,
                items.count) as String,
            actions: [
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("trash.downgrade_prompt.renew", comment: ""),
                    style: .default) { [weak self] in
                        guard let self = self else { return }
                        BearyPlusGate.presentPlusPage(from: self)
                    },
                BearyConfirmSheet.Action(
                    title: NSString.localizedStringWithFormat(
                        NSLocalizedString("trash.downgrade_prompt.purge_action_format", comment: "") as NSString,
                        items.count) as String,
                    style: .destructive) { [weak self] in
                        guard let self = self,
                              self.isStaleTrashRequest(requestAccountId: requestAccountId,
                                                       requestAuthEpoch: requestAuthEpoch) == false,
                              self.trashEmptying == false else { return }
                        let execute: () -> Void = { [weak self] in
                            guard let self = self,
                                  self.isStaleTrashRequest(requestAccountId: requestAccountId,
                                                           requestAuthEpoch: requestAuthEpoch) == false else { return }
                            self.trashEmptying = true
                            self.renderStateViews()
                            self.executeEmptyAll(admission: admission, items: items, accountId: accountId,
                                                 requestAccountId: requestAccountId,
                                                 requestAuthEpoch: requestAuthEpoch)
                        }
                        if items.contains(where: { !$0.isContentVisible }) {
                            BearyDiaryVaultGate.requestAccess { granted in
                                if granted { execute() }
                            }
                        } else {
                            execute()
                        }
                    },
                BearyConfirmSheet.Action(
                    title: NSLocalizedString("trash.downgrade_prompt.later", comment: ""),
                    style: .cancel),
            ])
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let threshold = scrollView.contentSize.height - scrollView.bounds.height - 200
        if threshold > 0 && scrollView.contentOffset.y > threshold {
            loadMoreIfNeeded()
        }
    }

}
