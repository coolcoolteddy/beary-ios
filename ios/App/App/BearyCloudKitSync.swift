import CloudKit
import CryptoKit
import Foundation

// ===== Beary iCloud 同步引擎 P1：日记腿 =====
//
// Li 2026-12-09 定：iCloud 是 1.0 默认同步路（iPhone／iPad 之间默认走
// iCloud；安卓互通只走局域网；服务器同步不出）。
//
// P1 只做日记腿：文字＋压缩图＋压缩视频＋Live Photo，走 CKSyncEngine＋
// 自定义 zone BearySync，recordName 确定性（entry-<id>，见
// BearyCloudKitMapping）。原图视频 1.0 不同步，只留 originalPending=1
// 标记；回收站／草稿／日记本／设置同步是 P2；详情页 iCloud 节／
// quotaExceeded 分支／静默推送不在 P1。
//
// 读路径：不直接 CKQuery——读走引擎＋内存镜像（mirror）。fetchEntries
// 先推后拉（见 pushThenPull）：本机有、云上没有或本机更新的日记先推上
// 云，再拉全量进镜像、按页从镜像出。只拉不推会在 finishDiaryRun 把
// 没推过的本机日记当已删处理（见 BearyEntrySync.finishDiaryRun 的
// “拉取集合即全集”语义），所以推是必需的、不是优化。
//
// 引擎状态（CKSyncEngine.StateSerialization）P1 不落盘：每次启动以
// nil 建引擎、全量拉一次重建镜像；待发改动不落盘，靠推阶段从本地
// store 重新推导。镜像只活在内存里，进程死即丢，不存在“旧镜像＋新
// token”的错位。
//
// 媒体内容寻址：Caches/icloud-media/<sha256>，图片／实况视频／视频／
// 海报一律按字节 SHA-256 存取；record 上只挂 asset，keys 恒在（见
// BearyCloudKitMapping）。下载先查本地缓存去重；旧服务端 key 的图
// 没有本地字节，keys 照走、显示走服务端 CDN。
//
// 暗格照常上云（Li 2026-12-09 20:55 定，20:48 的“不上云”作废）：
// 已归档（isArchived）的日记与普通日记一样推拉，archived 标记随
// mapping 同步，别的设备拉回后同样归档。暗格不进通知引用／全文索引／
// 快照／留灯抽取是别的面的白名单规则，不归同步管。
//
// 测试进程无 iCloud entitlement：任何 CloudKit API 调用都会杀掉
// xctest host（见 icloud-p1/STATUS.md）。所以 init 不碰 CloudKit；
// 引擎创建与 accountStatus 探针都只在 ubiquityIdentityToken 非空时
// 走；测试里 token 为 nil，refreshAvailability 在探针前即返回。
// SecTask* 在 iOS target 下编译不过，绝不用；CKContainer.default()
// 测试里是 nil，一律显式 identifier。

final class BearyCloudKitSync: BearySyncTransport, @unchecked Sendable {

    // MARK: - 常量

    static let containerIdentifier = "iCloud.com.teddyhn.beary"
    static let zoneName = BearyCloudKitRecord.zoneName
    static let mediaCacheFolder = "icloud-media"

