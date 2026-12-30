import UIKit

// ===== 回收站批量恢复/彻底删除（2026-12-13 批量多选）=====

extension BearyTrashViewController {

    func installTrashBatchSelect() {
        let controller = BearyBatchSelectController(host: self, config: .init(
            actions: [
                BearyBatchAction(key: "restore",
                                 title: NSLocalizedString("batch.restore", comment: ""),
                                 iconName: "icon_restore_24"),
                BearyBatchAction(key: "purge",
                                 title: NSLocalizedString("batch.purge", comment: ""),
                                 iconName: "icon_trash", isDestructive: true),
            ],
            allowsSelectAll: true,
            allIds: { [weak self] in self?.trashItems.map { $0.id } ?? [] },
            visibleRows: { [weak self] in
                guard let self = self else { return [] }
                return BearyBatchOperations.stackVisibleRows(
                    rowViews: self.rowViewsByIdentifier, hostView: self.view)
            },
            onAction: { [weak self] key, ids, done in
                guard let self = self else { done(false); return }
                // 一键清空期间批量操作互斥，防快照后恢复被误删。
                guard self.trashEmptying == false else { done(false); return }
                let requested = Set(ids)
                let items = self.trashItems.filter { requested.contains($0.id) }
                guard items.count == ids.count, Set(items.map { $0.id }) == requested else {
                    done(false)
                    return
                }
                if key == "restore" {
                    self.batchRestore(items: items, done: done)
                } else {
                    self.batchPurge(items: items, done: done)
                }
            }))
        trashBatchSelect = controller
        controller.installEntryGesture()
    }

    private func verifyVaultIfNeeded(items: [TrashItem], completion: @escaping (Bool) -> Void) {
        // 暗格/上锁来源按单篇规则 Face ID 一次。
        if items.contains(where: { !$0.isContentVisible }) {
            BearyDiaryVaultGate.requestAccess(completion: completion)
        } else {
            completion(true)
        }
    }

    private func batchRestore(items: [TrashItem], done: @escaping (Bool) -> Void) {
        let current = batchScope()
        verifyVaultIfNeeded(items: items) { [weak self] granted in
            guard let self = self, granted, current() else { done(false); return }
            BearyTrashExpiryBatch.run(items: items, current: current, step: { item, completion in
                self.restoreTrashItem(item, completion: completion)
            }, refresh: Self.refreshBatchReminders) { [weak self] ok in
                guard let self = self else { done(false); return }
                if ok {
                    self.loadFirstPage()
                    // 回收站批量恢复后小组件快照同步（恢复篇重新计入统计／回访池）。
                    BearyWidgetSnapshotWriter.refresh()
                    // 批量恢复全成功只给一次 selection（与单篇恢复同档，
                    // 逐篇震会叠震）；临到期假条目未落盘，不给成功信号。
                    if items.contains(where: { $0.id.hasPrefix("dev-fake-trash") == false }) {
                        BearyHaptics.selection()
                    }
                    BearyToast.show(in: self.view,
                                    message: NSString.localizedStringWithFormat(NSLocalizedString("batch.restored_format", comment: "") as NSString,
                                                    items.count) as String,
                                    actionTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
                        guard let self = self else { return }
                        BearyTrashExpiryBatch.run(items: items, current: current, step: { item, completion in
                            self.deleteRestoredItem(item, completion: completion)
                        }, refresh: Self.refreshBatchReminders) { [weak self] _ in self?.loadFirstPage(); BearyWidgetSnapshotWriter.refresh() }
                    }
                    done(true)
                } else {
                    BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                    done(false)
                }
            }
        }
    }

