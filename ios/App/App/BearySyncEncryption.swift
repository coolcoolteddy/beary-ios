import Foundation

// ===== 同步端到端加密片2/4：三路 transport 接入（对齐集成版）=====
//
// 容器格式与钥匙串以片 1 为准（BearySyncEncryptionContainer /
// BearySyncMasterKey），本文件只是 transport 侧薄封装：开关、
// 密钥读取、错误映射与文件路装饰器，不再自带第二套容器。
// iCloud / WebDAV / Dropbox 三路载荷上传前加密、下载后解密；
// 局域网已是配对密钥 TLS，不动。
//
// 双读：无魔数按旧明文原样返回（迁移期兼容，片 3 把存量明文
// 逐个加密替换）；开启但本机没有密钥时写直接失败、绝不回落
// 明文；未开启且云端明文时行为与现行完全一致。

enum BearySyncEncryption {

    /// 开启标记（UserDefaults，默认关）。开启是用户主动动作
    /// （片 4 设置页流程写此键）；本片只读它决定写密文还是明文。
    static let enabledDefaultsKey = "beary.sync.e2e.enabled"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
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
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try FileManager.default.moveItem(at: staging, to: destination)
                }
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
        case .unsupportedVersion(let version):
            reason = "sync encryption container version \(version) is not supported (\(logicalPath))"
        case .malformed, nil:
            reason = "sync encryption container is malformed or tampered (\(logicalPath))"
        }
        return .decoding(DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: [], debugDescription: reason)))
    }
}

// MARK: - 文件路装饰器（WebDAV / Dropbox 共用引擎的唯一客户端口）

/// 包住 BearyRemoteFileClient：put/putFile 上传前加密，get/download
/// 下载后解密（双读明文），propfind/delete/mkcol 透传。引擎所有
/// 载荷都经这一口，不留明文旁路。文件名仍是现行布局（按名列举
/// 是引擎的增量同步前提）；文件名加密须等清单感知列举落地，
/// 本片只加密载荷。AAD 绑云端路径，文件换位即解不开。
final class BearyEncryptingRemoteFileClient: BearyRemoteFileClient {

    let underlying: BearyRemoteFileClient

    init(underlying: BearyRemoteFileClient) {
        self.underlying = underlying
    }

    func propfind(path: String,
                  completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        underlying.propfind(path: path, completion: completion)
    }

    func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void) {
        underlying.get(path: path) { result in
            switch result {
            case .success(let data):
                do {
                    completion(.success(try BearySyncEncryption.decryptIfEncrypted(
                        data, logicalPath: path)))
                } catch {
                    completion(.failure(BearySyncEncryption.apiError(
                        from: error, logicalPath: path)))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void) {
        underlying.download(path: path) { result in
            switch result {
            case .success(let tempURL):
                guard BearySyncEncryption.isEncryptedFile(at: tempURL) else {
                    completion(.success(tempURL))
                    return
                }
                let plainURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beary-enc-\(UUID().uuidString)")
                do {
                    try BearySyncEncryption.decryptFileIfEncrypted(
                        at: tempURL, to: plainURL, logicalPath: path)
                    // 明文临时文件设完整文件保护，锁屏后不可读。
                    try? FileManager.default.setAttributes(
                        [.protectionKey: FileProtectionType.complete],
                        ofItemAtPath: plainURL.path)
                    try? FileManager.default.removeItem(at: tempURL)
                    completion(.success(plainURL))
                } catch {
                    try? FileManager.default.removeItem(at: tempURL)
                    try? FileManager.default.removeItem(at: plainURL)
                    completion(.failure(BearySyncEncryption.apiError(
                        from: error, logicalPath: path)))
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func put(path: String, data: Data, mimeType: String,
             progress: ((Int64, Int64) -> Void)?,
             completion: @escaping (Result<String?, APIError>) -> Void) {
        let payload: Data
        do {
            payload = try BearySyncEncryption.encryptForUpload(data, logicalPath: path)
        } catch {
            completion(.failure(BearySyncEncryption.apiError(
                from: error, logicalPath: path)))
            return
        }
        underlying.put(path: path, data: payload, mimeType: mimeType,
                       progress: progress, completion: completion)
    }

    func putFile(path: String, fileURL: URL, mimeType: String,
                 progress: ((Int64, Int64) -> Void)?,
                 completion: @escaping (Result<String?, APIError>) -> Void) {
        guard BearySyncEncryption.isEnabled else {
            underlying.putFile(path: path, fileURL: fileURL, mimeType: mimeType,
                               progress: progress, completion: completion)
            return
        }
        let cipherURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-\(UUID().uuidString)")
        do {
            try BearySyncEncryption.encryptFile(
                at: fileURL, to: cipherURL, logicalPath: path)
        } catch {
            try? FileManager.default.removeItem(at: cipherURL)
            completion(.failure(BearySyncEncryption.apiError(
                from: error, logicalPath: path)))
            return
        }
        underlying.putFile(path: path, fileURL: cipherURL, mimeType: mimeType,
                           progress: progress) { result in
            try? FileManager.default.removeItem(at: cipherURL)
            completion(result)
        }
    }

    func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        underlying.delete(path: path, completion: completion)
    }

    func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        underlying.mkcol(path: path, completion: completion)
    }
}
