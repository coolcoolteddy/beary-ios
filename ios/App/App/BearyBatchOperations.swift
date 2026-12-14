import UIKit

// ===== 批量操作执行层（2026-12-13 批量多选）=====
// 一批只执行一个操作；本地落盘整批成功或回滚，任一失败逆序
// 回滚已成功篇。删除／恢复统一本地墓碑先行、传播走同步路
// （批1止血支3），不发服务端。

enum BearyBatchOperations {

    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 是否登记墓碑传播：只留本机／本地独有篇从未出境不传播；
    /// 其余（含游客局域网篇）传播到各条同步路。
    private static func needsPropagation(_ entry: Entry) -> Bool {
        !entry.isDeviceOnly && !entry.isLocalOrigin
    }

    private static func needsServer(_ entry: Entry) -> Bool {
        SessionManager.shared.currentUser != nil && !entry.isDeviceOnly && !entry.isLocalOrigin
    }

    /// 六件套（上下文变体由调用方替换收藏/暗格两项）。
    /// 顺序 2026-12-14 Li 定：移动、标签、收藏、置顶、暗格、删除（危险最后）。
    static func standardActions() -> [BearyBatchAction] {
        [
            BearyBatchAction(key: "move", title: NSLocalizedString("batch.move", comment: ""),
                             iconName: "icon_folder"),
            BearyBatchAction(key: "tag", title: NSLocalizedString("batch.tag", comment: ""),
                             iconName: "icon_tag"),
            BearyBatchAction(key: "bookmark", title: NSLocalizedString("timeline.foot.bookmark", comment: ""),
                             iconName: "icon_bookmark"),
            BearyBatchAction(key: "pin", title: NSLocalizedString("diary.pin", comment: ""),
                             iconName: "icon_pin"),
            BearyBatchAction(key: "vault", title: NSLocalizedString("batch.vault", comment: ""),
                             iconName: "icon_archive"),
            BearyBatchAction(key: "delete", title: NSLocalizedString("diary.delete", comment: ""),
                             iconName: "icon_trash", isDestructive: true),
        ]
    }

    /// 执行入口。done(true) 退出选择模式；done(false) 保留选择（如付费墙/取消确认）。
    static func perform(key: String, entries: [Entry], host: UIViewController,
                        contextTag: String? = nil, reload: @escaping () -> Void,
                        done: @escaping (Bool) -> Void) {
        let own = entries.filter { BearyDiaryPin.isOwn($0) }
        guard !own.isEmpty else {
            BearyToast.show(in: host.view, message: NSLocalizedString("batch.none_own", comment: ""))
            done(false)
            return
        }
        switch key {
        case "delete": confirmDelete(entries: own, host: host, reload: reload, done: done)
        case "move": pickBook(entries: own, host: host, reload: reload, done: done)
        case "tag": addTags(entries: own, host: host, reload: reload, done: done)
        case "untag":
            guard let contextTag = contextTag else { done(false); return }
            applyTagChange(entries: own, host: host, reload: reload, done: done) { tags in
                tags.filter { $0.lowercased() != contextTag.lowercased() }
            }
        case "vault": confirmVault(entries: own, host: host, reload: reload, done: done)
        case "unvault": setArchived(entries: own, archived: false, host: host, reload: reload, done: done)
        case "bookmark": setBookmarked(entries: own, bookmarked: true, host: host, reload: reload, done: done)
        case "unbookmark": setBookmarked(entries: own, bookmarked: false, host: host, reload: reload, done: done)
        case "pin": pin(entries: own, host: host, reload: reload, done: done)
        default: done(false)
        }
    }

    // MARK: - 通用逐篇执行（失败逆序回滚）

    private typealias Step = (_ entry: Entry, _ completion: @escaping (Bool) -> Void) -> Void

