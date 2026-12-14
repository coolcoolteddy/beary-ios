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
        guard let trashValue = restoreEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        // 未确认恢复态：按钮是「重新检查」，点按走核对流程，不再直接发恢复请求。
        if trashRecheckIdentifiers.contains(identifier) {
            recheckTrashRestore(identifier: identifier, trashValue: trashValue, button: sender)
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
        // 只留本机条目服务端没有这篇：本地恢复（快照还原＋清桶），
        // 不发服务端请求。
        // 游客没有服务端账号：本地同步路删的篇服务端根本没有，
        // 与只留本机一样走本地恢复，不发注定失败的服务端请求。
        if trashValue.isDeviceOnly || trashValue.isLocalOrigin || requestAccountId == nil {
            restoreDeviceOnlyLocally(identifier: identifier, trashValue: trashValue,
                                     restoreIndex: restoreIndex, requestAccountId: requestAccountId,
                                     markDeviceOnly: trashValue.isDeviceOnly)
            return
        }
        requestRestoreTrash(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, retryUsed: false)
    }

    /// 只留本机条目本地恢复：快照（删帖进桶时存的完整 Entry）还原
    /// 落盘后清桶；无快照的旧条目按 TrashItem 字段拼一篇（标签／
    /// 地点等 TrashItem 没有的字段无从还原）。落盘失败行插回＋toast。
    func restoreDeviceOnlyLocally(identifier: String, trashValue: TrashItem, restoreIndex: Int, requestAccountId: Int?, markDeviceOnly: Bool = true) {
        let accountId = requestAccountId ?? SessionManager.localAccountId
        var entry = trashValue.entrySnapshot ?? Self.entryFromTrashItem(trashValue)
        // 游客本地恢复不打只留本机标记：登录后仍可随账号同步。
        entry.deviceOnly = markDeviceOnly ? true : nil
        if trashValue.isLocalOrigin { entry.localOrigin = true }
        if trashValue.isVaulted { entry.archived = 1 }
        if trashValue.isFaceLocked { entry.faceLocked = 1 }
        entry.updatedAt = Date.nowMs
        let entryToSave = entry
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) { [weak self] in
            let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entryToSave)
            if ok {
                _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: identifier)
                BearyLocalNotifications.shared.refreshAll(force: true)
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.trashBusyIdentifiers.remove(identifier)
                guard ok else {
                    self.reinsertRestoredRow(trashValue: trashValue, at: restoreIndex)
                    self.showToast(message: NSLocalizedString("trash.restore.failed", comment: ""))
                    return
                }
                self.trashRemovedDuringSilentRefresh.insert(identifier)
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

    /// 乐观恢复请求（本批 ⑧）：4xx 立刻回滚；5xx／超时／连接丢失后台重试一次
    /// （BearyRetryPolicy.publishBackoffInitialDelay，1 秒），重试成功不再回滚，
    /// 仍失败再插回原位＋toast。在途标记只在落定时清：重试窗口内行虽已摘掉，
    /// 刷新重现的行仍被标记拦住，不会重发恢复。
    func requestRestoreTrash(identifier: String, trashValue: TrashItem, restoreIndex: Int, requestAccountId: Int?, requestAuthEpoch: Int, retryUsed: Bool) {
        BearyAPI.shared.restoreTrashDetail(id: identifier) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    self.trashBusyIdentifiers.remove(identifier)
                    return
                }
                switch result {
                case .success(let resp):
                    self.trashBusyIdentifiers.remove(identifier)
                    self.handleRestoreTrashSuccess(identifier: identifier, trashValue: trashValue, resp: resp, requestAccountId: requestAccountId)
                case .failure(let error):
                    if Self.isRetryableRestoreError(error), !retryUsed {
                        // 可重试且未试过：1 秒后重发一次。重发前再验一次账号／
                        // 代际——窗口内切号则不发新请求（新号 cookie 下发旧号
                        // 恢复无意义），只清标记，行随切回重拉恢复。
                        DispatchQueue.main.asyncAfter(deadline: .now() + BearyRetryPolicy.publishBackoffInitialDelay) { [weak self] in
                            guard let self = self else { return }
                            if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                                self.trashBusyIdentifiers.remove(identifier)
                                return
                            }
                            self.requestRestoreTrash(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, retryUsed: true)
                        }
                    } else if Self.isMissingOnServer(error) {
                        // 本地同步路（局域网／WebDAV／iCloud）删的篇服务端
                        // 没有副本：404／未授权不是恢复失败，改走本地恢复。
                        self.restoreDeviceOnlyLocally(
                            identifier: identifier, trashValue: trashValue,
                            restoreIndex: restoreIndex,
                            requestAccountId: requestAccountId,
                            markDeviceOnly: trashValue.isDeviceOnly
                        )
                    } else {
                        self.trashBusyIdentifiers.remove(identifier)
                        self.handleRestoreTrashFailure(identifier: identifier, trashValue: trashValue, restoreIndex: restoreIndex, error: error)
                    }
                }
            }
        }
    }

    /// 本乐观写点专用的重试判定（与删日记 #2806 同款）：5xx 与超时／连接
    /// 丢失可重试一次；4xx、401、离线、取消、解析失败立刻回滚（离线重试必败，
    /// 不追试；重试 404 不按成功算——服务端恢复语义未核实，404 仍走失败回滚，
    /// 行插回后用户可点恢复重试，或走「重新检查」核对）。
    /// 服务端查无此篇：只认 404（本地同步路删除、服务端无副本）；
    /// 未授权只说明鉴权失效，不证明服务端没有，不走本地回退。
    static func isMissingOnServer(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return status == 404
        case .http(let status, _):
            return status == 404
        default:
            return false
        }
    }

    static func isRetryableRestoreError(_ error: APIError) -> Bool {
        switch error {
        case .server(_, let status):
            return (status ?? 0) >= 500
        case .http(let status, _):
            return status >= 500
        case .network:
            return error.isTimeoutOrUnknownResult
        default:
            return false
        }
    }

    /// 乐观恢复成功分支（原 restoreTapped 成功分支原样抽出，减去已提前做的
    /// removeRow）：toast 上挂「查看日记」，点按打开刚恢复的那篇；随后记
    /// 防回插、清桶、回调 onRestored。
    func handleRestoreTrashSuccess(identifier: String, trashValue: TrashItem, resp: RestoreResponse, requestAccountId: Int?) {
        let restoredMessage = NSLocalizedString("trash.restored.generic", comment: "")
        // 恢复后行已乐观移除、唯一一篇时随即变空态：toast 上挂「查看日记」，
        // 点了才打开刚恢复的那篇（不点则留在列表，连续恢复多篇不受影响）。
        // 暗格篇（2026-12-09 暗格）：点「查看日记」先走 Face ID 门，通过才开；
        // 恢复本身不设门（恢复回暗格，不露内容）。
        self.showToast(message: restoredMessage, actionTitle: NSLocalizedString("trash.restored.view_entry", comment: "")) { [weak self] in
            guard let self = self else { return }
            if trashValue.isVaulted || trashValue.isFaceLocked {
                BearyDiaryVaultGate.requestAccess { [weak self] granted in
                    guard granted else { return }
                    self?.onOpenEntry?(identifier)
                }
            } else {
                self.onOpenEntry?(identifier)
            }
        }
        // 防回插：先在主线程记下本轮已移除 id（静默终态检查时
        // 后台落盘写可能尚未执行、代际尚未 +1，只靠代际会漏网），
        // 再把整桶读→过滤→编码→写盘投到同步串行后台队列——
        // 与静默刷新写同一队列，先后顺序即落盘顺序，迟到快照
        // 若已先入队，恢复写随后读桶再清，终态仍不含本篇。
        // 不走 run TrashDiskWrite：removeItem 内部 saveAll 已记
        // 一次代际，再记一次会重复计数。
        // 不限静默刷新在途：首屏请求在途时恢复同样记入，迟到
        // 首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
        self.trashRemovedDuringSilentRefresh.insert(identifier)
        // 清桶用发起账号，不再读回调时刻账号（已门控，两者此时相等，
        // 但发起值才是本次请求的归属，避免校验与写盘之间再被切号钻空）。
        if let uid = requestAccountId {
            BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                if !ok { NSLog("[BearyEntrySync] trash removeItem failed account=%d entry=%@", uid, identifier) }
                // 恢复后重算提醒：在落盘闭包里调，保证读到已移除本篇的新桶，
                // 重算即撤掉该篇的到期提醒（同日到期的其余篇按新篇数重排）。
                BearyLocalNotifications.shared.refreshAll(force: true)
            }
        }
        self.onRestored?(trashValue)
    }

    /// 乐观恢复失败回滚（本批 ⑧）：行已摘掉，先按原位插回（行已在时不重复插），
    /// 再按原有口径 toast；用户可再点恢复重试，在途标记已清。
    /// 网络错误仍走原有「未确认」态：行插回后按钮改成「重新检查」，点按先
    /// 核对状态（请求可能已送达、只是回包丢了，不报“恢复失败”）。
    func handleRestoreTrashFailure(identifier: String, trashValue: TrashItem, restoreIndex: Int, error: APIError) {
        reinsertRestoredRow(trashValue: trashValue, at: restoreIndex)
        if case .unauthorized = error {
            self.notifyTrashLoginOnce()
        } else if case .network = error {
            self.trashRecheckIdentifiers.insert(identifier)
            if let button = self.restoreEntries.button(forID: identifier) {
                button.setTitle(NSLocalizedString("trash.recheck.recheck", comment: ""), for: .normal)
                button.accessibilityLabel = String(format: NSLocalizedString("trash.recheck.recheck_entry_format", comment: ""), self.trashRowTitle(trashValue))
            }
            self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
        } else {
            self.shakeFailedRow(identifier: identifier)
            self.showToast(message: NSLocalizedString("trash.restore.failed", comment: ""))
        }
    }

    /// 乐观恢复回滚：把该篇按原位插回回收站列表（原位按点按时在 trashItems
    /// 里的下标，越界时夹到末尾；行已在时不重复插）。新行走增量刷新同款
    /// 错峰滑入，空态随 renderStateViews 复位。
    func reinsertRestoredRow(trashValue: TrashItem, at index: Int) {
        let identifier = trashValue.entryIdentifier
        guard trashItems.contains(where: { $0.entryIdentifier == identifier }) == false else { return }
        let clampedIndex = max(0, min(index, trashItems.count))
        trashItems.insert(trashValue, at: clampedIndex)
        updateListRowsIncrementally()
        renderStateViews()
    }

    /// 未确认恢复态的核对：点「重新检查」后翻页查服务端回收站列表，
    /// 确认该篇是否仍在回收站——在才可再次恢复，不在则行已失效。
    func recheckTrashRestore(identifier: String, trashValue: TrashItem, button: UIButton) {
        trashBusyIdentifiers.insert(identifier)
        setRowButtonBusy(button, busy: true, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
        // 扫荡 B 同款：核对期间同行彻底删除钮一并禁用，否则核对在途时
        // 点彻底删除会弹出确认框，与核对结果双请求齐飞。
        let purgeSibling = purgeEntries.button(forID: identifier)
        purgeSibling?.isEnabled = false
        purgeSibling?.alpha = 0.5
        let requestAccountId = SessionManager.shared.currentUser?.id
        let requestAuthEpoch = BearyAPI.shared.authEpoch
        recheckTrashRestorePage(identifier: identifier, trashValue: trashValue, button: button, purgeSibling: purgeSibling, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, before: nil, beforeId: nil)
    }

    func recheckTrashRestorePage(identifier: String, trashValue: TrashItem, button: UIButton, purgeSibling: UIButton?, requestAccountId: Int?, requestAuthEpoch: Int, before: String?, beforeId: String?) {
        BearyAPI.shared.fetchTrash(before: before, beforeId: beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                if self.isStaleTrashRequest(requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch) {
                    // 旧登录态回包：busy 复位仍执行（否则行按钮永久置灰），
                    // 未确认态保留，下次点按可再核对。
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                    purgeSibling?.isEnabled = true
                    purgeSibling?.alpha = 1
                    return
                }
                switch result {
                case .success(let page):
                    if page.items.contains(where: { $0.id == identifier }) {
                        // 仍在回收站：回到可恢复态，按钮恢复「恢复」。
                        self.trashRecheckIdentifiers.remove(identifier)
                        self.trashBusyIdentifiers.remove(identifier)
                        self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.restore", comment: ""))
                        button.accessibilityLabel = String(format: NSLocalizedString("trash.recheck.restore_entry_format", comment: ""), self.trashRowTitle(trashValue))
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.showToast(message: NSLocalizedString("trash.recheck.still_in_trash", comment: ""))
                        return
                    }
                    if page.items.count < 50 {
                        // 翻到底仍无该篇：已不在回收站，行失效——移除本行并清本地桶，
                        // 下次进页不再从旧快照把它带回来。是否恢复过无法区分，
                        // 不猜“已恢复”，只说不在回收站。
                        self.trashRecheckIdentifiers.remove(identifier)
                        self.trashBusyIdentifiers.remove(identifier)
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.removeRow(identifier: identifier)
                        self.trashRemovedDuringSilentRefresh.insert(identifier)
                        if let uid = requestAccountId {
                            BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                                let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                                if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash removeItem failed account=%d entry=%@", uid, identifier) }
                            }
                        }
                        self.showToast(message: NSLocalizedString("trash.recheck.no_longer_in_trash", comment: ""))
                        return
                    }
                    guard let last = page.items.last, let lastDeletedAt = last.deletedAt else {
                        // 游标缺失无法续翻：状态仍未确认，留在「重新检查」态。
                        self.trashBusyIdentifiers.remove(identifier)
                        self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                        purgeSibling?.isEnabled = true
                        purgeSibling?.alpha = 1
                        self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
                        return
                    }
                    self.recheckTrashRestorePage(identifier: identifier, trashValue: trashValue, button: button, purgeSibling: purgeSibling, requestAccountId: requestAccountId, requestAuthEpoch: requestAuthEpoch, before: "\(lastDeletedAt)", beforeId: last.id)
                case .failure(let error):
                    self.trashBusyIdentifiers.remove(identifier)
                    self.setRowButtonBusy(button, busy: false, busyTitle: NSLocalizedString("trash.recheck.checking", comment: ""), idleTitle: NSLocalizedString("trash.recheck.recheck", comment: ""))
                    purgeSibling?.isEnabled = true
                    purgeSibling?.alpha = 1
                    if case .unauthorized = error {
                        self.notifyTrashLoginOnce()
                    } else if case .network = error {
                        // 核对本身也断网：状态仍未确认，留在「重新检查」态。
                        self.showToast(message: NSLocalizedString("trash.recheck.unconfirmed", comment: ""))
                    } else {
                        self.shakeFailedRow(identifier: identifier)
                        self.showToast(message: NSLocalizedString("trash.recheck.check_failed", comment: ""))
                    }
                }
            }
        }
    }

    @objc func purgeTapped(_ sender: UIButton) {
        guard let trashValue = purgeEntries.value(for: sender) else { return }
        let identifier = trashValue.entryIdentifier
        if identifier.isEmpty || trashBusyIdentifiers.contains(identifier) {
            return
        }
        let summary = trashSummary(trashValue)
        let shortSummary = summary.count > 60 ? String(summary.prefix(60)) + "…" : summary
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
                        BearyDiaryAttachmentStore.deleteEntryAttachments(entryId: identifier, accountId: BearyDraftStore.currentAccountId)
                        self.removeRow(identifier: identifier)
                        // 防回插 + 后台落盘：口径与恢复成功处完全一致
                        // （主线程先记已移除 id，再走同步串行后台队列清桶）。
                        // 不限静默刷新在途：首屏请求在途时删除同样记入，迟到
                        // 首屏回包过滤后即消费（见 loadFirstPageFromNetwork）。
                        self.trashRemovedDuringSilentRefresh.insert(identifier)
                        // 清桶用发起账号（游客只留本机条目走本地桶）。
                        let uid = requestAccountId ?? SessionManager.localAccountId
                        BearyEntrySync.shared.runDiskWrite(accountId: uid) {
                            // r17-C2：落盘写返回结果，失败记日志（内存态已更新，静默刷新会纠正）。
                            let ok = BearyTrashSyncStore.removeItem(accountId: uid, entryId: identifier)
                            if !ok { BearyLog.debug(tag: "BearyEntrySync", "trash removeItem failed account=%d entry=%@", uid, identifier) }
                            // 彻底删除后重算提醒：在落盘闭包里调，保证读到已移除本篇的新桶，
                            // 重算即撤掉该篇的到期提醒（同日到期的其余篇按新篇数重排）。
                            BearyLocalNotifications.shared.refreshAll(force: true)
                        }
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
            // 只留本机条目服务端没有这篇：本地彻底删除，不发请求。
            // 远端副本的待删 pending 不取消——彻底删除后更要删干净。
            if trashValue.isDeviceOnly || trashValue.isLocalOrigin || requestAccountId == nil {
                finishPurge(.success(()))
            } else {
                BearyAPI.shared.purgeTrash(id: identifier) { result in
                    // 本地同步路删的篇服务端没有副本：404／未授权
                    // 按本地彻底删除成功处理，不报删除失败。
                    if case .failure(let error) = result,
                       Self.isMissingOnServer(error) {
                        finishPurge(.success(()))
                    } else {
                        finishPurge(result)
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
