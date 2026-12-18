import Foundation
import Security

// ===== 单账号会话 token 钥匙串保管库（2026-12-07 多账号切换去掉） =====
// 背景：App 是单 cookie 制（共享 HTTPCookieStorage 里唯一的 teddy_session），
// 一台设备只登一个号；当前账号的 token 在本设备另有一份可信副本，冷启动
// 凭它先立已登录态、再由后台 /me 校验。本文件就是这份副本的唯一出入口：
// - 只走 Keychain（kSecClassGenericPassword），不放 UserDefaults、不放明文文件；
// - 不可迁移（accessibleAfterFirstUnlockThisDeviceOnly），换设备不跟过去；
// - 库里恒一只：account = "beary.acct.<userId>"，存不同账号前先清旧号
//   （旧库若有多条，loadSingle 留最近一条、删其余）；
// - 只存 token 与展示用的名字/handle/邮箱/头像 URL，不存密码、验证码；
// - 头像只存 http(s) 链接，data: 内联图一律不存（旧号 /me 的 avatar 可能是
//   十几万字符的 data URL，塞钥匙串无收益；无链接时显示首字母占位，
//   与设置页账号行的回落口径一致）。
// 服务端会话本身不动：显式退出时才由 SessionManager 调登出接口清该会话，
// 401 只清当前用户态，不删保管库 token（见 SessionManager）。

struct BearyStoredAccount: Codable {
    var userId: Int
    var displayName: String?
    var handle: String?
    var email: String?
    var avatarURL: String?
    var token: String
    var tokenExpiresAtMs: Double?
    var savedAtMs: Double
    /// Plus 三字段快照（本地化批1止血）：冷启动恢复时回填 currentUser，
    /// 免得 /me 回包前 Plus 态未知、回收站按免费 30 天真删。旧记录无此
    /// 三键，解码走 decodeIfPresent 按 nil（未知）兼容。到期以 plusUntil
    /// 为准（恢复时已过期按非 Plus 回填，见 SessionManager）。
    var plus: Bool? = nil
    var plusUntil: Int? = nil
    var plusFree: Bool? = nil
    /// Plus 快照保存时刻（毫秒）：只在三字段有新值落盘时刷新，
    /// 三字段全 nil 的未知态 save 不覆盖旧快照、也不刷新本值。
    var plusSavedAtMs: Double? = nil

    /// r25-7：Keychain 删除失败后置旗——凭据删不掉、账号无法移除，
    /// 冷启动不再把它当有效账号；下次 save 成功重建记录时清掉标记（自愈）。
    /// 注意：合成 Codable 对缺键的非可选属性直接抛错，不会用默认值兜底，
    /// 故 r25-7 之前存的旧记录（无此键）须走下方自定义 init(from:) 兼容。
    var unrecoverable: Bool = false

    /// 账号行展示名：显示名 → 邮箱前缀 → @handle → ID。
    var displayTitle: String {
        if let name = displayName, !name.isEmpty { return name }
        if let email = email, !email.isEmpty {
            let prefix = email.components(separatedBy: "@").first ?? ""
            if !prefix.isEmpty { return prefix }
        }
        if let handle = handle, !handle.isEmpty { return "@" + handle }
        return "ID \(userId)"
    }
}

