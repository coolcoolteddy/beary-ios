import Foundation

// ===== WebDAV 同步：配置模型 =====
//
// 配置分两处存，跟 LAN 的 PSK 同款口径：
//   - 地址／账号／服务商：UserDefaults（不是秘密，不同设备各配各的，
//     不进 BearySettingsSync、不漫游）；
//   - 密码：只存系统钥匙串（同 BearyAccountVault 的 service 与访问口径，
//     自己的 account 名），不进 UserDefaults、不发 beary 服务器。
// 开关是本机偏好（BearyWebDAVEnabled，照 BearyLANSyncEnabled 同款）：
// 打开后 WebDAV 顶替 iCloud 成为云路；关掉即恢复 iCloud。
// 游客也能用：同步不要求登录 beary（Li 2026-12-09 定）。

/// 服务商四选一（顺序 Li 定：坚果云第一；pCloud 默认美区地址）。
enum BearyWebDAVProvider: String, CaseIterable {
    case jianguoyun
    case koofr
    case pcloud
    case custom

    /// 预填地址（自定义留空，用户自己填）。
    var defaultAddress: String? {
        switch self {
        case .jianguoyun: return "https://dav.jianguoyun.com/dav/"
        case .koofr: return "https://app.koofr.net/dav/Koofr"
        case .pcloud: return "https://webdav.pcloud.com"
        case .custom: return nil
        }
    }

    /// 服务商名（xcstrings key）。
    var nameKey: String {
        switch self {
        case .jianguoyun: return "settings.webdav_sync.provider_jianguoyun"
        case .koofr: return "settings.webdav_sync.provider_koofr"
        case .pcloud: return "settings.webdav_sync.provider_pcloud"
        case .custom: return "settings.webdav_sync.provider_custom"
        }
    }

    /// 各家限制一行小字（xcstrings key；自定义没有）。
    var limitNoteKey: String? {
        switch self {
        case .jianguoyun: return "settings.webdav_sync.limit_jianguoyun"
        case .koofr: return "settings.webdav_sync.limit_koofr"
        case .pcloud: return "settings.webdav_sync.limit_pcloud"
        case .custom: return nil
        }
    }
}

/// 一份 WebDAV 配置（密码不在这里面，另走钥匙串）。
struct BearyWebDAVConfig: Equatable {
    var provider: BearyWebDAVProvider
    /// 服务商根（如 https://dav.jianguoyun.com/dav/），末尾斜杠可有可无。
    var address: String
    /// 账号（坚果云／Koofr 是注册邮箱）。
    var account: String

    /// 地址必须是带有效证书的 https（v1 不做自签名信任）。
    var isAddressValid: Bool {
        guard let url = URL(string: address),
              url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }
}

enum BearyWebDAVSettings {
    private static let providerKey = "beary.webdav.provider"
    private static let addressKey = "beary.webdav.address"
    private static let accountKey = "beary.webdav.account"

    /// 读配置：三项缺一即未配好（nil）。
    static func load(defaults: UserDefaults = .standard) -> BearyWebDAVConfig? {
        guard let rawProvider = defaults.string(forKey: providerKey),
              let provider = BearyWebDAVProvider(rawValue: rawProvider),
              let address = defaults.string(forKey: addressKey), !address.isEmpty,
              let account = defaults.string(forKey: accountKey), !account.isEmpty else {
            return nil
        }
        return BearyWebDAVConfig(provider: provider, address: address, account: account)
    }

    static func save(_ config: BearyWebDAVConfig, defaults: UserDefaults = .standard) {
        defaults.set(config.provider.rawValue, forKey: providerKey)
        defaults.set(config.address, forKey: addressKey)
        defaults.set(config.account, forKey: accountKey)
    }

    /// 清配置与密码（断开连接）；网盘上的 /Beary/ 文件不动（v1 不提供删云端文件）。
    static func clearAll(defaults: UserDefaults = .standard, passwordStore: BearyWebDAVPasswordStore = BearyWebDAVKeychainPasswordStore()) {
        defaults.removeObject(forKey: providerKey)
        defaults.removeObject(forKey: addressKey)
        defaults.removeObject(forKey: accountKey)
        _ = passwordStore.remove()
    }