    /// iCloud 同步总开关（UserDefaults）。Li 2026-12-09 定 iCloud 是
    /// 1.0 默认路：无存值时默认开；关掉即本地路（路由层不再建 transport）。
    private static let enabledDefaultsKey = "beary.icloudSync.enabled"

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledDefaultsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledDefaultsKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledDefaultsKey) }
    }

    // MARK: - BearySyncTransport

    let accountId: Int

    var transportKind: BearySyncTransportKind { .iCloud }

    /// 路由层挂的回调：探针由不可用变可用时触发一次 kick。
    var onAvailabilityChanged: ((Bool) -> Void)?

    /// 路由层挂的回调：Apple ID 变更时触发，路由层据此丢弃本 transport
    /// 并让下一轮 kick 重建（beary 登出不触发——iCloud 不依赖 beary 登录）。
    var onAccountChange: (() -> Void)?

    var isAvailable: Bool {
        Self.isEnabled && accountUsable
    }

    init(accountId: Int) {
        self.accountId = accountId
    }

    // MARK: - 可用性探针（token 门控，CI 安全）

    private let stateLock = NSLock()
    private var _accountUsable = false

    private var accountUsable: Bool {
        get { stateLock.withLock { _accountUsable } }
        set { stateLock.withLock { _accountUsable = newValue } }
    }

    /// 探针：无 iCloud 账号（ubiquityIdentityToken 为 nil）即不可用，
    /// 不调任何 CloudKit API；有 token 才问 accountStatus。
    /// 只在变不可用 -> 可用时回调一次 onAvailabilityChanged。
    func refreshAvailability() {
        guard FileManager.default.ubiquityIdentityToken != nil else {
            accountUsable = false
            return
        }
        CKContainer(identifier: Self.containerIdentifier).accountStatus { [weak self] status, _ in
            let usable = (status == .available)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let was = self.accountUsable
                self.accountUsable = usable
                if usable && !was {
                    self.onAvailabilityChanged?(true)
                }
            }
        }
    }

    /// 停掉引擎、清空镜像与待发集。Apple ID 变更与路由层丢弃时调用；
    /// beary 登出不调（iCloud 轮次不依赖 beary 登录，见路由层）。
    func stop() {
        let engine = stateLock.withLock { () -> CKSyncEngine? in
            let engine = self.engine
            self.engine = nil
            self.engineZoneReady = false
            self.mirror = [:]
            self.bookmarkMirror = [:]
            self.profileAssetsMirror = nil
            self.pendingSaves = [:]
            self.pendingDeletes = []
            self.lastSendErrors = [:]
            return engine
        }
        if let engine {
            Task { await engine.cancelOperations() }
        }
    }

    // MARK: - 媒体缓存（内容寻址）

    /// 内容哈希判定：64 位十六进制即 iCloud 内容寻址 key；服务端 key
    /// （beary/... 路径）一律不是。
    static func isContentHash(_ key: String) -> Bool {
        guard key.count == 64 else { return false }
        return key.allSatisfy { $0.isHexDigit }
    }

    static func mediaCacheDirectory() -> URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent(mediaCacheFolder, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 内容 key 对应的本地缓存文件（不存在即 nil；只认内容哈希）。
    /// 媒体缓存没有时回落小资产持久目录（头像等 profile-assets 字节
    /// 的唯一副本在那里，Caches 被清后加载器仍能按哈希读到）。
    /// 孤儿字节保全区（142 旧图找回）：媒体缓存是 Caches，系统可
    /// 随时回收——历史迁移的字节若只剩孤儿形态躺在 Caches 里，被清
    /// 即真丢。迁移扫把缓存哈希文件复制一份到 Application Support
    /// 保全区（不删缓存原件），加载器按哈希读时保全区兜底。
    static func mediaRescueDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("media-rescue", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func localMediaFileURL(forKey key: String) -> URL? {
        guard isContentHash(key) else { return nil }
        let url = mediaCacheDirectory().appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let rescued = mediaRescueDirectory().appendingPathComponent(key)
        if FileManager.default.fileExists(atPath: rescued.path) { return rescued }
        return BearyProfileAssetsStore.persistentFileURL(forHash: key)
    }

    static func localMediaData(forKey key: String) -> Data? {
        guard let url = localMediaFileURL(forKey: key) else { return nil }
        return try? Data(contentsOf: url)
    }

    /// 图片 URL 里的内容哈希 key：teddyhn.com/beary/api/images/<64-hex>
    /// （缩略图 key 带 _t 后缀，先剥掉）；非本站 URL、非内容哈希一律 nil。
    /// 媒体迁移片6：内容哈希即本地引用，读图只认本机字节——加载器凭
    /// 本判定区分「未同步」与历史服务端 key，后者才允许走网络取回。
    static func contentHashKey(forImageURL url: URL) -> String? {
        guard let host = url.host?.lowercased(),
              host == "teddyhn.com" || host.hasSuffix(".teddyhn.com") else { return nil }
        let parts = url.pathComponents
        guard parts.count >= 5, parts[1] == "beary", parts[2] == "api", parts[3] == "images" else { return nil }
        var key = parts[4]
        if key.hasSuffix("_t") { key = String(key.dropLast(2)) }
        return isContentHash(key) ? key : nil
    }

    /// 图片加载器的本地缓存命中：内容哈希 URL 只查本机媒体缓存。
    static func localMediaData(forImageURL url: URL) -> Data? {
        guard let key = contentHashKey(forImageURL: url) else { return nil }
        return localMediaData(forKey: key)
    }

    /// 字节写入内容缓存（已存在即去重），返回内容哈希 key。
    @discardableResult
    static func cacheMediaData(_ data: Data) -> String {
        let hash = BearyCrypto.sha256Hex(data)
        let url = mediaCacheDirectory().appendingPathComponent(hash)
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url, options: [.atomic])
        }
        return hash
    }

    /// 文件流式进缓存：边读边算 SHA-256、边写临时文件，哈希出来后按哈希
    /// 落盘（已存在即删临时文件去重）；整文件永不进内存。取消即删临时
    /// 文件、报 .cancelled。
    static func cacheMediaFile(
        at url: URL,
        totalBytes: Int64,
        progress: ((Int64, Int64) -> Void)?,
        isCancelled: () -> Bool
    ) throws -> String {
        let cacheDir = mediaCacheDirectory()
        let tempURL = cacheDir.appendingPathComponent(UUID().uuidString + ".tmp")
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)
        let readHandle = try FileHandle(forReadingFrom: url)
        defer { try? readHandle.close() }
        let writeHandle = try FileHandle(forWritingTo: tempURL)
        defer { try? writeHandle.close() }
        var hasher = SHA256()
        var read: Int64 = 0
        while true {
            if isCancelled() {
                try? FileManager.default.removeItem(at: tempURL)
                throw APIError.cancelled
            }
            guard let chunk = try readHandle.read(upToCount: 1 * 1024 * 1024), !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            try writeHandle.write(contentsOf: chunk)
            read += Int64(chunk.count)
            progress?(read, totalBytes)
        }
        let hash = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        let dest = cacheDir.appendingPathComponent(hash)
        if FileManager.default.fileExists(atPath: dest.path) {
            try? FileManager.default.removeItem(at: tempURL)
        } else {
            try FileManager.default.moveItem(at: tempURL, to: dest)
        }
        return hash
    }

    // MARK: - dataUrl 解码（uploadImage 的云端 base64 契约）

    private static func dataFromDataURL(_ url: String) -> Data? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    private static func mimeTypeFromDataURL(_ url: String) -> String? {
        guard url.hasPrefix("data:") else { return nil }
        let header = url.dropFirst(5).prefix(while: { $0 != "," && $0 != ";" })
        return header.isEmpty ? nil : String(header)
    }

    // MARK: - 引擎与镜像

    private var engine: CKSyncEngine?
    private var engineZoneReady = false

    /// 镜像：entry id -> 最新 zone 记录。只在 fetchChanges 回包后完整；
    /// 进程启动时为空，第一次 fetchEntries 即全量拉起。
    private var mirror: [String: CKRecord] = [:]

    /// 收藏镜像：entry id -> 最新 zone 收藏记录，与 mirror 同生命周期。
    private var bookmarkMirror: [String: CKRecord] = [:]
    /// profile-assets 镜像：zone 里那条单例记录，与 mirror 同生命周期。
    private var profileAssetsMirror: CKRecord?
    private var pendingSaves: [CKRecord.ID: CKRecord] = [:]
    private var pendingDeletes: Set<CKRecord.ID> = []
    private var lastSendErrors: [CKRecord.ID: Error] = [:]

    /// uploadMedia / uploadMediaFile 记下的图宽高（key -> [w, h]）：
    /// 发布流里图先传后发，publishEntry 拿到的 Entry 本身不带 imgDims，
    /// 建 record 前用这张表补上；进程内有效，丢了只缺 dims、不缺图。
    private var mediaDimsByHash: [String: [Int]] = [:]

    private func nowMs() -> Int {
        Int(Date().timeIntervalSince1970 * 1000)
    }

    private func recordID(for entryId: String) -> CKRecord.ID {
        CKRecord.ID(recordName: BearyCloudKitRecord.entryRecordName(entryId: entryId),
                    zoneID: BearyCloudKitRecord.zoneID())
    }

    private func entryId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("entry-") else { return nil }
        return String(name.dropFirst("entry-".count))
    }

    private func bookmarkId(from recordID: CKRecord.ID) -> String? {
        let name = recordID.recordName
        guard name.hasPrefix("bookmark-") else { return nil }
        return String(name.dropFirst("bookmark-".count))
    }

    private func isProfileAssetsRecord(_ recordID: CKRecord.ID) -> Bool {
        recordID.recordName == BearyCloudKitRecord.profileAssetsRecordName
    }

    /// 引擎就绪（懒建、token 门控）：无 iCloud 账号时抛 .network，调用方
    /// 按失败走（轮次放弃，不删本地数据）。zone 只建一次；建 zone 失败
    /// 不抛——后续 fetch 会把真实错误（zone 不存在等）报出来。
    private func ensureEngine() async throws {
        if stateLock.withLock({ engine }) != nil { return }
        guard FileManager.default.ubiquityIdentityToken != nil else {
            throw APIError.network(Self.noICloudError())
        }
        let database = CKContainer(identifier: Self.containerIdentifier).privateCloudDatabase
        let created = CKSyncEngine(CKSyncEngine.Configuration(database: database, stateSerialization: nil, delegate: self))
        stateLock.withLock {
            engine = created
            reannouncePendingLocked()
        }
        if !stateLock.withLock({ engineZoneReady }) {
            do {
                _ = try await database.save(CKRecordZone(zoneName: Self.zoneName))
                stateLock.withLock { engineZoneReady = true }
            } catch {
                BearyLog.debug(tag: "BearyCloudKitSync", "create zone failed: %@", error.localizedDescription)
            }
        }
    }

    /// 待发集重报给新引擎（引擎每次启动都是新的，state 不落盘）。
    /// 只在 stateLock 内调用。
    private func reannouncePendingLocked() {
        guard let engine else { return }
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for id in pendingSaves.keys { changes.append(.saveRecord(id)) }
        for id in pendingDeletes { changes.append(.deleteRecord(id)) }
        if !changes.isEmpty {
            engine.state.add(pendingRecordZoneChanges: changes)
        }
    }

    private func enqueueSave(_ record: CKRecord) {
        stateLock.withLock {
            pendingSaves[record.recordID] = record
            engine?.state.add(pendingRecordZoneChanges: [.saveRecord(record.recordID)])
        }
    }

    private func enqueueDelete(entryId: String) {
        let id = recordID(for: entryId)
        stateLock.withLock {
            pendingSaves.removeValue(forKey: id)
            pendingDeletes.insert(id)
            engine?.state.add(pendingRecordZoneChanges: [.deleteRecord(id)])
        }
    }

    private func hasPendingChanges() -> Bool {
        stateLock.withLock { !pendingSaves.isEmpty || !pendingDeletes.isEmpty }
    }

    /// 发掉待发集；发完检查本批的失败记录，有失败即抛（调用方按失败走）。
    /// 发之前未入队的改动不归本调用管。
    private func sendPending() async throws {
        try await ensureEngine()
        guard let engine = stateLock.withLock({ engine }) else { return }
        guard hasPendingChanges() else { return }
        // 本轮失败集先清：delegate 在 sendChanges 期间写入，返回后只读本轮的。
        stateLock.withLock { lastSendErrors = [:] }
        try await engine.sendChanges()
        if let error = stateLock.withLock({ lastSendErrors.values.first }) {
            throw error
        }
    }

    /// 拉一次（增量；首次为全量），镜像随 delegate 的
    /// .fetchedRecordZoneChanges 事件重建；返回时镜像即完整。
    /// 拉完把新到的 asset 文件拷进内容缓存（已存在即跳过）。
    private func pullLatest() async throws {
        try await ensureEngine()
        guard let engine = stateLock.withLock({ engine }) else { return }
        try await engine.fetchChanges()
        let records = stateLock.withLock { Array(mirror.values) }
        for record in records {
            guard let entry = BearyCloudKitRecord.entry(from: record) else { continue }
            cacheAssets(for: entry, record: record)
        }
        if let profileRecord = stateLock.withLock({ profileAssetsMirror }) {
            cacheProfileAssetsAssets(record: profileRecord)
        }
    }

    /// profile-assets 记录上的 asset 落盘：头像单份＋表情／评论图
    /// 两组平行列表（hashes 与 assets 同序同长）逐份进小资产持久
    /// 目录（＋媒体缓存镜像），哈希对不上即丢弃该份。已有字节时
    /// 跳过（内容寻址，同哈希同字节）。
    private func cacheProfileAssetsAssets(record: CKRecord) {
        if let hash = BearyCloudKitRecord.string(record, "avatarHash"),
           BearyProfileAssetsStore.persistentFileURL(forHash: hash) == nil,
           let asset = record["avatarAsset"] as? CKAsset,
           let fileURL = asset.fileURL,
           let data = try? Data(contentsOf: fileURL) {
            _ = BearyProfileAssetsStore.storeAssetData(data, expectedHash: hash)
        }
        cacheProfileAssetList(record: record, hashesField: "emojiHashes", assetsField: "emojiAssets")
        cacheProfileAssetList(record: record, hashesField: "commentHashes", assetsField: "commentAssets")
    }

    private func cacheProfileAssetList(record: CKRecord, hashesField: String, assetsField: String) {
        guard let hashes = BearyCloudKitRecord.stringArray(record, hashesField),
              let assets = record[assetsField] as? [CKAsset],
              hashes.count == assets.count else { return }
        for (hash, asset) in zip(hashes, assets) {
            guard BearyProfileAssetsStore.persistentFileURL(forHash: hash) == nil,
                  let fileURL = asset.fileURL,
                  let data = try? Data(contentsOf: fileURL) else { continue }
            _ = BearyProfileAssetsStore.storeAssetData(data, expectedHash: hash)
        }
    }

    /// 镜像里的 asset 文件拷进内容缓存：字段名与 key 的对应见 attachAssets
    ///（image<i>/live<i> 按 images 位置对齐，video0/poster0 走 video 字段）。
    private func cacheAssets(for entry: Entry, record: CKRecord) {
        func store(assetField: String, key: String?) {
            guard let key, Self.isContentHash(key),
                  let asset = record[assetField] as? CKAsset,
                  let fileURL = asset.fileURL,
                  Self.localMediaFileURL(forKey: key) == nil else { return }
            let dest = Self.mediaCacheDirectory().appendingPathComponent(key)
            try? FileManager.default.copyItem(at: fileURL, to: dest)
        }
        if let images = entry.images {
            for (index, key) in images.enumerated() {
                store(assetField: "image\(index)", key: key)
                if let liveKey = entry.liveVideos?[key] {
                    store(assetField: "live\(index)", key: liveKey)
                }
            }
        }
        store(assetField: "video0", key: entry.videoKey)
        store(assetField: "poster0", key: entry.videoPosterKey)
    }

    private func mirrorEntries() -> [Entry] {
        let records = stateLock.withLock { Array(mirror.values) }
        let entries = records.compactMap { BearyCloudKitRecord.entry(from: $0) }
        return entries.sorted {
            let leftCreated = $0.createdAt ?? 0
            let rightCreated = $1.createdAt ?? 0
            if leftCreated != rightCreated { return leftCreated > rightCreated }
            return ($0.id ?? "") > ($1.id ?? "")
        }
    }

    private func mirrorRecord(for entryId: String) -> CKRecord? {
        stateLock.withLock { mirror[entryId] }
    }

    // MARK: - 错误

    private static func noICloudError() -> NSError {
        NSError(domain: "BearyCloudKitSync", code: 0,
                userInfo: [NSLocalizedDescriptionKey: "iCloud account is not available"])
    }

    private static func isServerRecordChanged(_ error: Error) -> Bool {
        (error as? CKError)?.code == .serverRecordChanged
    }

    private static func isUnknownItem(_ error: Error) -> Bool {
        (error as? CKError)?.code == .unknownItem
    }

    private static func apiError(from error: Error) -> APIError {
        if let apiError = error as? APIError { return apiError }
        if let ckError = error as? CKError {
            switch ckError.code {
            case .notAuthenticated, .permissionFailure:
                return .authFailure(reason: "icloud", message: ckError.localizedDescription)
            default:
                return .network(ckError)
            }
        }
        return .network(error)
    }
}


