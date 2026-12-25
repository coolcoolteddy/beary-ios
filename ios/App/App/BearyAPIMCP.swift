import Foundation
import CryptoKit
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
    struct Owner: Equatable {
        let accountId: Int
        let session: Int
        let epoch: Int
    }
    struct Ticket: Equatable {
        let owner: Owner
        let credentialDigest: Data
        var accountId: Int { owner.accountId }
        let id = UUID()
    }
    private struct Admission {
        var list: Ticket?
        var mutation: Ticket?
        var mutationInvalidated = false
    }
    private static let lock = NSLock()
    private static var admissions: [Int: Admission] = [:]
    private static var denied: Set<Int> = []
    // Disk metadata remains an offline display hint only. After restart or
    // a new auth generation, no old row is a live execution permission.
    // This is process memory only, never a persisted cache row or log value.
    private struct Confirmed { let owner: Owner; let credentialDigest: Data; let hasActive: Bool }
    private static var confirmed: [Int: Confirmed] = [:]
    private static var confirmationHints: Set<Int> = []

    static func validatedKeys(_ rows: [MCPKeyItem]) -> [MCPKeyItem]? {
        let ids = rows.compactMap { $0.id }
        guard ids.count == rows.count, ids.allSatisfy({ $0 > 0 }), Set(ids).count == ids.count else { return nil }
        return rows.filter { $0.revokedAt == nil }
    }

    /// One-way comparison only. The credential is never exposed to the
    /// cache writer, persisted, or logged by this authority.
    static func digestCredential(_ credential: String) -> Data {
        Data(SHA256.hash(data: Data(credential.utf8)))
    }

    /// Multiple matching cookies are ambiguous even if their values match
    /// or one is stale. Only one nonempty, unexpired candidate proves identity.
    static func uniqueCredentialDigest(_ candidates: [(value: String, expiresAt: Date?)], now: Date = Date()) -> Data? {
        guard candidates.count == 1, let candidate = candidates.first,
              !candidate.value.isEmpty, candidate.value.nonBlank == candidate.value,
              candidate.expiresAt.map({ $0 > now }) ?? true else { return nil }
        return digestCredential(candidate.value)
    }

    static func confirmedHasActive(owner: Owner, credentialDigest: Data) -> Bool? {
        lock.withLock {
            guard admissions[owner.accountId]?.mutation == nil,
                  let value = confirmed[owner.accountId], value.owner == owner,
                  value.credentialDigest == credentialDigest else { return nil }
            return value.hasActive
        }
    }

    static func shouldConfirm(owner: Owner, credentialDigest: Data) -> Bool {
        lock.withLock {
            guard admissions[owner.accountId]?.mutation == nil else { return false }
            if let value = confirmed[owner.accountId], value.owner == owner, value.credentialDigest == credentialDigest { return false }
            return confirmationHints.contains(owner.accountId) || loadLocked(accountId: owner.accountId)?.isEmpty == false
        }
    }

    private static func fileURL(accountId: Int) -> URL? {
        BearyPaths.appSupport?.appendingPathComponent("beary_mcp_keys_\(accountId).json")
    }

    private static func loadLocked(accountId: Int) -> [MCPKeyItem]? {
        guard !denied.contains(accountId), let url = fileURL(accountId: accountId),
              let data = FileManager.default.contents(atPath: url.path),
              let items = BearyStoreSchema.decodeArrayForCompleteExport(MCPKeyItem.self, from: data, decoder: JSONDecoder()) else { return nil }
        return validatedKeys(items)
    }

    static func load(accountId: Int?) -> [MCPKeyItem]? {
        guard let accountId else { return nil }
        return lock.withLock { loadLocked(accountId: accountId) }
    }

    private static func denyLocked(accountId: Int) {
        denied.insert(accountId)
        if let url = fileURL(accountId: accountId) { try? FileManager.default.removeItem(at: url) }
    }

    private static func saveLocked(items: [MCPKeyItem], accountId: Int) -> Bool {
        guard let url = fileURL(accountId: accountId), BearyStoreSchema.mayWrite(to: url),
              let rows = validatedKeys(items), let data = BearyStoreSchema.encodeArray(rows, encoder: JSONEncoder()) else {
            denied.insert(accountId); return false
        }
        do {
            try data.writeAtomically(to: url)
            guard FileManager.default.contents(atPath: url.path) == data else { denied.insert(accountId); return false }
            denied.remove(accountId)
            return true
        } catch { denied.insert(accountId); return false }
    }

    static func beginList(owner: Owner, credentialDigest: Data, replace: Bool = true) -> Ticket? {
        lock.withLock {
            let accountId = owner.accountId
            // No list (including a new generation of this account) may
            // overtake an already submitted mutation before its terminal callback.
            guard admissions[accountId]?.mutation == nil else { return nil }
            if !replace, let existing = admissions[accountId]?.list,
               existing.owner == owner, existing.credentialDigest == credentialDigest { return nil }
            let ticket = Ticket(owner: owner, credentialDigest: credentialDigest)
            if confirmed[accountId]?.hasActive == true || loadLocked(accountId: accountId)?.isEmpty == false {
                confirmationHints.insert(accountId)
            }
            confirmed[accountId] = nil
            admissions[accountId] = Admission(list: ticket, mutation: nil)
            return ticket
        }
    }

    static func publishList(_ items: [MCPKeyItem], ticket: Ticket, mayCommit: () -> Bool) -> Bool {
        lock.withLock {
            guard admissions[ticket.accountId]?.list == ticket, admissions[ticket.accountId]?.mutation == nil else { return false }
            admissions[ticket.accountId] = nil
            guard mayCommit(), let rows = validatedKeys(items) else {
                confirmed[ticket.accountId] = nil
                return false
            }
            if !rows.isEmpty { confirmationHints.insert(ticket.accountId) }
            guard mayCommit(), saveLocked(items: rows, accountId: ticket.accountId), mayCommit() else {
                confirmed[ticket.accountId] = nil
                return false
            }
            confirmed[ticket.accountId] = Confirmed(owner: ticket.owner, credentialDigest: ticket.credentialDigest, hasActive: !rows.isEmpty)
            confirmationHints.remove(ticket.accountId)
            return true
        }
    }

    static func beginMutation(owner: Owner, credentialDigest: Data) -> Ticket? {
        lock.withLock {
            let accountId = owner.accountId
            // Mutations serialize by physical account, not UI/login generation.
            guard admissions[accountId]?.mutation == nil else { return nil }
            let ticket = Ticket(owner: owner, credentialDigest: credentialDigest)
            // A mutation attempt suspends execution authority, independently
            // of the last-known offline rows or the eventual write receipt.
            confirmed[accountId] = nil
            confirmationHints.insert(accountId)
            admissions[accountId] = Admission(list: nil, mutation: ticket)
            return ticket
        }
    }

    static func mutationIsCurrent(_ ticket: Ticket) -> Bool {
        lock.withLock {
            admissions[ticket.accountId]?.mutation == ticket
                && admissions[ticket.accountId]?.mutationInvalidated == false
        }
    }

    static func finishMutation(_ ticket: Ticket, mayCommit: () -> Bool, transform: ([MCPKeyItem]?) -> [MCPKeyItem]?) -> Bool {
        lock.withLock {
            guard admissions[ticket.accountId]?.mutation == ticket,
                  admissions[ticket.accountId]?.mutationInvalidated == false else { return false }
            admissions[ticket.accountId] = nil
            confirmed[ticket.accountId] = nil
            confirmationHints.insert(ticket.accountId)
            // Recheck the captured current credential inside the cache lock;
            // on a stale terminal callback release only, never write/delete.
            guard mayCommit() else { return false }
            guard let items = transform(loadLocked(accountId: ticket.accountId)) else {
                guard mayCommit() else { return false }
                // Unknown list is not an empty list. Deny the stale cache until
                // a successful refresh; do not infer a remote key was revoked.
                // This is only cached metadata, not a server key. Best-effort
                // remove stale cache; a removal failure stays denied in memory.
                if let url = fileURL(accountId: ticket.accountId), BearyStoreSchema.mayWrite(to: url) {
                    denyLocked(accountId: ticket.accountId)
                } else { denied.insert(ticket.accountId) }
                return false
            }
            return mayCommit() && saveLocked(items: items, accountId: ticket.accountId) && mayCommit()
        }
    }

    /// A terminal stale request releases only its matching reservation.
    /// It must not modify another login's metadata, but the account requires
    /// a new server confirmation before any execution can resume.
    static func retireMutation(_ ticket: Ticket) {
        lock.withLock {
            guard admissions[ticket.accountId]?.mutation == ticket else { return }
            admissions[ticket.accountId] = nil
            confirmed[ticket.accountId] = nil
            confirmationHints.insert(ticket.accountId)
        }
    }

    static func abort(_ ticket: Ticket) {
        lock.withLock {
            if admissions[ticket.accountId]?.mutation == ticket {
                admissions[ticket.accountId] = nil
                confirmed[ticket.accountId] = nil
                confirmationHints.insert(ticket.accountId)
            } else if admissions[ticket.accountId]?.list == ticket {
                admissions[ticket.accountId] = nil
            }
        }
    }

    static func invalidate(accountId: Int?) {
        guard let accountId else { return }
        lock.withLock {
            if let mutation = admissions[accountId]?.mutation {
                // Do not unlock an actual outstanding request just because
                // its local owner was invalidated. Its terminal completion
                // releases this reservation without writing new metadata.
                admissions[accountId] = Admission(list: nil, mutation: mutation, mutationInvalidated: true)
            } else { admissions[accountId] = nil }
            confirmed[accountId] = nil
            confirmationHints.remove(accountId)
            denyLocked(accountId: accountId)
        }
    }

}

