import Foundation

// ===== 同步加密旧数据解密兼容（2026-12-23 Li 定：云端加密去掉）=====
//
// 设置入口／开关／恢复码 UI 已全删，新写入一律明文，同步走
// iCloud 原生保护。本文件只保留解密读路径：曾开启加密的设备
// 本机钥匙串里还留着主密钥，CloudKit 里的旧密文记录／asset
// 靠它解回明文（引擎拉取后一次性迁移重写，见
// BearyCloudKitSync.reconcileLegacyEncryptionAfterPull）。
// 密钥不删：迁移没完成（或另一台设备还没迁）时删了就再也
// 解不开。容器格式与钥匙串以 BearySyncEncryptionContainer /
// BearySyncMasterKey 为准。
//
// 双读：无魔数按明文原样返回，有魔数解密。解不开（本机没
// 密钥／密钥对不上）时上层按坏条目保本机数据、绝不拿明文
// 覆盖云端密文，等有密钥的设备迁完。

enum BearySyncEncryption {

    /// 旧版开启标记（UserDefaults，默认关）。只读它判断本机
    /// 是否曾开启、要不要跑迁移；新版本不再写 true，迁移完成
    /// 后清掉。写入路径不再看它，恒明文。
    static let enabledDefaultsKey = "beary.sync.e2e.enabled"

    /// 本机是否曾开启过云端加密（旧标记还在）。
    static var legacyWasEnabled: Bool {
        UserDefaults.standard.bool(forKey: enabledDefaultsKey)
    }

    /// 迁移完成（云端无密文记录、启用标记已删）后清旧记账键。
    /// 主密钥留在钥匙串不动（见文件头）。
    static func clearLegacyEncryptionState() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: enabledDefaultsKey)
        defaults.removeObject(forKey: "beary.sync.e2e.cloudKeyID")
        defaults.removeObject(forKey: "beary.sync.e2e.rewriteRemaining")
        defaults.removeObject(forKey: "beary.sync.e2e.markerRemovalPending")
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

    static func invalidateCachedKey() {
        cacheLock.withLock { cachedKey = nil }
    }

    /// 主密钥（旧版钥匙串位置）；没有/读不到回 nil。
    /// 成功读缓存，失败不缓存。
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
            // 只记错误类型，不记密钥内容；无密钥时旧密文保持
            // 原样等有密钥的设备迁移，不静默当明文读。
            BearyLog.debug(tag: "BearySyncEncryption", message: "master key load failed: \(error)")
            return nil
        }
        guard let key else { return nil }
        cacheLock.withLock { cachedKey = key }
        return key
    }

    static func masterKeyData() -> Data? { masterKey()?.data }

    enum Failure: Error, Equatable {
        case keyMissing
        case keyMismatch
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

    // MARK: - 容器（旧格式，只解密）

    static func isEncrypted(_ data: Data) -> Bool {
        BearySyncEncryptionContainer.isEncrypted(data)
    }

    static func isEncryptedFile(at url: URL) -> Bool {
        (try? BearySyncEncryptionContainer.isEncryptedFile(at: url)) ?? false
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

    /// 双读：有魔数解密，无魔数按明文原样返回。
    static func decryptIfEncrypted(_ data: Data, logicalPath: String) throws -> Data {
        guard isEncrypted(data) else { return data }
        return try decrypt(data, logicalPath: logicalPath)
    }

    /// 文件双读解密：无魔数原样复制（明文媒体），有魔数解密。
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

    /// 解密失败映射成同步层错误：无密钥/密钥不符不是网络问题，
    /// 用 decoding 口径让上层按坏条目保本机数据、不覆盖云端。
    static func apiError(from error: Error, logicalPath: String) -> APIError {
        if let apiError = error as? APIError { return apiError }
        let reason: String
        switch error as? Failure {
        case .keyMissing:
            reason = "legacy encrypted sync data but this device has no key (\(logicalPath))"
        case .keyMismatch:
            reason = "legacy sync encryption key does not match the cloud data (\(logicalPath))"
        case .unsupportedVersion(let version):
            reason = "legacy sync encryption container version \(version) is not supported (\(logicalPath))"
        case .malformed, nil:
            reason = "legacy sync encryption container is malformed or tampered (\(logicalPath))"
        }
        return .decoding(DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: [], debugDescription: reason)))
    }
}
