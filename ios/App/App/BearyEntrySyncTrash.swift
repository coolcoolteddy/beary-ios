import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：回收站腿分页／收尾（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 回收站翻页链（第四轮增量 01：分批持久化——每页拉完即并入 trash.json，
    /// 不攒全量进内存，不设页数/篇数上限；与日记腿同款失败口径：任一页失败、
    /// 游标缺失即中止记失败态，已落盘的有效页保留，下次触发重跑）。
    /// R16-13：TrashPage 解码器已收紧——items / hasMore 缺失即抛解码失败，
    /// 经 request 走 .failure(.decoding) 到本函数的 .failure 分支静默中止
    /// 记失败态，不再把异常回包当成“回收站为空”覆写本地快照；服务端恒下发
    /// 两字段（worker GET /beary/api/trash），缺失只会是回包形状异常。
    func fetchTrashPage(run: TrashSyncRun) {
        let session = SessionManager.shared.currentSessionGeneration
        let auth = SessionManager.shared.currentAuthEpoch
        let ticket = BearyLocalClearDurableState.captureLocalMutation()
        fetchTrashPageEntries(run: run) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                // 第四轮增量 11：回包先验任务身份——旧任务回包一律丢弃。
                // LAN piece 2：按本轮的路验 epoch（见 identityMatches）。
                // 丢弃时必须中止本轮（同日记腿）：静默 return 会让回收站
                // 腿永远卡在同步中、状态永远到不了已同步。
                guard self.trashRuns[run.accountId] === run,
                      self.trashSyncIdentity[run.accountId] == run.identity,
                      session == SessionManager.shared.currentSessionGeneration,
                      auth == SessionManager.shared.currentAuthEpoch,
                      BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                      self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "trash page reply discarded, stale run identity, abandoning sync")
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // 退出清理代次：快照已在退出时被清掉——本轮回包不得再写盘
                // 重建，丢弃旧任务（不记失败态，下次 kick 重跑）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                switch result {
                case .failure(let error):
                    // 中止记失败态＋大白话原因供同步页展示，不弹提示，下次触发重跑。
                    self.abandonTrashRun(run, failed: true,
                                         reason: Self.plainSyncFailureReason(error, kind: run.transportKind))
                case .success(let page):
                    // LAN piece 2：已调和过的 lan id 先改写成云端 id 再合并，
                    // 免得 peer 的陈旧 lan 副本与云端副本并存。
                    // 彻底删除墓碑过滤：远端 trash 旧副本不进合并与
                    // 收尾集合（否则 finalize 计数对不上或条目回桶）。
                    let purgedIds = BearyTombstoneStore.ids(.purge, accountId: run.accountId)
                    let items = BearyLANIdMap.resolvedTrashItems(page.items, accountId: run.accountId)
                        .filter { !purgedIds.contains($0.id) }
                    // 审计新一轮 #4：写盘代际守卫与读-改-写同锁——锁外的预检拦不住
                    // 检查与写盘之间的主线程删帖进桶（旧快照会覆盖刚进桶的条目），
                    // 故基线直接传进 store，锁内验代际：过期报 stale 按过期放弃，
                    // 写盘失败报 failed 记失败态。无基线记录时不拦截（只走正常提交）。
                    let mergeOutcome = BearyTrashSyncStore.mergeTrashPage(accountId: run.accountId, items: items, unchangedSince: self.trashSyncStartSequence[run.accountId])
                    if mergeOutcome == .stale {
                        self.abandonTrashRun(run, failed: false)
                        return
                    }
                    guard mergeOutcome == .done else {
                        self.abandonTrashRun(run, failed: true)
                        return
                    }
                    run.pageCount += 1
                    run.totalFetched += items.count
                    for item in items { run.seenIds.insert(item.id) }
                    if items.count < 50 {
                        self.finishTrashRun(run)
                    } else if let last = items.last, let lastDeletedAt = last.deletedAt {
                        // 无进展保护：满页但游标与本页入参相同，服务端在原地打转。
                        if run.before == "\(lastDeletedAt)" && run.beforeId == last.id {
                            BearyLog.debug(tag: "BearyEntrySync", message: "trash page cursor did not advance, aborting sync")
                            self.abandonTrashRun(run, failed: true)
                            return
                        }
                        run.before = "\(lastDeletedAt)"
                        run.beforeId = last.id
                        if !BearyTrashSyncStore.saveTrashProgress(accountId: run.accountId, progress: run.progressSnapshot(writeSequence: BearyTrashSyncStore.currentWriteSequence())) {
                            BearyLog.debug(tag: "BearyEntrySync", message: "trash progress save failed, resume unavailable")
                        }
                        self.fetchTrashPage(run: run)
                    } else {
                        // 满页却无游标（末条缺 deletedAt）：无法续翻，中止记失败态。
                        BearyLog.debug(tag: "BearyEntrySync", message: "trash page has no cursor for next page, aborting sync")
                        self.abandonTrashRun(run, failed: true)
                    }
                }
            }
        }
    }

    /// 收尾（第四轮增量 01）：把 trash.json 重写为本次拉到的精确集合、再做
    /// 完整性校验；任一步失败即不记已同步、记失败态。收尾前在主线程做账号
    /// 守卫、再验一次 epoch 与任务代次。
    func finishTrashRun(_ run: TrashSyncRun) {
        // 代际守卫（同日记腿）：登出/切号后到达的旧同步不提交。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard Self.accountMatchesCurrentUser(run.accountId) else {
                self.queue.async { self.abandonTrashRun(run, failed: false) }
                return
            }
            // LAN piece 2：按本轮的路验 epoch（LAN 轮次验 lanEpoch）。
            guard self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                self.queue.async { self.abandonTrashRun(run, failed: false) }
                return
            }
            self.queue.async {
                // 收尾前再验一次任务身份；不符即旧任务，须中止本轮而不
                // 是静默 return（同日记腿收尾守卫）。
                guard self.trashRuns[run.accountId] === run,
                      self.trashSyncIdentity[run.accountId] == run.identity,
                      self.identityMatches(run.identity, kind: run.transportKind, transport: run.transport) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "trash finish discarded, stale run identity, abandoning sync")
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // 退出清理代次：收尾写盘前再验一次（同日记腿）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // LAN piece 2：同日记腿——云端／iCloud 收尾前捞出本地 lan 回收站条目
                // （finalize 只认本轮拉到的集合，没给的 lan 条目会被删掉）。
                let preservedLanTrashItems = run.transportKind != .lan
                    ? (BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? []).filter { BearyLANIdMap.isLanId($0.id) }
                    : []
                // 只留本机／本地独有回收站条目服务端没有，拉回集合
                // 里永远没有它：收尾前捞出、收尾后插回，免得
                // finalize 把它当已恢复清掉（游客并入的回收站与
                // localOrigin 篇删除进桶都靠这条保留）。
                // 带完整快照的条目是本地先写的墓碑（删除先落本地、
                // 传播未确认）：远端集合里还没有它不等于已恢复，
                // 收尾保留，传播确认后远端版合并进来自然去快照。
                let preservedDeviceOnlyTrashItems = (BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? [])
                    .filter { $0.isDeviceOnly || $0.isLocalOrigin || $0.entrySnapshot != nil }
                // 5-26 提交守卫（与日记腿同款）：拉取开始后发生过回收站写盘
                // （删帖进桶 prependDeleted、恢复/彻底删除、静默刷新对齐均经
                // saveAll 记代际），旧快照已过期——跳过本次提交保旧盘
                // （不抹掉同步途中删帖进桶的记录），不记已同步，下次 kick
                // 重跑；无基线记录时不拦截（只走正常提交）。
                // 审计新一轮 #4：代际检查须与收尾的读-改-写同锁——收尾是过滤型
                // 写盘，锁外预检拦不住的窗口会把同步途中删帖进桶的条目滤掉，
                // 故基线传进 store 锁内验（stale 按过期放弃，failed 记失败态）。
                let baseline = self.trashSyncStartSequence[run.accountId]
                self.trashSyncStartSequence[run.accountId] = nil
                let finalizeOutcome = BearyTrashSyncStore.finalizeTrash(accountId: run.accountId, seenIds: run.seenIds, unchangedSince: baseline)
                if finalizeOutcome == .stale {
                    // r17-C2：写盘守卫挡下的提交同样是中断——旧桶仍是上一份完整版本，记 partial。
                    self.markTrashPartial(accountId: run.accountId)
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                var ok = (finalizeOutcome == .done)
                if ok {
                    ok = self.verifyTrashFinalState(run: run)
                }
                // r17-C2：收尾成败同时记状态文件——成功记 complete，失败记 partial。
                if ok {
                    let saved = BearySyncStateStore.save(stateURL: BearyTrashSyncStore.stateFileURL(accountId: run.accountId), status: "complete", itemCount: run.totalFetched)
                    if run.transport is BearyLANSync {
                        run.committedLANRows = saved
                        ok = saved
                        if !saved { self.markTrashPartial(accountId: run.accountId) }
                    }
                } else {
                    self.markTrashPartial(accountId: run.accountId)
                }
                self.trashRuns[run.accountId] = nil
                self.trashSyncIdentity[run.accountId] = nil
                BearyTrashSyncStore.clearTrashProgress(accountId: run.accountId)
                if self.trashSyncingAccountId == run.accountId { self.trashSyncingAccountId = nil }
                if ok {
                    self.trashFailedAccountId = nil
                    self.trashFailureReasonText = nil
                    self.trashSyncedAccountIdThisLaunch = run.accountId
                } else {
                    self.trashFailedAccountId = run.accountId
                }
                // LAN piece 2：同日记腿——收尾（无论成败）后把捞出的 lan
                // 回收站条目插回；已在拉到集合里的云端 id 对应的陈旧 lan
                // 副本不复活。
                if run.transportKind != .lan, !preservedLanTrashItems.isEmpty {
                    self.reinsertPreservedLanTrashItems(preservedLanTrashItems, accountId: run.accountId, fetchedIds: run.seenIds)
                }
                if !preservedDeviceOnlyTrashItems.isEmpty {
                    var items = BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? []
                    let existingIds = Set(items.map { $0.id })
                    let missing = preservedDeviceOnlyTrashItems.filter { !existingIds.contains($0.id) }
                    if !missing.isEmpty {
                        items.append(contentsOf: missing)
                        items.sort { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
                        _ = BearyTrashSyncStore.saveAll(accountId: run.accountId, items: items)
                    }
                }
                self.publishCombinedSyncState(for: run.accountId)
            }
        }
    }

    /// 最终完整性校验：收尾后重读 trash.json，条数与 id 集合须与本次拉到的完全一致。
    func verifyTrashFinalState(run: TrashSyncRun) -> Bool {
        guard let items = BearyTrashSyncStore.loadAll(accountId: run.accountId) else { return false }
        let ids = Set(items.map { $0.id })
        return ids == run.seenIds && items.count == run.totalFetched
    }

    /// 中止一次回收站同步：清在途标志与运行态（口径同日记腿 abandonDiaryRun）。
    /// 调用方须在同步串行队列上；非当前任务时不做任何事。
    func abandonTrashRun(_ run: TrashSyncRun, failed: Bool, reason: String? = nil) {
        guard trashRuns[run.accountId] === run else { return }
        trashWatchdogWorkItems[run.accountId]?.cancel()
        trashWatchdogWorkItems[run.accountId] = nil
        if failed, let reason { trashFailureReasonText = reason }
        trashRuns[run.accountId] = nil
        trashSyncIdentity[run.accountId] = nil
        trashSyncStartSequence[run.accountId] = nil
        if trashSyncingAccountId == run.accountId { trashSyncingAccountId = nil }
        if failed {
            trashFailedAccountId = run.accountId
            // r17-C2：分页/写盘中断记 partial（桶里是上一份完整版本，仍可读）。
            self.markTrashPartial(accountId: run.accountId)
        }
        publishCombinedSyncState(for: run.accountId)
    }
}
