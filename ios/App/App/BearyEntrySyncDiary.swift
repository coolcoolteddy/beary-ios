import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：日记腿分页／收尾（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 第四轮增量 01：分批持久化翻页——每页拉完即按日并入落盘，不攒全量
    /// 进内存，不设页数/篇数上限；满页但游标未前进即中止，防服务端循环。
    func fetchDiaryPage(run: DiarySyncRun) {
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        fetchDiaryPageEntries(run: run) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                // 第四轮增量 11：回包先验任务身份——旧任务（退出/重登/切号/
                // 新一轮 kick 后到达）一律丢弃，不碰缓存、不记已同步。
                // LAN piece 2：身份校验按本轮的路走——LAN 轮次验 lanEpoch，
                // 云端轮次验 authEpoch（见 identityMatches）。
                // 丢弃时必须中止本轮：静默 return 会让在途标志永远不清、
                // 状态永远卡在同步中、下次 kick 也被在途守卫拦住（主线
                // testFullLANKick 超时即此症状）；abandon 对已被新一轮
                // 替换的任务是空操作，对仍在途的旧任务清标志并发状态。
                guard self.diaryRuns[run.accountId] === run,
                      self.diarySyncIdentity[run.accountId] == run.identity,
                      session == SessionManager.shared.currentSessionGeneration,
                      auth == SessionManager.shared.currentAuthEpoch,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                      self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "diary page reply discarded, stale run identity, abandoning sync")
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // 退出清理代次：快照已在退出时被清掉——本轮回包不得再写盘
                // 重建，丢弃旧任务（不记失败态，下次 kick 重跑）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                switch result {
                case .failure(let error):
                    // 中止记失败态＋大白话原因供同步页展示，不弹提示，
                    // 下次触发重跑；已落盘的有效页保留，进度文件在可续跑。
                    self.abandonDiaryRun(run, failed: true,
                                         reason: Self.plainSyncFailureReason(error, kind: run.transportKind),
                                         failure: error.syncFailure)
                case .success(let list):
                    // 第四轮增量 04：entries 缺字段绝不能等同于空列表——服务端
                    // 恒下发数组（worker listPayload），nil 说明回包形状异常，
                    // 中止本次同步并记失败态，不清缓存、不记已同步。
                    guard let page = list.entries else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "diary page entries missing, aborting sync")
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    // 本地墓碑过滤（批1止血支3）：已删／已彻底删除的篇
                    // 即便远端旧副本还在本页里，也不进合并与收尾集合
                    // ——否则 finalize 会把拉回的旧副本当真相留住。
                    // 分页游标仍按原页走（下方 page.count／page.last）。
                    let tombstonedIds = Set((BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? []).map { $0.id })
                        .union(BearyTombstoneStore.ids(.purge, accountId: run.accountId))
                    let livePage = tombstonedIds.isEmpty ? page : page.filter { entry in
                        guard let id = entry.id else { return true }
                        return !tombstonedIds.contains(id)
                    }
                    let grouped = BearyEntrySyncStore.groupByDay(livePage)
                    // 第四轮增量 04：有条目无法归日即终止本次同步——不做带删除
                    // 行为的收尾、不记已同步、记失败态；已落盘的页是有效服务端
                    // 数据的 additive 合并，保留。
                    if grouped.skippedCount > 0 {
                        BearyLog.debug(tag: "BearyEntrySync", "diary page has %d ungroupable entries, aborting sync", grouped.skippedCount)
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    // 写盘代际守卫：拉取开始后发生过本地写盘，旧快照已过期——
                    // 停止续拉、不做收尾、不记已同步（不记失败态，下次 kick 重跑）。
                    if let start = self.diarySyncStartSequence[run.accountId], start != self.diaryWriteSequence {
                        self.abandonDiaryRun(run, failed: false)
                        return
                    }
                    let songAdmission: (() -> Bool)? = (run.transportKind == .lan ||
                        (run.transportKind == .iCloud && BearyCloudKitRecord.songSchemaVerified)) ? {
                        self.diaryRuns[run.accountId] === run
                            && self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport)
                            && self.purgeGeneration(forAccountId: run.accountId) == run.purgeGeneration
                            && session == SessionManager.shared.currentSessionGeneration
                            && auth == SessionManager.shared.currentAuthEpoch
                            && BearyLocalClearDurableState.acceptsLocalMutation(ticket)
                    } : nil
                    guard BearyEntrySyncStore.mergeDayPage(accountId: run.accountId, grouped: grouped.grouped,
                                                            onSongCollision: run.transportKind == .iCloud
                                                                ? { run.cloudSongIncomplete = true } : nil,
                                                            songAdmission: songAdmission) else {
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    if run.transportKind == .iCloud && list.cloudSongIncomplete == true {
                        run.cloudSongIncomplete = true
                    }
                    run.pageCount += 1
                    run.totalFetched += livePage.count
                    // 真实进度计数：局域网路每页落盘后记已处理
                    // 篇数（总数对端不报，只数已处理）；iCloud 路
                    // 已在 CloudKit 批次计数，这里不重复记。
                    if run.transportKind == .lan {
                        let pageIds = Set(livePage.compactMap { $0.id })
                        if !pageIds.isEmpty {
                            self.noteSyncWork(accountId: run.accountId) {
                                $0.noteDownloaded(ids: pageIds)
                            }
                        }
                    }
                    for (dayKey, entries) in grouped.grouped {
                        run.seenDayKeys.insert(dayKey)
                        var ids = run.entryIdsByDay[dayKey] ?? Set<String>()
                        for entry in entries { if let id = entry.id { ids.insert(id) } }
                        run.entryIdsByDay[dayKey] = ids
                    }
                    if page.count < 50 {
                        self.finishDiaryRun(run)
                    } else if let last = page.last, let lastCreated = last.createdAt, let lastId = last.id {
                        // 无进展保护：满页但游标与本页入参相同，服务端在原地打转。
                        if run.before == lastCreated && run.beforeId == lastId {
                            BearyLog.debug(tag: "BearyEntrySync", message: "diary page cursor did not advance, aborting sync")
                            self.abandonDiaryRun(run, failed: true)
                            return
                        }
                        run.before = lastCreated
                        run.beforeId = lastId
                        if run.cloudSongIncomplete {
                            BearyEntrySyncStore.clearDiaryProgress(accountId: run.accountId)
                        } else if !BearyEntrySyncStore.saveDiaryProgress(accountId: run.accountId, progress: run.progressSnapshot(writeSequence: self.diaryWriteSequence)) {
                            BearyLog.debug(tag: "BearyEntrySync", message: "diary progress save failed, resume unavailable")
                        }
                        self.fetchDiaryPage(run: run)
                    } else {
                        // 满页却无游标（末条缺 createdAt/id）：无法续翻，中止记失败态。
                        BearyLog.debug(tag: "BearyEntrySync", message: "diary page has no cursor for next page, aborting sync")
                        self.abandonDiaryRun(run, failed: true)
                    }
                }
            }
        }
    }

    /// 收尾（第四轮增量 01）：把每见日重写为本次拉到的精确集合、清未见日文件、
    /// 再做完整性校验；任一步失败即不记已同步、记失败态。收尾前在主线程做
    /// 账号守卫、再验一次 epoch 与任务代次。
    func finishDiaryRun(_ run: DiarySyncRun) {
        // 代际守卫（同 meSeq 口径）：登出/切号后到达的旧同步不提交。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard Self.accountMatchesCurrentUser(run.accountId) else {
                self.queue.async { self.abandonDiaryRun(run, failed: false) }
                return
            }
            // LAN piece 2：按本轮的路验 epoch（LAN 轮次验 lanEpoch）。
            guard self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                self.queue.async { self.abandonDiaryRun(run, failed: false) }
                return
            }
            self.queue.async {
                // 收尾前再验一次任务身份；不符即旧任务，须中止本轮而不
                // 是静默 return（同拉取回包守卫：否则在途标志不清、状
                // 态卡在同步中）。
                guard self.diaryRuns[run.accountId] === run,
                      self.diarySyncIdentity[run.accountId] == run.identity,
                      self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "diary finish discarded, stale run identity, abandoning sync")
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // 退出清理代次：收尾写盘前再验一次——主线程守卫在退出前跑过
                // 时，提交块仍可能排在清理之后，不得重建已清缓存。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // 收尾前捞出全部本地独有篇，finalize／cleanup 跳过不删：
                // ① deviceOnly／localOrigin 篇（片5）——三条同步路都不推
                // deviceOnly 篇（WebDAV 推阶段过滤、iCloud recordForPublish
                // 拦、LAN 下发过滤），localOrigin 篇（游客并入／导入）也
                // 可能还没推到对端，拉回集合里没有它们不等于已删；
                // ② LAN 篇（LAN piece 2）——云端／iCloud 没给的 lan 条目
                // 同理；LAN 收尾不用捞（拉回集合本身就含 lan 条目），
                // iCloud 推阶段会把 lan 条目推上 zone、正常在拉回集合里，
                // 这里只是兜底。已与云端 id 对账且云端版本轮已拉到的
                // lan 副本是陈旧副本，不保留（云端版为准）。
                let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                // MCP 止血：保留集扩到收藏／上锁／暗格本地副本
                // （protectedLocalEntries）——同步清理不删它们，
                // 不发 PUT、不删服务器，长期收编清源另批。
                var preservedIds = Set(
                    BearyEntrySyncStore.protectedLocalEntries(accountId: run.accountId)
                        .compactMap { $0.id })
                if run.transportKind != .lan {
                    for entry in BearyLANIdMap.localLanEntries(accountId: run.accountId) {
                        guard let id = entry.id else { continue }
                        if let cloudId = BearyLANIdMap.cloudId(forLanId: id, accountId: run.accountId),
                           fetchedIds.contains(cloudId) {
                            continue
                        }
                        preservedIds.insert(id)
                    }
                }
                // 待确认恢复篇是保留篇：远端还没确认恢复（拉回集合
                // 没有它）不等于已删，finalize 不许把本机恢复篇掉。
                preservedIds.formUnion(BearyTombstoneStore.ids(.restore, accountId: run.accountId))
                preservedIds.subtract(fetchedIds)
                // 提交守卫：拉取开始后发生过本地写盘（发布/编辑/删帖/日加载写透），
                // 旧快照已过期——跳过本次提交保旧盘（不丢新发布、不复活已删帖），
                // 不记已同步，下次 kick 重跑；无基线记录时不拦截（只走正常提交）。
                if let start = self.diarySyncStartSequence[run.accountId], start != self.diaryWriteSequence {
                    // r17-C2：写盘守卫挡下的提交同样是中断——旧盘仍是上一份完整版本，记 partial。
                    self.markDiaryPartial(accountId: run.accountId)
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                self.diarySyncStartSequence[run.accountId] = nil
                var ok = true
                for dayKey in run.seenDayKeys {
                    let ids = run.entryIdsByDay[dayKey] ?? Set<String>()
                    if !BearyEntrySyncStore.finalizeDay(accountId: run.accountId, dayKey: dayKey, entryIds: ids, preservedIds: preservedIds) {
                        ok = false
                        break
                    }
                }
                if ok {
                    ok = BearyEntrySyncStore.cleanupDaysNotIn(accountId: run.accountId, seenDayKeys: run.seenDayKeys, preservedIds: preservedIds)
                }
                if ok {
                    ok = self.verifyDiaryFinalState(run: run, preservedIds: preservedIds)
                }
                // 完整性标记总数含保留篇：本轮拉到数＋保留篇数（保留集
                // 已按 id 去重、且已剔除拉到集合，与 loadAllEntries 的
                // 去重计数同口径），才是读侧核对的总数；只写拉到数会
                // 让合集／搜索整体读不到账号桶。
                let completionCount = run.totalFetched + preservedIds.count
                // C3：收尾校验通过即存档完整，写完整性标记（总数 = 本轮拉到的
                // 总篇数，verifyDiaryFinalState 已核对与落盘一致）；标记写入
                // 失败同样算收尾失败（磁盘满时标记落不了盘却记 complete，会让
                // 读档方拒绝使用归档、本次启动又跳过自动同步）；任一步失败即
                // 删标记，半截盘不认完整，下次读存档回落网络重拉。
                // r17-C2：收尾成败同时记状态文件——成功记 complete，失败记 partial。
                if ok {
                    ok = BearyEntrySyncStore.writeCompletion(accountId: run.accountId, entryCount: completionCount)
                }
                if ok {
                    let saved = BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: run.accountId), status: "complete", itemCount: completionCount)
                    if run.transport is BearyLANSync {
                        run.committedLANRows = saved
                        ok = saved
                        if !saved { self.markDiaryPartial(accountId: run.accountId) }
                    }
                } else {
                    BearyEntrySyncStore.removeCompletion(accountId: run.accountId)
                    self.markDiaryPartial(accountId: run.accountId)
                }
                self.diaryRuns[run.accountId] = nil
                self.diarySyncIdentity[run.accountId] = nil
                BearyEntrySyncStore.clearDiaryProgress(accountId: run.accountId)
                if self.syncingAccountId == run.accountId { self.syncingAccountId = nil }
                if ok {
                    // 恢复传播确认：本轮拉回集合含该 id，远端已有活篇，
                    // 待确认恢复记录清掉（之后按普通篇收尾）。
                    for entryId in fetchedIds {
                        BearyTombstoneStore.clear(.restore, entryId: entryId, accountId: run.accountId)
                    }
                    // outbox 成功摘表（本地化批2支5）：本轮拉回集合
                    // 里的 save 项已确认在对端，摘掉；delete 项只摘
                    // 已不在回收站的（回收站里还有的删除传播归
                    // 回收站腿／下轮播种，不凭日记腿成功提前摘、
                    // 清掉它的失败计数）。摘空即取消退避定时器。
                    _ = BearySyncOutbox.clear(accountId: run.accountId, entryIds: fetchedIds, op: .save)
                    let trashIds = Set((BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? []).map { $0.id })
                    let settledDeletes = Set(BearySyncOutbox.load(accountId: run.accountId)
                        .filter { $0.op == .delete && !trashIds.contains($0.entryId) }
                        .map { $0.entryId })
                    if BearySyncOutbox.clear(accountId: run.accountId, entryIds: settledDeletes, op: .delete) {
                        self.outboxRetryWorkItems[run.accountId]?.cancel()
                        self.outboxRetryWorkItems[run.accountId] = nil
                    }
                    // 剩余 save 项处置（2026-12-19 真机假成功）：此前
                    // 剩余项静默留表、状态却记 synced，用户只看到
                    // 「几篇等待同步」还在、无失败原因。已不在本地
                    // 待推集合（localOnly 非只留本机）的残留项摘表
                    // 自愈；仍在本地待推却未被拉回确认的记失败态
                    // ＋通用原因，失败行显示、退避后自动重跑。
                    // publish 优先级 failed 高于 synced；此处不设
                    // syncedAccountIdThisLaunch，非手动 kick／退避
                    // 定时器才能重跑（手动 force 本就先清该标记）。
                    let remainingSaveIds = Set(BearySyncOutbox.load(accountId: run.accountId)
                        .filter { $0.op == .save }.map { $0.entryId })
                    let localPendingIds = Set(BearyEntrySyncStore.localOnlyEntries(accountId: run.accountId)
                        .filter { $0.isSyncable && !$0.isSample }.compactMap { $0.id })
                    let disposition = BearySyncOutbox.remainingSaveDisposition(
                        remainingSaveIds: remainingSaveIds, localPendingIds: localPendingIds)
                    if !disposition.stale.isEmpty {
                        _ = BearySyncOutbox.clear(
                            accountId: run.accountId, entryIds: disposition.stale, op: .save)
                    }
                    if disposition.unconfirmed.isEmpty && run.cloudSongIncomplete {
                        // Body receipts and completion stay valid. Retry songs from the
                        // sidecar on the next kick without manufacturing a body save.
                        self.syncedAccountIdThisLaunch = nil
                        self.diaryFailedAccountId = run.accountId
                        self.diaryFailureReasonText = NSLocalizedString(
                            "settings.sync.failure_reason_generic", comment: "")
                    } else if disposition.unconfirmed.isEmpty {
                        self.diaryFailedAccountId = nil
                        self.diaryFailureReasonText = nil
                        self.syncedAccountIdThisLaunch = run.accountId
                    } else {
                        self.diaryFailedAccountId = run.accountId
                        self.diaryFailureReasonText = NSLocalizedString(
                            "settings.sync.failure_reason_generic", comment: "")
                        let nowMs = Date.nowMs
                        if let retryAtMs = BearySyncOutbox.recordFailure(
                            accountId: run.accountId, entryIds: disposition.unconfirmed,
                            error: "diary save not confirmed by fetch",
                            nowMs: nowMs, jitterUnit: Double.random(in: 0...1),
                            clearBlockedReason: false).automaticRetryAtMs,
                           retryAtMs != Int.max,
                           !BearySyncOutbox.load(accountId: run.accountId).contains(where: {
                               disposition.unconfirmed.contains($0.entryId)
                                   && $0.blockedReason != nil
                           }) {
                            self.scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                        }
                    }
                    // fetchedIds has no pre-GET intent or version. Only the pinned refetch may dequeue.
                } else {
                    self.diaryFailedAccountId = run.accountId
                }
                self.publishCombinedSyncState(for: run.accountId)
            }
        }
    }

    /// 最终完整性校验：收尾后重读见日文件，拉到的 id 须全在，
    /// 多出的只能是保留篇（本地独有／LAN，finalize 跳过不删）；
    /// 总数 = 拉到数＋见日保留篇数。
    func verifyDiaryFinalState(run: DiarySyncRun, preservedIds: Set<String> = []) -> Bool {
        var total = 0
        var preservedInSeenDays = 0
        for dayKey in run.seenDayKeys {
            guard let entries = BearyEntrySyncStore.loadDay(accountId: run.accountId, dayKey: dayKey) else { return false }
            let ids = Set(entries.compactMap { $0.id })
            let fetched = run.entryIdsByDay[dayKey] ?? Set<String>()
            guard fetched.isSubset(of: ids) else { return false }
            guard ids.subtracting(fetched).isSubset(of: preservedIds) else { return false }
            preservedInSeenDays += ids.subtracting(fetched).count
            total += entries.count
        }
        return total == run.totalFetched + preservedInSeenDays
    }

    /// 中止一次日记同步：清在途标志与运行态。failed=true 记失败态（设置页可见，
    /// 下次 kick 重跑，进度文件保留可续跑）；failed=false 是陈旧任务丢弃，
    /// 不记失败态。已落盘的页是有效服务端数据的 additive 合并，保留。
    /// 调用方须在同步串行队列上；非当前任务（已被新一轮替换）时不做任何事。
    func abandonDiaryRun(_ run: DiarySyncRun, failed: Bool, reason: String? = nil,
                         failure: BearySyncFailure? = nil) {
        guard diaryRuns[run.accountId] === run else { return }
        diaryWatchdogWorkItems[run.accountId]?.cancel()
        diaryWatchdogWorkItems[run.accountId] = nil
        if failed, let reason { diaryFailureReasonText = reason }
        diaryRuns[run.accountId] = nil
        diarySyncIdentity[run.accountId] = nil
        diarySyncStartSequence[run.accountId] = nil
        if syncingAccountId == run.accountId { syncingAccountId = nil }
        if failed {
            diaryFailedAccountId = run.accountId
            // r17-C2：分页/写盘中断记 partial（盘上是上一份完整版本，仍可读）。
            self.markDiaryPartial(accountId: run.accountId)
            // outbox 失败记账＋退避定时器（本地化批2支5）：全表
            // attempts+1、排下次重试时刻并落盘，到期自动再 kick，
            // 不再只等回前台／下拉。表空（纯拉取失败、无脏篇）不
            // 设定时器，维持 kick 驱动的旧口径。
            // 分类失败按类记账：空间满停自动重试（blocked 带
            // 路后缀，另一条路不受牵连）；限流认 retryAfter
            // 下限；附件缺失／部分失败只记逐条失败的 id，
            // 不牵连全表；暂停确认不记账（指纹门本身拦路，
            // 确认后照常跑）。发送 delegate 已逐条记过的
            // （alreadyRecordedInOutbox）不再重复记，只按
            // 表里现成的下次重试时刻排定时器。
            let nowMs = Date.nowMs
            let roadKey = run.transportKind == .lan ? "lan" : "icloud"
            if let failure, failure.delegateOutboxHandled {
                // Delegate already classified each record. Incomplete disk
                // receipts are not reported as recorded, nor are successful
                // classifications counted twice. Use its real computed
                // retry time even if the retry metadata could not be saved.
                if let retryAtMs = failure.delegateRetryAtMs {
                    scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                }
            } else if let failure, failure.alreadyRecordedInOutbox {
                let ids = Set(failure.failedEntryIds)
                let pending = BearySyncOutbox.load(accountId: run.accountId)
                    .filter { ids.isEmpty || ids.contains($0.entryId) }
                if let retryAtMs = pending
                    .filter({ $0.blockedReason == nil && $0.attempts > 0 })
                    .map({ $0.nextRetryAtMs }).min() {
                    scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                }
            } else if let failure {
                switch failure.kind {
                case .storageFull:
                    _ = BearySyncOutbox.recordFailure(
                        accountId: run.accountId,
                        entryIds: failure.failedEntryIds.isEmpty
                            ? nil : Set(failure.failedEntryIds),
                        error: "sync storage full",
                        nowMs: nowMs, jitterUnit: Double.random(in: 0...1),
                        blockedReason: "storageFull:" + roadKey)
                case .paused:
                    break
                case .throttled:
                    if let retryAtMs = BearySyncOutbox.recordFailure(
                        accountId: run.accountId, error: "sync throttled",
                        nowMs: nowMs, jitterUnit: Double.random(in: 0...1),
                        minimumDelaySeconds: failure.retryAfterSeconds).automaticRetryAtMs,
                       retryAtMs != Int.max {
                        scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                    }
                case .assetMissing, .partial:
                    if !failure.failedEntryIds.isEmpty,
                       let retryAtMs = BearySyncOutbox.recordFailure(
                        accountId: run.accountId,
                        entryIds: Set(failure.failedEntryIds),
                        error: "sync partial failure",
                        nowMs: nowMs, jitterUnit: Double.random(in: 0...1)).automaticRetryAtMs,
                       retryAtMs != Int.max {
                        scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                    }
                case .unreachable:
                    if let retryAtMs = BearySyncOutbox.recordFailure(
                        accountId: run.accountId, error: "diary sync round failed",
                        nowMs: nowMs, jitterUnit: Double.random(in: 0...1)).automaticRetryAtMs,
                       retryAtMs != Int.max {
                        scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
                    }
                }
            } else if let retryAtMs = BearySyncOutbox.recordFailure(
                accountId: run.accountId, error: "diary sync round failed",
                nowMs: nowMs, jitterUnit: Double.random(in: 0...1)).automaticRetryAtMs,
                      retryAtMs != Int.max {
                scheduleOutboxRetry(accountId: run.accountId, atMs: retryAtMs)
            }
        }
        publishCombinedSyncState(for: run.accountId)
    }
}
