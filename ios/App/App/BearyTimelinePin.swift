import UIKit

// O-2 拆分：时间线日记置顶（自 BearyTimelineViewController.swift 纯搬移，零行为变化）

extension BearyTimelineViewController {

    // MARK: - 日记置顶（最多 3 篇，乐观更新总口径；2026-12-07 由个人页卡片菜单搬来）

    /// 时间线三处模型里的全部副本（首屏／当日面板／日缓存）——置顶上限判断
    /// （BearyDiaryPin.isAtPinLimit）以它为准。
    var allPinEntries: [Entry] {
        timelineEntries + dayEntries + dayEntriesCache.values.flatMap { $0 }
    }

    /// 菜单置顶入口：只对本人篇；已置顶篇点按即取消置顶（不弹确认）。
    /// 未置顶篇：已满 3 篇时只弹 toast“最多置顶 3 篇”，不调接口、不改本地态；
    /// 未满直接置顶。置顶 3 篇人人可用，不走 Plus 门（2026-12-08 改定；
    /// 旧的“第二篇起走 Plus 门／替换确认”随单槽位一起作废）。
    func acceptPaperPinProof(_ proof: BearyEntrySyncStore.RowSnapshot,
                             authority: BearyEntrySyncStore.TimelineRead, bucket: String,
                             days: [String: [Entry]]) {
        BearyDiaryPin.currentPinnedEntryIds = Set(days.values.joined().compactMap { row in
            row.isPinned && !row.isArchived ? row.id : nil
        })
        paperPinsCurrent = { [weak self] in
            guard let self else { return false }
            return proof.current() && authority.admits(self.timelineReadContext(bucket))
        }
    }

