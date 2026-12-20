// BearyTagStats.swift
// 标签统计：从本机日记的 Entry.tags 现算（多对多，不另建表），
// 一篇日记同一标签只计一次。标签列表页已删（整页零实例化），
// 本文件只留负一屏在用的 tagStats。

import UIKit

enum BearyTagStats {

    /// 标签统计：按篇数降序、同篇数按名字升序。合集页的标签行副标题共用。
    /// bookId 非 nil 时只算该本内日记（标签附属当前日记本，2026-12-13
    /// Li 定；同名标签在不同本互不影响）；nil 为全量（含未归本）。
    static func tagStats(accountId: Int, bookId: String? = nil) -> [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        let assignments = bookId == nil ? [:] : BearyDiaryBookStore.loadState(accountId: accountId).assignments
        for entry in BearyDiaryBookStore.visibleLocalEntries(accountId: accountId) where !entry.isSample {
            if let bookId = bookId {
                guard let entryId = entry.id, assignments[entryId] == bookId else { continue }
            }
            guard let tags = entry.tags else { continue }
            for tag in Set(tags) {
                counts[tag, default: 0] += 1
            }
        }
        return counts.map { (tag: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.tag < rhs.tag
            }
    }
}