// MARK: - BearySyncTransport: 读

extension BearyCloudKitSync {

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // scope / since / vis / forceRefresh 在 iCloud 路无意义（zone 里
        // 只有本人的日记；since 的增量由引擎的 fetchChanges 承担），
        // 与 LAN 忽略 since/vis/forceRefresh 同口径。
        Task {
            do {
                try await pushThenPull()
                let all = mirrorEntries()
                let clamped = max(1, min(BearySyncTransportDefaults.pageLimit, limit))
                let page: [Entry]
                if let before, let beforeId {
                    page = Array(all.filter { entry in
                        let created = entry.createdAt ?? 0
                        return created < before || (created == before && (entry.id ?? "") < beforeId)
                    }.prefix(clamped))
                } else {
                    page = Array(all.prefix(clamped))
                }
                completion(.success(EntryList(entries: page, mailboxCount: nil, trashCount: nil,
                                             tlCounts: nil, deliveredTotal: nil, recentPublished: nil)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        Task {
            do {
                try await pullLatest()
                guard let record = mirrorRecord(for: id),
                      let entry = BearyCloudKitRecord.entry(from: record) else {
                    completion(.failure(.notFound))
                    return
                }
                completion(.success(entry))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        // P1 回收站不同步（P2）：绝不回空页——空页会被 finishTrashRun 当成
        // “回收站已空”写盘、清空本机回收站。iCloud 路的 kick 会跳过回收
        // 站腿，所以这里正常走不到；走到即失败，不撒谎。
        completion(.failure(.network(NSError(domain: "BearyCloudKitSync", code: 1,
                                             userInfo: [NSLocalizedDescriptionKey: "trash sync is not available on the iCloud road (P2)"]))))
    }

    /// 先推后拉（本方法的核心不变量）：
    /// ① 拉一次建镜像（首次全量）；② 本机有、云上没有或本机更新的篇入队；
    /// ③ 本机回收站里的 id 若还在镜像里，入队删 zone 记录（删篇的传播）；
    /// ④ 发掉——失败即整轮失败，不进 finalize（本地数据不动）；
    /// ⑤ 再拉一次，拿发完后的最新态。
    /// 只拉不推会在 finishDiaryRun 把没推过的本机日记当已删处理，所以
    /// 推是必需的。
    private func pushThenPull() async throws {
        try await ensureEngine()
        try await pullLatest()
        // 推阶段读可读快照不用全量完整性口径（140 止血）：待同步篇
        // 使总数与标记对不上时 loadAllEntries 恒 nil，推阶段失明、
        // 本机新版（历史迁移哈希版）推不出去，随后拉回旧版盖回。
        // 本文件其余读本地处同口径（子集只少推／少删，不误删）。
        let local = BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        for entry in local {
            guard let entryId = entry.id, !entryId.isEmpty else { continue }
            if let remote = mirrorRecord(for: entryId) {
                let remoteUpdated = (remote["updatedAt"] as? NSNumber)?.int64Value ?? 0
                let localUpdated = Int64(entry.updatedAt ?? entry.createdAt ?? 0)
                if localUpdated > remoteUpdated {
                    guard let record = recordForPublish(entry: entry) else { continue }
                    enqueueSave(record)
                }
            } else {
                guard let record = recordForPublish(entry: entry) else { continue }
                enqueueSave(record)
            }
        }
        let trash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        for item in trash where mirrorRecord(for: item.id) != nil {
            enqueueDelete(entryId: item.id)
        }
        // 只留本机篇的 zone 副本待删：转换时没删掉的（离线等），同步
        // 轮次在这里兜底删。recordForPublish 只拦不推，旧记录不删就
        // 一直留在 iCloud、其他设备照常可见。
        for entry in local where entry.isDeviceOnly {
            if let entryId = entry.id, mirrorRecord(for: entryId) != nil {
                enqueueDelete(entryId: entryId)
            }
        }
        try await sendPending()
        try await pullLatest()
    }
}

// MARK: - BearySyncTransport: 收藏

extension BearyCloudKitSync {

    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        Task {
            do {
                try await pushThenPullBookmarks(local)
                let remote = stateLock.withLock { Array(bookmarkMirror.values) }
                    .compactMap { BearyCloudKitRecord.bookmark(from: $0) }
                completion(.success(remote))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// 收藏版先推后拉：本地记录逐条与镜像比对——镜像没有、或本地更新
    /// （bookmarkedAt 更大）时入队；相等即已同步，不重复发。
    private func pushThenPullBookmarks(_ local: [BearyBookmarkSyncRecord]) async throws {
        try await ensureEngine()
        try await pullLatest()
        for bookmark in local {
            guard let ckRecord = bookmarkRecord(for: bookmark) else { continue }
            enqueueSave(ckRecord)
        }
        try await sendPending()
        try await pullLatest()
    }

    /// 建待发收藏记录：镜像里有就地改（带 server change token），
    /// 没有才新建；本地不比镜像新时返回 nil（不用发）。
    private func bookmarkRecord(for bookmark: BearyBookmarkSyncRecord) -> CKRecord? {
        if let existing = stateLock.withLock({ bookmarkMirror[bookmark.entryId] }) {
            let remoteTime = (existing["bookmarkedAt"] as? NSNumber)?.int64Value ?? 0
            let remoteDeleted = (existing["deleted"] as? NSNumber)?.int64Value ?? 0
            if bookmark.bookmarkedAt < remoteTime { return nil }
            if bookmark.bookmarkedAt == remoteTime && bookmark.deleted == Int(remoteDeleted) { return nil }
            BearyCloudKitRecord.update(existing, with: bookmark)
            return existing
        }
        return BearyCloudKitRecord.record(forBookmark: bookmark)
    }
}

// MARK: - BearySyncTransport: profile-assets

extension BearyCloudKitSync {

    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        Task {
            do {
                let merged = try await pushThenPullProfileAssets(local)
                completion(.success(merged))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    /// profile-assets 版先推后拉：拉镜像 -> 本地与镜像合并 -> 合并集
    /// 与镜像不同才入队发（头像字节本机有就挂 CKAsset）-> 再拉一次
    /// 拿发完后的最新态（含对端期间的新改动与头像 asset 落盘）。
    /// 回去的是最终镜像集；镜像始终没有记录时回本地集（本轮已推，
    /// 下轮拉到即对齐），不回空集误导调用方清本地。
    private func pushThenPullProfileAssets(_ local: BearyProfileAssetsSet) async throws -> BearyProfileAssetsSet {
        try await ensureEngine()
        try await pullLatest()
        let remote = stateLock.withLock { profileAssetsMirror }
            .flatMap { BearyCloudKitRecord.profileAssets(from: $0) } ?? .empty
        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
        // 记录已对齐但镜像没挂头像字节、本机有字节时也要推一轮补挂
        // （首推设备当时没字节的残局，靠有字节的设备收尾）。
        let mirrorAssetHash = stateLock.withLock { profileAssetsMirror }
            .flatMap { record -> String? in
                guard record["avatarAsset"] as? CKAsset != nil else { return nil }
                return BearyCloudKitRecord.string(record, "avatarHash")
            }
        let needsAvatarAsset = merged.avatar.hash != nil
            && mirrorAssetHash != merged.avatar.hash
            && BearyProfileAssetsStore.hasAssetData(forHash: merged.avatar.hash ?? "")
        // 表情／评论图同理：镜像哈希列表缺本机有字节的活条目时补推一轮。
        let mirrorRecord = stateLock.withLock { profileAssetsMirror }
        let mirrorEmojiHashes = mirrorRecord
            .flatMap { BearyCloudKitRecord.stringArray($0, "emojiHashes") } ?? []
        let mirrorCommentHashes = mirrorRecord
            .flatMap { BearyCloudKitRecord.stringArray($0, "commentHashes") } ?? []
        let needsEmojiAssets = merged.liveEmojis.contains { record in
            !mirrorEmojiHashes.contains(record.hash)
                && BearyProfileAssetsStore.hasAssetData(forHash: record.hash)
        } || merged.liveCommentImageHashes.contains { hash in
            !mirrorCommentHashes.contains(hash)
                && BearyProfileAssetsStore.hasAssetData(forHash: hash)
        }
        if merged != remote || needsAvatarAsset || needsEmojiAssets {
            if let existing = stateLock.withLock({ profileAssetsMirror }) {
                BearyCloudKitRecord.update(existing, withProfileAssets: merged)
                attachProfileAssetsAssets(to: existing, set: merged)
                enqueueSave(existing)
            } else if let record = BearyCloudKitRecord.record(forProfileAssets: merged) {
                attachProfileAssetsAssets(to: record, set: merged)
                enqueueSave(record)
            }
            try await sendPending()
            try await pullLatest()
        }
        let final = stateLock.withLock { profileAssetsMirror }
            .flatMap { BearyCloudKitRecord.profileAssets(from: $0) }
        return final ?? merged
    }

    /// 挂 asset：头像单份＋表情／评论图两组平行列表。合并集引用
    /// 的字节本机有才挂新份；本机没有字节的活条目保留镜像上已有
    /// 的 asset 对（不因本机未同步到就把云端字节冲掉）；已删／
    /// 已截断的条目不再挂。头像本机无字节时清旧 asset（防哈希与
    /// 字节错位），等有字节的设备下一轮补挂。
    private func attachProfileAssetsAssets(to record: CKRecord, set: BearyProfileAssetsSet) {
        if let hash = set.avatar.hash {
            if let fileURL = BearyProfileAssetsStore.persistentFileURL(forHash: hash)
                ?? Self.localMediaFileURL(forKey: hash) {
                record["avatarAsset"] = CKAsset(fileURL: fileURL)
            } else {
                record["avatarAsset"] = nil
            }
        } else {
            record["avatarAsset"] = nil
        }
        attachProfileAssetList(
            to: record, hashes: set.liveEmojis.map { $0.hash }.sorted(),
            hashesField: "emojiHashes", assetsField: "emojiAssets")
        attachProfileAssetList(
            to: record, hashes: set.liveCommentImageHashes,
            hashesField: "commentHashes", assetsField: "commentAssets")
    }

    private func attachProfileAssetList(
        to record: CKRecord, hashes: [String], hashesField: String, assetsField: String
    ) {
        var assetByHash: [String: CKAsset] = [:]
        if let existingHashes = BearyCloudKitRecord.stringArray(record, hashesField),
           let assets = record[assetsField] as? [CKAsset],
           existingHashes.count == assets.count {
            for (hash, asset) in zip(existingHashes, assets) { assetByHash[hash] = asset }
        }
        var keptHashes: [String] = []
        var keptAssets: [CKAsset] = []
        for hash in hashes {
            if let fileURL = BearyProfileAssetsStore.persistentFileURL(forHash: hash)
                ?? Self.localMediaFileURL(forKey: hash) {
                keptHashes.append(hash)
                keptAssets.append(CKAsset(fileURL: fileURL))
            } else if let existing = assetByHash[hash] {
                keptHashes.append(hash)
                keptAssets.append(existing)
            }
        }
        if keptHashes.isEmpty {
            record[hashesField] = nil
            record[assetsField] = nil
        } else {
            record[hashesField] = keptHashes as CKRecordValue
            record[assetsField] = keptAssets as CKRecordValue
        }
    }
}

// MARK: - BearySyncTransport: 写

extension BearyCloudKitSync {

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        // visibility：iCloud 只存本人的私密日记，无公开档，忽略；
        // publishQuote：被引篇是自己的、会作为独立记录同步，忽略本旗标；
        // uploadProgress：图片在 publishEntry 之前已传完（uploadMedia），
        // 入 zone 本身无进度可报，忽略。
        Task {
            do {
                guard !clientReq.isEmpty else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "publishEntry clientReq is empty")))))
                    return
                }
                let createdAt = Self.createdAtMs(date: date, timeZoneName: timeZoneName, published: published)
                guard let entry = Self.entryFromPublishParams(
                    content: content, images: images, weather: weather, quoteId: quoteId,
                    mentionedUserId: mentionedUserId, title: title, clientReq: clientReq,
                    locationName: locationName, locationDistrict: locationDistrict,
                    locationLatitude: locationLatitude, locationLongitude: locationLongitude,
                    locationCountry: locationCountry, locationRegion: locationRegion,
                    locationCity: locationCity, locationStreet: locationStreet,
                    temperature: temperature, liveVideos: liveVideos, tags: tags,
                    timeZoneName: timeZoneName, video: video, createdAt: createdAt
                ), let record = recordForPublish(entry: entry) else {
                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                        DecodingError.Context(codingPath: [], debugDescription: "publishEntry entry does not map")))))
                    return
                }
                enqueueSave(record)
                do {
                    try await sendPending()
                } catch {
                    if Self.isServerRecordChanged(error) {
                        // 幂等：同一 clientReq 的记录已在云上（重发／回包丢失
                        // 后的重试），视为成功、deduped=true。
                        completion(.success(BearyPublishResult(id: clientReq, publishAt: createdAt,
                                                               editDeadline: nil, deduped: true)))
                        return
                    }
                    throw error
                }
                completion(.success(BearyPublishResult(id: clientReq, publishAt: createdAt,
                                                       editDeadline: nil, deduped: false)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func updateEntry(
        id: String, content: String, images: [String], weather: String?,
        quoteId: String?, title: String?, mentionedUserId: Int?,
        clearMentioned: Bool, locationName: String?, locationDistrict: String?,
        clearLocationName: Bool, clearLocationDistrict: Bool,
        locationLatitude: Double?, locationLongitude: Double?,
        clearLocationCoords: Bool, locationCountry: String?, locationRegion: String?,
        locationCity: String?, locationStreet: String?, clearLocationDetail: Bool,
        temperature: Int?, liveVideos: [String: String]?, tags: [String]?,
        baselineUpdatedAt: Int?, force: Bool, silentImageSwap: Bool,
        video: EntryVideo?, clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        Task {
            do {
                // 先拉：拿到当前 server change token，后面的就地改才不会
                // 报 serverRecordChanged。
                try await pullLatest()
                guard var entry = BearyEntrySyncStore.loadReadableEntries(accountId: accountId)?
                    .first(where: { $0.id == id })
                    ?? mirrorEntries().first(where: { $0.id == id }) else {
                    completion(.failure(.notFound))
                    return
                }
                // baseline 乐观锁（服务端同款；force 绕过）：本地 store
                // 已被别的编辑改过即认输，调用方下一轮重读再试。
                if let baseline = baselineUpdatedAt, !force, entry.updatedAt != baseline {
                    completion(.failure(.server("entry changed since read", nil)))
                    return
                }
                entry.content = content
                entry.images = images
                entry.weather = weather
                entry.quoteId = quoteId
                entry.title = title
                if let mentioned = mentionedUserId {
                    entry.mentionedUserId = mentioned
                } else if clearMentioned {
                    entry.mentionedUserId = nil
                }
                entry.locationName = clearLocationName ? nil : (locationName ?? entry.locationName)
                entry.locationDistrict = clearLocationDistrict ? nil : (locationDistrict ?? entry.locationDistrict)
                if let latitude = locationLatitude { entry.locationLatitude = latitude }
                if let longitude = locationLongitude { entry.locationLongitude = longitude }
                if clearLocationCoords {
                    entry.locationLatitude = nil
                    entry.locationLongitude = nil
                }
                entry.locationCountry = clearLocationDetail ? nil : (locationCountry ?? entry.locationCountry)
                entry.locationRegion = clearLocationDetail ? nil : (locationRegion ?? entry.locationRegion)
                entry.locationCity = clearLocationDetail ? nil : (locationCity ?? entry.locationCity)
                entry.locationStreet = clearLocationDetail ? nil : (locationStreet ?? entry.locationStreet)
                if let temperature { entry.temperatureC = temperature }
                if let liveVideos { entry.liveVideos = liveVideos }
                if let tags { entry.tags = tags }
                if let video {
                    entry.videoKey = video.key
                    entry.videoPosterKey = video.posterKey
                    entry.videoDuration = video.duration
                } else if clearVideo {
                    entry.videoKey = nil
                    entry.videoPosterKey = nil
                    entry.videoDuration = nil
                }
                // 真编辑盖更新时间（与服务端落库时盖 updated_at 同义）；
                // 静默换图（silentImageSwap）不盖——换图不算一次编辑。
                if !silentImageSwap {
                    entry.updatedAt = nowMs()
                }
                guard let record = recordForPublish(entry: entry) else {
                    completion(.failure(.notFound))
                    return
                }
                enqueueSave(record)
                do {
                    try await sendPending()
                } catch {
                    if Self.isServerRecordChanged(error) {
                        // 别的设备同时改了同一篇：本次编辑先认输（本地
                        // store 仍是新内容，下一轮推阶段以更新的
                        // updatedAt 重新推，不丢编辑）。
                        completion(.failure(Self.apiError(from: error)))
                        return
                    }
                    throw error
                }
                completion(.success(()))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        Task {
            do {
                try await deleteZoneRecord(entryId: id)
                completion(.success(()))
            } catch {
                if Self.isUnknownItem(error) {
                    // 删一个不存在的记录是幂等的：目标态已达成，算成功。
                    completion(.success(()))
                    return
                }
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        // P1 没有 TrashEntry 记录：彻底删除即删对应的 DiaryEntry zone 记录。
        deleteEntry(id: id, completion: completion)
    }

    /// 删 zone 记录：镜像里没有即 zone 里（几乎）没有，先拉一次确认，
    /// 确认没有即直接成功，不发删请求。
    private func deleteZoneRecord(entryId: String) async throws {
        if mirrorRecord(for: entryId) == nil {
            try await pullLatest()
            if mirrorRecord(for: entryId) == nil { return }
        }
        enqueueDelete(entryId: entryId)
        do {
            try await sendPending()
        } catch {
            if Self.isUnknownItem(error) { return }
            throw error
        }
    }
}

// MARK: - BearySyncTransport: 媒体

extension BearyCloudKitSync {

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int, thumbDataUrl: String?,
        videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // 云端契约是 base64 dataUrl；iCloud 解回字节、按内容哈希进缓存。
        // fingerprint 是 LAN 的去重键，内容哈希本身即指纹，忽略。
        guard let data = Self.dataFromDataURL(dataUrl) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "uploadImage dataUrl is not a base64 data URL")))))
            return nil
        }
        let liveVideoData = videoDataUrl.flatMap(Self.dataFromDataURL)
        uploadMedia(
            data: data, mimeType: Self.mimeTypeFromDataURL(dataUrl) ?? "image/jpeg",
            width: width, height: height, thumbData: thumbDataUrl.flatMap(Self.dataFromDataURL),
            liveVideoData: liveVideoData, fingerprint: fingerprint,
            progress: uploadProgress, completion: completion
        )
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        // 同步写缓存（内容寻址，重复上传直接去重）；progress 立即报完成——
        // 字节此刻已持久进缓存，入 zone 发生在 publishEntry／推阶段。
        // thumb 不单独存：显示时按 key+'_t' 取同一份字节（见
        // localMediaData(forImageURL:)）。
        _ = thumbData
        _ = mimeType
        _ = fingerprint
        let key = Self.cacheMediaData(data)
        var liveKey: String?
        if let liveVideoData {
            liveKey = Self.cacheMediaData(liveVideoData)
        }
        stateLock.withLock { mediaDimsByHash[key] = [width, height] }
        progress?(Int64(data.count), Int64(data.count))
        completion(.success(BearyUploadResult(key: key, liveKey: liveKey, libraryFull: nil, duplicate: nil)))
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        // P1 单段：流式读一次（哈希＋落盘），整文件永不进内存。
        // resume 接受但忽略——内容寻址下重跑即去重，杀掉重传不丢进度。
        _ = mimeType
        _ = duration
        _ = resume
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            do {
                if isCancelled() {
                    completion(.failure(.cancelled))
                    return
                }
                let key = try Self.cacheMediaFile(at: fileURL, totalBytes: Int64(fileSize),
                                                  progress: progress, isCancelled: isCancelled)
                let posterKey = Self.cacheMediaData(posterData)
                self.stateLock.withLock { self.mediaDimsByHash[key] = [width, height] }
                onResumeState(BearyMediaResumeState(uploadId: key, partSize: fileSize,
                                                     totalParts: 1, nextPartIndex: 1, etags: [1: key]))
                completion(.success(BearyMediaUploadSuccess(key: key, posterKey: posterKey)))
            } catch {
                completion(.failure(Self.apiError(from: error)))
            }
        }
    }
}