    private static func runSequential(entries: [Entry], step: @escaping Step,
                                      rollback: @escaping Step,
                                      completion: @escaping (Bool) -> Void) {
        var doneEntries: [Entry] = []
        func next(_ index: Int) {
            if index >= entries.count {
                completion(true)
                return
            }
            step(entries[index]) { ok in
                if ok {
                    doneEntries.append(entries[index])
                    next(index + 1)
                } else {
                    // 逆序回滚已成功篇，回滚结果不阻塞失败反馈。
                    let group = DispatchGroup()
                    for entry in doneEntries.reversed() {
                        group.enter()
                        rollback(entry) { _ in group.leave() }
                    }
                    group.notify(queue: .main) { completion(false) }
                }
            }
        }
        next(0)
    }

    private static func localUpsert(_ entry: Entry, completion: @escaping (Bool) -> Void) {
        let account = accountId
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyEntrySyncStore.upsertEntry(accountId: account, entry: entry)
            DispatchQueue.main.async { completion(ok) }
        }
    }

    private static func finish(ok: Bool, host: UIViewController, reload: @escaping () -> Void,
                               done: @escaping (Bool) -> Void,
                               successMessage: String, undo: (() -> Void)? = nil) {
        if ok {
            reload()
            // 批量删除／改暗格／恢复后小组件快照同步（单篇路径已有触发，批量此前缺）。
            BearyWidgetSnapshotWriter.refresh()
            BearyToast.show(in: host.view, message: successMessage,
                            actionTitle: undo == nil ? nil : NSLocalizedString("common.undo", comment: ""),
                            action: undo.map { action in { action(); reload(); BearyWidgetSnapshotWriter.refresh() } })
            done(true)
        } else {
            BearyToast.show(in: host.view, message: BearyRepeatedCopy.operationFailedRetry)
            done(false)
        }
    }

    private static func countMessage(_ key: String, _ count: Int) -> String {
        String(format: NSLocalizedString(key, comment: ""), count)
    }

    // MARK: - 删除进回收站

    private static func confirmDelete(entries: [Entry], host: UIViewController,
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        // 上锁篇按单篇规则：先过 Face ID 一次。
        if let locked = entries.first(where: { $0.isFaceLocked }) {
            BearyDiaryLock.requestAccessIfLocked(entry: locked) { granted in
                guard granted else { done(false); return }
                confirmDeleteVerified(entries: entries, host: host, reload: reload, done: done)
            }
            return
        }
        confirmDeleteVerified(entries: entries, host: host, reload: reload, done: done)
    }

    private static func confirmDeleteVerified(entries: [Entry], host: UIViewController,
                                              reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let days = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        let message = String(format: NSLocalizedString("batch.delete_confirm_format", comment: ""),
                             entries.count, days)
        BearyConfirmSheet.show(from: host, title: NSLocalizedString("batch.delete_title", comment: ""),
                               message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""),
                                     style: .destructive,
                                     handler: { deleteEntries(entries: entries, host: host, reload: reload, done: done) },
                                     iconName: "icon_trash"),
        ], onDismissWithoutAction: { done(false) })
    }

    private static func deleteOne(_ entry: Entry, completion: @escaping (Bool) -> Void) {
        guard let entryId = entry.id, !entryId.isEmpty else { completion(false); return }
        let account = accountId
        let propagate = needsPropagation(entry)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyTombstonePropagation.writeDeleteTombstone(
                accountId: account, entry: entry,
                retentionDays: BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser))
            DispatchQueue.main.async {
                if ok {
                    BearyTombstonePropagation.noteDeleted(entryId: entryId, accountId: account, propagate: propagate)
                }
                completion(ok)
            }
        }
    }

    private static func restoreOne(_ entry: Entry, completion: @escaping (Bool) -> Void) {
        guard let entryId = entry.id, !entryId.isEmpty else { completion(false); return }
        let account = accountId
        let propagate = needsPropagation(entry)
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyTombstonePropagation.writeRestore(accountId: account, entry: entry)
            DispatchQueue.main.async {
                if ok {
                    BearyTombstonePropagation.noteRestored(entryId: entryId, accountId: account, propagate: propagate)
                }
                completion(ok)
            }
        }
    }

    private static func deleteEntries(entries: [Entry], host: UIViewController,
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        runSequential(entries: entries, step: deleteOne, rollback: restoreOne) { ok in
            for entry in entries {
                if let entryId = entry.id {
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: ok ? false : entry.isPinned)
                }
            }
            finish(ok: ok, host: host, reload: reload, done: done,
                   successMessage: countMessage("batch.deleted_format", entries.count),
                   undo: {
                       runSequential(entries: entries, step: restoreOne, rollback: deleteOne) { _ in }
                   })
        }
    }

    // MARK: - 移动日记本

    private static func pickBook(entries: [Entry], host: UIViewController,
                                 reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let account = accountId
        let books = BearyDiaryBookStore.loadBooks(accountId: account)
        // 未分类单独一组、各日记本一组（2026-12-14 分组口径），顺序不变。
        let uncategorized = [BearyConfirmSheet.Action(title: NSLocalizedString("batch.uncategorized", comment: ""),
                                     handler: { assign(entries: entries, bookId: nil, host: host, reload: reload, done: done) },
                                     iconName: "icon_folder_open")]
        let bookActions = books.map { book in
            BearyConfirmSheet.Action(
                title: book.name,
                handler: { assign(entries: entries, bookId: book.id, host: host, reload: reload, done: done) },
                iconName: "icon_diary")
        }
        BearyConfirmSheet.showGrouped(from: host, title: NSLocalizedString("batch.move_title", comment: ""),
                               message: nil, groups: [uncategorized, bookActions],
                               onDismissWithoutAction: { done(false) })
    }

    private static func assign(entries: [Entry], bookId: String?, host: UIViewController,
                               reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let account = accountId
        let previous: [(String, String?)] = entries.compactMap { entry in
            guard let entryId = entry.id else { return nil }
            return (entryId, BearyDiaryBookStore.bookId(forEntryId: entryId, accountId: account))
        }
        var allOk = true
        for (entryId, _) in previous {
            if !BearyDiaryBookStore.assign(accountId: account, entryId: entryId, bookId: bookId) {
                allOk = false
            }
        }
        if !allOk {
            for (entryId, old) in previous {
                _ = BearyDiaryBookStore.assign(accountId: account, entryId: entryId, bookId: old)
            }
        }
        finish(ok: allOk, host: host, reload: reload, done: done,
               successMessage: countMessage("batch.moved_format", entries.count),
               undo: {
                   for (entryId, old) in previous {
                       _ = BearyDiaryBookStore.assign(accountId: account, entryId: entryId, bookId: old)
                   }
               })
    }

    // MARK: - 标签

    private static func addTags(entries: [Entry], host: UIViewController,
                                reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        BearyTagPicker.show(from: host, selected: []) { picked in
            let newTags = picked.compactMap { BearyTagPicker.normalizeTag($0) }
            guard !newTags.isEmpty else { done(false); return }
            // 免费标签上限 10：新建标签触上限拦截弹 Plus，保留选择。
            if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
                BearyAPI.shared.fetchMyTags { result in
                    DispatchQueue.main.async {
                        var existing: Set<String> = []
                        if case .success(let tags) = result {
                            existing = Set(tags.map { $0.tag.lowercased() })
                        } else {
                            existing = Set(entries.flatMap { $0.tags ?? [] }.map { $0.lowercased() })
                        }
                        let creating = newTags.filter { !existing.contains($0.lowercased()) }
                        if existing.count + creating.count > 10 {
                            BearyPlusGate.presentPlusPage(from: host)
                            done(false)
                            return
                        }
                        applyTagChange(entries: entries, host: host, reload: reload, done: done) { tags in
                            var merged = tags
                            for tag in newTags
                            where !merged.contains(where: { $0.lowercased() == tag.lowercased() }) {
                                merged.append(tag)
                            }
                            return merged
                        }
                    }
                }
                return
            }
            applyTagChange(entries: entries, host: host, reload: reload, done: done) { tags in
                var merged = tags
                for tag in newTags where !merged.contains(where: { $0.lowercased() == tag.lowercased() }) {
                    merged.append(tag)
                }
                return merged
            }
        }
    }

    private static func applyTagChange(entries: [Entry], host: UIViewController,
                                       reload: @escaping () -> Void, done: @escaping (Bool) -> Void,
                                       transform: @escaping ([String]) -> [String]) {
        let step: Step = { entry, completion in
            var updated = entry
            updated.tags = transform(entry.tags ?? [])
            saveEntryFields(updated, original: entry, completion: completion)
        }
        let rollback: Step = { entry, completion in
            saveEntryFields(entry, original: entry, completion: completion)
        }
        runSequential(entries: entries, step: step, rollback: rollback) { ok in
            finish(ok: ok, host: host, reload: reload, done: done,
                   successMessage: countMessage("batch.tagged_format", entries.count),
                   undo: {
                       runSequential(entries: entries, step: rollback, rollback: step) { _ in }
                   })
        }
    }

    /// 标签等字段落盘：本地 upsert + 服务端 updateEntry（只留本机/游客不发）。
    private static func saveEntryFields(_ updated: Entry, original: Entry,
                                        completion: @escaping (Bool) -> Void) {
        guard let entryId = updated.id, !entryId.isEmpty else { completion(false); return }
        localUpsert(updated) { localOk in
            guard localOk else { completion(false); return }
            guard needsServer(updated) else { completion(true); return }
            BearyAPI.shared.updateEntry(
                id: entryId, content: updated.content ?? "", images: updated.images ?? [],
                weather: updated.weather, quoteId: updated.quoteId, title: updated.title,
                mentionedUserId: updated.mentionedUserId,
                locationName: updated.locationName, locationDistrict: updated.locationDistrict,
                locationLatitude: updated.locationLatitude, locationLongitude: updated.locationLongitude,
                temperature: updated.temperatureC, liveVideos: updated.liveVideos,
                tags: updated.tags ?? []) { result in
                DispatchQueue.main.async {
                    if case .success = result {
                        completion(true)
                    } else {
                        localUpsert(original) { _ in completion(false) }
                    }
                }
            }
        }
    }

    // MARK: - 暗格

    private static func confirmVault(entries: [Entry], host: UIViewController,
                                     reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let message = String(format: NSLocalizedString("batch.vault_confirm_format", comment: ""),
                             entries.count)
        BearyConfirmSheet.show(from: host, title: NSLocalizedString("batch.vault_title", comment: ""),
                               message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("batch.vault", comment: ""),
                                     handler: {
                                         BearyDiaryVaultGate.requestAccess { granted in
                                             guard granted else { done(false); return }
                                             setArchived(entries: entries, archived: true, host: host, reload: reload, done: done)
                                         }
                                     },
                                     iconName: "icon_archive"),
        ], onDismissWithoutAction: { done(false) })
    }

    private static func setArchived(entries: [Entry], archived: Bool, host: UIViewController,
                                    reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let step: Step = { entry, completion in
            guard let entryId = entry.id, !entryId.isEmpty else { completion(false); return }
            var updated = entry
            updated.archived = archived ? 1 : 0
            updated.archivedAt = archived ? Date.nowMs : nil
            localUpsert(updated) { localOk in
                guard localOk else { completion(false); return }
                guard needsServer(entry) else { completion(true); return }
                let call: (@escaping (Result<BearyAPI.ArchiveResponse, APIError>) -> Void) -> Void =
                    archived ? { BearyAPI.shared.archiveEntry(id: entryId, completion: $0) }
                             : { BearyAPI.shared.unarchiveEntry(id: entryId, completion: $0) }
                call { result in
                    DispatchQueue.main.async {
                        if case .success = result {
                            completion(true)
                        } else {
                            localUpsert(entry) { _ in completion(false) }
                        }
                    }
                }
            }
        }
        let rollback: Step = { entry, completion in
            var reverted = entry
            reverted.archived = archived ? 0 : 1
            localUpsert(reverted) { _ in completion(true) }
        }
        runSequential(entries: entries, step: step, rollback: rollback) { ok in
            finish(ok: ok, host: host, reload: reload, done: done,
                   successMessage: countMessage(archived ? "batch.vaulted_format" : "batch.unvaulted_format",
                                                entries.count),
                   undo: {
                       runSequential(entries: entries, step: rollback, rollback: step) { _ in }
                   })
        }
    }

    // MARK: - 收藏

    private static func setBookmarked(entries: [Entry], bookmarked: Bool, host: UIViewController,
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        // MCP 止血：批量收藏同样强制先落本地——逐篇把显示版落成
        // 本地副本（落盘队列串行，与同步收尾互斥）后才记收藏，
        // 任一篇落本地失败整批不记、报失败不谎报。取消收藏不落。
        let account = accountId
        let seedStep: Step = { entry, completion in
            guard bookmarked else { completion(true); return }
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
                let ok = BearyEntrySyncStore.seedLocalCopyIfAbsent(accountId: account, entry: entry)
                DispatchQueue.main.async { completion(ok) }
            }
        }
        runSequential(entries: entries, step: seedStep, rollback: { _, completion in completion(true) }) { seeded in
            guard seeded else {
                finish(ok: false, host: host, reload: reload, done: done,
                       successMessage: countMessage("batch.bookmarked_format", entries.count))
                return
            }
            for entry in entries {
                guard let entryId = entry.id, !entryId.isEmpty else { continue }
                if BearyBookmarkStore.isBookmarked(entryId: entryId) != bookmarked {
                    _ = BearyBookmarkStore.toggle(entryId: entryId)
                }
            }
            finish(ok: true, host: host, reload: reload, done: done,
               successMessage: countMessage(bookmarked ? "batch.bookmarked_format" : "batch.unbookmarked_format",
                                            entries.count),
               undo: {
                   for entry in entries {
                       guard let entryId = entry.id, !entryId.isEmpty else { continue }
                       if BearyBookmarkStore.isBookmarked(entryId: entryId) == bookmarked {
                           _ = BearyBookmarkStore.toggle(entryId: entryId)
                       }
                   }
               })
        }
    }

    // MARK: - 置顶（免费 3 篇，超名额只置顶到满）

    private static func pin(entries: [Entry], host: UIViewController,
                            reload: @escaping () -> Void, done: @escaping (Bool) -> Void) {
        let unpinned = entries.filter { !$0.isPinned }
        guard !unpinned.isEmpty else {
            BearyToast.show(in: host.view, message: NSLocalizedString("batch.already_pinned", comment: ""))
            done(true)
            return
        }
        var targets = unpinned
        var limited = false
        if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
            // 免费计数全量口径：选中集＋记忆＋本机全部可见篇的置顶并集，
            // 只数选中集会漏算选中集外的已置顶、超名额放行。
            var alreadyIds = BearyDiaryPin.pinnedIds(excluding: "", in: entries)
            alreadyIds.formUnion(BearyDiaryBookStore.localEntries(accountId: accountId)
                .filter { $0.isPinned }.compactMap { $0.id })
            let already = alreadyIds.count
            let remaining = max(0, BearyDiaryPin.maxPinnedCount - already)
            if unpinned.count > remaining {
                targets = Array(unpinned.prefix(remaining))
                limited = true
            }
        }
        guard !targets.isEmpty else {
            BearyToast.show(in: host.view, message: NSLocalizedString("diary_pin.limit_reached", comment: ""))
            done(false)
            return
        }
        let step: Step = { entry, completion in
            guard let entryId = entry.id, !entryId.isEmpty else { completion(false); return }
            var updated = entry
            updated.pinned = 1
            updated.pinnedAt = Date.nowMs
            localUpsert(updated) { localOk in
                guard localOk else { completion(false); return }
                guard needsServer(entry) else {
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: true)
                    completion(true)
                    return
                }
                BearyAPI.shared.pinEntry(id: entryId) { result in
                    DispatchQueue.main.async {
                        if case .success = result {
                            BearyDiaryPin.notePinResult(entryId: entryId, pinned: true)
                            completion(true)
                        } else {
                            localUpsert(entry) { _ in completion(false) }
                        }
                    }
                }
            }
        }
        let rollback: Step = { entry, completion in
            guard let entryId = entry.id else { completion(true); return }
            localUpsert(entry) { _ in
                BearyDiaryPin.notePinResult(entryId: entryId, pinned: false)
                if needsServer(entry) {
                    BearyAPI.shared.unpinEntry(id: entryId) { _ in
                        DispatchQueue.main.async { completion(true) }
                    }
                } else {
                    completion(true)
                }
            }
        }
        runSequential(entries: targets, step: step, rollback: rollback) { ok in
            let message = limited
                ? String(format: NSLocalizedString("batch.pinned_limited_format", comment: ""), targets.count, BearyDiaryPin.maxPinnedCount)
                : countMessage("batch.pinned_format", targets.count)
            finish(ok: ok, host: host, reload: reload, done: done, successMessage: message,
                   undo: {
                       runSequential(entries: targets, step: rollback, rollback: step) { _ in }
                   })
        }
    }
}

