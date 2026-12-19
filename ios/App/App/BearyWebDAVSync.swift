import Foundation

// ===== WebDAV 同步：第三条传输路 =====
//
// 实现 BearySyncTransport（与 LAN／iCloud 同一套协议）：日记、回收站、
// 照片／视频、profile-assets（头像等小资产全集，收藏腿在本路仍缺失）。
// 草稿、日记本、标签、收藏、快照、设置等 P2 腿定义落地后再跟
// （标签不单独立腿，随日记 JSON 走）。
//
// 网盘布局（/Beary/ 根目录下；旧版小写 /beary/ 在建目录前
// 整目录 MOVE 迁移过来，已有数据不丢，见 migrateLegacyRootIfNeeded）：
//   entries/<yyyy-MM>/<entryId>.json  日记，一篇一个文件（Entry JSON，与
//                            API 同形；按 createdAt 的 UTC 年月分片）
//   trash/<yyyy-MM>/<entryId>.json    回收站（TrashItem JSON；按 deletedAt
//                            的 UTC 年月分片，缺失时按 createdAt）
//   entries/<entryId>.json、trash/<entryId>.json 为旧扁平布局：清单合并
//   读取、原地更新／删除兼容，新写一律进年月分片（已有文件不搬家，
//   避免一轮内同时出现两份正文）。同一 id 扁平与分片并存时取
//   Last-Modified 较新的一份读，删除时两份一并删。
//   media/<sha256>           照片／视频／实况视频／视频封面，按 sha256 内容寻址
//   profile-assets.json      头像／表情／评论记录全集（字节在 media/<sha>）
//   （文件名不带扩展名：entry 里的 key 必须是裸 sha，图片加载器只认
//   64 位十六进制内容哈希；带扩展名就得每次按 sha 查文件名，
//   调研原文写的 <sha256>.<ext> 因此没采用，见 SUMMARY.md。）
//
// 核心不变量（照 iCloud 的 pushThenPull）：只拉不推会在 finish 把没推过
// 的本机日记当已删处理，所以每轮先推后拉：
//   1. PROPFIND entries/ 与 trash/ 各一次（每轮每文件夹一次；
//      坚果云免费版每 30 分钟 600 次请求，日常增量远不到上限）；
//   2. 拉：etag 变了的文件才 GET（本地比 etag，只传变了的文件）；
//      没变的文件正文取本机 store 里的上轮副本（本地 store 就是
//      上轮已拉内容的缓存；副本比索引旧时仍 GET——见 pullEntries）；
//   3. 推：本机有、云上没有或本机更新的篇 PUT；本机删了的篇，
//      远端文件删掉（删帖的传播——trash 文件先行，见下）；
//   4. 再按 (createdAt DESC, id DESC) 在内存里分页返回。
// 冲突规则不变：新的为准，旧的进快照（循环的合并逻辑负责，传输层只搬运）。
// 排序权威是文件服务端的 Last-Modified（远程删帖判定用它），不是设备时钟。
//
// 删帖／恢复的跨路传播（墓碑靠 trash 文件本身，不另建标记）：
//   - 日记推：本机有、远端 entries/ 里没有、但远端 trash/ 里有该 id，
//     即对端已删——不重传（否则复活），等本轮拉取后 finalize 把本机这篇 drop 掉；
//   - 日记删：远端 entries/ 文件在上一轮的索引里、本机日记里没有、
//     本机回收站里有——删远端 entries/ 文件（本机删帖的传播；
//     trash 文件由回收站腿先行上传，见 fetchTrash 的顺序）；
//   - 回收站推：本机回收站有、远端 entries/ 里有该 id，即对端已恢复——
//     不重传，等拉取后回收站 finish 把本机这条 drop 掉；
//   - 回收站删：远端 trash/ 文件在上一轮的索引里、本机回收站里没有、
//     本机日记里有——删远端 trash/ 文件（本机恢复的传播）。
//   以上四条都以“上一轮索引里有”为前提：没见过的文件一律先拉，不删。
//   删帖与编辑同时发生仍有竞态（对端先删、本机后改会复活一轮，下一轮
//   收敛），与 LAN 同款，不在本支里另发明协议。
//
// deviceOnly（“只留在这台手机”）：传输层边界拦掉——推阶段跳过、
// 拉取结果过滤，永不 PUT 上去。拦掉的后果是 finish 会把它当已删：
// BearyEntrySync.finishDiaryRun 对 .webdav 轮次做同款保护
// （reinsertPreservedDeviceOnlyEntries，照 LAN 的 lan 条目保护）。
// 暗格（archived）照常同步，到对端再隐藏（2026-12-09 定）。
//
// 解码失败（毒丸保活，见 BearySyncDecodeQuarantine）：逐条文件解不出、
// id 与文件名对不上、或缺 createdAt，一律不静默跳过——残缺集合进
// 收尾会把本机那条当已删清掉。前 3 轮整轮失败不收尾（失败态可见）；
// 第 4 轮起隔离该 id：本机副本作保留篇并入返回集合、其余照常同步，
// 坏文件不删不覆盖不记索引，每轮复检、修好自动解除。回收站腿同款。
//
// 安全阀：单次 PROPFIND 最多 750 条（坚果云上限），按原始资源数判定
// （含目录自身、非 .json 文件与子目录，不只数日记 JSON——只数 JSON
// 会在杂文件占满上限时误判清单完整）。任一目录原始数达到 750 即整轮
// 失败、不返回半截页——半截页会被 finish 当成“其余已删”写盘，丢
// 数据。原始数达到 700 先预警（日志＋UserDefaults 标记，设置页可读
// propfindWarningKey），本轮照常同步；分片后单目录正常远不到阈值。
//
// 媒体：key 即内容 sha256（裸 64 位十六进制）；上传前先写一份进本机
// 内容缓存（BearyCloudKitSync 的 mediaCacheDirectory，图片加载器
// 直接读它——与 iCloud 同款，发布本机立即能看到图）；已在云端的文件
// 跳过不重传（PROPFIND media/<sha> 验存在）。图片／实况／封面在返页
// 前同步拉下来（best-effort，失败不拦整页；最多等 15 秒）；
// 视频文件在返页后后台慢慢拉（首次播放前未必到，见 SUMMARY.md）。
// 上传是单次 PUT（v1 不做 Content-Range 断点续传；resume state 只记
// 一段，失败即从头重传——调用方按 resume 语义重试，不静默死循环）。
// 401/403 明说原因、停下等用户处理（设置页按 .unauthorized 给文案）。

final class BearyWebDAVSync: BearySyncTransport {

    /// 文件型网盘后端：WebDAV 与 Dropbox 共用本引擎，只换客户端与
    /// 根目录。WebDAV 根 /Beary/（旧小写 /beary/ 整目录迁移，见 ensureFolders）；
    /// Dropbox 根 /Beary/（首字母大写，Li 2026-12-15 定，落在
    /// /Apps/Beary Diary/Beary/）。
    enum Backend {
        case webdav
        case dropbox

        var rootPath: String {
            switch self {
            case .webdav: return "/Beary"
            case .dropbox: return "/Beary"
            }
        }

        var roadName: String {
            switch self {
            case .webdav: return "webdav"
            case .dropbox: return "dropbox"
            }
        }

        var stateFileName: String {
            switch self {
            case .webdav: return "webdav_state.json"
            case .dropbox: return "dropbox_state.json"
            }
        }
    }

    let backend: Backend

    // MARK: - 常量

    private var rootPath: String { backend.rootPath }
    private var entriesPath: String { "\(backend.rootPath)/entries" }
    private var trashPath: String { "\(backend.rootPath)/trash" }
    private var mediaPath: String { "\(backend.rootPath)/media" }
    /// profile-assets 全集单文件（头像／表情／评论记录，字节在 media/<sha>）。
    private var profileAssetsPath: String { "\(backend.rootPath)/profile-assets.json" }
    /// 设置全集单文件（白名单键 per-key LWW，见 BearySettingsSyncMerge）。
    private var settingsPath: String { "\(backend.rootPath)/settings.json" }
    /// 草稿全集单文件（活记录+墓碑，per-id LWW 见 BearyDraftSync.mergedSet）。
    private var draftsPath: String { "\(backend.rootPath)/drafts.json" }
    /// 日记本全集单文件（本+归属+墓碑；封面字节在 media/<hash>）。
    private var booksPath: String { "\(backend.rootPath)/books.json" }
    private static let fileSuffix = ".json"
    /// 坚果云单次 PROPFIND 上限（原始资源数）：达到即认为列表可能截断，整轮失败。
    private static let propfindCap = 750
    /// 原始资源数预警线：达到即记日志并落标记，本轮仍继续。
    private static let propfindWarnThreshold = 700
    /// 700 预警标记的 UserDefaults 键前缀（后接 accountId；值为
    /// "<path> <rawCount> <epochMs>"，回落到阈值下即清除）。
    static let propfindWarningKeyPrefix = "beary.webdav.propfindWarning."
    /// 单个媒体文件超过此值不走返页前的同步拉取（视频类），改后台拉。
    private static let eagerMediaMaxBytes: Int64 = 20 * 1024 * 1024
    /// 返页前媒体预热最多等这么久（超时即返页，剩下的下次再拉）。
    private static let warmUpTimeoutSeconds: TimeInterval = 15

    // MARK: - 同步态（每账号一个 JSON 文件，放日记同步桶旁）

    /// 一文件在上一轮的落点：etag（上传后回填）、本地版本戳、服务端 mtime。
    struct FileState: Codable {
        var etag: String?
        var versionMs: Int
        var lastModifiedMs: Int?
        /// 文件在网盘的实际路径（分片或旧扁平）；老索引缺键按 nil 解码。
        var path: String? = nil
    }

    /// 一次目录清单（扁平＋全部分片合并）：files 为每 id 选定的读份，
    /// paths 为该 id 的全部落点（paths[id].first 即读份路径，删除全删）。
    struct RemoteListing {
        var files: [String: BearyWebDAVResource] = [:]
        var paths: [String: [String]] = [:]
        func primaryPath(for id: String) -> String? { paths[id]?.first }
    }

    /// 两腿的索引：entry id -> 文件态；trash id -> 文件态。
    struct SyncState: Codable {
        var entries: [String: FileState] = [:]
        var trash: [String: FileState] = [:]
    }

    /// 一轮内的可变累积器（class：异步递归链共享，不用 inout 跨越
    /// escaping 闭包——Swift 禁止 escaping 闭包捕获 inout 参数）。
    private final class EntryRoundBox {
        var state: SyncState
        var remote: [String: Entry] = [:]
        init(state: SyncState) { self.state = state }
    }

    private final class TrashRoundBox {
        var state: SyncState
        var remote: [String: TrashItem] = [:]
        init(state: SyncState) { self.state = state }
    }

    private var stateFileName: String { backend.stateFileName }
    private let stateLock = NSLock()

    private func stateFileURL() -> URL? {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent(stateFileName)
    }

