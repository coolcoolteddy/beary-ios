import Foundation
import UIKit

// MCP key 自助管理（2026-12-09 Li 定，服务端已上线）：
// 给豆包等 MCP 客户端用的 API key——列表／新建／作废。
// 完整 key 只在新建回包里出现一次，调用方只拿去当页展示，不记日志、不落盘。

/// MCP key 列表回包（GET /mcp/api/keys）。
struct MCPKeyListResponse: BearyOKEnvelope {
    var ok: Bool?
    var keys: [MCPKeyItem]?
    var error: String?
    var message: String?
}

/// MCP key（一行）：id 为整数主键；created_at／last_used_at／revoked_at
/// 均为毫秒时间戳；revoked_at 非空即已作废。只含元数据（前缀／名字／
/// 时间／次数），完整 key 永不在此结构里（本地化批4支21 落盘缓存
/// 只存本结构，完整 key 永不落盘）。
struct MCPKeyItem: Codable {
    var id: Int?
    var keyPrefix: String?
    var name: String?
    var createdAt: Int64?
    var lastUsedAt: Int64?
    var callCount: Int?
    var revokedAt: Int64?
    /// 权限档（2026-12-15 MCP 完整化）：read=只读／write=读写；
    /// 存量 key 服务端默认 write，旧回包缺字段时 nil 按读写显示。
    var scope: String?
}

/// MCP key 新建回包（POST /mcp/api/keys）：完整 key 只在这里出现一次。
struct MCPKeyCreateResponse: BearyOKEnvelope {
    var ok: Bool?
    var id: Int?
    var key: String?
    var keyPrefix: String?
    var name: String?
    var createdAt: Int64?
    var scope: String?
    var error: String?
    var message: String?
}

/// MCP key 作废回包（POST /mcp/api/keys/revoke）：不存在的 id 也回 ok。
struct MCPKeyRevokeResponse: BearyOKEnvelope {
    var ok: Bool?
    var error: String?
    var message: String?
}

/// MCP key 元数据按账号缓存（本地化批4支21）：进页先画上次列表、
/// 后台刷新回填，离线也能看已有 key 元数据。只存 MCPKeyItem 元数据
/// （id／前缀／名字／时间／次数／作废态），完整 key 只在新建回包里
/// 出现一次、永不进本缓存。按账号分文件，切号不串；新建／作废成功
/// 后由调用方失效，下次进页以服务端为准重拉。
enum BearyMCPKeyMetadataCache {
    private static func fileURL(accountId: Int) -> URL? {
        BearyPaths.appSupport?
            .appendingPathComponent("beary_mcp_keys_\(accountId).json")
    }

    static func load(accountId: Int?) -> [MCPKeyItem]? {
        guard let accountId = accountId, let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let items = BearyStoreSchema.decodeArray(
                  MCPKeyItem.self, from: data, decoder: JSONDecoder())?.items else { return nil }
        // 已作废的不再显示（2026-12-17 Li 定）：存量缓存里的作废行读时滤掉。
        return items.filter { $0.revokedAt == nil }
    }

    static func save(items: [MCPKeyItem], accountId: Int?) {
        guard let accountId = accountId, let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(
                  items.filter { $0.revokedAt == nil }, encoder: JSONEncoder()) else { return }
        // Key changes retire a pending external ACK before touching the
        // cache; no existing row receipt can be captured during the write.
        if (try? Data(contentsOf: url)) == data { return }
        BearyPeoplePublicationFence.shared.withPublication {
            try? data.writeAtomically(to: url)
        }
    }