extension BearyStoredAccount {
    /// 自定义解码：除 unrecoverable 外与合成逻辑一致；unrecoverable 缺键时
    /// 按 false 解码，兼容 r25-7 之前存的旧记录。放 extension 而非 struct 内，
    /// 以免自定义 init 压掉 save() 在用的成员逐项构造器。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        userId = try container.decode(Int.self, forKey: .userId)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName)
        handle = try container.decodeIfPresent(String.self, forKey: .handle)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        avatarURL = try container.decodeIfPresent(String.self, forKey: .avatarURL)
        token = try container.decode(String.self, forKey: .token)
        tokenExpiresAtMs = try container.decodeIfPresent(Double.self, forKey: .tokenExpiresAtMs)
        savedAtMs = try container.decode(Double.self, forKey: .savedAtMs)
        plus = try container.decodeIfPresent(Bool.self, forKey: .plus)
        plusUntil = try container.decodeIfPresent(Int.self, forKey: .plusUntil)
        plusFree = try container.decodeIfPresent(Bool.self, forKey: .plusFree)
        plusSavedAtMs = try container.decodeIfPresent(Double.self, forKey: .plusSavedAtMs)
        unrecoverable = try container.decodeIfPresent(Bool.self, forKey: .unrecoverable) ?? false
    }
}

final class BearyAccountVault {
    static let shared = BearyAccountVault()

    private let service = "com.teddyhn.beary.account-vault"
    private let prefix = "beary.acct."

    private init() {}

    private func accountName(for userId: Int) -> String {
        return prefix + String(userId)
    }

    private func userId(from accountName: String) -> Int? {
        guard accountName.hasPrefix(prefix) else { return nil }
        return Int(accountName.dropFirst(prefix.count))
    }