    /// 配好且有密码时建客户端；缺任一项即 nil（调用方按未配好处理）。
    static func client(session: URLSession? = nil, defaults: UserDefaults = .standard, passwordStore: BearyWebDAVPasswordStore = BearyWebDAVKeychainPasswordStore()) -> BearyWebDAVClient? {
        guard let config = load(defaults: defaults),
              config.isAddressValid,
              let addressURL = URL(string: config.address),
              let password = passwordStore.load(), !password.isEmpty else {
            return nil
        }
        return BearyWebDAVClient(baseURL: addressURL, username: config.account, password: password, session: session)
    }
}

/// WebDAV 同步总开关（本机偏好，默认关；照 BearyLANSyncEnabled 同款）。
enum BearyWebDAVEnabled {
    private static let key = "beary.webdav.enabled"
    static let didChangeNotification = Notification.Name("bearyWebDAVEnabledDidChange")

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

// MARK: - 密码存取（协议＋钥匙串实现＋内存实现）

/// 密码存取口：生产走钥匙串，测试走内存（照 BearyLANPairingPSKStore 同款）。
protocol BearyWebDAVPasswordStore {
    @discardableResult func save(_ password: String) -> Bool
    func load() -> String?
    @discardableResult func remove() -> Bool
}

/// 钥匙串实现：与 BearyAccountVault 同 service、访问口径相同
///（accessibleAfterFirstUnlockThisDeviceOnly），自己的 account 名。
final class BearyWebDAVKeychainPasswordStore: BearyWebDAVPasswordStore {
    private let service = "com.teddyhn.beary.account-vault"
    private let account = "beary.webdav.password"

