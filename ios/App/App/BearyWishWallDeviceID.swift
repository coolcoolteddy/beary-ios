import Foundation

/// 许愿墙匿名设备 id（原生版，2026-12-08）。
/// 与网页版／WKWebView 版同款语义：随机 UUID，只用来认匿名票，不绑账号、不走 Plus 门。
/// 存 Keychain（卸载保留），不走 UserDefaults。
/// 断代已接受（Li 2026-12-08 定）：原生是第三个设备 id，之前在网页／WKWebView 里
/// 投过的票在原生里认不出来、能重复投一次，不做 JS 迁移。
enum BearyWishWallDeviceID {
    private static let service = "com.teddyhn.beary.wishwall-device-id"
    private static let account = "device-id"

    /// 本次启动内缓存：钥匙串保存失败时 ID 也不在同进程内变化，
    /// 匿名票认领稳定；下次启动再重试落盘。
    private static var cached: String?
    private static let lock = NSLock()

    static var shared: String {
        lock.lock()
        defer { lock.unlock() }
        if let cached { return cached }
        if let existing = load(), !existing.isEmpty {
            cached = existing
            return existing
        }
        let fresh = UUID().uuidString
        _ = save(fresh)
        cached = fresh
        return fresh
    }

    private static func load() -> String? {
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
              let id = String(data: data, encoding: .utf8),
              !id.isEmpty else {
            return nil
        }
        return id
    }

    @discardableResult
    private static func save(_ id: String) -> Bool {
        guard let data = id.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil) == errSecSuccess {
            return true
        }
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
    }
}
