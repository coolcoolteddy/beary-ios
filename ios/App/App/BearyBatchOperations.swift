import UIKit
import ObjectiveC

// ===== 批量操作执行层（2026-12-13 批量多选）=====
// 一批只执行一个操作；本地落盘整批成功或回滚，任一失败逆序
// 回滚已成功篇。删除／恢复统一本地墓碑先行、传播走同步路
// （批1止血支3），不发服务端。

enum BearyBatchOperations {

    /// 批量乐观退场（动效 A3）：真正执行点（确认／选完之后）把选中
    /// 可见行降 alpha＋锁交互，给即时反馈又不谎称已消失——收藏／
    /// 置顶／加标签行本就留列，淡出收高会说谎。成功 finish 先瞬时
    /// 复位再 reload（新行 alpha 正常，不闪回）；失败动画复位。
    /// 行视图强引用只活到 finish，复位即释放；执行中滚动复用的
    /// cell 可能短暂带 dim，finish 复位兜底。
    /// An execution may outlive selection dismissal. Its receipt may still
    /// commit, but it must not alter a replacement selection or its rows.
    final class SelectionPresentation {
        private(set) var generation = UUID()
        private(set) var active = false
        private(set) var owner: BearyBookmarkProjection.Owner?
        var exit: BatchRowExit?
        var onInvalidOwner: (() -> Void)?

        /// A live selection cannot survive owner/epoch replacement. Only
        /// this presentation may retire its own selection and exact row
        /// leases. No old result is shown in the new session.
        func requireCurrentOwner() -> Bool {
            guard active else { return false }
            guard owner == BearyBookmarkStore.currentOwner() else {
                if let onInvalidOwner {
                    onInvalidOwner()
                } else {
                    setActive(false)
                }
                return false
            }
            return true
        }

        func setActive(_ value: Bool) {
            if value {
                generation = UUID()
                owner = BearyBookmarkStore.currentOwner()
                active = true
            } else {
                // Synchronous cleanup while the selector still owns its
                // interaction gate; never defer old row restoration.
                exit?.restore(animated: false)
                exit = nil
                active = false
            }
        }
    }

    /// A dim lease is bound to the actual rendered row instance and
    /// owner. Reuse/reconfigure retires it before the new binding is drawn,
    /// including A -> B -> A with the same entry id.
    private final class RowDimLease {
        let owner: BearyBookmarkProjection.Owner
        let entryId: String
        let initialAlpha: CGFloat
        init(owner: BearyBookmarkProjection.Owner, entryId: String, initialAlpha: CGFloat) {
            self.owner = owner
            self.entryId = entryId
            self.initialAlpha = initialAlpha
        }
    }

    private static var rowDimLeaseKey: UInt8 = 0

    private static func dimLease(on view: UIView) -> RowDimLease? {
        objc_getAssociatedObject(view, &rowDimLeaseKey) as? RowDimLease
    }

    /// Actual binding boundaries call this before reusing the row.
    static func invalidateRowPresentation(_ view: UIView) {
        BearyBatchRowBinding.invalidate(view)
        guard let lease = dimLease(on: view) else { return }
        releaseDimLease(lease, on: view)
    }

