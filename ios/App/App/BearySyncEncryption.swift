import Foundation

// ===== 同步端到端加密：transport 接入 =====
//
// 容器格式与钥匙串以 BearySyncEncryptionContainer /
// BearySyncMasterKey 为准，本文件只是 transport 侧薄封装：开关、
// 密钥读取与错误映射，不再自带第二套容器。iCloud 载荷上传前
// 加密、下载后解密；局域网已是配对密钥 TLS，不动。
//
// 双读：无魔数按旧明文原样返回，有魔数解密。D21（2026-12-20
// Li 批准）：开启后引擎全量重写云端存量明文为密文并计数明示，
// 云端留启用标记（Setting 记录，见 BearyCloudKitRecord）；新机
// 拉到标记（或任一密文记录）即采纳开启态进待恢复，未恢复前
// 写门拦截、绝不写明文。开启但本机没有密钥时写直接失败。

extension Notification.Name {
    /// 加密状态变化（开启／关闭／导入恢复码／引擎采纳云端标记／
    /// 存量重写进度）：同步页与管理页据此刷新。定义放核心文件，
    /// BearyCoreTests 只编本文件、不编设置页 VC。
    static let bearySyncEncryptionStateDidChange =
        Notification.Name("bearySyncEncryptionStateDidChange")
}

enum BearySyncEncryption {

