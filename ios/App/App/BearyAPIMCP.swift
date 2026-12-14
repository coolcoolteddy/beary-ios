import Foundation
import UIKit

// MCP key 自助管理（2026-12-09 Li 定，服务端已上线）：
// 给豆包等 MCP 客户端用的 API key——列表／新建／作废。
// 完整 key 只在新建回包里出现一次，调用方只拿去当页展示，不记日志、不落盘。

/// MCP key 列表回包（GET /mcp/api/keys）。
struct MCPKeyListResponse: Decodable {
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
}

/// MCP key 新建回包（POST /mcp/api/keys）：完整 key 只在这里出现一次。
struct MCPKeyCreateResponse: Decodable {
    var ok: Bool?
    var id: Int?
    var key: String?
    var keyPrefix: String?
    var name: String?
    var createdAt: Int64?
    var error: String?
    var message: String?
}

/// MCP key 作废回包（POST /mcp/api/keys/revoke）：不存在的 id 也回 ok。
struct MCPKeyRevokeResponse: Decodable {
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
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("beary_mcp_keys_\(accountId).json")
    }

    static func load(accountId: Int?) -> [MCPKeyItem]? {
        guard let accountId = accountId, let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let items = try? JSONDecoder().decode([MCPKeyItem].self, from: data) else { return nil }
        return items
    }

    static func save(items: [MCPKeyItem], accountId: Int?) {
        guard let accountId = accountId, let url = fileURL(accountId: accountId),
              let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }

    static func invalidate(accountId: Int?) {
        guard let accountId = accountId, let url = fileURL(accountId: accountId) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

extension BearyAPI {

    /// MCP key 列表：GET /mcp/api/keys（需登录；按 created_at 倒序）。
    @discardableResult
    func mcpKeyList(completion: @escaping (Result<MCPKeyListResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/mcp/api/keys", method: "GET") { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(MCPKeyListResponse.self, from: data) {
                if resp.ok == true {
                    // 元数据落盘（完整 key 不在列表回包里，永不落盘）。
                    BearyMCPKeyMetadataCache.save(items: resp.keys ?? [], accountId: self.authAccountId)
                    completion(.success(resp))
                    return
                }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.mcp_list_failed", comment: "")
                completion(.failure(.server(message, nil)))
                return
            }
            if !(200...299).contains(status) {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
                return
            }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }

    /// MCP key 新建：POST /mcp/api/keys {name}（需登录；name 可空，服务端默认“豆包”）。
    /// 完整 key 只在回包里出现一次，调用方只拿去当页展示，不记日志、不落盘。
    @discardableResult
    func mcpKeyCreate(name: String?, completion: @escaping (Result<MCPKeyCreateResponse, APIError>) -> Void) -> URLSessionDataTask? {
        var body: [String: Any] = [:]
        if let name = name, !name.isEmpty { body["name"] = name }
        return perform("/mcp/api/keys", method: "POST", jsonBody: body) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(MCPKeyCreateResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.mcp_create_failed", comment: "")
                completion(.failure(.server(message, nil)))
                return
            }
            if !(200...299).contains(status) {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
                return
            }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }

    /// MCP key 作废：POST /mcp/api/keys/revoke {id}（需登录；不存在的 id 也回 ok）。
    @discardableResult
    func mcpKeyRevoke(id: Int, completion: @escaping (Result<MCPKeyRevokeResponse, APIError>) -> Void) -> URLSessionDataTask? {
        return perform("/mcp/api/keys/revoke", method: "POST", jsonBody: ["id": id]) { [weak self] data, status, error in
            guard let self = self else { return }
            if let e = error as NSError?, e.code == NSURLErrorCancelled {
                completion(.failure(.cancelled))
                return
            }
            if let e = error {
                completion(.failure(.network(e)))
                return
            }
            if let data = data, let resp = try? self.decoder.decode(MCPKeyRevokeResponse.self, from: data) {
                if resp.ok == true { completion(.success(resp)); return }
                let message = resp.message ?? resp.error ?? NSLocalizedString("settings.security.mcp_delete_failed", comment: "")
                completion(.failure(.server(message, nil)))
                return
            }
            if !(200...299).contains(status) {
                completion(.failure(.http(status, self.errorSnippet(from: data))))
                return
            }
            completion(.failure(.decoding(NSError(domain: "BearyAPI", code: -1, userInfo: nil))))
        }
    }
}

// MCP 收编中转队列（本地化批4支20，服务端 diff 未部署前接口 404，
// 调用方静默失败、不置退役标记）：
// GET /beary/api/mcp-inbox?limit=50 → {entries:[Entry]}（未消费队列，
// created_at DESC）；POST /beary/api/mcp-inbox/ack {ids:[...]} →
// 服务端立刻删该篇（Li 定：一台设备拉到确认即删，未 ACK 永不删）。
// 鉴权走登录会话（非 MCP key）。
extension BearyAPI {

    func mcpInboxList(limit: Int, completion: @escaping (Result<[Entry], APIError>) -> Void) {
        request("/beary/api/mcp-inbox", query: ["limit": "\(min(max(limit, 1), 50))"]) { (result: Result<EntryList, APIError>) in
            completion(result.map { $0.entries ?? [] })
        }
    }

    func mcpInboxAck(ids: [String], completion: @escaping (Result<Void, APIError>) -> Void) {
        requestVoid("/beary/api/mcp-inbox/ack", method: "POST", jsonBody: ["ids": ids], completion: completion)
    }
}