// MARK: - 记录组装

extension BearyCloudKitSync {

    /// publishEntry 参数 -> Entry（id = clientReq，确定性、重发去重）。
    /// createdAt：published 指定即用；否则 date（YYYY-MM-DD）取该日在
    /// tzName 下的中午 12 点（避开 DST／日起点边界）；都没有即现在。
    private static func entryFromPublishParams(
        content: String, images: [String], weather: String?, quoteId: String?,
        mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, tags: [String]?,
        timeZoneName: String?, video: EntryVideo?, createdAt: Int
    ) -> Entry? {
        var dict: [String: Any] = [
            "id": clientReq, "content": content, "images": images,
            "createdAt": createdAt, "updatedAt": createdAt,
        ]
        if let title { dict["title"] = title }
        if let weather { dict["weather"] = weather }
        // 气温只随天气走（与 LAN publish body 同口径：无天气不带气温）。
        if weather != nil, let temperature { dict["temperatureC"] = temperature }
        if let locationName { dict["locationName"] = locationName }
        if let locationDistrict { dict["locationDistrict"] = locationDistrict }
        if let locationLatitude { dict["locationLatitude"] = locationLatitude }
        if let locationLongitude { dict["locationLongitude"] = locationLongitude }
        if let locationCountry { dict["locationCountry"] = locationCountry }
        if let locationRegion { dict["locationRegion"] = locationRegion }
        if let locationCity { dict["locationCity"] = locationCity }
        if let locationStreet { dict["locationStreet"] = locationStreet }
        if let quoteId { dict["quoteId"] = quoteId }
        if let mentionedUserId { dict["mentionedUserId"] = mentionedUserId }
        if let tags, !tags.isEmpty { dict["tags"] = tags }
        if let liveVideos, !liveVideos.isEmpty { dict["liveVideos"] = liveVideos }
        if let timeZoneName { dict["tzName"] = timeZoneName }
        if let video {
            dict["videoKey"] = video.key
            dict["videoPosterKey"] = video.posterKey
            dict["videoDuration"] = video.duration
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              let entry = try? JSONDecoder().decode(Entry.self, from: data) else { return nil }
        return entry
    }

    private static func createdAtMs(date: String?, timeZoneName: String?, published: Int?) -> Int {
        if let published { return published }
        if let date, let noon = noonMs(of: date, timeZoneName: timeZoneName) { return noon }
        return Int(Date().timeIntervalSince1970 * 1000)
    }

    private static func noonMs(of date: String, timeZoneName: String?) -> Int? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = BearyBeijingDay.timeZone(tzName: timeZoneName)
        guard let day = formatter.date(from: date) else { return nil }
        return Int(day.timeIntervalSince1970 * 1000) + 12 * 60 * 60 * 1000
    }

