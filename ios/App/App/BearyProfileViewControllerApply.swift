import UIKit

// O-2 拆分：applyEditedEntry／删除恢复（自 BearyProfileViewController.swift 纯搬移，零行为变化）

extension BearyProfileViewController {


    /// 详情往返只传变化：编辑／可见性变化按 id 原地更新模块语料
    /// （照片溢出／模块语料两处模型同改；展示行只刷受影响的模块卡，
    /// 滚动位置不动；图片／可见性变了时照片墙基础重算；地图子页在
    /// 栈上时按 id 转发）。只读返回不调本方法。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id else { return }
        func patched(_ old: Entry) -> Entry {
            var copy = old
            copy.title = entry.title
            copy.content = entry.content
            copy.images = entry.images
            copy.liveVideos = entry.liveVideos
            if let v = entry.createdAt { copy.createdAt = v }
            if let v = entry.tzName { copy.tzName = v }
            copy.weather = entry.weather
            // 审计 7-5：标签全量拷贝（空数组 = 清掉标签，不是忽略；编辑器回传
            // updated.tags = selectedTags，清标签时即 []）。
            copy.tags = entry.tags
            copy.locationName = entry.locationName
            copy.locationDistrict = entry.locationDistrict
            copy.locationLatitude = entry.locationLatitude
            copy.locationLongitude = entry.locationLongitude
            copy.quoteId = entry.quoteId
            copy.quote = entry.quote
            if let v = entry.faceLocked { copy.faceLocked = v }
            copy.faceLockedAt = entry.faceLockedAt
            if let v = entry.archived { copy.archived = v }
            copy.archivedAt = entry.archivedAt
            if let v = entry.publishedAt { copy.publishedAt = v }
            if let v = entry.editDeadline { copy.editDeadline = v }
            if let v = entry.isPublic { copy.isPublic = v }
            if let v = entry.visibility { copy.visibility = v }
            return copy
        }
        let inCorpus = modulesCorpus.contains(where: { $0.id == entryId })
        if inCorpus {
            modulesCorpus = modulesCorpus.map { $0.id == entryId ? patched($0) : $0 }
            // 两源同步打补丁，防下一次并集把旧版盖回来。
            modulesServerCorpus = modulesServerCorpus.map { $0.id == entryId ? patched($0) : $0 }
            modulesLocalCorpus = modulesLocalCorpus.map { $0.id == entryId ? patched($0) : $0 }
        }
        // 子页转发（在栈上才有，pop 后弱引用已空）。
        mapSource.edited(entry)
        presentedPhotosVC?.applyEditedEntry(entry)
        guard isViewLoaded, inCorpus else { return }
        heatmapView.invalidateMoodTraceForCorpusMutation()
        renderModules()
    }

    /// 上锁/暗格变化扇入地图子页（2026-12-20 专家 S1 残留）：地图开着时
    /// 从详情上锁/移暗格，返回地图行面当场收起，不留标题摘录。
    func applyLockVaultToMap(_ entry: Entry) {
        mapSource.edited(entry)
    }

    /// 删帖同步清模型：删帖成功后立即从模块语料摘掉本篇，不只依赖随后重拉。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String, alreadyPersisted: Bool = false) -> ProfileDeleteRemoval {
        let modulesIndex = modulesCorpus.firstIndex(where: { $0.id == entryId })
        // Legacy migration calls after persistence. Never supersede a live attempt.
        let mapRemoval = alreadyPersisted ? nil : mapSource.remove(entryId)
        if alreadyPersisted { mapSource.invalidate() }
        let photosRemoval = presentedPhotosVC?.removeDeletedEntry(entryId: entryId)
        modulesCorpus.removeAll { $0.id == entryId }
        modulesServerCorpus.removeAll { $0.id == entryId }
        modulesLocalCorpus.removeAll { $0.id == entryId }
        guard isViewLoaded else {
            return ProfileDeleteRemoval(modulesIndex: modulesIndex, mapRemoval: mapRemoval, photosRemoval: photosRemoval)
        }
        if modulesIndex != nil { heatmapView.invalidateMoodTraceForCorpusMutation() }
        renderModules()
        return ProfileDeleteRemoval(modulesIndex: modulesIndex, mapRemoval: mapRemoval, photosRemoval: photosRemoval)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回语料（已在时不动，防重复恢复），
    /// 子页在栈上时同样按位插回，再重渲染模块。
    func restoreDeletedEntry(_ entry: Entry, removal: ProfileDeleteRemoval) {
        guard let entryId = entry.id else { return }
        if let idx = removal.modulesIndex, !modulesCorpus.contains(where: { $0.id == entryId }) {
            modulesCorpus.insert(entry, at: min(idx, modulesCorpus.count))
            if !modulesLocalCorpus.contains(where: { $0.id == entryId }) {
                modulesLocalCorpus.append(entry)
            }
        }
        if let ticket = removal.mapRemoval { mapSource.restore(entry, ticket: ticket) }
        if let photosRemoval = removal.photosRemoval {
            presentedPhotosVC?.restoreDeletedEntry(entry, removal: photosRemoval)
        }
        guard isViewLoaded else { return }
        renderModules()
    }


}
