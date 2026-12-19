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
        let local = BearyBookmarkSyncStore.syncRecords(accountId: accountId)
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
                          self.identityMatches(identity, kind: transportKind) else {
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
                        _ = BearyBookmarkSyncStore.applyRemote(remote, accountId: accountId)
                        self.bookmarkSyncedAccountIdThisLaunch = accountId
                        self.abandonBookmarkLeg(accountId: accountId, runId: identity.generation, succeeded: true)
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
