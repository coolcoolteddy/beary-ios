import UIKit

// O-2 拆分：时间线日记置顶（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 日记置顶（单槽位，乐观更新总口径；2026-12-07 由个人页卡片菜单搬来）

    /// 时间线三处模型里的全部副本（首屏／当日面板／日缓存）——置顶记忆
    /// （existingPinnedId / 旧置顶篇查找）以它为准。
    var allPinEntries: [Entry] {
        timelineEntries + dayEntries + dayEntriesCache.values.flatMap { $0 }
    }

    /// 菜单置顶入口：只对本人篇；已有另一置顶篇时先弹替换确认，取消则什么都不做、
    /// 不调接口、不改本地态；无旧置顶时直接置顶；已置顶篇点按即取消置顶（不弹确认）。
    /// 1.0 上线期第二篇起点按只弹 coming-soon toast（见 BearyPlusGate.requirePlus）。
    func handlePinToggle(entry: Entry) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyDiaryPin.isOwn(entry) else { return }
        guard !pinBusy else { return }
        if entry.isPinned {
            performPinToggle(entry: entry, pinning: false, previousPinnedId: nil)
        } else if let oldId = BearyDiaryPin.existingPinnedId(excluding: entryId, in: allPinEntries) {
            // 第二篇起是 Plus 档。1.0 上线期默认非 Plus，点按只弹 coming-soon
            // toast；Plus 上线后走原替换确认（真实 Plus／非 Plus 确认后服务端兜底）。
            let confirmAndPin = { [weak self] in
                guard let self = self else { return }
                BearyDiaryPin.confirmReplacement(from: self) { [weak self] confirmed in
                    guard confirmed else { return }
                    self?.performPinToggle(entry: entry, pinning: true, previousPinnedId: oldId)
                }
            }
            if BearyPlusGate.requirePlus(user: SessionManager.shared.currentUser, in: view, fallback: confirmAndPin) {
                confirmAndPin()
            }
        } else {
            performPinToggle(entry: entry, pinning: true, previousPinnedId: nil)
        }
    }

    func performPinToggle(entry: Entry, pinning: Bool, previousPinnedId: String?) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 第九轮 01：发起时捕获账号，回包先复核仍是同一账号——切号后旧号的
        // 置顶回包不得改新号页面的列表与置顶记忆。
        let requestAccountId = SessionManager.shared.currentUser?.id
        pinBusy = true
        let originalTarget = entry
        let originalPrevious = previousPinnedId.flatMap { id in allPinEntries.first(where: { $0.id == id }) }
        var optimistic = entry
        optimistic.pinned = pinning ? 1 : 0
        optimistic.pinnedAt = pinning ? Date.nowMs : nil
        updatePinInModels(entry: optimistic)
        if let prev = originalPrevious {
            var cleared = prev
            cleared.pinned = 0
            cleared.pinnedAt = nil
            updatePinInModels(entry: cleared)
        }
        if BearyConnectivity.isOffline {
            // 无网：不发请求，意图落盘排队；先行态保留，联网后补发最后一次。
            // pinBusy 复位，否则置顶钮永久卡住。旧置顶篇的清除由服务端
            // 单槽位语义兜底（新置顶成功即旧篇失置顶），不另排一条。
            pinBusy = false
            BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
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
                    if updated.isPinned {
                        // 第九轮 06：成功后以本次置顶为准统一整页状态——服务端单槽位，
                        // 本次置顶成功即表示目标篇是唯一置顶篇，把列表里其他残留的
                        // 置顶标识一并清掉（旧记忆缺失／并发残留都收敛到这里）。
                        strongSelf.clearOtherPinnedEntries(except: entryId)
                    }
                    strongSelf.updatePinInModels(entry: updated)
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                    } else {
                        strongSelf.updatePinInModels(entry: originalTarget)
                        if let prev = originalPrevious {
                            strongSelf.updatePinInModels(entry: prev)
                        }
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
                                    if updated.isPinned {
                                        strongSelf.clearOtherPinnedEntries(except: entryId)
                                    }
                                    strongSelf.updatePinInModels(entry: updated)
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                                    // 复核成功即静默保留成功态（审阅 #6「不提示」）：
                                    // 成功 toast 是正常回包路径的反馈，复核路径不补。
                                } else {
                                    strongSelf.updatePinInModels(entry: originalTarget)
                                    if let prev = originalPrevious {
                                        strongSelf.updatePinInModels(entry: prev)
                                    }
                                    BearyToast.show(in: strongSelf.view, message: BearyDiaryPin.errorMessage(for: err, pinning: pinning))
                                    // 可见行摇头（下一 runloop 再取，布局落定后才找得到行）。
                                    DispatchQueue.main.async {
                                        strongSelf.shakeVisibleTimelinePublishButton(entryId: entryId)
                                    }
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

    /// 第九轮 06：清掉除目标篇外所有列表里的置顶标识。服务端单槽位，
    /// 一次置顶成功即表示目标篇是唯一置顶篇；旧记忆缺失或并发残留导致的
    /// 多置顶显示都收敛到这里。先快照再清（updatePinInModels 会改三处模型，
    /// 循环内不直接改正在遍历的表）；同一篇出现在多处时重复清是等值操作，无害。
    func clearOtherPinnedEntries(except entryId: String) {
        let snapshot = allPinEntries
        for entry in snapshot where entry.id != entryId && entry.isPinned {
            var cleared = entry
            cleared.pinned = 0
            cleared.pinnedAt = nil
            updatePinInModels(entry: cleared)
        }
    }

    /// 只改置顶两字段（pinned / pinnedAt）：三处模型同改、首屏快照写回、
    /// 可见行重刷（不整表重载、不动滚动位置）。
    func updatePinInModels(entry: Entry) {
        guard let entryId = entry.id else { return }
        for index in timelineEntries.indices where timelineEntries[index].id == entryId {
            timelineEntries[index].pinned = entry.pinned
            timelineEntries[index].pinnedAt = entry.pinnedAt
        }
        for index in dayEntries.indices where dayEntries[index].id == entryId {
            dayEntries[index].pinned = entry.pinned
            dayEntries[index].pinnedAt = entry.pinnedAt
        }
        for key in dayEntriesCache.keys {
            var list = dayEntriesCache[key] ?? []
            var changed = false
            for index in list.indices where list[index].id == entryId {
                list[index].pinned = entry.pinned
                list[index].pinnedAt = entry.pinnedAt
                changed = true
            }
            if changed {
                dayEntriesCache[key] = list
            }
        }
        if let uid = SessionManager.shared.currentUser?.id {
            BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
        }
        reloadVisibleTimelineRow(entryId: entryId)
    }

    /// 可见行单行重刷（.none，不播行动画、不重播已有元素动效）：按 currentSections
    /// 定位该篇所在组行，仅行在视野内时刷。置顶切换会让该篇换分区（置顶区 ↔
    /// 日期分区）：表当前已渲染的分区数／行数与新快照对不上时，单行重刷会拿错
    /// 下标——回落整表重载。点赞／可见性等不换分区的调用，计数一致，仍走单行重刷。
    func reloadVisibleTimelineRow(entryId: String) {
        let sections = currentSections()
        guard tableView.numberOfSections == sections.count,
              (0..<sections.count).allSatisfy({ tableView.numberOfRows(inSection: $0) == expectedRowCount(for: $0, entriesCount: sections[$0].entries.count) }) else {
            tableView.reloadData()
            return
        }
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: sectionIndex)
            if tableView.indexPathsForVisibleRows?.contains(path) == true {
                tableView.reloadRows(at: [path], with: .none)
            }
            return
        }
    }

    /// 可见行 ⋯ 钮拒绝动效：摇头 + warning 震动（与卡片 playDenyShake 同口径）。
    func shakeVisibleTimelinePublishButton(entryId: String) {
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: sectionIndex)
            guard let cell = tableView.cellForRow(at: path) as? BearyTimelineCell else { return }
            cell.playPublishDenyShake()
            return
        }
    }

    @objc func didTapStats() {
        // G14：重试全部可视失败月份（周视图跨月时次要月份也有入口，不只主月份）。
        // r17-C1：失败月即使已有落盘旧数据也要强制重拉——旧圆点只是上次的，
        // 卡内失败行「显示的是上次的数据」的重试必须真发请求，否则点按无反应。
        for key in monthKeysForCurrentView() {
            if calendarFailed.contains(key) {
                fetchCalendarMonth(key: key, force: true)
            }
        }
    }

    /// R15-L1：当日面板组头日期旁重试——重拉选中日（clear:false，不清行；
    /// 在途守卫在 fetchDayEntries 内，重复点按不重复发请求）。
    @objc func retryDayPanel() {
        guard let key = selectedDayKey else { return }
        fetchDayEntries(key: key, clear: false)
    }


}