    /// 只留本机不上云：deviceOnly 是纯本地标记（Entry 模型有字段，
    /// CKRecord 映射里没有这列，也不该有）。三条写路（pushThenPull／
    /// publishEntry／updateEntry）都经 recordForPublish 组装记录，
    /// 这道门一处拦、处处拦。归档（archived）的篇照常同步，标记随
    /// mapping 走（见 BearyCloudKitMapping）；LAN 同款口径（见
    /// BearyLANSync serveFetchEntries 的 filter）。
    static func shouldPushEntry(_ entry: Entry) -> Bool { !entry.isDeviceOnly }

    /// 建待发记录：镜像里已有（编辑／重推）就地改——带 server change
    /// token，否则每次编辑都报 serverRecordChanged；没有才建新的。
    /// 返回 nil 仅当 entry 无 id／createdAt（无身份的篇不同步）或
    /// entry 只留本机（deviceOnly 不同步）。
    private func recordForPublish(entry: Entry) -> CKRecord? {
        guard Self.shouldPushEntry(entry), let entryId = entry.id, !entryId.isEmpty, entry.createdAt != nil else { return nil }
        var mutable = entry
        if let images = mutable.images {
            var dims = mutable.imgDims ?? [:]
            var changed = false
            let known = stateLock.withLock { mediaDimsByHash }
            for key in images where dims[key] == nil {
                if let size = known[key] {
                    dims[key] = size
                    changed = true
                }
            }
            if changed { mutable.imgDims = dims }
        }
        if let existing = mirrorRecord(for: entryId) {
            BearyCloudKitRecord.update(existing, with: mutable)
            attachAssets(to: existing, entry: mutable)
            return existing
        }
        guard let record = BearyCloudKitRecord.record(for: mutable) else { return nil }
        attachAssets(to: record, entry: mutable)
        return record
    }

