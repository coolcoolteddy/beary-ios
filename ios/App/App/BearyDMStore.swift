import Foundation

extension Notification.Name {
    /// 私信本地优先（2026-11-30 Li 定）：聊天页把刚发出去的消息写进待发文件后
    /// 即发（无 object）——消息页会话列表接到后只做本地合并刷新，不走网络；
    /// 后台同步回来再由 60 秒轮询纠正。
    static let bearyDMMessageSent = Notification.Name("bearyDMMessageSent")
}

// MARK: - 私信本地持久化（四档开放配套）
//
// 服务端消息只保留 7 天，本地不设过期：删 App 才丢。文件按账号分存，
// 与草稿 v3 同款目录（ApplicationSupport）与原子写，绝不混账号。
// 文件：beary_dm_<accountId>.json，内容为会话字典（key = 对方 id 字符串）。
// 每次服务端历史/翻 older 成功后把当批写入，聊天页先显本地再与服务端合并。
//
// 损坏保护（审计四轮 01）：读盘严格区分“首次无文件”与“文件损坏”——
// 损坏绝不能当成空库。损坏时禁止覆盖：原文件不动，另存一份时间戳 .bak，
// saveMessages 只回本次服务端新消息、不写盘；恢复/丢弃入口见
// restoreCorruptBackup / discardCorruptStore。损坏态只在 ioQueue 内登记。
// 第七轮 #4：持久化不再走主线程同步整库读写。旧路径在网络回包的主线程
// 回调里调 saveMessages（整份 JSON 同步读、解码、合并、编码、原子写），
// 紧接着 messages() 又把整份文件读解码一次；文件随服务端 7 天保留＋
// 本地长期保留不断增长，主线程卡顿随之变长。
// 现行：全部磁盘读写只走 ioQueue（主线原有串行队列）；每账号整库在内存
// 里只保留一份索引（首次访问时懒加载一次，之后写只做合并＋编码＋原子
// 写，不再重复读盘解码）；调用方只拿排序好的结果回调（主线程派发）。
// 并发写由串行队列排队，绝不丢批、不串号。损坏不进索引（见 cachedAll），
// 损坏时仍按审计四轮 01 禁止覆盖写盘。

enum BearyDMStore {

    struct StoredPeer: Codable, Equatable {
        var id: Int?
        var displayName: String?
        var handle: String?
        var avatarUrl: String?
    }

    struct StoredMessage: Codable, Equatable {
        var id: Int?
        var senderId: Int?
        var body: String?
        var createdAt: Int?
        // 审计第 26 轮第 5 项：服务端透传的客户端消息 ID（history 回 client_message_id）。
        // 认领在 persistMessages 合并后的行上跑，不经本字段透传就会在入库时丢掉；
        // 旧文件无此键，默认值 nil 解码不受影响，无 ID 的旧行走原窗口回退。
        var clientMessageId: String? = nil
        // 左滑回复（2026-11-26 Li 定）：被回复消息的 id 与 history JOIN 下发的引用
        // （是否本人／发送人展示名／正文摘要）。旧文件无此键，默认值 nil 解码不受影响。
        var replyTo: Int? = nil
        var replyFromMe: Bool? = nil
        var replySenderName: String? = nil
        var replyBody: String? = nil
        // 已读回执（2026-11-29 Li 定）：history 下发的 read 透传本地，聊天页
        // 状态标（双勾）重进页仍能画；旧文件无此键，默认值 nil 解码不受影响。
        var read: Bool? = nil
        // 私信发图（2026-11-29）：图片 key／宽高／签名链接。签名链接 24 小时
        // 过期，只当缓存值——每次拉 history 服务端行都会刷新；旧文件无此键，
        // 默认值 nil 解码不受影响。
        var imageKey: String? = nil
        var imageW: Int? = nil
        var imageH: Int? = nil
        var imageUrl: String? = nil
        var thumbUrl: String? = nil
        // 私信语音（2026-12-02）：音频 key／秒数／签名链接。签名链接 24 小时
        // 过期，只当缓存值——每次拉 history 服务端行都会刷新；旧文件无此键，
        // 默认值 nil 解码不受影响。
        var audioKey: String? = nil
        var audioDuration: Int? = nil
        var audioUrl: String? = nil
    }

    struct StoredConversation: Codable, Equatable {
        var peer: StoredPeer
        var messages: [StoredMessage]
    }

    struct LocalConversation {
        var peer: BearyAPI.FriendUser
        var lastBody: String?
        var lastAt: Int?
    }

    // 读盘结果见 BearyDMStoreCore.LoadOutcome：缺文件（首次用）与文件损坏严格区分，损坏绝不能当成空库。
    /// 仅测试用：覆盖 ApplicationSupport 根目录（默认 nil 走系统目录）。
    /// 单测把它指到临时目录，直接跑真实文件的损坏/写盘失败/切号路径。
    static var testBaseDirectory: URL? {
        didSet {
            // 换目录即清内存索引：单测每测换临时目录，旧目录的数据不得串进新目录；
            // 只在 ioQueue 内读写索引（syncOnIO 排队，队列内重入直接执行）。
            syncOnIO { memoryIndex = [:]; persistedAccountIds = [] }
        }
    }

    // 全仓私信文件读写唯一串行队列：读改写都在这里排队，主线程只发任务；
    // 同步入口（会话列表合并）经 syncOnIO，队列内重入直接执行不死锁。
    private static let ioQueueKey = DispatchSpecificKey<Void>()
    private static let ioQueue: DispatchQueue = {
        // 完成回调挂用户可见状态（发送态／会话列表新鲜度），主线程同步入口
        // 也等这条队列：.utility 在机器忙时会被饿死几十秒——2026-11-30 主线
        // CI 上 5000 条 save 的回调 30 秒没到、测试超时，同机 2000 条 save
        // 随后 0.07 秒完成，排除性能回归。编码＋写盘本身短、又全在后台，
        // 提级不挡主线程，只让它在忙时也能排上队。
        let queue = DispatchQueue(label: "beary.dmStore.io", qos: .userInitiated)
        queue.setSpecific(key: ioQueueKey, value: ())
        return queue
    }()