    /// 保存或更新当前账号（单账号槽位：存不同 userId 前先清其他账号，
    /// 库里恒一只；已存在时保留首次保存顺序与旧过期时间，
    /// 除非本次显式传了新的过期时间）。
    @discardableResult
    func save(user: MeUser, token: String, tokenExpiresAtMs: Double? = nil) -> Bool {
        guard let userId = user.id, !token.isEmpty else { return false }
        removeAllAccounts(except: userId)
        let nowMs = Date().timeIntervalSince1970 * 1000
        var stored = BearyStoredAccount(
            userId: userId,
            displayName: user.displayName,
            handle: user.handle,
            email: user.email,
            avatarURL: Self.storableAvatarURL(user.avatar),
            token: token,
            tokenExpiresAtMs: tokenExpiresAtMs,
            savedAtMs: nowMs,
            plus: user.plus,
            plusUntil: user.plusUntil,
            plusFree: user.plusFree,
            plusSavedAtMs: (user.plus == nil && user.plusUntil == nil && user.plusFree == nil) ? nil : nowMs
        )
        var existingStored: BearyStoredAccount?
        if let existing = load(userId: userId) {
            stored.savedAtMs = existing.savedAtMs
            if tokenExpiresAtMs == nil {
                stored.tokenExpiresAtMs = existing.tokenExpiresAtMs
            }
            // Plus 三字段全 nil 是未知态（冷启动恢复态编辑资料等路径的
            // snapshot 即属此类），不是已确认非 Plus：保留旧快照与保存
            // 时刻，不拿未知覆盖已知。任一字段有值即权威新值，整组替换。
            if user.plus == nil, user.plusUntil == nil, user.plusFree == nil {
                stored.plus = existing.plus
                stored.plusUntil = existing.plusUntil
                stored.plusFree = existing.plusFree
                stored.plusSavedAtMs = existing.plusSavedAtMs
            } else if existing.plus == stored.plus,
                      existing.plusUntil == stored.plusUntil,
                      existing.plusFree == stored.plusFree {
                // 三字段未变：保存时刻不刷新，与下方跳过写盘口径对齐。
                stored.plusSavedAtMs = existing.plusSavedAtMs
            }
            existingStored = existing
        }
        // 内容不变的重复 save（每次 /me 成功的 snapshotCurrentAccount
        // 即属此类）直接跳过写盘：写盘后字节与现存完全一致（savedAtMs
        // 与旧过期时间均已按合并规则对齐），跳过不改变库内任何内容，
        // 只省一次 SecItemUpdate。
        if let existing = existingStored,
           existing.displayName == stored.displayName,
           existing.handle == stored.handle,
           existing.email == stored.email,
           existing.avatarURL == stored.avatarURL,
           existing.token == stored.token,
           existing.tokenExpiresAtMs == stored.tokenExpiresAtMs,
           existing.plus == stored.plus,
           existing.plusUntil == stored.plusUntil,
           existing.plusFree == stored.plusFree,
           existing.plusSavedAtMs == stored.plusSavedAtMs,
           existing.unrecoverable == stored.unrecoverable {
            return true
        }
        guard let data = try? JSONEncoder().encode(stored) else { return false }
        let name = accountName(for: userId)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return true
        }
        if addStatus == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return false
    }

    /// 单账号守门：删掉除指定账号外的全部保管库项（换号登录／旧库迁移时用）。
    private func removeAllAccounts(except userId: Int) {
        for account in storedAccounts() where account.userId != userId {
            _ = remove(userId: account.userId)
        }
    }

    /// r25-7：删除失败时把该凭据标记为不可恢复（冷启动不再把它当有效账号）。
    /// 成功返回 true；下次 save 成功重建记录时清掉标记（自愈）。
    func markUnrecoverable(userId: Int) -> Bool {
        guard var stored = load(userId: userId) else { return false }
        stored.unrecoverable = true
        guard let data = try? JSONEncoder().encode(stored) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName(for: userId),
        ]
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess {
            return true
        }
        return false
    }

    func load(userId: Int) -> BearyStoredAccount? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName(for: userId),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(BearyStoredAccount.self, from: data) else {
            return nil
        }
        return stored
    }

    /// 库里唯一的账号：旧库若有多条（多账号时期留下），留最近保存的一条、
    /// 删其余，再返回；无账号时返回 nil。
    func loadSingle() -> BearyStoredAccount? {
        let accounts = storedAccounts()
        guard !accounts.isEmpty else { return nil }
        guard let latest = accounts.max(by: { $0.savedAtMs < $1.savedAtMs }) else { return nil }
        for account in accounts where account.userId != latest.userId {
            _ = remove(userId: account.userId)
        }
        return latest
    }

    /// 库内全部账号项（按首次保存顺序），仅供 loadSingle 与换号清理内部用。
    private func storedAccounts() -> [BearyStoredAccount] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else {
            return []
        }
        var accounts: [BearyStoredAccount] = []
        for item in list {
            guard let name = item[kSecAttrAccount as String] as? String,
                  userId(from: name) != nil,
                  let data = item[kSecValueData as String] as? Data,
                  let stored = try? JSONDecoder().decode(BearyStoredAccount.self, from: data) else {
                continue
            }
            accounts.append(stored)
        }
        accounts.sort { $0.savedAtMs < $1.savedAtMs }
        return accounts
    }

    @discardableResult
    func remove(userId: Int) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: accountName(for: userId),
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// 邮箱打码：只留 local 部分首字符与域名，如 a***@gmail.com；无邮箱时回 "–"。
    static func maskedEmail(_ email: String?) -> String {
        guard let email = email, !email.isEmpty else { return "–" }
        let parts = email.components(separatedBy: "@")
        guard parts.count == 2, let first = parts.first, !first.isEmpty else { return email }
        return String(first.prefix(1)) + "***@" + parts[1]
    }

    private static func storableAvatarURL(_ avatar: String?) -> String? {
        guard let avatar = avatar, !avatar.isEmpty else { return nil }
        if avatar.hasPrefix("data:") { return nil }
        if avatar.hasPrefix("http://") || avatar.hasPrefix("https://") { return avatar }
        return nil
    }
}

// MARK: - 登出待发队列（数据同步审阅 #8）

/// 待发登出项：本地 token 已丢弃、服务端会话尚未注销的登出请求。
/// 存一份 JSON 数组，单条 Keychain 项（与账号项同 service，
/// account = "beary.pending-logout"；账号枚举只认 beary.acct. 前缀，
/// 不会把它当账号读出）。
struct BearyPendingLogout: Codable {
    var userId: Int
    var token: String
    var enqueuedAtMs: Int
    var attempts: Int
}

