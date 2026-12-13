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
    /// 失败只记日志、不翻组合同步态（与收藏腿同口径），下次 kick 重试。
    func runProfileAssetsLeg(accountId: Int, identity: BearySyncTaskIdentity, transportKind: BearySyncTransportKind, transport: BearySyncTransport?) {
        guard let transport = transport else {
            abandonProfileAssetsLeg(accountId: accountId)
            return
        }
        // 游客头像／表情并入账号桶（账号无记录时）、游客评论按
        // uuid 并集并入：在交换前做，本轮即把并入的记录带给
        // 对端，不等下一轮。外发集滤掉只留本机篇评论（syncSet）。
        _ = BearyProfileAssetsStore.adoptGuestAvatarIfNeeded(accountId: accountId)
        _ = BearyProfileAssetsStore.adoptGuestEmojisIfNeeded(accountId: accountId)
        _ = BearyProfileAssetsStore.adoptGuestCommentsIfNeeded(accountId: accountId)
        let local = BearyProfileAssetsStore.syncSet(accountId: accountId)
        let purgeGenerationAtKick = self.purgeGeneration(forAccountId: accountId)
        transport.syncProfileAssets(local) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                guard Self.accountMatchesCurrentUser(accountId) else {
                    self.queue.async { self.abandonProfileAssetsLeg(accountId: accountId) }
                    return
                }
                self.queue.async {
                    guard self.profileAssetsSyncingAccountId == accountId,
                          self.profileAssetsSyncIdentity[accountId] == identity,
                          self.identityMatches(identity, kind: transportKind) else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "profile-assets reply discarded, stale identity")
                        self.abandonProfileAssetsLeg(accountId: accountId)
                        return
                    }
                    if self.purgeGeneration(forAccountId: accountId) != purgeGenerationAtKick {
                        self.abandonProfileAssetsLeg(accountId: accountId)
                        return
                    }
                    switch result {
                    case .failure(let error):
                        BearyLog.debug(tag: "BearyEntrySync", "profile-assets sync failed: %@", error.localizedDescription)
                        self.abandonProfileAssetsLeg(accountId: accountId)
                    case .success(let remote):
                        _ = BearyProfileAssetsStore.applyRemote(remote, accountId: accountId)
                        // 表情库可能刚同步到新条目／字节：通知选择器跟帧刷新。
                        NotificationCenter.default.post(
                            name: Notification.Name("BearyGIFLibraryDidChange"), object: nil)
                        self.abandonProfileAssetsLeg(accountId: accountId)
                        self.profileAssetsSyncedAccountIdThisLaunch = accountId
                    }
                }
            }
        }
    }

    /// 清 profile-assets 腿在途标志与任务身份（调用方须在同步串行队列上）。
    func abandonProfileAssetsLeg(accountId: Int) {
        if profileAssetsSyncingAccountId == accountId { profileAssetsSyncingAccountId = nil }
        profileAssetsSyncIdentity[accountId] = nil
    }

    /// 头像／表情／评论刚在本机改过（编辑资料保存／迁移落盘／表情增删／评论增删）时单独踢一脚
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
            self.runProfileAssetsLeg(accountId: uid, identity: identity, transportKind: road.kind, transport: road.transport)
        }
    }
}
