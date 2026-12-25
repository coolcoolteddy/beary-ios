import UIKit

// O-2 拆分：恢复／彻底删除（自 BearyTrashViewController.swift 纯搬移，零行为变化）

extension BearyTrashViewController {

    // MARK: - 恢复 / 彻底删除

    /// U17：进行中按钮置灰/降透明度 + 文案改“恢复中…/删除中…”，结束恢复原态。
    func setRowButtonBusy(_ button: UIButton, busy: Bool, busyTitle: String, idleTitle: String) {
        button.isEnabled = !busy
        button.alpha = busy ? 0.5 : 1
        button.setTitle(busy ? busyTitle : idleTitle, for: .normal)
    }

    @objc func restoreTapped(_ sender: UIButton) {
        // 一键清空收集／执行期间单篇操作互斥，防快照后恢复被误删。
        guard trashEmptying == false else { return }
        guard let trashValue = restoreEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        // 临到期假条目恢复只摘假行，不落盘、不传播。
        if identifier.hasPrefix("dev-fake-trash") {
            BearyDevPreviewState.trashFakeRemovedIds.insert(identifier)
            removeRow(identifier: identifier)
            showToast(message: NSLocalizedString("trash.restored.generic", comment: ""))
            return
        }
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        trashBusyIdentifiers.insert(identifier)
        // 乐观恢复（本批 ⑧）：行先走，不等回包——点按即退场，失败时按原位
        // 插回＋toast，可再点重试。行既已摘掉，同行彻底删除钮随行消失，
        // 不再另行禁用；purge 确认处的复验守卫（trashBusyIdentifiers）仍拦
        // 住在途期间经刷新重现的行，不会双请求齐飞。
        let restoreIndex = trashItems.firstIndex(where: { $0.entryIdentifier == identifier }) ?? trashItems.count
        removeRow(identifier: identifier)
        // 在途切号门：发起时捕获账号 ID 与鉴权代际（通知页 P1-21 同款口径）。
        // 回调先比对两者，任一对不上即旧登录态回包：只清在途标记（行已乐观
        // 摘掉、落盘未动，切回账号后重拉即恢复），其余一律丢弃，不动当前页、
        // 不清任何桶。
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        // 恢复统一本地先行（批1止血支3）：快照还原落盘＋清桶为
        // 唯一真相，传播随后走同步路，不发服务端恢复请求；
        // 游客／只留本机／已同步篇同一条路。
        restoreDeviceOnlyLocally(identifier: identifier, trashValue: trashValue,
                                 restoreIndex: restoreIndex, requestAccountId: requestAccountId,
                                 requestAuthEpoch: requestAuthEpoch,
                                 markDeviceOnly: trashValue.isDeviceOnly)
    }

