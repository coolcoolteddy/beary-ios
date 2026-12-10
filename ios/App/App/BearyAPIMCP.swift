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
/// 均为毫秒时间戳；revoked_at 非空即已作废。
struct MCPKeyItem: Decodable {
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
                if resp.ok == true { completion(.success(resp)); return }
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
