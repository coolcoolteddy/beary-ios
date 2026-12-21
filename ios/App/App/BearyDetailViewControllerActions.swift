import UIKit

// O-2 拆分：停留埋点＋关闭/更多菜单/点赞/看图/引用动作（自 BearyDetailViewController.swift 纯搬移，零行为变化）

extension BearyDetailViewController {

    // MARK: - 停留埋点

    func reportDwell() {
        guard !dwellReported, let start = dwellStart, let entryId = entry.id, !entryId.isEmpty else { return }
        dwellReported = true
        // 共享 plumbing（BearyDwell）：App 保持无门槛直报，minimumMs 默认 0；
        // 网页 ≥1000ms 才报，与 App 已分叉，不统一门槛。
        BearyDwell.report(entryId: entryId, since: start)
    }

    // MARK: - 动作

    @objc func closeTapped() {
        BearySoundPlayer.suppressNavigationSounds()
        dismiss(animated: BearyMotion.animated(true), completion: nil)
    }

    @objc func moreTapped() {
        presentDetailMoreMenu()
    }

    /// 2026-11-11 详情 ⋯ 菜单迁底部弹窗（BearyConfirmSheet；原 actionSheet 文案/
    /// 顺序/语义全保留）：本人篇 编辑内容／收藏／快照／删除。未登录无菜单（⋯ 已藏）。
    /// 2026-12-06 本地优先收窄：举报／拉黑与“修改权限”整段删掉（可见性已死）。
    /// 收藏不做可见钮（2026-12-10 Li 定）：只进 ⋯ 菜单，书签图标，收藏／取消收藏切换。
    /// 编辑不限时（2026-12-08 Li 定去掉发布后 1 小时限制）；菜单项本身不置灰。
    /// 2026-12-11：菜单收进共用 builder（BearyDiaryMoreMenu），与时间线
    /// 同一份 8 行，行与图标见该文件；本函数只给回调，顺序/语义不动；
    /// 「编辑」随本次统一成「编辑内容」；置顶行随本次新增（时间线同款逻辑，
    /// 见 handlePinToggle）。保存为图片行接 builder 预留回调（#3213 已在
    /// main）；快照行暗格篇照常显示（2026-12-10 Li 定）。
    func presentDetailMoreMenu() {
        var groups: [[BearyConfirmSheet.Action]] = []
        if isAuthor {
            groups = BearyDiaryMoreMenu.groupedActions(for: entry, in: self, config: BearyDiaryMoreMenu.Config(
                onPinToggle: { [weak self] in self?.handlePinToggle() },
                onEdit: { [weak self] in
                    guard let self = self else { return }
                    self.onEdit?(self.entry)
                },
                // 暗格篇照常用快照（2026-12-10 Li 定，main 已落地）：门在打开
                // 日记那一步，菜单行不按 isArchived 藏。游客本地篇照常
                // 显示（与卡片菜单一致）：快照已是本地真源，列表只读本地。
                showSnapshot: true,
                onSnapshot: { [weak self] in
                    guard let self = self else { return }
                    self.presentSnapshotList()
                },
                onVaultSheet: { [weak self] in
                    guard let self = self else { return }
                    self.presentVaultSheet()
                },
                // 上锁行（日记上锁已合入 main）：接 builder 预留的
                // isLocked／onLockToggle，行序与上锁支定版一致（暗格之后）。
                isLocked: entry.isFaceLocked,
                onLockToggle: { [weak self] in self?.toggleDiaryLock() },
                // 保存为图片（分享成图 v11，#3213 已合入 main）：接 builder
                // 预留的 onSaveAsImage，先开开关页再离屏渲染走系统分享。
                onSaveAsImage: { [weak self] in
                    guard let self = self else { return }
                    self.presentShareImageOptions()
                },
                // 游客本地篇删除走本地回收站 -1 桶（容器 confirmAndDelete
                // 游客分支），恢复／彻底删除同走本地，不发服务端。
                onDelete: { [weak self] in
                    guard let self = self else { return }
                    self.onDelete?(self.entry)
                }
            ))
        }
        // 2026-11-17 底部弹窗取消行去掉：关闭走抓手下滑／点外收起，不再垫底放“取消”。
        // 审计 2026-11-02 弹窗组：present 不写死 animated，走减动效口径
        // （BearyConfirmSheet.show 内部已走 BearyMotion.animated）。
        BearyConfirmSheet.showGrouped(from: self, title: "", message: nil, groups: groups)
    }

