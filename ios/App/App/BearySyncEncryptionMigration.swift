import CryptoKit
import Foundation

// 同步端到端加密片 3/4：迁移 / 回滚 / 换密钥 / 清单。
//
// 方案：beary-sync-e2e-encryption-plan-1218（2026-12-18）。
// 本片只做引擎，不碰界面：
// - 开启：清单写 encryption{v1,keyID}，存量明文逐个加密替换
//   （先传密文、回读校验、再删明文，单文件原子，中断可续），
//   全部完成清单标 migrationDone，进度以 x/y 回调。
// - 关闭：逐个解密回明文替换，清单移除 encryption 标记；
//   Face ID + 恢复码确认在片 4，本片只收授权凭证入参。
//   关闭不删密钥（钥匙串保留由片 1/4 管，再开复用同一把）。
// - 换密钥：全量重加密替换，清单最后才切新 keyID 并改用新钥匙
//   加密；旧钥匙由调用方在成功返回后才删历史槽位。
// - 清单本身加密（逻辑名 -> 密文名映射与明文哈希）；清单损坏时
//   全量扫描密文头 + 反解密文名重建。
// - 旧设备检测：清单里记每台设备的版本与是否支持加密；开启前
//   有旧设备先拦下提示升级（片 4 出文案），确认后才放行。
//
// 依赖片 1（密钥与容器格式）、片 2（三路 transport 接入）先合。
// 对齐集成：适配器在 BearySyncEncryptionAdapters.swift（片 1 容器
// cipher + WebDAV/Dropbox 原始客户端 store），引擎本体只认协议。
// 本文件只依赖 Foundation + CryptoKit，可进测试 target。

// MARK: - 依赖协议（片 1 / 片 2 适配）

/// 载荷加解密口（片 1 容器格式适配）：密文头含魔数 BEARYENC +
/// 版本 + keyID + nonce，AAD 绑定逻辑路径。文件名加密同钥匙：
/// 密文名可反解回逻辑路径（清单重建靠它），反解不出回 nil。
protocol BearySyncPayloadCipher: AnyObject {
    /// 本钥匙标识（SHA-256(主密钥) 前 8 字节 hex，片 1 口径）。
    var keyID: String { get }
    func encrypt(_ plaintext: Data, logicalPath: String) throws -> Data
    func decrypt(_ ciphertext: Data, logicalPath: String) throws -> Data
    /// 魔数判定：有魔数是密文，无魔数是迁移期旧明文（双读）。
    func isEncrypted(_ data: Data) -> Bool
    /// 只读密文头里的 keyID，不解密正文；非密文回 nil。
    func headerKeyID(_ data: Data) -> String?
    /// 逻辑路径 -> 云端密文路径（保留 entries/media/meta 分桶）。
    func remotePath(forLogicalPath logicalPath: String) -> String
    /// 云端密文路径 -> 逻辑路径；解不出（异钥匙/损坏）回 nil。
    func logicalPath(forRemotePath remotePath: String) -> String?
}

/// 云端文件口（片 2 transport 适配）：WebDAV/Dropbox 走
/// BearyRemoteFileClient，iCloud 走 CloudKit 记录适配。
/// get 回 nil 表示不存在；delete 幂等（已不存在算成功）。
///
/// 条件写/删不可得：本协议与底层 BearyRemoteFileClient 的
/// put/delete 均无 ETag / If-Match / If-None-Match 参数，
/// 无法做服务端原子条件覆盖或条件删除（要加须连协议、
/// 适配器与底层客户端一起改）。因此迁移/回滚/换密钥
/// 依赖单写者互斥假设：同一时刻只允许一台设备、一个
/// 进程跑迁移类操作，且迁移期间其他设备不得写同一批
/// 路径（双读可以，写不行）；引擎内 running 标记只挡
/// 本进程并发，跨设备互斥靠开启流程与同步调度保证，
/// 这条假设是承重的，不是优化项。
/// 残余窗口：每次覆盖/删除前都紧贴复读复核（见
/// putAfterFinalRecheck / deleteVerified），把窗口压到
/// 最后一次 get 与 put/delete 之间；若仍有并发写者恰在
/// 窗口内写入，其新内容可能被覆盖或删除，且删掉的副本
/// 下轮扫描无法找回——无条件写口时只能靠上述互斥避免，
/// 不能靠事后扫描兜底。
protocol BearySyncMigrationStore: AnyObject {
    func list(prefix: String) async throws -> [BearySyncRemoteObject]
    func get(path: String) async throws -> Data?
    func put(path: String, data: Data) async throws
    func delete(path: String) async throws
}

struct BearySyncRemoteObject: Equatable {
    var path: String
    var size: Int64
}

// MARK: - 清单模型

/// 清单里的加密标记：JSON 形如 {"v":1,"keyID":"..."}。
struct BearySyncEncryptionMark: Codable, Equatable {
    var version: Int = 1
    var keyID: String
    var migrationDone: Bool = false
    /// 文件名已全部改密文名（2026-12-19 补）。旧清单没有此
    /// 字段解为 nil，续跑迁移改名后置 true，避免每次打开
    /// 加密页都全量扫描下载。
    var fileNamesEncrypted: Bool?
    var startedAt: Int64
    var completedAt: Int64?

    enum CodingKeys: String, CodingKey {
        case version = "v"
        case keyID, migrationDone, fileNamesEncrypted, startedAt, completedAt
    }
}

enum BearySyncFileState: String, Codable {
    case plain
    case encrypted
}

/// 清单文件条目：逻辑路径为键，记云端实际路径与明文哈希，
/// 迁移中断续跑与回读校验都以它为准。
struct BearySyncManifestFileEntry: Codable, Equatable {
    var remotePath: String
    /// 明文 SHA-256 hex；异钥匙密文重建时解不开，留空。
    var plainSHA256: String
    var size: Int64
    var state: BearySyncFileState
    /// state 为 encrypted 时的钥匙标识。
    var keyID: String?
}

/// 设备版本标记：已升级 App 每轮同步写入（片 2/4 接入调用
/// recordThisDevice），开启加密前据此拦旧设备——旧版 App 读到
/// 密文会当损坏文件，须先升级。从未升级过的设备不会写标记、
/// 检测不到，开启流程文案（片 4）须明说这一条。
struct BearySyncDeviceMark: Codable, Equatable {
    var appVersion: String
    var encryptionCapable: Bool
    var lastSeenAt: Int64
}

