import Foundation

// O-2 拆分续：收藏腿（#3204 新增；按拆分口径与日记腿
// BearyEntrySyncDiary.swift／回收站腿 BearyEntrySyncTrash.swift 同构，单列一文件）。

extension BearyEntrySync {

    // MARK: - 收藏腿

    /// 收藏腿：一次往返——本地全集交给 transport 合并，对端全集合并回本地。
    /// 在途守卫与任务身份校验与日记腿同口径：旧任务回包一律丢弃；
    /// 退出清理代次不符即丢弃（不记失败，下次 kick 重跑）。
    /// 失败汇报组合态（显示失败、不再静默），下次 kick 重试。
    /// 收尾前在主线程做账号守卫（同日记腿收尾）。
    func runBookmarkLeg(accountId: Int, identity: BearySyncTaskIdentity, transportKind: BearySyncTransportKind, transport: BearySyncTransport?) {
        guard let transport = transport else {
            abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
            return
        }
        let admission = BearyBookmarkSyncStore.remoteAdmission()
        guard let local = BearyBookmarkSyncStore.syncRecordsIfReadable(accountId: accountId) else {
            abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: false)
            return
        }
        guard BearyBookmarkSyncStore.remoteAdmissionIsCurrent(admission) else {
            abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
            return
        }
        let purgeGenerationAtKick = self.purgeGeneration(forAccountId: accountId)
        transport.syncBookmarks(local) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard Self.accountMatchesCurrentUser(accountId) else {
                    self.queue.async { self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil) }
                    return
                }
                self.queue.async {
                    guard self.bookmarkSyncingAccountId == accountId,
                          self.bookmarkSyncIdentity[accountId] == identity,
                          self.identityMatches(identity, kind: transportKind, transport: transport) else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "bookmark reply discarded, stale identity")
                        self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                        return
                    }
                    if self.purgeGeneration(forAccountId: accountId) != purgeGenerationAtKick {
                        self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                        return
                    }
                    switch result {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyEntrySync", "bookmark sync failed: %@", error.localizedDescription)
                        self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: false)
                    case .success(let remote):
                        switch BearyBookmarkSyncStore.mergeRemote(remote, accountId: accountId, admission: admission) {
                        case .stale:
                            self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                        case .failed:
                            self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: false)
                        case .changed, .unchanged:
                            self.bookmarkSyncedAccountIdThisLaunch = accountId
                            self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: true)
                        }
                    }
                }
            }
        }
    }

    /// 清收藏腿在途标志与任务身份并汇报组合态（调用方须在同步
    /// 串行队列上；succeeded 为 nil 指身份作废／没跑，不记失败）。
    func abandonBookmarkLeg(accountId: Int, runId: Int, succeeded: Bool?) {
        // 旧轮迟到收尾不碰新轮登记：只有现存身份仍是本轮才清。
        if bookmarkSyncIdentity[accountId]?.generation == runId {
            if bookmarkSyncingAccountId == accountId { bookmarkSyncingAccountId = nil }
            bookmarkSyncIdentity[accountId] = nil
        }
        if let succeeded = succeeded {
            noteLegFinishedOnQueue(.bookmark, accountId: accountId, runId: runId, succeeded: succeeded)
        } else {
            noteLegClearedOnQueue(.bookmark, accountId: accountId, runId: runId)
        }
    }
}


extension BearyEntrySync {

    // MARK: - 同步排除集（2026-12-20 严重3；2026-12-30 专家 A 组收敛）

    /// 只留本机/已 purge 篇不产生任何同步内容：附件、评论、
    /// 收藏、日记本指派四腿共用这一处排除集（活篇＋回收站＋
    /// purge 集），不许逐腿各算——只查活篇的腿在篇进回收站后
    /// 会把附属记录外发。暗格篇随篇同步。排除集每轮现算
    /// （标记会变）。任一桶读不出回 nil：隐私过滤失败关闭，
    /// 调用方整腿/整请求放弃（评论腿只停评论、头像照走），
    /// 绝不以空排除集放行外发或入站。
    /// 排除集缓存（第 2 组增量化）：一轮同步现算 4–5 次、每次
    /// 全库解码。缓存键＝归档修订号＋purge 集：改只留本机/移入
    /// 回收站/恢复都写日文件推进修订号，彻底删除推进 purge 集，
    /// 任一变化即失效重算，飞行期改标记仍被下一算点挡住。
    private static let excludedCacheLock = NSLock()
    private static var excludedCache: (accountId: Int, revision: Int,
                                       purgeIds: Set<String>,
                                       excluded: Set<String>)?

