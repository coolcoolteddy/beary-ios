import CryptoKit
import Foundation

// ===== Dropbox 同步：OAuth + 文件客户端 =====
//
// 应用「Beary Diary」App folder 型（Li 2026-12-14 注册）：API 路径
// 相对应用文件夹根，文件实际落在用户网盘 /Apps/Beary Diary/ 下，
// 同步根目录 /Beary/（首字母大写，Li 2026-12-15 定）。
// 授权走授权码 + PKCE + token_access_type=offline：无 secret 进包，
// refresh token 只存钥匙串，access token 只活内存、过期自动刷新。
// 文件操作映射到 BearyRemoteFileClient，与 WebDAV 共用同一套同步
// 引擎（BearyWebDAVSync 的 backend=.dropbox）：list_folder 当
// PROPFIND（rev 当 etag、server_modified 当 Last-Modified）、
// download 当 GET、upload 当 PUT（大文件走 upload session 分片）、
// delete_v2、create_folder_v2 当 MKCOL。

enum BearyDropboxConfig {
    /// App key 是公开值（PKCE 公共客户端，无 secret）。
    static let appKey = "t1a45fn08j30cew"
    static var callbackScheme: String { "db-\(appKey)" }
    static var redirectURI: String { "\(callbackScheme)://2/token" }
    static let scopes = "account_info.read files.metadata.read files.metadata.write files.content.read files.content.write"
}

/// Dropbox 同步总开关（本机偏好，默认关；照 BearyWebDAVEnabled 同款）。
/// 打开 Dropbox 即顶替 WebDAV／iCloud 成为云路（一次只走一条云路，
/// 开关互斥在设置页处理）；关掉恢复原路。
enum BearyDropboxEnabled {
    private static let key = "beary.dropbox.enabled"
    static let didChangeNotification = Notification.Name("bearyDropboxEnabledDidChange")

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

// MARK: - token 存取

/// refresh token 存取口：生产走钥匙串，测试走内存（照 WebDAV 密码同款）。
protocol BearyDropboxTokenStore {
    @discardableResult func saveRefreshToken(_ token: String) -> Bool
    func loadRefreshToken() -> String?
    @discardableResult func removeRefreshToken() -> Bool
}

final class BearyDropboxKeychainTokenStore: BearyDropboxTokenStore {
    private let service = "com.teddyhn.beary.account-vault"
    private let account = "beary.dropbox.refresh-token"

    @discardableResult
    func saveRefreshToken(_ token: String) -> Bool {
        guard let data = token.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if addStatus == errSecSuccess { return true }
        if addStatus == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return false
    }

    func loadRefreshToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            return nil
        }
        return token
    }

    @discardableResult
    func removeRefreshToken() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

final class BearyDropboxInMemoryTokenStore: BearyDropboxTokenStore {
    private var token: String?
    @discardableResult func saveRefreshToken(_ token: String) -> Bool { self.token = token; return true }
    func loadRefreshToken() -> String? { token }
    @discardableResult func removeRefreshToken() -> Bool { token = nil; return true }
}

// MARK: - 账号态

enum BearyDropboxAccount {
    private static let emailKey = "beary.dropbox.accountEmail"
    private static let nameKey = "beary.dropbox.accountName"

    static var isConnected: Bool {
        BearyDropboxKeychainTokenStore().loadRefreshToken() != nil
    }

    static var email: String? { UserDefaults.standard.string(forKey: emailKey) }
    static var name: String? { UserDefaults.standard.string(forKey: nameKey) }

    static func save(email: String?, name: String?) {
        UserDefaults.standard.set(email, forKey: emailKey)
        UserDefaults.standard.set(name, forKey: nameKey)
    }

    /// 断开：清 refresh token 与账号显示、关开关；网盘上 /Beary/ 文件不动。
    static func disconnect(tokenStore: BearyDropboxTokenStore = BearyDropboxKeychainTokenStore()) {
        _ = tokenStore.removeRefreshToken()
        UserDefaults.standard.removeObject(forKey: emailKey)
        UserDefaults.standard.removeObject(forKey: nameKey)
        BearyDropboxEnabled.setEnabled(false)
        BearyDropboxClient.invalidateSharedAccessToken()
    }
}

// MARK: - OAuth（PKCE）

enum BearyDropboxOAuth {
    struct PendingFlow {
        let verifier: String
        let state: String
        let authorizeURL: URL
    }