/// 登出队列：本地 token 无论如何丢弃（批次“不回滚”不动），登出请求
/// 进持久队列无限重试（退避，不紧循环），下次启动／回前台补发。
/// 补发走 logoutWithToken（401 算成功）；成功撤条，失败记 attempts
/// 并按退避排下一次。单链串行：同一时刻最多一条在途、一个重试计时器。
enum BearyLogoutQueue {
    private static let service = "com.teddyhn.beary.account-vault"
    private static let itemAccount = "beary.pending-logout"
    /// 退避秒数：首次失败 5s、之后 15s／30s／60s、300s 封顶。
    private static let backoffSeconds = [5, 15, 30, 60, 300]
    private static var flushing = false
    private static var retryWorkItem: DispatchWorkItem?

    /// 入队（按 userId 去重，同一账号只留最新 token，attempts 归零）；
    /// 入队即试发一次。
    static func enqueue(userId: Int, token: String) {
        guard !token.isEmpty else { return }
        var list = loadAll()
        list.removeAll { $0.userId == userId }
        list.append(BearyPendingLogout(userId: userId, token: token, enqueuedAtMs: Int(Date().timeIntervalSince1970 * 1000), attempts: 0))
        saveAll(list)
        flush()
    }

    /// 撤条（本次登出请求落定成功时调；失败不撤，留待重试）。
    static func remove(userId: Int) {
        var list = loadAll()
        list.removeAll { $0.userId == userId }
        saveAll(list)
    }

    /// 补发：队首逐条发 logoutWithToken；成功撤条并继续下一条；
    /// 失败记 attempts、按退避排重试并停链（服务端／网络同因，
    /// 后面的大概率同样失败，不紧循环）。
    static func flush() {
        guard !flushing else { return }
        guard let first = loadAll().first else { return }
        flushing = true
        BearyAPI.shared.logoutWithToken(first.token) { result in
            DispatchQueue.main.async {
                flushing = false
                switch result {
                case .success:
                    remove(userId: first.userId)
                    flush()
                case .failure:
                    var list = loadAll()
                    if let index = list.firstIndex(where: { $0.userId == first.userId }) {
                        let delay = backoffSeconds[min(list[index].attempts, backoffSeconds.count - 1)]
                        list[index].attempts += 1
                        saveAll(list)
                        scheduleRetry(after: delay)
                    }
                }
            }
        }
    }

    private static func scheduleRetry(after delaySeconds: Int) {
        retryWorkItem?.cancel()
        let workItem = DispatchWorkItem { flush() }
        retryWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(delaySeconds), execute: workItem)
    }

    private static func loadAll() -> [BearyPendingLogout] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: itemAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let list = try? JSONDecoder().decode([BearyPendingLogout].self, from: data) else {
            return []
        }
        return list
    }

    private static func saveAll(_ list: [BearyPendingLogout]) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: itemAccount,
        ]
        if list.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                // 删不掉就覆写成空数组，旧 token 不留在钥匙串里。
                if let empty = try? JSONEncoder().encode([BearyPendingLogout]()) {
                    let attrs: [String: Any] = [kSecValueData as String: empty]
                    let update = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
                    if update != errSecSuccess {
                        BearyLog.debug(tag: "BearyLogoutQueue", message: "pending logout clear failed: \(status)/\(update)")
                    }
                }
            }
            return
        }
        guard let data = try? JSONEncoder().encode(list) else { return }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if addStatus == errSecSuccess { return }
        if addStatus == errSecDuplicateItem {
            let update = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if update != errSecSuccess {
                BearyLog.debug(tag: "BearyLogoutQueue", message: "pending logout save failed: \(update)")
            }
        } else if addStatus != errSecSuccess {
            BearyLog.debug(tag: "BearyLogoutQueue", message: "pending logout add failed: \(addStatus)")
        }
    }
}