    private func loadState() -> SyncState {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let url = stateFileURL(),
              let data = try? Data(contentsOf: url),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return SyncState()
        }
        return state
    }

    private func saveState(_ state: SyncState) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let url = stateFileURL(),
              let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - 传输

    let accountId: Int

    var transportKind: BearySyncTransportKind { backend == .dropbox ? .dropbox : .webdav }

    /// 可用 = 开关开着且配好了（地址／账号／密码齐全）。不做网络探针：
    /// 开着但服务器挂了时，轮次应 visibly 失败，而不是静默 fallback
    /// 到 iCloud 把数据写到另一条路上去。
    var isAvailable: Bool {
        switch backend {
        case .webdav:
            return BearyWebDAVEnabled.isEnabled && BearyWebDAVSettings.load() != nil
        case .dropbox:
            return BearyDropboxEnabled.isEnabled && BearyDropboxAccount.isConnected
        }
    }

    /// 测试注入：非 nil 时建客户端用它（URLProtocol stub 用）；生产恒为 nil。
    var testSession: URLSession?

    /// 测试注入：非 nil 时密码从它读（内存实现）；生产恒为 nil，走钥匙串。
    /// CI 测试宿主无签名、钥匙串拒写（LAN 测试同款实证），传输测试不能
    /// 依赖真钥匙串，否则 makeClient 恒 nil、全部误报 unauthorized。
    var testPasswordStore: BearyWebDAVPasswordStore?

    /// 测试注入：Dropbox token 存取与固定 access token（URLProtocol stub 用）。
    var testDropboxTokenStore: BearyDropboxTokenStore?
    var testDropboxAccessToken: String?

    /// 串行工作队列（与 LAN 的 serial queue 同款）：一轮内各步按序跑，
    /// 完成回调也在本队列上，调用方自己跳线程。
    private let workQueue = DispatchQueue(label: "beary.webdav-sync", qos: .utility)
    private let backgroundQueue = DispatchQueue(label: "beary.webdav-media", qos: .utility)

    /// /Beary/ 三个子目录是否已建好（每实例一次；MKCOL 405 即已存在）。
    private var foldersEnsured = false

    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    private let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    init(accountId: Int, backend: Backend = .webdav) {
        self.accountId = accountId
        self.backend = backend
    }

    private func makeClient() -> BearyRemoteFileClient? {
        let raw: BearyRemoteFileClient?
        switch backend {
        case .webdav:
            if let testPasswordStore {
                raw = BearyWebDAVSettings.client(session: testSession, passwordStore: testPasswordStore)
            } else {
                raw = BearyWebDAVSettings.client(session: testSession)
            }
        case .dropbox:
            if let testDropboxTokenStore {
                raw = BearyDropboxClient(session: testSession, tokenStore: testDropboxTokenStore,
                                         fixedAccessToken: testDropboxAccessToken)
            } else if BearyDropboxAccount.isConnected {
                raw = BearyDropboxClient(session: testSession)
            } else {
                raw = nil
            }
        }
        // 端到端加密片2：两路共用引擎的唯一客户端口包一层加密装饰器
        // ——日记/回收站 JSON、媒体、profile-assets 上传前加密、下载
        // 后解密（双读明文）；未开启时原样透传，行为与现行一致。
        // 将来草稿/日记本/设置腿经此口自动走加密，不留明文旁路。
        guard let raw else { return nil }
        return BearyEncryptingRemoteFileClient(underlying: raw)
    }

    // MARK: - 目录

    /// 先把旧小写 /beary 整目录迁移成 /Beary（已有数据不丢），
    /// 再建 /Beary/entries、trash、media（顺序建，父目录先行；405 即已存在）。
    private func ensureFolders(client: BearyRemoteFileClient, completion: @escaping (Result<Void, APIError>) -> Void) {
        if foldersEnsured {
            completion(.success(()))
            return
        }
        let paths = [rootPath, entriesPath, trashPath, mediaPath]
        // 旧根迁移走原始客户端（MOVE 整目录，载荷不经加解密口；
        // 迁过来的旧明文由装饰器双读，加密替换归片3迁移）。
        let rawClient = (client as? BearyEncryptingRemoteFileClient)?.underlying ?? client
        if backend == .webdav, let davClient = rawClient as? BearyWebDAVClient {
            BearyWebDAVSettings.migrateLegacyRootIfNeeded(client: davClient) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success:
                    self.ensureNext(client: client, paths: paths, index: 0, completion: completion)
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        } else {
            ensureNext(client: client, paths: paths, index: 0, completion: completion)
        }
    }

    private func ensureNext(client: BearyRemoteFileClient, paths: [String], index: Int, completion: @escaping (Result<Void, APIError>) -> Void) {
        guard index < paths.count else {
            foldersEnsured = true
            completion(.success(()))
            return
        }
        client.mkcol(path: paths[index]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.ensureNext(client: client, paths: paths, index: index + 1, completion: completion)
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 写入口（发布／编辑／删除／彻底删除）先过建目录＋旧目录迁移，
    /// 免升级后第一篇就因 /Beary 不存在报错；foldersEnsured 后零成本。
    private func ensureFoldersThen<T>(
        completion: @escaping (Result<T, APIError>) -> Void,
        body: @escaping () -> Void
    ) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .success:
                    body()
                case .failure(let error):
                    completion(.failure(error))
                }
            }
        }
    }

    // MARK: - 清单解析

    /// PROPFIND 原始资源数判定：含目录自身、非 .json 与子目录。
    /// 返回 true 即达到 750 上限、清单可能截断，整轮失败。
    static func propfindCapped(rawCount: Int) -> Bool {
        rawCount >= propfindCap
    }

    /// 700 预警：记日志并落 UserDefaults 标记；回落阈值下清标记。
    private func notePropfindCount(path: String, rawCount: Int) {
        let key = Self.propfindWarningKeyPrefix + String(accountId)
        if rawCount >= Self.propfindWarnThreshold {
            BearyLog.debug(tag: "BearyWebDAVSync",
                           "propfind %@ raw count %d near cap %d", path, rawCount, Self.propfindCap)
            UserDefaults.standard.set(
                "\(path) \(rawCount) \(Int(Date().timeIntervalSince1970 * 1000))", forKey: key)
        } else if UserDefaults.standard.string(forKey: key)?.hasPrefix(path + " ") == true {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// 年月分片名（UTC，跨设备同口径）：yyyy-MM。
    static func shardName(forMs ms: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = Date(timeIntervalSince1970: TimeInterval(ms) / 1000)
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 1970, parts.month ?? 1)
    }

    static func isShardName(_ name: String) -> Bool {
        let chars = Array(name)
        guard chars.count == 7, chars[4] == "-" else { return false }
        let digits = chars.enumerated().allSatisfy { $0.offset == 4 || $0.element.isNumber }
        guard digits, let month = Int(name.suffix(2)), (1...12).contains(month) else { return false }
        return true
    }

    /// 新写落点：<base>/<yyyy-MM>/<id>.json。
    static func shardPath(base: String, id: String, ms: Int) -> String {
        "\(base)/\(shardName(forMs: ms))/\(id)\(fileSuffix)"
    }

    static func flatPath(base: String, id: String) -> String {
        "\(base)/\(id)\(fileSuffix)"
    }

    /// 把一份目录清单并入 listing：只取直属 .json 文件；同 id 多份时
    /// Last-Modified 较新者为读份（并列取分片份），全部落点留 paths。
    private func mergeListing(_ listing: inout RemoteListing, base: String,
                              shard: String?, resources: [BearyWebDAVResource]) {
        for resource in resources where !resource.isCollection {
            let name = resource.href.split(separator: "/").last.map(String.init) ?? ""
            guard name.hasSuffix(Self.fileSuffix) else { continue }
            let id = String(name.dropLast(Self.fileSuffix.count))
            guard !id.isEmpty else { continue }
            let path = shard.map { "\(base)/\($0)/\(name)" } ?? "\(base)/\(name)"
            var all = listing.paths[id] ?? []
            if !all.contains(path) { all.append(path) }
            if let existing = listing.files[id] {
                let newMs = resource.lastModified?.timeIntervalSince1970 ?? -1
                let oldMs = existing.lastModified?.timeIntervalSince1970 ?? -1
                let newWins = newMs > oldMs || (newMs == oldMs && shard != nil)
                if newWins {
                    listing.files[id] = resource
                    all.removeAll { $0 == path }
                    all.insert(path, at: 0)
                }
            } else {
                listing.files[id] = resource
                all.removeAll { $0 == path }
                all.insert(path, at: 0)
            }
            listing.paths[id] = all
        }
    }

    /// 列一个腿目录的全部落点：先 PROPFIND 根（扁平旧文件＋分片子目录），
    /// 再逐个 PROPFIND 年月分片合并。每一步都按原始资源数判 750／700。
    private func listRemote(client: BearyRemoteFileClient, base: String,
                            completion: @escaping (Result<RemoteListing, APIError>) -> Void) {
        client.propfind(path: base) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let resources):
                self.notePropfindCount(path: base, rawCount: resources.count)
                guard !Self.propfindCapped(rawCount: resources.count) else {
                    completion(.failure(.server("webdav folder too large", nil)))
                    return
                }
                var listing = RemoteListing()
                self.mergeListing(&listing, base: base, shard: nil, resources: resources)
                let shards = resources
                    .filter { $0.isCollection }
                    .compactMap { $0.href.split(separator: "/").last.map(String.init) }
                    .filter { Self.isShardName($0) }
                let uniqueShards = Array(Set(shards)).sorted()
                self.listShards(client: client, base: base, shards: uniqueShards,
                                listing: listing, completion: completion)
            }
        }
    }

    private func listShards(client: BearyRemoteFileClient, base: String, shards: [String],
                            listing: RemoteListing,
                            completion: @escaping (Result<RemoteListing, APIError>) -> Void) {
        guard let shard = shards.first else {
            completion(.success(listing))
            return
        }
        var rest = shards
        rest.removeFirst()
        var listing = listing
        client.propfind(path: "\(base)/\(shard)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let resources):
                self.notePropfindCount(path: "\(base)/\(shard)", rawCount: resources.count)
                guard !Self.propfindCapped(rawCount: resources.count) else {
                    completion(.failure(.server("webdav folder too large", nil)))
                    return
                }
                self.mergeListing(&listing, base: base, shard: shard, resources: resources)
                self.listShards(client: client, base: base, shards: rest,
                                listing: listing, completion: completion)
            }
        }
    }

    /// PUT 前确保父目录（分片）在：MKCOL 405 即已存在算成功。
    private func putEnsuringParent(client: BearyRemoteFileClient, path: String, data: Data,
                                   completion: @escaping (Result<String?, APIError>) -> Void) {
        let parent = (path as NSString).deletingLastPathComponent
        client.mkcol(path: parent) { result in
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                client.put(path: path, data: data, mimeType: "application/json", progress: nil, completion: completion)
            }
        }
    }

    /// 删一个 id 的全部落点（扁平＋分片并存时一并删；404 幂等成功）。
    private func deletePaths(client: BearyRemoteFileClient, paths: [String],
                             completion: @escaping (Result<Void, APIError>) -> Void) {
        guard let path = paths.first else {
            completion(.success(()))
            return
        }
        var rest = paths
        rest.removeFirst()
        client.delete(path: path) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.deletePaths(client: client, paths: rest, completion: completion)
            }
        }
    }

    // MARK: - 日记腿

    func fetchEntries(
        scope: BearyAPI.Scope, limit: Int, before: Int?, beforeId: String?,
        since: Int?, sinceId: String?, vis: String?, forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        // scope / since / vis / forceRefresh 在 WebDAV 路无意义（网盘里
        // 只有本人的日记；since 的增量由 etag 比对承担），与 LAN／iCloud
        // 忽略 since/vis/forceRefresh 同口径。
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.refreshEntries(client: client, limit: limit, before: before, beforeId: beforeId, completion: completion)
                }
            }
        }
    }

    /// 先推后拉（见文件头核心不变量）：拉清单 -> 拉变了的文件 ->
    /// 推本机新／更新的篇 -> 删远端已删的篇 -> 内存分页返回。
    private func refreshEntries(
        client: BearyRemoteFileClient, limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        listRemote(client: client, base: entriesPath) { [weak self] entriesResult in
            guard let self else { return }
            switch entriesResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let entryFiles):
                self.listRemote(client: client, base: trashPath) { trashResult in
                    switch trashResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let trashFiles):
                        let box = EntryRoundBox(state: self.loadState())
                        self.pullEntries(client: client, entryFiles: entryFiles, box: box) { pullResult in
                            switch pullResult {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success:
                                self.pushEntries(client: client, box: box, entryFiles: entryFiles, trashFiles: trashFiles) { pushResult in
                                    switch pushResult {
                                    case .failure(let error):
                                        completion(.failure(error))
                                    case .success:
                                        self.pageEntries(box.remote, limit: limit, before: before, beforeId: beforeId, completion: completion)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 拉：etag 变了的文件 GET；没变的文件取本机 store 里的上轮副本
    /// （本机 store 就是上轮已拉内容的缓存）；副本比索引旧、或本机
    /// 根本没有该篇时，仍 GET（fail-open 到远端，不丢篇）。
    /// 索引里有、清单里没了的文件清掉索引。返回远端全集。
    private func pullEntries(
        client: BearyRemoteFileClient, entryFiles: RemoteListing,
        box: EntryRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        for id in box.state.entries.keys where entryFiles.files[id] == nil {
            box.state.entries.removeValue(forKey: id)
        }
        let localById: [String: Entry] = {
            var out: [String: Entry] = [:]
            for entry in BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? [] {
                if let id = entry.id { out[id] = entry }
            }
            return out
        }()
        var toFetch: [String] = []
        for (id, resource) in entryFiles.files {
            guard let indexed = box.state.entries[id], indexed.etag == resource.etag else {
                toFetch.append(id)
                continue
            }
            // 没变：本机副本不比索引旧即可信；旧了仍 GET。
            if let local = localById[id], !local.isDeviceOnly,
               (local.updatedAt ?? local.createdAt ?? 0) >= indexed.versionMs {
                box.remote[id] = local
            } else {
                toFetch.append(id)
            }
        }
        saveState(box.state)
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: backend.roadName, leg: "diary",
                                        liveIds: Set(entryFiles.files.keys))
        pullNextEntry(client: client, ids: toFetch, files: entryFiles, localById: localById,
                      box: box, completion: completion)
    }

    private func pullNextEntry(
        client: BearyRemoteFileClient, ids: [String], files: RemoteListing,
        localById: [String: Entry],
        box: EntryRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let id = ids.first else {
            completion(.success(()))
            return
        }
        var rest = ids
        rest.removeFirst()
        client.get(path: files.primaryPath(for: id) ?? Self.flatPath(base: entriesPath, id: id)) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                // 文件在清单里却 GET 不到（对端刚删）：当它已删，跳过不报错。
                if case .notFound = error {
                    box.state.entries.removeValue(forKey: id)
                    BearySyncDecodeQuarantine.clear(accountId: self.accountId, road: backend.roadName,
                                                    leg: "diary", id: id)
                    self.saveState(box.state)
                    self.pullNextEntry(client: client, ids: rest, files: files, localById: localById,
                                       box: box, completion: completion)
                } else {
                    completion(.failure(error))
                }
            case .success(let data):
                // 解不出／id 与文件名对不上／缺 createdAt 都算坏条目：
                // 静默跳过会让残缺集合进收尾、删掉本机这条。整轮失败
                // 或隔离保留（见 BearySyncDecodeQuarantine），不记索引。
                guard let entry = try? self.decoder.decode(Entry.self, from: data),
                      entry.id == id, entry.createdAt != nil else {
                    let resource = files.files[id]
                    let fingerprint = resource?.etag
                        ?? resource?.lastModified.map { String(Int($0.timeIntervalSince1970 * 1000)) }
                        ?? ""
                    let quarantined = BearySyncDecodeQuarantine.recordFailure(
                        accountId: self.accountId, road: backend.roadName, leg: "diary",
                        id: id, fingerprint: fingerprint)
                    guard quarantined else {
                        completion(.failure(BearySyncDecodeQuarantine.decodingError(
                            road: backend.roadName, leg: "diary", id: id)))
                        return
                    }
                    BearyLog.debug(tag: "BearyWebDAVSync", "diary item %@ undecodable, quarantined; local copy preserved", id)
                    if let local = localById[id] {
                        box.remote[id] = local
                    }
                    self.pullNextEntry(client: client, ids: rest, files: files, localById: localById,
                                       box: box, completion: completion)
                    return
                }
                BearySyncDecodeQuarantine.clear(accountId: self.accountId, road: backend.roadName,
                                                leg: "diary", id: id)
                box.remote[id] = entry
                let resource = files.files[id]
                box.state.entries[id] = FileState(
                    etag: resource?.etag,
                    versionMs: entry.updatedAt ?? entry.createdAt ?? 0,
                    lastModifiedMs: resource?.lastModified.map { Int($0.timeIntervalSince1970 * 1000) },
                    path: files.primaryPath(for: id)
                )
                self.saveState(box.state)
                self.pullNextEntry(client: client, ids: rest, files: files, localById: localById,
                                   box: box, completion: completion)
            }
        }
    }

    /// 推：本机新／更新的篇 PUT；对端已删的不重传；本机删了的篇删远端文件。
    private func pushEntries(
        client: BearyRemoteFileClient, box: EntryRoundBox,
        entryFiles: RemoteListing, trashFiles: RemoteListing,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        // 推阶段读可读快照不用全量完整性口径（140 止血）：待同步篇
        // 使总数与标记对不上时 loadAllEntries 恒 nil，推阶段失明、
        // 本机新版（历史迁移哈希版）推不出去，随后拉回旧版盖回。
        // 本文件其余读本地处同口径（子集只少推／少删，不误删）。
        let localAll = BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []
        let local = localAll.filter { !$0.isDeviceOnly }
        // 只留本机篇的远端 entries 文件待删：转换时没删掉的（离线等），
        // 同步轮次在这里兜底删，不等用户再开隐私页重试。
        let deviceOnlyIds = Set(localAll.filter { $0.isDeviceOnly }.compactMap { $0.id })
        var localById: [String: Entry] = [:]
        for entry in local { if let id = entry.id { localById[id] = entry } }
        // 待推：本机有、远端没有；或远端 etag 与索引一致且本机更新。
        var toUpload: [Entry] = []
        let restoreIds = BearyTombstoneStore.ids(.restore, accountId: accountId)
        for entry in local {
            guard let id = entry.id, !id.isEmpty else { continue }
            // 对端已删（trash 里有该 id）：不重传，等拉取后 finalize drop 本机这篇。
            // 本机待确认恢复篇例外：恢复是本地真相，照常上传活篇，
            // 回收站腿随后删远端 trash 文件，一轮内收敛。
            if trashFiles.files[id] != nil,
               !restoreIds.contains(id) { continue }
            if entryFiles.files[id] == nil {
                toUpload.append(entry)
            } else if let indexed = box.state.entries[id],
                      indexed.etag == entryFiles.files[id]?.etag,
                      (entry.updatedAt ?? entry.createdAt ?? 0) > indexed.versionMs {
                toUpload.append(entry)
            }
        }
        // 待删：远端文件在上一轮索引里、本机日记里没有、本机回收站里有。
        let localTrash = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        var trashById: [String: TrashItem] = [:]
        for item in localTrash { trashById[item.id] = item }
        var toDelete: [String] = []
        // 彻底删除墓碑：远端 entries 旧副本每轮推阶段重试删除，
        // 不看索引（别的设备推上去的副本同样要删干净）。
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        for id in entryFiles.files.keys where box.state.entries[id] != nil || purgedIds.contains(id) {
            if deviceOnlyIds.contains(id) || purgedIds.contains(id) || (localById[id] == nil && trashById[id] != nil) {
                toDelete.append(id)
            }
        }
        pushNextEntry(client: client, entries: toUpload, listing: entryFiles, box: box) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.deleteNextEntry(client: client, ids: toDelete, listing: entryFiles, trashById: trashById, deviceOnlyIds: deviceOnlyIds, purgedIds: purgedIds, box: box, completion: completion)
            }
        }
    }

    private func pushNextEntry(
        client: BearyRemoteFileClient, entries: [Entry], listing: RemoteListing,
        box: EntryRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let entry = entries.first, let id = entry.id, !id.isEmpty else {
            completion(.success(()))
            return
        }
        var rest = entries
        rest.removeFirst()
        // 编不出不能静默跳过：返页集合缺这条，收尾会把本机这条删掉。
        guard let data = try? encoder.encode(entry) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "webdav diary item \(id) does not encode; round aborted, local data preserved")))))
            return
        }
        // 媒体迁移片4：条目 PUT 前先补传本机有的哈希媒体
        // 字节（图片／实况／视频／封面）。本地待同步发布与
        // 本地编辑保存的条目只引用哈希 key，推阶段不补传
        // 媒体的话，对端拉到条目却取不到图（media/<sha>
        // 404）。已在远端的 putMediaFileIfMissing 自行跳过；
        // 本机没有字节的哈希 key（对端已传）跳过不拦。补传
        // 失败整轮失败、条目不 PUT，下轮重试，不留缺图条目。
        pushEntryMedia(client: client, entry: entry) { [weak self] mediaResult in
            guard let self else { return }
            switch mediaResult {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.putPushedEntry(client: client, entry: entry, id: id, data: data, rest: rest, listing: listing, box: box, completion: completion)
            }
        }
    }

    /// 推单篇条目 JSON 本体（媒体补传成功后）。
    private func putPushedEntry(
        client: BearyRemoteFileClient, entry: Entry, id: String, data: Data,
        rest: [Entry], listing: RemoteListing, box: EntryRoundBox,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        // 已有落点原地更新（旧扁平不搬家）；新篇进 createdAt 年月分片。
        let path = listing.primaryPath(for: id)
            ?? Self.shardPath(base: entriesPath, id: id,
                              ms: entry.createdAt ?? Int(Date().timeIntervalSince1970 * 1000))
        putEnsuringParent(client: client, path: path, data: data) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let etag):
                box.remote[id] = entry
                box.state.entries[id] = FileState(
                    etag: etag,
                    versionMs: entry.updatedAt ?? entry.createdAt ?? 0,
                    lastModifiedMs: nil,
                    path: path
                )
                self.saveState(box.state)
                self.pushNextEntry(client: client, entries: rest, listing: listing, box: box, completion: completion)
            }
        }
    }

    /// 补传一篇条目引用的哈希媒体（本机缓存有字节才传，
    /// 顺序逐件，任一失败即整轮失败）。旧 server key 不在
    /// 此列（显示走服务端 CDN，历史副本迁移归后续片）。
    private func pushEntryMedia(
        client: BearyRemoteFileClient, entry: Entry,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        var keys: [String] = []
        var seen = Set<String>()
        let candidates = (entry.images ?? [])
            + Array((entry.liveVideos ?? [:]).values)
            + [entry.videoKey, entry.videoPosterKey, entry.voiceKey].compactMap { $0 }
        for key in candidates where BearyCloudKitSync.isContentHash(key) && !seen.contains(key) {
            seen.insert(key)
            if BearyCloudKitSync.localMediaFileURL(forKey: key) != nil {
                keys.append(key)
            }
        }
        pushNextMedia(client: client, keys: keys, completion: completion)
    }

    private func pushNextMedia(
        client: BearyRemoteFileClient, keys: [String],
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let key = keys.first else {
            completion(.success(()))
            return
        }
        var rest = keys
        rest.removeFirst()
        guard let fileURL = BearyCloudKitSync.localMediaFileURL(forKey: key) else {
            pushNextMedia(client: client, keys: rest, completion: completion)
            return
        }
        putMediaFileIfMissing(client: client, key: key, fileURL: fileURL, mimeType: "application/octet-stream", progress: { _, _ in }) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.pushNextMedia(client: client, keys: rest, completion: completion)
            }
        }
    }

    private func deleteNextEntry(
        client: BearyRemoteFileClient, ids: [String], listing: RemoteListing, trashById: [String: TrashItem],
        deviceOnlyIds: Set<String> = [],
        purgedIds: Set<String> = [],
        box: EntryRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let id = ids.first else {
            completion(.success(()))
            return
        }
        var rest = ids
        rest.removeFirst()
        // 删帖传播：远端文件 mtime 须不晚于本机删帖时间（否则是对端
        // 刚恢复／刚改过的篇，不删，等拉取后合并定胜负）。
        let deletedAtMs = trashById[id]?.deletedAt ?? 0
        client.propfind(path: listing.primaryPath(for: id) ?? Self.flatPath(base: entriesPath, id: id)) { [weak self] result in
            guard let self else { return }
            let remoteLastModifiedMs: Int? = {
                guard case .success(let resources) = result,
                      let resource = resources.first(where: { !$0.isCollection }) else { return nil }
                return resource.lastModified.map { Int($0.timeIntervalSince1970 * 1000) }
            }()
            let shouldDelete: Bool = {
                // 只留本机是用户明示的隐私决定：远端副本无论多新都删，
                // 不走删帖传播的 mtime 对账（对端改过也不能把副本留住）。
                if deviceOnlyIds.contains(id) { return true }
                // 彻底删除是用户明示决定：远端副本无论多新都删，
                // 不走 mtime 对账（回收站条目已删、无 deletedAt 可比）。
                if purgedIds.contains(id) { return true }
                // 拿不到 mtime 即不删（fail-closed：删错比漏删严重）。
                guard let modified = remoteLastModifiedMs else { return false }
                return modified <= deletedAtMs
            }()
            guard shouldDelete else {
                self.deleteNextEntry(client: client, ids: rest, listing: listing, trashById: trashById, deviceOnlyIds: deviceOnlyIds, purgedIds: purgedIds, box: box, completion: completion)
                return
            }
            self.deletePaths(client: client, paths: listing.paths[id] ?? [Self.flatPath(base: entriesPath, id: id)]) { deleteResult in
                switch deleteResult {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    box.remote.removeValue(forKey: id)
                    box.state.entries.removeValue(forKey: id)
                    self.saveState(box.state)
                    self.deleteNextEntry(client: client, ids: rest, listing: listing, trashById: trashById, deviceOnlyIds: deviceOnlyIds, purgedIds: purgedIds, box: box, completion: completion)
                }
            }
        }
    }

    /// 内存分页（createdAt DESC，id DESC；before/beforeId 游标与循环同款）。
    private func pageEntries(
        _ merged: [String: Entry], limit: Int, before: Int?, beforeId: String?,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        let clamped = max(1, min(BearySyncTransportDefaults.pageLimit, limit))
        var sorted = merged.values
            .filter { !$0.isDeviceOnly }
            .sorted {
                if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
                return ($0.id ?? "") > ($1.id ?? "")
            }
        if let before, let beforeId {
            sorted = sorted.filter { entry in
                let created = entry.createdAt ?? 0
                return created < before || (created == before && (entry.id ?? "") < beforeId)
            }
        }
        let page = Array(sorted.prefix(clamped))
        warmUpMedia(for: page)
        completion(.success(EntryList(entries: page, mailboxCount: nil, trashCount: nil,
                                     tlCounts: nil, deliveredTotal: nil, recentPublished: nil)))
    }

    // MARK: - 单篇

    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.listRemote(client: client, base: self.entriesPath) { listResult in
                        switch listResult {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let listing):
                            guard let path = listing.primaryPath(for: id) else {
                                if let entry = BearyEntrySyncStore.loadEntries(accountId: self.accountId, byIds: Set([id]))?.first,
                                   !entry.isDeviceOnly {
                                    completion(.success(entry))
                                } else {
                                    completion(.failure(.notFound))
                                }
                                return
                            }
                            client.get(path: path) { getResult in
                        switch getResult {
                        case .failure(.notFound):
                            // 远端没有：回落本机（刚发布、还没推上去的篇也答得出）。
                            if let entry = BearyEntrySyncStore.loadEntries(accountId: self.accountId, byIds: Set([id]))?.first,
                               !entry.isDeviceOnly {
                                completion(.success(entry))
                            } else {
                                completion(.failure(.notFound))
                            }
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let data):
                            // 解不出报解码错，不冒充不存在（调用方会当已删）。
                            guard let entry = try? self.decoder.decode(Entry.self, from: data),
                                  entry.id == id else {
                                completion(.failure(BearySyncDecodeQuarantine.decodingError(
                                    road: self.backend.roadName, leg: "diary", id: id)))
                                return
                            }
                            guard !entry.isDeviceOnly else {
                                completion(.failure(.notFound))
                                return
                            }
                            self.warmUpMedia(for: [entry])
                            completion(.success(entry))
                            }
                        }
                    }
                }
            }
        }
    }
    }

    // MARK: - 回收站腿

    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.refreshTrash(client: client, before: before, beforeId: beforeId, completion: completion)
                }
            }
        }
    }

    /// 回收站先推后拉：与日记腿同形（拉变了的 -> 推本机新／更新的 ->
    /// 删远端已恢复的 -> 内存分页）。日记腿与回收站腿在同一 kick 里
    /// 先后跑，删帖的 entries/ 文件删除与 trash/ 文件上传之间隔一轮
    /// 也能收敛（本机回收站是真相源，下一轮重推）。
    private func refreshTrash(
        client: BearyRemoteFileClient, before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    ) {
        listRemote(client: client, base: trashPath) { [weak self] trashResult in
            guard let self else { return }
            switch trashResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let trashFiles):
                self.listRemote(client: client, base: entriesPath) { entriesResult in
                    switch entriesResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success(let entryFiles):
                        let box = TrashRoundBox(state: self.loadState())
                        self.pullTrash(client: client, trashFiles: trashFiles, box: box) { pullResult in
                            switch pullResult {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success:
                                self.pushTrash(client: client, box: box, trashFiles: trashFiles, entryFiles: entryFiles) { pushResult in
                                    switch pushResult {
                                    case .failure(let error):
                                        completion(.failure(error))
                                    case .success:
                                        self.pageTrash(box.remote, before: before, beforeId: beforeId, completion: completion)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func pullTrash(
        client: BearyRemoteFileClient, trashFiles: RemoteListing,
        box: TrashRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        for id in box.state.trash.keys where trashFiles.files[id] == nil {
            box.state.trash.removeValue(forKey: id)
        }
        let changed = trashFiles.files.filter { id, resource in
            box.state.trash[id]?.etag != resource.etag
        }
        saveState(box.state)
        BearySyncDecodeQuarantine.prune(accountId: accountId, road: backend.roadName, leg: "trash",
                                        liveIds: Set(trashFiles.files.keys))
        pullNextTrash(client: client, ids: Array(changed.keys), files: trashFiles, box: box, completion: completion)
    }

    private func pullNextTrash(
        client: BearyRemoteFileClient, ids: [String], files: RemoteListing,
        box: TrashRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let id = ids.first else {
            completion(.success(()))
            return
        }
        var rest = ids
        rest.removeFirst()
        client.get(path: files.primaryPath(for: id) ?? Self.flatPath(base: trashPath, id: id)) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                if case .notFound = error {
                    box.state.trash.removeValue(forKey: id)
                    BearySyncDecodeQuarantine.clear(accountId: self.accountId, road: backend.roadName,
                                                    leg: "trash", id: id)
                    self.saveState(box.state)
                    self.pullNextTrash(client: client, ids: rest, files: files, box: box, completion: completion)
                } else {
                    completion(.failure(error))
                }
            case .success(let data):
                // 同日记腿：解不出／id 对不上不静默跳过，残缺集合进
                // 回收站收尾会清掉本机这条。整轮失败或隔离保留。
                guard let item = try? self.decoder.decode(TrashItem.self, from: data),
                      item.id == id else {
                    let resource = files.files[id]
                    let fingerprint = resource?.etag
                        ?? resource?.lastModified.map { String(Int($0.timeIntervalSince1970 * 1000)) }
                        ?? ""
                    let quarantined = BearySyncDecodeQuarantine.recordFailure(
                        accountId: self.accountId, road: backend.roadName, leg: "trash",
                        id: id, fingerprint: fingerprint)
                    guard quarantined else {
                        completion(.failure(BearySyncDecodeQuarantine.decodingError(
                            road: backend.roadName, leg: "trash", id: id)))
                        return
                    }
                    BearyLog.debug(tag: "BearyWebDAVSync", "trash item %@ undecodable, quarantined; local copy preserved", id)
                    if let local = (BearyTrashSyncStore.loadAll(accountId: self.accountId) ?? [])
                        .first(where: { $0.id == id }) {
                        box.remote[id] = local
                    }
                    self.pullNextTrash(client: client, ids: rest, files: files, box: box, completion: completion)
                    return
                }
                BearySyncDecodeQuarantine.clear(accountId: self.accountId, road: backend.roadName,
                                                leg: "trash", id: id)
                box.remote[id] = item
                let resource = files.files[id]
                box.state.trash[id] = FileState(
                    etag: resource?.etag,
                    versionMs: item.deletedAt ?? 0,
                    lastModifiedMs: resource?.lastModified.map { Int($0.timeIntervalSince1970 * 1000) },
                    path: files.primaryPath(for: id)
                )
                self.saveState(box.state)
                self.pullNextTrash(client: client, ids: rest, files: files, box: box, completion: completion)
            }
        }
    }

    private func pushTrash(
        client: BearyRemoteFileClient, box: TrashRoundBox,
        trashFiles: RemoteListing, entryFiles: RemoteListing,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let local = BearyTrashSyncStore.loadAll(accountId: accountId) ?? []
        var localById: [String: TrashItem] = [:]
        for item in local { localById[item.id] = item }
        // 没变的文件：上一轮已拉过正文，本轮 pull 没重拉——从远端全集补齐：
        // 远端文件存在、索引里有、且本轮 pull 没覆盖的，GET 一次拿正文。
        // （与日记腿不同：回收站文件少，直接全量 GET，省掉“上次正文”
        // 的另一份缓存；量小，可接受。）
        var toUpload: [TrashItem] = []
        for item in local {
            // 只留本机条目不进回收站同步腿：正文不推 WebDAV。
            if item.isDeviceOnly { continue }
            // 对端已恢复（entries/ 里有该 id）：不重传，等拉取后回收站
            // finish 把本机这条 drop 掉。
            if entryFiles.files[item.id] != nil { continue }
            if trashFiles.files[item.id] == nil {
                toUpload.append(item)
            } else if let indexed = box.state.trash[item.id],
                      indexed.etag == trashFiles.files[item.id]?.etag,
                      (item.deletedAt ?? 0) > indexed.versionMs {
                toUpload.append(item)
            }
        }
        // 待删：远端 trash 文件在上一轮索引里、本机回收站里没有、
        // 本机日记里有（本机恢复的传播）。
        let localEntryIds = Set((BearyEntrySyncStore.loadReadableEntries(accountId: accountId) ?? []).compactMap { $0.id })
        var toDelete: [String] = []
        let purgedIds = BearyTombstoneStore.ids(.purge, accountId: accountId)
        for id in trashFiles.files.keys where box.state.trash[id] != nil || purgedIds.contains(id) {
            if purgedIds.contains(id) {
                toDelete.append(id)
                continue
            }
            // 只留本机条目的远端 trash 文件（转换前推上去的）删掉；
            // 远端文件本身带只留本机标记的（对端旧版推的）同样删。
            if localById[id]?.isDeviceOnly == true || box.remote[id]?.isDeviceOnly == true {
                toDelete.append(id)
            } else if localById[id] == nil && localEntryIds.contains(id) {
                toDelete.append(id)
            }
        }
        // 先把没变的文件正文补齐，再推、再删。
        let unchanged = trashFiles.files.keys.filter { box.remote[$0] == nil && box.state.trash[$0] != nil }
        fetchUnchangedTrash(client: client, ids: Array(unchanged), listing: trashFiles, box: box) { [weak self] fetchResult in
            guard let self else { return }
            switch fetchResult {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.pushNextTrash(client: client, items: toUpload, listing: trashFiles, box: box) { pushResult in
                    switch pushResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        self.deleteNextTrash(client: client, ids: toDelete, listing: trashFiles, box: box, completion: completion)
                    }
                }
            }
        }
    }

    private func fetchUnchangedTrash(
        client: BearyRemoteFileClient, ids: [String], listing: RemoteListing,
        box: TrashRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let id = ids.first else {
            completion(.success(()))
            return
        }
        var rest = ids
        rest.removeFirst()
        client.get(path: listing.primaryPath(for: id) ?? Self.flatPath(base: trashPath, id: id)) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                if case .notFound = error {
                    self.fetchUnchangedTrash(client: client, ids: rest, listing: listing, box: box, completion: completion)
                } else {
                    completion(.failure(error))
                }
            case .success(let data):
                // 没变的文件补正文同样不许静默跳过：缺这条进收尾会
                // 清掉本机这条。整轮失败或隔离保留（指纹取索引 etag）。
                guard let item = try? self.decoder.decode(TrashItem.self, from: data),
                      item.id == id else {
                    let quarantined = BearySyncDecodeQuarantine.recordFailure(
                        accountId: self.accountId, road: backend.roadName, leg: "trash",
                        id: id, fingerprint: box.state.trash[id]?.etag ?? "")
                    guard quarantined else {
                        completion(.failure(BearySyncDecodeQuarantine.decodingError(
                            road: backend.roadName, leg: "trash", id: id)))
                        return
                    }
                    BearyLog.debug(tag: "BearyWebDAVSync", "trash item %@ undecodable, quarantined; local copy preserved", id)
                    if let local = (BearyTrashSyncStore.loadAll(accountId: self.accountId) ?? [])
                        .first(where: { $0.id == id }) {
                        box.remote[id] = local
                    }
                    self.fetchUnchangedTrash(client: client, ids: rest, listing: listing, box: box, completion: completion)
                    return
                }
                BearySyncDecodeQuarantine.clear(accountId: self.accountId, road: backend.roadName,
                                                leg: "trash", id: id)
                box.remote[id] = item
                self.fetchUnchangedTrash(client: client, ids: rest, listing: listing, box: box, completion: completion)
            }
        }
    }

    private func pushNextTrash(
        client: BearyRemoteFileClient, items: [TrashItem], listing: RemoteListing,
        box: TrashRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let item = items.first else {
            completion(.success(()))
            return
        }
        var rest = items
        rest.removeFirst()
        // 完整 Entry 快照是本地恢复专用，不推 WebDAV（与 LAN
        // 下发同口径）；对端恢复靠 TrashItem 本身字段拼篇。
        var uploadItem = item
        uploadItem.entrySnapshot = nil
        // 编不出不能静默跳过：返页集合缺这条，收尾会清掉本机这条。
        guard let data = try? encoder.encode(uploadItem) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "webdav trash item \(item.id) does not encode; round aborted, local data preserved")))))
            return
        }
        let path = listing.primaryPath(for: item.id)
            ?? Self.shardPath(base: trashPath, id: item.id,
                              ms: item.deletedAt ?? item.createdAt ?? Int(Date().timeIntervalSince1970 * 1000))
        putEnsuringParent(client: client, path: path, data: data) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success(let etag):
                box.remote[item.id] = item
                box.state.trash[item.id] = FileState(
                    etag: etag,
                    versionMs: item.deletedAt ?? 0,
                    lastModifiedMs: nil,
                    path: path
                )
                self.saveState(box.state)
                self.pushNextTrash(client: client, items: rest, listing: listing, box: box, completion: completion)
            }
        }
    }

    private func deleteNextTrash(
        client: BearyRemoteFileClient, ids: [String], listing: RemoteListing,
        box: TrashRoundBox, completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard let id = ids.first else {
            completion(.success(()))
            return
        }
        var rest = ids
        rest.removeFirst()
        deletePaths(client: client, paths: listing.paths[id] ?? [Self.flatPath(base: trashPath, id: id)]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                box.remote.removeValue(forKey: id)
                box.state.trash.removeValue(forKey: id)
                self.saveState(box.state)
                self.deleteNextTrash(client: client, ids: rest, listing: listing, box: box, completion: completion)
            }
        }
    }

    /// 回收站内存分页（deletedAt DESC，id DESC；before 是上一页末条的
    /// deleted_at 毫秒字符串，与 BearyAPI.fetchTrash 同款）。
    private func pageTrash(
        _ merged: [String: TrashItem], before: String?, beforeId: String?,
        completion: @escaping (Result<TrashPage, APIError>) -> Void
    ) {
        var sorted = merged.values.filter { !$0.isDeviceOnly }.sorted {
            if $0.deletedAt != $1.deletedAt { return ($0.deletedAt ?? 0) > ($1.deletedAt ?? 0) }
            return $0.id > $1.id
        }
        if let before, let beforeMs = Int(before), let beforeId {
            sorted = sorted.filter { item in
                let deleted = item.deletedAt ?? 0
                return deleted < beforeMs || (deleted == beforeMs && item.id < beforeId)
            }
        }
        let page = Array(sorted.prefix(BearySyncTransportDefaults.pageLimit))
        completion(.success(TrashPage(items: page, hasMore: sorted.count > page.count)))
    }

    // MARK: - 写：发布／编辑／删除

    func publishEntry(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        ensureFoldersThen(completion: completion) { [weak self] in
            self?.publishEntryAfterEnsure(content: content, images: images, weather: weather, quoteId: quoteId, published: published, mentionedUserId: mentionedUserId, title: title, clientReq: clientReq, locationName: locationName, locationDistrict: locationDistrict, locationLatitude: locationLatitude, locationLongitude: locationLongitude, locationCountry: locationCountry, locationRegion: locationRegion, locationCity: locationCity, locationStreet: locationStreet, temperature: temperature, liveVideos: liveVideos, imgDims: imgDims, visibility: visibility, tags: tags, date: date, timeZoneName: timeZoneName, video: video, publishQuote: publishQuote, uploadProgress: uploadProgress, completion: completion)
        }
    }

    private func publishEntryAfterEnsure(
        content: String, images: [String], weather: String?, quoteId: String?,
        published: Int?, mentionedUserId: Int?, title: String?, clientReq: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, visibility: String?, tags: [String]?,
        date: String?, timeZoneName: String?, video: EntryVideo?, publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    ) {
        // visibility：WebDAV 只存本人的私密日记，无公开档，忽略；
        // publishQuote：被引篇是自己的、会作为独立文件同步，忽略本旗标；
        // uploadProgress：图片在 publishEntry 之前已传完（uploadMedia），
        // 写文件本身无进度可报，忽略。
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            guard !clientReq.isEmpty else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: [], debugDescription: "publishEntry clientReq is empty")))))
                return
            }
            let entryId = BearyWebDAVIdMap.davId(forClientReq: clientReq)
            let createdAt = Self.createdAtMs(date: date, timeZoneName: timeZoneName)
            guard let entry = Self.entryFromPublishParams(
                content: content, images: images, weather: weather, quoteId: quoteId,
                mentionedUserId: mentionedUserId, title: title, clientReq: clientReq,
                entryId: entryId,
                locationName: locationName, locationDistrict: locationDistrict,
                locationLatitude: locationLatitude, locationLongitude: locationLongitude,
                locationCountry: locationCountry, locationRegion: locationRegion,
                locationCity: locationCity, locationStreet: locationStreet,
                temperature: temperature, liveVideos: liveVideos, imgDims: imgDims, tags: tags,
                timeZoneName: timeZoneName, video: video, createdAt: createdAt
            ), let data = try? self.encoder.encode(entry) else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: [], debugDescription: "publishEntry entry does not encode")))))
                return
            }
            // 先验存在（分片与旧扁平都查）：已存在即去重回包、原地
            // 更新那一份（同一 client_req 重发不上两份）；都不在才写
            // createdAt 年月分片。
            self.ensureFolders(client: client) { [weak self] folderResult in
                guard let self else { return }
                switch folderResult {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    let shard = Self.shardPath(base: entriesPath, id: entryId, ms: createdAt)
                    let flat = Self.flatPath(base: entriesPath, id: entryId)
                    client.get(path: shard) { [weak self] shardResult in
                        guard let self else { return }
                        switch shardResult {
                        case .success:
                            self.putPublished(client: client, path: shard, entryId: entryId,
                                              clientReq: clientReq, createdAt: createdAt,
                                              data: data, existed: true, completion: completion)
                        case .failure(let error) where !Self.isNotFound(error):
                            completion(.failure(error))
                        case .failure:
                            client.get(path: flat) { [weak self] flatResult in
                                guard let self else { return }
                                switch flatResult {
                                case .success:
                                    self.putPublished(client: client, path: flat, entryId: entryId,
                                                      clientReq: clientReq, createdAt: createdAt,
                                                      data: data, existed: true, completion: completion)
                                case .failure(let error) where !Self.isNotFound(error):
                                    completion(.failure(error))
                                case .failure:
                                    self.putPublished(client: client, path: shard, entryId: entryId,
                                                      clientReq: clientReq, createdAt: createdAt,
                                                      data: data, existed: false, completion: completion)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func isNotFound(_ error: APIError) -> Bool {
        if case .notFound = error { return true }
        return false
    }

    private func putPublished(client: BearyRemoteFileClient, path: String, entryId: String,
                              clientReq: String, createdAt: Int, data: Data, existed: Bool,
                              completion: @escaping (Result<BearyPublishResult, APIError>) -> Void) {
        putEnsuringParent(client: client, path: path, data: data) { [weak self] putResult in
            guard let self else { return }
            switch putResult {
            case .failure(let error):
                completion(.failure(error))
            case .success(let etag):
                BearyWebDAVIdMap.notePublished(accountId: self.accountId, davId: entryId, clientReq: clientReq)
                var state = self.loadState()
                state.entries[entryId] = FileState(etag: etag, versionMs: createdAt, lastModifiedMs: nil, path: path)
                self.saveState(state)
                completion(.success(BearyPublishResult(id: entryId, publishAt: createdAt, editDeadline: nil, deduped: existed)))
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
        ensureFoldersThen(completion: completion) { [weak self] in
            self?.updateEntryAfterEnsure(id: id, content: content, images: images, weather: weather, quoteId: quoteId, title: title, mentionedUserId: mentionedUserId, clearMentioned: clearMentioned, locationName: locationName, locationDistrict: locationDistrict, clearLocationName: clearLocationName, clearLocationDistrict: clearLocationDistrict, locationLatitude: locationLatitude, locationLongitude: locationLongitude, clearLocationCoords: clearLocationCoords, locationCountry: locationCountry, locationRegion: locationRegion, locationCity: locationCity, locationStreet: locationStreet, clearLocationDetail: clearLocationDetail, temperature: temperature, liveVideos: liveVideos, tags: tags, baselineUpdatedAt: baselineUpdatedAt, force: force, silentImageSwap: silentImageSwap, video: video, clearVideo: clearVideo, completion: completion)
        }
    }

    private func updateEntryAfterEnsure(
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
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            // 先读本机，再读远端（与 iCloud 同款顺序）。
            let localEntry = BearyEntrySyncStore.loadReadableEntries(accountId: self.accountId)?
                .first(where: { $0.id == id })
            if let localEntry {
                self.applyUpdate(client: client, entry: localEntry, id: id, content: content, images: images, weather: weather, quoteId: quoteId, title: title, mentionedUserId: mentionedUserId, clearMentioned: clearMentioned, locationName: locationName, locationDistrict: locationDistrict, clearLocationName: clearLocationName, clearLocationDistrict: clearLocationDistrict, locationLatitude: locationLatitude, locationLongitude: locationLongitude, clearLocationCoords: clearLocationCoords, locationCountry: locationCountry, locationRegion: locationRegion, locationCity: locationCity, locationStreet: locationStreet, clearLocationDetail: clearLocationDetail, temperature: temperature, liveVideos: liveVideos, tags: tags, baselineUpdatedAt: baselineUpdatedAt, force: force, silentImageSwap: silentImageSwap, video: video, clearVideo: clearVideo, completion: completion)
                return
            }
            self.listRemote(client: client, base: entriesPath) { [weak self] listResult in
                guard let self else { return }
                switch listResult {
                case .failure(let error):
                    completion(.failure(error))
                case .success(let listing):
                    guard let path = listing.primaryPath(for: id) else {
                        completion(.failure(.notFound))
                        return
                    }
                    client.get(path: path) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let data):
                            guard let entry = try? self.decoder.decode(Entry.self, from: data) else {
                                completion(.failure(.decoding(DecodingError.dataCorrupted(
                                    DecodingError.Context(codingPath: [], debugDescription: "updateEntry remote entry does not decode")))))
                                return
                            }
                            self.applyUpdate(client: client, entry: entry, id: id, content: content, images: images, weather: weather, quoteId: quoteId, title: title, mentionedUserId: mentionedUserId, clearMentioned: clearMentioned, locationName: locationName, locationDistrict: locationDistrict, clearLocationName: clearLocationName, clearLocationDistrict: clearLocationDistrict, locationLatitude: locationLatitude, locationLongitude: locationLongitude, clearLocationCoords: clearLocationCoords, locationCountry: locationCountry, locationRegion: locationRegion, locationCity: locationCity, locationStreet: locationStreet, clearLocationDetail: clearLocationDetail, temperature: temperature, liveVideos: liveVideos, tags: tags, baselineUpdatedAt: baselineUpdatedAt, force: force, silentImageSwap: silentImageSwap, video: video, clearVideo: clearVideo, completion: completion)
                        }
                    }
                }
            }
        }
    }

    private func applyUpdate(
        client: BearyRemoteFileClient, entry: Entry, id: String,
        content: String, images: [String], weather: String?,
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
        // baseline 乐观锁（服务端同款；force 绕过）：本地 store 已被别的
        // 编辑改过即认输，调用方下一轮重读再试。
        if let baseline = baselineUpdatedAt, !force, entry.updatedAt != baseline {
            completion(.failure(.server("entry changed since read", nil)))
            return
        }
        var updated = entry
        updated.content = content
        updated.images = images
        updated.weather = weather
        updated.quoteId = quoteId
        updated.title = title
        if let mentioned = mentionedUserId {
            updated.mentionedUserId = mentioned
        } else if clearMentioned {
            updated.mentionedUserId = nil
        }
        updated.locationName = clearLocationName ? nil : (locationName ?? updated.locationName)
        updated.locationDistrict = clearLocationDistrict ? nil : (locationDistrict ?? updated.locationDistrict)
        if let latitude = locationLatitude { updated.locationLatitude = latitude }
        if let longitude = locationLongitude { updated.locationLongitude = longitude }
        if clearLocationCoords {
            updated.locationLatitude = nil
            updated.locationLongitude = nil
        }
        updated.locationCountry = clearLocationDetail ? nil : (locationCountry ?? updated.locationCountry)
        updated.locationRegion = clearLocationDetail ? nil : (locationRegion ?? updated.locationRegion)
        updated.locationCity = clearLocationDetail ? nil : (locationCity ?? updated.locationCity)
        updated.locationStreet = clearLocationDetail ? nil : (locationStreet ?? updated.locationStreet)
        if let temperature { updated.temperatureC = temperature }
        if let liveVideos { updated.liveVideos = liveVideos }
        if let tags { updated.tags = tags }
        if let video {
            updated.videoKey = video.key
            updated.videoPosterKey = video.posterKey
            updated.videoDuration = video.duration
        } else if clearVideo {
            updated.videoKey = nil
            updated.videoPosterKey = nil
            updated.videoDuration = nil
        }
        // 真编辑盖更新时间（与服务端落库时盖 updated_at 同义）；
        // 静默换图（silentImageSwap）不盖——换图不算一次编辑。
        if !silentImageSwap {
            updated.updatedAt = Int(Date().timeIntervalSince1970 * 1000)
        }
        guard let data = try? encoder.encode(updated) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "updateEntry entry does not encode")))))
            return
        }
        ensureFolders(client: client) { [weak self] folderResult in
            guard let self else { return }
            switch folderResult {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.listRemote(client: client, base: entriesPath) { [weak self] listResult in
                    guard let self else { return }
                    let existing: String?
                    switch listResult {
                    case .success(let listing):
                        existing = listing.primaryPath(for: id)
                    case .failure(let error) where Self.isNotFound(error):
                        existing = nil
                    case .failure(let error):
                        completion(.failure(error))
                        return
                    }
                    let path = existing ?? Self.shardPath(
                        base: entriesPath, id: id,
                        ms: updated.createdAt ?? Int(Date().timeIntervalSince1970 * 1000))
                    self.putEnsuringParent(client: client, path: path, data: data) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let etag):
                            var state = self.loadState()
                            state.entries[id] = FileState(
                                etag: etag,
                                versionMs: updated.updatedAt ?? updated.createdAt ?? 0,
                                lastModifiedMs: nil,
                                path: path
                            )
                            self.saveState(state)
                            completion(.success(()))
                        }
                    }
                }
            }
        }
    }

    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        ensureFoldersThen(completion: completion) { [weak self] in
            self?.deleteEntryAfterEnsure(id: id, completion: completion)
        }
    }

    private func deleteEntryAfterEnsure(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { [weak self] folderResult in
                guard let self else { return }
                switch folderResult {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.listRemote(client: client, base: entriesPath) { [weak self] listResult in
                        guard let self else { return }
                        switch listResult {
                        case .failure(let error) where Self.isNotFound(error):
                            completion(.success(()))
                        case .failure(let error):
                            completion(.failure(error))
                        case .success(let listing):
                            guard let path = listing.primaryPath(for: id) else {
                                // 删一个不存在的篇是幂等的：目标态已达成，算成功。
                                completion(.success(()))
                                return
                            }
                            client.get(path: path) { [weak self] getResult in
                                guard let self else { return }
                                switch getResult {
                                case .failure(.notFound):
                                    completion(.success(()))
                                case .failure(let error):
                                    completion(.failure(error))
                                case .success(let data):
                                    guard let entry = try? self.decoder.decode(Entry.self, from: data) else {
                                        completion(.failure(.decoding(DecodingError.dataCorrupted(
                                            DecodingError.Context(codingPath: [], debugDescription: "deleteEntry remote entry does not decode")))))
                                        return
                                    }
                                    let nowMs = Int(Date().timeIntervalSince1970 * 1000)
                                    let item = TrashItem(
                                        id: id, content: entry.content, createdAt: entry.createdAt,
                                        publishAt: entry.publishAt, deletedAt: nowMs, daysLeft: 30,
                                        published: entry.isPublic == true ? 1 : 0, visibility: entry.visibility,
                                        title: entry.title, imageKeys: entry.images, tzName: entry.tzName,
                                        isVaulted: entry.isArchived, isFaceLocked: entry.isFaceLocked
                                    )
                                    guard let trashData = try? self.encoder.encode(item) else {
                                        completion(.failure(.decoding(DecodingError.dataCorrupted(
                                            DecodingError.Context(codingPath: [], debugDescription: "deleteEntry trash item does not encode")))))
                                        return
                                    }
                                    // trash 落点：已有原地写，没有进 deletedAt 年月分片。
                                    self.listRemote(client: client, base: trashPath) { [weak self] trashList in
                                        guard let self else { return }
                                        let trashPath: String
                                        switch trashList {
                                        case .success(let trashListing):
                                            trashPath = trashListing.primaryPath(for: id)
                                                ?? Self.shardPath(base: self.trashPath, id: id, ms: nowMs)
                                        case .failure(let error) where Self.isNotFound(error):
                                            trashPath = Self.shardPath(base: self.trashPath, id: id, ms: nowMs)
                                        case .failure(let error):
                                            completion(.failure(error))
                                            return
                                        }
                                        // 先写 trash 文件，再删 entries 全部落点：
                                        // 中途失败仍保留原文，下一轮重推。
                                        self.putEnsuringParent(client: client, path: trashPath, data: trashData) { [weak self] putResult in
                                            guard let self else { return }
                                            switch putResult {
                                            case .failure(let error):
                                                completion(.failure(error))
                                            case .success(let etag):
                                                var state = self.loadState()
                                                state.trash[id] = FileState(etag: etag, versionMs: nowMs, lastModifiedMs: nil, path: trashPath)
                                                self.saveState(state)
                                                self.deletePaths(client: client, paths: listing.paths[id] ?? [path]) { [weak self] deleteResult in
                                                    guard let self else { return }
                                                    switch deleteResult {
                                                    case .failure(let error):
                                                        completion(.failure(error))
                                                    case .success:
                                                        var state = self.loadState()
                                                        state.entries.removeValue(forKey: id)
                                                        self.saveState(state)
                                                        completion(.success(()))
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        ensureFoldersThen(completion: completion) { [weak self] in
            self?.purgeTrashAfterEnsure(id: id, completion: completion)
        }
    }

    private func purgeTrashAfterEnsure(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.listRemote(client: client, base: trashPath) { [weak self] listResult in
                guard let self else { return }
                switch listResult {
                case .failure(let error) where Self.isNotFound(error):
                    completion(.success(()))
                case .failure(let error):
                    completion(.failure(error))
                case .success(let listing):
                    // 扁平＋分片并存时全部落点一并删；没有即幂等成功。
                    self.deletePaths(client: client, paths: listing.paths[id] ?? []) { [weak self] result in
                        guard let self else { return }
                        switch result {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success:
                            var state = self.loadState()
                            state.trash.removeValue(forKey: id)
                            self.saveState(state)
                            completion(.success(()))
                        }
                    }
                }
            }
        }
    }

    // MARK: - profile-assets 腿

    /// profile-assets 交换：GET 全集文件（404 即空集）-> 与本地合并
    /// -> 引用字节（头像＋表情＋评论图，referencedHashes 全集）
    /// 先逐个推 media/<hash>（已在云端
    /// 跳过）-> 合并集与远端不同才 PUT 全集 -> 本机缺的引用字节
    /// 逐个 GET media/<hash> 验哈希落持久目录。下载失败不拦整腿
    /// （记录照常合并、显示走占位，下轮再补）；GET 全集解不出即
    /// 整腿失败，不拿本地集覆盖远端（防把对端集合冲掉）。
    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    client.get(path: self.profileAssetsPath) { [weak self] getResult in
                        guard let self else { return }
                        let remote: BearyProfileAssetsSet
                        switch getResult {
                        case .success(let data):
                            guard let decoded = try? self.decoder.decode(BearyProfileAssetsSet.self, from: data) else {
                                completion(.failure(.decoding(DecodingError.dataCorrupted(
                                    DecodingError.Context(codingPath: [], debugDescription: "webdav profile-assets file does not decode")))))
                                return
                            }
                            remote = decoded
                        case .failure(.notFound):
                            remote = .empty
                        case .failure(let error):
                            completion(.failure(error))
                            return
                        }
                        let merged = BearyProfileAssetsSet.merge(local: local, remote: remote)
                        self.pushProfileAssetsMedia(client: client, set: merged) { pushResult in
                            switch pushResult {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success:
                                self.putProfileAssetsIfChanged(client: client, merged: merged, remote: remote) { putResult in
                                    switch putResult {
                                    case .failure(let error):
                                        completion(.failure(error))
                                    case .success:
                                        self.pullProfileAssetsMedia(client: client, set: merged) {
                                            completion(.success(merged))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 合并后引用字节（头像＋活表情＋活评论图）本机有的逐个推
    /// media/<hash>（putMediaIfMissing 自带存在跳过）；本机没有
    /// 字节的不推——记录照走，等有字节的设备补。串行推（表情
    /// 上限 100 份、评论图随评论数，存在跳过只剩一次 PROPFIND）。
    private func pushProfileAssetsMedia(
        client: BearyRemoteFileClient, set: BearyProfileAssetsSet,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        let hashes = Array(Set(set.referencedHashes)).sorted()
        pushProfileAssetsMedia(client: client, hashes: hashes, index: 0, completion: completion)
    }

    private func pushProfileAssetsMedia(
        client: BearyRemoteFileClient, hashes: [String], index: Int,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard index < hashes.count else {
            completion(.success(()))
            return
        }
        let hash = hashes[index]
        guard let data = BearyProfileAssetsStore.assetData(forHash: hash) else {
            pushProfileAssetsMedia(client: client, hashes: hashes, index: index + 1, completion: completion)
            return
        }
        let mimeType = (data.count >= 4 && data[0] == 0x47 && data[1] == 0x49
            && data[2] == 0x46 && data[3] == 0x38) ? "image/gif" : "image/jpeg"
        putMediaIfMissing(client: client, key: hash, data: data, mimeType: mimeType, progress: nil) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.pushProfileAssetsMedia(client: client, hashes: hashes, index: index + 1, completion: completion)
            }
        }
    }

    private func putProfileAssetsIfChanged(
        client: BearyRemoteFileClient, merged: BearyProfileAssetsSet, remote: BearyProfileAssetsSet,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        guard merged != remote else {
            completion(.success(()))
            return
        }
        guard let data = try? encoder.encode(merged) else {
            completion(.failure(.decoding(DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: [], debugDescription: "webdav profile-assets set does not encode")))))
            return
        }
        client.put(path: profileAssetsPath, data: data, mimeType: "application/json", progress: nil) { result in
            switch result {
            case .success:
                completion(.success(()))
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    /// 本机缺的合并后引用字节逐个拉 media/<hash>：验哈希落持久
    /// 目录；拉不到／对不上都静默继续下一份（best-effort，与媒体
    /// 预热同口径），记录照常合并、显示走占位等下轮补。
    private func pullProfileAssetsMedia(
        client: BearyRemoteFileClient, set: BearyProfileAssetsSet,
        completion: @escaping () -> Void
    ) {
        let missing = Array(Set(set.referencedHashes))
            .filter { !BearyProfileAssetsStore.hasAssetData(forHash: $0) }
            .sorted()
        pullProfileAssetsMedia(client: client, hashes: missing, index: 0, completion: completion)
    }

    private func pullProfileAssetsMedia(
        client: BearyRemoteFileClient, hashes: [String], index: Int,
        completion: @escaping () -> Void
    ) {
        guard index < hashes.count else {
            completion()
            return
        }
        let hash = hashes[index]
        client.get(path: "\(mediaPath)/\(hash)") { [weak self] result in
            if case .success(let data) = result {
                _ = BearyProfileAssetsStore.storeAssetData(data, expectedHash: hash)
            }
            guard let self else {
                completion()
                return
            }
            self.pullProfileAssetsMedia(client: client, hashes: hashes, index: index + 1, completion: completion)
        }
    }

    // MARK: - 设置腿

    /// 设置交换（WebDAV／Dropbox 共用引擎）：GET settings.json
    /// （404 即空集）-> 与本地按 mergedSet 合并（未打戳默认值不
    /// 推、相等远端胜）-> 合并集与远端不同才 PUT -> 回合并集。
    /// 客户端经加密装饰器，开启同步加密时文件自动加密、双读明文。
    /// GET 解不出即整腿失败，不拿本地集覆盖远端。
    func syncSettings(_ local: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    client.get(path: self.settingsPath) { [weak self] getResult in
                        guard let self else { return }
                        let remote: [BearySettingsSyncEntry]
                        switch getResult {
                        case .success(let data):
                            guard let decoded = try? self.decoder.decode(BearySettingsSyncList.self, from: data) else {
                                completion(.failure(.decoding(DecodingError.dataCorrupted(
                                    DecodingError.Context(codingPath: [], debugDescription: "webdav settings file does not decode")))))
                                return
                            }
                            remote = decoded.settings
                        case .failure(.notFound):
                            remote = []
                        case .failure(let error):
                            completion(.failure(error))
                            return
                        }
                        let merged = BearySettingsSyncMerge.mergedSet(local: local, remote: remote)
                        let remoteMerged = BearySettingsSyncMerge.mergedSet(local: [], remote: remote)
                        guard merged != remoteMerged else {
                            completion(.success(merged))
                            return
                        }
                        guard let data = try? self.encoder.encode(BearySettingsSyncList(settings: merged)) else {
                            completion(.failure(.decoding(DecodingError.dataCorrupted(
                                DecodingError.Context(codingPath: [], debugDescription: "webdav settings set does not encode")))))
                            return
                        }
                        client.put(path: self.settingsPath, data: data, mimeType: "application/json", progress: nil) { putResult in
                            switch putResult {
                            case .success:
                                completion(.success(merged))
                            case .failure(let error):
                                completion(.failure(error))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 草稿腿

    /// 草稿交换（WebDAV／Dropbox 共用引擎）：GET drafts.json
    /// （404 即空集）-> mergedSet 合并 -> 有变才 PUT -> 回合并集。
    /// 加密装饰器自动加密；GET 解不出整腿失败，不覆盖远端。
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    client.get(path: self.draftsPath) { [weak self] getResult in
                        guard let self else { return }
                        let remote: [BearyDraftSyncRecord]
                        switch getResult {
                        case .success(let data):
                            guard let decoded = try? self.decoder.decode(BearyDraftSyncList.self, from: data) else {
                                completion(.failure(.decoding(DecodingError.dataCorrupted(
                                    DecodingError.Context(codingPath: [], debugDescription: "webdav drafts file does not decode")))))
                                return
                            }
                            remote = decoded.drafts
                        case .failure(.notFound):
                            remote = []
                        case .failure(let error):
                            completion(.failure(error))
                            return
                        }
                        let merged = BearyDraftSync.mergedSet(local: local, remote: remote)
                        guard merged != BearyDraftSync.mergedSet(local: [], remote: remote) else {
                            completion(.success(merged))
                            return
                        }
                        guard let data = try? self.encoder.encode(BearyDraftSyncList(drafts: merged)) else {
                            completion(.failure(.decoding(DecodingError.dataCorrupted(
                                DecodingError.Context(codingPath: [], debugDescription: "webdav drafts set does not encode")))))
                            return
                        }
                        client.put(path: self.draftsPath, data: data, mimeType: "application/json", progress: nil) { putResult in
                            switch putResult {
                            case .success:
                                completion(.success(merged))
                            case .failure(let error):
                                completion(.failure(error))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - 日记本腿

    /// 日记本交换（WebDAV／Dropbox 共用引擎）：GET books.json
    /// （404 即空集，文件内不带封面字节）-> mergedSet 合并 ->
    /// 封面字节逐个推 media/<hash>（已在云端跳过）-> 有变才
    /// PUT 全集 -> 本机缺的引用封面字节逐个拉回随集返回。
    /// 加密装饰器自动加密文件与媒体；GET 解不出整腿失败。
    func syncBooks(_ local: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    client.get(path: self.booksPath) { [weak self] getResult in
                        guard let self else { return }
                        let remote: BearyBookSyncSet
                        switch getResult {
                        case .success(let data):
                            guard let decoded = try? self.decoder.decode(BearyBookSyncSet.self, from: data) else {
                                completion(.failure(.decoding(DecodingError.dataCorrupted(
                                    DecodingError.Context(codingPath: [], debugDescription: "webdav books file does not decode")))))
                                return
                            }
                            remote = decoded
                        case .failure(.notFound):
                            remote = BearyBookSyncSet()
                        case .failure(let error):
                            completion(.failure(error))
                            return
                        }
                        let merged = BearyBookSync.mergedSet(local: local, remote: remote)
                        self.pushCoverMedia(client: client, set: merged) { pushResult in
                            switch pushResult {
                            case .failure(let error):
                                completion(.failure(error))
                            case .success:
                                var fileSet = merged
                                fileSet.coverDataByHash = [:]
                                var remoteFileSet = BearyBookSync.mergedSet(local: BearyBookSyncSet(), remote: remote)
                                remoteFileSet.coverDataByHash = [:]
                                let finish = { [weak self] in
                                    guard let self else { return }
                                    self.pullCoverMedia(client: client, set: merged) { filled in
                                        completion(.success(filled))
                                    }
                                }
                                guard fileSet != remoteFileSet else {
                                    finish()
                                    return
                                }
                                guard let data = try? self.encoder.encode(fileSet) else {
                                    completion(.failure(.decoding(DecodingError.dataCorrupted(
                                        DecodingError.Context(codingPath: [], debugDescription: "webdav books set does not encode")))))
                                    return
                                }
                                client.put(path: self.booksPath, data: data, mimeType: "application/json", progress: nil) { putResult in
                                    switch putResult {
                                    case .success:
                                        finish()
                                    case .failure(let error):
                                        completion(.failure(error))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func pushCoverMedia(client: BearyRemoteFileClient, set: BearyBookSyncSet,
                                completion: @escaping (Result<Void, APIError>) -> Void) {
        let hashes = Array(set.coverDataByHash.keys).sorted()
        pushCoverMedia(client: client, set: set, hashes: hashes, index: 0, completion: completion)
    }

    private func pushCoverMedia(client: BearyRemoteFileClient, set: BearyBookSyncSet,
                                hashes: [String], index: Int,
                                completion: @escaping (Result<Void, APIError>) -> Void) {
        guard index < hashes.count else {
            completion(.success(()))
            return
        }
        let hash = hashes[index]
        guard let data = set.coverDataByHash[hash] else {
            pushCoverMedia(client: client, set: set, hashes: hashes, index: index + 1, completion: completion)
            return
        }
        putMediaIfMissing(client: client, key: hash, data: data, mimeType: "image/jpeg", progress: nil) { [weak self] result in
            guard let self else { return }
            switch result {
            case .failure(let error):
                completion(.failure(error))
            case .success:
                self.pushCoverMedia(client: client, set: set, hashes: hashes, index: index + 1, completion: completion)
            }
        }
    }

    /// 拉本机缺的引用封面字节随集返回；单份失败静默（记录照常
    /// 合并、封面走主题占位，下轮再补），验哈希才收。
    private func pullCoverMedia(client: BearyRemoteFileClient, set: BearyBookSyncSet,
                                completion: @escaping (BearyBookSyncSet) -> Void) {
        let referenced = Set(set.books.filter { $0.deleted == 0 }.compactMap { $0.coverHash })
        let missing = referenced.filter { set.coverDataByHash[$0] == nil }.sorted()
        pullCoverMedia(client: client, set: set, hashes: missing, index: 0, completion: completion)
    }

    private func pullCoverMedia(client: BearyRemoteFileClient, set: BearyBookSyncSet,
                                hashes: [String], index: Int,
                                completion: @escaping (BearyBookSyncSet) -> Void) {
        guard index < hashes.count else {
            completion(set)
            return
        }
        let hash = hashes[index]
        client.get(path: "\(mediaPath)/\(hash)") { [weak self] result in
            var next = set
            if case .success(let data) = result,
               BearyCrypto.sha256Hex(data) == hash {
                next.coverDataByHash[hash] = data
            }
            guard let self else {
                completion(next)
                return
            }
            self.pullCoverMedia(client: client, set: next, hashes: hashes, index: index + 1, completion: completion)
        }
    }

    // MARK: - 媒体

    @discardableResult
    func uploadImage(
        dataUrl: String, width: Int, height: Int,
        thumbDataUrl: String?, videoDataUrl: String?, fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask? {
        // 缩略图不单独存：图片加载器读缩略图 key（<sha>_t）时会剥掉 _t、
        // 直接读原图缓存（与 iCloud 同款），不另占一份。
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let data = Self.dataFromDataURL(dataUrl) else {
                completion(.failure(.decoding(DecodingError.dataCorrupted(
                    DecodingError.Context(codingPath: [], debugDescription: "uploadImage dataUrl does not decode")))))
                return
            }
            let mimeType = Self.mimeTypeFromDataURL(dataUrl) ?? "image/jpeg"
            let liveVideoData = videoDataUrl.flatMap { Self.dataFromDataURL($0) }
            self.uploadMedia(
                data: data, mimeType: mimeType, width: width, height: height,
                thumbData: nil, liveVideoData: liveVideoData, fingerprint: fingerprint,
                progress: uploadProgress, completion: completion
            )
        }
        return nil
    }

    func uploadMedia(
        data: Data, mimeType: String, width: Int, height: Int,
        thumbData: Data?, liveVideoData: Data?, fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            // 先写本机内容缓存（与 iCloud 同款）：key 即内容 sha，
            // 发布本机立即能看到图；显示侧只认这个缓存。
            let key = BearyCloudKitSync.cacheMediaData(data)
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.putMediaIfMissing(client: client, key: key, data: data, mimeType: mimeType, progress: progress) { putResult in
                        switch putResult {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success:
                            guard let liveVideoData else {
                                completion(.success(BearyUploadResult(key: key, liveKey: nil, libraryFull: nil, duplicate: nil)))
                                return
                            }
                            let liveKey = BearyCloudKitSync.cacheMediaData(liveVideoData)
                            self.putMediaIfMissing(client: client, key: liveKey, data: liveVideoData, mimeType: "video/mp4", progress: nil) { liveResult in
                                switch liveResult {
                                case .failure(let error):
                                    completion(.failure(error))
                                case .success:
                                    completion(.success(BearyUploadResult(key: key, liveKey: liveKey, libraryFull: nil, duplicate: nil)))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 已在云端的文件跳过不重传（PROPFIND media/<sha> 验存在）。
    private func putMediaIfMissing(
        client: BearyRemoteFileClient, key: String, data: Data, mimeType: String,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        client.propfind(path: "\(mediaPath)/\(key)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                progress?(Int64(data.count), Int64(data.count))
                completion(.success(()))
            case .failure(.notFound):
                client.put(path: "\(mediaPath)/\(key)", data: data, mimeType: mimeType, progress: progress) { putResult in
                    switch putResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        completion(.success(()))
                    }
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    func uploadMediaFile(
        fileURL: URL, mimeType: String, duration: Int, width: Int, height: Int,
        fileSize: Int, posterData: Data, resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    ) {
        workQueue.async { [weak self] in
            guard let self else { return }
            guard let client = self.makeClient() else {
                completion(.failure(.unauthorized))
                return
            }
            guard !isCancelled() else {
                completion(.failure(.cancelled))
                return
            }
            // v1 单段 PUT：resume state 只记一段；失败即从头重传。
            // 先把文件流进本机内容缓存（边读边算 sha，整文件不进内存），
            // 再从原文件流式 PUT 上去。
            let key: String
            do {
                key = try BearyCloudKitSync.cacheMediaFile(
                    at: fileURL, totalBytes: Int64(fileSize), progress: nil, isCancelled: isCancelled
                )
            } catch {
                completion(.failure(Self.apiError(from: error)))
                return
            }
            let posterKey = BearyCloudKitSync.cacheMediaData(posterData)
            var state = BearyMediaResumeState(uploadId: key, partSize: fileSize, totalParts: 1, nextPartIndex: 0, etags: [:])
            onResumeState(state)
            self.ensureFolders(client: client) { result in
                switch result {
                case .failure(let error):
                    completion(.failure(error))
                case .success:
                    self.putMediaFileIfMissing(client: client, key: key, fileURL: fileURL, mimeType: mimeType, progress: progress) { putResult in
                        switch putResult {
                        case .failure(let error):
                            completion(.failure(error))
                        case .success:
                            state.nextPartIndex = 1
                            onResumeState(state)
                            // 封面是小图，走 Data PUT。
                            self.putMediaIfMissing(client: client, key: posterKey, data: posterData, mimeType: "image/jpeg", progress: nil) { posterResult in
                                switch posterResult {
                                case .failure(let error):
                                    completion(.failure(error))
                                case .success:
                                    completion(.success(BearyMediaUploadSuccess(key: key, posterKey: posterKey)))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// 视频文件已在云端即跳过；否则从磁盘流式 PUT（整文件不进内存）。
    private func putMediaFileIfMissing(
        client: BearyRemoteFileClient, key: String, fileURL: URL, mimeType: String,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        completion: @escaping (Result<Void, APIError>) -> Void
    ) {
        client.propfind(path: "\(mediaPath)/\(key)") { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                completion(.success(()))
            case .failure(.notFound):
                client.putFile(path: "\(mediaPath)/\(key)", fileURL: fileURL, mimeType: mimeType, progress: progress) { putResult in
                    switch putResult {
                    case .failure(let error):
                        completion(.failure(error))
                    case .success:
                        completion(.success(()))
                    }
                }
            case .failure(let error):
                completion(.failure(error))
            }
        }
    }

    // MARK: - 媒体预热

    /// 返页前同步拉图片／实况／封面（best-effort：失败不拦整页，
    /// 最多等 15 秒）；视频文件扔后台慢慢拉。
    private func warmUpMedia(for entries: [Entry]) {
        guard let client = makeClient() else { return }
        var eager: [String] = []
        var videos: [String] = []
        for entry in entries {
            for key in entry.images ?? [] where BearyCloudKitSync.isContentHash(key) {
                if BearyCloudKitSync.localMediaFileURL(forKey: key) == nil { eager.append(key) }
            }
            for key in (entry.liveVideos ?? [:]).values where BearyCloudKitSync.isContentHash(key) {
                if BearyCloudKitSync.localMediaFileURL(forKey: key) == nil { eager.append(key) }
            }
            if let poster = entry.videoPosterKey, BearyCloudKitSync.isContentHash(poster),
               BearyCloudKitSync.localMediaFileURL(forKey: poster) == nil {
                eager.append(poster)
            }
            if let video = entry.videoKey, BearyCloudKitSync.isContentHash(video),
               BearyCloudKitSync.localMediaFileURL(forKey: video) == nil {
                videos.append(video)
            }
            // 语音哈希字节返页前同步拉（音频小，与图片同档）。
            if let voice = entry.voiceKey, BearyCloudKitSync.isContentHash(voice),
               BearyCloudKitSync.localMediaFileURL(forKey: voice) == nil {
                eager.append(voice)
            }
        }
        // 并发拉，至多等 15 秒：超时即返页，剩下的下次再拉。
        let group = DispatchGroup()
        for key in Array(Set(eager)) {
            group.enter()
            downloadMedia(client: client, key: key, maxBytes: Self.eagerMediaMaxBytes) {
                group.leave()
            }
        }
        _ = group.wait(timeout: .now() + Self.warmUpTimeoutSeconds)
        for key in Array(Set(videos)) {
            let client = client
            backgroundQueue.async { [weak self] in
                self?.downloadMedia(client: client, key: key, maxBytes: nil) {}
            }
        }
    }

    /// GET media/<sha> 到临时文件，流式进本机内容缓存；哈希对不上
    /// 即当失败（缓存里那份按真哈希存着，无害）。全程 best-effort。
    private func downloadMedia(
        client: BearyRemoteFileClient, key: String, maxBytes: Int64?,
        done: @escaping () -> Void
    ) {
        client.download(path: "\(mediaPath)/\(key)") { result in
            defer { done() }
            guard case .success(let tempURL) = result else { return }
            defer { try? FileManager.default.removeItem(at: tempURL) }
            guard let size = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? NSNumber)?.int64Value else { return }
            if let maxBytes, size > maxBytes { return }
            guard let hash = try? BearyCloudKitSync.cacheMediaFile(at: tempURL, totalBytes: size, progress: nil, isCancelled: { false }),
                  hash == key else { return }
        }
    }

    // MARK: - 小件

    private static func apiError(from error: Error) -> APIError {
        if let apiError = error as? APIError { return apiError }
        return .network(error)
    }

    /// dataUrl 解码（与 BearyCloudKitSync.dataFromDataURL 同款）。
    private static func dataFromDataURL(_ url: String) -> Data? {
        guard let comma = url.firstIndex(of: ",") else { return nil }
        return Data(base64Encoded: String(url[url.index(after: comma)...]), options: .ignoreUnknownCharacters)
    }

    private static func mimeTypeFromDataURL(_ url: String) -> String? {
        guard url.hasPrefix("data:") else { return nil }
        let header = url.dropFirst(5).prefix(while: { $0 != "," && $0 != ";" })
        return header.isEmpty ? nil : String(header)
    }

    /// 发布参数 -> Entry（与 BearyCloudKitSync.entryFromPublishParams
    /// 同款字段口径；id 用 davId，不用 clientReq 原值）。
    private static func entryFromPublishParams(
        content: String, images: [String], weather: String?, quoteId: String?,
        mentionedUserId: Int?, title: String?, clientReq: String, entryId: String,
        locationName: String?, locationDistrict: String?,
        locationLatitude: Double?, locationLongitude: Double?,
        locationCountry: String?, locationRegion: String?, locationCity: String?,
        locationStreet: String?, temperature: Int?,
        liveVideos: [String: String]?, imgDims: [String: [Int]]?, tags: [String]?,
        timeZoneName: String?, video: EntryVideo?, createdAt: Int
    ) -> Entry? {
        var dict: [String: Any] = [
            "id": entryId, "content": content, "images": images,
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
        // 入库 dims（补修组C）：只留本篇 images 内的有效尺寸，
        // 首帧定宽凭它，不再等图到后纠宽。
        if let imgDims {
            let dims = imgDims.filter { images.contains($0.key) && $0.value.count >= 2 && $0.value[0] > 0 && $0.value[1] > 0 }
            if !dims.isEmpty { dict["imgDims"] = dims }
        }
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

    /// 与 BearyCloudKitSync.createdAtMs 同款：date 当天中午，
    /// 否则现在。published 是可见性旗标（0／1），不是时间戳，
    /// 误用会让新篇 createdAt 落成 0／1 沉到 1970 年。
    private static func createdAtMs(date: String?, timeZoneName: String?) -> Int {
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
}