extension BearyBatchOperations {

    /// 条目列表页通用接入：entries/visibleRows 由宿主提供，操作走 perform。
    static func makeController(host: UIViewController,
                               actions: [BearyBatchAction],
                               allowsSelectAll: Bool,
                               entries: @escaping () -> [Entry],
                               visibleRows: @escaping () -> [(String, CGRect, UIView?)],
                               contextTag: String? = nil,
                               reload: @escaping () -> Void) -> BearyBatchSelectController {
        BearyBatchSelectController(host: host, config: .init(
            actions: actions,
            allowsSelectAll: allowsSelectAll,
            allIds: { entries().compactMap { $0.id }.filter { !$0.isEmpty } },
            visibleRows: visibleRows,
            onAction: { [weak host] key, ids, done in
                guard let host = host else { done(false); return }
                let byId = Dictionary(entries().compactMap { entry -> (String, Entry)? in
                    guard let entryId = entry.id else { return nil }
                    return (entryId, entry)
                }, uniquingKeysWith: { first, _ in first })
                let picked = ids.compactMap { byId[$0] }
                perform(key: key, entries: picked, host: host,
                        contextTag: contextTag, reload: reload, done: done)
            }))
    }

    /// table 页可见行 frame（宿主 view 坐标系）。
    static func tableVisibleRows(tableView: UITableView, hostView: UIView,
                                 entryIdAt: (IndexPath) -> String?) -> [(String, CGRect, UIView?)] {
        (tableView.indexPathsForVisibleRows ?? []).compactMap { indexPath in
            guard let entryId = entryIdAt(indexPath), !entryId.isEmpty,
                  let cell = tableView.cellForRow(at: indexPath) else { return nil }
            return (entryId, cell.convert(cell.bounds, to: hostView), cell)
        }
    }

    /// stack 页可见行 frame（宿主 view 坐标系）。
    static func stackVisibleRows(rowViews: [String: UIView], hostView: UIView) -> [(String, CGRect, UIView?)] {
        rowViews.compactMap { entryId, rowView in
            guard rowView.window != nil else { return nil }
            return (entryId, rowView.convert(rowView.bounds, to: hostView), rowView)
        }
    }
}
