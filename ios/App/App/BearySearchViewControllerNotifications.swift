import UIKit

// O-2 拆分：屏蔽／举报通知处理（自 BearySearchViewController.swift 纯搬移，零行为变化）

extension BearySearchViewController {

    /// 审计 P2-20：拉黑作者——该作者全部日记行一并清掉，引用缓存同清。
    @objc func handleBlockedUserNotification(_ note: Notification) {
        guard let userId = note.object as? Int else { return }
        removeBlockedUserFromResults(userId: userId)
    }

    /// 拉黑清行共用路径（广播与点按守卫同走）：从上次渲染数据中摘掉该作者全部日记行并重渲染。
    func removeBlockedUserFromResults(userId: Int) {
        guard var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        var removedIds: [String] = []
        for e in data.mine ?? [] where e.authorId == userId {
            if let id = e.id { removedIds.append(id) }
        }
        data.mine?.removeAll { $0.authorId == userId }
        lastRenderedData = data
        for id in removedIds { BearyDiaryCardCell.quoteCache.removeValue(forKey: id) }
        renderResults(data: data, query: query)
    }

    /// 审计 P2-20：举报日记——「我的」组里该篇清掉，引用缓存同清。
    @objc func handleReportedEntryNotification(_ note: Notification) {
        guard let entryId = note.object as? String, !entryId.isEmpty, var data = lastRenderedData, let query = lastRenderedQuery, showingResults else { return }
        data.mine?.removeAll { $0.id == entryId }
        lastRenderedData = data
        BearyDiaryCardCell.quoteCache.removeValue(forKey: entryId)
        renderResults(data: data, query: query)
    }
}