    @discardableResult
    func save(_ password: String) -> Bool {
        guard let data = password.data(using: .utf8) else { return false }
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

    func load() -> String? {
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
              let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    @discardableResult
    func remove() -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// 内存实现：只供测试用。
final class BearyWebDAVInMemoryPasswordStore: BearyWebDAVPasswordStore {
    private var password: String?

    @discardableResult
    func save(_ password: String) -> Bool {
        self.password = password
        return true
    }

    func load() -> String? { password }

    @discardableResult
    func remove() -> Bool {
        password = nil
        return true
    }
}

// MARK: - 测试连接

/// 测试连接卡住的阶段（设置页结果行「卡在X：原因」按它分段，
/// Li 2026-12-19 轻版定：地址／登录／目录／写入分开说）。
enum BearyWebDAVTestStage: Equatable {
    /// 地址本身：格式不对、根目录不存在、连不上。
    case address
    /// 登录：账号密码被拒（401 / 403，或该套餐不支持 WebDAV）。
    case login
    /// 目录：同步目录 /Beary 建不出来或列不出来。
    case directory
    /// 写入：临时文件写／读回／删除任一步没过。
    case write
}

/// 测试连接失败原因（设置页按它给具体文案，不笼统报“失败”）。
enum BearyWebDAVTestError: Error, Equatable {
    /// 本地校验：地址格式不对（还没发请求，别报成路径不存在）。
    case invalidAddress
    /// 本地校验：账号为空（别报成账号或密码不对）。
    case emptyAccount
    /// 本地校验：密码为空。
    case emptyPassword
    /// 401 / 403：登录段是账号密码错（或套餐不支持 WebDAV，
    /// pCloud 免费的可能情形）；目录／写入段是已登录但没权限。
    case authFailed(stage: BearyWebDAVTestStage)
    /// 404：地址段是根目录不存在，目录段是同步目录不存在，
    /// 写入段是临时文件写不进去。
    case notFound(stage: BearyWebDAVTestStage)
    /// 建连失败／超时：没网或地址不可达。
    case unreachable(stage: BearyWebDAVTestStage)
    /// 其余 HTTP 状态（429 / 507 / 5xx 等）。
    case serverError(stage: BearyWebDAVTestStage, status: Int)
    /// 临时文件写进去了，读回内容对不上。
    case readBackMismatch
}

extension BearyWebDAVSettings {

    /// 网盘根目录（首字母大写，Li 2026-12-15 定）。
    static let rootPath = "/Beary"
    /// 旧版小写根目录：已有数据的用户靠迁移兼容，不直接弃读。
    static let legacyRootPath = "/beary"

    /// 旧小写根目录迁移：/beary 存在且 /Beary 不存在时整目录 MOVE
    /// 成 /Beary（已有数据原样保留）；没有旧目录即不动作、算成功。
    /// 两者都存在时先用探针目录辨是不是同一目录（大小写不敏感的
    /// 服务器上两者本是同一目录）：是同一目录不动作；是两个不同
    /// 目录且旧目录里还有数据，整轮报错停下——不能静默只读新目录
    /// 把旧数据搁置装作没有，须人工合并／删旧目录后重试。
    /// 探查／移动失败同样如实报错，不建空的 /Beary 糊弄过去。
    static func migrateLegacyRootIfNeeded(
        client: BearyWebDAVClient,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        client.propfind(path: legacyRootPath) { legacyResult in
            switch legacyResult {
            case .failure(.notFound):
                completion(.success(()))
            case .failure(let error):
                completion(.failure(error))
            case .success:
                client.propfind(path: rootPath) { rootResult in
                    switch rootResult {
                    case .success:
                        resolveCoexistingRoots(client: client, completion: completion)
                    case .failure(.notFound):
                        client.move(from: legacyRootPath, to: rootPath, completion: completion)
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            }
        }
    }

    /// /beary 与 /Beary 都存在：在新目录建探针、去旧目录看得见即
    /// 同一目录（大小写不敏感）；看不见即两个不同目录，再查旧
    /// 目录有没有数据，有则报错停下，没有才放行。探针用完即删
    /// （删失败只留一个空目录，不影响同步）。
    private static func resolveCoexistingRoots(
        client: BearyWebDAVClient,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let probe = ".beary-case-probe"
        client.mkcol(path: "\(rootPath)/\(probe)") { mkcolResult in
            switch mkcolResult {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                client.propfind(path: "\(legacyRootPath)/\(probe)") { probeResult in
                    client.delete(path: "\(rootPath)/\(probe)") { _ in
                        switch probeResult {
                        case .success:
                            completion(.success(()))
                        case .failure(.notFound):
                            checkLegacyData(client: client, completion: completion)
                        case .failure(let error):
                            completion(.failure(error))
                        }
                    }
                }
            }
        }
    }

    /// 旧目录 entries／trash／media 任一有文件、或有
    /// profile-assets.json，即旧数据还在：报错停下，不静默搁置。
    private static func checkLegacyData(
        client: BearyWebDAVClient,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let dirs = ["entries", "trash", "media"]
        func checkNext(_ index: Int) {
            guard index < dirs.count else {
                client.propfind(path: "\(legacyRootPath)/profile-assets.json") { result in
                    switch result {
                    case .success:
                        completion(.failure(.server("webdav_legacy_conflict", 409)))
                    case .failure(.notFound):
                        completion(.success(()))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
                return
            }
            client.propfind(path: "\(legacyRootPath)/\(dirs[index])") { result in
                switch result {
                case .success(let resources):
                    if resources.contains(where: { !$0.isCollection }) {
                        completion(.failure(.server("webdav_legacy_conflict", 409)))
                    } else {
                        checkNext(index + 1)
                    }
                case .failure(.notFound):
                    checkNext(index + 1)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
        checkNext(0)
    }

    /// 探针（轻版，Li 2026-12-19 定）：PROPFIND 根目录验地址与
    /// 账号密码 -> 旧小写目录迁移（有则 MOVE 成 /Beary/）->
    /// MKCOL /Beary/（已存在即 405，算成功）-> PROPFIND /Beary/
    /// 验列表 -> 写入探针（随机名临时文件写进 /Beary/、读回
    /// 核对、自动删除，不含日记）。失败按卡住的阶段返回，
    /// 设置页结果行据此分段说话。
    static func testConnection(
        config: BearyWebDAVConfig,
        password: String,
        session: URLSession? = nil,
        completion: @escaping (Result<Void, BearyWebDAVTestError>) -> Void
    ) {
        guard config.isAddressValid, let baseURL = URL(string: config.address) else {
            completion(.failure(.invalidAddress))
            return
        }
        let client = BearyWebDAVClient(baseURL: baseURL, username: config.account, password: password, session: session)
        client.propfind(path: "") { result in
            switch result {
            case .success:
                migrateLegacyRootIfNeeded(client: client) { migrateResult in
                    switch migrateResult {
                    case .success:
                        client.mkcol(path: rootPath) { mkcolResult in
                            switch mkcolResult {
                            case .success:
                                client.propfind(path: rootPath) { listResult in
                                    switch listResult {
                                    case .success:
                                        Self.writeProbe(client: client, completion: completion)
                                    case .failure(let error):
                                        completion(.failure(Self.testError(from: error, stage: .directory)))
                                    }
                                }
                            case .failure(let error):
                                completion(.failure(Self.testError(from: error, stage: .directory)))
                            }
                        }
                    case .failure(let error):
                        completion(.failure(Self.testError(from: error, stage: .directory)))
                    }
                }
            case .failure(let error):
                // 根目录这一步：401 / 403 卡在登录，其余卡在地址。
                completion(.failure(Self.testError(from: error, stage: .address, authStage: .login)))
            }
        }
    }

    /// 写入探针：随机名临时文件写进 /Beary/、读回逐字核对、
    /// 自动删除。只写这一份临时内容，不含日记；读回失败或
    /// 内容对不上也先删掉临时文件再报卡在写入，删除本身失败
    /// 同样如实报（临时文件可能留在了网盘里，不装作删干净了）。
    private static func writeProbe(
        client: BearyWebDAVClient,
        completion: @escaping (Result<Void, BearyWebDAVTestError>) -> Void
    ) {
        let path = "\(rootPath)/.beary-test-\(UUID().uuidString).txt"
        let payload = Data("beary-test-\(UUID().uuidString)".utf8)
        client.put(path: path, data: payload, mimeType: "text/plain", progress: nil) { putResult in
            switch putResult {
            case .failure(let error):
                // PUT 报错也可能已写进服务器（响应超时丢失）：
                // 尽力删一次再报写入错，删的结果不盖掉写入错。
                client.delete(path: path) { _ in
                    completion(.failure(Self.testError(from: error, stage: .write)))
                }
            case .success:
                client.get(path: path) { getResult in
                    // 读回成败都先删临时文件；删除失败优先报
                    // （临时文件可能留下了），其次才报读回的错。
                    let readError: BearyWebDAVTestError?
                    switch getResult {
                    case .success(let data):
                        readError = data == payload ? nil : .readBackMismatch
                    case .failure(let error):
                        readError = Self.testError(from: error, stage: .write)
                    }
                    client.delete(path: path) { deleteResult in
                        if case .failure(let error) = deleteResult {
                            completion(.failure(Self.testError(from: error, stage: .write)))
                        } else if let readError {
                            completion(.failure(readError))
                        } else {
                            completion(.success(()))
                        }
                    }
                }
            }
        }
    }

    private static func testError(
        from error: APIError,
        stage: BearyWebDAVTestStage,
        authStage: BearyWebDAVTestStage? = nil
    ) -> BearyWebDAVTestError {
        switch error {
        case .unauthorized:
            return .authFailed(stage: authStage ?? stage)
        case .notFound:
            return .notFound(stage: stage)
        case .network:
            return .unreachable(stage: stage)
        case .http(let status, _):
            return .serverError(stage: stage, status: status)
        case .server(_, let status):
            // 旧小写目录冲突等本地判定也走这里：卡在该阶段，
            // 按服务器错误说，不误报连不上。
            return .serverError(stage: stage, status: status ?? 0)
        case .decoding:
            return .serverError(stage: stage, status: 0)
        default:
            return .unreachable(stage: stage)
        }
    }
}