    static func invalidate(accountId: Int?) {
        guard let accountId = accountId, let url = fileURL(accountId: accountId) else { return }
        BearyPeoplePublicationFence.shared.withPublication {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

extension BearyAPI {

    /// MCP key 列表：GET /mcp/api/keys（需登录；按 created_at 倒序）。
    @discardableResult
    func mcpKeyList(completion: @escaping (Result<MCPKeyListResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return performOKEnvelope("/mcp/api/keys", method: "GET",
                                   fallback: NSLocalizedString("settings.security.mcp_list_failed", comment: ""),
                                   transform: { (api: BearyAPI, resp: MCPKeyListResponse) in
                                       var resp = resp
                                       // 已作废的不再列表显示（2026-12-17 Li 定）：服务端
                                       // 旧版仍回作废行时本机先滤，计数与缓存同口径。
                                       resp.keys = (resp.keys ?? []).filter { $0.revokedAt == nil }
                                       // 元数据落盘（完整 key 不在列表回包里，永不落盘）。
                                       BearyMCPKeyMetadataCache.save(items: resp.keys ?? [], accountId: api.authAccountId)
                                       return resp
                                   },
                                   completion: completion)
    }

    /// MCP key 新建：POST /mcp/api/keys {name, scope}（需登录；name 可空，
    /// 服务端默认“豆包”；scope=read 只读／write 读写，缺省只读，
    /// 读写须调用方显式传 write）。
    /// 完整 key 只在回包里出现一次，调用方只拿去当页展示，不记日志、不落盘。
    @discardableResult
    func mcpKeyCreate(name: String?, scope: String = "read", completion: @escaping (Result<MCPKeyCreateResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["scope": scope == "write" ? "write" : "read"]
        if let name = name, !name.isEmpty { body["name"] = name }
        return performOKEnvelope("/mcp/api/keys", method: "POST", jsonBody: body,
                                   fallback: NSLocalizedString("settings.security.mcp_create_failed", comment: ""),
                                   completion: completion)
    }

    /// MCP key 作废：POST /mcp/api/keys/revoke {id}（需登录；不存在的 id 也回 ok）。
    @discardableResult
    func mcpKeyRevoke(id: Int, completion: @escaping (Result<MCPKeyRevokeResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return performOKEnvelope("/mcp/api/keys/revoke", method: "POST", jsonBody: ["id": id],
                                   fallback: NSLocalizedString("settings.security.mcp_delete_failed", comment: ""),
                                   completion: completion)
    }
}

// MCP 收编中转队列（本地化批4支20，服务端 diff 未部署前接口 404，
// 调用方静默失败、不置退役标记）：
// GET /beary/api/mcp-inbox?limit=50 → {entries:[Entry]}（未消费队列，
// created_at DESC）；POST /beary/api/mcp-inbox/ack {ids:[...]} →
// 服务端立刻删该篇（Li 定：一台设备拉到确认即删，未 ACK 永不删）。
// 鉴权走登录会话（非 MCP key）。
// 2026-12-15 MCP 完整化：create 可带 date（补记日）／book_name
// （日记本名）／location_name（地点名，后者 Entry 已有字段直解）；
// date／book_name 不是 Entry 字段，单独解在 MCPInboxItem 上，
// 落本地时由 BearyMCPInboxSync 认（改 createdAt 到该日、按名找本
// 指派），不进 Entry 模型、不随同步载荷外发。

/// 收件箱一篇：Entry 本体 + MCP create 的附加指定（均可空）。
struct MCPInboxItem: Decodable {
    var entry: Entry
    /// 指定日期（yyyy-MM-dd，补记）；缺失用服务端 created_at。
    var date: String?
    /// 指定日记本名；本机无此名本时落未分类，不新建本。
    var bookName: String?
    /// 指定日记本 id（服务端若直给优先于名字）。
    var bookId: String?

    private enum CodingKeys: String, CodingKey {
        case date, bookName, bookId
    }

    init(entry: Entry) {
        self.entry = entry
        self.date = nil
        self.bookName = nil
        self.bookId = nil
    }

    init(from decoder: Decoder) throws {
        entry = try Entry(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        date = try container.decodeIfPresent(String.self, forKey: .date)
        bookName = try container.decodeIfPresent(String.self, forKey: .bookName)
        bookId = try container.decodeIfPresent(String.self, forKey: .bookId)
    }
}

private struct MCPInboxListResponse: Decodable {
    // Missing or null entries are an unknown inbox, never an empty proof.
    var entries: [MCPInboxItem]
}

extension BearyAPI {

    /// Supplied by the app at the point of use. No saved credential,
    /// shared-cookie fallback, cross-owner deduplication or cached first page.
    struct MCPRequestAuthorization {
        let epoch: Int
        let token: () -> String?
    }

    /// Recheck the original proof for every attempt, including the one
    /// network retry. Preserve the existing read policy and 401 handling.
    func mcpRead<T>(authorization: MCPRequestAuthorization,
                    retries: Int = BearyRetryPolicy.readMaxRetries,
                    send: @escaping (String, @escaping (Result<T, APIError>) -> Void) -> Void,
                    completion: @escaping (Result<T, APIError>) -> Void) {
        guard let token = authorization.token() else { completion(.failure(.cancelled)); return }
        send(token) { [weak self] result in
            guard let self, authorization.token() != nil else { completion(.failure(.cancelled)); return }
            if case .failure(.network) = result, retries > 0 {
                self.mcpRead(authorization: authorization, retries: retries - 1, send: send, completion: completion)
                return
            }
            if case .failure(.unauthorized) = result {
                self.mcpUnauthorized(authorization, completion: completion)
                return
            }
            completion(result)
        }
    }

    private func mcpUnauthorized<T>(_ authorization: MCPRequestAuthorization,
                                    completion: @escaping (Result<T, APIError>) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, authorization.epoch == self.authEpoch, authorization.token() != nil else {
                completion(.failure(.cancelled))
                return
            }
            self.onUnauthorized?()
            completion(.failure(.unauthorized))
        }
    }

    typealias MCPSubmission = (_ preparedToken: String, _ resume: () -> Void) -> Bool

    private func mcpPost(_ path: String, body: [String: Any], authorization: MCPRequestAuthorization,
                         submit: MCPSubmission? = nil,
                         completion: @escaping (Result<Void, APIError>) -> Void) {
        if BearyDevPreviewState.networkSimulation == .serverError {
            completion(.failure(.http(500, nil)))
            return
        }
        let slow = BearyDevPreviewState.networkSimulation == .slow
        guard let token = authorization.token() else { completion(.failure(.cancelled)); return }
        let admitStart: ((() -> Void) -> Bool)? = submit.map { submission in
            { resume in submission(token, resume) }
        }
        _ = performIsolated(path, method: "POST", jsonBody: body, token: token, admitStart: admitStart) { [weak self] data, status, error in
            guard let self else { return }
            let deliver = {
                guard authorization.token() != nil else { completion(.failure(.cancelled)); return }
                if let failure = self.mapStatus(status, data: data, error: error, suppressUnauthorized: true) {
                    if case .unauthorized = failure {
                        self.mcpUnauthorized(authorization, completion: completion)
                        return
                    }
                    completion(.failure(failure))
                } else {
                    completion(.success(Void()))
                }
            }
            if slow { DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: deliver) }
            else { deliver() }
        }
    }

    func mcpInboxList(limit: Int, authorization: MCPRequestAuthorization,
                      completion: @escaping (Result<[MCPInboxItem], APIError>) -> Void) {
        mcpRead(authorization: authorization, send: { token, reply in
            _ = self.requestWithToken("/beary/api/mcp-inbox", query: ["limit": "\(min(max(limit, 1), 50))"],
                                      token: token, completion: reply)
        }) { (result: Result<MCPInboxListResponse, APIError>) in
            completion(result.map { $0.entries })
        }
    }

    func mcpLegacyPage(before: Int?, beforeId: String?, authorization: MCPRequestAuthorization,
                       completion: @escaping (Result<EntryList, APIError>) -> Void) {
        mcpRead(authorization: authorization, send: { token, reply in
            self.fetchEntriesWithToken(token, scope: .timeline, limit: 50, before: before,
                                       beforeId: beforeId, completion: reply)
        }) { (result: Result<EntryList, APIError>) in
            completion(result.map { Self.localLockOverlay?($0) ?? $0 })
        }
    }

    func mcpInboxAck(ids: [String], authorization: MCPRequestAuthorization,
                      submit: MCPSubmission? = nil,
                      completion: @escaping (Result<Void, APIError>) -> Void) {
        // This destructive endpoint is never admitted by a token alone.
        guard let submit else { completion(.failure(.cancelled)); return }
        mcpPost("/beary/api/mcp-inbox/ack", body: ["ids": ids], authorization: authorization,
                submit: submit, completion: completion)
    }
}

// MCP 调用记录（2026-12-15 MCP 完整化）：GET /mcp/api/calls，
// 只回元数据（time/tool/status），不含正文与参数；设置页 MCP
// 页列最近记录。time 毫秒时间戳（服务端也可能给秒／ISO 串，
// 解码三态容错，展示层统一成 Date）。

struct MCPCallItem: Decodable {
    var time: Int64?
    var tool: String?
    var status: String?

    private enum CodingKeys: String, CodingKey {
        case time, tool, status, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        status = try container.decodeIfPresent(String.self, forKey: .status)
        if let ms = (try? container.decodeIfPresent(Int64.self, forKey: .time)) ?? nil {
            time = ms.normalizedMsFromSecondsIfNeeded
        } else if let text = (try? container.decodeIfPresent(String.self, forKey: .time)) ?? nil {
            time = Self.parseTime(text)
        } else if let ms = (try? container.decodeIfPresent(Int64.self, forKey: .createdAt)) ?? nil {
            time = ms.normalizedMsFromSecondsIfNeeded
        } else {
            time = nil
        }
    }

    private static func parseTime(_ text: String) -> Int64? {
        if let number = Int64(text) {
            return number.normalizedMsFromSecondsIfNeeded
        }
        guard let date = BearyFormatters.iso8601Date(from: text, fractionalSeconds: true) else {
            return nil
        }
        return Int64(date.timeIntervalSince1970 * 1000)
    }
}

private struct MCPCallListResponse: BearyOKEnvelope {
    var ok: Bool?
    var calls: [MCPCallItem]?
    var items: [MCPCallItem]?
    var error: String?
    var message: String?
}

extension BearyAPI {

    /// MCP 调用记录：GET /mcp/api/calls（需登录；最近在前）。
    @discardableResult
    func mcpCallList(completion: @escaping (Result<[MCPCallItem], APIError>) -> Void) -> URLSessionDataTask? {
        return performOKEnvelope("/mcp/api/calls", method: "GET",
                                   fallback: NSLocalizedString("settings.security.mcp_calls_failed", comment: ""),
                                   isSuccess: { (resp: MCPCallListResponse) in resp.ok == true || resp.calls != nil || resp.items != nil },
                                   transform: { (_: BearyAPI, resp: MCPCallListResponse) in resp.calls ?? resp.items ?? [] },
                                   completion: completion)
    }
}

// MCP 指令队列（2026-12-15 MCP 完整化，定版 plan-final）：
// AI 工具调用在服务端入队，App 登录会话原子 claim 一批
// （GET /beary/api/mcp-commands，租约 120s），本地执行后
// POST /beary/api/mcp-commands/result 回传结果。payload／result
// 形状随工具变，本层只透传原始 JSON 对象，解析与执行在
// BearyMCPCommandSync（App target）；服务端未部署时 404，
// 调用方静默失败、下轮重试。

extension BearyAPI {

    /// 原子 claim 一批待执行指令：回原始 JSON（{commands:[...]}）。
    func mcpCommandsClaim(authorization: MCPRequestAuthorization,
                          completion: @escaping (Result<[String: Any], APIError>) -> Void) {
        guard let token = authorization.token() else { completion(.failure(.cancelled)); return }
        _ = performIsolated("/beary/api/mcp-commands", method: "GET", token: token) { [weak self] data, status, error in
            guard let self, authorization.token() != nil else { completion(.failure(.cancelled)); return }
            if status == 401, error == nil {
                self.mcpUnauthorized(authorization, completion: completion)
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if (200...299).contains(status) {
                    completion(.success(object))
                } else {
                    completion(.failure(.http(status, self.errorSnippet(from: data))))
                }
                return
            }
            if !(200...299).contains(status) {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
                return
            }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }

    /// 回传一条指令结果：{id, command_id, status, ok, result, error}。
    /// id 与 command_id 同值双写，服务端认哪个都行；status=done／failed。
    func mcpCommandResult(id: String, status: String, result: [String: Any], authorization: MCPRequestAuthorization,
                          submit: MCPSubmission? = nil,
                          completion: @escaping (Result<Void, APIError>) -> Void) {
        let ok = status == "done"
        let idValue: Any = Int(id) ?? id
        var body: [String: Any] = [
            "id": idValue,
            "command_id": idValue,
            "status": status,
            "ok": ok,
            "result": result,
        ]
        if let error = result["error"] as? String {
            body["error"] = error
        }
        mcpPost("/beary/api/mcp-commands/result", body: body, authorization: authorization, submit: submit, completion: completion)
    }
}
