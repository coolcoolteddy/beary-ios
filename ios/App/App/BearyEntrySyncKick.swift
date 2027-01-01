import BackgroundTasks
import Foundation
import UIKit

// O-2 拆分：登录／同步入口编排（自 BearyEntrySync.swift 纯搬移，零行为变化）

extension BearyEntrySync {

    /// 单腿重跑入口：保存／账号变化等明确事件时调本方法补一次 kick。
    /// 内部去重已覆盖：已同步（synced 标志）→ 不跑；在途 → 不重复；
    /// 曾被写盘守卫挡下（未置 synced）→ 重跑。未登录时只走局域网（哨兵 -1），
    /// 没连上配对对端即不跑，不发云请求。回前台不调本方法
    /// （2026-12-21 Li 定），整轮同步只走下拉手动 syncNow。
    /// 自动轮次触发原因（启动/保存默认同步不再给关，2026-12-19
    /// 精简；手动立即同步走 syncNow，不受仅 WiFi 开关限制）。
    enum KickReason {
        case launch
        case save
        case other
    }

    func kickForCurrentUser(preferLAN: Bool = false, force: Bool = false, reason: KickReason = .other) {
        if DAVLocalDispatch.intercept(reason == .launch ? .launch : .kick) { return }
        // 游客也走局域网同步（Li 2026-12-08 定）：无账号用哨兵 -1；
        // 云路在 kickIfNeeded 里对游客直接拦掉，绝不发无会话的云请求。
        let uid = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        if SessionManager.shared.currentUser != nil {
            BearyEntrySync.onKickForLoggedInUser?(uid)
        }
        kickIfNeeded(userId: uid, force: force, preferLAN: preferLAN)
    }

    /// 一个入口（Li 2026-12-19 同步精简）：登录／切号、手动立即
    /// 同步都走这里——选路只选一次，各腿共用同一条路；各腿内部
    /// 去重／防抖不变。保存触发的单腿防抖（草稿／本改动）
    /// 仍走各腿自己的 kick，那是一条腿的一轮、同样只选一次路。
    /// 回前台不再触发整轮同步（2026-12-21 Li 定），只留下拉手动。
    /// MCP 收编不是同步腿（服务器中转队列），触发仍在 SceneDelegate。
    func kickAll(userId: Int, force: Bool = false, preferLAN: Bool = false,
                 fallback: ManualFallback? = nil,
                 manualLocalLAN: (transport: BearyLANSync, scope: BearyLANSync.MediaAdmission)? = nil) {
        guard !DAVLocalDispatch.intercept(.kick,account:userId),!BearyPaths.restoreAdmission.blocked else {
            if let fallback { DispatchQueue.main.async { fallback.finish() } }
            return
        }
        // Local recovery must also run offline, before network policy exits.
        let admission = BearyTombstonePropagation.CleanupAdmission.capture(userId)
        runTrashDiskWrite(accountId: userId) {
            guard Self.accountMatchesCurrentUser(userId) else { return }
            BearyTombstonePropagation.resumeTerminalPurges(accountId: userId, admission: admission)
        }
        // 仅 WiFi：自动轮次整轮不跑（手动 force 不拦）；被拦也要
        // 广播一次，待同步靠状态广播刷同步条。
        if !force, BearySyncPreferences.autoSyncBlockedByWifiOnly() {
            if let fallback { DispatchQueue.main.async { fallback.finish() } }
            queue.async { [weak self] in
                self?.publishCombinedSyncState(for: userId)
            }
            return
        }
        // 选路只选一次：本轮各腿共用，不中途换路。
        let road = resolveRoad(accountId: userId, preferLAN: preferLAN)
        kickIfNeeded(userId: userId, force: force, preferLAN: preferLAN, road: road, fallback: fallback)
        #if DEBUG
        if testRoads != nil { return } // No unrelated singleton sync legs in hostless tests.
        #endif
        if road.kind == .webDAV { return }
        if userId != BearyGuestLANIdentity.accountId {
            BearyDraftSync.shared.kickIfNeeded(userId: userId, force: force, road: road)
            BearyBookSync.shared.kickIfNeeded(userId: userId, force: force, road: road)
        } else if let manual = manualLocalLAN, road.kind == .lan,
                  let lan = road.transport as? BearyLANSync, lan === manual.transport,
                  manual.scope.allows(lan) {
            BearyDraftSync.shared.kickIfNeeded(userId: userId, force: force, road: road,
                                               manualLANScope: manual.scope)
            BearyBookSync.shared.kickIfNeeded(userId: userId, force: force, road: road,
                                              manualLANScope: manual.scope)
        }
        // 模板单桶：游客 LAN 与登录 iCloud 都跑（摆设审计第 9 条）。
        BearyTemplateSync.shared.kickIfNeeded(userId: userId, force: force, road: road)
    }