extension BearyAPI {
    // Management endpoints are isolated to the credential captured by their
    // UI owner. No transform may read authAccountId or write a cache.
    @discardableResult
    private func mcpManagementEnvelope<T: BearyOKEnvelope>(_ path: String, method: String = "GET",
           jsonBody: [String: Any]? = nil, token: String, fallback: String,
           isSuccess: ((T) -> Bool)? = nil, completion: @escaping (Result<T, APIError>) -> Void) -> URLSessionDataTask? {
        // Match the existing management envelope's message-first display,
        // while retaining the real status for the one-time verified 403 retry.
        // Share the already-reviewed no-cache/cookie-isolated proof session.
        performIsolated(path, method: method, jsonBody: jsonBody, token: token, retirementProof: true) { [weak self] data, status, error in
            guard let self else { return }
            if let error = error as NSError?, error.code == NSURLErrorCancelled { completion(.failure(.cancelled)); return }
            if let error { completion(.failure(.network(error))); return }
            if let data, let resp = try? self.decoder.decode(T.self, from: data) {
                guard (200...299).contains(status), isSuccess?(resp) ?? (resp.ok == true) else {
                    completion(.failure(.server(resp.message.nonBlank ?? resp.error.nonBlank ?? fallback, status)))
                    return
                }
                completion(.success(resp))
                return
            }
            if !(200...299).contains(status) { completion(.failure(.http(status, self.errorSnippet(from: data)))); return }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }

    @discardableResult
    func mcpKeyList(token: String, completion: @escaping (Result<MCPKeyListResponse, APIError>) -> Void) -> URLSessionDataTask? {
        mcpManagementEnvelope("/mcp/api/keys", token: token,
                              fallback: NSLocalizedString("settings.security.mcp_list_failed", comment: ""),
                              isSuccess: { (resp: MCPKeyListResponse) in resp.ok == true && resp.keys.flatMap(BearyMCPKeyMetadataCache.validatedKeys) != nil }, completion: completion)
    }

    @discardableResult
    func mcpKeyCreate(name: String?, scope: String = "read", token: String, completion: @escaping (Result<MCPKeyCreateResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = ["scope": scope == "write" ? "write" : "read"]
        if let name = name, !name.isEmpty { body["name"] = name }
        return mcpManagementEnvelope("/mcp/api/keys", method: "POST", jsonBody: body, token: token,
                                     fallback: NSLocalizedString("settings.security.mcp_create_failed", comment: ""), completion: completion)
    }

    @discardableResult
    func mcpKeyRevoke(id: Int, token: String, completion: @escaping (Result<MCPKeyRevokeResponse, APIError>) -> Void) -> URLSessionDataTask? {
        mcpManagementEnvelope("/mcp/api/keys/revoke", method: "POST", jsonBody: ["id": id], token: token,
                              fallback: NSLocalizedString("settings.security.mcp_delete_failed", comment: ""), completion: completion)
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
    var entries: [MCPInboxItem]
}

extension BearyAPI {

    func mcpInboxList(limit: Int, completion: @escaping (Result<[MCPInboxItem], APIError>) -> Void) {
        request("/beary/api/mcp-inbox", query: ["limit": "\(min(max(limit, 1), 50))"]) { (result: Result<MCPInboxListResponse, APIError>) in
            completion(result.map { $0.entries })
        }
    }

    /// Read-only retirement verification: distinguish a real empty inbox
    /// from a missing field or a cached response under another session.
    func mcpLegacyInboxIsEmpty(token: String, completion: @escaping (Result<Bool, APIError>) -> Void) {
        requestWithToken("/beary/api/mcp-inbox", query: ["limit": "1"], token: token, retirementProof: true) { (result: Result<MCPInboxListResponse, APIError>) in
            completion(result.map { $0.entries.isEmpty })
        }
    }

    func mcpInboxAck(ids: [String], completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/mcp-inbox/ack", method: "POST", jsonBody: ["ids": ids], completion: completion)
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
    func mcpCallList(token: String, completion: @escaping (Result<[MCPCallItem], APIError>) -> Void) -> URLSessionDataTask? {
        mcpManagementEnvelope("/mcp/api/calls", token: token,
                              fallback: NSLocalizedString("settings.security.mcp_calls_failed", comment: ""),
                              isSuccess: { (resp: MCPCallListResponse) in resp.ok == true || resp.calls != nil || resp.items != nil }) { (result: Result<MCPCallListResponse, APIError>) in
            completion(result.map { $0.calls ?? $0.items ?? [] })
        }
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
    func mcpCommandsClaim(completion: @escaping (Result<[String: Any], APIError>) -> Void) {
        perform("/beary/api/mcp-commands", method: "GET") { [weak self] data, status, error in
            guard let self = self else { return }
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
    func mcpCommandResult(id: String, status: String, result: [String: Any],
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
        requestVoid("/beary/api/mcp-commands/result", method: "POST", jsonBody: body, completion: completion)
    }
}
