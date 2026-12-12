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

    /// 清配置与密码（断开连接）；网盘上的 /beary/ 文件不动（v1 不提供删云端文件）。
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

/// 测试连接失败原因（设置页按它给具体文案，不笼统报“失败”）。
enum BearyWebDAVTestError: Error, Equatable {
    /// 本地校验：地址格式不对（还没发请求，别报成路径不存在）。
    case invalidAddress
    /// 本地校验：账号为空（别报成账号或密码不对）。
    case emptyAccount
    /// 本地校验：密码为空。
    case emptyPassword
    /// 401 / 403：账号密码错，或该套餐不支持 WebDAV（pCloud 免费的可能情形）。
    case authFailed
    /// 404：地址不对（根目录不存在）。
    case notFound
    /// 建连失败／超时：没网或地址不可达。
    case unreachable
    /// 其余 HTTP 状态（429 / 507 / 5xx 等）。
    case serverError(Int)
}

extension BearyWebDAVSettings {

    /// 探针：PROPFIND 根目录验账号密码 -> MKCOL /beary/（已存在即 405，
    /// 算成功）-> PROPFIND /beary/ 验列表。哪步都可能是 authFailed，
    /// 按第一步的错返回。
    static func testConnection(
        config: BearyWebDAVConfig,
        password: String,
        session: URLSession? = nil,
        completion: @escaping (Result<Void, BearyWebDAVTestError>) -> Void
    ) {
        guard config.isAddressValid, let baseURL = URL(string: config.address) else {
            completion(.failure(.notFound))
            return
        }
        let client = BearyWebDAVClient(baseURL: baseURL, username: config.account, password: password, session: session)
        client.propfind(path: "") { result in
            switch result {
            case .success:
                client.mkcol(path: "/beary") { mkcolResult in
                    switch mkcolResult {
                    case .success:
                        client.propfind(path: "/beary") { listResult in
                            switch listResult {
                            case .success:
                                completion(.success(()))
                            case .failure(let error):
                                completion(.failure(Self.testError(from: error)))
                            }
                        }
                    case .failure(let error):
                        completion(.failure(Self.testError(from: error)))
                    }
                }
            case .failure(let error):
                completion(.failure(Self.testError(from: error)))
            }
        }
    }

    private static func testError(from error: APIError) -> BearyWebDAVTestError {
        switch error {
        case .unauthorized:
            return .authFailed
        case .notFound:
            return .notFound
        case .network:
            return .unreachable
        case .http(let status, _):
            return .serverError(status)
        default:
            return .unreachable
        }
    }
}