struct BearySyncEncryptionManifest: Codable, Equatable {
    var schemaVersion: Int = 1
    var encryption: BearySyncEncryptionMark?
    var files: [String: BearySyncManifestFileEntry] = [:]
    var devices: [String: BearySyncDeviceMark] = [:]
}

// MARK: - 状态 / 进度 / 错误

struct BearySyncMigrationProgress: Equatable {
    var done: Int
    var total: Int
}

/// 引擎侧状态（与片 4 UI 状态 BearySyncEncryptionState 分开命名，
/// 避免同名重复定义；控制器负责映射）。
enum BearySyncEncryptionEngineState: Equatable {
    case notEnabled
    case migrating(done: Int, total: Int)
    case enabled(keyID: String)
}

/// 关闭加密的授权凭证：片 4 在 Face ID + 输入恢复码确认通过后
/// 才构造并传入，引擎本身不做生物识别。构造入口只留这一处，
/// 调用点一眼可查（同模块内是约定，不是密码学保证）。
struct BearySyncEncryptionDisableAuthorization {
    init() {}
}

enum BearySyncEncryptionMigrationError: Error, Equatable {
    /// 另一轮迁移/回滚/换密钥正在跑（引擎串行使用）。
    case busy
    /// 清单解不开/解码失败：走 rebuildManifest 全量扫描重建。
    case manifestCorrupt
    /// 云端已有另一把钥匙的密文，本机钥匙对不上，不动任何文件。
    case keyMismatch(expected: String, found: String)
    /// 回读校验不过：明文（或旧密文）原样保留，可重试续跑。
    case verificationFailed(logicalPath: String)
    /// 有旧设备未升级：先提示升级，确认后 allowStaleDevices 重调。
    case staleDevices([String])
    case notEnabled
}

// MARK: - 引擎

final class BearySyncEncryptionMigrationEngine {

    /// 清单固定路径：开启前是明文 JSON（引导文件），开启后同一
    /// 路径存密文容器，靠魔数双读。文件名不加密——新设备入场
    /// 要先找到它才知道云端是否加密、keyID 是多少。
    static let manifestPath = "meta/manifest.json"
    /// 清单的逻辑路径（AAD 绑定用，与实际路径同名）。
    static let manifestLogicalPath = "meta/manifest.json"
    /// 粗粒度分桶（方案定版）：迁移与重建只扫这三桶。
    static let buckets = ["entries", "trash", "media", "meta"]

    private let store: BearySyncMigrationStore
    private var cipher: BearySyncPayloadCipher
    private let now: () -> Int64
    private var running = false

