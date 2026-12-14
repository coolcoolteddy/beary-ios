import UIKit

// ===== 回收站批量恢复/彻底删除（2026-12-13 批量多选）=====

extension BearyTrashViewController {

    func installTrashBatchSelect() {
        let controller = BearyBatchSelectController(host: self, config: .init(
            actions: [
                BearyBatchAction(key: "restore",
                                 title: NSLocalizedString("batch.restore", comment: ""),
                                 iconName: "icon_restore"),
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
                let items = self.trashItems.filter { ids.contains($0.id) }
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
        if items.contains(where: { $0.isVaulted || $0.isFaceLocked }) {
            BearyDiaryVaultGate.requestAccess(completion: completion)
        } else {
            completion(true)
        }
    }

    private func batchRestore(items: [TrashItem], done: @escaping (Bool) -> Void) {
        verifyVaultIfNeeded(items: items) { [weak self] granted in
            guard let self = self, granted else { done(false); return }
            self.runTrashSequential(items: items, step: { item, completion in
                self.restoreTrashItem(item, completion: completion)
            }) { [weak self] ok in
                guard let self = self else { done(false); return }
                if ok {
                    self.loadFirstPage()
                    // 回收站批量恢复后小组件快照同步（恢复篇重新计入统计／回访池）。
                    BearyWidgetSnapshotWriter.refresh()
                    BearyToast.show(in: self.view,
                                    message: String(format: NSLocalizedString("batch.restored_format", comment: ""),
                                                    items.count),
                                    actionTitle: NSLocalizedString("common.undo", comment: "")) { [weak self] in
                        guard let self = self else { return }
                        self.runTrashSequential(items: items, step: { item, completion in
                            self.deleteRestoredItem(item, completion: completion)
                        }) { [weak self] _ in self?.loadFirstPage(); BearyWidgetSnapshotWriter.refresh() }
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
        verifyVaultIfNeeded(items: items) { [weak self] granted in
            guard let self = self, granted else { done(false); return }
            let message = String(format: NSLocalizedString("batch.purge_confirm_format", comment: ""),
                                 items.count)
            BearyConfirmSheet.show(from: self,
                                   title: NSLocalizedString("batch.purge_title", comment: ""),
                                   message: message, actions: [
                BearyConfirmSheet.Action(title: NSLocalizedString("batch.purge", comment: ""),
                                         style: .destructive,
                                         handler: { [weak self] in
                    guard let self = self else { done(false); return }
                    self.runTrashSequential(items: items, step: { item, completion in
                        self.purgeTrashItem(item, completion: completion)
                    }) { [weak self] ok in
                        guard let self = self else { done(false); return }
                        if ok {
                            self.loadFirstPage()
                            BearyToast.show(in: self.view,
                                            message: String(format: NSLocalizedString("batch.purged_format", comment: ""),
                                                            items.count))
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

    private func runTrashSequential(items: [TrashItem],
                                    step: @escaping (TrashItem, @escaping (Bool) -> Void) -> Void,
                                    completion: @escaping (Bool) -> Void) {
        func next(_ index: Int) {
            if index >= items.count { completion(true); return }
            step(items[index]) { ok in
                if ok { next(index + 1) } else { completion(false) }
            }
        }
        next(0)
    }

    private func restoreTrashItem(_ item: TrashItem, completion: @escaping (Bool) -> Void) {
        let accountId = SessionManager.shared.currentUser?.id
        if item.isDeviceOnly || item.isLocalOrigin || accountId == nil {
            let account = accountId ?? SessionManager.localAccountId
            var entry = item.entrySnapshot ?? Self.entryFromTrashItem(item)
            entry.deviceOnly = item.isDeviceOnly ? true : nil
            if item.isLocalOrigin { entry.localOrigin = true }
            if item.isVaulted { entry.archived = 1 }
            if item.isFaceLocked { entry.faceLocked = 1 }
            entry.updatedAt = Date.nowMs
            let entryToSave = entry
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
                let ok = BearyEntrySyncStore.upsertEntry(accountId: account, entry: entryToSave)
                if ok { _ = BearyTrashSyncStore.removeItem(accountId: account, entryId: item.id) }
                DispatchQueue.main.async { completion(ok) }
            }
            return
        }
        BearyAPI.shared.restoreTrashDetail(id: item.id) { result in
            DispatchQueue.main.async {
                if case .success = result { completion(true) } else { completion(false) }
            }
        }
    }

    private func deleteRestoredItem(_ item: TrashItem, completion: @escaping (Bool) -> Void) {
        if item.isDeviceOnly || item.isLocalOrigin || SessionManager.shared.currentUser == nil {
            let account = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
                let removed = BearyEntrySyncStore.removeEntry(accountId: account, entryId: item.id)
                var entry = item.entrySnapshot ?? Self.entryFromTrashItem(item)
                entry.deviceOnly = item.isDeviceOnly ? true : nil
                if item.isLocalOrigin { entry.localOrigin = true }
                let trashed = BearyTrashSyncStore.prependDeleted(
                    accountId: account, entry: entry,
                    retentionDays: BearyPlusGate.trashRetentionDays(user: SessionManager.shared.currentUser),
                    createBucketIfMissing: true, forceLocalSnapshot: item.isDeviceOnly || item.isLocalOrigin)
                DispatchQueue.main.async { completion(removed && trashed) }
            }
            return
        }
        BearyAPI.shared.deleteEntry(id: item.id) { result in
            DispatchQueue.main.async {
                if case .success = result { completion(true) } else { completion(false) }
            }
        }
    }

    private func purgeTrashItem(_ item: TrashItem, completion: @escaping (Bool) -> Void) {
        let accountId = SessionManager.shared.currentUser?.id
        if item.isDeviceOnly || item.isLocalOrigin || accountId == nil {
            let account = accountId ?? SessionManager.localAccountId
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: account) {
                let ok = BearyTrashSyncStore.removeItem(accountId: account, entryId: item.id)
                DispatchQueue.main.async { completion(ok) }
            }
            return
        }
        BearyAPI.shared.purgeTrash(id: item.id) { result in
            DispatchQueue.main.async {
                if case .success = result { completion(true) } else { completion(false) }
            }
        }
    }
}