    private static func syncOnIO<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: ioQueueKey) != nil { return work() }
        return ioQueue.sync(execute: work)
    }

    /// 复用 coder（B-P1-4）：JSONDecoder 非线程安全；本 enum 的解码只在 ioQueue 内
    /// （同步入口经 syncOnIO）与单测里发生——生产侧单队列可直接复用一个静态实例，
    /// 单测直调可能与 ioQueue 并发，故仍以一把锁守住；锁只包住解码调用本身，不跨 IO。
    private static let coderLock = NSLock()
    private static let sharedDecoder = JSONDecoder()

    private static func decodeShared<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedDecoder.decode(type, from: data)
    }

    private static func baseDirectory() -> URL? {
        if let test = testBaseDirectory { return test }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
    }

    /// 内存索引：账号 id → 整库会话字典。只在 ioQueue 上读写，锁外绝不触碰。
    /// 首次访问某账号时从磁盘懒加载一次并缓存；之后每次 save 只在内存里
    /// 合并、编码整库原子写回，不再读盘解码。账号键隔离：不同账号各占一条目，
    /// 切号不串读；账号上限 3 个，常驻量与单文件量级一致（旧 loadAll 的整库
    /// 字典本就是每次调用的临时常驻量，新索引只是把它留了下来，不另增量级）。
    private static var memoryIndex: [Int: [String: StoredConversation]] = [:]

    /// 内存索引与磁盘一致的账号：cachedAll 从盘上读入（.loaded／.missing）或
    /// persistMessages 写盘成功后记入；写盘失败即除名。persistMessages 的无
    /// 变化短路只对已记入的账号生效——上次写盘失败过、内存里攥着未落盘数据
    /// 时不得跳过，否则失败重试会被吞掉、调用方还收不到 saved=false。
    /// 只在 ioQueue 上读写；换测试目录清索引时一并清掉。
    private static var persistedAccountIds: Set<Int> = []

    /// 取某账号整库（只在 ioQueue 上调）。返回整库与是否损坏：
    /// .loaded 缓存并返回；.missing 缓存 [:] 返回 [:]；
    /// .corrupt 返回 [:] 但不缓存——否则下次 save 会把损坏文件覆盖掉，
    /// 这是相对审计四轮 01 的回归。损坏登记仍由 loadAll 完成。
    private static func cachedAll(accountId: Int) -> (all: [String: StoredConversation], corrupt: Bool) {
        if let cached = memoryIndex[accountId] { return (cached, false) }
        switch loadAll(accountId: accountId) {
        case .loaded(let all):
            memoryIndex[accountId] = all
            persistedAccountIds.insert(accountId)
            return (all, false)
        case .missing:
            memoryIndex[accountId] = [:]
            persistedAccountIds.insert(accountId)
            return ([:], false)
        case .corrupt:
            return ([:], true)
        }
    }

    private static func fileURL(forAccount accountId: Int?) -> URL? {
        guard let accountId = accountId,
              let base = baseDirectory() else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("beary_dm_\(accountId).json")
    }

    /// 损坏登记（只在 ioQueue 内读写）：记下账号；原文件不动，另存一份时间戳 .bak。
    /// 同一轮损坏只备一份，免得每次读取都刷一个新备份。复制失败不记已备份
    /// （下次读重试），但损坏登记保留——写盘仍禁，防覆盖原文件。
    private static var corruptAccountIds: Set<Int> = []
    private static var corruptBackupAccountIds: Set<Int> = []

    private static func noteCorruptStore(accountId: Int?, fileURL url: URL) {
        guard let accountId = accountId else { return }
        corruptAccountIds.insert(accountId)
        guard !corruptBackupAccountIds.contains(accountId) else { return }
        do {
            try FileManager.default.copyItem(at: url, to: BearyDMStoreCore.corruptBackupURL(for: url))
            corruptBackupAccountIds.insert(accountId)
        } catch {
            // 备份失败：不记已备份，下次读重试；损坏登记已留，写盘继续禁。
        }
    }

    /// 该账号最新的损坏备份（只在 ioQueue 内调用）。
    private static func latestCorruptBackupURL(accountId: Int?) -> URL? {
        guard let accountId = accountId, let base = baseDirectory() else { return nil }
        let prefix = "beary_dm_\(accountId).json.corrupt-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        guard let bak = names.filter({ $0.hasPrefix(prefix) && $0.hasSuffix(".bak") }).sorted().last else { return nil }
        return base.appendingPathComponent(bak)
    }

    /// 本账号本地库是否已确认损坏（损坏态下 saveMessages 不再写盘）。
    static func isStoreCorrupt(accountId: Int?) -> Bool {
        guard let accountId = accountId else { return false }
        return syncOnIO { corruptAccountIds.contains(accountId) }
    }

    /// 恢复入口：用通过解码校验的最新 .bak 覆盖损坏原文件，成功才清损坏态。
    /// 备份本身解码失败（也是坏的）时返回 false，原文件不动。
    static func restoreCorruptBackup(accountId: Int?, completion: @escaping (Bool) -> Void) {
        ioQueue.async {
            guard let accountId = accountId,
                  let url = fileURL(forAccount: accountId),
                  let backup = latestCorruptBackupURL(accountId: accountId),
                  let data = try? Data(contentsOf: backup),
                  case .loaded = BearyDMStoreCore.decode(data) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            do {
                if FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                try FileManager.default.copyItem(at: backup, to: url)
                corruptAccountIds.remove(accountId)
                corruptBackupAccountIds.remove(accountId)
                memoryIndex.removeValue(forKey: accountId)
                persistedAccountIds.remove(accountId)
                DispatchQueue.main.async { completion(true) }
            } catch {
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    /// 丢弃损坏原文件（须已有 .bak 备份才执行）；之后重新同步即重建新文件。
    static func discardCorruptStore(accountId: Int?, completion: @escaping (Bool) -> Void) {
        ioQueue.async {
            guard let accountId = accountId,
                  let url = fileURL(forAccount: accountId),
                  corruptAccountIds.contains(accountId),
                  latestCorruptBackupURL(accountId: accountId) != nil else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            do {
                try FileManager.default.removeItem(at: url)
                corruptAccountIds.remove(accountId)
                corruptBackupAccountIds.remove(accountId)
                memoryIndex.removeValue(forKey: accountId)
                persistedAccountIds.remove(accountId)
                DispatchQueue.main.async { completion(true) }
            } catch {
                DispatchQueue.main.async { completion(false) }
            }
        }
    }

    /// 读盘：无文件 → .missing；存在但读/解码失败 → .corrupt（登记备份）。
    /// 只在 ioQueue 内调用（localConversations 经 syncOnIO）；单测直调除外。
    static func loadAll(accountId: Int?) -> BearyDMStoreCore.LoadOutcome {
        guard let url = fileURL(forAccount: accountId) else { return .missing }
        guard FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url) else {
            noteCorruptStore(accountId: accountId, fileURL: url)
            return .corrupt
        }
        switch BearyDMStoreCore.decode(data) {
        case .loaded(let all):
            return .loaded(all)
        case .corrupt:
            noteCorruptStore(accountId: accountId, fileURL: url)
            return .corrupt
        case .missing:
            return .missing
        }
    }

    /// A2：本地缓存是否已损坏（纯检查，不备份、不改写）：文件存在却读不出/解不出。
    /// 供聊天页在呈现已拉到的消息前区分“新库（无文件）／读到了／暂时读不出”：
    /// 只有无文件才是新库、可直接创建；已损坏时不得调 saveMessages（空字典重建
    /// 会抹掉其他会话的本地历史），也不得从损坏的库重读（会把刚拉到的消息读丢）。
    /// 第十轮 V-Data：同步整文件读盘＋解码，只许在 ioQueue 内或测试里调；
    /// 主线程调用方一律走下面的异步版。
    static func isCorrupt(accountId: Int?) -> Bool {
        guard let url = fileURL(forAccount: accountId),
              FileManager.default.fileExists(atPath: url.path) else { return false }
        guard let data = try? Data(contentsOf: url),
              (decodeShared([String: StoredConversation].self, from: data)) != nil else { return true }
        return false
    }

    /// 异步版 isCorrupt：整文件读盘＋解码只在 ioQueue 上做，结果回主线程。
    /// 主线程的空态判断与回包落盘分支一律走它，不调同步版。
    /// 检出损坏时按 loadAll 同口径登记损坏态（原文件不动、另存一份 .bak），
    /// 这样 updateEmptyState 经 isStoreCorrupt 读到的是同一结论。
    static func isCorrupt(accountId: Int?, completion: @escaping (Bool) -> Void) {
        ioQueue.async {
            let corrupt = isCorrupt(accountId: accountId)
            if corrupt, let url = fileURL(forAccount: accountId) {
                noteCorruptStore(accountId: accountId, fileURL: url)
            }
            DispatchQueue.main.async { completion(corrupt) }
        }
    }

    /// 写盘：编码或写入失败返回 false（调用方不得把失败当成功）。
    @discardableResult
    static func saveAll(_ all: [String: StoredConversation], accountId: Int?) -> Bool {
        guard let url = fileURL(forAccount: accountId),
              let data = BearyDMStoreCore.encode(all) else { return false }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// 左滑删除会话：清掉该对方的全部本地消息（键即对方 id 字符串，与
    /// persistMessages 同口径）。只在服务端删成功后调；损坏时不写盘、
    /// 不动原文件（调用方不得把失败当成功，列表回滚与本地库一致）。
    /// 待发送消息不动（属聊天页发送流，删会话不静默丢未发出的消息）。
    static func removeConversation(accountId: Int?, peerId: Int, completion: ((Bool) -> Void)? = nil) {
        ioQueue.async {
            guard let accountId = accountId else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            let (base, corrupt) = cachedAll(accountId: accountId)
            guard !corrupt else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            var all = base
            all.removeValue(forKey: "\(peerId)")
            memoryIndex[accountId] = all
            let saved = saveAll(all, accountId: accountId)
            DispatchQueue.main.async { completion?(saved) }
        }
    }

    /// 该会话本地消息（按 id 升序；无 id/无 senderId 的脏行跳过）。
    /// 异步读盘：文件 I/O 走后台串行队列，结果回主线程。
    /// 第七轮 #4：整库取自内存索引，不再每次读盘解码。
    /// 损坏时回空数组（原文件已保留备份，见 isStoreCorrupt）。
    static func messages(accountId: Int?, peerId: Int, completion: @escaping ([BearyAPI.DMMessage]) -> Void) {
        guard let accountId = accountId else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        ioQueue.async {
            let result = dmMessages(from: cachedAll(accountId: accountId).all["\(peerId)"]?.messages ?? [])
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// StoredMessage → DMMessage（按 id 升序；无 id/无 senderId 的脏行跳过）。
    private static func dmMessages(from stored: [StoredMessage]) -> [BearyAPI.DMMessage] {
        stored.compactMap { m -> BearyAPI.DMMessage? in
            guard let id = m.id, let senderId = m.senderId else { return nil }
            return BearyAPI.DMMessage(id: id, senderId: senderId, body: m.body ?? "", createdAt: m.createdAt, clientMessageId: m.clientMessageId, read: m.read, replyTo: m.replyTo, replyFromMe: m.replyFromMe, replySenderName: m.replySenderName, replyBody: m.replyBody, imageKey: m.imageKey, imageW: m.imageW, imageH: m.imageH, imageUrl: m.imageUrl, thumbUrl: m.thumbUrl, audioKey: m.audioKey, audioUrl: m.audioUrl, audioDuration: m.audioDuration)
        }.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
    }

    /// 审计第 17 轮 #9：损坏检查＋合并＋写盘合一的单次存储操作。
    /// 调用方原来要先调异步版 isCorrupt（整文件读盘＋解码判损坏），再调
    /// saveMessages（又一次读改写）；两遍整文件读解码随账号库变大而变贵。
    /// 本方法在 ioQueue 上一次操作内完成：损坏判定走内存索引 cachedAll
    /// （已缓存时零读盘；未缓存时 loadAll 读一次——损坏不进索引，损坏路径
    /// 仍有一次读盘，但 isCorrupt 预检的第二遍整文件读解被省掉），再合并、
    /// 写盘。损坏语义不变：只回本次新消息、不写盘、不动原文件。
    enum PersistOutcome {
        case merged([BearyAPI.DMMessage], saved: Bool)
        case corrupt([BearyAPI.DMMessage])
    }

    static func persistMessages(accountId: Int?, peer: BearyAPI.FriendUser, messages: [BearyAPI.DMMessage], completion: ((PersistOutcome) -> Void)? = nil) {
        ioQueue.async {
            guard let accountId = accountId, let peerId = peer.id else {
                DispatchQueue.main.async { completion?(.merged([], saved: false)) }
                return
            }
            let (base, corrupt) = cachedAll(accountId: accountId)
            let fresh = dmMessages(from: messages.map {
                StoredMessage(id: $0.id, senderId: $0.senderId, body: $0.body, createdAt: $0.createdAt, clientMessageId: $0.clientMessageId, replyTo: $0.replyTo, replyFromMe: $0.replyFromMe, replySenderName: $0.replySenderName, replyBody: $0.replyBody, read: $0.read, imageKey: $0.imageKey, imageW: $0.imageW, imageH: $0.imageH, imageUrl: $0.imageUrl, thumbUrl: $0.thumbUrl, audioKey: $0.audioKey, audioDuration: $0.audioDuration, audioUrl: $0.audioUrl)
            })
            if corrupt {
                DispatchQueue.main.async { completion?(.corrupt(fresh)) }
                return
            }
            let mergedAll = BearyDMStoreCore.merge(base, peer: peer, messages: messages)
            memoryIndex[accountId] = mergedAll
            // 无变化短路（测量 #1817：60 秒轮询的空批／重复批 24/24 都整文件重写）：
            // 合并后与内存索引一致、且内存索引与磁盘一致时，跳过 encode＋saveAll
            // 整文件重写。saved 回 true——磁盘上已是同一份内容，不是写盘失败。
            // 有新消息、对方信息变了、或上次写盘失败过（persistedAccountIds 未
            // 记入），一律照常写盘。
            if mergedAll == base, persistedAccountIds.contains(accountId) {
                let merged = dmMessages(from: mergedAll["\(peerId)"]?.messages ?? [])
                DispatchQueue.main.async { completion?(.merged(merged, saved: true)) }
                return
            }
            let saved = saveAll(mergedAll, accountId: accountId)
            if saved { persistedAccountIds.insert(accountId) } else { persistedAccountIds.remove(accountId) }
            let merged = dmMessages(from: mergedAll["\(peerId)"]?.messages ?? [])
            DispatchQueue.main.async { completion?(.merged(merged, saved: saved)) }
        }
    }

    /// 按 id 去重并入本地（服务端回包与本地旧行同 id 时服务端为准），对方展示信息同步最新。
    /// 读改写在后台串行队列一次完成，直接回合并后的本会话消息，不再重读一次。
    /// 损坏时禁止覆盖：只回本次服务端新消息，不写盘、不动原文件。
    /// 第七轮 #4：整库取自内存索引（cachedAll），不再每次读盘解码；写回时同步更新索引。
    /// 审计第 17 轮 #9：本方法现为 persistMessages 的薄委托——损坏判定与
    /// 合并＋写盘合在同一次 ioQueue 操作里，不再另做一遍损坏预检；
    /// 回调口径不变（损坏时回本次新消息＋saved=false），旧调用方不用改。
    /// completion 为空时仍照常落盘（只不要回包结果的调用方可省回调）。
    /// completion 第二个参数为写盘成败：失败时合并结果仍是内存值（可展示），
    /// 但磁盘未落下，调用方须置失败态、不得按已保存展示。
    static func saveMessages(accountId: Int?, peer: BearyAPI.FriendUser, messages: [BearyAPI.DMMessage], completion: (([BearyAPI.DMMessage], Bool) -> Void)? = nil) {
        persistMessages(accountId: accountId, peer: peer, messages: messages) { outcome in
            switch outcome {
            case .merged(let merged, let saved):
                completion?(merged, saved)
            case .corrupt(let fresh):
                completion?(fresh, false)
            }
        }
    }


    /// 仅本地有消息的会话（供会话列表与服务端列表合并；无消息的空会话不算）。
    /// 损坏时按空库处理（原文件已保留备份，不拿坏数据拼会话）。
    /// 第七轮 #4：整库取自内存索引（cachedAll）。
    static func localConversations(accountId: Int?) -> [LocalConversation] {
        // 同步入口也走同一串行队列：与后台读改写互斥，读不到半新半旧的文件。
        guard let accountId = accountId else { return [] }
        let all = syncOnIO { cachedAll(accountId: accountId).all }
        return localConversations(from: all)
    }

    /// 仅本地有消息的会话（纯函数，无 IO；无消息的空会话不算）。
    private static func localConversations(from all: [String: StoredConversation]) -> [LocalConversation] {
        all.values.compactMap { conv -> LocalConversation? in
            guard let peerId = conv.peer.id, let last = conv.messages.last else { return nil }
            let peer = BearyAPI.FriendUser(id: peerId, displayName: conv.peer.displayName, handle: conv.peer.handle, avatarUrl: conv.peer.avatarUrl, createdAt: nil)
            // 私信发图：仅本地有的会话、末条是纯图片时末条文案给“图片”
            //（服务端会话列表同款口径，见 dm/send 的通知行与 conversations 末条）。
            let lastBody: String?
            if let body = last.body, !body.isEmpty {
                lastBody = body
            } else if last.imageKey != nil {
                lastBody = NSLocalizedString("dm.image.label", comment: "")
            } else if last.audioDuration != nil {
                lastBody = NSLocalizedString("dm.voice.label", comment: "")
            } else {
                lastBody = last.body
            }
            return LocalConversation(peer: peer, lastBody: lastBody, lastAt: last.createdAt)
        }
    }

    /// 会话列表合并：对方信息与未读数取服务端，仅本地有的对方追加，
    /// 统一按最后消息时间倒序。服务端未读数不由本地推断（本地行不置未读）。
    /// 同对方本地末条更新时以本地为准（见纯合并注释，本地优先口径）。
    /// 审计四轮增量 10：显示层过滤已拉黑的对方（本地记录不动，解除后下次合并即恢复）。
    /// 拉黑判断由调用方以闭包传入——BearyDMStore 不直接引用 SessionManager /
    /// BearyBlockedStore（测试 target 不编那两个文件，直接引用会让 test job 编译失败）；
    /// 调用方只在传入账号就是当前账号时才给闭包，旧号回调拿错拉黑表时不过滤、不误删。
    static func mergedConversations(server: [BearyAPI.DMConversation], accountId: Int?, isBlocked: ((Int) -> Bool)? = nil) -> [BearyAPI.DMConversation] {
        mergedConversations(server: server, local: localConversations(accountId: accountId), isBlocked: isBlocked)
    }

    /// 会话列表合并（异步）：本地部分取自内存索引，不读盘；结果回主线程。
    /// 待发（发送中／未确认／失败）也参与合并：刚发出去的消息立刻进会话行。
    /// 拉黑过滤与同步版同口径（isBlocked 由调用方传入）。
    static func mergedConversations(server: [BearyAPI.DMConversation], accountId: Int?, isBlocked: ((Int) -> Bool)? = nil, completion: @escaping ([BearyAPI.DMConversation]) -> Void) {
        guard let accountId = accountId else {
            DispatchQueue.main.async { completion(mergedConversations(server: server, local: [], isBlocked: isBlocked)) }
            return
        }
        ioQueue.async {
            let local = localConversations(from: cachedAll(accountId: accountId).all)
            var result = mergedConversations(server: server, local: local, isBlocked: isBlocked)
            // 待发是自己刚发出去、还没进主库的消息：比行里旧末条新时即覆盖
            // 该行末条＋时间。损坏时按空处理（原文件不动，见 loadPendingList），
            // 不阻塞合并。
            if case .loaded(let pendings) = loadPendingList(accountId: accountId) {
                result = applyPendingSends(pendings, to: result)
            }
            let merged = result
            DispatchQueue.main.async { completion(merged) }
        }
    }

    /// 纯合并（无 IO）：对方信息与未读数取服务端，仅本地有的对方追加，
    /// 统一按最后消息时间倒序。服务端未读数不由本地推断（本地行不置未读）。
    /// 本地优先（2026-11-30 Li 定）：同对方的本地末条比服务端末条新时
    /// （刚发出去、服务端列表还没刷到），以本地的末条文案＋时间覆盖行里
    /// 的旧值；服务端末条更新时下次合并即由服务端值纠正回来。
    private static func mergedConversations(server: [BearyAPI.DMConversation], local: [LocalConversation], isBlocked: ((Int) -> Bool)? = nil) -> [BearyAPI.DMConversation] {
        var byPeer: [Int: BearyAPI.DMConversation] = [:]
        for c in server { if let pid = c.peer?.id { byPeer[pid] = c } }
        for local in local {
            guard let pid = local.peer.id else { continue }
            if var existing = byPeer[pid] {
                if (local.lastAt ?? 0) > (existing.lastAt ?? 0) {
                    existing.lastBody = local.lastBody
                    existing.lastAt = local.lastAt
                    byPeer[pid] = existing
                }
            } else {
                byPeer[pid] = BearyAPI.DMConversation(peer: local.peer, lastBody: local.lastBody, lastAt: local.lastAt, unreadCount: nil)
            }
        }
        let visible = byPeer.values.filter { conv in
            guard let pid = conv.peer?.id, let isBlocked = isBlocked else { return true }
            return !isBlocked(pid)
        }
        return visible.sorted { ($0.lastAt ?? 0) > ($1.lastAt ?? 0) }
    }

    /// 待发覆盖（纯函数）：按对方分组取每方最新一条待发；比行里末条新时
    /// 覆盖末条文案＋时间（对方信息与未读数不动），覆盖后按末条时间重排。
    /// 无行可盖的待发不建行——对方信息不在待发文件里，没法凭空拼一行；
    /// 该对方的首条消息仍等服务端列表回包后出现。
    private static func applyPendingSends(_ pendings: [PendingSend], to conversations: [BearyAPI.DMConversation]) -> [BearyAPI.DMConversation] {
        var latestByPeer: [Int: PendingSend] = [:]
        for p in pendings {
            if let prev = latestByPeer[p.peerId], prev.createdAt >= p.createdAt { continue }
            latestByPeer[p.peerId] = p
        }
        guard !latestByPeer.isEmpty else { return conversations }
        let updated = conversations.map { conv -> BearyAPI.DMConversation in
            guard let pid = conv.peer?.id, let p = latestByPeer[pid], p.createdAt > (conv.lastAt ?? 0) else { return conv }
            var row = conv
            if !p.body.isEmpty {
                row.lastBody = p.body
            } else if p.imageKey != nil {
                row.lastBody = NSLocalizedString("dm.image.label", comment: "")
            } else if p.audioDuration != nil {
                row.lastBody = NSLocalizedString("dm.voice.label", comment: "")
            }
            row.lastAt = p.createdAt
            return row
        }
        return updated.sorted { ($0.lastAt ?? 0) > ($1.lastAt ?? 0) }
    }

    // MARK: - 待发送消息（审计四轮增量 12）

    /// 待发送消息：正文、临时 ID、发送状态、创建时间。
    /// 与主库独立文件（beary_dm_pending_<accountId>.json），主库损坏时不被锁住；
    /// 本文件有自己的同款损坏保护（审计第二轮 6）：损坏登记＋复制备份＋禁写，
    /// 见 noteCorruptPendingStore／loadPendingList／savePendingList。
    struct PendingSend: Codable {
        enum Status: String, Codable {
            case sending     // 已发出、等服务端确认
            case failed      // 确认未送达，可重发
            case unconfirmed // 结果未知（401/403/超时撤行，或重启后恢复），只看不自动重发
        }
        var localKey: String
        var peerId: Int
        var body: String
        var createdAt: Int
        var status: Status
        // 左滑回复（2026-11-26 Li 定）：被回复消息的 id 与引用展示字段。
        // 失败重发沿用同一 replyTo（否则引用会丢）；重启恢复的待发行凭此
        // 四字段照常显示引用。旧待发文件无此键，默认值 nil 解码不受影响。
        var replyTo: Int? = nil
        var replyFromMe: Bool? = nil
        var replySenderName: String? = nil
        var replyBody: String? = nil
        // 私信发图（2026-11-29）：已上传图片的 key 与宽高（上传完成才填；
        // 失败重发凭它不再重传；重启恢复的待发行凭 key 直链显图）。
        // 旧待发文件无此键，默认值 nil 解码不受影响。
        var imageKey: String? = nil
        var imageW: Int? = nil
        var imageH: Int? = nil
        // 私信语音（2026-12-02）：已上传音频的 key 与秒数（上传完成才填；
        // 失败重发凭它不再重传；重启恢复的待发行凭 key 直链播放）。
        // 旧待发文件无此键，默认值 nil 解码不受影响。
        var audioKey: String? = nil
        var audioDuration: Int? = nil
    }

    private static func pendingFileURL(forAccount accountId: Int?) -> URL? {
        guard let accountId = accountId,
              let base = baseDirectory() else { return nil }
        if !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: nil)
        }
        return base.appendingPathComponent("beary_dm_pending_\(accountId).json")
    }

    // MARK: - 待发图片字节落盘（私信发不出去修）

    /// 待发图片的字节文件（与待发记录同目录，按 localKey 命名；localKey
    /// 是 UUID，只含字母数字与连字符，可直接作文件名）。
    /// 以前图片字节只活在内存 pendingLocalImages 里：上传失败后退出会话
    /// 再进、或重启 App，图即消失、重发报“图已不在本地”。此处把压好的
    /// 原图（≤1600px JPEG）随待发一起落盘，恢复时凭它回显与重传；待发
    /// 被认领／删除时同 key 的字节文件一起清掉。
    private static func pendingImageFileURL(localKey: String) -> URL? {
        guard let base = baseDirectory() else { return nil }
        return base.appendingPathComponent("beary_dm_pending_image_\(localKey).jpg")
    }

    /// 待发图片字节写盘（ioQueue 异步、原子写；失败静默——本次发送仍凭
    /// 内存图走，恢复时无盘上字节即按旧口径跳过该行）。
    static func savePendingImageData(localKey: String, data: Data) {
        ioQueue.async {
            guard let url = pendingImageFileURL(localKey: localKey) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 待发图片字节同步读盘（首屏恢复／重发时用；文件小、只读一次）。
    /// 写盘在 ioQueue 上异步进行，原子写保证读到的不是写一半的数据。
    static func pendingImageData(localKey: String) -> Data? {
        guard let url = pendingImageFileURL(localKey: localKey),
              let data = try? Data(contentsOf: url) else { return nil }
        return data
    }

    /// 待发图片字节删盘（认领／删待发时同 key 一起清；无文件即无事可做）。
    static func removePendingImageData(localKey: String) {
        ioQueue.async {
            deletePendingImageFile(localKey: localKey)
        }
    }

    /// 待发图片字节删盘（同步版，只在 ioQueue 内调用）。
    private static func deletePendingImageFile(localKey: String) {
        guard let url = pendingImageFileURL(localKey: localKey) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    // MARK: - 待发语音字节落盘（与图片同口径）

    /// 待发语音的字节文件（与待发记录同目录，按 localKey 命名；localKey
    /// 是 UUID，只含字母数字与连字符，可直接作文件名）。录音一结束即落盘：
    /// 上传失败／退出重进／重启后凭盘上字节回显与重传。
    private static func pendingAudioFileURL(localKey: String) -> URL? {
        guard let base = baseDirectory() else { return nil }
        return base.appendingPathComponent("beary_dm_pending_audio_\(localKey).m4a")
    }

    /// 待发语音字节写盘（ioQueue 异步、原子写；失败静默——本次发送仍凭
    /// 内存音频走，恢复时无盘上字节即按旧口径跳过该行）。
    static func savePendingAudioData(localKey: String, data: Data) {
        ioQueue.async {
            guard let url = pendingAudioFileURL(localKey: localKey) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 待发语音字节同步读盘（首屏恢复／重发时用；文件小、只读一次）。
    static func pendingAudioData(localKey: String) -> Data? {
        guard let url = pendingAudioFileURL(localKey: localKey),
              let data = try? Data(contentsOf: url) else { return nil }
        return data
    }

    /// 待发语音字节删盘（认领／删待发时同 key 一起清；无文件即无事可做）。
    static func removePendingAudioData(localKey: String) {
        ioQueue.async {
            deletePendingAudioFile(localKey: localKey)
        }
    }

    /// 待发语音字节删盘（同步版，只在 ioQueue 内调用）。
    private static func deletePendingAudioFile(localKey: String) {
        guard let url = pendingAudioFileURL(localKey: localKey) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    /// 待发损坏登记（只在 ioQueue 内读写）：记下账号；原文件不动，复制一份 .bak。
    /// 同一轮损坏只备一份，免得每次读取都刷一个新备份。复制失败不记已备份
    /// （下次读重试），但损坏登记保留——写盘仍禁，防覆盖原文件。
    private static var corruptPendingAccountIds: Set<Int> = []
    private static var corruptPendingBackupAccountIds: Set<Int> = []

    private static func noteCorruptPendingStore(accountId: Int?, fileURL url: URL) {
        guard let accountId = accountId else { return }
        corruptPendingAccountIds.insert(accountId)
        guard !corruptPendingBackupAccountIds.contains(accountId) else { return }
        do {
            try FileManager.default.copyItem(at: url, to: BearyDMStoreCore.pendingCorruptBackupURL(for: url))
            corruptPendingBackupAccountIds.insert(accountId)
        } catch {
            // 备份失败：不记已备份，下次读重试；损坏登记已留，写盘继续禁。
        }
    }

    /// 待发文件读盘：缺文件 → .missing；损坏 → 原文件不动、复制一份 .bak、
    /// 登记损坏态、回 .corrupt（不阻塞主库）；成功 → .loaded。
    /// 只在 ioQueue 内调用。
    private static func loadPendingList(accountId: Int?) -> BearyDMStoreCore.PendingLoadOutcome {
        guard let url = pendingFileURL(forAccount: accountId),
              FileManager.default.fileExists(atPath: url.path) else { return .missing }
        guard let data = try? Data(contentsOf: url),
              let list = BearyDMStoreCore.decodePendings(data) else {
            noteCorruptPendingStore(accountId: accountId, fileURL: url)
            return .corrupt
        }
        return .loaded(list)
    }

    private static func savePendingList(_ list: [PendingSend], accountId: Int?) -> Bool {
        // 损坏态禁止覆盖：原文件（及 .bak）不动；损坏须由恢复／丢弃入口处理。
        if let accountId = accountId, corruptPendingAccountIds.contains(accountId) { return false }
        guard let url = pendingFileURL(forAccount: accountId),
              let data = BearyDMStoreCore.encodePendings(list) else { return false }
        let tmp = url.appendingPathExtension("tmp")
        do {
            try data.write(to: tmp, options: .atomic)
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// 会话内本机搜索（第二批体验检查第 12 项）：只读当前账号、当前会话的
    /// 本地库（已落盘消息＋待发），不联网；损坏的库回 []（不读坏数据）；
    /// accountId==nil 或关键词为空回 []。一次 ioQueue 操作内完成读盘＋过滤。
    static func searchMessages(accountId: Int?, peerId: Int, query: String, completion: @escaping ([BearyAPI.DMMessage]) -> Void) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let accountId = accountId, !trimmed.isEmpty else {
            DispatchQueue.main.async { completion([]) }
            return
        }
        ioQueue.async {
            let (all, corrupt) = cachedAll(accountId: accountId)
            guard !corrupt else {
                DispatchQueue.main.async { completion([]) }
                return
            }
            var candidates = dmMessages(from: all["\(peerId)"]?.messages ?? [])
            switch loadPendingList(accountId: accountId) {
            case .loaded(let pendings):
                for p in pendings where p.peerId == peerId {
                    candidates.append(BearyAPI.DMMessage(id: nil, senderId: accountId, fromMe: true, body: p.body, createdAt: p.createdAt, localKey: p.localKey, replyTo: p.replyTo, replyFromMe: p.replyFromMe, replySenderName: p.replySenderName, replyBody: p.replyBody, imageKey: p.imageKey, imageW: p.imageW, imageH: p.imageH, audioKey: p.audioKey, audioDuration: p.audioDuration))
                }
            case .missing, .corrupt:
                break
            }
            let results = BearyDMStoreCore.searchMessages(candidates, query: trimmed)
            DispatchQueue.main.async { completion(results) }
        }
    }

    /// 读某对方的待发（按创建时间升序）。
    static func loadPendings(accountId: Int?, peerId: Int, completion: @escaping ([PendingSend]) -> Void) {
        ioQueue.async {
            // 损坏时回空数组（原文件已复制备份，见 noteCorruptPendingStore）。
            let base: [PendingSend]
            switch loadPendingList(accountId: accountId) {
            case .loaded(let loaded): base = loaded
            case .missing, .corrupt: base = []
            }
            let list = base.filter { $0.peerId == peerId }.sorted { $0.createdAt < $1.createdAt }
            DispatchQueue.main.async { completion(list) }
        }
    }

    /// 新增或覆盖一条待发（同 localKey 覆盖）。
    /// 审计新一轮 #3：写盘成败经 completion 回主线程——调用方须确认落盘后
    /// 再清空输入框并发网请求；失败时不得按已落盘处理。默认空回调，旧调用
    /// （测试等）不用改。
    static func savePending(_ pending: PendingSend, accountId: Int?, completion: @escaping (Bool) -> Void = { _ in }) {
        ioQueue.async {
            // 损坏态不写盘：原文件与 .bak 不动，本次新待发不落盘（只走网络发送）。
            // 须回 completion(false)：调用方（#1202 起）在等落盘确认，不回会挂起、
            // 输入框不清、也不弹「暂时无法安全保存」。
            let base: [PendingSend]
            switch loadPendingList(accountId: accountId) {
            case .corrupt:
                DispatchQueue.main.async { completion(false) }
                return
            case .missing: base = []
            case .loaded(let loaded): base = loaded
            }
            let list = BearyDMStoreCore.upsertPending(base, pending)
            let saved = savePendingList(list, accountId: accountId)
            DispatchQueue.main.async { completion(saved) }
        }
    }

    /// 改一条待发的状态（不存在即忽略）。
    /// 审计第 18 轮 #12：写盘成败经 completion 回主线程（同 savePending 口径）——
    /// 调用方须确认落盘，失败时不得按已落盘处理。默认空回调，旧调用（测试等）不用改。
    /// 损坏／缺文件／无此行时回 false（未落盘）；改后写盘结果原样回传。
    static func updatePendingStatus(localKey: String, status: PendingSend.Status, accountId: Int?, completion: @escaping (Bool) -> Void = { _ in }) {
        ioQueue.async {
            // 损坏／缺文件时无行可改，直接返回，不写盘。
            guard case .loaded(var list) = loadPendingList(accountId: accountId) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            guard let idx = list.firstIndex(where: { $0.localKey == localKey }) else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            list[idx].status = status
            let saved = savePendingList(list, accountId: accountId)
            DispatchQueue.main.async { completion(saved) }
        }
    }

    /// 改一条待发的创建时间（重发时锚定本次发送时间，不存在即忽略）。
    /// 只改时间、不动状态：失败态仍由调用方经 updatePendingStatus 维护。
    static func updatePendingCreatedAt(localKey: String, createdAt: Int, accountId: Int?) {
        ioQueue.async {
            // 损坏／缺文件时无行可改，直接返回，不写盘。
            guard case .loaded(var list) = loadPendingList(accountId: accountId) else { return }
            guard let idx = list.firstIndex(where: { $0.localKey == localKey }) else { return }
            list[idx].createdAt = createdAt
            _ = savePendingList(list, accountId: accountId)
        }
    }

    /// 删一条待发（已送达认领/成功后调）。
    /// 审计第 18 轮 #12：写盘成败经 completion 回主线程（同 updatePendingStatus）。
    /// 无此行时视为已达成（行已不在）回 true；损坏时回 false、不动原文件。
    static func removePending(localKey: String, accountId: Int?, completion: @escaping (Bool) -> Void = { _ in }) {
        ioQueue.async {
            // 损坏时不动原文件（不删行、不写盘）。
            switch loadPendingList(accountId: accountId) {
            case .corrupt:
                DispatchQueue.main.async { completion(false) }
                return
            case .missing:
                // 无文件即无此行，目标态已达成。
                DispatchQueue.main.async { completion(true) }
                return
            case .loaded(let list):
                let kept = BearyDMStoreCore.removePending(list, localKey: localKey)
                guard kept.count != list.count else {
                    DispatchQueue.main.async { completion(true) }
                    return
                }
                // 认领／删除待发时同 key 的图片字节一起清（已落袋的行凭 key
                // 直链显图，不再需要本地字节）。
                deletePendingImageFile(localKey: localKey)
                // 私信语音同款：认领／删除时同 key 的语音字节一起清（已落袋
                // 的行凭 key 下载播放，不再需要本地字节）。
                deletePendingAudioFile(localKey: localKey)
                let saved = savePendingList(kept, accountId: accountId)
                DispatchQueue.main.async { completion(saved) }
            }
        }
    }
}

/// 纯存储核心（可测试单元）：只做 Data ↔ 会话字典的编解码与合并，
/// 不碰队列、不碰主线程、不碰系统目录——故障路径（损坏/写盘失败/切号）
/// 由 BearyDMStoreTests 直接覆盖，不必起 App。
enum BearyDMStoreCore {

    enum LoadOutcome {
        case missing
        case loaded([String: BearyDMStore.StoredConversation])
        case corrupt
    }

    /// 待发文件读盘结果（审计第二轮 6）：缺文件／成功／损坏严格区分，损坏绝不能当成空库。
    enum PendingLoadOutcome {
        case missing
        case loaded([BearyDMStore.PendingSend])
        case corrupt
    }

    /// 复用 coder（B-P1-4）：本 enum 是无队列的纯函数核，生产侧经 ioQueue 调、
    /// 单测直调——不 confin 单一队列，故共享实例以一把锁守住（锁只包住编解码
    /// 调用本身）；策略与原来一致：默认（不设 key 策略），落盘 JSON 仍为驼峰键。
    private static let coderLock = NSLock()
    private static let sharedEncoder = JSONEncoder()
    private static let sharedDecoder = JSONDecoder()

    private static func encodeShared<T: Encodable>(_ value: T) -> Data? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedEncoder.encode(value)
    }

    private static func decodeShared<T: Decodable>(_ type: T.Type, from data: Data) -> T? {
        coderLock.lock()
        defer { coderLock.unlock() }
        return try? sharedDecoder.decode(type, from: data)
    }

    /// nil → .missing；解码失败 → .corrupt；成功 → .loaded。
    static func decode(_ data: Data?) -> LoadOutcome {
        guard let data = data else { return .missing }
        guard let decoded = decodeShared([String: BearyDMStore.StoredConversation].self, from: data) else { return .corrupt }
        return .loaded(decoded)
    }

    static func encode(_ store: [String: BearyDMStore.StoredConversation]) -> Data? {
        encodeShared(store)
    }

    /// 按 id 去重并入：服务端回包与本地旧行同 id 时服务端为准，对方展示信息同步最新。
    static func merge(_ store: [String: BearyDMStore.StoredConversation], peer: BearyAPI.FriendUser, messages: [BearyAPI.DMMessage]) -> [String: BearyDMStore.StoredConversation] {
        guard let peerId = peer.id else { return store }
        var store = store
        var conv = store["\(peerId)"] ?? BearyDMStore.StoredConversation(
            peer: BearyDMStore.StoredPeer(id: peer.id, displayName: peer.displayName, handle: peer.handle, avatarUrl: peer.avatarUrl),
            messages: [])
        conv.peer = BearyDMStore.StoredPeer(id: peer.id, displayName: peer.displayName, handle: peer.handle, avatarUrl: peer.avatarUrl)
        var byId: [Int: BearyDMStore.StoredMessage] = [:]
        for m in conv.messages { if let id = m.id { byId[id] = m } }
        for m in messages {
            guard let id = m.id, let senderId = m.senderId else { continue }
            byId[id] = BearyDMStore.StoredMessage(id: id, senderId: senderId, body: m.body ?? "", createdAt: m.createdAt, clientMessageId: m.clientMessageId, replyTo: m.replyTo, replyFromMe: m.replyFromMe, replySenderName: m.replySenderName, replyBody: m.replyBody, read: m.read, imageKey: m.imageKey, imageW: m.imageW, imageH: m.imageH, imageUrl: m.imageUrl, thumbUrl: m.thumbUrl, audioKey: m.audioKey, audioDuration: m.audioDuration, audioUrl: m.audioUrl)
        }
        conv.messages = byId.values.sorted { ($0.id ?? 0) < ($1.id ?? 0) }
        store["\(peerId)"] = conv
        return store
    }

    /// 损坏备份名：原文件不动，另存时间戳 .bak（与草稿 v3 同款后缀）。
    static func corruptBackupURL(for fileURL: URL) -> URL {
        fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970)).bak")
    }

    // MARK: - 待发编解码（审计四轮增量 12，纯函数）

    /// 待发编解码：nil/坏 JSON → nil（调用方复制备份、登记损坏态，不阻塞主库）。
    static func decodePendings(_ data: Data?) -> [BearyDMStore.PendingSend]? {
        guard let data = data else { return nil }
        return decodeShared([BearyDMStore.PendingSend].self, from: data)
    }

    static func encodePendings(_ list: [BearyDMStore.PendingSend]) -> Data? {
        encodeShared(list)
    }

    static func upsertPending(_ list: [BearyDMStore.PendingSend], _ pending: BearyDMStore.PendingSend) -> [BearyDMStore.PendingSend] {
        var list = list
        if let idx = list.firstIndex(where: { $0.localKey == pending.localKey }) {
            list[idx] = pending
        } else {
            list.append(pending)
        }
        return list
    }

    static func removePending(_ list: [BearyDMStore.PendingSend], localKey: String) -> [BearyDMStore.PendingSend] {
        list.filter { $0.localKey != localKey }
    }

    /// 待发损坏备份名：秒级时间戳＋UUID，同秒内多次损坏也不撞名（草稿 #1133 同款）。
    static func pendingCorruptBackupURL(for fileURL: URL) -> URL {
        fileURL.appendingPathExtension("corrupt-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString).bak")
    }

    // MARK: - 会话内本机搜索（第二批体验检查第 12 项）

    /// 本机聊天记录搜索（纯函数）：只按正文子串匹配（大小写不敏感；中文按原串
    /// 子串匹配），空关键词/纯空白回 []；无正文的行不进结果；按 createdAt 倒序、
    /// id 倒序（新的在前）。待发行（无 id）同样可搜，按 createdAt 排。
    static func searchMessages(_ messages: [BearyAPI.DMMessage], query: String) -> [BearyAPI.DMMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        return messages.filter { message in
            guard let body = message.body, !body.isEmpty else { return false }
            return body.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }.sorted {
            if ($0.createdAt ?? 0) != ($1.createdAt ?? 0) { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return ($0.id ?? 0) > ($1.id ?? 0)
        }
    }

    /// 关键词附近的片段：命中处前留 20 字、后留 40 字，截断处加 "…"；
    /// 短正文直接返回全文，不加省略号；关键词不在正文里时返回全文。
    static func searchSnippet(body: String, query: String) -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let range = body.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) else { return body }
        let before = body[body.startIndex..<range.lowerBound]
        let after = body[range.upperBound..<body.endIndex]
        let lead = before.count > 20 ? "…" + String(before.suffix(20)) : String(before)
        let tail = after.count > 40 ? String(after.prefix(40)) + "…" : String(after)
        return lead + body[range] + tail
    }
}