    /// 挂 asset：只在本地有字节时挂（内容哈希 key＋缓存文件在）。
    /// 旧服务端 key 的图没有本地字节，keys 照走、显示走服务端 CDN。
    /// image<i>/live<i> 按 images 位置对齐；video0/poster0 走 video 字段。
    /// 先清旧 asset 字段：图变少时高位旧 asset 不残留。
    private func attachAssets(to record: CKRecord, entry: Entry) {
        for index in 0..<12 {
            record["image\(index)"] = nil
            record["live\(index)"] = nil
        }
        record["video0"] = nil
        record["poster0"] = nil
        if let images = entry.images {
            for (index, key) in images.enumerated() {
                guard let fileURL = Self.localMediaFileURL(forKey: key) else { continue }
                record["image\(index)"] = CKAsset(fileURL: fileURL)
            }
            for (index, key) in images.enumerated() {
                guard let liveKey = entry.liveVideos?[key],
                      let fileURL = Self.localMediaFileURL(forKey: liveKey) else { continue }
                record["live\(index)"] = CKAsset(fileURL: fileURL)
            }
        }
        if let videoKey = entry.videoKey,
           let fileURL = Self.localMediaFileURL(forKey: videoKey) {
            record["video0"] = CKAsset(fileURL: fileURL)
        }
        if let posterKey = entry.videoPosterKey,
           let fileURL = Self.localMediaFileURL(forKey: posterKey) {
            record["poster0"] = CKAsset(fileURL: fileURL)
        }
    }
}