    func handlePinToggle(entry: Entry, receipt: BearyEntrySyncStore.PaperPinReceipt? = nil) {
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        guard BearyDiaryPin.isOwn(entry) else { return }
        guard !pinBusy else { return }
        if entry.isPinned {
            performPinToggle(entry: entry, pinning: false, receipt: receipt)
        } else if paperPinsCurrent?() != true && !BearyDevPreviewState.fakeEntriesEnabled {
            verifyPaperPinTarget(entry, receipt: receipt)
        } else if BearyDiaryPin.isAtPinLimit(excluding: entryId, in: allPinEntries) {
            // 置顶达上限 warning（2026-12-20 Li 批准）：与上限 toast 同发，只震一次。
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: view, message: NSLocalizedString("diary_pin.limit_reached", comment: ""))
        } else {
            performPinToggle(entry: entry, pinning: true, receipt: receipt)
        }
    }

    private func verifyPaperPinTarget(_ entry: Entry, receipt: BearyEntrySyncStore.PaperPinReceipt?) {
        guard let id = entry.id, let stamp = entry.createdAt,
              let day = BearyBeijingDay.dayKey(ofMs: stamp, tzName: entry.tzName),
              let bucket = BearyLocalBucket.confirmedBucket(),
              let authority = BearyEntrySyncStore.TimelineRead(timelineReadContext(bucket)),
              let proof = BearyEntrySyncStore.RowSnapshot.capture() else { return }
        let owner = BearyBookmarkStore.currentOwner()
        let epoch = paperPinEpoch
        pinBusy = true
        dayDiskReadQueue.async { [weak self] in
            let days = BearyEntrySyncStore.paperPinDays(accountId: owner.accountId, proof: proof,
                                                        previous: [day], active: { true })
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pinBusy = false
                guard owner == BearyBookmarkStore.currentOwner(), self.paperPinEpoch == epoch,
                      authority.admits(self.timelineReadContext(bucket)), proof.current(),
                      !BearyAppLockManager.shared.isLocked else { return }
                guard let days, let target = days[day]?.first(where: { $0.id == id }),
                      !target.isPinned, BearyDiaryPin.isOwn(target),
                      target.isFaceLocked == entry.isFaceLocked else {
                    BearyToast.show(in: self.view, message: NSLocalizedString("diary.pin.failed", comment: ""))
                    return
                }
                self.acceptPaperPinProof(proof, authority: authority, bucket: bucket, days: days)
                self.handlePinToggle(entry: target, receipt: receipt)
            }
        }
    }

    func performPinToggle(entry: Entry, pinning: Bool, receipt: BearyEntrySyncStore.PaperPinReceipt?) {
        let requestOwner = BearyBookmarkStore.currentOwner()
        guard receipt == nil || receipt?.owner == requestOwner else { return }
        guard let entryId = entry.id, !entryId.isEmpty else { return }
        // 第九轮 01：发起时捕获账号，回包先复核仍是同一账号——切号后旧号的
        // 置顶回包不得改新号页面的列表与置顶记忆。
        let requestAccountId = SessionManager.shared.currentUser?.id
        pinBusy = true
        let originalTarget = entry
        var optimistic = entry
        optimistic.pinned = pinning ? 1 : 0
        optimistic.pinnedAt = pinning ? Date.nowMs : nil
        let local = !BearyDiaryPin.needsServer(entry)
        let offline = BearyConnectivity.isOffline
        updatePinInModels(entry: optimistic, receipt: local || offline ? receipt : nil)
        if local {
            // 本地独有／只留本机／游客篇置顶只落本地（批量同口径）：
            // 服务端无此篇，不调服务端、不进离线 outbox。落盘在
            // updatePinInModels 内统一做。
            pinBusy = false
            BearyDiaryPin.notePinResult(entryId: entryId, pinned: pinning)
            // 置顶/取消落地 selection（与收藏同档，2026-12-20 Li 批准）：
            // 本地落地/离线排队/回包成功/复核保留四路终态各震一次，失败回滚不震。
            BearyHaptics.selection()
            return
        }
        if offline {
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
                guard requestOwner == BearyBookmarkStore.currentOwner(), SessionManager.shared.currentUser?.id == requestAccountId else { return }
                switch result {
                case .success(let resp):
                    var updated = optimistic
                    if let pinned = resp.pinned { updated.pinned = pinned ? 1 : 0 }
                    if let pinnedAt = resp.pinnedAt { updated.pinnedAt = pinnedAt } else if !pinning { updated.pinnedAt = nil }
                    strongSelf.updatePinInModels(entry: updated, receipt: receipt)
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                    BearyHaptics.selection()
                case .failure(let err):
                    if case .network = err {
                        // 在途中断网：意图落盘排队，不回滚，先行态保留；
                        // 联网后补发最后一次。
                        BearyOfflineOutbox.enqueuePin(entryId: entryId, pinned: pinning)
                        BearyHaptics.selection()
                        BearyToast.show(in: strongSelf.view, message: NSLocalizedString("offline.toast.queued", comment: ""))
                    } else {
                        strongSelf.updatePinInModels(entry: originalTarget)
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
                                guard let strongSelf = strongSelf, requestOwner == BearyBookmarkStore.currentOwner(),
                                      SessionManager.shared.currentUser?.id == requestAccountId else { return }
                                if let server = server {
                                    var updated = optimistic
                                    updated.pinned = server.isPinned ? 1 : 0
                                    updated.pinnedAt = server.pinnedAt
                                    strongSelf.updatePinInModels(entry: updated, receipt: receipt)
                                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: updated.isPinned)
                                    BearyHaptics.selection()
                                    // 复核成功即静默保留成功态（审阅 #6「不提示」）：
                                    // 成功 toast 是正常回包路径的反馈，复核路径不补。
                                } else {
                                    strongSelf.updatePinInModels(entry: originalTarget)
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

    /// 只改置顶两字段（pinned / pinnedAt）：三处模型同改、首屏快照写回、
    /// 置顶区 ↔ 日期分区行移动（飞入／淡入降级／瞬时落位，见
    /// animatePinSectionChange）。
    func updatePinInModels(entry: Entry, receipt: BearyEntrySyncStore.PaperPinReceipt? = nil) {
        guard let entryId = entry.id else { return }
        // 飞入动效（预览定版①）：改模型前先拍旧分区快照，改完与新分区
        // 做受限 diff，只动目标行（＋跨 id 副本行）的分区迁移；diff 超出
        // 预期（同步刷新等另一路更新交错）时整表对齐，不冒 batch 风险。
        paperPinScan?.cancel()
        paperPinEpoch &+= 1
        let oldSections = currentSections()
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
            if !oldestPaperFirst && !timelineEntries.isEmpty {
                BearyTimelineCache.save(bucket: BearyLocalBucket.bucket(userId: uid), entries: timelineEntries, hasMore: timelineHasMore, trashCount: trashCountValue, counts: countsValue)
            }
        }
        // 分区快照显式失效：该篇只在日缓存里时 timelineEntries／dayEntries
        // 无下标改写、didSet 不触发，快照不清会拿旧分区渲染（置顶区不出
        // 或原位不摘）。显式清掉，下一次读取按新模型重建。
        cachedSections = nil
        // 置顶本地先行落盘（2026-12-13）：只改 pinned 两字段补丁，
        // 盘上无此篇回落整篇 upsert；乐观／成功／回滚三路都经本函数，
        // 落盘态与内存态恒一致，重启不丢、本地读侧看得到。
        let pinAccount = BearyDiaryPin.pinAccountId(for: entry)
        let epoch = paperPinEpoch
        let owner = BearyBookmarkStore.currentOwner()
        paperPinsCurrent = nil
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: pinAccount) { [weak self] in
            let saved = BearyEntrySyncStore.patchPinned(accountId: pinAccount, entryId: entryId,
                pinned: entry.pinned, pinnedAt: entry.pinnedAt) ||
                BearyEntrySyncStore.upsertEntry(accountId: pinAccount, entry: entry)
            let proof = saved ? BearyEntrySyncStore.RowSnapshot.capture() : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, owner == BearyBookmarkStore.currentOwner() else { return }
                if epoch == self.paperPinEpoch { self.refreshPaperPins(includingAscending: true) }
                guard let receipt, receipt.owner.accountId == pinAccount,
                      receipt.accepts(owner: owner, version: receipt.version, entry: entry,
                                      authorized: saved && proof?.current() == true) else { return }
                self.onPaperPinCommitted?(receipt)
            }
        }
        animatePinSectionChange(entryId: entryId, oldSections: oldSections)
    }

    /// 置顶／取消置顶的行迁移（预览定版①：飞到置顶区／原位，normal 档）：
    /// 源行与目标位都在屏时 moveRow 真飞（标记随 reloadRows 同批淡入、
    /// 行高同批让位）；只有一端在屏（深滚处置顶、置顶区在屏外等）或
    /// 正在拖动／减速时降级 delete+insert .fade——原地淡出、目标位淡入，
    /// 不把行飞出屏外、不拽滚动位置；减动效／多选态／不在窗／两端都不
    /// 在屏时无动画 batch 瞬时落终值（不整表重载，可见行不闪）。
    /// 成功回包 pinnedAt 对齐、位置与标记都没变时不重播（乐观更新已播）；
    /// 回滚时状态翻转，本函数自然反向飞回。筛选态无置顶区、行不换位，
    /// 只重刷标记。目标篇被免费档置顶上限截出分区时删行淡出，反之插入淡入。
    /// 目标行短高亮：橙色微底 0.6s 回落（定位高亮同档），只叠
    /// 一层不改 cell 底色，复用前自摘。
    func flashPinHighlight(entryId: String) {
        guard BearyMotion.animated(true), view.window != nil, !view.isHidden else { return }
        let sections = currentSections()
        for (sectionIndex, section) in sections.enumerated() {
            guard let row = section.entries.firstIndex(where: { $0.id == entryId }) else { continue }
            let path = tableIndexPath(forEntryRow: row, section: sectionIndex)
            guard let cell = tableView.cellForRow(at: path) else { return }
            let overlay = UIView(frame: cell.contentView.bounds)
            overlay.backgroundColor = BearyColors.alpha(BearyColors.orange, 0.12)
            overlay.isUserInteractionEnabled = false
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cell.contentView.addSubview(overlay)
            UIView.animate(withDuration: 0.6, delay: 0, // beary-lint: allow（定位高亮回落 0.6s 定版例外）
                           options: [.curveEaseOut, .allowUserInteraction],
                           animations: { overlay.alpha = 0 },
                           completion: { _ in overlay.removeFromSuperview() })
            return
        }
    }

    private func animatePinSectionChange(entryId: String, oldSections: [DaySection]) {
        let newSections = currentSections()
        // 表已渲染分区／行数与旧快照对不上（另一路更新未落定）：整表对齐。
        guard tableView.numberOfSections == oldSections.count,
              (0..<oldSections.count).allSatisfy({ tableView.numberOfRows(inSection: $0) == expectedRowCount(for: $0, entriesCount: oldSections[$0].entries.count) }) else {
            tableView.reloadData()
            return
        }
        // 按 id 建位置索引：无 id 行跳过、重 id 只留首现（分区构建
        // 已按 id 去重，重 id 只可能来自筛选态同篇多源；旧写法一遇
        // 无 id/重 id 就整表 reload，可见行全闪）。目标行身份仍由
        // entryId 定位，增删 diff 校验在下方照旧把关。
        func locations(in sections: [DaySection]) -> [String: IndexPath] {
            var map: [String: IndexPath] = [:]
            for (sectionIndex, section) in sections.enumerated() {
                for (row, entry) in section.entries.enumerated() {
                    guard let id = entry.id, !id.isEmpty, map[id] == nil else { continue }
                    map[id] = IndexPath(row: row, section: sectionIndex)
                }
            }
            return map
        }
        let oldLocations = locations(in: oldSections)
        let newLocations = locations(in: newSections)
        let oldPath = oldLocations[entryId]
        let newPath = newLocations[entryId]
        if oldPath == nil && newPath == nil { return }
        let deletedIds = Set(oldLocations.keys).subtracting(newLocations.keys)
        let insertedIds = Set(newLocations.keys).subtracting(oldLocations.keys)
        // 原地只换标记（筛选态置顶／取消）：可见才重刷，不动其他行。
        // 同数值坐标但分区身份变了（唯一置顶篇在 (0,0) 日期区↔置顶区
        // 互换）不早退：分区头要增删，走下面正常迁移 batch。
        if let oldPath = oldPath, oldPath == newPath, deletedIds.isEmpty, insertedIds.isEmpty,
           oldSections[oldPath.section].dayKey == newSections[oldPath.section].dayKey {
            let wasPinned = oldSections[oldPath.section].entries[oldPath.row].isPinned
            let isPinned = newSections[oldPath.section].entries[oldPath.row].isPinned
            if wasPinned != isPinned,
               tableView.indexPathsForVisibleRows?.contains(oldPath) == true {
                tableView.reloadRows(at: [oldPath], with: BearyMotion.rowAnimation)
                twistVisiblePin(entryId: entryId, pinned: isPinned)
            }
            return
        }
        // 受限 diff 校验：增删行只许是目标篇的跨 id 副本（置顶后原位副本
        // 摘除／取消后副本回来），其余行相对顺序不变；超出即整表对齐。
        let targetEntry: Entry? = {
            if let newPath = newPath { return newSections[newPath.section].entries[newPath.row] }
            if let oldPath = oldPath { return oldSections[oldPath.section].entries[oldPath.row] }
            return nil
        }()
        guard let targetEntry = targetEntry else { return }
        func isTargetOrCopy(_ id: String, in sections: [DaySection], locations: [String: IndexPath]) -> Bool {
            if id == entryId { return true }
            guard let path = locations[id] else { return false }
            return BearyDiaryPin.isSameEntryAcrossIds(sections[path.section].entries[path.row], targetEntry)
        }
        let oldKeys = oldSections.map { $0.dayKey }
        let newKeys = newSections.map { $0.dayKey }
        guard Set(oldKeys).count == oldKeys.count, Set(newKeys).count == newKeys.count,
              deletedIds.allSatisfy({ isTargetOrCopy($0, in: oldSections, locations: oldLocations) }),
              insertedIds.allSatisfy({ isTargetOrCopy($0, in: newSections, locations: newLocations) }) else {
            tableView.reloadData()
            return
        }
        for key in Set(oldKeys).intersection(newKeys) {
            guard let oldIndex = oldKeys.firstIndex(of: key),
                  let newIndex = newKeys.firstIndex(of: key) else { continue }
            let oldIds = oldSections[oldIndex].entries.compactMap { $0.id }
                .filter { $0 != entryId && !deletedIds.contains($0) }
            let newIds = newSections[newIndex].entries.compactMap { $0.id }
                .filter { $0 != entryId && !insertedIds.contains($0) }
            guard oldIds == newIds else {
                tableView.reloadData()
                return
            }
        }
        for section in oldSections where !newKeys.contains(section.dayKey) {
            guard section.entries.allSatisfy({ entry in
                guard let id = entry.id else { return false }
                return id == entryId || deletedIds.contains(id)
            }) else {
                tableView.reloadData()
                return
            }
        }
        for section in newSections where !oldKeys.contains(section.dayKey) {
            guard section.entries.allSatisfy({ entry in
                guard let id = entry.id else { return false }
                return id == entryId || insertedIds.contains(id)
            }) else {
                tableView.reloadData()
                return
            }
        }
        let sectionsToDelete = IndexSet(oldSections.indices.filter { !newKeys.contains(oldSections[$0].dayKey) })
        let sectionsToInsert = IndexSet(newSections.indices.filter { !oldKeys.contains(newSections[$0].dayKey) })
        // 删分区内的行随分区一起删、插分区内的行随分区一起插，都不再
        // 单独 deleteRows／insertRows（同批重复计数会 Invalid update）。
        var rowsToDelete = deletedIds.compactMap { oldLocations[$0] }
            .filter { !sectionsToDelete.contains($0.section) }
        var rowsToInsert = insertedIds.compactMap { newLocations[$0] }
            .filter { !sectionsToInsert.contains($0.section) }
        let visiblePaths = Set(tableView.indexPathsForVisibleRows ?? [])
        let sourceVisible = oldPath.map { visiblePaths.contains($0) } ?? false
        // 目标位是否在屏：目标分区在旧表存在时按旧序号比对可见行；新分区
        // （首篇置顶建置顶区／取消回新日期组）按插入点邻近可见行估算，
        // 置顶区在表头下方、深滚时估为不在屏走淡入降级。
        let destVisible: Bool = {
            guard let newPath = newPath else { return false }
            if let oldSection = oldKeys.firstIndex(of: newSections[newPath.section].dayKey) {
                return visiblePaths.contains(IndexPath(row: newPath.row, section: oldSection))
            }
            let oldInsertionIndex = newPath.section - sectionsToInsert.filter { $0 < newPath.section }.count
            return visiblePaths.contains { path in
                (path.section == oldInsertionIndex && path.row <= newPath.row + 1)
                    || (oldInsertionIndex > 0 && path.section == oldInsertionIndex - 1)
            }
        }()
        let canAnimate = BearyMotion.animated(true)
            && tableView.window != nil && !view.isHidden
            && batchSelect?.isActive != true
        // 源分区随迁移整区删除时不 moveRow（删区＋移出同批计数口径
        // 不稳）：降级淡出淡入，源行随分区删除、目标行插入。
        let fly = canAnimate && oldPath != nil && newPath != nil && oldPath != newPath
            && sourceVisible && destVisible
            && !(oldPath.map { sectionsToDelete.contains($0.section) } ?? false)
            && !(newPath.map { sectionsToInsert.contains($0.section) } ?? false)
            && !tableView.isDragging && !tableView.isDecelerating
        let fade = canAnimate && !fly && (sourceVisible || destVisible)
            && !tableView.isDragging && !tableView.isDecelerating
        var rowsToReload: [IndexPath] = []
        if let oldPath = oldPath, let newPath = newPath, oldPath == newPath {
            // 目标原地、只有跨 id 副本增删：目标行只重刷标记。
            rowsToReload.append(newPath)
        } else if let oldPath = oldPath, let newPath = newPath, !fly {
            // 淡入降级与瞬时落位都走删＋插：新行按新态 configure，
            // 标记与行高一次到位，不靠 reloadRows 补。源分区整区删除
            // 时源行随分区走，不再单独 deleteRows。
            if !sectionsToDelete.contains(oldPath.section) {
                rowsToDelete.append(oldPath)
            }
            if !sectionsToInsert.contains(newPath.section) {
                rowsToInsert.append(newPath)
            }
        } else if let oldPath = oldPath, newPath == nil {
            if !sectionsToDelete.contains(oldPath.section) {
                rowsToDelete.append(oldPath)
            }
        } else if oldPath == nil, let newPath = newPath {
            if !sectionsToInsert.contains(newPath.section) {
                rowsToInsert.append(newPath)
            }
        }
        // 行位移后错峰队列的旧 IndexPath 会落到别的行上重播入场，先清。
        clearStaggerEntries()
        let panelIndex = dayPanelSectionIndex(in: newSections)
        let panelAffected = panelIndex != nil && selectedDayKey != nil && (
            (oldPath.map { oldSections[$0.section].dayKey } == selectedDayKey)
                || (newPath.map { newSections[$0.section].dayKey } == selectedDayKey))
        let panelRowCount = panelIndex.map { newSections[$0].entries.count } ?? 0
        let rowAnimation: UITableView.RowAnimation = (fly || fade) ? .fade : .none
        let applyBatch = {
            self.tableView.performBatchUpdates({
                if !sectionsToDelete.isEmpty {
                    self.tableView.deleteSections(sectionsToDelete, with: rowAnimation)
                }
                if !sectionsToInsert.isEmpty {
                    self.tableView.insertSections(sectionsToInsert, with: rowAnimation)
                }
                if !rowsToDelete.isEmpty {
                    self.tableView.deleteRows(at: rowsToDelete, with: rowAnimation)
                }
                if !rowsToInsert.isEmpty {
                    self.tableView.insertRows(at: rowsToInsert, with: rowAnimation)
                }
                if !rowsToReload.isEmpty {
                    self.tableView.reloadRows(at: rowsToReload, with: rowAnimation)
                }
                if fly, let oldPath = oldPath, let newPath = newPath {
                    // 同批 move+reload 同一行 UIKit 计数口径不稳，标记
                    // 重刷挪到 completion 落位后（见下）。
                    self.tableView.moveRow(at: oldPath, to: newPath)
                }
            }, completion: { [weak self] _ in
                guard let self = self else { return }
                if fly { self.reloadVisibleTimelineRow(entryId: entryId) }
                // 置顶落位图钉微转一次（取消置顶不播）；布局落定后按 id 找行。
                if let pinned = self.currentSections().flatMap(\.entries).first(where: { $0.id == entryId })?.isPinned {
                    self.twistVisiblePin(entryId: entryId, pinned: pinned)
                }
                // 跨屏不飞（目标不在屏/瞬时落位）补目标行短高亮；
                // 本页不在屏（详情页置顶）记待高亮，返回时再闪。
                if self.view.window == nil || self.view.isHidden {
                    self.pendingPinHighlightEntryId = entryId
                } else if !fly {
                    self.flashPinHighlight(entryId: entryId)
                }
                // 落位后对齐可见行竖线首尾边距／悬浮头／脚部（迁移改变
                // 了源与目标分区的首尾行）；当日面板头含篇数，目标进出
                // 面板时分区重载重建头（行数守卫同删帖 completion 口径）。
                self.updateChrome()
                if panelAffected, self.tableView.window != nil, self.selectedDayKey != nil,
                   self.tableView.numberOfSections > 0 {
                    if !self.reloadDayPanelSectionIfRenderedMatches(oldRowCount: panelRowCount, with: .none) {
                        self.tableView.reloadData()
                    }
                }
            })
        }
        if fly || fade {
            // batch 行动画时长由外层动画块定 normal 档（预览定版 0.25s）；
            // 可打断：连点被 pinBusy 挡，同步刷新插入走各自 diff 守卫。
            UIView.animate(withDuration: BearyMotion.normal, delay: 0,
                           options: [.curveEaseOut, .allowUserInteraction],
                           animations: applyBatch)
        } else {
            UIView.performWithoutAnimation(applyBatch)
        }
    }

    /// 对可见行里该篇的图钉播微转（cell 内守同篇/置顶/减动效）。
    func twistVisiblePin(entryId: String, pinned: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.view.window != nil, !self.view.isHidden else { return }
            self.tableView.layoutIfNeeded()
            for cell in self.tableView.visibleCells {
                (cell as? BearyTimelineCell)?.playPinTwist(entryId: entryId, pinned: pinned)
            }
        }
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
                tableView.reloadRows(at: [path], with: BearyMotion.rowAnimation)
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
