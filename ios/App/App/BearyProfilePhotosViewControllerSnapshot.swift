import UIKit

// O-2 拆分：快照与状态文案（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    /// r17-C6：照片索引签名（日记 ID＋图片 key 顺序）——返回时比对，
    /// 任一增删换图即变，触发重建。
    func photosSignature(_ photos: [BearyProfilePhotoItem]) -> String {
        photos.map { "\($0.entry.id ?? "")|\($0.imageKey)" }.joined(separator: ";")
    }

    /// r26-#2：按已拉日记范围核对快照——续拉／重滤重建只认已拉到的
    /// 日记，快照里游标尚未覆盖的照片保留在末尾；游标到达其范围后
    /// 按日记 ID 替换或移除（已拉到该篇即以新索引为准）；翻到底仍
    /// 未出现即已删／不可见，丢弃。空态只在翻到底且无保留照片时才显。
    func mergeUncoveredCachedPhotos(_ freshPhotos: [BearyProfilePhotoItem], fetchedEntries: [Entry], hasMore: Bool) -> [BearyProfilePhotoItem] {
        guard !pendingCachedPhotos.isEmpty else { return freshPhotos }
        let fetchedIds = Set(fetchedEntries.compactMap { $0.id })
        let tail = fetchedEntries.last
        var kept: [BearyProfilePhotoItem] = []
        for photo in pendingCachedPhotos {
            guard let entryId = photo.entry.id, !entryId.isEmpty else { continue }
            // 已拉到该篇：新索引为准，快照旧照丢弃（删图／换图生效）。
            if fetchedIds.contains(entryId) { continue }
            // 翻到底：游标之后已无日记，未出现即已删／不可见，丢弃。
            if !hasMore { continue }
            if let tail, let tailCreated = tail.createdAt, let tailId = tail.id {
                let created = photo.entry.createdAt ?? 0
                // 比已拉最旧一篇更旧：游标尚未覆盖，保留到后续页再核对；
                // 在已拉范围内却没出现：已删／不可见，丢弃。
                if created < tailCreated || (created == tailCreated && entryId < tailId) {
                    kept.append(photo)
                }
                continue
            }
            // 无尾游标（尚未拉到任何日记）：无法核对，全部保留。
            kept.append(photo)
        }
        pendingCachedPhotos = kept
        guard !kept.isEmpty else { return freshPhotos }
        // 保留的快照照片一律比已拉范围更旧，接在新索引末尾。
        let freshKeys = Set(freshPhotos.map { $0.imageKey })
        return freshPhotos + kept.filter { !freshKeys.contains($0.imageKey) }
    }

    /// r17-C6：快照态提示行——缓存+刷新失败显“显示的是上次的数据”，
    /// 其余塌掉不占位。
    /// r26-#4：本行改为覆盖层（见 viewDidLoad），高度 0↔20 不再顶动网格；
    /// 翻页失败不再经本行提示，尾部重试节＋toast 已承载（见失败分支）。
    func updatePhotosStatusLabel() {
        let text: String?
        if photosFromCache, photosRefreshFailed {
            text = NSLocalizedString("common.showing_previous_content", comment: "")
        } else {
            text = nil
        }
        if let text = text {
            photosStatusLabel.text = text
            photosStatusHeightConstraint?.constant = 20
        } else {
            photosStatusLabel.text = nil
            photosStatusHeightConstraint?.constant = 0
        }
    }

    /// r17-C6：首屏照片索引落盘——日记 ID＋图片 key＋顺序（上限 60 张），
    /// 索引指向的日记一并存（只为灯箱“查看日记”解析 Entry）；缩略图
    /// 本身不落盘，走现有 BearyImageLoader 图片缓存。只缓存本人页。
    func savePhotosSnapshotIfNeeded() {
        guard ownProfileValue, let accountId = SessionManager.shared.currentUser?.id,
              let authorId = authorIdValue, !photosValue.isEmpty else { return }
        let capped = Array(photosValue.prefix(BearyProfilePhotosCache.snapshotPhotoLimit))
        let items = capped.compactMap { photo -> BearyProfilePhotosCache.PhotoIndexItem? in
            guard let entryId = photo.entry.id, !entryId.isEmpty else { return nil }
            return BearyProfilePhotosCache.PhotoIndexItem(entryId: entryId, imageKey: photo.imageKey)
        }
        guard !items.isEmpty else { return }
        var seenIds = Set<String>()
        var entries: [Entry] = []
        for photo in capped {
            guard let entryId = photo.entry.id, !entryId.isEmpty, !seenIds.contains(entryId) else { continue }
            seenIds.insert(entryId)
            entries.append(photo.entry)
        }
        BearyProfilePhotosCache.save(
            accountId: accountId,
            sessionGeneration: SessionManager.shared.currentSessionGeneration,
            authorId: authorId,
            items: items,
            entries: entries,
            hasMore: photosHasMore
        )
    }

    /// r17-C6：首屏无照片时先恢复上次已确认的照片列表——只有新回包尚未
    /// 确认时才贴快照；新回包一到即以新索引为准，旧快照不再贴。
    func restoreCachedPhotosIfNeeded() {
        guard ownProfileValue, photosValue.isEmpty, !photosFreshConfirmed,
              let accountId = SessionManager.shared.currentUser?.id,
              let authorId = authorIdValue else { return }
        // r13-#1：发起时捕获账号 id、会话代次、照片代次——切号落在读盘
        // 窗口内时，旧身份的合法快照不得贴到新身份页面；完成闭包里
        // 三项全部复核通过才允许更新（与首拉／续拉的代次守卫同款口径）。
        let sessionGeneration = SessionManager.shared.currentSessionGeneration
        let generation = photosGeneration
        BearyProfilePhotosCache.load(accountId: accountId, sessionGeneration: sessionGeneration, authorId: authorId) { [weak self] snap in
            guard let self = self, let snap = snap, !self.photosFreshConfirmed, self.photosValue.isEmpty,
                  SessionManager.shared.currentUser?.id == accountId,
                  SessionManager.shared.currentSessionGeneration == sessionGeneration,
                  generation == self.photosGeneration else { return }
            var entriesById: [String: Entry] = [:]
            for entry in snap.entries {
                if let entryId = entry.id, !entryId.isEmpty { entriesById[entryId] = entry }
            }
            var restored: [BearyProfilePhotoItem] = []
            for item in snap.items {
                if let entry = entriesById[item.entryId] {
                    restored.append(BearyProfilePhotoItem(entry: entry, imageKey: item.imageKey))
                }
            }
            guard !restored.isEmpty else { return }
            self.photosValue = restored
            // r26-#2：恢复的快照照片进待确认集，续拉核对游标范围后再
            // 逐张替换或移除，不在首个无图续页回包时整批丢掉。
            self.pendingCachedPhotos = restored
            self.photosFromCache = true
            // exp2-#7：快照恢复同时回填续拉游标——快照存的 hasMore 与 entries
            // 此前只用来拼照片：diaryEntriesValue 仍空、photosHasMore 仍是进页
            // 旧值，续拉在取尾游标处取不到就把 hasMore 置 false 静默返回，
            // 第 61 张起再也拉不到。本处把 snap.entries 按 id 去重并进
            // diaryEntriesValue（按 createdAt／id 倒序，与续拉游标同口径），
            // photosHasMore 任一来源为真即有更多页（快照的“已翻到尾”只在
            // 未确认新回包时可信，已确认翻到尾时本恢复根本不跑，见上守门）；
            // 滚到底即可继续拉下一页，断网时走已有失败态（toast＋重试节＋
            // “显示的是上次的数据”）。新回包一到仍整批覆盖（见首拉成功分支）。
            self.photosHasMore = snap.hasMore || self.photosHasMore
            var seenEntryIds = Set(self.diaryEntriesValue.compactMap { $0.id })
            var mergedEntries = self.diaryEntriesValue
            for entry in snap.entries {
                guard let entryId = entry.id, !entryId.isEmpty, !seenEntryIds.contains(entryId) else { continue }
                seenEntryIds.insert(entryId)
                mergedEntries.append(entry)
            }
            mergedEntries.sort {
                let leftCreated = $0.createdAt ?? 0
                let rightCreated = $1.createdAt ?? 0
                if leftCreated != rightCreated { return leftCreated > rightCreated }
                return ($0.id ?? "") > ($1.id ?? "")
            }
            self.diaryEntriesValue = mergedEntries
            self.collectionView.reloadData()
            self.updateTitleAndEmpty()
        }
    }
}