    /// 开启标记（UserDefaults，默认关）。开启是用户主动动作
    /// （片 4 设置页流程写此键）；本片只读它决定写密文还是明文。
    static let enabledDefaultsKey = "beary.sync.e2e.enabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    // MARK: - D21 云端标记采纳与存量重写进度（本机记账）
    /// 状态变化广播恒回主线程：引擎在后台采纳标记／报重写进度，
    /// 观察者收到通知直接重建界面，后台发会动 Auto Layout 闪退
    /// （与设置页控制器 refreshState 同口径）。
    static func postStateDidChange() {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .bearySyncEncryptionStateDidChange, object: nil)
        }
    }


    /// 云端启用标记里带的密钥标识（keyID 十六进制）。新机据此
    /// 校验输入的恢复码是不是云端那把钥匙；不是密钥本身。
    private static let cloudKeyIDDefaultsKey = "beary.sync.e2e.cloudKeyID"
    /// 存量重写剩余条数；无存值 = 尚未扫描（开启后待确认）。
    private static let rewriteRemainingDefaultsKey = "beary.sync.e2e.rewriteRemaining"
    /// 本机已关闭、待引擎删云端启用标记。
    private static let markerRemovalDefaultsKey = "beary.sync.e2e.markerRemovalPending"

    static var cloudKeyIDHex: String? {
        get { UserDefaults.standard.string(forKey: cloudKeyIDDefaultsKey) }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue, forKey: cloudKeyIDDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: cloudKeyIDDefaultsKey)
            }
        }
    }

    /// nil = 还没扫过云端存量（状态明示「加密中」不报假完成）。
    static var rewriteRemainingCount: Int? {
        UserDefaults.standard.object(forKey: rewriteRemainingDefaultsKey) as? Int
    }

    static var markerRemovalPending: Bool {
        get { UserDefaults.standard.bool(forKey: markerRemovalDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: markerRemovalDefaultsKey) }
    }

    /// 开启／导入恢复码后调用：存量待扫待重写，计数回到未知，
    /// 等引擎下一轮拉取后报真实剩余条数。
    static func markRewritePending() {
        UserDefaults.standard.removeObject(forKey: rewriteRemainingDefaultsKey)
    }

    /// 引擎扫描／重写后更新剩余条数并通知设置页刷新。
    static func updateRewriteRemainingCount(_ count: Int) {
        let clamped = max(0, count)
        guard rewriteRemainingCount != clamped else { return }
        UserDefaults.standard.set(clamped, forKey: rewriteRemainingDefaultsKey)
        postStateDidChange()
    }

    /// 拉到云端启用标记（或任一密文记录）时采纳开启态：本机
    /// 原先显示未开启的新机由此进待恢复（无密钥）或已开启
    /// （钥匙串已同步到），未恢复前写门拦截明文。返回是否
    /// 发生了状态变化（调用方据此清掉待发明文记录）。
    @discardableResult
    static func noteCloudEncryptionDetected(keyIDHex: String?) -> Bool {
        var changed = false
        if !isEnabled {
            isEnabled = true
            changed = true
        }
        if let keyIDHex, !keyIDHex.isEmpty, cloudKeyIDHex != keyIDHex {
            cloudKeyIDHex = keyIDHex
            changed = true
        }
        if changed {
            postStateDidChange()
        }
        return changed
    }

    /// 本机密钥与云端标记的 keyID 对不上：云端存量是另一把
    /// 钥匙加密的。本机按待恢复对待，写门拦截（拿错钥匙写
    /// 云端会让原设备也解不开），等输入对的恢复码。
    static var cloudKeyMismatch: Bool {
        guard let expected = cloudKeyIDHex, !expected.isEmpty,
              let key = masterKey() else { return false }
        return key.keyIDHex != expected
    }

    /// 测试注入：非 nil 时主密钥从它读（CI 宿主无签名、钥匙串
    /// 拒写）。生产恒 nil。
    private static let testKeyLock = NSLock()
    private static var _testKeyData: Data?
    static var testKeyData: Data? {
        get { testKeyLock.withLock { _testKeyData } }
        set {
            testKeyLock.withLock { _testKeyData = newValue }
            invalidateCachedKey()
        }
    }

    private static let cacheLock = NSLock()
    private static var cachedKey: BearySyncMasterKey?

    /// 换密钥/导入恢复码后调此清缓存，下次读重新取钥匙串。
    static func invalidateCachedKey() {
        cacheLock.withLock { cachedKey = nil }
    }

    /// 主密钥（片 1 钥匙串位置）；没有/读不到回 nil。
    /// 成功读缓存，失败不缓存（恢复码刚导入即可用）。
    static func masterKey() -> BearySyncMasterKey? {
        if let testKeyData {
            return BearySyncMasterKey(data: testKeyData)
        }
        if let cached = cacheLock.withLock({ cachedKey }) {
            return cached
        }
        let key: BearySyncMasterKey?
        do {
            key = try BearySyncMasterKey.loadFromKeychain()
        } catch {
            // 读不到与没建过分开记：只记错误类型，不记密钥内容；
            // isReadyToWrite 仍按无密钥拦写，不静默降明文。
            BearyLog.debug(tag: "BearySyncEncryption", message: "master key load failed: \(error)")
            return nil
        }
        guard let key else { return nil }
        cacheLock.withLock { cachedKey = key }
        return key
    }

    static func masterKeyData() -> Data? { masterKey()?.data }

    /// 开启且密钥在位才允许写；未开启恒 true（明文照旧）。
    static var isReadyToWrite: Bool {
        !isEnabled || masterKey() != nil
    }

    static func keyID(forKeyData keyData: Data) -> Data {
        BearySyncMasterKey(data: keyData)?.keyID ?? Data()
    }

    enum Failure: Error, Equatable {
        case keyMissing
        case keyMismatch
        /// 开启后待发集里混有开启前建的明文记录：拦下不发，
        /// 等各腿按密文重建／存量重写覆盖，绝不把明文冲上云。
        case plaintextBlocked
        case malformed
        case unsupportedVersion(UInt8)
    }

    private static func requireKey() throws -> BearySyncMasterKey {
        guard let key = masterKey() else { throw Failure.keyMissing }
        return key
    }

    private static func map(_ error: Error) -> Error {
        switch error as? BearySyncEncryptionContainer.ContainerError {
        case .keyMismatch:
            return Failure.keyMismatch
        case .unsupportedVersion(let version):
            return Failure.unsupportedVersion(version)
        case .notEncrypted, .malformed, .authenticationFailed,
             .truncated, .ioFailed, .fileNameTooLong, nil:
            return Failure.malformed
        }
    }

    // MARK: - 容器（片 1 格式）

    static func isEncrypted(_ data: Data) -> Bool {
        BearySyncEncryptionContainer.isEncrypted(data)
    }

    static func isEncryptedFile(at url: URL) -> Bool {
        (try? BearySyncEncryptionContainer.isEncryptedFile(at: url)) ?? false
    }

    static func encrypt(_ data: Data, logicalPath: String) throws -> Data {
        do {
            return try BearySyncEncryptionContainer.encrypt(
                data, key: requireKey(), logicalPath: logicalPath)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw map(error)
        }
    }

    static func decrypt(_ data: Data, logicalPath: String) throws -> Data {
        do {
            return try BearySyncEncryptionContainer.decrypt(
                data, key: requireKey(), logicalPath: logicalPath)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw map(error)
        }
    }

    /// 双读：有魔数解密，无魔数按旧明文原样返回。
    static func decryptIfEncrypted(_ data: Data, logicalPath: String) throws -> Data {
        guard isEncrypted(data) else { return data }
        return try decrypt(data, logicalPath: logicalPath)
    }

    /// 上传口：开启才加密，未开启原样返回。
    static func encryptForUpload(_ data: Data, logicalPath: String) throws -> Data {
        guard isEnabled else { return data }
        return try encrypt(data, logicalPath: logicalPath)
    }

    // MARK: - 文件流式加解密（大媒体，片 1 分块格式）

    static func encryptFile(at source: URL, to destination: URL,
                            logicalPath: String) throws {
        do {
            try BearySyncEncryptionContainer.encryptFile(
                at: source, to: destination,
                key: requireKey(), logicalPath: logicalPath)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw map(error)
        }
    }

    /// 文件双读解密：无魔数原样复制（旧明文媒体），有魔数解密。
    /// 失败时目标文件不留半成品。
    static func decryptFileIfEncrypted(at source: URL, to destination: URL,
                                       logicalPath: String) throws {
        guard isEncryptedFile(at: source) else {
            // 先拷到同目录临时文件再原子替换：中途失败不丢旧目标。
            let staging = destination.deletingLastPathComponent()
                .appendingPathComponent(".beary-stage-\(UUID().uuidString)")
            do {
                try FileManager.default.copyItem(at: source, to: staging)
                try FileManager.replaceItemOrMove(at: staging, to: destination)
            } catch {
                try? FileManager.default.removeItem(at: staging)
                throw error
            }
            return
        }
        do {
            try BearySyncEncryptionContainer.decryptFile(
                at: source, to: destination,
                key: requireKey(), logicalPath: logicalPath)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            if let failure = error as? Failure { throw failure }
            throw map(error)
        }
    }

    /// 加密失败映射成同步层错误：无密钥/密钥不符不是网络问题，
    /// 用 decoding 口径让上层按坏条目保本机数据、不静默重试明文。
    static func apiError(from error: Error, logicalPath: String) -> APIError {
        if let apiError = error as? APIError { return apiError }
        let reason: String
        switch error as? Failure {
        case .keyMissing:
            reason = "sync encryption is on but this device has no key (\(logicalPath))"
        case .keyMismatch:
            reason = "sync encryption key does not match the cloud data (\(logicalPath))"
        case .plaintextBlocked:
            reason = "sync encryption is on but a pending record is still plaintext (\(logicalPath))"
        case .unsupportedVersion(let version):
            reason = "sync encryption container version \(version) is not supported (\(logicalPath))"
        case .malformed, nil:
            reason = "sync encryption container is malformed or tampered (\(logicalPath))"
        }
        return .decoding(DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: [], debugDescription: reason)))
    }
}