    static func syncExcludedEntryIds(accountId: Int) -> Set<String>? {
        let interval = BearyPerf.begin(BearyPerf.Name.syncAttachmentExcluded)
        defer { BearyPerf.end(interval) }
        // 日文件损坏/缺篇时可读子集会漏掉只留本机篇、附件
        // fail-open 外发（2026-12-20 严重1）：存档不完整
        // 直接回 nil 整腿停外发，不拿子集算排除集（缓存命中
        // 前也先过此门，存档转损坏时不拿旧缓存放行）。
        guard !BearyEntrySyncStore.hasUnreadableLocalArchive(
                accountId: accountId) else { return nil }
        let revision = BearyEntrySyncStore.archiveRevision(accountId: accountId)
        let purgeIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        excludedCacheLock.lock()
        if let cache = excludedCache, cache.accountId == accountId,
           cache.revision == revision, cache.purgeIds == purgeIds {
            let cached = cache.excluded
            excludedCacheLock.unlock()
            return cached
        }
        excludedCacheLock.unlock()
        guard let entries = BearyEntrySyncStore
                .loadReadableEntries(accountId: accountId),
              BearyEntrySyncStore.loadCompletion(accountId: accountId)
                .map({ entries.count >= $0.entryCount }) ?? false,
              let trash = BearyTrashSyncStore
                .loadAll(accountId: accountId) else { return nil }
        var excluded = purgeIds
        for entry in entries
        where !entry.isSyncable {
            if let id = entry.id { excluded.insert(id) }
        }
        for item in trash
        where !item.isSyncable {
            excluded.insert(item.id)
        }
        excludedCacheLock.lock()
        excludedCache = (accountId, revision, purgeIds, excluded)
        excludedCacheLock.unlock()
        return excluded
    }

    /// 附件腿：本地全集（活项＋墓碑）交 transport 交换，
    /// 字节在 transport 内按哈希补齐（iCloud asset／LAN
    /// 媒体会话），合并集落本机 meta。身份/代次守卫同收藏腿。
    func runAttachmentLeg(accountId: Int, identity: BearySyncTaskIdentity,
                          transportKind: BearySyncTransportKind,
                          transport: BearySyncTransport?) {
        guard let transport = transport else {
            abandonAttachmentLeg(accountId: accountId,
                                 runId: identity.generation, succeeded: nil)
            return
        }
        guard let excluded = Self.syncExcludedEntryIds(
            accountId: accountId) else {
            // 排除集算不出：失败关闭，本轮不外发，下次
            // kick 重试（不记失败，同没跑口径）。
            abandonAttachmentLeg(accountId: accountId,
                                 runId: identity.generation,
                                 succeeded: nil)
            return
        }
        let local = BearyDiaryAttachmentStore.syncRecords(
            accountId: accountId, excludedEntryIds: excluded)
        let purgeGenerationAtKick = self.purgeGeneration(forAccountId: accountId)
        transport.syncAttachments(local) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard Self.accountMatchesCurrentUser(accountId) else {
                    self.queue.async {
                        self.abandonAttachmentLeg(
                            accountId: accountId,
                            runId: identity.generation, succeeded: nil)
                    }
                    return
                }
                self.queue.async {
                    guard self.attachmentSyncingAccountId == accountId,
                          self.attachmentSyncIdentity[accountId] == identity,
                          self.identityMatches(identity, kind: transportKind, transport: transport)
                    else {
                        self.abandonAttachmentLeg(
                            accountId: accountId,
                            runId: identity.generation, succeeded: nil)
                        return
                    }
                    if self.purgeGeneration(forAccountId: accountId)
                        != purgeGenerationAtKick {
                        self.abandonAttachmentLeg(
                            accountId: accountId,
                            runId: identity.generation, succeeded: nil)
                        return
                    }
                    switch result {
                    case .failure(let error):
                        BearyLog.debug(
                            tag: "BearyEntrySync",
                            "attachment sync failed: %@",
                            error.localizedDescription)
                        // 附件腿失败不毒化组合态（大附件/旧
                        // 对端不认 op 时日记照常 synced），
                        // 下次 kick 重试；进度只看同步条。
                        self.abandonAttachmentLeg(
                            accountId: accountId,
                            runId: identity.generation, succeeded: nil)
                    case .success(let remote):
                        // 落盘前现算排除集（飞行期改只留本机
                        // 的篇入站也不落）；算不出或落盘失败
                        // 记失败且不置本启动已同步，下次 kick
                        // 整轮重试，绝不误报成功丢合并集。
                        guard let excludedNow = Self
                                .syncExcludedEntryIds(
                                    accountId: accountId),
                              BearyDiaryAttachmentStore
                                .applyRemoteAttachments(
                                    remote, accountId: accountId,
                                    excludedEntryIds: excludedNow)
                                != nil else {
                            BearyLog.debug(
                                tag: "BearyEntrySync",
                                "attachment apply failed")
                            self.abandonAttachmentLeg(
                                accountId: accountId,
                                runId: identity.generation,
                                succeeded: false)
                            return
                        }
                        self.attachmentSyncedAccountIdThisLaunch = accountId
                        self.abandonAttachmentLeg(
                            accountId: accountId,
                            runId: identity.generation, succeeded: true)
                    }
                }
            }
        }
    }

    func abandonAttachmentLeg(accountId: Int, runId: Int, succeeded: Bool?) {
        if attachmentSyncIdentity[accountId]?.generation == runId {
            if attachmentSyncingAccountId == accountId {
                attachmentSyncingAccountId = nil
            }
            attachmentSyncIdentity[accountId] = nil
        }
        if let succeeded = succeeded {
            noteLegFinishedOnQueue(.attachments, accountId: accountId,
                                   runId: runId, succeeded: succeeded)
        } else {
            noteLegClearedOnQueue(.attachments, accountId: accountId,
                                  runId: runId)
        }
    }
}
