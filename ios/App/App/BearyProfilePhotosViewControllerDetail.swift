import UIKit

// O-2 拆分：详情返回锚点与定向同步（自 BearyProfilePhotosViewController.swift 纯搬移，零行为变化）

extension BearyProfilePhotosViewController {

    // MARK: - 详情返回锚点与定向同步（第三批第 7 项）

    /// 锚定实际查看的那一格。同篇同图重复时也保留原次序。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard let id = detailPhotoID, id.entryId == entryId, currentPhotoEntry(id) != nil,
              let index = presentation.pages.index(of: id),
              let path = indexPath(forFlatIndex: index) else { return nil }
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return nil }
        return frame.minY - collectionView.contentOffset.y
    }

    /// 详情关闭时把原图放回打开时的视口位置；原图已不在墙里
    /// （删图/翻私密滤掉）、或已在原位（±1pt）时不动。viewWillAppear
    /// 的重算 reload 先于本调用（详情 dismiss 时 appear 在先、onDismissed
    /// 在后），故此处读到的已是重算后的新位置。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat) {
        guard let id = detailPhotoID, id.entryId == entryId, currentPhotoEntry(id) != nil,
              let index = presentation.pages.index(of: id),
              let path = indexPath(forFlatIndex: index) else { return }
        collectionView.layoutIfNeeded()
        guard let frame = collectionView.layoutAttributesForItem(at: path)?.frame else { return }
        BearyScrollAnchor.restoreDetailReturn(in: collectionView, rowTop: frame.minY, viewportOffset: viewportOffset)
    }

    /// 详情内编辑/可见性变化按 id 定向同步：模型原地改字段后重算照片索引；
    /// 照片不变（只改文字）时不 reload；删图/换图/翻可见性才 reload，
    /// 滚动位置不动（回位由详情关闭的锚点恢复管）。
    func applyEditedEntry(_ entry: Entry) {
        guard photoSourceIsCurrent, let entryId = entry.id else { return }
        invalidatePhotoRequests()
        guard let index = diaryEntriesValue.firstIndex(where: { $0.id == entryId }) else { return }
        var patched = diaryEntriesValue[index]
        patched.title = entry.title
        patched.content = entry.content
        patched.images = entry.images
        patched.liveVideos = entry.liveVideos
        if let v = entry.faceLocked { patched.faceLocked = v }
        if let v = entry.archived { patched.archived = v }
        if let v = entry.tzName { patched.tzName = v }
        if let v = entry.createdAt { patched.createdAt = v }
        patched.weather = entry.weather
        patched.locationName = entry.locationName
        patched.locationDistrict = entry.locationDistrict
        patched.locationLatitude = entry.locationLatitude
        patched.locationLongitude = entry.locationLongitude
        patched.quoteId = entry.quoteId
        patched.quote = entry.quote
        if let v = entry.publishedAt { patched.publishedAt = v }
        if let v = entry.editDeadline { patched.editDeadline = v }
        if let v = entry.isPublic { patched.isPublic = v }
        if let v = entry.visibility { patched.visibility = v }
        diaryEntriesValue[index] = patched
        refreshPhotosFromDiaryEntriesIfChanged()
    }

    /// 详情内回应变化：网格只画缩略图，不显示这些数，只改
    /// 日记模型（灯箱“查看日记”用的 Entry 即新值），不重渲。
    func applyInteraction(entryId: String, emotes: [EmoteCount]?) {
        for index in diaryEntriesValue.indices where diaryEntriesValue[index].id == entryId {
            if let v = emotes { diaryEntriesValue[index].emotes = BearyEmoteOrder.merged(previous: diaryEntriesValue[index].emotes, server: v) }
        }
    }

    /// 详情内删帖：按 id 摘日记并重算照片索引，签名变了才 reload。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> PhotosDeleteRemoval {
        invalidatePhotoRequests()
        guard let index = diaryEntriesValue.firstIndex(where: { $0.id == entryId }) else {
            refreshPhotosFromDiaryEntriesIfChanged()
            return PhotosDeleteRemoval(index: nil)
        }
        diaryEntriesValue.removeAll { $0.id == entryId }
        refreshPhotosFromDiaryEntriesIfChanged()
        return PhotosDeleteRemoval(index: index)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回（已在时不动，防重复恢复），再重算照片索引。
    func restoreDeletedEntry(_ entry: Entry, removal: PhotosDeleteRemoval) {
        guard photoSourceIsCurrent, let entryId = entry.id, let index = removal.index,
              !diaryEntriesValue.contains(where: { $0.id == entryId }) else { return }
        diaryEntriesValue.insert(entry, at: min(index, diaryEntriesValue.count))
        refreshPhotosFromDiaryEntriesIfChanged()
    }
}
