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
// 文件名加密（2026-12-19 补）：文件路云端文件名换确定性密文
// 名（分桶保留），旧明文名双读/双删、迁移改名；恢复码流程与
// 载荷格式不变。iCloud 无文件名，recordName 不动。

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

    // MARK: - 文件名加密映射（云端路径口径）

    /// 逻辑云端路径 -> 密文云端路径。回 nil 只剩透传情形：
    /// 未开启/没钥匙/非 /Beary 路径（加密关行为不变；没钥匙时
    /// 旧明文名照常双读，密文名列举在装饰器侧 fail-closed），
    /// 以及已识别的清单名、/Beary 根与分桶目录本身。
    /// 已开启且有钥匙时，/Beary 下未知布局（容器原样返回的
    /// 非分桶路径、空段/首尾斜杠等非规范路径）与已识别分桶
    /// 但文件名加密失败一律回空串哨兵：调用方必须整轮失败，
    /// 绝不回落明文名读写删（见容器 remotePath）。
    static func remoteCloudPath(forLogicalCloudPath path: String) -> String? {
        guard isEnabled, let key = masterKey() else { return nil }
        if path == "/Beary" { return nil }
        guard path.hasPrefix("/Beary/") else { return nil }
        let relative = String(path.dropFirst("/Beary/".count))
        if relative.isEmpty
            || relative == BearySyncEncryptionContainer.manifestRelativePath {
            return nil
        }
        let segments = relative
            .split(separator: "/", omittingEmptySubsequences: false)
            .map(String.init)
        let buckets = BearySyncEncryptionContainer.fileNameBuckets
        // 分桶目录本身（可带尾斜杠）透传供列举/建目录。
        if segments.count == 1, buckets.contains(segments[0]) {
            return nil
        }
        if segments.count == 2, segments[1].isEmpty,
           buckets.contains(segments[0]) {
            return nil
        }
        // 空段（含首尾斜杠）与 . / .. 段是非规范路径，不猜。
        guard !segments.contains(where: {
            $0.isEmpty || $0 == "." || $0 == ".."
        }) else { return "" }
        let mapped = BearySyncEncryptionContainer.remotePath(
            forLogicalPath: relative, key: key)
        if mapped.isEmpty { return "" }
        // 容器原样返回只剩未知布局（清单/分桶目录已在上面
        // 透传）：回哨兵整轮失败，不按明文名回落。
        guard mapped != relative else { return "" }
        return "/Beary/" + mapped
    }

    /// 云端 href（可能带服务端前缀）-> 相对 /Beary 根的路径。
    /// 服务端前缀本身可能含 /Beary/（如用户把根目录建在
    /// /home/Beary/ 下），首次匹配会切错、把桶根密文目录看
    /// 漏、无钥匙 fail-closed 被绕过；故逐个候选都看，只认
    /// 余下部分以已知分桶/profile-assets.json 开头（或为空，
    /// 即根目录本身）的那个，多个合格取最后一个（最靠里
    /// 的才是配置根）。都不合格回 nil，调用方按未知布局
    /// fail-closed，不猜。
    static func relativePath(fromHref href: String) -> String? {
        var decoded = href.removingPercentEncoding ?? href
        if decoded.count > 1, decoded.hasSuffix("/") {
            decoded.removeLast()
        }
        func isPlausible(_ rest: String) -> Bool {
            if rest.isEmpty || rest == "profile-assets.json" { return true }
            guard let first = rest.split(separator: "/").first else {
                return false
            }
            return BearySyncEncryptionContainer.fileNameBuckets
                .contains(String(first))
        }
        // 已是相对路径（entries/... 或 Beary/entries/...）。
        if !decoded.hasPrefix("/") {
            if isPlausible(decoded) { return decoded }
            if decoded.hasPrefix("Beary/") {
                let rest = String(decoded.dropFirst("Beary/".count))
                if isPlausible(rest) { return rest }
            }
        }
        var best: String?
        var searchStart = decoded.startIndex
        while let range = decoded.range(
            of: "/Beary/", range: searchStart..<decoded.endIndex) {
            let rest = String(decoded[range.upperBound...])
            if isPlausible(rest) { best = rest }
            searchStart = decoded.index(after: range.lowerBound)
        }
        if best == nil, decoded == "/Beary" || decoded.hasSuffix("/Beary") {
            return ""
        }
        return best
    }

    /// 云端 href（可能带服务端前缀）-> 逻辑相对路径；旧明文名
    /// 原样、密文名反解、异钥匙密文名回 nil。
    static func logicalRelativePath(forRemoteHref href: String) -> String? {
        guard let key = masterKey(),
              let relative = relativePath(fromHref: href) else { return nil }
        return BearySyncEncryptionContainer.logicalPath(
            forRemotePath: relative, key: key)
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

/// 包住 BearyRemoteFileClient：put/putFile 上传前加密载荷并把
/// 文件名换成确定性密文名，get/download 与列举同口径取
/// mtime 新者、404 回落另一份（混版本双读），propfind 把密文名列举翻译回引擎
/// 熟悉的 entries/yyyy-MM/id.json 布局，delete 密文名与旧明文
/// 名双删。加密关（或没钥匙）时原样透传，行为与现行一致；
/// 没钥匙但云端已有密文名时列举 fail-closed，免引擎拿残缺
/// 清单做删除判定。AAD 绑逻辑路径不变，文件换位即解不开。
///
/// 混版本口径：旧版列举只认 .json，密文名被忽略、不删；旧版
/// 可能重推明文名副本，新版列举按 id 合并、mtime 新者为读份，
/// 删除双删，迁移续跑再把明文名收敛成密文名。旧版删帖只删
/// 明文名，密文副本会在新版复活该篇——开启加密的放行口径
/// 与载荷加密一致（用户确认后开启），不在此另设门。
final class BearyEncryptingRemoteFileClient: BearyRemoteFileClient {

    let underlying: BearyRemoteFileClient

    /// 单目录列举上限（与引擎 propfindCap 同口径）：达到即
    /// 可能截断，整轮失败，绝不返回残缺清单。
    private static let listingCap = 750
    /// 根列举快照有效期：引擎一轮先列桶根再列各年月分片，
    /// 分片列举复用快照免重复枚举 32 个哈希子目录。
    private static let snapshotTTL: TimeInterval = 60

    private struct BucketSnapshot {
        var takenAt: Date
        var rootResources: [BearyWebDAVResource]
        var shardFiles: [String: [BearyWebDAVResource]]
    }

    private let lock = NSLock()
    private var snapshots: [String: BucketSnapshot] = [:]
    private var ensuredParents: Set<String> = []

    init(underlying: BearyRemoteFileClient) {
        self.underlying = underlying
    }

    private func invalidateSnapshots() {
        lock.withLock { snapshots.removeAll() }
    }

    // MARK: 路径判定

    /// entries/trash 桶根或年月分片目录（引擎列举口径）。
    private func bucketListing(_ path: String) -> (bucket: String, shard: String?)? {
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2 || parts.count == 3,
              parts[0] == "Beary",
              parts[1] == "entries" || parts[1] == "trash" else { return nil }
        if parts.count == 2 { return (parts[1], nil) }
        return Self.isShardName(parts[2]) ? (parts[1], parts[2]) : nil
    }

    private static func isShardName(_ name: String) -> Bool {
        let chars = Array(name)
        guard chars.count == 7, chars[4] == "-",
              chars.enumerated().allSatisfy({ $0.offset == 4 || $0.element.isNumber }),
              let month = Int(name.suffix(2)), (1...12).contains(month)
        else { return false }
        return true
    }

    private func relativePath(ofHref href: String) -> String? {
        BearySyncEncryption.relativePath(fromHref: href)
    }

    /// 列举里有无密文名布局（哈希子目录或任一段呈密文形状）。
    /// href 解析不出相对路径按未知布局算有：没钥匙时宁可
    /// fail-closed，也不拿看不懂的清单放行。
    private func hasEncryptedNames(_ resources: [BearyWebDAVResource]) -> Bool {
        resources.contains { resource in
            guard let relative = relativePath(ofHref: resource.href)
            else { return true }
            let parts = relative.split(separator: "/").map(String.init)
            if parts.contains(where: {
                BearySyncEncryptionContainer.isEncryptedFileNameShape($0)
            }) {
                return true
            }
            // entries/trash 桶根下的单字符子目录是哈希分片目录
            // （旧明文年月分片是 7 字符，不撞）。
            return resource.isCollection && parts.count == 2
                && (parts[0] == "entries" || parts[0] == "trash")
                && parts[1].count == 1
        }
    }

    /// 没钥匙时的列举：探目标所在桶根，见密文名布局即失败
    /// （fail-closed），确无才按明文路径透传。探针本身失败
    /// （404 除外）也失败，不拿未知状态放行。
    /// 目标就是桶根时成功结果直接复用（上限/密文布局复检），
    /// 不再发第二次请求（两次请求之间云端变了，第二次的
    /// 结果又没复检，等于探针白探）。目标在桶内时，实际
    /// 列举结果同样复检上限与密文布局，且列举后复探一次
    /// 桶根：探针与列举之间新出现的密文名布局也能拦下，
    /// 不拿残缺清单放行。列举失败（含 .notFound 等缺失类
    /// 错误）同样复探：明文分片被迁移删掉时列举只回缺失，
    /// 不复探会被上层当远端为空、绕过 keyMissing；复探见
    /// 密文布局回 keyMissing，复探自身失败回探针错误，
    /// 复探干净才回原列举错误。
    private func propfindWithoutKey(
        path: String,
        completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void
    ) {
        let parts = path.split(separator: "/").map(String.init)
        // profile-assets.json 的密文名落在 meta 桶。
        let bucket = path == "/Beary/profile-assets.json"
            ? "meta" : (parts.count >= 2 ? parts[1] : "")
        guard !bucket.isEmpty else {
            underlying.propfind(path: path, completion: completion)
            return
        }
        let bucketPath = "/Beary/\(bucket)"
        // 探一次桶根：合格回 nil，不合格回要报的错误；
        // 桶根不存在（404）算合格（云端还没建桶）。
        func probe(_ then: @escaping (APIError?) -> Void) {
            underlying.propfind(path: bucketPath) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let resources):
                    if resources.count >= Self.listingCap {
                        then(.server("webdav folder too large", nil))
                    } else if self.hasEncryptedNames(resources) {
                        then(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.keyMissing,
                            logicalPath: path))
                    } else {
                        then(nil)
                    }
                case .failure(.notFound):
                    then(nil)
                case .failure(let error):
                    then(error)
                }
            }
        }
        if path == bucketPath {
            underlying.propfind(path: bucketPath) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let resources):
                    if resources.count >= Self.listingCap {
                        completion(.failure(
                            .server("webdav folder too large", nil)))
                    } else if self.hasEncryptedNames(resources) {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.keyMissing,
                            logicalPath: path)))
                    } else {
                        completion(.success(resources))
                    }
                case .failure(let error):
                    // 缺失类错误也复探桶根：列举与复探之间
                    // 出现的密文布局回 keyMissing，不当空桶。
                    probe { reprobeError in
                        completion(.failure(reprobeError ?? error))
                    }
                }
            }
            return
        }
        probe { [weak self] probeError in
            guard let self else { return }
            if let probeError {
                completion(.failure(probeError))
                return
            }
            self.underlying.propfind(path: path) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let resources):
                    if resources.count >= Self.listingCap {
                        completion(.failure(
                            .server("webdav folder too large", nil)))
                        return
                    }
                    if self.hasEncryptedNames(resources) {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.keyMissing,
                            logicalPath: path)))
                        return
                    }
                    probe { reprobeError in
                        if let reprobeError {
                            completion(.failure(reprobeError))
                        } else {
                            completion(.success(resources))
                        }
                    }
                case .failure(let error):
                    // .notFound 等缺失类错误同样复探桶根：
                    // 明文分片刚被迁移删掉、密文布局已出现
                    // 时回 keyMissing，不让上层当远端为空。
                    probe { reprobeError in
                        completion(.failure(reprobeError ?? error))
                    }
                }
            }
        }
    }

    // MARK: propfind

    func propfind(path: String,
                  completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void) {
        guard BearySyncEncryption.isEnabled else {
            underlying.propfind(path: path, completion: completion)
            return
        }
        if let listing = bucketListing(path) {
            propfindBucket(listing.bucket, shard: listing.shard, completion: completion)
            return
        }
        guard let remote = BearySyncEncryption.remoteCloudPath(
            forLogicalCloudPath: path) else {
            // 开启但没钥匙：明文路径透传会把密文名文件看成不
            // 存在（单文件 404 误判删除、残缺清单误判重推）。
            // 先探桶根有无密文名布局，有则整轮失败；确无（云端
            // 仍全明文名）才透传。清单名不加密、根列举只有目
            // 录名，两者放行供入场探测。
            if BearySyncEncryption.isEnabled,
               BearySyncEncryption.masterKey() == nil,
               path.hasPrefix("/Beary/"),
               path != "/Beary/meta/manifest.json" {
                propfindWithoutKey(path: path, completion: completion)
            } else {
                underlying.propfind(path: path, completion: completion)
            }
            return
        }
        // 空串哨兵：未知布局/文件名加密失败，整轮失败，
        // 不按明文名查询（会把密文副本看成不存在）。
        guard !remote.isEmpty else {
            completion(.failure(BearySyncEncryption.apiError(
                from: BearySyncEncryption.Failure.malformed,
                logicalPath: path)))
            return
        }
        // 单文件存在/mtime 查询：entries/trash 双查密文名与旧
        // 明文名取 mtime 新者，删帖判定不被旧副本的旧 mtime
        // 骗过；其余（media 内容寻址）密文名 404 再查明文名。
        let dualCheck = path.hasPrefix("/Beary/entries/")
            || path.hasPrefix("/Beary/trash/")
        underlying.propfind(path: remote) { [weak self] remoteResult in
            guard let self else { return }
            switch remoteResult {
            case .success(let resources):
                guard dualCheck else {
                    completion(.success(resources.map {
                        self.logicalResource($0, logicalPath: path)
                    }))
                    return
                }
                self.underlying.propfind(path: path) { legacyResult in
                    switch legacyResult {
                    case .success(let legacy):
                        completion(.success([self.newerResource(
                            resources, legacy, logicalPath: path)]))
                    case .failure(.notFound):
                        completion(.success(resources.map {
                            self.logicalResource($0, logicalPath: path)
                        }))
                    case .failure(let error):
                        completion(.failure(error))
                    }
                }
            case .failure(.notFound):
                self.underlying.propfind(path: path, completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func logicalResource(_ resource: BearyWebDAVResource,
                                 logicalPath: String) -> BearyWebDAVResource {
        BearyWebDAVResource(href: logicalPath, etag: resource.etag,
                            lastModified: resource.lastModified,
                            isCollection: resource.isCollection)
    }

    /// first 是密文名份、second 是旧明文名份。密文份存在但
    /// mtime 缺失时不可比较：按密文份为准回（mtime 原样 nil），
    /// 不拿明文份的 mtime 冒充最新——密文份可能更新，误报
    /// 旧 mtime 会让删帖判定误伤。与 readCandidates 同口径。
    private func newerResource(_ first: [BearyWebDAVResource],
                               _ second: [BearyWebDAVResource],
                               logicalPath: String) -> BearyWebDAVResource {
        if let unknownTime = first.first(where: {
            !$0.isCollection && $0.lastModified == nil
        }) {
            return logicalResource(unknownTime, logicalPath: logicalPath)
        }
        let candidates = (first + second).filter { !$0.isCollection }
        let newest = candidates.max {
            ($0.lastModified ?? .distantPast) < ($1.lastModified ?? .distantPast)
        }
        guard let newest else {
            return BearyWebDAVResource(href: logicalPath, etag: nil,
                                       lastModified: nil, isCollection: false)
        }
        return logicalResource(newest, logicalPath: logicalPath)
    }

    private func propfindBucket(
        _ bucket: String, shard: String?,
        completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void
    ) {
        guard BearySyncEncryption.masterKey() != nil else {
            // 没钥匙：统一走 propfindWithoutKey——桶根复用探针
            // 结果（含上限复检），分片先探桶根（密文名文件不
            // 在年月分片里，只列分片会拿到残缺清单）。
            let path = shard.map { "/Beary/\(bucket)/\($0)" }
                ?? "/Beary/\(bucket)"
            propfindWithoutKey(path: path, completion: completion)
            return
        }
        if let shard {
            if let snapshot = lock.withLock({ snapshots[bucket] }),
               Date().timeIntervalSince(snapshot.takenAt) < Self.snapshotTTL {
                mergeLegacyShard(bucket: bucket, shard: shard,
                                 synthesized: snapshot.shardFiles[shard] ?? [],
                                 completion: completion)
                return
            }
            enumerateBucket(bucket) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let snapshot):
                    self.mergeLegacyShard(
                        bucket: bucket, shard: shard,
                        synthesized: snapshot.shardFiles[shard] ?? [],
                        completion: completion)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
            return
        }
        enumerateBucket(bucket) { result in
            completion(result.map { $0.rootResources })
        }
    }

    /// 分片列举 = 密文名合成清单 + 旧明文分片目录实列（404 忽略），
    /// 同 id 双份由引擎按 mtime 去重。
    private func mergeLegacyShard(
        bucket: String, shard: String,
        synthesized: [BearyWebDAVResource],
        completion: @escaping (Result<[BearyWebDAVResource], APIError>) -> Void
    ) {
        underlying.propfind(path: "/Beary/\(bucket)/\(shard)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let legacy):
                if legacy.count >= Self.listingCap {
                    completion(.failure(.server("webdav folder too large", nil)))
                    return
                }
                // 分片里只该有分片目录本身与旧明文名文件：
                // 非预期子目录、解析不出路径、段数不符或混入
                // 密文名文件都整轮失败——忽略它们会让里面的
                // 日记不可见、被引擎误判远端已删（fail-open）。
                for resource in legacy {
                    let parts = self.relativePath(ofHref: resource.href)?
                        .split(separator: "/").map(String.init)
                    let isSelf = resource.isCollection
                        && parts == [bucket, shard]
                    let isLegacyFile = !resource.isCollection
                        && parts?.count == 3
                        && parts?[0] == bucket && parts?[1] == shard
                        && !BearySyncEncryptionContainer
                            .isEncryptedFileNameShape(parts?[2] ?? "")
                    guard isSelf || isLegacyFile else {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.malformed,
                            logicalPath: "/Beary/\(bucket)/\(shard)")))
                        return
                    }
                }
                completion(.success(synthesized + legacy))
            case .failure(.notFound):
                completion(.success(synthesized))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 枚举桶根 + 32 个哈希子目录，解密文件名合成引擎布局。
    /// 任一目录列举达上限或有解不开的密文名，整轮失败
    /// （fail-closed），不返回残缺清单。
    private func enumerateBucket(
        _ bucket: String,
        completion: @escaping (Result<BucketSnapshot, APIError>) -> Void
    ) {
        underlying.propfind(path: "/Beary/\(bucket)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let resources):
                guard resources.count < Self.listingCap else {
                    completion(.failure(.server("webdav folder too large", nil)))
                    return
                }
                var rootResources: [BearyWebDAVResource] = []
                var shardFiles: [String: [BearyWebDAVResource]] = [:]
                var hashDirs: [String] = []
                for resource in resources {
                    // 解析不出相对路径/段数不符/不属于本桶：
                    // 整轮失败，不原样透传给引擎忽略——看不懂
                    // 的条目可能是被挪位的密文，忽略即不可见、
                    // 会被误判远端已删（fail-open）。
                    guard let relative = self.relativePath(ofHref: resource.href)
                    else {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.malformed,
                            logicalPath: "/Beary/\(bucket)")))
                        return
                    }
                    let parts = relative.split(separator: "/").map(String.init)
                    if resource.isCollection {
                        // 桶目录本身（parts 只有桶名）或桶下一层
                        // 目录（年月分片/哈希子目录/其它目录名，
                        // 原样回引擎看得见）；更深或异桶即异常。
                        guard parts.first == bucket, parts.count <= 2 else {
                            completion(.failure(BearySyncEncryption.apiError(
                                from: BearySyncEncryption.Failure.malformed,
                                logicalPath: "/Beary/\(bucket)")))
                            return
                        }
                        if parts.count == 2, parts[1].count == 1 {
                            hashDirs.append(parts[1])
                        } else {
                            rootResources.append(resource)
                        }
                        continue
                    }
                    guard parts.count == 2, parts[0] == bucket else {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.malformed,
                            logicalPath: "/Beary/\(bucket)")))
                        return
                    }
                    // 桶根平铺文件：旧明文名透传；密文名不应出
                    // 现在这一层（布局不符），logicalPath 回 nil
                    // 整轮失败，不当明文名忽略。
                    if BearySyncEncryptionContainer
                        .isEncryptedFileNameShape(parts[1]) {
                        guard let logical = BearySyncEncryption
                            .logicalRelativePath(forRemoteHref: resource.href)
                        else {
                            completion(.failure(BearySyncEncryption.apiError(
                                from: BearySyncEncryption.Failure.keyMismatch,
                                logicalPath: "/Beary/\(bucket)")))
                            return
                        }
                        self.addSynthesized(resource, logicalRelative: logical,
                                            bucket: bucket,
                                            rootResources: &rootResources,
                                            shardFiles: &shardFiles)
                    } else {
                        rootResources.append(resource)
                    }
                }
                self.enumerateHashDirs(bucket: bucket, dirs: hashDirs.sorted(),
                                       rootResources: rootResources,
                                       shardFiles: shardFiles,
                                       completion: completion)
            }
        }
    }

    private func enumerateHashDirs(
        bucket: String, dirs: [String],
        rootResources: [BearyWebDAVResource],
        shardFiles: [String: [BearyWebDAVResource]],
        completion: @escaping (Result<BucketSnapshot, APIError>) -> Void
    ) {
        guard let dir = dirs.first else {
            var rootResources = rootResources
            let existingShards = Set(rootResources.compactMap { resource -> String? in
                guard resource.isCollection,
                      let relative = relativePath(ofHref: resource.href)
                else { return nil }
                let parts = relative.split(separator: "/").map(String.init)
                return parts.count == 2 ? parts[1] : nil
            })
            for shard in shardFiles.keys.sorted() where !existingShards.contains(shard) {
                rootResources.append(BearyWebDAVResource(
                    href: "/Beary/\(bucket)/\(shard)", etag: nil,
                    lastModified: nil, isCollection: true))
            }
            let snapshot = BucketSnapshot(takenAt: Date(),
                                          rootResources: rootResources,
                                          shardFiles: shardFiles)
            lock.withLock { snapshots[bucket] = snapshot }
            completion(.success(snapshot))
            return
        }
        underlying.propfind(path: "/Beary/\(bucket)/\(dir)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(.notFound):
                self.enumerateHashDirs(bucket: bucket, dirs: Array(dirs.dropFirst()),
                                       rootResources: rootResources,
                                       shardFiles: shardFiles,
                                       completion: completion)
            case .failure(let error):
                completion(.failure(error))
            case .success(let resources):
                guard resources.count < Self.listingCap else {
                    completion(.failure(.server("webdav folder too large", nil)))
                    return
                }
                var rootResources = rootResources
                var shardFiles = shardFiles
                for resource in resources {
                    // 哈希子目录里只该有目录本身与密文名文件：
                    // 非预期子目录、解析不出路径、段数不符或
                    // 不属于本子目录都整轮失败——忽略会让里面
                    // 的密文不可见、被误判远端已删（fail-open）。
                    guard let relative = self.relativePath(ofHref: resource.href)
                    else {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.malformed,
                            logicalPath: "/Beary/\(bucket)/\(dir)")))
                        return
                    }
                    let parts = relative.split(separator: "/").map(String.init)
                    if resource.isCollection {
                        guard parts == [bucket, dir] else {
                            completion(.failure(BearySyncEncryption.apiError(
                                from: BearySyncEncryption.Failure.malformed,
                                logicalPath: "/Beary/\(bucket)/\(dir)")))
                            return
                        }
                        continue
                    }
                    guard parts.count == 3, parts[0] == bucket,
                          parts[1] == dir else {
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.malformed,
                            logicalPath: "/Beary/\(bucket)/\(dir)")))
                        return
                    }
                    guard BearySyncEncryptionContainer
                        .isEncryptedFileNameShape(parts[2]),
                          let logical = BearySyncEncryption
                            .logicalRelativePath(forRemoteHref: resource.href)
                    else {
                        // 解不开的密文名：异钥匙/损坏，整轮失败
                        // 保本机数据，不静默当不存在。
                        completion(.failure(BearySyncEncryption.apiError(
                            from: BearySyncEncryption.Failure.keyMismatch,
                            logicalPath: "/Beary/\(bucket)")))
                        return
                    }
                    self.addSynthesized(resource, logicalRelative: logical,
                                        bucket: bucket,
                                        rootResources: &rootResources,
                                        shardFiles: &shardFiles)
                }
                self.enumerateHashDirs(bucket: bucket, dirs: Array(dirs.dropFirst()),
                                       rootResources: rootResources,
                                       shardFiles: shardFiles,
                                       completion: completion)
            }
        }
    }

    private func addSynthesized(
        _ resource: BearyWebDAVResource, logicalRelative: String, bucket: String,
        rootResources: inout [BearyWebDAVResource],
        shardFiles: inout [String: [BearyWebDAVResource]]
    ) {
        let synthesized = BearyWebDAVResource(
            href: "/Beary/" + logicalRelative, etag: resource.etag,
            lastModified: resource.lastModified, isCollection: false)
        let parts = logicalRelative.split(separator: "/").map(String.init)
        if parts.count == 3, Self.isShardName(parts[1]) {
            shardFiles[parts[1], default: []].append(synthesized)
        } else {
            rootResources.append(synthesized)
        }
    }

    // MARK: get / download（与列举同口径取 mtime 新者）

    /// 读候选顺序：entries/trash 双份并存时先双查 mtime、
    /// 新者优先（与列举合并去重同口径，旧设备重推的明文名
    /// 新份不被密文名旧份盖住），404 再回落另一份。其余路径
    /// 内容寻址/单份，密文名优先、404 回落旧明文名。双查出
    /// 非 404 错误直接失败，不拿未知状态读旧份。
    /// 存在性与 mtime 分开记：密文份存在但 mtime 缺失不可
    /// 比较，按密文优先（加密开启时密文份为准），绝不等同
    /// 404 让明文份凭任意 mtime 胜出、绕过双查取新。
    private func readCandidates(
        path: String, remote: String?,
        completion: @escaping (Result<[String], APIError>) -> Void
    ) {
        guard let remote,
              path.hasPrefix("/Beary/entries/")
                || path.hasPrefix("/Beary/trash/") else {
            completion(.success(remote.map { [$0, path] } ?? [path]))
            return
        }
        underlying.propfind(path: remote) { [weak self] remoteResult in
            guard let self else { return }
            let remoteExists: Bool
            let remoteTime: Date?
            switch remoteResult {
            case .success(let resources):
                let files = resources.filter { !$0.isCollection }
                remoteExists = !files.isEmpty
                // 任一份 mtime 缺失即整体不可比，不拿其余份
                // 的时间冒充。
                remoteTime = files.contains { $0.lastModified == nil }
                    ? nil : files.compactMap(\.lastModified).max()
            case .failure(.notFound):
                remoteExists = false
                remoteTime = nil
            case .failure(let error):
                completion(.failure(error))
                return
            }
            self.underlying.propfind(path: path) { legacyResult in
                switch legacyResult {
                case .success(let resources):
                    let files = resources.filter { !$0.isCollection }
                    let legacyTime = files.contains {
                        $0.lastModified == nil
                    } ? nil : files.compactMap(\.lastModified).max()
                    if remoteExists, remoteTime == nil {
                        // 密文份在但时间不可比：密文优先。
                        completion(.success([remote, path]))
                    } else if !remoteExists, !files.isEmpty {
                        completion(.success([path, remote]))
                    } else if let legacyTime,
                              legacyTime > (remoteTime ?? .distantPast) {
                        completion(.success([path, remote]))
                    } else {
                        completion(.success([remote, path]))
                    }
                case .failure(.notFound):
                    completion(.success([remote, path]))
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    func get(path: String, completion: @escaping (Result<Data, APIError>) -> Void) {
        let remote = BearySyncEncryption.remoteCloudPath(forLogicalCloudPath: path)
        // 空串哨兵：未知布局/文件名加密失败，整轮失败不读明文名份。
        guard remote != "" else {
            completion(.failure(BearySyncEncryption.apiError(
                from: BearySyncEncryption.Failure.malformed,
                logicalPath: path)))
            return
        }
        readCandidates(path: path, remote: remote) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let candidates):
                self.getFrom(candidates: candidates, logicalPath: path,
                             completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func getFrom(candidates: [String], logicalPath path: String,
                         completion: @escaping (Result<Data, APIError>) -> Void) {
        guard let candidate = candidates.first else {
            completion(.failure(.notFound))
            return
        }
        underlying.get(path: candidate) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let data):
                do {
                    completion(.success(try BearySyncEncryption.decryptIfEncrypted(
                        data, logicalPath: path)))
                } catch {
                    completion(.failure(BearySyncEncryption.apiError(
                        from: error, logicalPath: path)))
                }
            case .failure(.notFound) where candidates.count > 1:
                self.getFrom(candidates: Array(candidates.dropFirst()),
                             logicalPath: path, completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func download(path: String, completion: @escaping (Result<URL, APIError>) -> Void) {
        let remote = BearySyncEncryption.remoteCloudPath(forLogicalCloudPath: path)
        // 空串哨兵：未知布局/文件名加密失败，整轮失败不读明文名份。
        guard remote != "" else {
            completion(.failure(BearySyncEncryption.apiError(
                from: BearySyncEncryption.Failure.malformed,
                logicalPath: path)))
            return
        }
        readCandidates(path: path, remote: remote) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let candidates):
                self.downloadFrom(candidates: candidates, logicalPath: path,
                                  completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    private func downloadFrom(candidates: [String], logicalPath path: String,
                              completion: @escaping (Result<URL, APIError>) -> Void) {
        guard let candidate = candidates.first else {
            completion(.failure(.notFound))
            return
        }
        underlying.download(path: candidate) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let tempURL):
                self.finishDownload(tempURL, logicalPath: path, completion: completion)
            case .failure(.notFound) where candidates.count > 1:
                self.downloadFrom(candidates: Array(candidates.dropFirst()),
                                  logicalPath: path, completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 明文临时文件设完整文件保护，锁屏后不可读。设不上
    /// 抛错由调用方清理并报失败，绝不把未受保护的明文
    /// 当成功交出去。
    private func protectPlaintextFile(at url: URL) throws {
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.complete],
            ofItemAtPath: url.path)
    }

    private func finishDownload(
        _ tempURL: URL, logicalPath path: String,
        completion: @escaping (Result<URL, APIError>) -> Void
    ) {
        guard BearySyncEncryption.isEncryptedFile(at: tempURL) else {
            // 旧明文载荷同样是明文落盘：与解密分支同口径
            // 强制完整文件保护，设不上清理并报失败。
            do {
                try protectPlaintextFile(at: tempURL)
                completion(.success(tempURL))
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                completion(.failure(.server(
                    "failed to protect downloaded file", nil)))
            }
            return
        }
        let plainURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("beary-enc-\(UUID().uuidString)")
        do {
            try BearySyncEncryption.decryptFileIfEncrypted(
                at: tempURL, to: plainURL, logicalPath: path)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.removeItem(at: plainURL)
            completion(.failure(BearySyncEncryption.apiError(
                from: error, logicalPath: path)))
            return
        }
        do {
            try protectPlaintextFile(at: plainURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.removeItem(at: plainURL)
            completion(.failure(.server(
                "failed to protect downloaded file", nil)))
            return
        }
        try? FileManager.default.removeItem(at: tempURL)
        completion(.success(plainURL))
    }

    // MARK: put / putFile（只写密文名；旧明文名留给迁移/去重收敛）

    /// 密文名父目录（哈希子目录/meta）先建好再传；本实例内
    /// 建过的不重复建，传失败清缓存下次重建。
    private func ensureRemoteParent(
        _ remote: String?, then body: @escaping () -> Void
    ) {
        guard let remote else { body(); return }
        let parent = (remote as NSString).deletingLastPathComponent
        let needsParent = parent.hasPrefix("/Beary/entries/")
            || parent.hasPrefix("/Beary/trash/")
            || parent == "/Beary/meta"
        guard needsParent,
              !lock.withLock({ ensuredParents.contains(parent) }) else {
            body()
            return
        }
        underlying.mkcol(path: parent) { [weak self] _ in
            self?.lock.withLock { _ = self?.ensuredParents.insert(parent) }
            body()
        }
    }

    private func notePutResult(_ remote: String?,
                               _ result: Result<String?, APIError>) {
        invalidateSnapshots()
        if case .failure = result, let remote {
            let parent = (remote as NSString).deletingLastPathComponent
            lock.withLock { _ = ensuredParents.remove(parent) }
        }
    }

    func put(path: String, data: Data, mimeType: String,
             progress: ((Int64, Int64) -> Void)?,
             completion: @escaping (Result<String?, APIError>) -> Void) {
        let remote = BearySyncEncryption.remoteCloudPath(forLogicalCloudPath: path)
        // 空串哨兵：未知布局/文件名加密失败，整轮失败，
        // 绝不回落明文名写入。nil 只剩加密关/没钥匙/清单名
        // 等透传情形（没钥匙时下面的载荷加密会先失败）。
        let targetPath: String
        if let remote {
            guard !remote.isEmpty else {
                completion(.failure(BearySyncEncryption.apiError(
                    from: BearySyncEncryption.Failure.malformed,
                    logicalPath: path)))
                return
            }
            targetPath = remote
        } else {
            targetPath = path
        }
        let payload: Data
        do {
            payload = try BearySyncEncryption.encryptForUpload(data, logicalPath: path)
        } catch {
            completion(.failure(BearySyncEncryption.apiError(
                from: error, logicalPath: path)))
            return
        }
        ensureRemoteParent(remote) { [weak self] in
            guard let self else { return }
            self.underlying.put(path: targetPath, data: payload,
                                mimeType: mimeType, progress: progress) { result in
                self.notePutResult(remote, result)
                completion(result)
            }
        }
    }

    func putFile(path: String, fileURL: URL, mimeType: String,
                 progress: ((Int64, Int64) -> Void)?,
                 completion: @escaping (Result<String?, APIError>) -> Void) {
        guard BearySyncEncryption.isEnabled else {
            underlying.putFile(path: path, fileURL: fileURL, mimeType: mimeType,
                               progress: progress, completion: completion)
            return
        }
        let remote = BearySyncEncryption.remoteCloudPath(forLogicalCloudPath: path)
        // 空串哨兵：未知布局/文件名加密失败，整轮失败，
        // 绝不回落明文名写入。nil 只剩没钥匙/清单名等透传
        // 情形（没钥匙时下面的文件加密会先失败）。
        let targetPath: String
        if let remote {
            guard !remote.isEmpty else {
                completion(.failure(BearySyncEncryption.apiError(
                    from: BearySyncEncryption.Failure.malformed,
                    logicalPath: path)))
                return
            }
            targetPath = remote
        } else {
            targetPath = path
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
        ensureRemoteParent(remote) { [weak self] in
            guard let self else { return }
            self.underlying.putFile(path: targetPath, fileURL: cipherURL,
                                    mimeType: mimeType, progress: progress) { result in
                try? FileManager.default.removeItem(at: cipherURL)
                self.notePutResult(remote, result)
                completion(result)
            }
        }
    }

    // MARK: delete / mkcol

    /// 密文名与旧明文名双删：任一失败都报失败（另一份仍尝试），
    /// 免删了一份另一份复活。
    func delete(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        invalidateSnapshots()
        guard let remote = BearySyncEncryption.remoteCloudPath(
            forLogicalCloudPath: path) else {
            underlying.delete(path: path, completion: completion)
            return
        }
        // 空串哨兵：未知布局/文件名加密失败，整轮失败；只删明文名
        // 可能漏掉密文份、删空路径更危险，都不做。
        guard !remote.isEmpty else {
            completion(.failure(BearySyncEncryption.apiError(
                from: BearySyncEncryption.Failure.malformed,
                logicalPath: path)))
            return
        }
        underlying.delete(path: remote) { [weak self] remoteResult in
            guard let self else { return }
            self.underlying.delete(path: path) { legacyResult in
                switch (remoteResult, legacyResult) {
                case (.success, .success):
                    completion(.success(()))
                case (.failure(let error), _):
                    completion(.failure(error))
                case (_, .failure(let error)):
                    completion(.failure(error))
                }
            }
        }
    }

    func mkcol(path: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        // 年月分片目录在密文名布局下不存在：引擎建分片父目录
        // 的请求直接算成功，哈希父目录由 put 前 ensure。
        if BearySyncEncryption.isEnabled,
           BearySyncEncryption.masterKey() != nil,
           let listing = bucketListing(path), listing.shard != nil {
            completion(.success(()))
            return
        }
        underlying.mkcol(path: path, completion: completion)
    }
}