    /// 只留本机条目本地恢复：快照（删帖进桶时存的完整 Entry）还原
    /// 落盘后清桶；无快照的旧条目按 TrashItem 字段拼一篇（标签／
    /// 地点等 TrashItem 没有的字段无从还原）。落盘失败行插回＋toast。
    func restoreDeviceOnlyLocally(identifier: String, trashValue: TrashItem, restoreIndex: Int, requestAccountId: Int?, requestAuthEpoch: Int, markDeviceOnly: Bool = true) {
        let accountId = requestAccountId ?? SessionManager.localAccountId
        var entry = trashValue.entrySnapshot ?? Self.entryFromTrashItem(trashValue)
        // 游客本地恢复不打只留本机标记：登录后仍可随账号同步。
        entry.deviceOnly = markDeviceOnly ? true : nil
        if trashValue.isLocalOrigin { entry.localOrigin = true }
        if trashValue.isVaulted { entry.archived = 1 }
        if trashValue.isFaceLocked { entry.faceLocked = 1 }
        entry.updatedAt = Date.nowMs
        let entryToSave = entry
        let propagate = trashValue.isSyncable
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            let ok = BearyTombstonePropagation.writeRestore(accountId: accountId, entry: entryToSave)
            if ok {
                BearyLocalNotifications.shared.refreshAll(force: true)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.trashBusyIdentifiers.remove(identifier)
                // 切号后迟到的恢复结果：落盘仍属发起账号，但不回写当前页、
                // 不弹成功或失败 toast，避免旧账号结果出现在新账号界面。
                guard self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) == false else {
                    return
                }
                guard ok else {
                    self.reinsertRestoredRow(trashValue: trashValue, at: restoreIndex)
                    self.showToast(message: NSLocalizedString("trash.restore.failed", comment: ""))
                    return
                }
                self.trashRemovedDuringSilentRefresh.insert(identifier)
                // 恢复落盘成功给 selection（与收藏/批量完成同档）；
                // 乐观摘行时不震，失败回滚只 toast 不震。
                BearyHaptics.selection()
                BearyTombstonePropagation.noteRestored(entryId: identifier, accountId: accountId, propagate: propagate)
                self.showToast(
                    message: NSLocalizedString("trash.restored.generic", comment: ""),
                    actionTitle: NSLocalizedString("trash.restored.view_entry", comment: "")) { [weak self] in
                    guard let self = self else { return }
                    if trashValue.isVaulted {
                        BearyDiaryVaultGate.requestAccess { [weak self] granted in
                            guard granted else { return }
                            self?.onOpenEntry?(identifier)
                        }
                    } else if trashValue.isFaceLocked {
                        BearyDiaryLock.requestAccessIfLocked(entry: entryToSave) { [weak self] granted in
                            guard granted else { return }
                            self?.onOpenEntry?(identifier)
                        }
                    } else {
                        self.onOpenEntry?(identifier)
                    }
                }
                self.onRestored?(trashValue)
            }
        }
    }

    /// 恢复落盘失败回滚：把该篇按原位插回回收站列表（原位按点按时在
    /// trashItems 里的下标，越界时夹到末尾；行已在时不重复插）。
    func reinsertRestoredRow(trashValue: TrashItem, at index: Int) {
        let identifier = trashValue.entryIdentifier
        guard trashItems.contains(where: { $0.entryIdentifier == identifier }) == false else { return }
        let clampedIndex = max(0, min(index, trashItems.count))
        trashItems.insert(trashValue, at: clampedIndex)
        updateListRowsIncrementally()
        renderStateViews()
    }

    /// 无快照旧条目拼 Entry（字段以 TrashItem 为限）。
    static func entryFromTrashItem(_ item: TrashItem) -> Entry {
        var dict: [String: Any] = ["id": item.id, "device_only": true]
        if let content = item.content { dict["content"] = content }
        if let title = item.title { dict["title"] = title }
        if let imageKeys = item.imageKeys { dict["images"] = imageKeys }
        if let createdAt = item.createdAt { dict["created_at"] = createdAt }
        if let publishAt = item.publishAt { dict["publish_at"] = publishAt }
        if let tzName = item.tzName { dict["tz_name"] = tzName }
        if let visibility = item.visibility { dict["visibility"] = visibility }
        if let published = item.published { dict["is_public"] = published == 1 }
        if item.isVaulted { dict["archived"] = 1 }
        if item.isFaceLocked { dict["face_locked"] = 1 }
        if let data = try? JSONSerialization.data(withJSONObject: dict),
           let entry = try? BearyJSON.decoder.decode(Entry.self, from: data) {
            return entry
        }
        // 解码兜底不应发生（字段均为模型内类型）；返回仅带 id 的篇，
        // upsert 会因无 createdAt 落盘失败并走恢复失败回滚。
        var fallback = Entry()
        fallback.id = item.id
        fallback.deviceOnly = true
        return fallback
    }

    @objc func purgeTapped(_ sender: UIButton) {
        guard trashEmptying == false else { return }
        guard let trashValue = purgeEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        // 临到期假条目彻底删除只摘假行，不写墓碑、不传播。
        if identifier.hasPrefix("dev-fake-trash") {
            BearyDevPreviewState.trashFakeRemovedIds.insert(identifier)
            removeRow(identifier: identifier)
            return
        }
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        let summary = trashSummary(trashValue)
        let shortSummary = summary.truncated(to: 60)
        // 审计 r16 第 16 项：改走共享确认底 sheet（原系统 UIAlertController
        // .alert，标题/正文/按钮文案一字不动；“彻底删除”为危险动作红底）。
        // 叉叉/遮罩/下滑关闭与点“取消”同义（不发请求）。
        BearyConfirmSheet.show(
            from: self,
            title: NSLocalizedString("trash.delete_confirm_title", comment: ""),
            message: String(format: NSLocalizedString("trash.delete_confirm_message", comment: ""), shortSummary),
            actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("trash.delete_permanently", comment: ""), style: .destructive) { [weak self] in
            guard let self = self else { return }
            // 扫荡 B：确认时再验一次 busy。入口处守卫拦不住已弹出的确认框：
            // 框在屏时点恢复可正常在途，确认后若不复验，恢复与彻底删除
            // 双请求齐飞，恢复成功后删除回 409 还会误弹“删除失败，请重试”。
            // 复验拦住时直接收框、不发请求、不弹 toast（行已由恢复带走）。
            guard !self.trashBusyIdentifiers.contains(identifier) else { return }
            self.trashBusyIdentifiers.insert(identifier)
            self.setRowButtonBusy(sender, busy: true, busyTitle: NSLocalizedString("trash.deleting", comment: ""), idleTitle: NSLocalizedString("trash.delete_permanently", comment: ""))
            // 扫荡 B：同行恢复钮在途期间一并禁用（与 restoreTapped 对称），
            // 标题不动，只禁点按，结束时与删除钮一起恢复。
            let restoreSibling = self.restoreEntries.button(forID: identifier)
            restoreSibling?.isEnabled = false
            restoreSibling?.alpha = 0.5
            // 在途切号门：确认框可能横跨一次切号，故在真正发起处（而非
            // purgeTapped 入口）捕获账号 ID 与鉴权代际；失配口径与恢复处一致。
            let requestAccountId = SessionManager.shared.currentUser?.id
            let requestAuthEpoch = BearyAPI.shared.authEpoch
            let finishPurge: (Result<Void, APIError>) -> Void = { [weak self] result in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(sender, busy: false, busyTitle: NSLocalizedString("trash.deleting", comment: ""), idleTitle: NSLocalizedString("trash.delete_permanently", comment: ""))
                    restoreSibling?.isEnabled = true
                    restoreSibling?.alpha = 1
                    if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                        return
                    }
                    switch result {
                    case .success:
                        // 静态性能修复：彻底删除成功即逐出该篇图片的本机缓存
                        //（trashValue.imageKeys 为服务端透传的原篇图片 keys；
                        // 此前只靠 24 小时 TTL 自然过期）。只清本机缓存。
                        BearyImageLoader.shared.evictEntryImages(keys: trashValue.imageKeys ?? [])
                        // 文件附件：彻底删除成功即清该篇的附件 sidecar 整目录
                        //（恢复不删，只清彻底删除；账号用草稿桶的当前账号，与附件落盘桶一致）。
                        // 附件桶用 purge 桶 uid（游客 -1）：传当前账号
                        // id 时游客为 nil、附件目录函数无操作，游客
                        // 彻底删除附件实际不删（2026-12-20 严重1）。
                        BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: identifier, accountId: requestAccountId ?? SessionManager.localAccountId)
                        // 彻底删除成功反馈与日记删除同口径（2026-12-20
                        // 分档定版）：墓碑落盘成功才给 swoosh + light，
                        // 失败分支只摇头 + toast。双开关门控在内部。
                        BearySoundPlayer.play(.deleteSwoosh)
                        BearyHaptics.press()
                        self.removeRow(identifier: identifier)
                        // 防回插 + 后台落盘：口径与恢复成功处完全一致
                        // （主线程先记已移除 id，再走同步串行后台队列清桶）。
                        // 不限静默刷新在途：首屏请求在途时删除同样记入，迟到
                        // 首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
                        self.trashRemovedDuringSilentRefresh.insert(identifier)
                        // 清桶已在确认时随 purge 墓碑一并落盘（见下方），
                        // 此处只重算提醒（读到已移除本篇的新桶）。
                        BearyLocalNotifications.shared.refreshAll(force: true)
                        self.onPurged?(trashValue)
                    case .failure(let error):
                        if case .unauthorized = error {
                            self.notifyTrashLoginOnce()
                        } else {
                            self.shakeFailedRow(identifier: identifier)
                            self.showToast(message: BearyRepeatedCopy.deleteFailedRetry)
                        }
                    }
                }
            }
            // 彻底删除统一本地先行（批1止血支3）：记 purge 墓碑＋
            // 清桶落盘为唯一真相，传播随后走同步路删远端副本，
            // 不发服务端请求。只留本机条目的远端副本待删 pending
            // 不取消——彻底删除后更要删干净。落盘失败行不摘、
            // toast 失败（finishPurge 的 failure 分支）。
            let purgeAccountId = requestAccountId ?? SessionManager.localAccountId
            let propagatePurge = trashValue.isSyncable
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: purgeAccountId) {
                let ok = BearyTombstonePropagation.writePurge(accountId: purgeAccountId, item: trashValue)
                DispatchQueue.main.async {
                    if ok {
                        BearyTombstonePropagation.notePurged(entryId: identifier, accountId: purgeAccountId, propagate: propagatePurge)
                        finishPurge(.success(()))
                    } else {
                        finishPurge(.failure(.network(URLError(.cannotWriteToFile))))
                    }
                }
            }
                },
            ]
        )
        // 审计-时间线：此处不加 presentedViewController 守卫——本确认框可由左滑菜单的 action 回调触发，
        // 回调执行时菜单尚未完成 dismiss，守卫会误拦；菜单本身已有守卫，叠页风险已由调用链控制。
        // （BearyConfirmSheet.show 本身亦不另加守卫，与原 alert 同口径。）
    }


    // MARK: - 一键清空

    /// 一键清空入口（功能本地化补审 5）：本地桶为准直接确认执行，
    /// 不先翻服务器分页（离线也能清）。仅本地桶缺失（存量未建桶）
    /// 且已登录时才翻服务器分页补齐未知篇；补齐失败不阻塞已知篇
    /// （当前列表照常进确认），未知残留日后补齐时再清。
    @objc func emptyAllTapped() {
        guard trashEmptying == false, trashItems.isEmpty == false,
              trashBusyIdentifiers.isEmpty else { return }
        trashEmptying = true
        renderStateViews()
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        let accountId = requestAccountId ?? SessionManager.localAccountId
        let finishGather: ([TrashItem], [TrashItem]) -> Void = { [weak self] serverItems, localItems in
            guard let self = self else { return }
            guard self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) == false else {
                self.trashEmptying = false
                self.renderStateViews()
                return
            }
            var byId: [String: TrashItem] = [:]
            for item in serverItems { byId[item.id] = item }
            for item in self.trashItems { byId[item.id] = item }
            // 本地版覆盖服务端版，保住暗格／上锁／只留本机标记与完整快照。
            for item in localItems { byId[item.id] = item }
            // 已彻底删除的墓碑篇不进确认计数（服务端残留副本
            // 不算回收站里还有的篇，刷新过滤同口径）。
            let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
            let gathered = byId.values
                .filter { !purgedIds.contains($0.id) }
                .sorted { ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
            guard gathered.isEmpty == false else {
                self.trashEmptying = false
                self.trashItems = []
                self.updateListRowsIncrementally()
                self.renderStateViews()
                return
            }
            self.confirmEmptyAll(items: gathered, accountId: accountId,
                                 requestAccountId: requestAccountId,
                                 requestAuthEpoch: requestAuthEpoch)
        }
        // 本地桶在同步串行队列上读，与恢复／彻底删除写同队列，
        // 读到的是已落地的整桶；桶在不在决定要不要补服务器分页。
        BearyEntrySync.shared.runDiskWrite(accountId: accountId) { [weak self] in
            let localItems = BearyTrashSyncStore.loadAll(accountId: accountId)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) == false else {
                    self.trashEmptying = false
                    self.renderStateViews()
                    return
                }
                self.trashBucketPresent = localItems != nil
                if requestAccountId == nil || localItems != nil {
                    // 游客／本地桶存在：本地桶 ∪ 当前列表即全量，直接确认。
                    finishGather([], localItems ?? [])
                } else {
                    // 桶缺失才补齐；任一页失败回 nil，按空补齐处理，
                    // 已知篇（当前列表）不被失败阻塞。
                    self.fetchEmptyAllServerPage(before: nil, beforeId: nil, accumulated: []) { serverItems in
                        finishGather(serverItems ?? [], [])
                    }
                }
            }
        }
    }

    /// 服务端回收站全量分页（仅桶缺失补齐，游标口径同静默刷新）；
    /// 任一页失败或游标缺失回 nil，调用方按空补齐、只清已知篇，
    /// 不拿半截集合冒充全量、也不阻塞已知篇。
    func fetchEmptyAllServerPage(before: String?, beforeId: String?, accumulated: [TrashItem],
                                 completion: @escaping ([TrashItem]?) -> Void) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { completion(nil); return }
                switch result {
                case .failure:
                    completion(nil)
                case .success(let page):
                    let all = accumulated + page.items
                    if page.items.count < 50 {
                        completion(all)
                    } else if let last = page.items.last, let lastDeletedAt = last.deletedAt {
                        if before == "\(lastDeletedAt)" && beforeId == last.id {
                            completion(nil)
                            return
                        }
                        self.fetchEmptyAllServerPage(before: "\(lastDeletedAt)", beforeId: last.id,
                                                     accumulated: all, completion: completion)
                    } else {
                        completion(nil)
                    }
                }
            }
        }
    }

    /// 清空确认：暗格／上锁篇在内时先 Face ID 一次（批量彻底删除同口径），
    /// 再弹确认框写清篇数与不可恢复后果。
    func confirmEmptyAll(items: [TrashItem], accountId: Int, requestAccountId: Int?, requestAuthEpoch: Int) {
        guard trashBusyIdentifiers.isEmpty else {
            trashEmptying = false
            renderStateViews()
            return
        }
        let showConfirm: () -> Void = { [weak self] in
            guard let self = self else { return }
            BearyConfirmSheet.show(
                from: self,
                title: NSLocalizedString("trash.empty_all_title", comment: ""),
                message: NSString.localizedStringWithFormat(NSLocalizedString("trash.empty_all_message_format", comment: "") as NSString, items.count) as String,
                actions: [
                    BearyConfirmSheet.Action(
                        title: NSString.localizedStringWithFormat(NSLocalizedString("trash.empty_all_action_format", comment: "") as NSString, items.count) as String,
                        style: .destructive,
                        handler: { [weak self] in
                            self?.executeEmptyAll(items: items, accountId: accountId,
                                                  requestAccountId: requestAccountId,
                                                  requestAuthEpoch: requestAuthEpoch)
                        },
                        iconName: "icon_trash"),
                    BearyConfirmSheet.Action(title: NSLocalizedString("common.cancel", comment: ""), style: .cancel) { [weak self] in
                        self?.trashEmptying = false
                        self?.renderStateViews()
                    },
                ],
                onDismissWithoutAction: { [weak self] in
                    self?.trashEmptying = false
                    self?.renderStateViews()
                })
        }
        if items.contains(where: { !$0.isContentVisible }) {
            BearyDiaryVaultGate.requestAccess { [weak self] granted in
                guard let self = self else { return }
                if granted {
                    showConfirm()
                } else {
                    self.trashEmptying = false
                    self.renderStateViews()
                }
            }
        } else {
            showConfirm()
        }
    }

    /// 执行清空：逐篇走单篇彻底删除同一条本地先行路——记 purge
    /// 墓碑＋清桶落盘为唯一真相，传播随后走同步路删各路远端副本。
    /// purge 墓碑永久拦复活：服务端残留列表与 #3666 并集合并刷新
    /// 都过滤墓碑 id（见 Load 过滤与 saveAll 过滤），清掉的篇
    /// 不会被刷新捞回来。媒体随篇清理（图片缓存逐出＋附件目录删除）。
    func executeEmptyAll(items: [TrashItem], accountId: Int, requestAccountId: Int?, requestAuthEpoch: Int) {
        guard isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) == false else {
            trashEmptying = false
            renderStateViews()
            return
        }
        let fakeItems = items.filter { $0.id.hasPrefix("dev-fake-trash") }
        let realItems = items.filter { $0.id.hasPrefix("dev-fake-trash") == false }
        for item in fakeItems {
            BearyDevPreviewState.trashFakeRemovedIds.insert(item.id)
        }
        // 附件桶用回收站桶 uid（游客 -1），不用当前账号 id：
        // 游客时后者为 nil、附件实际删不掉（严重1）。
        let attachmentAccountId = accountId
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            var succeeded: [TrashItem] = []
            var failedCount = 0
            for item in realItems {
                // 逐篇统一按回收站记录定性，只有只留本机墓碑不外发。
                if BearyTombstonePropagation.writePurge(
                    accountId: accountId, item: item) {
                    succeeded.append(item)
                } else {
                    failedCount += 1
                }
            }
            DispatchQueue.main.async {
                // 媒体清理不依赖页面存活与当前账号：关页／切号也不留孤儿。
                for item in succeeded {
                    BearyImageLoader.shared.evictEntryImages(
                        keys: (item.imageKeys ?? []) + (item.entrySnapshot?.images ?? []))
                    BearyDiaryAttachmentStore.deleteEntryAttachments(
                        entryId: item.id, accountId: attachmentAccountId)
                }
                guard let self = self else { return }
                self.trashEmptying = false
                let succeededIds = Set(succeeded.map { $0.id }).union(fakeItems.map { $0.id })
                for item in succeeded {
                    self.trashRemovedDuringSilentRefresh.insert(item.id)
                    self.onPurged?(item)
                }
                self.trashItems.removeAll { succeededIds.contains($0.id) }
                if failedCount == 0 {
                    self.trashHasMore = false
                }
                self.updateListRowsIncrementally()
                self.renderStateViews()
                BearyLocalNotifications.shared.refreshAll(force: true)
                // 传播只触发一轮：墓碑已逐篇落盘，各路推阶段从墓碑
                // 导出待删，失败下轮重试（单篇 notePurged 同口径）。
                if succeeded.contains(where: { $0.isSyncable }) {
                    BearyTombstonePropagation.propagatePending(accountId: accountId)
                }
                if failedCount > 0 {
                    self.showToast(message: BearyRepeatedCopy.deleteFailedRetry)
                } else {
                    // 批量清空全成功只给一次删除反馈（与单篇同口径，
                    // 逐篇震会叠震）；有失败只 toast，不给成功信号。
                    if succeeded.isEmpty == false {
                        BearySoundPlayer.play(.deleteSwoosh)
                        BearyHaptics.press()
                    }
                    self.showToast(message: NSString.localizedStringWithFormat(
                        NSLocalizedString("trash.empty_all_done_format", comment: "") as NSString,
                        succeededIds.count) as String)
                }
            }
        }
    }

    /// 成功后原地移除该行：只动该行视图，不重建列表、不滚顶；空了则出空态。
    func removeRow(identifier: String) {
        trashItems.removeAll(where: { $0.entryIdentifier == identifier })
        restoreEntries.removeAll(id: identifier)
        purgeEntries.removeAll(id: identifier)
        guard let rowView = rowViewsByIdentifier[identifier] else {
            renderStateViews()
            return
        }
        if trashDraggingRow === rowView {
            trashDraggingRow = nil
        }
        rowViewsByIdentifier[identifier] = nil
        let rowHeight = rowView.bounds.height
        if UIAccessibility.isReduceMotionEnabled || rowHeight <= 0 {
            listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
            renderStateViews()
            return
        }
        // M17：移除行先淡出 + 高度收起再移除（网页 collapseOut 口径），其余行跟随补位。
        // 2026-10-28 Li 定：高度收到 0 允许改约束，算例外——能走 transform 的走 transform，高度必须收到 0 的例外。
        rowView.clipsToBounds = true
        let heightConstraint = rowView.heightAnchor.constraint(equalToConstant: rowHeight)
        heightConstraint.isActive = true
        UIView.animate(withDuration: BearyMotion.normal, animations: {
            rowView.alpha = 0
            heightConstraint.constant = 0
            self.view.layoutIfNeeded()
        }, completion: { [weak self] _ in
            guard let self = self else { return }
            self.listStack.removeArrangedSubview(rowView)
            rowView.removeFromSuperview()
            self.renderStateViews()
        })
    }
}