    func noteLoggedOutAll() {
        noteLoggedOut()
        BearyDraftSync.shared.noteLoggedOut()
        BearyBookSync.shared.noteLoggedOut()
        BearyTemplateSync.shared.noteLoggedOut()
    }

    /// Manual "立即同步" (user-tapped, settings page): forces a fresh round
    /// even when this launch already synced. The tap itself is the first-
    /// sync confirmation for the connected peer, so the gate in resolveRoad
    /// does not block a manual sync. On the LAN road the round also runs
    /// under a BGContinuedProcessingTask probe (falls back to
    /// beginBackgroundTask when the system refuses the submission) so the
    /// transfer survives the user backgrounding the app mid-round. The round
    /// itself always starts immediately in the foreground — the task is only
    /// a keep-alive, never the trigger.
    /// Must be called on the main thread (currentUser read + background task).
    func syncNow(preferLAN: Bool = true) {
        guard !DAVLocalDispatch.intercept(.manual),!BearyPaths.restoreAdmission.blocked else { return }
        // 游客手动同步也走哨兵 -1；没连上对端时 kickIfNeeded 内直接拦掉，不走云。
        let uid = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        // Manual sync bypasses the first-sync gate: check availability on
        // the raw transport (override first in tests), confirm the peer,
        // then let the forced kick resolve the road (now confirmed).
        // Capture the peer at the actual user gesture, before queueing or
        // confirmation. A replacement peer is not authorized by this tap.
        let manualLocalLAN: (transport: BearyLANSync, scope: BearyLANSync.MediaAdmission)?
        if uid == BearyGuestLANIdentity.accountId, preferLAN,
           let lan = BearySyncRouter.lanTransport(for: uid) {
            manualLocalLAN = (lan, BearyLANSync.MediaAdmission(lan))
        } else {
            manualLocalLAN = nil
        }
        let fallback = prepareManualLAN(uid: uid)
        // 局域网页的手动同步本轮优先走 LAN：iCloud 可用时普通选路恒选
        // iCloud，点「立即同步」对端却收不到（流程断点 10-2）。
        // 手动同步整轮八条腿一起跑（此前只跑日记侧四腿，草稿等
        // 失败了点重试也带不上）。迁移重试钩子原随回前台 kick 触发，
        // 回前台自动同步删掉后改挂手动入口，点同步即一并重试。
        if SessionManager.shared.currentUser != nil {
            BearyEntrySync.onKickForLoggedInUser?(uid)
        }
        kickAll(userId: uid, force: true, preferLAN: preferLAN, fallback: fallback,
                manualLocalLAN: manualLocalLAN)
    }

    private func prepareManualLAN(uid: Int) -> ManualFallback? {
        #if DEBUG
        if let roads = testRoads {
            if roads.lan.isAvailable { roads.pairing.markFirstSyncConfirmed(peerDeviceId: roads.peer) }
            return nil
        }
        #endif
        var fallback: ManualFallback?
        let lan: BearyLANSync?
        if let override = testTransportOverride as? BearyLANSync {
            lan = override
        } else {
            lan = BearySyncRouter.lanTransport(for: uid)
        }
        if let lan, lan.isAvailable, let peerId = lan.connectedPeerDeviceId {
            BearyLANPairingManager.shared.markFirstSyncConfirmed(peerDeviceId: peerId)
            let submitted = BearyLANBackgroundSync.runManualSync { [weak self] task in
                self?.attachManualBackgroundTask(task)
            }
            if !submitted {
                fallback = beginManualFallback(accountId: uid) { expire in
                    let id = UIApplication.shared.beginBackgroundTask(expirationHandler: expire)
                    guard id != .invalid else { return nil }
                    return { UIApplication.shared.endBackgroundTask(id) }
                }
            }
        }
        return fallback
    }