    init(store: BearySyncMigrationStore,
         cipher: BearySyncPayloadCipher,
         now: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970) }) {
        self.store = store
        self.cipher = cipher
        self.now = now
    }

    // MARK: 清单读写

    /// 读清单：不存在回空清单；密文靠魔数判定后解密；明文 JSON
    /// 直接解（开启前/关闭后）。解不开抛 manifestCorrupt，
    /// 调用方走 rebuildManifest，不要当空清单覆盖云端。
    func loadManifest() async throws -> BearySyncEncryptionManifest {
        guard let data = try await store.get(path: Self.manifestPath) else {
            return BearySyncEncryptionManifest()
        }
        let plain: Data
        if cipher.isEncrypted(data) {
            guard let decrypted = try? cipher.decrypt(data, logicalPath: Self.manifestLogicalPath) else {
                throw BearySyncEncryptionMigrationError.manifestCorrupt
            }
            plain = decrypted
        } else {
            plain = data
        }
        guard let manifest = try? JSONDecoder().decode(BearySyncEncryptionManifest.self, from: plain) else {
            throw BearySyncEncryptionMigrationError.manifestCorrupt
        }
        return manifest
    }

    private func saveManifest(_ manifest: BearySyncEncryptionManifest,
                              encryptedWith saveCipher: BearySyncPayloadCipher?) async throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let plain = try encoder.encode(manifest)
        let payload: Data
        if let saveCipher {
            payload = try saveCipher.encrypt(plain, logicalPath: Self.manifestLogicalPath)
        } else {
            payload = plain
        }
        try await store.put(path: Self.manifestPath, data: payload)
    }

    /// 按清单推导状态（同步页「未开启/迁移中 x/y/已开启」行用）。
    /// x/y 以清单条目计；迁移进行中的实时进度走回调。
    func state() async throws -> BearySyncEncryptionEngineState {
        let manifest = try await loadManifest()
        guard let mark = manifest.encryption else { return .notEnabled }
        if mark.migrationDone { return .enabled(keyID: mark.keyID) }
        let done = manifest.files.values.filter { $0.state == .encrypted }.count
        return .migrating(done: done, total: manifest.files.count)
    }

    // MARK: 设备标记 / 旧设备检测

    /// 记录本机版本标记。已升级 App 每轮同步都应调用（哪怕还没
    /// 开加密），开启时才看得见其他设备。清单加密时用现钥匙写回，
    /// 解不开清单（没钥匙）则抛错、不覆盖。
    func recordThisDevice(id: String, appVersion: String, encryptionCapable: Bool) async throws {
        var manifest = try await loadManifest()
        manifest.devices[id] = BearySyncDeviceMark(
            appVersion: appVersion,
            encryptionCapable: encryptionCapable,
            lastSeenAt: now())
        try await saveManifest(manifest, encryptedWith: manifest.encryption == nil ? nil : cipher)
    }

    /// 不支持加密、或版本低于最低要求线的设备 id 列表。
    func staleDevices(in manifest: BearySyncEncryptionManifest,
                      minimumVersion: String,
                      excludingDeviceId: String?) -> [String] {
        manifest.devices.compactMap { id, mark in
            if id == excludingDeviceId { return nil }
            if !mark.encryptionCapable { return id }
            return Self.compareVersion(mark.appVersion, minimumVersion) == .orderedAscending ? id : nil
        }.sorted()
    }

    static func compareVersion(_ a: String, _ b: String) -> ComparisonResult {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let va = i < pa.count ? pa[i] : 0
            let vb = i < pb.count ? pb[i] : 0
            if va != vb { return va < vb ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    // MARK: 开启 + 迁移

    /// 开启加密并把存量明文逐个加密替换。已开启同钥匙时等同
    /// 续跑迁移（中断后重调本方法或 migrateRemaining 均可）。
    /// 旧设备未升级先抛 staleDevices，片 4 提示后确认重调。
    @discardableResult
    func enable(minimumDeviceVersion: String,
                thisDeviceId: String?,
                allowStaleDevices: Bool = false,
                progress: ((BearySyncMigrationProgress) -> Void)? = nil) async throws -> BearySyncMigrationProgress {
        try beginRun()
        defer { running = false }
        var manifest = try await loadManifest()
        if let mark = manifest.encryption {
            guard mark.keyID == cipher.keyID else {
                throw BearySyncEncryptionMigrationError.keyMismatch(expected: cipher.keyID, found: mark.keyID)
            }
        } else {
            let stale = staleDevices(in: manifest, minimumVersion: minimumDeviceVersion, excludingDeviceId: thisDeviceId)
            if !stale.isEmpty && !allowStaleDevices {
                throw BearySyncEncryptionMigrationError.staleDevices(stale)
            }
            manifest.encryption = BearySyncEncryptionMark(
                keyID: cipher.keyID, migrationDone: false, startedAt: now())
            // 先写清单标记再动文件：其他已升级设备从这一刻起双读、
            // 新写一律密文，迁移期不会再产生新明文。
            try await saveManifest(manifest, encryptedWith: cipher)
        }
        return try await migrateRemainingLocked(manifest: &manifest, progress: progress)
    }

    /// 续跑未完成的迁移（同步轮次里调用，直到 migrationDone）。
    @discardableResult
    func migrateRemaining(progress: ((BearySyncMigrationProgress) -> Void)? = nil) async throws -> BearySyncMigrationProgress {
        try beginRun()
        defer { running = false }
        var manifest = try await loadManifest()
        guard let mark = manifest.encryption else {
            throw BearySyncEncryptionMigrationError.notEnabled
        }
        guard mark.keyID == cipher.keyID else {
            throw BearySyncEncryptionMigrationError.keyMismatch(expected: cipher.keyID, found: mark.keyID)
        }
        // 载荷与文件名都迁完：不再全量扫描。旧版设备之后新写
        // 的明文名靠 transport 双读 + 写后删旧名收敛，不靠这里。
        if mark.migrationDone, mark.fileNamesEncrypted == true {
            return BearySyncMigrationProgress(done: 0, total: 0)
        }
        return try await migrateRemainingLocked(manifest: &manifest, progress: progress)
    }

    private func migrateRemainingLocked(manifest: inout BearySyncEncryptionManifest,
                                        progress: ((BearySyncMigrationProgress) -> Void)?) async throws -> BearySyncMigrationProgress {
        let groups = try await scanGroups()
        var done = 0
        progress?(BearySyncMigrationProgress(done: 0, total: groups.count))
        for group in groups {
            try await encryptGroup(group, manifest: &manifest)
            done += 1
            progress?(BearySyncMigrationProgress(done: done, total: groups.count))
        }
        if var mark = manifest.encryption,
           !mark.migrationDone || mark.fileNamesEncrypted != true {
            mark.migrationDone = true
            mark.fileNamesEncrypted = true
            mark.completedAt = now()
            manifest.encryption = mark
            try await saveManifest(manifest, encryptedWith: cipher)
        }
        return BearySyncMigrationProgress(done: done, total: groups.count)
    }

    /// 多份密文副本逐份解密比对：内容不一致即抛错保全全部
    /// 副本（store 口无 mtime，分不出新旧，删任何一份都可能
    /// 丢新内容）；一致才回明文与实际验证到的路径供收敛删余。
    /// 验证时已不存在的路径不进 verifiedPaths；调用方须以
    /// requireFullyVerified 核对扫描集合全量验证过，缺份
    /// 抛冲突待重扫，删除集合也只含验证过的路径。
    private func verifiedPlaintext(
        paths: [String], logicalPath: String,
        decrypt: (Data) throws -> Data
    ) async throws -> (data: Data, verifiedPaths: [String])? {
        var plaintext: Data?
        var verifiedPaths: [String] = []
        for path in paths {
            guard let data = try await store.get(path: path) else { continue }
            let decrypted = try decrypt(data)
            if let plaintext,
               Self.sha256Hex(plaintext) != Self.sha256Hex(decrypted) {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            plaintext = decrypted
            verifiedPaths.append(path)
        }
        guard let plaintext else { return nil }
        return (plaintext, verifiedPaths)
    }

    /// 明文多副本逐份比对：不一致抛错保全全部副本；一致回
    /// 明文与实际验证到的全部路径。代表副本已消失但其余
    /// 副本还在时以其余副本为准，不提前收尾。
    private func verifiedPlainCopies(
        paths: [String], logicalPath: String
    ) async throws -> (data: Data, verifiedPaths: [String])? {
        var plaintext: Data?
        var verifiedPaths: [String] = []
        for path in paths {
            guard let data = try await store.get(path: path) else { continue }
            if let plaintext,
               Self.sha256Hex(plaintext) != Self.sha256Hex(data) {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            plaintext = data
            verifiedPaths.append(path)
        }
        guard let plaintext else { return nil }
        return (plaintext, verifiedPaths)
    }

    /// 密文副本逐份解密与期望明文比对：任一份不一致（或解
    /// 不开）即抛错，调用方不得覆盖或删除任何一份；一致才回
    /// 实际验证到的路径。验证时已不存在的路径不回，不删。
    private func verifiedEncryptedCopies(
        paths: [String], logicalPath: String, expectedPlainHash: String,
        decrypt: (Data) throws -> Data
    ) async throws -> [String] {
        var verifiedPaths: [String] = []
        for path in paths {
            guard let data = try await store.get(path: path) else { continue }
            let decrypted = try decrypt(data)
            guard Self.sha256Hex(decrypted) == expectedPlainHash else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            verifiedPaths.append(path)
        }
        return verifiedPaths
    }

    /// 全量校验：扫描到的每份副本都必须实际验证过，缺一份
    /// （验证时读不到/已被换写）即抛冲突，不覆盖、不删除、
    /// 不标完成；下轮重扫确认该副本真消失后才收尾。只比对
    /// verifiedPaths 子集会把未验证的异内容副本静默忽略，
    /// 甚至删掉已验证副本后误标迁移完成。
    private func requireFullyVerified(
        scannedPaths: [String], verifiedPaths: [String],
        logicalPath: String
    ) throws {
        guard Set(scannedPaths).isSubset(of: Set(verifiedPaths)) else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
    }

    /// 覆盖写前紧贴复读复核：put 的紧前一刻再 get 一次，
    /// 现有内容仍可接受（不存在，或与将写入的明文同内容）
    /// 才 put；出现未验证的异内容抛冲突保全，不覆盖。
    /// store 口无 ETag 条件写，复读与 put 之间仍有残余
    /// 窗口，靠协议处声明的单写者互斥假设兜底（见
    /// BearySyncMigrationStore 注释），不假装原子。
    private func putAfterFinalRecheck(
        path: String, data: Data, logicalPath: String,
        isAcceptableExisting: (Data?) -> Bool
    ) async throws {
        let existing = try await store.get(path: path)
        guard isAcceptableExisting(existing) else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        try await store.put(path: path, data: data)
    }

    /// 删除前紧贴复读复核：内容与验证时一致才删；已不存在
    /// 则不发删除（防删掉验证后新写入的副本）；内容已变或
    /// 解不开抛错保全，迁移保持未完成待重试。store 口无
    /// ETag 条件删除，复读与删除之间仍有残余窗口，靠协议
    /// 处声明的单写者互斥假设兜底；删掉的副本下轮扫描
    /// 找不回，不宣称扫描兜底。
    private func deleteVerified(
        path: String, logicalPath: String, expectedPlainHash: String,
        decode: (Data) throws -> Data
    ) async throws {
        guard let data = try await store.get(path: path) else { return }
        let plain: Data
        do {
            plain = try decode(data)
        } catch {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        guard Self.sha256Hex(plain) == expectedPlainHash else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        try await store.delete(path: path)
    }

    /// 单文件原子替换：传密文 -> 回读解密校验哈希 -> 清单落盘
    /// -> 删明文。任一步失败明文都在，续跑时两份都在则先校验
    /// 已传密文、合格直接收尾，不重传。明文与密文并存时先逐
    /// 份比对全部副本，不一致抛错保全，绝不覆盖或删未比对的
    /// 密文副本；扫描到但读不到任何副本时抛错保持迁移未
    /// 完成，下轮重扫确认真删才收尾，不直接标完成。
    private func encryptGroup(_ group: FileGroup,
                              manifest: inout BearySyncEncryptionManifest) async throws {
        let logicalPath = group.logicalPath
        if let plain = try await verifiedPlainCopies(
            paths: group.plainPaths, logicalPath: logicalPath) {
            let plaintext = plain.data
            let plainHash = Self.sha256Hex(plaintext)
            // 删除/覆盖前逐份解密比对全部密文副本（含目标路径
            // 上那份）：不一致抛错，全部副本原样保留。
            let verifiedEncrypted = try await verifiedEncryptedCopies(
                paths: group.encryptedPaths, logicalPath: logicalPath,
                expectedPlainHash: plainHash,
                decrypt: { data in
                    try self.checkHeaderKey(data, expected: self.cipher.keyID)
                    return try self.cipher.decrypt(data, logicalPath: logicalPath)
                })
            // 全量校验：扫描到的明文/密文副本缺一份未验证
            // 就抛冲突，不删已验证副本、不标完成。
            try requireFullyVerified(
                scannedPaths: group.plainPaths,
                verifiedPaths: plain.verifiedPaths,
                logicalPath: logicalPath)
            try requireFullyVerified(
                scannedPaths: group.encryptedPaths,
                verifiedPaths: verifiedEncrypted,
                logicalPath: logicalPath)
            let encryptedPath = cipher.remotePath(forLogicalPath: logicalPath)
            if !verifiedEncrypted.contains(encryptedPath) {
                // 目标路径已有未验证内容（验证后新写入或扫描外
                // 副本）：密文或不同明文都不覆盖，抛错待重扫
                // 比对；同内容明文才可原地换成密文。
                if let existing = try await store.get(path: encryptedPath) {
                    guard !cipher.isEncrypted(existing),
                          Self.sha256Hex(existing) == plainHash else {
                        throw BearySyncEncryptionMigrationError.verificationFailed(
                            logicalPath: logicalPath)
                    }
                }
                let ciphertext = try cipher.encrypt(plaintext, logicalPath: logicalPath)
                // 写前紧贴复读：目标仍不存在或仍是同内容
                // 明文才覆盖，异内容抛冲突不覆盖。
                try await putAfterFinalRecheck(
                    path: encryptedPath, data: ciphertext,
                    logicalPath: logicalPath
                ) { existing in
                    guard let existing else { return true }
                    return !self.cipher.isEncrypted(existing)
                        && Self.sha256Hex(existing) == plainHash
                }
                guard let readBack = try await store.get(path: encryptedPath),
                      let decrypted = try? cipher.decrypt(readBack, logicalPath: logicalPath),
                      Self.sha256Hex(decrypted) == plainHash else {
                    throw BearySyncEncryptionMigrationError.verificationFailed(logicalPath: logicalPath)
                }
            }
            manifest.files[logicalPath] = BearySyncManifestFileEntry(
                remotePath: encryptedPath,
                plainSHA256: plainHash,
                size: Int64(plaintext.count),
                state: .encrypted,
                keyID: cipher.keyID)
            try await saveManifest(manifest, encryptedWith: cipher)
            for path in plain.verifiedPaths where path != encryptedPath {
                try await deleteVerified(
                    path: path, logicalPath: logicalPath,
                    expectedPlainHash: plainHash, decode: { $0 })
            }
            for path in verifiedEncrypted where path != encryptedPath {
                try await deleteVerified(
                    path: path, logicalPath: logicalPath,
                    expectedPlainHash: plainHash,
                    decode: { data in
                        try self.checkHeaderKey(data, expected: self.cipher.keyID)
                        return try self.cipher.decrypt(data, logicalPath: logicalPath)
                    })
            }
            return
        }
        // 明文副本全读不到：还有密文副本则按密文收尾（改名/
        // 删余）；一份都读不到说明扫描后被删或被换，抛错保
        // 持未完成，下轮重扫不再列出才算真删。
        guard !group.encryptedPaths.isEmpty,
              let verified = try await verifiedPlaintext(
                paths: group.encryptedPaths, logicalPath: logicalPath,
                decrypt: { data in
                    try self.checkHeaderKey(data, expected: self.cipher.keyID)
                    return try self.cipher.decrypt(data, logicalPath: logicalPath)
                }) else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        // 全量校验：group 里每份密文副本都须验证过，未验证
        // 的异内容副本不许被静默忽略后误标完成。
        try requireFullyVerified(
            scannedPaths: group.encryptedPaths,
            verifiedPaths: verified.verifiedPaths,
            logicalPath: logicalPath)
        let plainHash = Self.sha256Hex(verified.data)
        let targetPath = cipher.remotePath(forLogicalPath: logicalPath)
        // 已收尾分支要求扫描集合恰为 [targetPath]：还有
        // 其他副本时走下面的改名/删余，不直接标完成。
        if group.encryptedPaths == [targetPath] {
            let entry = BearySyncManifestFileEntry(
                remotePath: targetPath,
                plainSHA256: plainHash,
                size: Int64(verified.data.count),
                state: .encrypted,
                keyID: cipher.keyID)
            if manifest.files[logicalPath] != entry {
                manifest.files[logicalPath] = entry
                try await saveManifest(manifest, encryptedWith: cipher)
            }
            return
        }
        // 名字还是旧明文名或多份密文并存：先传密文名、回读
        // 校验、清单落盘，再删验证过的旧副本。
        try await putVerified(plaintext: verified.data, logicalPath: logicalPath,
                              with: cipher, manifest: &manifest,
                              manifestCipher: cipher)
        for path in verified.verifiedPaths where path != targetPath {
            try await deleteVerified(
                path: path, logicalPath: logicalPath,
                expectedPlainHash: plainHash,
                decode: { data in
                    try self.checkHeaderKey(data, expected: self.cipher.keyID)
                    return try self.cipher.decrypt(data, logicalPath: logicalPath)
                })
        }
    }

    // MARK: 关闭（回滚）

    /// 解密回明文并移除清单加密标记。授权凭证由片 4 在 Face ID +
    /// 恢复码确认后构造。密钥不在此删除：钥匙串保留、再开复用。
    /// 中断可续：重调本方法，明文已回的跳过、两份都在的校验收尾。
    @discardableResult
    func disable(authorization: BearySyncEncryptionDisableAuthorization,
                 progress: ((BearySyncMigrationProgress) -> Void)? = nil) async throws -> BearySyncMigrationProgress {
        _ = authorization
        try beginRun()
        defer { running = false }
        var manifest = try await loadManifest()
        guard manifest.encryption != nil else {
            return BearySyncMigrationProgress(done: 0, total: 0)
        }
        let groups = try await scanGroups()
        var done = 0
        progress?(BearySyncMigrationProgress(done: 0, total: groups.count))
        for group in groups {
            try await decryptGroup(group, manifest: &manifest)
            done += 1
            progress?(BearySyncMigrationProgress(done: done, total: groups.count))
        }
        manifest.encryption = nil
        try await saveManifest(manifest, encryptedWith: nil)
        return BearySyncMigrationProgress(done: done, total: groups.count)
    }

    private func decryptGroup(_ group: FileGroup,
                              manifest: inout BearySyncEncryptionManifest) async throws {
        let logicalPath = group.logicalPath
        if group.encryptedPaths.isEmpty {
            try await finishPlainGroup(group, manifest: &manifest)
            return
        }
        guard let verified = try await verifiedPlaintext(
            paths: group.encryptedPaths, logicalPath: logicalPath,
            decrypt: { data in
                try self.checkHeaderKey(data, expected: self.cipher.keyID)
                return try self.cipher.decrypt(data, logicalPath: logicalPath)
            }) else {
            // 密文副本全读不到：明文副本还在则按明文收尾；
            // 一份都读不到抛错保持回滚未完成，下轮重扫确认。
            if group.plainPaths.isEmpty {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            try await finishPlainGroup(group, manifest: &manifest)
            return
        }
        // 全量校验：扫描到的密文副本缺一份未验证即抛冲突，
        // 不写明文、不删已验证副本、不标回滚完成。
        try requireFullyVerified(
            scannedPaths: group.encryptedPaths,
            verifiedPaths: verified.verifiedPaths,
            logicalPath: logicalPath)
        let plaintext = verified.data
        let plainHash = Self.sha256Hex(plaintext)
        // 全部明文副本先与密文内容比对：不一致抛错保全两边，
        // 不覆盖、不删；一致的明文副本收尾时全部清理。
        var verifiedPlainPaths: [String] = []
        if let plain = try await verifiedPlainCopies(
            paths: group.plainPaths, logicalPath: logicalPath) {
            guard Self.sha256Hex(plain.data) == plainHash else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            try requireFullyVerified(
                scannedPaths: group.plainPaths,
                verifiedPaths: plain.verifiedPaths,
                logicalPath: logicalPath)
            verifiedPlainPaths = plain.verifiedPaths
        }
        let plainPath = logicalPath
        if !verifiedPlainPaths.contains(plainPath) {
            if let existing = try await store.get(path: plainPath) {
                // 目标已有未验证明文（验证后新写入）：相同才
                // 收尾，不同抛错保全，不覆盖。
                guard Self.sha256Hex(existing) == plainHash else {
                    throw BearySyncEncryptionMigrationError.verificationFailed(
                        logicalPath: logicalPath)
                }
            } else {
                // 写前紧贴复读：目标仍不存在或同内容才写，
                // 异内容抛冲突不覆盖。
                try await putAfterFinalRecheck(
                    path: plainPath, data: plaintext,
                    logicalPath: logicalPath
                ) { existing in
                    existing.map { Self.sha256Hex($0) == plainHash } ?? true
                }
                guard let readBack = try await store.get(path: plainPath),
                      Self.sha256Hex(readBack) == plainHash else {
                    throw BearySyncEncryptionMigrationError.verificationFailed(logicalPath: logicalPath)
                }
            }
        }
        manifest.files[logicalPath] = BearySyncManifestFileEntry(
            remotePath: plainPath,
            plainSHA256: plainHash,
            size: Int64(plaintext.count),
            state: .plain,
            keyID: nil)
        // 回滚未完成前清单仍加密：中途其他设备仍按加密态双读。
        try await saveManifest(manifest, encryptedWith: cipher)
        for path in verified.verifiedPaths where path != plainPath {
            try await deleteVerified(
                path: path, logicalPath: logicalPath,
                expectedPlainHash: plainHash,
                decode: { data in
                    try self.checkHeaderKey(data, expected: self.cipher.keyID)
                    return try self.cipher.decrypt(data, logicalPath: logicalPath)
                })
        }
        for path in verifiedPlainPaths where path != plainPath {
            try await deleteVerified(
                path: path, logicalPath: logicalPath,
                expectedPlainHash: plainHash, decode: { $0 })
        }
    }

    /// 已是明文载荷的收尾：名字若还是密文名（关闭中途/旧版
    /// 混写），搬回明文名再删全部验证过的明文副本；一份都
    /// 读不到抛错保持未完成，下轮重扫确认真删。
    private func finishPlainGroup(_ group: FileGroup,
                                  manifest: inout BearySyncEncryptionManifest) async throws {
        let logicalPath = group.logicalPath
        guard let plain = try await verifiedPlainCopies(
            paths: group.plainPaths, logicalPath: logicalPath) else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        try requireFullyVerified(
            scannedPaths: group.plainPaths,
            verifiedPaths: plain.verifiedPaths,
            logicalPath: logicalPath)
        let data = plain.data
        let plainHash = Self.sha256Hex(data)
        if !plain.verifiedPaths.contains(logicalPath) {
            if let existing = try await store.get(path: logicalPath) {
                guard Self.sha256Hex(existing) == plainHash else {
                    throw BearySyncEncryptionMigrationError.verificationFailed(
                        logicalPath: logicalPath)
                }
            } else {
                // 写前紧贴复读：目标仍不存在或同内容才写，
                // 异内容抛冲突不覆盖。
                try await putAfterFinalRecheck(
                    path: logicalPath, data: data,
                    logicalPath: logicalPath
                ) { existing in
                    existing.map { Self.sha256Hex($0) == plainHash } ?? true
                }
                guard let readBack = try await store.get(path: logicalPath),
                      Self.sha256Hex(readBack) == plainHash else {
                    throw BearySyncEncryptionMigrationError.verificationFailed(
                        logicalPath: logicalPath)
                }
            }
        }
        let entry = BearySyncManifestFileEntry(
            remotePath: logicalPath,
            plainSHA256: plainHash,
            size: Int64(data.count),
            state: .plain,
            keyID: nil)
        if manifest.files[logicalPath] != entry {
            manifest.files[logicalPath] = entry
            try await saveManifest(manifest, encryptedWith: cipher)
        }
        for path in plain.verifiedPaths where path != logicalPath {
            try await deleteVerified(
                path: path, logicalPath: logicalPath,
                expectedPlainHash: plainHash, decode: { $0 })
        }
    }

    // MARK: 换密钥

    /// 全量重加密到新钥匙。逐个：旧密文解密 -> 新钥匙加密 ->
    /// 传新密文名 -> 回读校验 -> 清单条目切新 keyID（清单本体
    /// 仍旧钥匙加密）-> 删旧密文。全部完成后清单标记切新 keyID
    /// 并改用新钥匙加密清单。成功返回后调用方才删旧钥匙历史槽；
    /// 中断重调同一 newCipher 续跑（已换的按密文头 keyID 跳过）。
    @discardableResult
    func rotateKey(to newCipher: BearySyncPayloadCipher,
                   progress: ((BearySyncMigrationProgress) -> Void)? = nil) async throws -> BearySyncMigrationProgress {
        try beginRun()
        defer { running = false }
        var manifest = try await loadManifest()
        guard var mark = manifest.encryption else {
            throw BearySyncEncryptionMigrationError.notEnabled
        }
        guard mark.keyID == cipher.keyID || mark.keyID == newCipher.keyID else {
            throw BearySyncEncryptionMigrationError.keyMismatch(expected: cipher.keyID, found: mark.keyID)
        }
        let oldCipher = cipher
        let groups = try await scanGroups(extraCipher: newCipher)
        var done = 0
        progress?(BearySyncMigrationProgress(done: 0, total: groups.count))
        for group in groups {
            try await rotateGroup(group, oldCipher: oldCipher, newCipher: newCipher, manifest: &manifest)
            done += 1
            progress?(BearySyncMigrationProgress(done: done, total: groups.count))
        }
        mark.keyID = newCipher.keyID
        mark.migrationDone = true
        mark.fileNamesEncrypted = true
        mark.completedAt = now()
        manifest.encryption = mark
        try await saveManifest(manifest, encryptedWith: newCipher)
        cipher = newCipher
        return BearySyncMigrationProgress(done: done, total: groups.count)
    }

    private func rotateGroup(_ group: FileGroup,
                             oldCipher: BearySyncPayloadCipher,
                             newCipher: BearySyncPayloadCipher,
                             manifest: inout BearySyncEncryptionManifest) async throws {
        let logicalPath = group.logicalPath
        // 换密钥期间冒出的明文（旧设备新写）一并加密到新钥匙；
        // 全部明文副本逐份比对后全部清理。
        if group.encryptedPaths.isEmpty {
            guard let plain = try await verifiedPlainCopies(
                paths: group.plainPaths, logicalPath: logicalPath) else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            try requireFullyVerified(
                scannedPaths: group.plainPaths,
                verifiedPaths: plain.verifiedPaths,
                logicalPath: logicalPath)
            let plainHash = Self.sha256Hex(plain.data)
            let newPath = try await putVerified(
                plaintext: plain.data, logicalPath: logicalPath,
                with: newCipher, manifest: &manifest,
                manifestCipher: oldCipher)
            for path in plain.verifiedPaths where path != newPath {
                try await deleteVerified(
                    path: path, logicalPath: logicalPath,
                    expectedPlainHash: plainHash, decode: { $0 })
            }
            return
        }
        // 新旧密文副本分类（中断续跑时两份并存）。验证时已
        // 不存在的副本不进删除集合。
        var copies: [(path: String, data: Data, isNew: Bool)] = []
        for path in group.encryptedPaths {
            guard let data = try await store.get(path: path) else { continue }
            let headerKey = oldCipher.headerKeyID(data) ?? newCipher.headerKeyID(data)
            if headerKey == newCipher.keyID {
                copies.append((path, data, true))
            } else if headerKey == oldCipher.keyID {
                copies.append((path, data, false))
            } else {
                throw BearySyncEncryptionMigrationError.keyMismatch(
                    expected: oldCipher.keyID, found: headerKey ?? "unknown")
            }
        }
        if copies.isEmpty {
            // 密文副本全读不到：明文还在则加密到新钥匙收尾；
            // 一份都读不到抛错保持换钥未完成，下轮重扫确认。
            guard let plain = try await verifiedPlainCopies(
                paths: group.plainPaths, logicalPath: logicalPath) else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            try requireFullyVerified(
                scannedPaths: group.plainPaths,
                verifiedPaths: plain.verifiedPaths,
                logicalPath: logicalPath)
            let plainHash = Self.sha256Hex(plain.data)
            let newPath = try await putVerified(
                plaintext: plain.data, logicalPath: logicalPath,
                with: newCipher, manifest: &manifest,
                manifestCipher: oldCipher)
            for path in plain.verifiedPaths where path != newPath {
                try await deleteVerified(
                    path: path, logicalPath: logicalPath,
                    expectedPlainHash: plainHash, decode: { $0 })
            }
            return
        }
        // 全量校验：扫描到的密文副本缺一份未验证即抛冲突，
        // 不覆盖、不删余、不标换钥完成。
        try requireFullyVerified(
            scannedPaths: group.encryptedPaths,
            verifiedPaths: copies.map { $0.path },
            logicalPath: logicalPath)
        // 新旧副本逐份解密比对：不一致抛错保全，不覆盖删余。
        var plaintext: Data?
        for copy in copies {
            let plain = try (copy.isNew
                ? newCipher.decrypt(copy.data, logicalPath: logicalPath)
                : oldCipher.decrypt(copy.data, logicalPath: logicalPath))
            if let plaintext,
               Self.sha256Hex(plaintext) != Self.sha256Hex(plain) {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            plaintext = plain
        }
        guard let plaintext else {
            throw BearySyncEncryptionMigrationError.verificationFailed(
                logicalPath: logicalPath)
        }
        let plainHash = Self.sha256Hex(plaintext)
        // 并存的全部明文副本先与密文内容比对：不一致抛错
        // 保全，不删；一致的收尾时全部清理，可重试。
        var verifiedPlainPaths: [String] = []
        if let plain = try await verifiedPlainCopies(
            paths: group.plainPaths, logicalPath: logicalPath) {
            guard Self.sha256Hex(plain.data) == plainHash else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
            try requireFullyVerified(
                scannedPaths: group.plainPaths,
                verifiedPaths: plain.verifiedPaths,
                logicalPath: logicalPath)
            verifiedPlainPaths = plain.verifiedPaths
        }
        let newPath = try await putVerified(plaintext: plaintext, logicalPath: logicalPath,
                                            with: newCipher, manifest: &manifest,
                                            manifestCipher: oldCipher)
        for copy in copies where copy.path != newPath {
            let isNew = copy.isNew
            try await deleteVerified(
                path: copy.path, logicalPath: logicalPath,
                expectedPlainHash: plainHash,
                decode: { data in
                    try (isNew
                        ? newCipher.decrypt(data, logicalPath: logicalPath)
                        : oldCipher.decrypt(data, logicalPath: logicalPath))
                })
        }
        for path in verifiedPlainPaths where path != newPath {
            try await deleteVerified(
                path: path, logicalPath: logicalPath,
                expectedPlainHash: plainHash, decode: { $0 })
        }
    }

    /// 加密上传 + 回读校验 + 清单条目落盘，返回密文路径。
    @discardableResult
    private func putVerified(plaintext: Data,
                             logicalPath: String,
                             with putCipher: BearySyncPayloadCipher,
                             manifest: inout BearySyncEncryptionManifest,
                             manifestCipher: BearySyncPayloadCipher) async throws -> String {
        let plainHash = Self.sha256Hex(plaintext)
        let encryptedPath = putCipher.remotePath(forLogicalPath: logicalPath)
        var verified = false
        if let existing = try await store.get(path: encryptedPath) {
            if putCipher.isEncrypted(existing),
               let decrypted = try? putCipher.decrypt(existing, logicalPath: logicalPath),
               Self.sha256Hex(decrypted) == plainHash {
                verified = true
            } else if Self.sha256Hex(existing) != plainHash {
                // 目标已有未验证内容（异内容密文/明文或异钥匙
                // 密文）：不覆盖，抛错待重扫逐份比对保全。
                // 同内容明文落在密文名下才可原地换成密文。
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: logicalPath)
            }
        }
        if !verified {
            let ciphertext = try putCipher.encrypt(plaintext, logicalPath: logicalPath)
            // 写前紧贴复读：目标仍不存在、同内容明文或同
            // 内容密文才覆盖，异内容抛冲突不覆盖。
            try await putAfterFinalRecheck(
                path: encryptedPath, data: ciphertext,
                logicalPath: logicalPath
            ) { existing in
                guard let existing else { return true }
                if Self.sha256Hex(existing) == plainHash { return true }
                guard putCipher.isEncrypted(existing),
                      let decrypted = try? putCipher.decrypt(
                        existing, logicalPath: logicalPath)
                else { return false }
                return Self.sha256Hex(decrypted) == plainHash
            }
            guard let readBack = try await store.get(path: encryptedPath),
                  let decrypted = try? putCipher.decrypt(readBack, logicalPath: logicalPath),
                  Self.sha256Hex(decrypted) == plainHash else {
                throw BearySyncEncryptionMigrationError.verificationFailed(logicalPath: logicalPath)
            }
        }
        manifest.files[logicalPath] = BearySyncManifestFileEntry(
            remotePath: encryptedPath,
            plainSHA256: plainHash,
            size: Int64(plaintext.count),
            state: .encrypted,
            keyID: putCipher.keyID)
        try await saveManifest(manifest, encryptedWith: manifestCipher)
        return encryptedPath
    }

    // MARK: 清单重建

    struct RebuildResult {
        var manifest: BearySyncEncryptionManifest
        /// 密文名反解不出逻辑路径的文件：原样保留、不删，报给上层。
        var orphanPaths: [String]
        var plainCount: Int
        var encryptedCount: Int
    }

    /// 清单损坏恢复：全量扫描三桶，密文读头取 keyID、反解密文名
    /// 得逻辑路径，明文以路径为逻辑路径，重建条目与加密标记后
    /// 写回。设备标记随旧清单丢失（重建后各设备下轮同步重写）。
    /// 异钥匙密文解不开正文：条目 plainSHA256 留空、状态照记，
    /// 不删不改，等有钥匙的设备处理。
    /// 全部待扫对象：四桶 + 根目录 profile-assets.json
    /// （逻辑路径即根名，密文名落 meta 桶，见容器映射）。
    private func allObjects() async throws -> [BearySyncRemoteObject] {
        var objects: [BearySyncRemoteObject] = []
        for bucket in Self.buckets {
            objects += try await store.list(prefix: bucket)
        }
        if let data = try await store.get(path: "profile-assets.json") {
            objects.append(BearySyncRemoteObject(
                path: "profile-assets.json", size: Int64(data.count)))
        }
        return objects
    }

    func rebuildManifest() async throws -> RebuildResult {
        try beginRun()
        defer { running = false }
        var manifest = BearySyncEncryptionManifest()
        var orphans: [String] = []
        var plainCount = 0
        var encryptedCount = 0
        var keyIDVotes: [String: Int] = [:]

        for object in try await allObjects() {
            if object.path == Self.manifestPath { continue }
            // 列出后读不到：可能刚被删、也可能正被旧设备换
            // 写。抛错保持迁移未完成，下轮重扫不再列出才算
            // 真删，不带着漏扫标完成。
            guard let data = try await store.get(path: object.path) else {
                throw BearySyncEncryptionMigrationError.verificationFailed(
                    logicalPath: object.path)
            }
            if cipher.isEncrypted(data) {
                encryptedCount += 1
                let headerKey = cipher.headerKeyID(data) ?? "unknown"
                keyIDVotes[headerKey, default: 0] += 1
                guard let logicalPath = cipher.logicalPath(forRemotePath: object.path) else {
                    orphans.append(object.path)
                    continue
                }
                var plainHash = ""
                var plainSize = object.size
                if headerKey == cipher.keyID,
                   let plain = try? cipher.decrypt(data, logicalPath: logicalPath) {
                    plainHash = Self.sha256Hex(plain)
                    plainSize = Int64(plain.count)
                }
                manifest.files[logicalPath] = BearySyncManifestFileEntry(
                    remotePath: object.path,
                    plainSHA256: plainHash,
                    size: plainSize,
                    state: .encrypted,
                    keyID: headerKey)
            } else {
                plainCount += 1
                // 明文载荷落在密文名下（混写）也归回逻辑路径。
                let logicalPath = cipher.logicalPath(
                    forRemotePath: object.path) ?? object.path
                manifest.files[logicalPath] = BearySyncManifestFileEntry(
                    remotePath: object.path,
                    plainSHA256: Self.sha256Hex(data),
                    size: Int64(data.count),
                    state: .plain,
                    keyID: nil)
            }
        }

        if encryptedCount > 0 {
            let dominantKey = keyIDVotes.max(by: { $0.value < $1.value })?.key ?? cipher.keyID
            manifest.encryption = BearySyncEncryptionMark(
                keyID: dominantKey,
                migrationDone: plainCount == 0,
                startedAt: now(),
                completedAt: plainCount == 0 ? now() : nil)
            // 本机钥匙与云端不一致时清单只能明文写回（写密文也
            // 没人解得开）；有钥匙的设备下轮同步会重新加密清单。
            try await saveManifest(manifest,
                                   encryptedWith: dominantKey == cipher.keyID ? cipher : nil)
        } else {
            try await saveManifest(manifest, encryptedWith: nil)
        }
        return RebuildResult(manifest: manifest, orphanPaths: orphans.sorted(),
                             plainCount: plainCount, encryptedCount: encryptedCount)
    }

    // MARK: 扫描分组

    /// 同一逻辑文件在云端的明文/密文两份（迁移中断时并存）。
    private struct FileGroup {
        var logicalPath: String
        /// 明文副本（明文名与密文名下各一份时两份都在）。
        var plainPaths: [String] = []
        /// 组代表：优先明文名那份。
        var plainPath: String? {
            plainPaths.first { $0 == logicalPath } ?? plainPaths.first
        }
        /// 密文副本（换密钥中断时新旧两份并存，都要收尾清理）。
        var encryptedPaths: [String] = []
        var encryptedPath: String? { encryptedPaths.first }
    }

    /// 扫三桶按逻辑路径分组。明文路径即逻辑路径；密文靠反解
    /// 密文名归组，反解不出的不进组（迁移不动它，重建时报孤儿）。
    /// 注：分类要读文件头，当前 store 口是整文件 get；大媒体
    /// 分块流式（片 1/2）接入时在此换 head 读取，引擎逻辑不变。
    private func scanGroups(extraCipher: BearySyncPayloadCipher? = nil) async throws -> [FileGroup] {
        var groups: [String: FileGroup] = [:]
        for object in try await allObjects() {
            if object.path == Self.manifestPath { continue }
            guard let data = try await store.get(path: object.path) else { continue }
            if cipher.isEncrypted(data) {
                // 密文名反解、旧明文名原样（待改名组）、异钥匙
                // 密文名解不出不进组（迁移不动它）。
                guard let logicalPath = cipher.logicalPath(forRemotePath: object.path)
                    ?? extraCipher?.logicalPath(forRemotePath: object.path) else { continue }
                var group = groups[logicalPath] ?? FileGroup(logicalPath: logicalPath)
                group.encryptedPaths.append(object.path)
                groups[logicalPath] = group
            } else {
                // 明文载荷：旧明文名即逻辑路径；落在密文名下
                // （混写）反解归组，加密替换时原地覆盖密文名。
                let logicalPath = cipher.logicalPath(forRemotePath: object.path)
                    ?? extraCipher?.logicalPath(forRemotePath: object.path)
                    ?? object.path
                var group = groups[logicalPath] ?? FileGroup(logicalPath: logicalPath)
                group.plainPaths.append(object.path)
                groups[logicalPath] = group
            }
        }
        return groups.values.sorted { $0.logicalPath < $1.logicalPath }
    }

    // MARK: 工具

    private func beginRun() throws {
        if running { throw BearySyncEncryptionMigrationError.busy }
        running = true
    }

    private func checkHeaderKey(_ data: Data, expected: String) throws {
        if let found = cipher.headerKeyID(data), found != expected {
            throw BearySyncEncryptionMigrationError.keyMismatch(expected: expected, found: found)
        }
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
