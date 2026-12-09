import UIKit

// O-2 拆分：详情回跳锚点＋编辑／互动／删除同步（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 详情打开时记下该篇行相对视口的位置（行顶相对可见区顶）；该篇
    /// 不在当前结果里时返回 nil（关闭时不恢复）。与广场/时间线同口径，
    /// 只是本页行是 UIStackView 里的按钮、不是 tableView 行。
    func detailReturnAnchor(for entryId: String) -> CGFloat? {
        guard showingResults, let row = entryRowById[entryId] else { return nil }
        scrollView.layoutIfNeeded()
        let frame = row.convert(row.bounds, to: scrollView)
        return frame.minY - scrollView.contentOffset.y
    }

    /// 详情关闭时把该篇行放回打开时的视口位置；关键词变了、该篇已不在
    /// 结果里、或已在原位（±1pt）时不动。
    func restoreDetailReturnAnchor(entryId: String, viewportOffset: CGFloat, query: String?) {
        guard let query = query, query == lastRenderedQuery, showingResults,
              let row = entryRowById[entryId] else { return }
        scrollView.layoutIfNeeded()
        let frame = row.convert(row.bounds, to: scrollView)
        BearyScrollAnchor.restoreDetailReturn(in: scrollView, rowTop: frame.minY, viewportOffset: viewportOffset)
    }

    /// 详情内编辑按 id 定向同步本页：模型原地改字段；同关键词重渲走
    /// syncResultRowsReuse（未变行原地保留、不动滚动位置）；本篇
    /// 不在结果里时不动。
    func applyEditedEntry(_ entry: Entry) {
        guard let entryId = entry.id, showingResults,
              var data = lastRenderedData, let query = lastRenderedQuery else { return }
        var found = false
        if var mine = data.mine {
            for index in mine.indices where mine[index].id == entryId {
                patchSearchEntryFields(&mine[index], from: entry)
                found = true
            }
            data.mine = mine
        }
        guard found else { return }
        // 本地优先：搜索结果只有自己的日记；可见性翻转不换组，
        // 本篇仍属「我的」组（只在已有本篇时才动，不把没搜到的篇插进结果）。
        if let current = data.mine?.first(where: { $0.id == entryId }) {
            let isMine = current.authorId != nil && current.authorId == SessionManager.shared.currentUser?.id
            if isMine {
                data.mine = insertSearchEntrySorted(current, into: data.mine ?? [])
            } else {
                data.mine?.removeAll { $0.id == entryId }
            }
        }
        lastRenderedData = data
        renderResults(data: data, query: query)
    }

    /// 详情内点赞/回应变化：行上不显示这些数，只改模型（点行进
    /// 详情用的卡片数据即新值），不重渲、不重播入场。
    func applyInteraction(entryId: String, likeCount: Int?, likedByMe: Bool?, emotes: [EmoteCount]?) {
        guard var data = lastRenderedData else { return }
        var updated = false
        func patch(_ target: inout Entry) {
            if let v = likeCount { target.likeCount = v }
            if let v = likedByMe { target.likedByMe = v }
            if let v = emotes { target.emotes = BearyEmoteOrder.merged(previous: target.emotes, server: v) }
            updated = true
        }
        if var mine = data.mine {
            for index in mine.indices where mine[index].id == entryId { patch(&mine[index]) }
            data.mine = mine
        }
        guard updated else { return }
        lastRenderedData = data
    }

    /// 详情内删帖：按 id 摘行（引用缓存同清），空了走无结果态。
    /// 乐观删除（本批 ①）：返回摘行前的原位供失败回滚；调用方忽略返回值时行为不变。
    @discardableResult
    func removeDeletedEntry(entryId: String) -> SearchDeleteRemoval {
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return SearchDeleteRemoval(mineIndex: nil) }
        let mineIndex = data.mine?.firstIndex(where: { $0.id == entryId })
        data.mine?.removeAll { $0.id == entryId }
        lastRenderedData = data
        BearyDiaryCardCell.quoteCache.removeValue(forKey: entryId)
        renderResults(data: data, query: query)
        return SearchDeleteRemoval(mineIndex: mineIndex)
    }

    /// 乐观删除失败回滚（本批 ①）：按原位插回「我的」组（已在时不动，防重复恢复），
    /// 再重渲染；搜索已清掉时不再复活旧结果（与 remove 的守卫同口径）。
    func restoreDeletedEntry(_ entry: Entry, removal: SearchDeleteRemoval) {
        guard let entryId = entry.id else { return }
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        if let idx = removal.mineIndex,
           !(data.mine?.contains(where: { $0.id == entryId }) ?? false),
           var mine = data.mine {
            mine.insert(entry, at: min(idx, mine.count))
            data.mine = mine
        }
        lastRenderedData = data
        renderResults(data: data, query: query)
    }

    /// 编辑回传字段（个人页 patched 同款：行上显示标题/正文/首图/
    /// 可见性 pill，缺一不可；editDeadline/isPublic 只在新值非空时覆盖）。
    func patchSearchEntryFields(_ target: inout Entry, from updated: Entry) {
        target.title = updated.title
        target.content = updated.content
        target.images = updated.images
        target.weather = updated.weather
        target.locationName = updated.locationName
        target.locationDistrict = updated.locationDistrict
        target.locationLatitude = updated.locationLatitude
        target.locationLongitude = updated.locationLongitude
        target.quoteId = updated.quoteId
        target.quote = updated.quote
        if let v = updated.publishedAt { target.publishedAt = v }
        if let v = updated.editDeadline { target.editDeadline = v }
        if let v = updated.isPublic { target.isPublic = v }
        if let v = updated.visibility { target.visibility = v }
    }

    /// 按 createdAt 倒序插回一组（换组时用）；已在组里时不动。
    func insertSearchEntrySorted(_ entry: Entry, into list: [Entry]) -> [Entry] {
        guard let entryId = entry.id, !list.contains(where: { $0.id == entryId }) else { return list }
        var result = list
        let created = entry.createdAt ?? 0
        let index = result.firstIndex(where: { ($0.createdAt ?? 0) < created }) ?? result.endIndex
        result.insert(entry, at: index)
        return result
    }
}