    /// 菜单置顶入口（2026-12-11：详情页与时间线同一份菜单后新增；逻辑与
    /// 时间线 handlePinToggle／performPinToggle 同款，只改作用域）：
    /// 只对本人篇；已置顶篇点按即取消置顶（不弹确认）；未置顶篇已满 3 篇时
    /// 只弹 toast“最多置顶 3 篇”，不调接口、不改本地态；未满直接置顶。
    /// 上限判断走 BearyDiaryPin 共享记忆（列表＋记忆并集）：详情页只传本篇，
    /// 其余置顶篇靠记忆补数。置顶 3 篇人人可用，不走 Plus 门。
    func handlePinToggle() {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyDiaryPin.isOwn(entry) else { return }
        guard !pinBusy else { return }
        if entry.isPinned {
            performPinToggle(pinning: false)
        } else if BearyDiaryPin.isAtPinLimit(excluding: entryId, in: [entry]) {
            // 置顶达上限 warning（时间线同口径）：与上限 toast 同发，只震一次。
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: view, message: NSLocalizedString("diary_pin.limit_reached", comment: ""))
        } else {
            performPinToggle(pinning: true)
        }
    }

    /// 置顶执行（时间线 performPinToggle 同款流程，详情页作用域）：
    /// 乐观更新本页 entry（菜单标题下次打开即翻转）＋经 onPinChanged 交容器
    /// 刷新时间线模型；成功后以服务端回包为准再对一次；失败回滚原态＋toast。
    /// 成功不弹 toast（时间线同款）；详情页无时间线行可摇头，失败只 toast。
    func performPinToggle(pinning: Bool) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 第九轮 01：发起时捕获账号，回包先复核仍是同一账号——切号后旧号的
        // 置顶回包不得改新号页面的列表与置顶记忆。
        let requestAccountId = SessionManager.shared.currentUser?.id
        pinBusy = true
        let originalTarget = entry
        var optimistic = entry
        optimistic.pinned = pinning ? 1 : 0
        optimistic.pinnedAt = pinning ? Date.nowMs : nil
        entry = optimistic
        onPinChanged?(optimistic)
        persistPinLocally(optimistic)
        if !BearyDiaryPin.needsServer(entry) {
            // 本地独有／只留本机／游客篇只落本地，不调服务端、不进 outbox。
            pinBusy = false
            BearyDiaryPin.notePinResult(entryId: entryId, pinned: pinning)
            // 置顶/取消落地 selection（与收藏同档，时间线同口径）：四路终态
            // 各震一次，失败回滚不震。
            BearyHaptics.selection()
            return
        }
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // pinBusy 复位，否则置顶钮永久卡住。
            pinBusy = false
            BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
            BearyHaptics.selection()
            BearyToast.show(in: view, message: NSLocalizedString("offline.toast.queued", comment: ""))
            return
        }
        let completion: (Result<BearyAPI.PinResponse, APIError>) -> Void = { [weak self] result in
            DispatchQueue.main.async {
                guard let strongSelf = self else { return }
                strongSelf.pinBusy = false
                guard SessionManager.shared.currentUser?.id == requestAccountId else { return }
                switch result {
                case .success(let resp):
                    var updated = optimistic
                    if let pinned = resp.pinned { updated.pinned = pinned ? 1 : 0 }
                    if let pinnedAt = resp.pinnedAt { updated.pinnedAt = pinnedAt } else if !pinning { updated.pinnedAt = nil }
                    strongSelf.entry = updated
                    strongSelf.persistPinLocally(updated)
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                    BearyHaptics.selection()
                    strongSelf.onPinChanged?(updated)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
                        BearyHaptics.selection()
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                    } else {
                        strongSelf.entry = originalTarget
                        strongSelf.persistPinLocally(originalTarget)
                        strongSelf.onPinChanged?(originalTarget)
                        if case .unauthorized = err {
                            // 401 对齐通用规则（数据同步审阅 c）：只回滚，不弹 toast、
                            // 不摇头——全局 onUnauthorized 已清态并走统一登录门。
                        } else {
                            // 回滚前复核一次：服务端若已是目标态（回包丢了／别处
                            // 已写），静默保留成功态，不回滚、不提示；否则回滚＋
                            // 原失败反馈。
                            BearyRollbackRefetch.refetch(
                                fetch: { completion in BearyAPI.shared.fetchEntry(id: entryId, completion: completion) },
                                matches: { $0.isPinned == pinning }
                            ) { [weak strongSelf] server in
                                guard let strongSelf = strongSelf,
                                      SessionManager.shared.currentUser?.id == requestAccountId else { return }
                                if let server = server {
                                    var updated = optimistic
                                    updated.pinned = server.isPinned ? 1 : 0
                                    updated.pinnedAt = server.pinnedAt
                                    strongSelf.entry = updated
                                    strongSelf.persistPinLocally(updated)
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                                    BearyHaptics.selection()
                                    strongSelf.onPinChanged?(updated)
                                    // 复核成功即静默保留成功态（审阅 #6「不提示」）：
                                    // 成功 toast 是正常回包路径的反馈，复核路径不补。
                                } else {
                                    strongSelf.entry = originalTarget
                                    strongSelf.persistPinLocally(originalTarget)
                                    strongSelf.onPinChanged?(originalTarget)
                                    BearyToast.show(in: strongSelf.view, message: BearyDiaryPin.errorMessage(for: err, pinning: pinning))
                                }
                            }
                        }
                    }
                }
            }
        }
        if pinning {
            BearyAPI.shared.pinEntry(id: entryId, completion: completion)
        } else {
            BearyAPI.shared.unpinEntry(id: entryId, completion: completion)
        }
    }

    /// 置顶本地先行落盘：只改 pinned 两字段补丁，盘上无此篇回落整篇 upsert。
    func persistPinLocally(_ target: Entry) {
        guard let targetId = target.id, !targetId.isEmpty else { return }
        let pinAccount = BearyDiaryPin.pinAccountId(for: target)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: pinAccount) {
            if !BearyEntrySyncStore.patchPinned(accountId: pinAccount, entryId: targetId, pinned: target.pinned, pinnedAt: target.pinnedAt) {
                _ = BearyEntrySyncStore.upsertEntry(accountId: pinAccount, entry: target)
            }
        }
    }

    /// 冲突清单第 4 条：快照列表（2026-11-14 Li 定版：底部弹窗两层，不再走全屏 modal 导航栈）。
    /// 「恢复到编辑器」经 onRestoreSnapshotToEditor 交容器开编辑器（快照文字预填、手动保存）。
    func presentSnapshotList() {
        // 暗格篇照常用快照（2026-12-10 Li 定）：Face ID 门在打开日记那一步，此处不再二次拦。
        guard entry.id?.isEmpty == false else { return }
        // 日记上锁（2026-12-11）：已上锁的篇看快照先过 Face ID（2026-12-10 暗格
        // 同款：已有快照不删，看之前过 Face ID）；取消／失败不打开。
        // 锁态查本机日文件最新值（批3支11 快照缓存先画后更不能吃过期
        // flag：别处刚上锁、详情副本还没刷新时，缓存正文不许先露）。
        // 暗格篇的门仍在打开日记那一步（2026-12-10 定版，不二次拦）。
        if BearyDiaryLock.isLocked(entry: entry) {
            BearyDiaryLock.requestAccessIfLocked(entry: entry) { [weak self] granted in
                guard let self = self else { return }
                guard granted else { return }
                self.presentSnapshotListVerified()
            }
            return
        }
        presentSnapshotListVerified()
    }

    /// 快照列表本体（presentSnapshotList 验锁后的落点）。
    func presentSnapshotListVerified() {
        BearySnapshotListViewController.show(from: self, entry: entry) { [weak self] snapshot in
            guard let self = self else { return }
            self.onRestoreSnapshotToEditor?(self.entry, snapshot)
        }
    }

    /// 日记上锁切换（2026-12-11）：先验 Face ID（上锁与取消上锁都要验），通过后
    /// 写盘，成功后更新本页 entry、经 onLockChanged 交容器刷新时间线；写盘失败
    /// 只 toast、不改界面。取消／失败静默留在原地。已上锁的详情页本身照常显示
    /// 内容（开详情时已验过一次），不关页。
    func toggleDiaryLock() {
        guard entry.id?.isEmpty == false else { return }
        let targetLocked = !entry.isFaceLocked
        BearyDiaryLock.requestAccessToChange(entry: entry) { [weak self] granted in
            guard let self = self else { return }
            guard granted else { return }
            guard let updated = BearyDiaryLock.setLocked(entry: self.entry, locked: targetLocked) else {
                BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                return
            }
            self.entry = updated
            self.onLockChanged?(updated)
        }
    }

    /// 暗格隐私页（2026-12-09 暗格；2026-12-13 只留本机入口挪到这里）：
    /// 移入时选同步范围、已在暗格移出或改同步范围；编辑页无开关。
    /// 变化经 onVaultChanged 交容器（更新本页 entry、刷新时间线；新移入后关详情）。
    func presentVaultSheet() {
        guard entry.id?.isEmpty == false else { return }
        vaultSheetOpenedArchived = entry.isArchived
        BearyDiaryVaultSheetViewController.show(from: self, entry: entry) { [weak self] updated in
            guard let self = self else { return }
            self.entry = updated
            // 本地化批4支17：转入暗格即逐出本人媒体持久库（图＋封面
            // ＋视频）；移出暗格重新登记，后续渲染按需取回落盘。
            if updated.isArchived {
                BearyImageLoader.shared.evictEntryImages(keys: updated.images ?? [], videoKey: updated.videoKey, posterKey: updated.videoPosterKey)
            } else {
                BearyOwnMediaStore.register(entry: updated, accountId: BearyImageLoader.shared.currentAccountId)
            }
            self.onVaultChanged?(updated)
        }
    }

    /// 分享成图 v11：开开关页（头像昵称／日期／logo，默认全开）；渲染与系统分享在开关页内完成。
    func presentShareImageOptions() {
        BearyShareImageOptionsViewController.show(from: self, entry: entry)
    }

    /// 批 B：回应入口只剩行末 + 钮（首页 feedAddButton 同款）；旧“写回应…”
    /// 实心钮与操作行回应钮已删，本函数即 + 钮动作。
    @objc func emoteAddTapped() {
        presentEmotePicker()
    }

    /// 点已贴的 chip：打开弹窗换一个，或点已贴的同一个取消。
    @objc func emoteChipTapped(_ sender: UIButton) {
        presentEmotePicker()
    }

    /// 审计 P2-14：图片重试（广场同款 bearyFeedPerformRetry）。
    @objc func detailImageRetryTapped(_ sender: BearyFeedRetryButton) {
        bearyFeedPerformRetry(sender)
    }

    @objc func imageTapped(_ sender: UITapGestureRecognizer) {
        guard let slot = sender.view as? UIImageView else { return }
        detailImageActivated(index: slot.tag, slot: slot)
    }

    /// 图片激活入口（点按手势与 VoiceOver 双击共用）。
    func detailImageActivated(index: Int, slot: UIImageView) {
        // 实况长按后的抬手点按：压住一次，不进灯箱（卡片同款 suppressTapUntil）。
        if index >= 0, index < imageSlotLiveViews.count,
           let until = imageSlotLiveViews[index].suppressTapUntil, until > Date() {
            return
        }
        openImageViewer(index: index, thumbnail: slot.image, originFrame: slot.convert(slot.bounds, to: nil), focusReturnElement: slot, originCornerRadius: slot.layer.cornerRadius)
    }

    /// 内联九宫格点格：与图片条 imageTapped 同款开灯箱（只差原处来自格子）。
    func inlineGridCellTapped(index: Int, frame: CGRect?, thumbnail: UIImage?) {
        openImageViewer(index: index, thumbnail: thumbnail, originFrame: frame, focusReturnElement: nil)
    }

    /// 点图开灯箱（图片条／内联网格共用）：下标取 imageKeys 全量；无障碍：
    /// 关闭后焦点回被点的缩略图。关场回当前图原处——九宫格档取网格格子，
    /// 横列档取图片条槽位，槽位被图片条横向滚出视口时返回 nil、走淡出兜底。
    func openImageViewer(index: Int, thumbnail: UIImage?, originFrame: CGRect?, focusReturnElement: UIView?, originCornerRadius: CGFloat = BearyCorners.single) {
        guard !imageKeys.isEmpty, index >= 0, index < imageKeys.count else { return }
        if presentedViewController != nil { return }
        // 默认示例日记：bundle: 图走本地图模式直显，不拼服务端 URL。
        if let localImage = BearySampleDiaries.bundledImage(forKey: imageKeys[index]) {
            presentImageViewer(startIndex: 0, localImages: [localImage], thumbnail: thumbnail, originFrame: originFrame, originCornerRadius: originCornerRadius) { viewer in
                viewer.focusReturnElement = focusReturnElement
                viewer.dismissOriginProvider = { [weak self] index in
                    guard let self = self else { return nil }
                    if !self.inlineGridView.isHidden {
                        return self.inlineGridView.origin(at: index)
                    }
                    guard index >= 0, index < self.imageSlots.count else { return nil }
                    let slot = self.imageSlots[index]
                    guard !slot.isHidden else { return nil }
                    let frame = slot.convert(slot.bounds, to: nil)
                    let visible = self.imagesScrollView.convert(self.imagesScrollView.bounds, to: nil)
                    guard frame.intersects(visible) else { return nil }
                    return (frame: frame, element: slot)
                }
            }
            return
        }
        presentImageViewer(imageKeys: imageKeys, liveVideos: entry.liveVideos, startIndex: index, thumbnail: thumbnail, originFrame: originFrame, originCornerRadius: originCornerRadius) { viewer in
            viewer.focusReturnElement = focusReturnElement
            viewer.dismissOriginProvider = { [weak self] index in
                guard let self = self else { return nil }
                // 九宫格档：原处在内联网格里（图片条已隐藏）。
                if !self.inlineGridView.isHidden {
                    return self.inlineGridView.origin(at: index)
                }
                guard index >= 0, index < self.imageSlots.count else { return nil }
                let slot = self.imageSlots[index]
                guard !slot.isHidden else { return nil }
                let frame = slot.convert(slot.bounds, to: nil)
                let visible = self.imagesScrollView.convert(self.imagesScrollView.bounds, to: nil)
                guard frame.intersects(visible) else { return nil }
                return (frame: frame, element: slot)
            }
        }
    }

    @objc func quoteTapped() {
        guard let quoteId = entry.quote?.id ?? entry.quoteId, !quoteId.isEmpty else { return }
        // gone/locked 卡不导航；其余一律经容器先校验可见性再放行（私密显占位）。
        // 本地回填的引用体不在 entry 里，占位态点按已由引用卡 isGoneState 拦住。
        if entry.quote?.gone == true || entry.quote?.locked == true { return }
        guard navigationThrottle.tryFire(interval: 0.8) else { return }
        onQuoteTapped?(quoteId)
    }

    /// 引用卡展开后重算滚动内容高（审计第十轮第 4 项）：卡片在 bodyStack 内，
    /// 行数放开后 intrinsic 高变大。A5：开启减少动态效果时直接落终态，
    /// 不播视觉动画；A6：不再用 layoutIfNeeded 插值布局——先无动画结算
    /// 最终布局，再对引用卡做 0.26s transform/opacity 视觉过渡。
    func notifyQuoteExpanded() {
        // A5：减动效直接落终态。
        if UIAccessibility.isReduceMotionEnabled {
            UIView.performWithoutAnimation {
                self.view.layoutIfNeeded()
            }
            return
        }
        // A6：先结算最终布局（无插值），再播视觉过渡。
        UIView.performWithoutAnimation {
            self.view.layoutIfNeeded()
        }
        quoteView.transform = CGAffineTransform(translationX: 0, y: 4)
        quoteView.alpha = 0.75
        UIView.animate(withDuration: BearyMotion.normal, delay: 0, options: [.curveEaseOut, .beginFromCurrentState], animations: {
            self.quoteView.transform = .identity
            self.quoteView.alpha = 1
        }, completion: { [weak self] _ in
            self?.quoteView.transform = .identity
            self?.quoteView.alpha = 1
        })
    }
}