    static func makeFlow() -> PendingFlow? {
        let verifier = randomURLSafeString(byteCount: 48)
        let state = randomURLSafeString(byteCount: 16)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        let challenge = Data(digest).base64URLEncodedString()
        var components = URLComponents(string: "https://www.dropbox.com/oauth2/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: BearyDropboxConfig.appKey),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: BearyDropboxConfig.redirectURI),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "token_access_type", value: "offline"),
            URLQueryItem(name: "scope", value: BearyDropboxConfig.scopes),
            URLQueryItem(name: "state", value: state),
        ]
        guard let url = components?.url else { return nil }
        return PendingFlow(verifier: verifier, state: state, authorizeURL: url)
    }

    /// 回调 URL 解析：校验 state，取 code；用户取消／出错回 nil。
    static func code(from callbackURL: URL, expectedState: String) -> String? {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let items = components.queryItems else { return nil }
        let values = Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } },
                                uniquingKeysWith: { first, _ in first })
        guard values["error"] == nil, values["state"] == expectedState,
              let code = values["code"], !code.isEmpty else { return nil }
        return code
    }

    /// code 换 token（PKCE，无 secret）：成功即把 refresh token 落钥匙串，
    /// 再拉一次账号信息存显示名／邮箱（拉不到不拦连接）。
    static func exchange(code: String, verifier: String,
                         session: URLSession = .shared,
                         tokenStore: BearyDropboxTokenStore = BearyDropboxKeychainTokenStore(),
                         completion: @escaping (Result<Void, APIError>) -> Void) {
        var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody([
            "code": code,
            "grant_type": "authorization_code",
            "client_id": BearyDropboxConfig.appKey,
            "redirect_uri": BearyDropboxConfig.redirectURI,
            "code_verifier": verifier,
        ])
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let accessToken = json["access_token"] as? String,
                  let refreshToken = json["refresh_token"] as? String else {
                completion(.failure(.unauthorized))
                return
            }
            guard tokenStore.saveRefreshToken(refreshToken) else {
                completion(.failure(.server("dropbox token store failed", nil)))
                return
            }
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 14400
            BearyDropboxClient.cacheSharedAccessToken(accessToken, expiresIn: expiresIn)
            fetchAccount(accessToken: accessToken, session: session) {
                completion(.success(()))
            }
        }.resume()
    }

    private static func fetchAccount(accessToken: String, session: URLSession,
                                     completion: @escaping () -> Void) {
        var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/users/get_current_account")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        session.dataTask(with: request) { data, _, _ in
            if let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let name = (json["name"] as? [String: Any])?["display_name"] as? String
                BearyDropboxAccount.save(email: json["email"] as? String, name: name)
            }
            completion()
        }.resume()
    }

    static func formBody(_ fields: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    private static func randomURLSafeString(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return Data(bytes).base64URLEncodedString()
    }
}

// MARK: - 文件客户端

final class BearyDropboxClient: BearyRemoteFileClient {

    private let session: URLSession
    private let tokenStore: BearyDropboxTokenStore
    /// 测试注入：非 nil 时直接用它当 access token，不走刷新。
    private let fixedAccessToken: String?

    init(session: URLSession? = nil,
         tokenStore: BearyDropboxTokenStore = BearyDropboxKeychainTokenStore(),
         fixedAccessToken: String? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
        self.tokenStore = tokenStore
        self.fixedAccessToken = fixedAccessToken
    }

    // access token 全局缓存（多 transport 实例共用一份，免得每轮都刷新）。
    private static let tokenLock = NSLock()
    private static var cachedAccessToken: String?
    private static var cachedExpiry: Date?
    /// 缓存代次：断开/换账号（invalidate 或新 token 入缓存）即递增；
    /// 在途刷新回包时代次已变，旧账号 token 不回填、不交付。
    private static var cacheGeneration = 0

    static func cacheSharedAccessToken(_ token: String, expiresIn: TimeInterval) {
        tokenLock.lock()
        cacheGeneration += 1
        cachedAccessToken = token
        cachedExpiry = Date().addingTimeInterval(max(60, expiresIn - 120))
        tokenLock.unlock()
    }

    static func invalidateSharedAccessToken() {
        tokenLock.lock()
        cacheGeneration += 1
        cachedAccessToken = nil
        cachedExpiry = nil
        tokenLock.unlock()
    }