// MARK: - CKSyncEngineDelegate

extension BearyCloudKitSync: CKSyncEngineDelegate {

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case .fetchedRecordZoneChanges(let changes):
            stateLock.withLock {
                for modification in changes.modifications {
                    if let entryId = entryId(from: modification.record.recordID) {
                        mirror[entryId] = modification.record
                    } else if let bookmarkId = bookmarkId(from: modification.record.recordID) {
                        bookmarkMirror[bookmarkId] = modification.record
                    } else if isProfileAssetsRecord(modification.record.recordID) {
                        profileAssetsMirror = modification.record
                    }
                }
                for deletion in changes.deletions {
                    if let entryId = entryId(from: deletion.recordID) {
                        mirror.removeValue(forKey: entryId)
                    } else if let bookmarkId = bookmarkId(from: deletion.recordID) {
                        bookmarkMirror.removeValue(forKey: bookmarkId)
                    } else if isProfileAssetsRecord(deletion.recordID) {
                        profileAssetsMirror = nil
                    }
                }
            }
        case .sentRecordZoneChanges(let sent):
            stateLock.withLock {
                for record in sent.savedRecords {
                    if let entryId = entryId(from: record.recordID) {
                        mirror[entryId] = record
                    } else if let bookmarkId = bookmarkId(from: record.recordID) {
                        bookmarkMirror[bookmarkId] = record
                    } else if isProfileAssetsRecord(record.recordID) {
                        profileAssetsMirror = record
                    }
                    pendingSaves.removeValue(forKey: record.recordID)
                }
                for recordID in sent.deletedRecordIDs {
                    if let entryId = entryId(from: recordID) {
                        mirror.removeValue(forKey: entryId)
                    } else if let bookmarkId = bookmarkId(from: recordID) {
                        bookmarkMirror.removeValue(forKey: bookmarkId)
                    } else if isProfileAssetsRecord(recordID) {
                        profileAssetsMirror = nil
                    }
                    pendingDeletes.remove(recordID)
                }
                for failed in sent.failedRecordSaves {
                    pendingSaves.removeValue(forKey: failed.record.recordID)
                    lastSendErrors[failed.record.recordID] = failed.error
                }
                // failedRecordDeletes 是 [CKRecord.ID: CKError] 字典，不是结构体数组。
                for (recordID, error) in sent.failedRecordDeletes {
                    pendingDeletes.remove(recordID)
                    lastSendErrors[recordID] = error
                }
            }
        case .accountChange:
            // Apple ID 变了：本 transport 的引擎与镜像全部作废；路由层丢弃
            // 本 transport、让下一轮 kick 重建（新账号的全量拉起）。
            // 注意：这里不碰 beary 登录态——iCloud 不依赖 beary 登录。
            stop()
            let hook = onAccountChange
            DispatchQueue.main.async { hook?() }
        case .stateUpdate, .fetchedDatabaseChanges, .sentDatabaseChanges,
             .willFetchChanges, .didFetchChanges, .willSendChanges, .didSendChanges,
             .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
            // stateSerialization P1 不落盘；单 zone，无数据库级变化要处理。
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        // 只回本回调 scope 内的改动（scope 之外的会报 invalidArguments）。
        // 本引擎只管 BearySync 一个 zone，但 scope 可能被引擎收窄；
        // zoneIDs 在当前 SDK 上不在 SendChangesOptions 上，在 scope 上。
        let pending: [CKSyncEngine.PendingRecordZoneChange] = stateLock.withLock {
            var list: [CKSyncEngine.PendingRecordZoneChange] = []
            for id in pendingSaves.keys { list.append(.saveRecord(id)) }
            for id in pendingDeletes { list.append(.deleteRecord(id)) }
            return list
        }
        let inScope = pending.filter { context.options.scope.contains($0) }
        guard !inScope.isEmpty else { return nil }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: inScope) { [weak self] recordID in
            guard let self else { return nil }
            return stateLock.withLock { self.pendingSaves[recordID] }
        }
    }
}
