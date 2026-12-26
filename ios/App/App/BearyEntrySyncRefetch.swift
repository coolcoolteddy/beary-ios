import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：发布后补拉待办（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 该日是否有发布后补拉待办（落盘前不把这篇当作不存在）。
    /// 账号绑定：切号后旧账号的集合不再生效，新账号由 kick 时重推。
    func hasPendingRefetch(dayKey: String) -> Bool {
        guard pendingRefetchAccountId == SessionManager.shared.currentUser?.id else { return false }
        return pendingRefetchDayKeys.contains(dayKey)
    }

    /// 退出/401 清理某账号快照时调：先令该账号排队写盘失效，再删文件
    /// （调用方 SessionManager.purgeLocalSnapshots，须在删文件前调）。
    func bumpPurgeGeneration(forAccountId accountId: Int) {
        purgeGenerationLock.lock()
        BearyPeoplePublicationFence.shared.retirePreparedRow()
        purgeGenerationByAccount[accountId, default: 0] += 1
        purgeGenerationLock.unlock()
    }

    /// 当前清理代次（投递/回调守卫读；任意线程可调，锁保护）。
    func purgeGeneration(forAccountId accountId: Int) -> Int {
        purgeGenerationLock.lock()
        defer { purgeGenerationLock.unlock() }
        return purgeGenerationByAccount[accountId, default: 0]
    }

    /// 补拉失败记待办：入队 + 推主线程快照（时间线标“同步中”）。
    /// 待办文件读写走同步串行队列（与落盘写同一队列，不另起锁）。
    func enqueuePendingRefetch(entryId: String, accountId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            // 待发布回取的当日桶 key：按查看设备时区（与时间线 device-today 一致）。
            let dayKey = BearyBeijingDay.dayKey(ofMs: Date.nowMs, tzName: TimeZone.current.identifier) ?? ""
            if BearyEntrySyncStore.addPendingPublishRefetch(accountId: accountId, entryId: entryId, dayKey: dayKey) {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch enqueued account=%d entry=%@", accountId, entryId)
            } else {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch enqueue failed account=%d entry=%@", accountId, entryId)
            }
            self.publishPendingRefetch(accountId: accountId)
        }
    }

    /// 补拉落盘成功摘待办：摘队 + 推主线程快照（时间线清“同步中”并重拉该日）。
    func dequeuePendingRefetch(entryId: String, accountId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            _ = BearyEntrySyncStore.removePendingPublishRefetch(accountId: accountId, entryId: entryId)
            self.publishPendingRefetch(accountId: accountId)
        }
    }

    /// 待办文件变了之后同步主线程快照（只在同步串行队列上调）：读盘取当日
    /// 集合，变了才更新并广播——只广播变了的日：新出现的日（resolved=false）
    /// 与刚清干净的日（resolved=true）；attempts 自增不广播，不扰动时间线。
    func publishPendingRefetch(accountId: Int) {
        let items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        let dayKeys = Set(items.map { $0.dayKey })
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            let oldKeys = self.pendingRefetchAccountId == accountId ? self.pendingRefetchDayKeys : []
            self.pendingRefetchAccountId = accountId
            self.pendingRefetchDayKeys = dayKeys
            for dayKey in oldKeys.symmetricDifference(dayKeys) {
                let resolved = !dayKeys.contains(dayKey)
                BearyBroadcast.post(name: .bearyPendingRefetchDidChange, object: nil, userInfo: ["dayKey": dayKey, "resolved": resolved])
            }
        }
    }

    /// 发布后补拉待办重拉（kick / 回前台触发点调；只在同步串行队列上调）：
    /// 按入队快照逐条单篇拉取，跑完一轮即停；在途不重复触发。
    func drainPendingRefetch(accountId: Int) {
        guard !refetchDrainingAccountIds.contains(accountId) else { return }
        let items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        guard !items.isEmpty else { return }
        refetchDrainingAccountIds.insert(accountId)
        // 退出清理代次：快照取自 kick 时，写盘前按它复核——退出后才执行的
        // 写盘一律丢弃，不重建已清缓存（与 runDiaryDiskWrite 同款）。
        drainPendingRefetchItems(items, index: 0, accountId: accountId, purgeGeneration: purgeGeneration(forAccountId: accountId))
    }

    func drainPendingRefetchItems(_ items: [BearyEntrySyncStore.PendingPublishRefetch], index: Int, accountId: Int, purgeGeneration: Int) {
        // 只在同步串行队列上调；跑完快照即清在途标志。
        guard index < items.count else {
            refetchDrainingAccountIds.remove(accountId)
            return
        }
        let item = items[index]
        fetchEntryOnRoad(id: item.entryId, accountId: accountId) { [weak self] result in
            guard let self = self else { return }
            // 账号守卫在主线程做（与 upsertPublished 同口径）；切号即停整轮。
            DispatchQueue.main.async {
                guard SessionManager.shared.currentUser?.id == accountId else {
                    self.queue.async { self.refetchDrainingAccountIds.remove(accountId) }
                    return
                }
                self.queue.async {
                    self.finishPendingRefetchItem(item, accountId: accountId, result: result, purgeGeneration: purgeGeneration)
                    self.drainPendingRefetchItems(items, index: index + 1, accountId: accountId, purgeGeneration: purgeGeneration)
                }
            }
        }
    }

    /// 单条重拉收尾（只在同步串行队列上调）：落盘成功或 404（服务端已删）
    /// 即摘待办；其他失败记一次 attempts，触顶即摘（不再无限重发）。
    /// 写盘前验退出清理代次并记写盘代际（与 runDiaryDiskWrite 同款，否
    /// 则全量同步提交守卫看不到这次写盘）。
    func finishPendingRefetchItem(_ item: BearyEntrySyncStore.PendingPublishRefetch, accountId: Int, result: Result<Entry, APIError>, purgeGeneration: Int) {
        var items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        // 该条可能已被 upsertPublished 成功分支摘掉——不在队里即跳过。
        guard let idx = items.firstIndex(where: { $0.entryId == item.entryId }) else { return }
        switch result {
        case .success(let entry):
            guard purgeGeneration == self.purgeGeneration(forAccountId: accountId) else { return }
            diaryWriteSequence += 1
            if BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) {
                items.remove(at: idx)
                _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
                publishPendingRefetch(accountId: accountId)
            } else {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch upsert failed account=%d entry=%@", accountId, item.entryId)
                bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
            }
        case .failure(let error):
            if case .notFound = error {
                // LAN piece 2：lan id 在云端 404 不代表已删——云端根本没有
                // 这个 id（只在 peer 上）；记一次 attempts 留待重拉，满了
                // 再摘（下次全量同步仍会从 peer 拉回）。
                if BearyLANIdMap.isLanId(item.entryId) {
                    bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
                } else {
                    items.remove(at: idx)
                    _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
                    publishPendingRefetch(accountId: accountId)
                }
            } else {
                bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
            }
        }
    }

    /// 单条重拉失败记一次 attempts（只在同步串行队列上调）：触顶即摘待办，
    /// 不再无限重发（下次全量同步仍会拉回）；未触顶只存盘、不广播。
    func bumpPendingRefetchAttempt(items: inout [BearyEntrySyncStore.PendingPublishRefetch], index: Int, accountId: Int) {
        items[index].attempts += 1
        if items[index].attempts >= BearyEntrySyncStore.publishRefetchMaxAttempts {
            BearyLog.debug(tag: "BearyEntrySync", "pending refetch attempts exhausted account=%d entry=%@", accountId, items[index].entryId)
            items.remove(at: index)
        }
        _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
        publishPendingRefetch(accountId: accountId)
    }
}