    private func accessToken(completion: @escaping (Result<String, APIError>) -> Void) {
        if let fixedAccessToken {
            completion(.success(fixedAccessToken))
            return
        }
        Self.tokenLock.lock()
        if let cached = Self.cachedAccessToken, let expiry = Self.cachedExpiry, expiry > Date() {
            Self.tokenLock.unlock()
            completion(.success(cached))
            return
        }
        let generation = Self.cacheGeneration
        Self.tokenLock.unlock()
        guard let refreshToken = tokenStore.loadRefreshToken() else {
            completion(.failure(.unauthorized))
            return
        }
        var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/oauth2/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = BearyDropboxOAuth.formBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": BearyDropboxConfig.appKey,
        ])
        session.dataTask(with: request) { data, response, error in
            if let error {
                completion(.failure(.network(error)))
                return
            }
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = json["access_token"] as? String else {
                completion(.failure(.unauthorized))
                return
            }
            let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 14400
            // 刷新在途期间断开/换了账号：旧 token 作废，不回填缓存。
            Self.tokenLock.lock()
            let stale = generation != Self.cacheGeneration
            Self.tokenLock.unlock()
            guard !stale else {
                completion(.failure(.unauthorized))
                return
            }
            Self.cacheSharedAccessToken(token, expiresIn: expiresIn)
            completion(.success(token))
        }.resume()
    }

    // MARK: 请求底座

    /// RPC 风格调用（api.dropboxapi.com/2/...，JSON 体）。
    private func rpc(path: String, body: [String: Any],
                     completion: @escaping (Result<Data, APIError>) -> Void) {
        accessToken { [weak self] tokenResult in
            guard let self else { return }
            switch tokenResult {
            case .failure(let error): completion(.failure(error))
            case .success(let token):
                var request = URLRequest(url: URL(string: "https://api.dropboxapi.com/2/\(path)")!)
                request.httpMethod = "POST"
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
                self.perform(request, completion: completion)
            }
        }
    }

    /// 内容风格调用（content.dropboxapi.com/2/...，参数走 Dropbox-API-Arg 头）。
    private func content(path: String, arg: [String: Any], body: Data?,
                         bodyFile: URL? = nil,
                         progress: ((Int64, Int64) -> Void)? = nil,
                         completion: @escaping (Result<Data, APIError>) -> Void) {
        accessToken { [weak self] tokenResult in
            guard let self else { return }
            switch tokenResult {
            case .failure(let error): completion(.failure(error))
            case .success(let token):
                var request = URLRequest(url: URL(string: "https://content.dropboxapi.com/2/\(path)")!)
                request.httpMethod = "POST"
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
                if let argData = try? JSONSerialization.data(withJSONObject: arg),
                   let argString = String(data: argData, encoding: .utf8) {
                    request.setValue(Self.asciiEscaped(argString), forHTTPHeaderField: "Dropbox-API-Arg")
                }
                if let bodyFile {
                    let task = self.session.uploadTask(with: request, fromFile: bodyFile) { data, response, error in
                        self.finish(data: data, response: response, error: error, completion: completion)
                    }
                    task.resume()
                } else {
                    request.httpBody = body ?? Data()
                    self.perform(request, completion: completion)
                }
            }
        }
    }

    /// Dropbox-API-Arg 头只认 ASCII：非 ASCII 字符转 \uXXXX。
    static func asciiEscaped(_ string: String) -> String {
        var out = ""
        for scalar in string.unicodeScalars {
            if scalar.isASCII {
                out.unicodeScalars.append(scalar)
            } else if scalar.value <= 0xFFFF {
                out += String(format: "\\u%04x", scalar.value)
            } else {
                let value = scalar.value - 0x10000
                out += String(format: "\\u%04x\\u%04x", 0xD800 + (value >> 10), 0xDC00 + (value & 0x3FF))
            }
        }
        return out
    }

    private func perform(_ request: URLRequest,
                         completion: @escaping (Result<Data, APIError>) -> Void) {
        session.dataTask(with: request) { data, response, error in
            self.finish(data: data, response: response, error: error, completion: completion)
        }.resume()
    }

    private func finish(data: Data?, response: URLResponse?, error: Error?,
                        completion: @escaping (Result<Data, APIError>) -> Void) {
        if let error {
            completion(.failure(.network(error)))
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completion(.failure(.network(URLError(.badServerResponse))))
            return
        }
        switch http.statusCode {
        case 200:
            completion(.success(data ?? Data()))
        case 401:
            Self.invalidateSharedAccessToken()
            completion(.failure(.unauthorized))
        case 409:
            // Dropbox 的「路径不存在／已存在」都在 409，error_summary 分辨。
            let summary = Self.errorSummary(from: data)
            if summary.contains("not_found") {
                completion(.failure(.notFound))
            } else if summary.contains("conflict") {
                completion(.failure(.server("dropbox conflict", 409)))
            } else {
                completion(.failure(.http(409, summary)))
            }
        default:
            completion(.failure(.http(http.statusCode, Self.errorSummary(from: data))))
        }
    }

    static func errorSummary(from data: Data?) -> String {
        guard let data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "" }
        return json["error_summary"] as? String ?? ""
    }

    // MARK: BearyRemoteFileClient

    /// list_folder 列目录；path 是文件时退 get_metadata 回单条
    /// （引擎拿它验 media 文件存在，WebDAV PROPFIND 文件同款语义）。
    func propfind(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        listFolder(path: Self.dropboxPath(path), cursor: nil, accumulated: [], completion: completion)
    }

    /// list_folder 分页拉全（has_more 时 cursor 续拉）：半截列表进
    /// 引擎收尾会被当成「其余已删」，绝不能只取第一页。
    private func listFolder(path: String, cursor: String?,
                            accumulated: [BearyWebDAVResource],
                            completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        let endpoint = cursor == nil ? "files/list_folder" : "files/list_folder/continue"
        let body: [String: Any] = cursor.map { ["cursor": $0] }
            ?? ["path": path, "recursive": false]
        rpc(path: endpoint, body: body) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let data):
                let page = Self.parseListFolder(data)
                let all = accumulated + page.resources
                if page.hasMore, let nextCursor = page.cursor {
                    self.listFolder(path: path, cursor: nextCursor,
                                    accumulated: all, completion: completion)
                } else {
                    completion(.success(all))
                }
            case .failure(.http(409, let summary)) where summary?.contains("not_folder") == true:
                self.metadata(path: path, completion: completion)
            case .failure(let error):
                if case .server = error {
                    self.metadata(path: path, completion: completion)
                } else {
                    completion(.failure(error))
                }
            }
        }
    }

    private func metadata(path: String, completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        rpc(path: "files/get_metadata", body: ["path": path]) { result in
            switch result {
            case .success(let data):
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let resource = Self.resource(from: json) else {
                    completion(.failure(.notFound))
                    return
                }
                completion(.success([resource]))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    static func parseListFolder(_ data: Data)
        -> (resources: [BearyWebDAVResource], hasMore: Bool, cursor: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = json["entries"] as? [[String: Any]] else {
            return ([], false, nil)
        }
        return (entries.compactMap { resource(from: $0) },
                json["has_more"] as? Bool ?? false,
                json["cursor"] as? String)
    }

    static func resource(from json: [String: Any]) -> BearyWebDAVResource? {
        guard let name = json["name"] as? String, !name.isEmpty else { return nil }
        let tag = json[".tag"] as? String ?? "file"
        let modified = (json["server_modified"] as? String).flatMap { iso8601.date(from: $0) }
        return BearyWebDAVResource(
            href: (json["path_display"] as? String) ?? "/\(name)",
            etag: json["rev"] as? String,
            lastModified: modified,
            isCollection: tag == "folder"
        )
    }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void) {
        content(path: "files/download", arg: ["path": Self.dropboxPath(path)], body: nil, completion: completion)
    }

    func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void) {
        get(path: path) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let data):
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beary-dropbox-\(UUID().uuidString)")
                do {
                    try data.write(to: url)
                    completion(.success(url))
                } catch {
                    completion(.failure(.network(error)))
                }
            }
        }
    }

    /// 单次 upload 上限 150MB；超过走 upload session 8MB 分片。
    private static let singleUploadLimit = 150 * 1024 * 1024
    private static let chunkSize = 8 * 1024 * 1024

    func put(path: String, data: Data, mimeType: String,
             progress: ((Int64, Int64) -> Void)? = nil,
             completion: @escaping (Result<String?, APIError>) -> Void) {
        if data.count <= Self.singleUploadLimit {
            content(path: "files/upload",
                    arg: ["path": Self.dropboxPath(path), "mode": "overwrite", "autorename": false, "mute": true],
                    body: data, progress: progress) { result in
                completion(result.map { Self.rev(from: $0) })
            }
        } else {
            uploadSession(path: path, totalBytes: Int64(data.count),
                          chunkAt: { offset in
                              let end = min(data.count, offset + Self.chunkSize)
                              return data.subdata(in: offset..<end)
                          },
                          progress: progress, completion: completion)
        }
    }

    func putFile(path: String, fileURL: URL, mimeType: String,
                 progress: ((Int64, Int64) -> Void)? = nil,
                 completion: @escaping (Result<String?, APIError>) -> Void) {
        let size = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        if size <= Self.singleUploadLimit {
            content(path: "files/upload",
                    arg: ["path": Self.dropboxPath(path), "mode": "overwrite", "autorename": false, "mute": true],
                    body: nil, bodyFile: fileURL, progress: progress) { result in
                completion(result.map { Self.rev(from: $0) })
            }
        } else {
            guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
                completion(.failure(.network(URLError(.fileDoesNotExist))))
                return
            }
            uploadSession(path: path, totalBytes: size,
                          chunkAt: { offset in
                              try? handle.seek(toOffset: UInt64(offset))
                              return (try? handle.read(upToCount: Self.chunkSize)) ?? Data()
                          },
                          progress: progress) { result in
                try? handle.close()
                completion(result)
            }
        }
    }

    private func uploadSession(path: String, totalBytes: Int64,
                               chunkAt: @escaping (Int) -> Data,
                               progress: ((Int64, Int64) -> Void)?,
                               completion: @escaping (Result<String?, APIError>) -> Void) {
        content(path: "files/upload_session/start", arg: ["close": false], body: Data()) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let data):
                guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let sessionId = json["session_id"] as? String else {
                    completion(.failure(.server("dropbox upload session start failed", nil)))
                    return
                }
                self.appendChunks(sessionId: sessionId, path: path, offset: 0,
                                  totalBytes: totalBytes, chunkAt: chunkAt,
                                  progress: progress, completion: completion)
            }
        }
    }

    private func appendChunks(sessionId: String, path: String, offset: Int, totalBytes: Int64,
                              chunkAt: @escaping (Int) -> Data,
                              progress: ((Int64, Int64) -> Void)?,
                              completion: @escaping (Result<String?, APIError>) -> Void) {
        let chunk = chunkAt(offset)
        let isLast = Int64(offset + chunk.count) >= totalBytes
        if isLast {
            content(path: "files/upload_session/finish",
                    arg: ["cursor": ["session_id": sessionId, "offset": offset],
                          "commit": ["path": Self.dropboxPath(path), "mode": "overwrite",
                                     "autorename": false, "mute": true]],
                    body: chunk) { result in
                progress?(totalBytes, totalBytes)
                completion(result.map { Self.rev(from: $0) })
            }
            return
        }
        content(path: "files/upload_session/append_v2",
                arg: ["cursor": ["session_id": sessionId, "offset": offset], "close": false],
                body: chunk) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                progress?(Int64(offset + chunk.count), totalBytes)
                self.appendChunks(sessionId: sessionId, path: path,
                                  offset: offset + chunk.count, totalBytes: totalBytes,
                                  chunkAt: chunkAt, progress: progress, completion: completion)
            }
        }
    }

    static func rev(from data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["rev"] as? String
    }

    func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        rpc(path: "files/delete_v2", body: ["path": Self.dropboxPath(path)]) { result in
            switch result {
            case .success, .failure(.notFound):
                completion(.success(()))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        rpc(path: "files/create_folder_v2",
            body: ["path": Self.dropboxPath(path), "autorename": false]) { result in
            switch result {
            case .success:
                completion(.success(()))
            case .failure(.server):
                // 已存在回 409 path/conflict/folder：目标态已达成。
                completion(.success(()))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 引擎路径（/Beary/entries/x.json）即 Dropbox 应用文件夹内路径；
    /// 根目录 Dropbox 用空串。
    static func dropboxPath(_ path: String) -> String {
        if path.isEmpty || path == "/" { return "" }
        return path.hasPrefix("/") ? path : "/\(path)"
    }
}