    private static func releaseDimLease(_ lease: RowDimLease, on view: UIView) {
        guard dimLease(on: view) === lease else { return }
        objc_setAssociatedObject(view, &rowDimLeaseKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // Preserve a newer independent alpha animation that has already
        // set a different final model value.
        if view.alpha == lease.initialAlpha * 0.45 { view.alpha = lease.initialAlpha }
    }

    final class BatchRowExit {
        private let entries: [Entry]
        private let visibleRows: () -> [(String, CGRect, UIView?)]
        private weak var presentation: SelectionPresentation?
        private let generation: UUID
        private let owner: BearyBookmarkProjection.Owner?
        private let clear = BearyLocalClearDurableState.captureLocalMutation()
        private var dimmed: [(view: UIView, lease: RowDimLease)] = []

        init(entries: [Entry], visibleRows: @escaping () -> [(String, CGRect, UIView?)],
             presentation: SelectionPresentation) {
            self.entries = entries
            self.visibleRows = visibleRows
            self.presentation = presentation
            self.generation = presentation.generation
            self.owner = presentation.owner
        }

        var mutationOwner: BearyBookmarkProjection.Owner? { owner }
        func withMutation<T>(_ work: () -> T) -> T? {
            BearyLocalClearDurableState.withLocalMutation(clear, work)
        }
        func allowsMutation() -> Bool {
            owner == BearyBookmarkStore.currentOwner() && BearyLocalClearDurableState.acceptsLocalMutation(clear)
        }

        var isCurrent: Bool {
            guard let presentation, presentation.active,
                  presentation.generation == generation,
                  presentation.exit === self else { return false }
            // Check actual exit instance before owner invalidation: a late
            // receipt from an earlier action cannot retire a newer action.
            return presentation.requireCurrentOwner()
        }

        /// Dismiss or finish only this action. A second callback from a
        /// completed or replaced exit has no presentation to mutate.
        func retirePresentation() -> Bool {
            guard isCurrent, let presentation else { return false }
            restore(animated: false)
            presentation.exit = nil
            return true
        }

        /// A successful toast can be undone after its own selection exits,
        /// but not while a new selection owns this page.
        var permitsUndoPresentation: Bool {
            presentation?.generation == generation && allowsMutation()
        }

        func begin() {
            guard isCurrent, dimmed.isEmpty, let owner else { return }
            let ids = Set(entries.compactMap { $0.id })
            for (entryId, _, rowView) in visibleRows() where ids.contains(entryId) {
                guard let rowView,
                      !dimmed.contains(where: { $0.view === rowView }) else { continue }
                if let cell = rowView as? BearyTimelineCell, cell.displayedEntryId != entryId { continue }
                if let cell = rowView as? BearyDiaryCardCell, cell.currentEntry?.id != entryId { continue }
                if let old = BearyBatchOperations.dimLease(on: rowView) {
                    BearyBatchOperations.releaseDimLease(old, on: rowView)
                }
                let lease = RowDimLease(owner: owner, entryId: entryId, initialAlpha: rowView.alpha)
                objc_setAssociatedObject(rowView, &BearyBatchOperations.rowDimLeaseKey,
                                         lease, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
                dimmed.append((rowView, lease))
            }
            // Row interaction is already owned by the selection controller;
            // the dim lease must not overwrite its interaction restoration.
            guard !dimmed.isEmpty else { return }
            let dim = { for item in self.dimmed {
                guard BearyBatchOperations.dimLease(on: item.view) === item.lease else { continue }
                item.view.alpha = item.lease.initialAlpha * 0.45
            } }
            if BearyMotion.animated(true) {
                UIView.animate(withDuration: BearyMotion.micro, animations: dim)
            } else {
                dim()
            }
        }

        func restore(animated: Bool) {
            guard !dimmed.isEmpty else { return }
            let items = dimmed
            dimmed = []
            let reset = {
                for item in items {
                    guard item.lease.owner == self.owner else { continue }
                    BearyBatchOperations.releaseDimLease(item.lease, on: item.view)
                }
            }
            if animated, BearyMotion.animated(true) {
                UIView.animate(withDuration: BearyMotion.micro, animations: reset)
            } else {
                reset()
            }
        }
    }

    static var accountId: Int {
        SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 是否登记墓碑传播：仅只留本机不传播；
    /// 其余（含游客局域网篇）传播到各条同步路。
    private static func needsPropagation(_ entry: Entry) -> Bool {
        entry.isSyncable
    }

    // 本地先行（批2 D）：同步路由永不选 Beary 服务器路，
    // 批量写只落本地桶靠同步路对账，不直写服务器。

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
                        contextTag: String? = nil,
                        presentation: SelectionPresentation,
                        visibleRows: @escaping () -> [(String, CGRect, UIView?)] = { [] },
                        reload: @escaping () -> Void,
                        done: @escaping (Bool) -> Void) {
        guard presentation.requireCurrentOwner() else { return }
        let own = entries.filter { BearyDiaryPin.isOwn($0) }
        guard !own.isEmpty else {
            BearyToast.show(in: host.view, message: NSLocalizedString("batch.none_own", comment: ""))
            done(false)
            return
        }
        let exit = BatchRowExit(entries: own, visibleRows: visibleRows, presentation: presentation)
        presentation.exit?.restore(animated: false)
        presentation.exit = exit
        let complete: (Bool) -> Void = { [weak exit] success in
            guard exit?.retirePresentation() == true else { return }
            done(success)
        }
        switch key {
        case "delete": confirmDelete(entries: own, host: host, reload: reload, done: complete, exit: exit)
        case "move": pickBook(entries: own, host: host, reload: reload, done: complete, exit: exit)
        case "tag": addTags(entries: own, host: host, reload: reload, done: complete, exit: exit)
        case "untag":
            guard let contextTag = contextTag else { complete(false); return }
            applyTagChange(entries: own, host: host, reload: reload, done: complete, exit: exit) { tags in
                tags.filter { $0.lowercased() != contextTag.lowercased() }
            }
        case "vault": confirmVault(entries: own, host: host, reload: reload, done: complete, exit: exit)
        case "unvault": setArchived(entries: own, archived: false, host: host, reload: reload, done: complete, exit: exit)
        case "bookmark": setBookmarked(entries: own, bookmarked: true, host: host, reload: reload, done: complete, exit: exit)
        case "unbookmark": setBookmarked(entries: own, bookmarked: false, host: host, reload: reload, done: complete, exit: exit)
        case "pin": pin(entries: own, host: host, reload: reload, done: complete, exit: exit)
        default: complete(false)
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

    // Undo never replays a stale forward write after a partial undo. Each
    // receipt is independently checked; report partial failure and reload.
    private static func undoFields(entries: [Entry], step: @escaping Step, completion: @escaping (Bool) -> Void) {
        var allSucceeded = true
        func next(_ index: Int) {
            guard index < entries.count else { completion(allSucceeded); return }
            step(entries[index]) { ok in
                allSucceeded = allSucceeded && ok
                next(index + 1)
            }
        }
        next(0)
    }

    private static func localField(_ original: Entry, field: BearyEntrySyncStore.BatchFieldChange,
                                   exit: BatchRowExit, completion: @escaping (Entry?) -> Void) {
        guard let owner = exit.mutationOwner, exit.allowsMutation() else { completion(nil); return }
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId, work: {
            guard exit.allowsMutation(), let source = BearyEntrySyncStore.RowSnapshot.capture() else { return nil as Entry? }
            return exit.withMutation {
                BearyEntrySyncStore.commitBatchField(accountId: owner.accountId, original: original,
                    source: source, field: field, authorized: { exit.allowsMutation() })?.entry
            } ?? nil
        }, completion: { result in
            DispatchQueue.main.async { completion(exit.allowsMutation() ? (result ?? nil) : nil) }
        })
    }

    /// undo 为异步完成型（动效 A3 功能修）：删除／标签／暗格／置顶
    /// 的撤销是逐篇异步落盘，旧写法 action() 后立刻 reload，行还没
    /// 恢复就重读、撤销后行不回来。改撤销完成回调里才 reload＋刷
    /// 小组件，失败补 toast（reload 仍走，界面显真实态不谎报）。
    private static func finish(ok: Bool, host: UIViewController, reload: @escaping () -> Void,
                               done: @escaping (Bool) -> Void, exit: BatchRowExit,
                               successMessage: String, isDelete: Bool = false,
                               undo: ((@escaping (Bool) -> Void) -> Void)? = nil) {
        // The widget is a projection of the committed store, not a row
        // or overlay. A successful write must refresh it even if its
        // originating selection has been dismissed.
        if ok { BearyWidgetSnapshotWriter.refresh() }
        guard exit.isCurrent else { return }
        if ok {
            exit.restore(animated: false)
            reload()
            guard exit.isCurrent else { return }
            // 批量完成一处收口震动（2026-12-20 Li 批准）：成功 selection 最轻，
            // 批量删除确认落地改 light（不用 success），一动作一震不叠震；
            // 撤销是另一动作，不在此补震。
            if isDelete {
                BearyHaptics.press()
            } else {
                BearyHaptics.selection()
            }
            BearyToast.show(in: host.view, message: successMessage,
                            actionTitle: undo == nil ? nil : NSLocalizedString("common.undo", comment: ""),
                            action: undo.map { action in
                                {
                                    guard exit.permitsUndoPresentation else { return }
                                    action { undoOk in
                                        BearyWidgetSnapshotWriter.refresh()
                                        guard exit.permitsUndoPresentation else { return }
                                        reload()
                                        guard exit.permitsUndoPresentation else { return }
                                        if !undoOk {
                                            BearyToast.show(in: host.view,
                                                            message: BearyRepeatedCopy.operationFailedRetry)
                                        }
                                    }
                                }
                            })
            done(true)
        } else {
            exit.restore(animated: true)
            reload()
            // 批量失败 warning（与失败 toast 同发，只震一次）。
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: host.view, message: BearyRepeatedCopy.operationFailedRetry)
            done(false)
        }
    }

    private static func countMessage(_ key: String, _ count: Int) -> String {
        NSString.localizedStringWithFormat(NSLocalizedString(key, comment: "") as NSString, count) as String
    }

    // MARK: - 删除进回收站

    private static func confirmDelete(entries: [Entry], host: UIViewController,
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        // 上锁篇按单篇规则：先过 Face ID 一次。
        if let locked = entries.first(where: { $0.isFaceLocked }) {
            BearyDiaryLock.requestAccessIfLocked(entry: locked) { granted in
                guard exit.isCurrent else { return }
                guard granted else { done(false); return }
                confirmDeleteVerified(entries: entries, host: host, reload: reload, done: done, exit: exit)
            }
            return
        }
        confirmDeleteVerified(entries: entries, host: host, reload: reload, done: done, exit: exit)
    }

    private static func confirmDeleteVerified(entries: [Entry], host: UIViewController,
                                              reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        let days = BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser)
        let format = entries.count == 1
            ? NSLocalizedString("batch.delete_confirm_one_format", comment: "")
            : NSLocalizedString("batch.delete_confirm_format", comment: "")
        let message = NSString.localizedStringWithFormat(format as NSString, entries.count, days) as String
        BearyConfirmSheet.show(from: host, title: NSLocalizedString("batch.delete_title", comment: ""),
                               message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("diary.delete", comment: ""),
                                     style: .destructive,
                                     handler: { deleteEntries(entries: entries, host: host, reload: reload, done: done, exit: exit) },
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
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        exit.begin()
        runSequential(entries: entries, step: deleteOne, rollback: restoreOne) { ok in
            for entry in entries {
                if let entryId = entry.id {
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: ok ? false : entry.isPinned)
                }
            }
            finish(ok: ok, host: host, reload: reload, done: done, exit: exit,
                   successMessage: countMessage("batch.deleted_format", entries.count), isDelete: true,
                   undo: { completion in
                       runSequential(entries: entries, step: restoreOne, rollback: deleteOne) { ok in
                           completion(ok)
                       }
                   })
        }
    }

    // MARK: - 移动日记本

    private static func pickBook(entries: [Entry], host: UIViewController,
                                 reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        let account = accountId
        let books = BearyDiaryBookStore.loadBooks(accountId: account)
        // 未分类单独一组、各日记本一组（2026-12-14 分组口径），顺序不变。
        let uncategorized = [BearyConfirmSheet.Action(title: NSLocalizedString("batch.uncategorized", comment: ""),
                                     handler: { assign(entries: entries, bookId: nil, host: host, reload: reload, done: done, exit: exit) },
                                     iconName: "icon_folder_open")]
        let bookActions = books.map { book in
            BearyConfirmSheet.Action(
                title: book.name,
                handler: { assign(entries: entries, bookId: book.id, host: host, reload: reload, done: done, exit: exit) },
                iconName: "icon_diary")
        }
        BearyConfirmSheet.showGrouped(from: host, title: NSLocalizedString("batch.move_title", comment: ""),
                               message: nil, groups: [uncategorized, bookActions],
                               onDismissWithoutAction: { done(false) })
    }

    private static func assign(entries: [Entry], bookId: String?, host: UIViewController,
                               reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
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
        finish(ok: allOk, host: host, reload: reload, done: done, exit: exit,
               successMessage: countMessage("batch.moved_format", entries.count),
               undo: { completion in
                   for (entryId, old) in previous {
                       _ = BearyDiaryBookStore.assign(accountId: account, entryId: entryId, bookId: old)
                   }
                   completion(true)
               })
    }

    // MARK: - 标签

    private static func addTags(entries: [Entry], host: UIViewController,
                                reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        BearyTagPicker.show(from: host, selected: []) { picked in
            guard exit.isCurrent else { return }
            let newTags = picked.compactMap { BearyTagPicker.normalizeTag($0) }
            guard !newTags.isEmpty else { done(false); return }
            // 免费标签上限 10：新建标签触上限拦截弹 Plus，保留选择。
            if !BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser) {
                // 本地聚合计数（批2 C/D）：本地桶全部篇标签并集，
                // 不拉服务器；暗格/上锁篇只数个数不露名（同标签
                // 选择器口径）。
                let account = accountId
                DispatchQueue.global(qos: .userInitiated).async {
                    var existing = Set<String>()
                    for entry in BearyDiaryBookStore.localEntries(accountId: account) {
                        for tag in entry.tags ?? [] where !tag.isEmpty {
                            existing.insert(tag.lowercased())
                        }
                    }
                    DispatchQueue.main.async {
                        guard exit.isCurrent else { return }
                        // A downgrade must not block reusing tags already in this library.
                        let creating = Set(newTags.map { $0.lowercased() }).subtracting(existing)
                        if !creating.isEmpty && existing.count + creating.count > 10 {
                            BearyPlusGate.presentPlusPage(from: host)
                            done(false)
                            return
                        }
                        applyTagChange(entries: entries, host: host, reload: reload, done: done, exit: exit) { tags in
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
            applyTagChange(entries: entries, host: host, reload: reload, done: done, exit: exit) { tags in
                var merged = tags
                for tag in newTags where !merged.contains(where: { $0.lowercased() == tag.lowercased() }) {
                    merged.append(tag)
                }
                return merged
            }
        }
    }

    private static func applyTagChange(entries: [Entry], host: UIViewController,
                                       reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit,
                                       transform: @escaping ([String]) -> [String]) {
        guard exit.isCurrent else { return }
        exit.begin()
        var receipts: [String: Entry] = [:]
        let step: Step = { entry, completion in
            guard let id = entry.id else { completion(false); return }
            localField(entry, field: .tags(transform(entry.tags ?? [])), exit: exit) { saved in
                receipts[id] = saved
                completion(saved != nil)
            }
        }
        let rollback: Step = { entry, completion in
            guard let id = entry.id, let saved = receipts[id] else { completion(false); return }
            localField(saved, field: .tags(entry.tags), exit: exit) { restored in
                if let restored { receipts[id] = restored }
                completion(restored != nil)
            }
        }
        runSequential(entries: entries, step: step, rollback: rollback) { ok in
            finish(ok: ok, host: host, reload: reload, done: done, exit: exit,
                   successMessage: countMessage("batch.tagged_format", entries.count),
                   undo: { completion in
                       undoFields(entries: entries, step: rollback) { ok in
                           completion(ok)
                       }
                   })
        }
    }

    /// 标签等字段落盘：只落本地桶（批2 D），本地成功即成功，
    /// 不直写服务器、失败不回滚本地改动；同步路后台对账。

    // MARK: - 暗格

    private static func confirmVault(entries: [Entry], host: UIViewController,
                                     reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        // 生物识别名随设备（面容 ID / 触控 ID / Optic ID），iPad 不写死面容。
        let message = NSString.localizedStringWithFormat(NSLocalizedString("batch.vault_confirm_format", comment: "") as NSString,
                             entries.count, BearyAppLockSettings.biometryName) as String
        BearyConfirmSheet.show(from: host, title: NSLocalizedString("batch.vault_title", comment: ""),
                               message: message, actions: [
            BearyConfirmSheet.Action(title: NSLocalizedString("batch.vault", comment: ""),
                                     handler: {
                                         guard exit.isCurrent else { return }
                                         BearyDiaryVaultGate.requestAccess { granted in
                                             guard exit.isCurrent else { return }
                                             guard granted else { done(false); return }
                                             setArchived(entries: entries, archived: true, host: host, reload: reload, done: done, exit: exit)
                                         }
                                     },
                                     iconName: "icon_archive"),
        ], onDismissWithoutAction: { done(false) })
    }

    private static func setArchived(entries: [Entry], archived: Bool, host: UIViewController,
                                    reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        exit.begin()
        var receipts: [String: Entry] = [:]
        let step: Step = { entry, completion in
            guard let id = entry.id else { completion(false); return }
            localField(entry, field: .archive(archived ? 1 : 0, archived ? Date.nowMs : nil), exit: exit) { saved in
                receipts[id] = saved
                completion(saved != nil)
            }
        }
        let rollback: Step = { entry, completion in
            guard let id = entry.id, let saved = receipts[id] else { completion(false); return }
            localField(saved, field: .archive(entry.archived, entry.archivedAt), exit: exit) { restored in
                if let restored { receipts[id] = restored }
                completion(restored != nil)
            }
        }
        runSequential(entries: entries, step: step, rollback: rollback) { ok in
            finish(ok: ok, host: host, reload: reload, done: done, exit: exit,
                   successMessage: countMessage(archived ? "batch.vaulted_format" : "batch.unvaulted_format",
                                                entries.count),
                   undo: { completion in
                       undoFields(entries: entries, step: rollback) { ok in
                           completion(ok)
                       }
                   })
        }
    }

    // MARK: - 收藏

    private static func setBookmarked(entries: [Entry], bookmarked: Bool, host: UIViewController,
                                      reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
        guard let owner = exit.mutationOwner, exit.allowsMutation() else { done(false); return }
        exit.begin()
        let admission = BearyBookmarkSyncStore.remoteAdmission()
        typealias Receipt = BearyBookmarkSyncStore.BatchReceipt
        // Seed on the diary disk queue, under the same owner / clear
        // admission as the final bookmark transaction. Never write any
        // bookmark if one of the selected source copies fails to save.
        BearyEntrySync.shared.runDiaryDiskWriteResult(accountId: owner.accountId, work: { () -> [Receipt]? in
            guard exit.allowsMutation() else { return nil }
            return exit.withMutation {
                let ids = entries.compactMap(\.id)
                guard ids.count == entries.count, ids.allSatisfy({ !$0.isEmpty }) else { return nil as [Receipt]? }
                if bookmarked {
                    for entry in entries {
                        guard exit.allowsMutation(), BearyEntrySyncStore.seedLocalCopyIfAbsent(
                            accountId: owner.accountId, entry: entry) else { return nil as [Receipt]? }
                    }
                }
                return BearyBookmarkSyncStore.setBatchBookmarked(entryIds: ids, accountId: owner.accountId,
                    bookmarked: bookmarked, admission: admission, mayCommit: { exit.allowsMutation() })
            } ?? nil
        }, completion: { result in
            DispatchQueue.main.async {
                let receipts = exit.allowsMutation() ? (result ?? nil) : nil
                let undo: ((@escaping (Bool) -> Void) -> Void)? = receipts.flatMap { saved in
                    guard !saved.isEmpty else { return nil }
                    return { completion in
                        let restored = exit.withMutation {
                            BearyBookmarkSyncStore.undoBatchBookmarks(saved, accountId: owner.accountId,
                                admission: admission, mayCommit: { exit.allowsMutation() })
                        } ?? false
                        completion(restored)
                    }
                }
                finish(ok: receipts != nil, host: host, reload: reload, done: done, exit: exit,
                       successMessage: countMessage(bookmarked ? "batch.bookmarked_format" : "batch.unbookmarked_format",
                                                    receipts?.count ?? 0),
                       undo: undo)
            }
        })
    }

    // MARK: - 置顶（免费 3 篇，超名额只置顶到满）

    private static func pin(entries: [Entry], host: UIViewController,
                            reload: @escaping () -> Void, done: @escaping (Bool) -> Void, exit: BatchRowExit) {
        guard exit.isCurrent else { return }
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
            // 批量置顶全达上限 warning（单篇同口径）；部分达上限走 finish
            // 成功 selection 一震，不在此叠 warning。
            BearyHaptics.rejectionWarning()
            BearyToast.show(in: host.view, message: NSLocalizedString("diary_pin.limit_reached", comment: ""))
            done(false)
            return
        }
        exit.begin()
        var receipts: [String: Entry] = [:]
        let step: Step = { entry, completion in
            guard let entryId = entry.id else { completion(false); return }
            localField(entry, field: .pin(1, Date.nowMs), exit: exit) { saved in
                receipts[entryId] = saved
                if saved != nil { BearyDiaryPin.notePinResult(entryId: entryId, pinned: true) }
                completion(saved != nil)
            }
        }
        let rollback: Step = { entry, completion in
            guard let entryId = entry.id, let saved = receipts[entryId] else { completion(false); return }
            localField(saved, field: .pin(entry.pinned, entry.pinnedAt), exit: exit) { restored in
                if let restored {
                    receipts[entryId] = restored
                    BearyDiaryPin.notePinResult(entryId: entryId, pinned: entry.isPinned)
                }
                completion(restored != nil)
            }
        }
        runSequential(entries: targets, step: step, rollback: rollback) { ok in
            let message = limited
                ? NSString.localizedStringWithFormat(NSLocalizedString("batch.pinned_limited_format", comment: "") as NSString, targets.count, BearyDiaryPin.maxPinnedCount) as String
                : countMessage("batch.pinned_format", targets.count)
            finish(ok: ok, host: host, reload: reload, done: done, exit: exit, successMessage: message,
                   undo: { completion in
                       undoFields(entries: targets, step: rollback) { ok in
                           completion(ok)
                       }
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
        let presentation = SelectionPresentation()
        let controller = BearyBatchSelectController(host: host, config: .init(
            actions: actions,
            allowsSelectAll: allowsSelectAll,
            allIds: { entries().compactMap { $0.id }.filter { !$0.isEmpty } },
            visibleRows: visibleRows,
            onAction: { [weak host] key, ids, done in
                guard let host = host else { done(false); return }
                guard presentation.requireCurrentOwner() else { return }
                let byId = Dictionary(entries().compactMap { entry -> (String, Entry)? in
                    guard let entryId = entry.id else { return nil }
                    return (entryId, entry)
                }, uniquingKeysWith: { first, _ in first })
                let picked = ids.compactMap { byId[$0] }
                guard picked.count == ids.count else { done(false); return }
                perform(key: key, entries: picked, host: host,
                        contextTag: contextTag, presentation: presentation,
                        visibleRows: visibleRows, reload: reload, done: done)
            }, onActiveChanged: { active in presentation.setActive(active) }))
        presentation.onInvalidOwner = { [weak controller] in
            controller?.deactivate()
        }
        return controller
    }

    /// table 页可见行 frame（宿主 view 坐标系）。
    static func tableVisibleRows(tableView: UITableView, hostView: UIView,
                                 entryIdAt: (IndexPath) -> String?) -> [(String, CGRect, UIView?)] {
        (tableView.indexPathsForVisibleRows ?? []).compactMap { indexPath in
            guard let entryId = entryIdAt(indexPath), !entryId.isEmpty,
                  let cell = tableView.cellForRow(at: indexPath) else { return nil }
            // Between a data publish and the next layout, an index may
            // already resolve to B while the physical cell still displays A.
            if let row = cell as? BearyTimelineCell, row.displayedEntryId != entryId { return nil }
            if let row = cell as? BearyDiaryCardCell, row.currentEntry?.id != entryId { return nil }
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
