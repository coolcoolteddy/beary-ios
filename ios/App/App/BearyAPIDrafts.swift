import Foundation
import UIKit

// O-2 拆分：草稿与日记本同步（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    // MARK: - 草稿同步（2026-12-07，sync-additions item 1/5）

    /// 增量拉取草稿（含墓碑）：since=<毫秒> + 可选 since_id（同毫秒决胜）。
    /// 同步读不走 GET 缓存（forceRefresh），回包不缓存（cacheTTL nil）。
    func fetchDrafts(
        since: Int64,
        sinceId: String?,
        limit: Int,
        completion: @escaping (Result<BearyDraftSyncListResponse, APIError>) -> Void
    ) {
        var q: [String: String] = ["since": "\(since)", "limit": "\(limit)"]
        if let sid = sinceId, !sid.isEmpty { q["since_id"] = sid }
        request("/beary/api/drafts", query: q, cacheTTL: nil, forceRefresh: true, completion: completion)
    }

    /// upsert 一篇草稿（last-write-wins 在服务端按 updated_at 判定）。
    func upsertDraft(
        draftId: String,
        title: String?,
        content: String,
        payload: String,
        updatedAtMs: Int64,
        completion: @escaping (Result<BearyDraftSyncOkResponse, APIError>) -> Void
    ) {
        var body: [String: Any] = ["draft_id": draftId, "content": content, "payload": payload, "updated_at": updatedAtMs]
        if let title = title { body["title"] = title }
        request("/beary/api/drafts", method: "POST", jsonBody: body, completion: completion)
    }

    /// 删一篇草稿（服务端写墓碑，不硬删）。
    func deleteDraft(draftId: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = draftId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? draftId
        requestVoid("/beary/api/drafts/\(safe)", method: "DELETE", completion: completion)
    }

    // MARK: - 日记本同步（2026-12-07，sync-additions item 2/5）

    /// 增量拉取本定义与映射（含墓碑）：since=<毫秒> + 可选 since_id（同毫秒决胜，
    /// 只对映射翻页；本不翻页、上限 200 行）。
    /// 同步读不走 GET 缓存（forceRefresh），回包不缓存（cacheTTL nil）。
    func fetchBooks(
        since: Int64,
        sinceId: String?,
        limit: Int,
        completion: @escaping (Result<BearyBookSyncListResponse, APIError>) -> Void
    ) {
        var q: [String: String] = ["since": "\(since)", "limit": "\(limit)"]
        if let sid = sinceId, !sid.isEmpty { q["since_id"] = sid }
        request("/beary/api/books", query: q, cacheTTL: nil, forceRefresh: true, completion: completion)
    }

    /// upsert 一本（last-write-wins 在服务端按 updated_at 判定）。
    /// coverImageKey / coverColorHex 恒传（有值传值、无值传 null）：
    /// 服务端只在字段 present 时覆盖，null 即显式清除自定义封面。
    func upsertBook(
        bookId: String,
        name: String,
        coverTheme: String,
        coverImageKey: String? = nil,
        coverColorHex: String? = nil,
        coverFont: String? = nil,
        sortOrder: Int,
        updatedAtMs: Int64,
        completion: @escaping (Result<BearyBookSyncOkResponse, APIError>) -> Void
    ) {
        var body: [String: Any] = ["book_id": bookId, "name": name, "cover_theme": coverTheme, "sort_order": sortOrder, "updated_at": updatedAtMs]
        body["cover_image_key"] = coverImageKey ?? NSNull()
        body["cover_color_hex"] = coverColorHex ?? NSNull()
        // 封面字体：服务端尚无此列、未知字段被忽略（已核 worker 只读
        // 已知字段），先带上等服务端加列即通；本地与 iCloud 先行。
        body["cover_font"] = coverFont ?? NSNull()
        request("/beary/api/books", method: "POST", jsonBody: body, completion: completion)
    }

    /// 删一本（服务端写墓碑，并把该本的映射一并写墓碑，不硬删日记）。
    func deleteBook(bookId: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = bookId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? bookId
        requestVoid("/beary/api/books/\(safe)", method: "DELETE", completion: completion)
    }

    /// 指派/解绑一篇日记的本（bookId 为 nil = 解绑，写墓碑）。
    func assignBook(
        entryId: String,
        bookId: String?,
        updatedAtMs: Int64,
        completion: @escaping (Result<BearyBookSyncOkResponse, APIError>) -> Void
    ) {
        var body: [String: Any] = ["entry_id": entryId, "updated_at": updatedAtMs]
        body["book_id"] = bookId ?? NSNull()
        request("/beary/api/books/assign", method: "POST", jsonBody: body, completion: completion)
    }
}