    private func batchPurge(items: [TrashItem], done: @escaping (Bool) -> Void) {
        let current = batchScope()
        let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let request = BearyTombstonePropagation.CleanupAdmission.capture(account)
        verifyVaultIfNeeded(items: items) { [weak self] granted in
            guard let self = self, granted, current() else { done(false); return }
            let message = NSString.localizedStringWithFormat(NSLocalizedString("batch.purge_confirm_format", comment: "") as NSString,
                                 items.count) as String
            BearyConfirmSheet.show(from: self,
                                   title: NSLocalizedString("batch.purge_title", comment: ""),
                                   message: message, actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("batch.purge", comment: ""),
                                         style: .destructive,
                                         handler: { [weak self] in
                    guard let self = self else { done(false); return }
                    BearyTrashExpiryBatch.run(items: items, current: current, step: { item, completion in
                        self.purgeTrashItem(item, admission: request, completion: completion)
                    }, refresh: Self.refreshBatchReminders) { [weak self] ok in
                        guard let self = self else { done(false); return }
                        if ok {
                            self.loadFirstPage()
                            // 批量彻底删除全成功只给一次 swoosh + press
                            //（与单篇/一键清空同口径，逐篇震会叠震）；
                            // 有失败只 toast；临到期假条目未落盘，不给成功信号。
                            if items.contains(where: { $0.id.hasPrefix("dev-fake-trash") == false }) {
                                BearySoundPlayer.play(.deleteSwoosh)
                                BearyHaptics.press()
                            }
                            BearyToast.show(in: self.view,
                                            message: NSString.localizedStringWithFormat(NSLocalizedString("batch.purged_format", comment: "") as NSString,
                                                            items.count) as String)
                            done(true)
                        } else {
                            BearyToast.show(in: self.view, message: BearyRepeatedCopy.operationFailedRetry)
                            done(false)
                        }
                    }
                                         },
                                         iconName: "icon_trash"),
            ], onDismissWithoutAction: { done(false) })
        }
    }

    // Capture before the vault/confirmation sheets. Undo belongs to the same owner.
    private func batchScope() -> () -> Bool {
        let owner = BearyLocalNotifications.currentReminderRouteOwner()
        let clear = BearyCloudKitCheckpointStore.currentClearEpoch
        return {
            owner == BearyLocalNotifications.currentReminderRouteOwner()
                && clear == BearyCloudKitCheckpointStore.currentClearEpoch
        }
    }

    private static func refreshBatchReminders() {
        BearyLocalNotifications.shared.refreshAll(force: true)
    }

    private func restoreTrashItem(_ item: TrashItem, completion: @escaping (Bool) -> Void) {
        // 临到期假条目批量恢复只记摘除，不落盘、不传播。
        if item.id.hasPrefix("dev-fake-trash") {
            BearyDevPreviewState.trashFakeRemovedIds.insert(item.id)
            completion(true)
            return
        }
        let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        var entry = item.entrySnapshot ?? Self.entryFromTrashItem(item)
        entry.deviceOnly = item.isDeviceOnly ? true : nil
        if item.isLocalOrigin { entry.localOrigin = true }
        if item.isVaulted { entry.archived = 1 }
        if item.isFaceLocked { entry.faceLocked = 1 }
        entry.updatedAt = Date.nowMs
        let entryToSave = entry
        let propagate = item.isSyncable
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyTombstonePropagation.writeRestore(accountId: account, entry: entryToSave)
            DispatchQueue.main.async {
                if ok {
                    BearyTombstonePropagation.noteRestored(entryId: item.id, accountId: account, propagate: propagate)
                }
                completion(ok)
            }
        }
    }

    private func deleteRestoredItem(_ item: TrashItem, completion: @escaping (Bool) -> Void) {
        if item.id.hasPrefix("dev-fake-trash") {
            BearyDevPreviewState.trashFakeRemovedIds.remove(item.id)
            completion(true)
            return
        }
        let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        var entry = item.entrySnapshot ?? Self.entryFromTrashItem(item)
        entry.deviceOnly = item.isDeviceOnly ? true : nil
        if item.isLocalOrigin { entry.localOrigin = true }
        if item.isVaulted { entry.archived = 1 }
        if item.isFaceLocked { entry.faceLocked = 1 }
        let entryToSave = entry
        let propagate = item.isSyncable
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyTombstonePropagation.writeDeleteTombstone(
                accountId: account, entry: entryToSave,
                retentionDays: BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser))
            DispatchQueue.main.async {
                if ok {
                    BearyTombstonePropagation.noteDeleted(entryId: item.id, accountId: account, propagate: propagate)
                }
                completion(ok)
            }
        }
    }

    private func purgeTrashItem(_ item: TrashItem, admission: BearyTombstonePropagation.CleanupAdmission?, completion: @escaping (Bool) -> Void) {
        if item.id.hasPrefix("dev-fake-trash") {
            BearyDevPreviewState.trashFakeRemovedIds.insert(item.id)
            completion(true)
            return
        }
        let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        let propagate = item.isSyncable
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
            let ok = BearyTombstonePropagation.writePurge(accountId: account, admission: admission, item: item)
            DispatchQueue.main.async {
                if ok {
                    // 媒体随篇清理（单篇彻底删除同口径，此前批量路漏了）。
                    BearyImageLoader.shared.evictEntryImages(
                        keys: (item.imageKeys ?? []) + (item.entrySnapshot?.images ?? []))
                    BearyTombstonePropagation.notePurged(entryId: item.id, accountId: account, propagate: propagate)
                }
                completion(ok)
            }
        }
    }
}