    /// Attaches a continued task to the in-flight manual round (called from
    /// the BG launch handler, any thread). If no round is in flight (the
    /// round already finished before the handler fired), the task completes
    /// immediately with the last known outcome instead of lingering.
    /// Takes the base BGTask type (iOS 26 continued type is only touched
    /// behind #available, see BearyLANBackgroundSync).
    func attachManualBackgroundTask(_ task: BGTask) {
        queue.async { [weak self] in
            guard let self = self else {
                task.setTaskCompleted(success: false)
                return
            }
            if self.syncingAccountId == nil && self.trashSyncingAccountId == nil {
                task.setTaskCompleted(success: self.lastCombinedSyncState == .synced)
                return
            }
            task.expirationHandler = { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self = self else { return }
                    self.manualBackgroundTask = nil
                }
                task.setTaskCompleted(success: false)
            }
            self.manualBackgroundTask = task
        }
    }

    // UIKit invokes expiration on main. Retire only that exact lease, even
    // if expiration races registration or an already queued terminal release.
    func beginManualFallback(accountId: Int,
                             begin: (@escaping () -> Void) -> (() -> Void)?) -> ManualFallback? {
        let lease = ManualFallback(accountId: accountId, epoch: BearySyncRouter.lanEpoch,
                                   purge: purgeGeneration(forAccountId: accountId))
        let installed = lease.install {
            begin { [weak self, weak lease] in
                guard let lease else { return }
                lease.finish()
                self?.queue.async { [weak self] in
                    lease.expiredOnSyncQueue = true
                    if self?.manualFallback === lease { self?.manualFallback = nil }
                }
            }
        }
        return installed ? lease : nil
    }

    // Sync queue only. Bind after registration so a queued publication
    // from before the kick can never pick up its successor.
    func bindManualFallback(_ lease: ManualFallback) {
        guard !lease.expiredOnSyncQueue, manualFallback !== lease else { return }
        guard lease.epoch == BearySyncRouter.lanEpoch,
              lease.purge == purgeGeneration(forAccountId: lease.accountId) else {
            DispatchQueue.main.async { lease.finish() }
            return
        }
        retireManualFallback()
        manualFallback = lease
    }

    func retireInvalidManualFallback() {
        guard let lease = manualFallback,
              lease.epoch != BearySyncRouter.lanEpoch
                || lease.purge != purgeGeneration(forAccountId: lease.accountId) else { return }
        retireManualFallback()
    }

    func retireManualFallback() {
        guard let lease = manualFallback else { return }
        manualFallback = nil
        DispatchQueue.main.async { lease.finish() }
    }

    /// 片5 登录并入入口：先在同步串行队列上把本地桶（-1）条目并入
    /// 账号桶，完成后再 kick EntrySync——与同步拉取／收尾同队互斥，
    /// 并入写盘不与收尾交错。调用时机由 SceneDelegate 把关（冷启动
    /// 首个 /me 真号、登录／切号 id 真变）；同号重复 refreshMe 不走
    /// 这里、直接 kick。捕获 uid 与代次：切号／退出后旧并入中止且
    /// 不再 kick 旧号（新号的并入由它自己的触发排队续跑，源未清的
    /// 部分由新号并入去重接续）。completion 回主线程，aborted 时
    /// 调用方须复核当前账号再刷新／kick BookSync。
    /// 并入写盘不记 diaryWriteSequence：并入篇带 localOrigin 标记，
    /// 在途轮次收尾凭保留集跳过不删，不必作废整轮快照重跑。
    func mergeLocalBucketThenKick(userId: Int, authorName: String?, authorHandle: String?, completion: @escaping (BearyEntrySyncStore.LocalBucketMergeOutcome) -> Void) {
        // 单桶后登录不再认领游客桶（-1 即活桶）；保留入口兼容旧调用，
        // 只 kick 同步并回空结果。存量桶迁移在启动时完成。
        kickIfNeeded(userId: userId)
        DispatchQueue.main.async { completion(BearyEntrySyncStore.LocalBucketMergeOutcome()) }
    }

    // Sync queue only. Keep the original peer and authority across both waits.
    private func lanAdmission(accountId: Int, lan: BearyLANSync) -> () -> Bool {
        let owner = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        let session = SessionManager.shared.currentSessionGeneration
        guard lan.accountId == accountId, owner.isCurrentLANPeer(), let connection = lan.liveConnection() else { return { false } }
        return { [weak self, weak connection] in
            guard let self, let connection else { return false }
            return self.roadKind(for: accountId) == .lan
                && session == SessionManager.shared.currentSessionGeneration
                && owner.isCurrentLANPeer() && lan.liveConnection() === connection
        }
    }

    // The first diary request includes purge exchange. A faster trash reply can
    // otherwise mutate the shared row revision while a diary reply is encoding.
    // Keep trash registered, and run it even after diary failure if still authorized.
    private func startTrashAfterDiary(_ run: TrashSyncRun) {
        let id = run.accountId
        guard let lan = run.transport as? BearyLANSync, let diary = diaryRuns[id] else {
            scheduleTrashWatchdog(run: run)
            fetchTrashPage(run: run)
            return
        }
        let admitted = lanAdmission(accountId: id, lan: lan)
        pendingLANTrash[id] = { [weak self] in
            guard let self, self.trashRuns[id] === run else { return }
            guard self.trashSyncIdentity[id] == run.identity, diary.transport === lan,
                  self.identityMatches(run.identity, kind: .lan, transport: lan),
                  self.purgeGeneration(forAccountId: id) == run.purgeGeneration, admitted() else {
                self.abandonTrashRun(run, failed: true)
                return
            }
            self.scheduleTrashWatchdog(run: run)
            self.fetchTrashPage(run: run)
        }
    }

    // Never treat cleared in-flight flags as receipts. A failed run can leave
    // a previous complete archive on disk. Pin the exact runs until both settle.
    private func afterLANRowWrites(_ leg: BearySyncLeg, accountId: Int, runId: Int,
                                   roadKind: BearySyncTransportKind, transport: BearySyncTransport?,
                                   start: @escaping (BearyEntrySync, Bool) -> Void) {
        noteLegStartedOnQueue(leg, accountId: accountId, runId: runId, roadKind: roadKind,
                              waitingForRows: transport is BearyLANSync)
        guard let lan = transport as? BearyLANSync else { start(self, true); return }
        let diary = diaryRuns[accountId]
        let trash = trashRuns[accountId]
        let admitted = lanAdmission(accountId: accountId, lan: lan)
        let resume: (Bool) -> Void = { [weak self] complete in
            guard let self else { return }
            let diaryOK = diary.map { $0.transport === lan && $0.committedLANRows } ?? true
            let trashOK = trash.map { $0.transport === lan && $0.committedLANRows } ?? true
            guard complete && diaryOK && trashOK && admitted() else { start(self, false); return }
            start(self, true)
        }
        pendingLANExports[accountId, default: []].append((leg, runId, resume))
        resumeLANExportsIfReady(accountId: accountId)
    }

    private func hasLANDiaryReceipt(_ accountId: Int) -> Bool {
        BearyEntrySyncStore.isArchiveComplete(accountId: accountId)
            && BearySyncStateStore.load(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId))?.status == "complete"
    }

    private func hasLANTrashReceipt(_ accountId: Int) -> Bool {
        BearySyncStateStore.load(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId))?.status == "complete"
            && BearyTrashSyncStore.loadAll(accountId: accountId) != nil
    }

    func resumeLANExportsIfReady(accountId: Int) {
        guard syncingAccountId != accountId, diaryRuns[accountId] == nil else { return }
        if let begin = pendingLANTrash.removeValue(forKey: accountId) { begin() }
        guard trashSyncingAccountId != accountId, trashRuns[accountId] == nil,
              let pending = pendingLANExports.removeValue(forKey: accountId) else { return }
        let complete = syncedAccountIdThisLaunch == accountId && trashSyncedAccountIdThisLaunch == accountId
            && diaryFailedAccountId != accountId && trashFailedAccountId != accountId
            && hasLANDiaryReceipt(accountId) && hasLANTrashReceipt(accountId)
        // Remove first: synchronous local rejection can publish state recursively.
        for item in pending { item.start(complete) }
    }

    func kickIfNeeded(userId: Int, force: Bool = false, preferLAN: Bool = false,
                      road resolvedRoad: (kind: BearySyncTransportKind, transport: BearySyncTransport?)? = nil,
                      fallback: ManualFallback? = nil) {
        guard !DAVLocalDispatch.intercept(.kick,account:userId),!BearyPaths.restoreAdmission.blocked else {
            if let fallback { DispatchQueue.main.async { fallback.finish() } }
            return
        }
        // 仅 WiFi：自动轮次在蜂窝下不跑（force 是手动/强制重试，
        // 不拦）；被拦的轮次等回 WiFi 后下一次 kick 自然补上。
        if !force, BearySyncPreferences.autoSyncBlockedByWifiOnly() {
            if let fallback { DispatchQueue.main.async { fallback.finish() } }
            // 被仅 WiFi 拦下也要广播一次：新写的待同步靠状态
            // 广播刷同步条，不广播待同步提示就一直不露。
            queue.async { [weak self] in
                self?.publishCombinedSyncState(for: userId)
            }
            return
        }
        let refetchOwner = RefetchOwner(accountId: userId)
        queue.async { [weak self] in
            guard let self else {
                if let fallback { DispatchQueue.main.async { fallback.finish() } }
                return
            }
            // LAN piece 2: the road is resolved ONCE per kick and both legs
            // keep it for the whole round (never switched mid-round).
            // `force` (manual sync) clears the synced-this-launch flags
            // first so the round re-runs even when this launch already
            // synced.
            if force {
                self.syncedAccountIdThisLaunch = nil
                self.trashSyncedAccountIdThisLaunch = nil
                self.bookmarkSyncedAccountIdThisLaunch = nil
                self.profileAssetsSyncedAccountIdThisLaunch = nil
                self.attachmentSyncedAccountIdThisLaunch = nil
            }
            // 整轮入口已定路时直接用，不再选第二次。
            let road = resolvedRoad ?? self.resolveRoad(accountId: userId, preferLAN: preferLAN)
            // Launch dedup cannot stand in for missing or partial physical receipts.
            if road.transport is BearyLANSync {
                if self.syncedAccountIdThisLaunch == userId,
                   !self.hasLANDiaryReceipt(userId) { self.syncedAccountIdThisLaunch = nil }
                if self.trashSyncedAccountIdThisLaunch == userId,
                   !self.hasLANTrashReceipt(userId) { self.trashSyncedAccountIdThisLaunch = nil }
            }
            // 记下本轮的路：组合态与上次同步时间据此判断回收站腿是否参与。
            self.roadKindLock.lock()
            self.roadKindByAccount[userId] = road.kind
            self.roadKindLock.unlock()
            if let dav = road.transport as? BearyDAVTransport {
                // Never allow an incomplete DAV inventory to trigger absence cleanup or ID-only ACKs.
                dav.synchronize(force:force)
                return
            }
            // 手动轮次同步条照常显；自动 iCloud 轮次先清活动
            // 标记，无变化轻探不显正在同步（在途轮次不清，
            // 免得把真同步的展示抑制掉）。
            if force {
                self.manualSyncAccounts.insert(userId)
            } else {
                self.manualSyncAccounts.remove(userId)
                if road.kind == .iCloud,
                   self.syncingAccountId != userId,
                   (self.extraLegSyncing[userId] ?? []).isEmpty {
                    BearyICloudSyncActivity.reset()
                }
            }
            // 本轮走 LAN 时捕获对端 id：收尾记上次同步时间要用，
            // 那时对端可能已断开（流程断点 10-7）。
            if road.kind == .lan,
               let peerId = (road.transport as? BearyLANSync)?.connectedPeerDeviceId {
                self.lanPeerIdByAccount[userId] = peerId
            }
            // 游客只有局域网一路：没连上配对对端就不跑，绝不 fallback 到云
            // （无会话的云请求只会 401）。路在每轮开头定死，之后对端断开
            // 也只会让 LAN 拉取失败，不会中途切到云。
            if userId == BearyGuestLANIdentity.accountId && road.transport == nil {
                if let fallback { DispatchQueue.main.async { fallback.finish() } }
                return
            }
            // 本地路不发任何服务端请求：两条腿都不跑；补拉待办照常排空
            // （本地数据已在盘上）、组合态照常更新（显“使用本地内容”）。
            // iCloud 回收站腿已补齐（本地化批3 D，TrashEntry 记录
            // 先推后拉），与 LAN/WebDAV 同跑。
            // outbox 播种与退避门（本地化批2支5）：日记腿开跑前按
            // 现场重算集合播种持久脏表（localOrigin 非只留本机 =
            // 待推、回收站＋只留本机 = 待删对端副本）；非手动
            // kick 且全表都在退避未到期时本轮不跑日记腿，记失败
            // 态、设定时器到期再 kick——断网时不再靠回前台／下拉
            // 反复撞对端。手动立即同步（force）是用户意图，绕过
            // 退避门照常跑；新脏篇（attempts 为 0）也不被旧退避
            // 拖住（见 BearySyncOutbox.backoffUntilMs）。
            var diaryBackoffGated = false
            if road.kind != .local && self.syncingAccountId != userId && self.syncedAccountIdThisLaunch != userId {
                let localOnly = BearyEntrySyncStore.localOnlyEntries(accountId: userId)
                var saves = Set<String>()
                var deletes = Set((BearyTrashSyncStore.loadAll(accountId: userId) ?? []).map { $0.id })
                for entry in localOnly {
                    guard let entryId = entry.id, !entryId.isEmpty else { continue }
                    // 示例篇永不外发（recordForPublish 拦推），
                    // 不播种 save，否则恒 unconfirmed 空转重试。
                    if entry.isDeviceOnly { deletes.insert(entryId) }
                    else if !entry.isSample { saves.insert(entryId) }
                }
                let nowMs = Date.nowMs
                let items = BearySyncOutbox.reconcile(accountId: userId, saves: saves, deletes: deletes, nowMs: nowMs)
                let roadKey = road.kind == .lan ? "lan" : "icloud"
                if !force, let retryAtMs = BearySyncOutbox.backoffUntilMs(
                    items: items, nowMs: nowMs, roadKey: roadKey) {
                    diaryBackoffGated = true
                    self.diaryFailedAccountId = userId
                    // Int.max 是停自动重试哨兵（空间满）：只拦
                    // 不排定时器，等用户清理后手动同步。
                    if retryAtMs != Int.max {
                        self.scheduleOutboxRetry(accountId: userId, atMs: retryAtMs)
                    }
                }
            }
            // 日记腿（守卫口径与原来完全一致：同一启动同一账号只跑一次，在途不重复；
            // 另加 outbox 退避门，见上）。
            if !diaryBackoffGated && road.kind != .local && self.syncingAccountId != userId && self.syncedAccountIdThisLaunch != userId {
                self.syncingAccountId = userId
                self.diaryTrashRoundAccounts.insert(userId)
                // 重跑清掉上次的失败态，状态行先显“正在同步”。
                self.diaryFailedAccountId = nil
                self.diaryFailureReasonText = nil
                // 提交守卫基线：记下拉取开始时的写盘代际。
                self.diarySyncStartSequence[userId] = self.diaryWriteSequence
                // r17-C2：换盘中途崩溃的恢复（活盘缺失且 .bak 存在即搬回）。
                BearyEntrySyncStore.recoverIfNeeded(accountId: userId)
                // 第四轮增量 11：kick 时捕获各路自己的 epoch 与任务代次。
                // LAN 轮次捕获 lanEpoch、iCloud 轮次捕获 iCloudEpoch——
                // 云端 401 / 登出 / 切号不杀别路的轮次；Apple ID 变更时
                // iCloudEpoch 递增，旧 iCloud 回包丢弃。进度恢复只认同路
                // 的 epoch：换路后旧游标作废、从头重拉（合并是 additive，
                // 正确但多一轮）。
                self.diarySyncGeneration += 1
                let diaryEpoch = BearySyncRouter.epoch(for: road.kind)
                let diaryIdentity = BearySyncTaskIdentity(epoch: diaryEpoch, generation: self.diarySyncGeneration)
                self.diarySyncIdentity[userId] = diaryIdentity
                let diaryRun = DiarySyncRun(accountId: userId, identity: diaryIdentity, transportKind: road.kind, transport: road.transport)
                diaryRun.purgeGeneration = self.purgeGeneration(forAccountId: userId)
                // 第四轮增量 01：可恢复游标——同 epoch、其间无本地写盘且同启动
                // 才续跑，否则丢弃旧进度从头拉（快照已过期，续跑会丢新发布/
                // 复活已删帖）。审计新一轮 P1-1：epoch 与 writeSequence 都是
                // 内存计数，重启后归零重取，单凭它们会误认跨重启的旧进度，
                // 故再核 launchToken——跨启动一律作废、从第一页重核。
                if let progress = BearyEntrySyncStore.loadDiaryProgress(accountId: userId),
                   progress.epoch == diaryIdentity.epoch,
                   progress.writeSequence == self.diaryWriteSequence,
                   progress.launchToken == BearySyncLaunchIdentity.token {
                    diaryRun.before = progress.before
                    diaryRun.beforeId = progress.beforeId
                    diaryRun.pageCount = progress.pageCount
                    diaryRun.totalFetched = progress.totalFetched
                    diaryRun.seenDayKeys = Set(progress.seenDayKeys)
                    for (dayKey, ids) in progress.entryIdsByDay { diaryRun.entryIdsByDay[dayKey] = Set(ids) }
                } else {
                    BearyEntrySyncStore.clearDiaryProgress(accountId: userId)
                }
                self.diaryRuns[userId] = diaryRun
                self.scheduleDiaryWatchdog(run: diaryRun)
                self.fetchDiaryPage(run: diaryRun)
            }
            // 回收站腿：同批触发，失败不拖日记腿，下次 kick 独立重跑。
            // 本地路不跑；iCloud 路已补齐（批3 D）同跑。
            if road.kind != .local && self.trashSyncingAccountId != userId && self.trashSyncedAccountIdThisLaunch != userId {
                self.trashSyncingAccountId = userId
                self.diaryTrashRoundAccounts.insert(userId)
                self.trashFailedAccountId = nil
                self.trashFailureReasonText = nil
                // 5-26 提交守卫基线：记下拉取开始时的回收站写盘代际。
                self.trashSyncStartSequence[userId] = BearyTrashSyncStore.currentWriteSequence()
                // 第四轮增量 11：同日记腿，捕获各路自己的 epoch 与任务代次。
                self.trashSyncGeneration += 1
                let trashEpoch = BearySyncRouter.epoch(for: road.kind)
                let trashIdentity = BearySyncTaskIdentity(epoch: trashEpoch, generation: self.trashSyncGeneration)
                self.trashSyncIdentity[userId] = trashIdentity
                let trashRun = TrashSyncRun(accountId: userId, identity: trashIdentity, transportKind: road.kind, transport: road.transport)
                trashRun.purgeGeneration = self.purgeGeneration(forAccountId: userId)
                if let progress = BearyTrashSyncStore.loadTrashProgress(accountId: userId),
                   progress.epoch == trashIdentity.epoch,
                   progress.writeSequence == BearyTrashSyncStore.currentWriteSequence(),
                   progress.launchToken == BearySyncLaunchIdentity.token {
                    trashRun.before = progress.before
                    trashRun.beforeId = progress.beforeId
                    trashRun.pageCount = progress.pageCount
                    trashRun.totalFetched = progress.totalFetched
                    trashRun.seenIds = Set(progress.seenIds)
                } else {
                    BearyTrashSyncStore.clearTrashProgress(accountId: userId)
                }
                self.trashRuns[userId] = trashRun
                self.startTrashAfterDiary(trashRun)
            }
            // 收藏腿：与日记腿同批触发，单次往返、无分页；失败不拖日记腿，
            // 下次 kick 独立重跑。iCloud 与 LAN 都跑（两路都有实现）；本地路不跑。
            if road.kind != .local && road.transport != nil && self.bookmarkSyncingAccountId != userId && self.bookmarkSyncedAccountIdThisLaunch != userId {
                self.bookmarkSyncingAccountId = userId
                // 第四轮增量 11：同日记腿，捕获各路自己的 epoch 与任务代次。
                self.bookmarkSyncGeneration += 1
                let bookmarkEpoch = BearySyncRouter.epoch(for: road.kind)
                let bookmarkIdentity = BearySyncTaskIdentity(epoch: bookmarkEpoch, generation: self.bookmarkSyncGeneration)
                self.bookmarkSyncIdentity[userId] = bookmarkIdentity
                self.afterLANRowWrites(.bookmark, accountId: userId, runId: bookmarkIdentity.generation,
                                       roadKind: road.kind, transport: road.transport) { sync, current in
                    guard sync.bookmarkSyncIdentity[userId] == bookmarkIdentity,
                          sync.bookmarkSyncingAccountId == userId else { return }
                    guard current else {
                        sync.abandonBookmarkLeg(accountId: userId, runId: bookmarkIdentity.generation, succeeded: false)
                        return
                    }
                    guard !(road.transport is BearyLANSync)
                        || sync.armLegWatchdogOnQueue(.bookmark, accountId: userId, runId: bookmarkIdentity.generation) else { return }
                    sync.runBookmarkLeg(accountId: userId, identity: bookmarkIdentity, transportKind: road.kind, transport: road.transport)
                }
            }
            // profile-assets 腿：与收藏腿同批触发，单次往返；三条路
            // （iCloud／LAN／WebDAV）都有实现，本地路不跑。
            if road.kind != .local && road.transport != nil && self.profileAssetsSyncingAccountId != userId && self.profileAssetsSyncedAccountIdThisLaunch != userId {
                self.profileAssetsSyncingAccountId = userId
                self.profileAssetsSyncGeneration += 1
                let profileAssetsEpoch = BearySyncRouter.epoch(for: road.kind)
                let profileAssetsIdentity = BearySyncTaskIdentity(epoch: profileAssetsEpoch, generation: self.profileAssetsSyncGeneration)
                self.profileAssetsSyncIdentity[userId] = profileAssetsIdentity
                self.afterLANRowWrites(.profileAssets, accountId: userId, runId: profileAssetsIdentity.generation,
                                       roadKind: road.kind, transport: road.transport) { sync, current in
                    guard sync.profileAssetsSyncIdentity[userId] == profileAssetsIdentity,
                          sync.profileAssetsSyncingAccountId == userId else { return }
                    guard current else {
                        sync.abandonProfileAssetsLeg(accountId: userId, runId: profileAssetsIdentity.generation, succeeded: false)
                        return
                    }
                    guard !(road.transport is BearyLANSync)
                        || sync.armLegWatchdogOnQueue(.profileAssets, accountId: userId, runId: profileAssetsIdentity.generation) else { return }
                    sync.runProfileAssetsLeg(accountId: userId, identity: profileAssetsIdentity, transportKind: road.kind, transport: road.transport)
                }
            }
            // 附件腿：与收藏腿同批触发，单次交换＋字节补齐；
            // 大附件在途组合态停在同步中（同步条即进度）。
            if road.kind != .local && road.transport != nil && self.attachmentSyncingAccountId != userId && self.attachmentSyncedAccountIdThisLaunch != userId {
                self.attachmentSyncingAccountId = userId
                self.attachmentSyncGeneration += 1
                let attachmentIdentity = BearySyncTaskIdentity(epoch: BearySyncRouter.epoch(for: road.kind), generation: self.attachmentSyncGeneration)
                self.attachmentSyncIdentity[userId] = attachmentIdentity
                self.afterLANRowWrites(.attachments, accountId: userId, runId: attachmentIdentity.generation,
                                       roadKind: road.kind, transport: road.transport) { sync, current in
                    guard sync.attachmentSyncIdentity[userId] == attachmentIdentity,
                          sync.attachmentSyncingAccountId == userId else { return }
                    guard current else {
                        sync.abandonAttachmentLeg(accountId: userId, runId: attachmentIdentity.generation, succeeded: false)
                        return
                    }
                    guard !(road.transport is BearyLANSync)
                        || sync.armLegWatchdogOnQueue(.attachments, accountId: userId, runId: attachmentIdentity.generation) else { return }
                    sync.runAttachmentLeg(accountId: userId, identity: attachmentIdentity, transportKind: road.kind, transport: road.transport)
                }
            }
            // 发布后补拉待办：与全量同步守卫无关——本启动已同步过也照样重拉
            // （回前台 / 下拉刷新都经 kickForCurrentUser 进这里）；先推主线
            // 程快照（跨启动残留的待办也要在当日面板标“同步中”），再重拉。
            if refetchOwner.current() {
                self.publishPendingRefetch(owner: refetchOwner)
                self.drainPendingRefetch(owner: refetchOwner, force: force)
            }
            if let fallback { self.bindManualFallback(fallback) }
            self.publishCombinedSyncState(for: userId)
        }
    }

    /// outbox 退避定时器（本地化批2支5）：到期在同步队列上再
    /// kick 该账号（非 force，退避门会复核——期间有新脏篇到期
    /// 也一并带走）。调用方须在同步串行队列上；同账号只留一支，
    /// 重设先取消旧的。触发时复核当前账号：切号后旧账号的定时
    /// 器不替旧号发同步（其脏表留待下次登录该号时恢复）。
    func scheduleOutboxRetry(accountId: Int, atMs: Int) {
        outboxRetryWorkItems[accountId]?.cancel()
        let delay = max(0.1, Double(atMs - Date.nowMs) / 1000)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self else { return }
                self.outboxRetryWorkItems[accountId] = nil
                let current = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
                guard current == accountId else { return }
                self.kickIfNeeded(userId: accountId)
            }
        }
        outboxRetryWorkItems[accountId] = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func noteLoggedOut() {
        // LAN piece 2：登出即失效在途 LAN 轮次——必须在调用时立刻做，
        // 不能排进同步队列等排空：队列里若还积压着上一轮的活，bump 会
        // 滞后落到下一轮里（测试里 tearDown 的 logout bump 落到下个测试，
        // testUnpairBumpsLANEpoch 由此多 +2；生产里同理，登出后旧轮次
        // 回包可能在 bump 前到达并通过身份校验提交）。invalidateLANRuns
        // 自带锁，任意线程调用都安全；其余清态仍在队列上做。
        BearySyncRouter.invalidateLANRuns()
        // 片5：退出立刻失效在途本地桶并入（同 LAN 失效口径，不排队等）。
        localBucketMergeGenerationLock.lock()
        localBucketMergeGeneration += 1
        localBucketMergeGenerationLock.unlock()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.retireManualFallback()
            self.syncingAccountId = nil
            self.syncedAccountIdThisLaunch = nil
            self.trashSyncingAccountId = nil
            self.trashSyncedAccountIdThisLaunch = nil
            self.bookmarkSyncingAccountId = nil
            self.bookmarkSyncedAccountIdThisLaunch = nil
            self.profileAssetsSyncingAccountId = nil
            self.profileAssetsSyncedAccountIdThisLaunch = nil
            self.attachmentSyncingAccountId = nil
            self.attachmentSyncedAccountIdThisLaunch = nil
            self.diaryFailedAccountId = nil
            self.trashFailedAccountId = nil
            // 外腿登记全清：登出后旧账号的失败／在途不留给新身份，
            // 迟到收尾凭 runId 对不上登记、不会再写回来。
            for work in self.extraLegWatchdogs.values { work.cancel() }
            self.extraLegWatchdogs.removeAll()
            self.extraLegSyncing.removeAll()
            self.extraLegFailed.removeAll()
            self.extraLegRunIds.removeAll()
            self.pendingLANTrash.removeAll()
            self.pendingLANExports.removeAll()
            self.diaryTrashRoundAccounts.removeAll()
            self.manualSyncAccounts.removeAll()
            BearyICloudSyncActivity.reset()
            self.diaryFailureReasonText = nil
            self.trashFailureReasonText = nil
            for work in self.diaryWatchdogWorkItems.values { work.cancel() }
            self.diaryWatchdogWorkItems.removeAll()
            for work in self.trashWatchdogWorkItems.values { work.cancel() }
            self.trashWatchdogWorkItems.removeAll()
            self.syncRoundStartedAtByAccount.removeAll()
            self.syncRoundEndedAtByAccount.removeAll()
            self.diarySyncStartSequence.removeAll()
            self.trashSyncStartSequence.removeAll()
            // 第四轮增量 11：退出时令全部在途同步任务整体失效——已发请求的
            // 回包到达时凭任务身份校验丢弃，不提交、不记已同步。
            self.diaryRuns.removeAll()
            self.trashRuns.removeAll()
            self.diarySyncIdentity.removeAll()
            self.trashSyncIdentity.removeAll()
            self.bookmarkSyncIdentity.removeAll()
            self.profileAssetsSyncIdentity.removeAll()
            // LAN piece 2：登出即停全部 LAN 连接（轮次失效已在调用时做过）。
            BearySyncRouter.stopAllLANTransports()
            // 发布后补拉待办：退出即停整轮重拉（在途回包须匹配原请求和账号代际）；
            // 待办文件随账号桶由 purgeAccount 清掉，主线程快照同步清空。
            self.refetchAttempts.removeAll()
            // outbox 退避定时器：登出全取消，不替旧账号在后台重试
            // （脏表本身保留，下次登录 kick 按表恢复退避判定）。
            for work in self.outboxRetryWorkItems.values { work.cancel() }
            self.outboxRetryWorkItems.removeAll()
            DispatchQueue.main.async {
                self.currentFailedLegTitles = []
                self.pendingRefetchAccountId = nil
                self.pendingRefetchDayKeys = []
                guard self.currentSyncState != .usingLocal else { return }
                self.currentSyncState = .usingLocal
                BearyBroadcast.post(name: .bearySyncStateDidChange, object: nil)
            }
        }
    }
}
