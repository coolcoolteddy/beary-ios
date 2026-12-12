import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：日记腿分页／收尾（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 第四轮增量 01：分批持久化翻页——每页拉完即按日并入落盘，不攒全量
    /// 进内存，不设页数/篇数上限；满页但游标未前进即中止，防服务端循环。
    func fetchDiaryPage(run: DiarySyncRun) {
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
                      self.identityMatches(run.identity, kind: run.transportKind) else {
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
                case .failure:
                    // 静默中止：只记失败态供设置页展示，不弹提示，下次触发重跑；
                    // 已落盘的有效页保留，进度文件在，下次 kick 可续跑。
                    self.abandonDiaryRun(run, failed: true)
                case .success(let list):
                    // 第四轮增量 04：entries 缺字段绝不能等同于空列表——服务端
                    // 恒下发数组（worker listPayload），nil 说明回包形状异常，
                    // 中止本次同步并记失败态，不清缓存、不记已同步。
                    guard let page = list.entries else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "diary page entries missing, aborting sync")
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    let grouped = BearyEntrySyncStore.groupByDay(page)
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
                    guard BearyEntrySyncStore.mergeDayPage(accountId: run.accountId, grouped: grouped.grouped) else {
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    run.pageCount += 1
                    run.totalFetched += page.count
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
                        if !BearyEntrySyncStore.saveDiaryProgress(accountId: run.accountId, progress: run.progressSnapshot(writeSequence: self.diaryWriteSequence)) {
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
            guard self.identityMatches(run.identity, kind: run.transportKind) else {
                self.queue.async { self.abandonDiaryRun(run, failed: false) }
                return
            }
            self.queue.async {
                // 收尾前再验一次任务身份；不符即旧任务，须中止本轮而不
                // 是静默 return（同拉取回包守卫：否则在途标志不清、状
                // 态卡在同步中）。
                guard self.diaryRuns[run.accountId] === run,
                      self.diarySyncIdentity[run.accountId] == run.identity else {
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
                // LAN piece 2：云端／iCloud 收尾前捞出本地 lan 条目——finalize 与
                // cleanup 只认本轮拉到的集合，云端／iCloud 没给的 lan 条目会被删掉；
                // 校验通过后再插回（见本函数尾部的 reinsertPreservedLanEntries）。
                // LAN 收尾不用捞：LAN 拉回的集合本身就含 lan 条目。
                // iCloud 轮次的推阶段会把 lan 条目推上 zone，正常在拉回集合里，
                // 这里只是兜底（推阶段跳过的篇不被收尾误删）。
                let preservedLanEntries = run.transportKind != .lan
                    ? BearyLANIdMap.localLanEntries(accountId: run.accountId) : []
                // WebDAV：收尾前捞出本地 deviceOnly 条目——WebDAV 传输层永不
                // 推 deviceOnly 篇，finalize 只认本轮拉到的集合，没推的篇会被
                // 删掉；校验通过后再插回（见本函数尾部的
                // reinsertPreservedDeviceOnlyEntries）。只有 WebDAV 轮次要捞：
                // LAN／iCloud 轮次的推阶段不拦 deviceOnly。
                let preservedDeviceOnlyEntries = run.transportKind == .webdav
                    ? self.localDeviceOnlyEntries(accountId: run.accountId) : []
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
                    if !BearyEntrySyncStore.finalizeDay(accountId: run.accountId, dayKey: dayKey, entryIds: ids) {
                        ok = false
                        break
                    }
                }
                if ok {
                    ok = BearyEntrySyncStore.cleanupDaysNotIn(accountId: run.accountId, seenDayKeys: run.seenDayKeys)
                }
                if ok {
                    ok = self.verifyDiaryFinalState(run: run)
                }
                // C3：收尾校验通过即存档完整，写完整性标记（总数 = 本轮拉到的
                // 总篇数，verifyDiaryFinalState 已核对与落盘一致）；标记写入
                // 失败同样算收尾失败（磁盘满时标记落不了盘却记 complete，会让
                // 读档方拒绝使用归档、本次启动又跳过自动同步）；任一步失败即
                // 删标记，半截盘不认完整，下次读存档回落网络重拉。
                // r17-C2：收尾成败同时记状态文件——成功记 complete，失败记 partial。
                if ok {
                    ok = BearyEntrySyncStore.writeCompletion(accountId: run.accountId, entryCount: run.totalFetched)
                }
                if ok {
                    _ = BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: run.accountId), status: "complete", itemCount: run.totalFetched)
                } else {
                    BearyEntrySyncStore.removeCompletion(accountId: run.accountId)
                    self.markDiaryPartial(accountId: run.accountId)
                }
                self.diaryRuns[run.accountId] = nil
                self.diarySyncIdentity[run.accountId] = nil
                BearyEntrySyncStore.clearDiaryProgress(accountId: run.accountId)
                if self.syncingAccountId == run.accountId { self.syncingAccountId = nil }
                if ok {
                    self.diaryFailedAccountId = nil
                    self.syncedAccountIdThisLaunch = run.accountId
                    // 发布后补拉待办：本轮全量同步已拉回的篇不再待补拉——
                    // 把已在拉到集合里的待办摘掉（“同步中”后缀随之清掉，
                    // 不等下次 kick 的重拉）；本轮没拉到的待办留待重拉。
                    let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                    if !fetchedIds.isEmpty {
                        var pending = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: run.accountId)
                        let before = pending.count
                        pending.removeAll { fetchedIds.contains($0.entryId) }
                        if pending.count != before {
                            _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: run.accountId, items: pending)
                            self.publishPendingRefetch(accountId: run.accountId)
                        }
                    }
                } else {
                    self.diaryFailedAccountId = run.accountId
                }
                // LAN piece 2：收尾（无论成败）后把云端／iCloud 收尾前捞出的 lan 条目
                // 插回——finalize/cleanup 只认本轮拉到的集合，没给的 lan 条目会被
                // 删掉；插回时跳过已在拉到集合里的云端 id（陈旧 lan 副本不复活）。
                // 失败轮次也插回：lan 条目在收尾失败时同样不能丢，下次 kick 仍会重拉。
                if run.transportKind != .lan, !preservedLanEntries.isEmpty {
                    let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                    self.reinsertPreservedLanEntries(preservedLanEntries, accountId: run.accountId, fetchedIds: fetchedIds)
                }
                // WebDAV：收尾（无论成败）后把捞出的 deviceOnly 条目插回——
                // 传输层没推它们，finalize/cleanup 会把它们当已删；插回时跳过
                // 已在拉到集合里的 id（对端已有的副本优先，不复活旧本）。
                // 标记不用另写：插回走 saveDay，标记数随该日篇数差自动维护。
                if run.transportKind == .webdav, !preservedDeviceOnlyEntries.isEmpty {
                    let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                    self.reinsertPreservedDeviceOnlyEntries(preservedDeviceOnlyEntries, accountId: run.accountId, fetchedIds: fetchedIds)
                }
                // LAN piece 2：云端轮次收尾成功——轮到 reconciler 把 lan 条目
                // 用原 client_req 重发云端、拿云端 id（见 BearyLANReconciler）。
                // iCloud 轮次不触发：reconciler 会把 lan 条目重发服务器，zone
                // 里旧的 lan-id 记录随即成孤儿、下一轮拉回后与云端 id 的副本
                // 重复（同一篇出现两次）。
                if ok && run.transportKind == .cloud {
                    BearySyncRouter.onCloudDiaryRoundFinished?(run.accountId)
                }
                self.publishCombinedSyncState(for: run.accountId)
            }
        }
    }

    /// 最终完整性校验：收尾后重读见日文件，条数与 id 集合须与本次拉到的完全一致。
    func verifyDiaryFinalState(run: DiarySyncRun) -> Bool {
        var total = 0
        for dayKey in run.seenDayKeys {
            guard let entries = BearyEntrySyncStore.loadDay(accountId: run.accountId, dayKey: dayKey) else { return false }
            let ids = Set(entries.compactMap { $0.id })
            guard ids == (run.entryIdsByDay[dayKey] ?? Set<String>()) else { return false }
            total += entries.count
        }
        return total == run.totalFetched
    }

    /// 中止一次日记同步：清在途标志与运行态。failed=true 记失败态（设置页可见，
    /// 下次 kick 重跑，进度文件保留可续跑）；failed=false 是陈旧任务丢弃，
    /// 不记失败态。已落盘的页是有效服务端数据的 additive 合并，保留。
    /// 调用方须在同步串行队列上；非当前任务（已被新一轮替换）时不做任何事。
    func abandonDiaryRun(_ run: DiarySyncRun, failed: Bool) {
        guard diaryRuns[run.accountId] === run else { return }
        diaryRuns[run.accountId] = nil
        diarySyncIdentity[run.accountId] = nil
        diarySyncStartSequence[run.accountId] = nil
        if syncingAccountId == run.accountId { syncingAccountId = nil }
        if failed {
            diaryFailedAccountId = run.accountId
            // r17-C2：分页/写盘中断记 partial（盘上是上一份完整版本，仍可读）。
            self.markDiaryPartial(accountId: run.accountId)
        }
        publishCombinedSyncState(for: run.accountId)
    }
}
