import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：写盘／状态发布／小工具（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 数据状态页：两腿最近一次都 complete 的时间——各腿状态文件
    /// （BearySyncStateStore，complete/partial）里的 updatedAt，取较晚者；
    /// 任一腿缺失或为 partial 时，没有确认过的整合同步时间，返回 nil。
    /// iCloud 路只认日记腿（回收站不同步，P2），日记 complete 即回时间。
    /// 只读磁盘状态文件，不碰内存同步态。同步读盘：只在后台队列或测试里调；
    /// 主线程调用方走下面的异步版。
    func lastCombinedSyncDate() -> Date? {
        // 久未同步预览：上次同步时间假成 10 天前，只改展示不写状态文件。
        if BearyDevPreviewState.staleSyncPreview {
            return Calendar.current.date(byAdding: .day, value: -10, to: Date())
        }
        guard let accountId = displayAccountId else { return nil }
        guard let diary = BearySyncStateStore.load(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId)),
              diary.status == "complete" else { return nil }
        if roadKind(for: accountId) == .iCloud {
            return Date(timeIntervalSince1970: diary.updatedAt)
        }
        guard let trash = BearySyncStateStore.load(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId)),
              trash.status == "complete" else { return nil }
        return Date(timeIntervalSince1970: max(diary.updatedAt, trash.updatedAt))
    }

    /// 异步版 lastCombinedSyncDate：两腿状态文件都在后台读，结果回主线程；
    /// 任一腿缺失／partial／读失败即回 nil（与同步版同口径；iCloud 路
    /// 只读日记腿）。
    /// 第三轮 B 项：数据状态页原来在主线程同步读两腿状态文件，改走本函数。
    func lastCombinedSyncDate(completion: @escaping (Date?) -> Void) {
        if BearyDevPreviewState.staleSyncPreview {
            let stale = Calendar.current.date(byAdding: .day, value: -10, to: Date())
            DispatchQueue.main.async { completion(stale) }
            return
        }
        guard let accountId = displayAccountId else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let iCloudOnly = roadKind(for: accountId) == .iCloud
        let group = DispatchGroup()
        var diaryDate: TimeInterval?
        var trashDate: TimeInterval?
        group.enter()
        BearySyncStateStore.loadAsync(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId)) { record in
            if let record = record, record.status == "complete" {
                diaryDate = record.updatedAt
            }
            group.leave()
        }
        if !iCloudOnly {
            group.enter()
            BearySyncStateStore.loadAsync(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId)) { record in
                if let record = record, record.status == "complete" {
                    trashDate = record.updatedAt
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard let diary = diaryDate else {
                completion(nil)
                return
            }
            if iCloudOnly {
                completion(Date(timeIntervalSince1970: diary))
                return
            }
            guard let trash = trashDate else {
                completion(nil)
                return
            }
            completion(Date(timeIntervalSince1970: max(diary, trash)))
        }
    }

    /// 主线程落盘写统一投递口：JSON 编解码 + 写盘走同步串行队列，不卡主线程；
    /// 调用方内存态已同步更新，落盘随后跟进（下次静默刷新/重跑自对齐）。
    /// 退出清理代次：投递时捕获、执行时复核——退出前已入队、退出后才执行
    /// 的写盘一律丢弃，不重建已清缓存（见 bumpPurgeGeneration）。
    func runDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            work()
        }
    }

    /// 日记落盘写投递口：与 runDiskWrite 同款走同步队列，另记写盘代际，
    /// 供全量同步提交守卫判断快照是否过期。退出清理代次同款复核。
    func runDiaryDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            self.diaryWriteSequence += 1
            work()
        }
    }

    // LAN exchanges the full purge set before fetching page one. An empty
    // exchange or an echo of settled tombstones must not retire that page.
    func runLANPurgeExchange(accountId: Int, onRetired: @escaping () -> Void,
                             _ work: @escaping (() -> Void) -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self, generation == self.purgeGeneration(forAccountId: accountId) else {
                onRetired()
                return
            }
            work { self.diaryWriteSequence += 1 }
        }
    }

    /// Transaction callers must receive failure even if local data was cleared
    /// before execution; a discarded write is not a successful commit.
    func runDiaryDiskWriteResult<T>(accountId: Int, work: @escaping () -> T,
                                    completion: @escaping (T?) -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self, generation == self.purgeGeneration(forAccountId: accountId) else {
                completion(nil)
                return
            }
            self.diaryWriteSequence += 1
            completion(work())
        }
    }

    /// 日记落盘写同步版：调用方后台串行逐篇写、需要当场知道成败时用
    /// （导入补图／空篇不占去重键都依赖写结果）。与 runDiaryDiskWrite
    /// 同队互斥、同样记写盘代际与退出清理复核；代次已变回 false 不写。
    /// 不得在同步串行队列上调用（queue.sync 等自己死锁），也不得在
    /// 主线程调用（等同步轮次会卡界面）。
    @discardableResult
    func runDiaryDiskWriteSync(accountId: Int, _ work: () -> Bool) -> Bool {
        let generation = purgeGeneration(forAccountId: accountId)
        let permit = BearyPaths.restoreAdmission.davPermit
        return queue.sync {
            guard generation == purgeGeneration(forAccountId: accountId) else { return false }
            diaryWriteSequence += 1
            return BearyPaths.restoreAdmission.carryingDAV(permit,work)
        }
    }

    /// 回收站落盘写投递口：走同步队列，不卡主线程。代际不在此记——
    /// 各回收站写入口（prependDeleted／saveAll／removeItem）已在写锁内
    /// 记一次（见 noteTrashWrite），本入口再记会重复计数（回收站页
    /// 恢复写走 runDiskWrite 同款口径，见 BearyTrashViewController）。
    /// 首个调用方：时间线删帖进桶（26-25）。
    /// 退出清理代次同款复核。
    func runTrashDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            work()
        }
    }

    /// 路的展示名（同步页状态行与失败原因共用）。
    static func roadDisplayName(_ kind: BearySyncTransportKind) -> String {
        switch kind {
        case .iCloud: return NSLocalizedString("settings.sync_status.road_icloud", comment: "")
        case .lan: return NSLocalizedString("settings.sync_status.road_lan", comment: "")
        case .webDAV: return "WebDAV"
        case .cloud: return NSLocalizedString("vault.device_only.road_server", comment: "")
        case .local: return NSLocalizedString("settings.sync_prefs.log_local", comment: "")
        }
    }

    /// 失败原因翻大白话：只说用户能懂、能行动的，不报错误码。
    /// 鉴权失败按路分：局域网是配对码不对，iCloud 是账号验证没
    /// 通过——同步没有密码，不再写账号或密码不正确。
    static func plainSyncFailureReason(_ error: APIError, kind: BearySyncTransportKind) -> String {
        let authReason = kind == .lan
            ? NSLocalizedString("settings.sync.failure_reason_pairing", comment: "")
            : NSLocalizedString("settings.sync.failure_reason_auth", comment: "")
        // 统一分类先行：限流／空间满／附件缺失／部分失败各说
        // 各的，不再全落「无法连接」；空间满按路分 iCloud 与
        // 对方设备，清理对象不同。
        if let failure = error.syncFailure {
            switch failure.kind {
            case .throttled:
                return NSLocalizedString("settings.sync.failure_reason_throttled", comment: "")
            case .storageFull:
                return kind == .lan
                    ? NSLocalizedString("settings.sync.failure_reason_storage_full_peer", comment: "")
                    : NSLocalizedString("settings.sync.failure_reason_storage_full_icloud", comment: "")
            case .assetMissing:
                return NSLocalizedString("settings.sync.failure_reason_asset_missing", comment: "")
            case .partial:
                return NSLocalizedString("settings.sync.failure_reason_partial", comment: "")
            case .unreachable:
                return NSLocalizedString("settings.sync.failure_reason_unreachable", comment: "")
            case .paused:
                return NSLocalizedString("settings.sync.failure_reason_paused", comment: "")
            }
        }
        switch error {
        case .network(let underlying):
            if let urlError = underlying as? URLError {
                switch urlError.code {
                case .timedOut:
                    return NSLocalizedString("settings.sync.failure_reason_timeout", comment: "")
                case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                     .networkConnectionLost, .dnsLookupFailed:
                    return NSLocalizedString("settings.sync.failure_reason_unreachable", comment: "")
                case .userAuthenticationRequired:
                    return authReason
                default:
                    break
                }
            }
            return NSLocalizedString("settings.sync.failure_reason_unreachable", comment: "")
        case .unauthorized, .authFailure:
            return authReason
        case .notFound:
            return NSLocalizedString("settings.sync.failure_reason_not_found", comment: "")
        case .decoding:
            return NSLocalizedString("settings.sync.failure_reason_bad_data", comment: "")
        case .http, .server:
            return NSLocalizedString("settings.sync.failure_reason_server", comment: "")
        case .cancelled:
            return NSLocalizedString("settings.sync.failure_reason_generic", comment: "")
        }
    }

    /// 腿看门狗（队列上调）：到时该腿还没收尾就判失败落终态，
    /// 迟到的回包凭任务身份校验丢弃，不会把失败态改回去。
    func scheduleDiaryWatchdog(run: DiarySyncRun) {
        diaryWatchdogWorkItems[run.accountId]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self, self.diaryRuns[run.accountId] === run else { return }
                BearyLog.debug(tag: "BearyEntrySync", message: "diary leg watchdog timeout, abandoning sync")
                self.abandonDiaryRun(run, failed: true,
                                     reason: NSLocalizedString("settings.sync.failure_reason_timeout", comment: ""))
            }
        }
        diaryWatchdogWorkItems[run.accountId] = work
        queue.asyncAfter(deadline: .now() + Self.legTimeoutSeconds, execute: work)
        testWatchdogScheduled?("diary", Self.legTimeoutSeconds)
    }

    func scheduleTrashWatchdog(run: TrashSyncRun) {
        trashWatchdogWorkItems[run.accountId]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self, self.trashRuns[run.accountId] === run else { return }
                BearyLog.debug(tag: "BearyEntrySync", message: "trash leg watchdog timeout, abandoning sync")
                self.abandonTrashRun(run, failed: true,
                                     reason: NSLocalizedString("settings.sync.failure_reason_timeout", comment: ""))
            }
        }
        trashWatchdogWorkItems[run.accountId] = work
        queue.asyncAfter(deadline: .now() + Self.legTimeoutSeconds, execute: work)
        testWatchdogScheduled?("trash", Self.legTimeoutSeconds)
    }

    /// 组合态纯判定（七条腿取较差者）：任一腿在途即同步中，
    /// 任一腿失败即失败；日记与回收站都成功且外腿无在途无失败
    /// 才已同步。iCloud 路回收站腿参与与否沿现行口径（只认日记腿
    /// 的旧注已过期——回收站腿已补齐同跑，synced 判定保留旧门：
    /// iCloud 路不要求回收站成功标记，免得旧标记缺失永不已同步）。
    static func combinedSyncState(
        diarySyncing: Bool, trashSyncing: Bool, extraSyncing: Set<BearySyncLeg>,
        diaryFailed: Bool, trashFailed: Bool, extraFailed: Set<BearySyncLeg>,
        diarySynced: Bool, trashSynced: Bool, roadKind: BearySyncTransportKind
    ) -> BearySyncState {
        if diarySyncing || trashSyncing || !extraSyncing.isEmpty {
            return .syncing
        }
        if diaryFailed || trashFailed || !extraFailed.isEmpty {
            return .failed
        }
        if diarySynced && (roadKind == .iCloud || trashSynced) {
            return .synced
        }
        return .usingLocal
    }

    /// iCloud 无变化轻探抑制（2026-12-21 Li 定：没新内容只
    /// 轻探，同步条不显正在同步）：增量拉取还没观察到任何
    /// 修改／删除／待发时，正在同步不发布到展示层；真有
    /// 变化时活动标记触发重发布照常显。手动同步不抑制，
    /// 失败／已同步等终态永远照常发布。LAN 路不抑制（无
    /// 推送，交换本身就是探活，节流会看不到别台新写）。
    static func shouldHoldSyncingPublication(
        state: BearySyncState, roadKind: BearySyncTransportKind,
        manual: Bool, observedChanges: Bool
    ) -> Bool {
        state == .syncing && roadKind == .iCloud
            && !manual && !observedChanges
    }

    /// 按当前账号算组合状态并推到主线程快照＋广播。
    /// 在同步串行队列上调用；切号后到达的旧账号状态不覆盖新账号快照。
    func publishCombinedSyncState(for accountId: Int) {
        resumeLANExportsIfReady(accountId: accountId)
        let extraSyncing = extraLegSyncing[accountId] ?? []
        let extraFailed = extraLegFailed[accountId] ?? []
        let state = Self.combinedSyncState(
            diarySyncing: syncingAccountId == accountId,
            trashSyncing: trashSyncingAccountId == accountId,
            extraSyncing: extraSyncing,
            diaryFailed: diaryFailedAccountId == accountId,
            trashFailed: trashFailedAccountId == accountId,
            extraFailed: extraFailed,
            diarySynced: syncedAccountIdThisLaunch == accountId,
            trashSynced: trashSyncedAccountIdThisLaunch == accountId,
            roadKind: roadKind(for: accountId))
        // 上次同步时间／同步日志／局域网状态：只认有日记或回收站
        // 腿真跑过的轮次从 syncing 落到 synced/failed 的跳变；
        // 设置等单腿轮次、去重没跑的 kick 都不冒充整轮同步。
        let recordRound = diaryTrashRoundAccounts.contains(accountId)
        if lastCombinedSyncState == .syncing, state != .syncing {
            // 真实进度计数随轮次收尾清零，下一轮从零数；
            // 已同步满格由状态本身画，不靠计数残留。
            clearSyncWorkProgress(accountId: accountId)
        }
        if lastCombinedSyncState == .syncing, state != .syncing, recordRound {
            diaryTrashRoundAccounts.remove(accountId)
            if roadKind(for: accountId) == .lan,
               let peerId = lanPeerIdByAccount[accountId] {
                let store = BearyLANSyncStatusStore()
                if state == .synced {
                    store.noteSyncCompleted(accountId: accountId, peerDeviceId: peerId)
                } else if state == .failed {
                    store.noteSyncFailed(accountId: accountId, peerDeviceId: peerId)
                }
            }
            if state == .synced {
                BearySyncPreferences.noteSyncCompleted()
            }
        }
        let previousCombinedSyncState = lastCombinedSyncState
        lastCombinedSyncState = state
        // LAN piece 2: a manual round finished — complete its background
        // task (success = synced). Only when the state leaves .syncing;
        // 外腿在途时状态仍是 syncing，后台任务等整轮收尾。
        if state != .syncing, manualFallback?.accountId == accountId {
            retireManualFallback()
        }
        if state != .syncing, let task = manualBackgroundTask {
            manualBackgroundTask = nil
            let success = state == .synced
            if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                continued.progress.completedUnitCount = BearyLANBackgroundSync.progressTotalUnitCount
            }
            DispatchQueue.main.async { task.setTaskCompleted(success: success) }
        }
        // 失败腿在同步串行队列上算好、随状态一起推到主线程（主线程不直接读
        // 各腿失败账号，避免与队列写竞态）；状态不变只换腿时也要更新标题，
        // 故标题赋值放在状态去重守卫之前。
        let diaryFailed = diaryFailedAccountId == accountId
        // 失败全文：路＋哪条腿＋大白话原因，用户一眼知道哪条路出问题。
        // 外腿只存成败不存原因，用通用原因，不编造。
        let failureText: String? = {
            guard state == .failed else { return nil }
            let road = Self.roadDisplayName(roadKind(for: accountId))
            let legTitle: String
            let reason: String
            if diaryFailedAccountId == accountId {
                legTitle = NSLocalizedString("search.result.diary", comment: "")
                reason = diaryFailureReasonText
                    ?? NSLocalizedString("settings.sync.failure_reason_generic", comment: "")
            } else if trashFailedAccountId == accountId {
                legTitle = NSLocalizedString("timeline.drawer.trash", comment: "")
                reason = trashFailureReasonText
                    ?? NSLocalizedString("settings.sync.failure_reason_generic", comment: "")
            } else if let leg = BearySyncLeg.allCases.first(where: { extraFailed.contains($0) }) {
                legTitle = leg.title
                reason = NSLocalizedString("settings.sync.failure_reason_generic", comment: "")
            } else {
                return nil
            }
            return String(format: NSLocalizedString("settings.sync.failure_text_format", comment: ""),
                          road, legTitle, reason)
        }()
        let syncingLegTitles: [String] = [
            syncingAccountId == accountId ? NSLocalizedString("search.result.diary", comment: "") : nil,
            trashSyncingAccountId == accountId ? NSLocalizedString("timeline.drawer.trash", comment: "") : nil,
        ].compactMap { $0 } + BearySyncLeg.allCases.filter { extraSyncing.contains($0) }.map { $0.title }
        // 秒表单一来源：只在进同步态时打戳。各腿自己打戳会让
        // 腿间交接把已用秒数打回 0 反复闪；离开同步态后 5 秒内
        // 再进视为同一轮续表，超过才算新一轮。
        if state == .syncing {
            let endedAt = syncRoundEndedAtByAccount[accountId]
            let withinGrace = endedAt.map { Date().timeIntervalSince($0) < 5 } ?? false
            if syncRoundStartedAtByAccount[accountId] == nil || (!withinGrace && lastCombinedSyncState != .syncing) {
                syncRoundStartedAtByAccount[accountId] = Date()
            }
            syncRoundEndedAtByAccount[accountId] = nil
        } else {
            diaryWatchdogWorkItems[accountId]?.cancel()
            diaryWatchdogWorkItems[accountId] = nil
            trashWatchdogWorkItems[accountId]?.cancel()
            trashWatchdogWorkItems[accountId] = nil
            if lastCombinedSyncState == .syncing {
                syncRoundEndedAtByAccount[accountId] = Date()
            }
        }
        // 无变化轻探：内部组合态照常记同步中（轮次记录／
        // 同步完成广播口径不变），只不把正在同步发布到
        // 展示层；真有变化时活动标记触发重发布。
        if Self.shouldHoldSyncingPublication(
            state: state, roadKind: roadKind(for: accountId),
            manual: manualSyncAccounts.contains(accountId),
            observedChanges: BearyICloudSyncActivity.hasObservedChanges) {
            return
        }
        let roundStartedAt = syncRoundStartedAtByAccount[accountId]
        let failedLegTitles: [String] = [
            diaryFailedAccountId == accountId ? NSLocalizedString("search.result.diary", comment: "") : nil,
            trashFailedAccountId == accountId ? NSLocalizedString("timeline.drawer.trash", comment: "") : nil,
        ].compactMap { $0 } + BearySyncLeg.allCases.filter { extraFailed.contains($0) }.map { $0.title }
        // 局域网页快照：日记/回收站认本轮定死的路，外腿认各自汇报的路；
        // 其他路的失败不进局域网页（组合态仍照常给同步页）。
        let diaryTrashOnLAN = roadKind(for: accountId) == .lan
        let lanFailedLegTitles: [String] = [
            diaryTrashOnLAN && diaryFailedAccountId == accountId ? NSLocalizedString("search.result.diary", comment: "") : nil,
            diaryTrashOnLAN && trashFailedAccountId == accountId ? NSLocalizedString("timeline.drawer.trash", comment: "") : nil,
        ].compactMap { $0 } + BearySyncLeg.allCases.filter {
            extraFailed.contains($0) && extraLegRoadKinds[extraLegKey($0, accountId)] == .lan
        }.map { $0.title }
        let lanSyncingLegTitles: [String] = [
            diaryTrashOnLAN && syncingAccountId == accountId ? NSLocalizedString("search.result.diary", comment: "") : nil,
            diaryTrashOnLAN && trashSyncingAccountId == accountId ? NSLocalizedString("timeline.drawer.trash", comment: "") : nil,
        ].compactMap { $0 } + BearySyncLeg.allCases.filter {
            extraSyncing.contains($0) && extraLegRoadKinds[extraLegKey($0, accountId)] == .lan
        }.map { $0.title }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // 组合态发布广播先于 currentUser 守卫发出（带账号，页面自行
            // 过滤）：游客轮次 accountId 为 -1，守卫会把旧广播与快照更新
            // 一并挡下。守卫后的副作用（currentFailedLegTitles /
            // currentSyncState / 旧广播）口径不变，仍只给当前登录账号。
            self.publishedSyncStates[accountId] = state
            self.publishedFailedLegTitles[accountId] = failedLegTitles
            self.publishedSyncFailureTexts[accountId] = failureText
            self.publishedSyncingLegTitles[accountId] = syncingLegTitles
            self.publishedLANFailedLegTitles[accountId] = lanFailedLegTitles
            self.publishedLANSyncingLegTitles[accountId] = lanSyncingLegTitles
            self.publishedSyncStartedAt[accountId] = state == .syncing ? roundStartedAt : nil
            BearyBroadcast.post(
                name: .bearySyncStateDidPublish, object: nil,
                userInfo: [
                    "accountId": accountId,
                    "state": state.rawValue,
                    "failedLegTitles": failedLegTitles,
                ])
            // 同步完成广播先于 currentUser 守卫发出（带账号，接收方自行
            // 过滤）：只在组合态离开 .syncing 时发一次，数据此时已落盘；
            // 游客 -1 轮次靠它刷新时间线，旧广播与快照口径不变。
            if previousCombinedSyncState == .syncing, state != .syncing {
                BearyBroadcast.post(
                    name: .bearySyncDidComplete, object: nil,
                    userInfo: [
                        "accountId": accountId,
                        "diaryFailed": diaryFailed,
                    ])
            }
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            self.currentFailedLegTitles = failedLegTitles
            self.currentSyncFailureText = failureText
            guard self.currentSyncState != state else {
                // 状态没变也要广播：已用秒数/失败原因可能刚更新，
                // 同步页状态行靠这条刷新（页面自行过滤账号）。
                BearyBroadcast.post(name: .bearySyncStateDidChange, object: nil)
                return
            }
            self.currentSyncState = state
            BearyBroadcast.post(name: .bearySyncStateDidChange, object: nil)
        }
    }

    // MARK: - 外腿成败汇报（一个状态）

    private func extraLegKey(_ leg: BearySyncLeg, _ accountId: Int) -> String {
        "\(leg.rawValue)-\(accountId)"
    }

    /// 外腿开始一轮（任意线程调，登记走同步串行队列）：清该腿
    /// 上次失败、记在途、设看门狗，组合态随即发布。runId 由各腿
    /// 自己递增，收尾凭它对账，旧轮次迟到收尾不碰新登记。
    func reportLegStarted(_ leg: BearySyncLeg, accountId: Int, runId: Int, roadKind: BearySyncTransportKind) {
        queue.async { [weak self] in
            self?.noteLegStartedOnQueue(leg, accountId: accountId, runId: runId, roadKind: roadKind)
        }
    }

    /// 外腿收尾（任意线程调）：成功清失败，失败记失败，
    /// 组合态随即发布——任一腿失败即显示失败。
    func reportLegFinished(_ leg: BearySyncLeg, accountId: Int, runId: Int, succeeded: Bool) {
        queue.async { [weak self] in
            self?.noteLegFinishedOnQueue(leg, accountId: accountId, runId: runId, succeeded: succeeded)
        }
    }

    /// 外腿本轮不跑（本地路／身份作废等）：清在途与失败登记，
    /// 不把没跑的轮次记成失败。runId 为 nil 时无条件清（登出／
    /// 选路落本地），带 runId 时只清对得上的那轮。
    func reportLegCleared(_ leg: BearySyncLeg, accountId: Int, runId: Int? = nil) {
        queue.async { [weak self] in
            self?.noteLegClearedOnQueue(leg, accountId: accountId, runId: runId)
        }
    }

    /// 收藏／profile-assets 腿在同步串行队列上直接登记（不绕一圈
    /// async，kick 末尾的 publish 当场就能算进这两条腿）。
    func noteLegStartedOnQueue(_ leg: BearySyncLeg, accountId: Int, runId: Int, roadKind: BearySyncTransportKind,
                               waitingForRows: Bool = false) {
        let key = extraLegKey(leg, accountId)
        extraLegRunIds[key] = runId
        extraLegRoadKinds[key] = roadKind
        extraLegSyncing[accountId, default: []].insert(leg)
        extraLegFailed[accountId]?.remove(leg)
        // Serial LAN writers have their own watchdogs. Keep the run visible
        // while waiting without spending its execution budget.
        extraLegWatchdogs.removeValue(forKey: key)?.cancel()
        if !waitingForRows {
            _ = armLegWatchdogOnQueue(leg, accountId: accountId, runId: runId)
        }
        publishCombinedSyncState(for: accountId)
    }

    func armLegWatchdogOnQueue(_ leg: BearySyncLeg, accountId: Int, runId: Int) -> Bool {
        let key = extraLegKey(leg, accountId)
        guard extraLegRunIds[key] == runId, extraLegSyncing[accountId]?.contains(leg) == true,
              extraLegWatchdogs[key] == nil else { return false }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self,
                      self.extraLegRunIds[key] == runId,
                      self.extraLegSyncing[accountId]?.contains(leg) == true else { return }
                BearyLog.debug(tag: "BearyEntrySync", message: "sync leg watchdog timeout: \(leg.rawValue)")
                self.abandonStuckLegOnQueue(leg, accountId: accountId, runId: runId)
                // 作废本轮 runId：迟到回包凭它对不上登记，不把
                // 看门狗落的失败终态改回去。
                self.extraLegRunIds[key] = nil
                self.extraLegSyncing[accountId]?.remove(leg)
                self.extraLegFailed[accountId, default: []].insert(leg)
                self.extraLegWatchdogs[key] = nil
                self.publishCombinedSyncState(for: accountId)
            }
        }
        extraLegWatchdogs[key] = work
        queue.asyncAfter(deadline: .now() + Self.legTimeoutSeconds, execute: work)
        testWatchdogScheduled?(leg.rawValue, Self.legTimeoutSeconds)
        return true
    }

    func noteLegFinishedOnQueue(_ leg: BearySyncLeg, accountId: Int, runId: Int, succeeded: Bool) {
        let key = extraLegKey(leg, accountId)
        guard extraLegRunIds[key] == runId else { return }
        extraLegWatchdogs[key]?.cancel()
        extraLegWatchdogs[key] = nil
        extraLegSyncing[accountId]?.remove(leg)
        if succeeded {
            extraLegFailed[accountId]?.remove(leg)
        } else {
            extraLegFailed[accountId, default: []].insert(leg)
        }
        publishCombinedSyncState(for: accountId)
    }

    func noteLegClearedOnQueue(_ leg: BearySyncLeg, accountId: Int, runId: Int?) {
        let key = extraLegKey(leg, accountId)
        if let runId = runId, extraLegRunIds[key] != runId { return }
        if let registered = extraLegRunIds[key],
           pendingLANExports[accountId]?.contains(where: { $0.leg == leg && $0.runId == registered }) == true {
            pendingLANExports[accountId]?.removeAll { $0.leg == leg && $0.runId == registered }
            if pendingLANExports[accountId]?.isEmpty == true { pendingLANExports[accountId] = nil }
            abandonStuckLegOnQueue(leg, accountId: accountId, runId: registered)
        }
        extraLegWatchdogs[key]?.cancel()
        extraLegWatchdogs[key] = nil
        extraLegRunIds[key] = nil
        extraLegRoadKinds[key] = nil
        let wasSyncing = extraLegSyncing[accountId]?.contains(leg) == true
        let wasFailed = extraLegFailed[accountId]?.contains(leg) == true
        extraLegSyncing[accountId]?.remove(leg)
        extraLegFailed[accountId]?.remove(leg)
        if wasSyncing || wasFailed {
            publishCombinedSyncState(for: accountId)
        }
    }

    /// 看门狗放弃卡死的腿：清各腿自己的在途标志，下一次 kick
    /// 能重新开跑（数据面不回滚，迟到回包照常落盘对账）。
    private func abandonStuckLegOnQueue(_ leg: BearySyncLeg, accountId: Int, runId: Int) {
        switch leg {
        case .bookmark:
            if bookmarkSyncIdentity[accountId]?.generation == runId {
                if bookmarkSyncingAccountId == accountId { bookmarkSyncingAccountId = nil }
                bookmarkSyncIdentity[accountId] = nil
            }
        case .profileAssets:
            if profileAssetsSyncIdentity[accountId]?.generation == runId {
                if profileAssetsSyncingAccountId == accountId { profileAssetsSyncingAccountId = nil }
                profileAssetsSyncIdentity[accountId] = nil
            }
        case .drafts:
            BearyDraftSync.shared.abandonStuckRun(runId: runId)
        case .books:
            BearyBookSync.shared.abandonStuckRun(runId: runId)
        case .templates:
            BearyTemplateSync.shared.abandonStuckRun(runId: runId)
        case .settings:
            BearyEntrySync.onAbandonStuckSettingsLeg?(runId)
        case .attachments:
            if attachmentSyncIdentity[accountId]?.generation == runId {
                if attachmentSyncingAccountId == accountId {
                    attachmentSyncingAccountId = nil
                }
                attachmentSyncIdentity[accountId] = nil
            }
        }
    }

    /// 游客局域网身份守卫：登录用户须 id 对得上；游客轮次（accountId == -1）
    /// 须当前仍是未登录态——登录后 -1 轮次即旧身份，不提交。
    static func accountMatchesCurrentUser(_ accountId: Int) -> Bool {
        if accountId == BearyGuestLANIdentity.accountId {
            return SessionManager.shared.currentUser == nil
        }
        return SessionManager.shared.currentUser?.id == accountId
    }

    /// r17-C2 中断记 partial（已在同步队列上调用）：仍有可读旧数据时把状态记为
    /// partial（盘上是上一份完整版本，仍可读；无可读数据时不记状态，下次 kick 从头跑）。
    func markDiaryPartial(accountId: Int) {
        guard let count = BearyEntrySyncStore.readableDataSummary(accountId: accountId) else { return }
        _ = BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId), status: "partial", itemCount: count)
    }

    func markTrashPartial(accountId: Int) {
        guard let count = BearyTrashSyncStore.readableDataSummary(accountId: accountId) else { return }
        _ = BearySyncStateStore.save(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId), status: "partial", itemCount: count)
    }

    /// 发布成功：onPublished 只给 entryId，单篇拉取后 upsert 落盘。
    /// 第三批体验检查第 1 项：拉取失败或落盘写失败不再静默丢弃——记入
    /// 持久化补拉待办，下次 kick 校验。这里没有原待办凭据，不能按 id 摘单。
    /// completion 在落盘完成后调（第 25 轮 54：调用方据此重算提醒，不再固定等 2 秒）；
    /// 拉取失败／账号已变时也调（落盘不会再发生）；写盘被新代际丢弃时不调，
    /// 该情形由切号／同步的重算兜底。
    func upsertPublished(entryId: String, accountId: Int, completion: (() -> Void)? = nil) {
        let owner = RefetchOwner(accountId: accountId)
        let source = BearyEntrySyncStore.RowSnapshot.capture()
        let road = refetchRoad(id: entryId, accountId: accountId)
        guard owner.current() else { completion?(); return }
        fetchEntryOnRoad(id: entryId, accountId: accountId, road: road) { result in
            // 回调线程不固定；账号守卫在主线程做（与全站 currentUser 读取口径一致），
            // 落盘写走同步队列（不卡主线程，同时记写盘代际供提交守卫判断）。
            DispatchQueue.main.async {
                guard owner.current() else { completion?(); return }
                switch result {
                case .failure:
                    BearyEntrySync.shared.enqueuePendingRefetch(entryId: entryId, owner: owner)
                    completion?()
                case .success(let fetched):
                    // 140 止血：单篇拉回不清本地独有标记。发布已不走
                    // 服务端，transport 新篇在同步轮次正式拉回同 id
                    // （mergeDayPage）前仍是待确认篇——此处清掉标记，
                    // 同步收尾 finalizeDay 会把它当已删墓碑清掉。
                    // 标记只由 mergeDayPage 在同步路拉回时清除。
                    // 但也不无条件置真：盘上已有同 id 已同步篇时保持
                    // 已同步态，免得日后服务端删了它、收尾凭标记
                    // 豁免删不掉。盘上无此篇（新篇首落）或已有篇
                    // 本就是本地独有，才标待确认。
                    BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                        guard owner.current(), source?.current() == true, road.current(), fetched.id == entryId else {
                            BearyEntrySync.shared.enqueuePendingRefetch(entryId: entryId, owner: owner)
                            DispatchQueue.main.async { completion?() }
                            return
                        }
                        var entry = fetched
                        if let createdAt = entry.createdAt,
                           let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName),
                           let existing = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey)?
                               .first(where: { $0.id == entry.id }) {
                            entry.localOrigin = existing.isLocalOnlyEntry ? true : entry.localOrigin
                        } else {
                            entry.localOrigin = true
                        }
                        // r17-C2：落盘写返回结果，失败记日志并记待办（下次 kick 重拉）。
                        let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                        if ok {
                            // 本地通知：单篇已落盘，广播本篇本地日——
                            // 发布成功时已撤过，但落盘完成前的重算若跑过可能暂补回，
                            // 本地通知收到广播再撤一次闭合竞态（用服务端条目的
                            // createdAt 定日，不用今天）。不直接调 BearyLocalNotifications：
                            // 该文件不在测试 target 清单里，直接引用会让 test 构建红，故走广播解耦。
                            if let createdAt = entry.createdAt,
                               let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: TimeZone.current.identifier) {
                                // 广播接收方碰 UIKit（时间线欢迎卡／本地通知），
                                // 本闭包跑在同步串行队列上，须转主线程再发。
                                DispatchQueue.main.async {
                                    BearyBroadcast.post(
                                        name: .bearyPublishedEntryDidLand,
                                        object: nil,
                                        userInfo: ["accountId": accountId, "dayKey": dayKey])
                                }
                            }
                        } else {
                            BearyLog.debug(tag: "BearyEntrySync", "upsertEntry failed account=%d entry=%@", accountId, entry.id ?? "-")
                            BearyEntrySync.shared.enqueuePendingRefetch(entryId: entryId, owner: owner)
                        }
                        DispatchQueue.main.async { completion?() }
                    }
                }
            }
        }
    }

    /// 编辑成功：onUpdated 直接给完整 Entry，upsert 落盘。
    /// 媒体迁移片4 起编辑保存是本地保存（无服务端 PUT 回包）：
    /// localOrigin 待同步标记原样保留，同步路拉回同 id 时才
    /// 清除（见 mergeDayPage），否则 pending 篇编辑后会被
    /// 同步收尾当已删清掉。游客 -1 桶同认（accountMatches
    /// CurrentUser 含游客哨兵口径）。
    func upsertEdited(entry: Entry, accountId: Int) {
        DispatchQueue.main.async {
            guard Self.accountMatchesCurrentUser(accountId) else { return }
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "upsertEntry failed account=%d entry=%@", accountId, entry.id ?? "-") }
            }
        }
    }
}
