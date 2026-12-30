import Foundation

// 通用同步腿（切片 1）：profile-assets 腿，与收藏腿
// BearyEntrySyncBookmark.swift 同构、单列一文件。

extension BearyEntrySync {

    // MARK: - profile-assets 腿

    /// profile-assets 腿：一次往返——本地全集交给 transport 合并，
    /// 对端全集合并回本地；缺失媒体字节由各 transport 在交换内补齐
    /// （iCloud CKAsset／LAN 内联字节／WebDAV media/，落持久目录）。
    /// 在途守卫与任务身份校验与收藏腿同口径：旧任务回包一律丢弃；
    /// 退出清理代次不符即丢弃（不记失败，下次 kick 重跑）。
    /// 失败汇报组合态（与收藏腿同口径），下次 kick 重试。
    func runProfileAssetsLeg(accountId: Int, identity: BearySyncTaskIdentity, transportKind: BearySyncTransportKind, transport: BearySyncTransport?) {
        guard let transport = transport else {
            abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
            return
        }
        // 游客头像（LWW）／评论按
        // uuid 并集并入：在交换前做，本轮即把并入的记录带给
        // 对端，不等下一轮。外发集滤掉只留本机篇评论（syncSet）。
        _ = BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId)
        _ = BearyProfileAssetsStore.adoptGuestCommentsIfNeeded(accountId: accountId)
        let local = BearyProfileAssetsStore.syncSet(accountId: accountId)
        let purgeGenerationAtKick = self.purgeGeneration(forAccountId: accountId)
        transport.syncProfileAssets(local) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard Self.accountMatchesCurrentUser(accountId) else {
                    self.queue.async { self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: nil) }
                    return
                }
                self.queue.async {
                    guard self.profileAssetsSyncingAccountId == accountId,
                          self.profileAssetsSyncIdentity[accountId] == identity,
                          self.identityMatches(identity, kind: transportKind, transport: transport) else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "profile-assets reply discarded, stale identity")
                        self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                        return
                    }
                    if self.purgeGeneration(forAccountId: accountId) != purgeGenerationAtKick {
                        self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                        return
                    }
                    switch result {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyEntrySync", "profile-assets sync failed: %@", error.localizedDescription)
                        self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: false)
                    case .success(let remote):
                        _ = BearyProfileAssetsStore.applyRemote(remote, accountId: accountId)
                        if (transport as? BearyCloudKitSync)?.hasDeferredProfileComments == true {
                            self.profileAssetsSyncedAccountIdThisLaunch = nil
                            self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: nil)
                            return
                        }
                        self.profileAssetsSyncedAccountIdThisLaunch = accountId
                        self.abandonProfileAssetsLeg(accountId: accountId, runId: identity.generation, succeeded: true)
                    }
                }
            }
        }
    }

    /// 清 profile-assets 腿在途标志与任务身份并汇报组合态
    /// （调用方须在同步串行队列上；succeeded 为 nil 指身份作废／
    /// 没跑，不记失败）。
    func abandonProfileAssetsLeg(accountId: Int, runId: Int, succeeded: Bool?) {
        // 旧轮迟到收尾不碰新轮登记：只有现存身份仍是本轮才清。
        if profileAssetsSyncIdentity[accountId]?.generation == runId {
            if profileAssetsSyncingAccountId == accountId { profileAssetsSyncingAccountId = nil }
            profileAssetsSyncIdentity[accountId] = nil
        }
        if let succeeded = succeeded {
            noteLegFinishedOnQueue(.profileAssets, accountId: accountId, runId: runId, succeeded: succeeded)
        } else {
            noteLegClearedOnQueue(.profileAssets, accountId: accountId, runId: runId)
        }
    }

    /// 头像／评论刚在本机改过（编辑资料保存／迁移落盘／评论增删）时单独踢一脚
    /// 本腿：不等下一次整轮 kick、也不重跑日记／回收站腿。路仍按
    /// resolveRoad 当轮定死；本地路／无 transport 时静默放弃，
    /// 下次整轮 kick 的本腿会带上（记录已落盘，不丢）。
    /// 须在主线程调（currentUser 读取口径与 kickForCurrentUser 一致）。
    func kickProfileAssetsForCurrentUser() {
        let uid = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.profileAssetsSyncingAccountId != uid else { return }
            let road = self.resolveRoad(accountId: uid)
            guard road.kind != .local, road.transport != nil else { return }
            if uid == BearyGuestLANIdentity.accountId && road.transport == nil { return }
            self.profileAssetsSyncingAccountId = uid
            self.profileAssetsSyncGeneration += 1
            let epoch = BearySyncRouter.epoch(for: road.kind)
            let identity = BearySyncTaskIdentity(epoch: epoch, generation: self.profileAssetsSyncGeneration)
            self.profileAssetsSyncIdentity[uid] = identity
            self.noteLegStartedOnQueue(.profileAssets, accountId: uid, runId: identity.generation, roadKind: road.kind)
            self.runProfileAssetsLeg(accountId: uid, identity: identity, transportKind: road.kind, transport: road.transport)
        }
    }
}
