import Foundation
import UIKit

// O-2 拆分：置顶／归档／设置／评论／过去的自己／回收站操作（自 BearyAPI.swift 纯搬移，零行为变化）

extension BearyAPI {

    /// 置顶：POST /beary/api/entries/:id/pin（无 body）。最多 3 篇（2026-12-08
    /// Li 定上限）：已满时服务端回 pin_limit；App 端满 3 篇只弹 toast，不调本接口。
    func pinEntry(id: String, completion: @escaping (Result<PinResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/pin", method: "POST", completion: completion)
    }

    /// 取消置顶：POST /beary/api/entries/:id/unpin（无 body）。
    func unpinEntry(id: String, completion: @escaping (Result<PinResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/unpin", method: "POST", completion: completion)
    }

    /// 归档：POST /beary/api/entries/:id/archive（无 body）。
    func archiveEntry(id: String, completion: @escaping (Result<ArchiveResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/archive", method: "POST", completion: completion)
    }

    /// 取消归档：POST /beary/api/entries/:id/unarchive（无 body）。
    func unarchiveEntry(id: String, completion: @escaping (Result<ArchiveResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/entries/\(safe)/unarchive", method: "POST", completion: completion)
    }

    func fetchSettings(completion: @escaping (Result<UserSettingsResponse, APIError>) -> Void) {
        request("/api/account/settings", completion: completion)
    }

    func upsertSettings(_ entries: [BearySettingsSyncEntry], completion: @escaping (Result<UserSettingsResponse, APIError>) -> Void) {
        // 幂等 LWW upsert：同 key＋同值＋同时间戳重发结果一致，请求层重试 1 次安全。
        let body: [[String: Any]] = entries.map { ["key": $0.key, "value": $0.value, "updated_at": $0.updatedAtMs] }
        request("/api/account/settings", method: "POST", jsonBody: ["settings": body], maxRetries: BearyRetryPolicy.readMaxRetries, completion: completion)
    }

    func fetchDiaryNotes(entryId: String, completion: @escaping (Result<DiaryNotesResponse, APIError>) -> Void) {
        let safe = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        request("/beary/api/entries/\(safe)/notes", completion: completion)
    }

    /// 建评论：POST /beary/api/entries/:id/notes {content, image_key?}。
    /// imageKey 为单张配图的 R2 key（先走现行日记图片上传口径 POST /beary/api/images/upload
    /// 拿 key 再随创建提交）；无图时不发该字段，纯文字行为与原来一字相同。
    /// 纯图评论（content 为空串＋image_key 有值）须服务端放行，见详情页 sendComment。
    func createDiaryNote(entryId: String, content: String, imageKey: String? = nil, completion: @escaping (Result<DiaryNoteCreateResponse, APIError>) -> Void) {
        let safe = entryId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? entryId
        var jsonBody: [String: Any] = ["content": content]
        if let imageKey, !imageKey.isEmpty { jsonBody["image_key"] = imageKey }
        request("/beary/api/entries/\(safe)/notes", method: "POST", jsonBody: jsonBody, completion: completion)
    }

    func deleteDiaryNote(noteId: Int, completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/notes/\(noteId)", method: "DELETE", completion: completion)
    }






    // MARK: - 与过去的自己对话（后端契约；非 200 时调用方静默走本地存储）

    /// 列表：GET /beary/api/past-self/messages → {messages: [...]}。
    /// 服务端约束（后端施工时必做）：仅作者本人可读；绝不进广场、不发通知；
    /// 原篇删除/私密不改行本身，可见性由客户端 viewerVisibility 每渲染重算。
    func fetchPastSelfMessages(completion: @escaping (Result<PastSelfListResponse, APIError>) -> Void) {
        request("/beary/api/past-self/messages", payloadDecoder: Self.pastSelfDecoder, completion: completion)
    }

    /// 留话：POST /beary/api/past-self/messages {origin_entry_id, body, deliver_on, client_req?}
    /// → {ok, message}。服务端校验：原篇须为作者本人所有；同一链同一时间
    /// 只允许一条未送达留话。client_req（#37 完整修复）：创建本地行时生成
    /// 的稳定 UUID，创建与重试都带同一个；服务端按（作者，client_req）幂等
    /// 重放已存在的那行，不再报业务码，列表回包也带回它。
    func createPastSelfMessage(originEntryId: String, body: String, deliverOn: String, clientRequestId: String? = nil, completion: @escaping (Result<PastSelfCreateResponse, APIError>) -> Void) {
        var jsonBody: [String: Any] = ["origin_entry_id": originEntryId, "body": body, "deliver_on": deliverOn]
        if let clientRequestId, !clientRequestId.isEmpty { jsonBody["client_req"] = clientRequestId }
        request("/beary/api/past-self/messages", method: "POST", jsonBody: jsonBody, payloadDecoder: Self.pastSelfDecoder, completion: completion)
    }

    /// 撤回：POST /beary/api/past-self/messages/:id/revoke → {ok}。
    /// 服务端校验：仅作者、仅未送达行可撤回；已送达行撤回返回业务码。
    func revokePastSelfMessage(id: String, completion: @escaping (Result<PastSelfOkResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/past-self/messages/\(safe)/revoke", method: "POST", payloadDecoder: Self.pastSelfDecoder, completion: completion)
    }

    /// 行为事件：POST /beary/api/events {event_type, target_id?, duration_ms?}。
    /// 仅 app_open / dwell 由客户端上报（阅读、翻转、搜索计数由后端记）。
    /// 上报失败不得阻塞流程、不得弹 toast：调用方忽略失败；suppressUnauthorized 避免
    /// 游客态 401 触发全局 onUnauthorized（游客事件服务端记 user_id NULL）。
    func sendEvent(eventType: String, targetId: String? = nil, durationMs: Int? = nil, completion: ((Result<Void, APIError>) -> Void)? = nil) {
        var body: [String: Any] = ["event_type": eventType]
        if let targetId = targetId { body["target_id"] = targetId }
        if let durationMs = durationMs { body["duration_ms"] = durationMs }
        requestVoid("/beary/api/events", method: "POST", jsonBody: body, suppressUnauthorized: true) { result in
            completion?(result)
        }
    }

    /// 回收站恢复（带原可见性回包）：POST /beary/api/trash/:id/restore。
    func restoreTrashDetail(id: String, completion: @escaping (Result<RestoreResponse, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        request("/beary/api/trash/\(safe)/restore", method: "POST", completion: completion)
    }

    // MARK: - 日记删除与回收站

    /// 删帖：DELETE /beary/api/entries/:id（iCity：公开/私密均可删进回收站，仅作者可删）。
    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        requestVoid("/beary/api/entries/\(safe)", method: "DELETE", completion: completion)
    }

    /// 回收站分页：GET /beary/api/trash?limit=50&before&before_id（deleted_at DESC, id DESC）。
    /// before 传上一页末条的 deleted_at（毫秒，字符串形式）；beforeId 传其 id；
    /// 首页两者皆传 nil。服务端 30 天保留，过期自动彻底删除。
    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        var q: [String: String] = ["limit": "50"]
        if let before = before, !before.isEmpty { q["before"] = before }
        if let beforeId = beforeId, !beforeId.isEmpty { q["before_id"] = beforeId }
        // 服务端 trash 行不带暗格／上锁遮罩标记：回包先叠本地桶标记
        // 再交调用方，否则网络首拉／静默刷新把遮罩洗掉、内容裸奔。
        request("/beary/api/trash", query: q) { (result: Result<TrashPage, APIError>) in
            completion(result.map { page in
                guard let accountId = self.authAccountId,
                      let local = BearyTrashSyncStore.loadAll(accountId: accountId) else { return page }
                var localById: [String: TrashItem] = [:]
                for item in local { localById[item.id] = item }
                var copy = page
                copy.items = page.items.map { item in
                    guard let stored = localById[item.id], stored.isVaulted || stored.isFaceLocked else { return item }
                    var merged = item
                    if stored.isVaulted { merged.isVaulted = true }
                    if stored.isFaceLocked { merged.isFaceLocked = true }
                    return merged
                }
                return copy
            })
        }
    }

    /// 彻底删除：DELETE /beary/api/trash/:id（不可恢复；过期或已变化返回 409）。
    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        let safe = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        requestVoid("/beary/api/trash/\(safe)", method: "DELETE", completion: completion)
    }
}
