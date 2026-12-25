import Foundation

// ===== 日记本同步 v1（2026-12-07，sync-additions item 2/5）=====
// 只同步本定义（名/封面主题/顺序）与 entry→本映射；日记本身不动。
// 本删除走墓碑（deleted=1）：服务端删本时一并把该本的映射写墓碑，其他设备
// 拉到后日记回未分类，日记本身不删；upsert 会清掉墓碑（复活）。
// 合并 last-write-wins 按 updatedAt（毫秒），同毫秒按 BearySyncTieBreak
// 内容键字典序定胜负（墓碑 tie 仍胜活记录，与草稿同步同口径）。
//
// 触发与 BearyEntrySync 同口径：登录后 kick、回前台 kick、本地本改动后 kick
// （3 秒防抖合批）；退出登录复位。失败静默，下次 kick 重试，不弹 toast。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

// MARK: - 线路类型

/// 服务端 beary_diary_books 行（GET /beary/api/books 回包 books 元素；updatedAt 为毫秒）。
/// coverImageKey / coverColorHex 为自定义封面（图片 R2 key／纯色 #RRGGBB），
/// coverFont 为封面字体 id；老服务端回包缺失即 nil（Decodable 可选字段
/// 缺省），合并时 nil 不清本地已选字体（见 applySyncedBooks）。
struct BearyBookSyncRecord: Codable, Equatable {
    var bookId: String
    var name: String
    var coverTheme: String
    var coverImageKey: String? = nil
    var coverColorHex: String? = nil
    var coverFont: String? = nil
    /// 自定义封面图内容哈希（sha256，四路传输按哈希搬字节；
    /// 老记录缺失即 nil）。与 coverImageKey 并存：key 是休眠
    /// 服务器路的 R2 指针，hash 是四路的内容寻址真相。
    var coverHash: String? = nil
    var sortOrder: Int
    var updatedAt: Int64
    var deleted: Int
}

/// POST /beary/api/images/upload 回包（只取 key；url/thumb_url 不用）。
private struct BookCoverUploadResponse: Decodable {
    var key: String?
    var url: String?
    var thumbUrl: String?
    enum CodingKeys: String, CodingKey { case key, url, thumbUrl = "thumb_url" }
}

/// 服务端 beary_book_assignments 行（GET /beary/api/books 回包 assignments 元素；
/// bookId 为 null 或缺失表示解绑墓碑，updatedAt 为毫秒）。
struct BearyBookAssignmentRecord: Codable, Equatable {
    var entryId: String
    var bookId: String?
    var updatedAt: Int64
    var deleted: Int
}

/// 日记本全集交换集（四路 transport 共用）：本记录（含删本
/// 墓碑）+ 归属记录（含解绑墓碑）+ 封面字节（按 coverHash
/// 索引；WebDAV 存 media/<hash>、iCloud 挂 CKAsset 时不进
/// 文件/记录本体，LAN 内联随集走，512px JPEG 体量小）。
struct BearyBookSyncSet: Codable, Equatable {
    var books: [BearyBookSyncRecord] = []
    var assignments: [BearyBookAssignmentRecord] = []
    var coverDataByHash: [String: Data] = [:]
}

/// GET /beary/api/books 回包（hasMore 只针对 assignments 翻页；books 不翻页、上限 200 行）。
struct BearyBookSyncListResponse: Decodable {
    var books: [BearyBookSyncRecord]?
    var assignments: [BearyBookAssignmentRecord]?
    var hasMore: Bool?
}

/// POST /beary/api/books 与 POST /beary/api/books/assign 回包
/// （applied=false = 服务端已有更新版本，本次忽略）。
struct BearyBookSyncOkResponse: Decodable {
    var ok: Bool?
    var applied: Bool?
}

/// 一条映射改动（bookId 为 nil = 解绑；updatedAt 为该映射最后改动毫秒，
/// 远端合并且落盘后按它记本地水位，保证 last-write-wins 收敛）。
struct BearyBookAssignmentChange: Equatable {
    var entryId: String
    var bookId: String?
    var updatedAt: Int64
}

// MARK: - 合并结果

struct BearyBookSyncMergeOutcome {
    var bookUpserts: [BearyDiaryBook] = []
    var deletedBookIds: [String] = []
    /// 本地赢过远端记录的本：服务端仍是旧版，须在本轮推上去收敛。
    var forcePushBookIds: Set<String> = []
    var assignmentChanges: [BearyBookAssignmentChange] = []
    /// 本地赢过远端记录的映射：服务端仍是旧版，须在本轮推上去收敛。
    var forcePushAssignmentIds: Set<String> = []
}

// MARK: - 同步引擎

final class BearyBookSync {
    static let shared = BearyBookSync()
    private init() {}

    /// GET 单页映射行数（与服务端 limit 上限一致；books 不翻页）。
    static let pageLimit = 100
    /// 本地改动后合批防抖（秒）：连续改本只在停笔后跑一轮。
    static let changeDebounceSeconds: TimeInterval = 3

    private let queue = DispatchQueue(label: "beary.bookSync")
    private var syncingAccountId: Int?
    private var syncedAccountIdThisLaunch: Int?
    private var needsKick = false
    /// 在途时到来的手动 force 意图：随 needsKick 一并保存，
    /// 收尾重 kick 时仍绕过仅 WiFi 门，不丢手动立即同步。
    private var needsForceKick = false
    private var pendingChangeWorkItem: DispatchWorkItem?
    /// 组合态汇报的轮次号（只在自家队列上递增）：收尾凭它对账。
    private var runCounter = 0
    private var currentRunId = 0

    /// 同步水位（只在同步串行队列上读写，不另加锁）。
    private struct SyncState: Codable {
        var lastPullMs: Int64 = 0
        var lastPushMs: Int64 = 0
        /// 待删本：bookId → 删本毫秒（本地删本即记，下轮先推墓碑再拉取）。
        var pendingDeletes: [String: Int64] = [:]
    }

    private static func stateFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("beary_book_sync_\(accountId).json")
    }

    private func loadState(accountId: Int) -> SyncState {
        // 损坏守卫（专家审计 20 主要9）：状态文件在却解不出与
        // 真没有严格区分——此前回空状态，pendingDeletes 墓碑
        // 丢失且下一次 saveState 整表覆盖坏文件。损坏先隔离、
        // last-good 自愈；双坏回空，原文件已隔离保留。
        guard let url = BearyBookSync.stateFileURL(accountId: accountId),
              FileManager.default.fileExists(atPath: url.path) else {
            return SyncState()
        }
        if let data = try? Data(contentsOf: url),
           let state = try? BearyJSON.decoder.decode(SyncState.self, from: data) {
            return state
        }
        BearyAuxStoreGuard.quarantineFile(at: url)
        if BearyAuxStoreGuard.restoreLastGood(for: url, validate: {
            (try? BearyJSON.decoder.decode(SyncState.self, from: $0)) != nil
        }), let data = try? Data(contentsOf: url),
           let state = try? BearyJSON.decoder.decode(SyncState.self, from: data) {
            return state
        }
        return SyncState()
    }

    private func saveState(_ state: SyncState, accountId: Int) {
        guard let url = BearyBookSync.stateFileURL(accountId: accountId),
              // D23 高版本只读先判，免得把高版本当损坏隔离；再走
              // 损坏守卫：现有文件损坏时隔离并中止覆盖（20 主要9）。
              // 对象信封只并入 schemaVersion 键，SyncState 解码照常。
              BearyStoreSchema.mayWrite(to: url),
              BearyAuxStoreGuard.mayOverwriteFile(at: url, validate: {
                  (try? BearyJSON.decoder.decode(SyncState.self, from: $0)) != nil
              }),
              let data = BearyStoreSchema.encodeObject(state, encoder: BearyJSON.encoder) else { return }
        try? data.writeAtomically(to: url)
        BearyAuxStoreGuard.saveLastGood(data, for: url)
    }

    // MARK: - 纯函数：时间换算 / 编解码 / 合并（可单测）

    /// 本 updatedAt（秒）转线路毫秒；老文件 updatedAt 为 0 时退回 createdAt。
    static func updatedAtMs(of book: BearyDiaryBook) -> Int64 {
        let seconds = book.updatedAt > 0 ? book.updatedAt : book.createdAt
        return seconds.clampedMsFromSeconds
    }

    /// 服务端本记录 → 本地本（createdAt 线上没有，取 updatedAt 充数，只作排序决胜）。
    static func book(from record: BearyBookSyncRecord) -> BearyDiaryBook {
        var book = BearyDiaryBook(
            id: record.bookId,
            name: record.name,
            coverTheme: record.coverTheme,
            createdAt: TimeInterval(record.updatedAt) / 1000)
        book.customCoverImageKey = record.coverImageKey
        book.customCoverColorHex = record.coverColorHex
        book.coverFont = record.coverFont
        book.updatedAt = TimeInterval(record.updatedAt) / 1000
        book.sortOrder = record.sortOrder
        return book
    }

    /// 自定义封面图上传（POST /beary/api/images/upload，复用日记图上传契约）：
    /// 512px JPEG 走 base64 dataUrl；成功回 R2 key，失败（未登录／断网／服务端拒）
    /// 回 nil——调用方按本地封面处理，不拦保存、不弹错（下轮同步自愈重传）。
    static func uploadCoverImageData(_ data: Data, completion: @escaping (String?) -> Void) {
        // 路线门（本地化批3 A）：非 Beary 云路线封面只存本地，
        // 不上传 R2；回 nil 与断网同口径，调用方按本地封面处理。
        guard let userId = SessionManager.shared.currentUser?.id,
              BearySyncRouter.allowsBearyServerSync(accountId: userId) else { completion(nil); return }
        let dataUrl = "data:image/jpeg;base64," + data.base64EncodedString()
        let body: [String: Any] = ["dataUrl": dataUrl, "w": 512, "h": 512]
        BearyAPI.shared.request("/beary/api/images/upload", method: "POST", jsonBody: body) { (result: Result<BookCoverUploadResponse, APIError>) in
            switch result {
            case .success(let resp): completion(resp.key)
            case .failure: completion(nil)
            }
        }
    }

    /// 本记录内容键（tie-break 用）。coverHash 不入键：本地本只有
    /// 封面文件名、哈希要读字节才有，纯合并拿不到——只差封面哈希
    /// 的同毫秒两版内容键相同、不动（封面字节另有并集路）。
    /// sortOrder 不入键：本地存值与全集快照下标语义不一，混比会
    /// 让同一版在两台设备键不同、互换翻转；只差排序的同毫秒两版
    /// 不动（与旧口径同）。
    static func tieKey(of record: BearyBookSyncRecord) -> [String] {
        [record.name, record.coverTheme, record.coverImageKey ?? "",
         record.coverColorHex ?? "", record.coverFont ?? ""]
    }

    /// 本地本内容键：字段与记录版一一对应。
    static func tieKey(of book: BearyDiaryBook) -> [String] {
        [book.name, book.coverTheme, book.customCoverImageKey ?? "",
         book.customCoverColorHex ?? "", book.coverFont ?? ""]
    }

    /// 远端本 + 远端映射与本地 state 合并（last-write-wins 按 updatedAt 毫秒；
    /// 同毫秒内容键字典序大者胜：远端胜覆盖、本地胜 forcePush）。
    /// 指派只合并且到合并且后本地在位的本上——
    /// 本还没到的指派先跳过（本在同一回包里，下轮拉取会补上；本已删的指派
    /// 服务端删本时已写墓碑，不会以活指派回来）。
    static func merge(
        books: [BearyBookSyncRecord],
        assignments: [BearyBookAssignmentRecord],
        localState: BearyDiaryBookStore.State
    ) -> BearyBookSyncMergeOutcome {
        var outcome = BearyBookSyncMergeOutcome()
        var localById: [String: BearyDiaryBook] = [:]
        for book in localState.books {
            localById[book.id] = book
        }
        for record in books {
            let local = localById[record.bookId]
            if record.deleted != 0 {
                if let local = local {
                    if updatedAtMs(of: local) > record.updatedAt {
                        outcome.forcePushBookIds.insert(record.bookId)
                    } else {
                        outcome.deletedBookIds.append(record.bookId)
                    }
                }
                continue
            }
            if let local = local {
                let localMs = updatedAtMs(of: local)
                if BearySyncTieBreak.candidateWins(
                    candidateStamp: record.updatedAt, candidateKey: tieKey(of: record),
                    existingStamp: localMs, existingKey: tieKey(of: local)) {
                    outcome.bookUpserts.append(book(from: record))
                } else if BearySyncTieBreak.candidateWins(
                    candidateStamp: localMs, candidateKey: tieKey(of: local),
                    existingStamp: record.updatedAt, existingKey: tieKey(of: record)) {
                    outcome.forcePushBookIds.insert(record.bookId)
                }
            } else {
                outcome.bookUpserts.append(book(from: record))
            }
        }
        // 合并且后本地在位的本 id 集（删本已除、新增已算），指派以它为准。
        var mergedBookIds = Set(localState.books.map { $0.id })
        for bookId in outcome.deletedBookIds {
            mergedBookIds.remove(bookId)
        }
        for book in outcome.bookUpserts {
            mergedBookIds.insert(book.id)
        }
        for record in assignments {
            let localTs = localState.assignmentUpdatedAt[record.entryId] ?? 0
            let localBookId = localState.assignments[record.entryId]
            if record.deleted != 0 {
                if localBookId != nil {
                    if localTs > record.updatedAt {
                        outcome.forcePushAssignmentIds.insert(record.entryId)
                    } else {
                        outcome.assignmentChanges.append(BearyBookAssignmentChange(entryId: record.entryId, bookId: nil, updatedAt: record.updatedAt))
                    }
                }
                continue
            }
            guard let remoteBookId = record.bookId, mergedBookIds.contains(remoteBookId) else { continue }
            // 指派内容键即 bookId：同毫秒归属不同时 bookId 字典序
            // 大者胜，本地胜 forcePush、远端胜应用（四路统一）。
            if BearySyncTieBreak.candidateWins(
                candidateStamp: localTs, candidateKey: [localBookId ?? ""],
                existingStamp: record.updatedAt, existingKey: [remoteBookId]) {
                outcome.forcePushAssignmentIds.insert(record.entryId)
            } else if BearySyncTieBreak.candidateWins(
                candidateStamp: record.updatedAt, candidateKey: [remoteBookId],
                existingStamp: localTs, existingKey: [localBookId ?? ""]) {
                outcome.assignmentChanges.append(BearyBookAssignmentChange(entryId: record.entryId, bookId: remoteBookId, updatedAt: record.updatedAt))
            }
        }
        return outcome
    }

    /// 全集交换合并（transport 腿用）：本与归属各自 per-id LWW
    /// 按 updatedAt 毫秒，同毫秒墓碑胜、活记录同毫秒内容键字典
    /// 序大者胜（不看本地／远端位置）；封面字节取并集、只留合并后活本引用
    /// 的哈希。墓碑不清理（防长期离线设备复活已删本/归属）。
    static func mergedSet(local: BearyBookSyncSet, remote: BearyBookSyncSet) -> BearyBookSyncSet {
        var booksById: [String: BearyBookSyncRecord] = [:]
        for record in remote.books { booksById[record.bookId] = record }
        for record in local.books {
            guard let existing = booksById[record.bookId] else {
                booksById[record.bookId] = record
                continue
            }
            if BearySyncTieBreak.candidateWins(
                candidateStamp: record.updatedAt, candidateKey: tieKey(of: record),
                candidateDeleted: record.deleted != 0,
                existingStamp: existing.updatedAt, existingKey: tieKey(of: existing),
                existingDeleted: existing.deleted != 0) {
                booksById[record.bookId] = record
            }
        }
        var assignmentsById: [String: BearyBookAssignmentRecord] = [:]
        for record in remote.assignments { assignmentsById[record.entryId] = record }
        for record in local.assignments {
            guard let existing = assignmentsById[record.entryId] else {
                assignmentsById[record.entryId] = record
                continue
            }
            if BearySyncTieBreak.candidateWins(
                candidateStamp: record.updatedAt, candidateKey: [record.bookId ?? ""],
                candidateDeleted: record.deleted != 0,
                existingStamp: existing.updatedAt, existingKey: [existing.bookId ?? ""],
                existingDeleted: existing.deleted != 0) {
                assignmentsById[record.entryId] = record
            }
        }
        let books = booksById.values.sorted { $0.bookId < $1.bookId }
        let referenced = Set(books.filter { $0.deleted == 0 }.compactMap { $0.coverHash })
        var coverData: [String: Data] = [:]
        for (hash, data) in remote.coverDataByHash where referenced.contains(hash) {
            coverData[hash] = data
        }
        for (hash, data) in local.coverDataByHash where referenced.contains(hash) {
            coverData[hash] = data
        }
        return BearyBookSyncSet(
            books: books,
            assignments: assignmentsById.values.sorted { $0.entryId < $1.entryId },
            coverDataByHash: coverData)
    }

    /// 本地全集快照：全部本（sortOrder 取列表下标，封面文件算
    /// 哈希带字节）+ 待删墓碑 + 归属（只留本机篇的归属不出境，
    /// 与旧推映射口径一致；解绑墓碑照带）。
    func localSnapshot(accountId: Int) -> BearyBookSyncSet {
        let localState = BearyDiaryBookStore.loadState(accountId: accountId)
        let state = loadState(accountId: accountId)
        var coverData: [String: Data] = [:]
        var books: [BearyBookSyncRecord] = localState.books.enumerated().map { offset, book in
            var coverHash: String? = nil
            if let fileName = book.customCoverImageFileName,
               let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName),
               !data.isEmpty {
                coverHash = BearyCrypto.sha256Hex(data)
                coverData[coverHash ?? ""] = data
            }
            return BearyBookSyncRecord(
                bookId: book.id, name: book.name, coverTheme: book.coverTheme,
                coverImageKey: book.customCoverImageKey,
                coverColorHex: book.customCoverColorHex, coverFont: book.coverFont,
                coverHash: coverHash, sortOrder: offset,
                updatedAt: Self.updatedAtMs(of: book), deleted: 0)
        }
        let tombstoneIds = Set(state.pendingDeletes.keys)
        books.removeAll { tombstoneIds.contains($0.bookId) }
        for (bookId, ms) in state.pendingDeletes {
            books.append(BearyBookSyncRecord(
                bookId: bookId, name: "", coverTheme: "", sortOrder: 0,
                updatedAt: ms, deleted: 1))
        }
        let deviceOnlyIds = Entry.deviceOnlyIds(
            in: BearyDiaryBookStore.localEntries(accountId: accountId))
        let assignments: [BearyBookAssignmentRecord] = localState.assignmentUpdatedAt
            .filter { !deviceOnlyIds.contains($0.key) }
            .map { entryId, ms in
                let bookId = localState.assignments[entryId]
                return BearyBookAssignmentRecord(
                    entryId: entryId, bookId: bookId, updatedAt: ms,
                    deleted: bookId == nil ? 1 : 0)
            }
        return BearyBookSyncSet(books: books, assignments: assignments, coverDataByHash: coverData)
    }

    /// LAN peer 日记本交换：同队列串行合并落盘，回合并集。
    func serveExchange(remote: BearyBookSyncSet, accountId: Int) -> BearyBookSyncSet? {
        queue.sync {
            // D24：交换前钳未来时间戳，水位不被推到未来。
            let merged = BearyClockClamp.bookSet(Self.mergedSet(
                local: localSnapshot(accountId: accountId),
                remote: BearyClockClamp.bookSet(remote)))
            guard applyExchangeResult(merged, accountId: accountId) else { return nil }
            return merged
        }
    }

    /// 交换结果落盘：经现行 merge() 合并本与归属；封面字节验
    /// 哈希后落 cover 目录并补 fileName（applySyncedBooks 可能
    /// 因 key 变化清掉旧文件指针，字节落盘在其后）；清已被
    /// 合并集确认的待删，水位推到集内最大毫秒。
    @discardableResult
    func applyExchangeResult(_ set: BearyBookSyncSet, accountId: Int) -> Bool {
        // D24：落盘前钳未来时间戳（合并算法不动）。
        let set = BearyClockClamp.bookSet(set)
        let localState = BearyDiaryBookStore.loadState(accountId: accountId)
        let outcome = Self.merge(books: set.books, assignments: set.assignments, localState: localState)
        guard BearyDiaryBookStore.applySyncedBooks(
            bookUpserts: outcome.bookUpserts,
            deletedBookIds: outcome.deletedBookIds,
            assignmentChanges: outcome.assignmentChanges,
            forAccount: accountId) else {
            return false
        }
        let liveBookIds = Set(BearyDiaryBookStore.loadBooks(accountId: accountId).map { $0.id })
        for record in set.books where record.deleted == 0 && liveBookIds.contains(record.bookId) {
            guard let hash = record.coverHash,
                  let data = set.coverDataByHash[hash],
                  BearyCrypto.sha256Hex(data) == hash,
                  let fileName = BearyDiaryBookStore.saveCoverImage(
                    accountId: accountId, bookId: record.bookId, data: data) else { continue }
            _ = BearyDiaryBookStore.setCoverImageFileName(
                accountId: accountId, bookId: record.bookId, fileName: fileName)
        }
        var state = loadState(accountId: accountId)
        let mergedIds = Set(set.books.map { $0.bookId })
        state.pendingDeletes = state.pendingDeletes.filter { !mergedIds.contains($0.key) }
        let maxMs = (set.books.map { $0.updatedAt } + set.assignments.map { $0.updatedAt }).max() ?? 0
        state.lastPullMs = max(state.lastPullMs, maxMs)
        state.lastPushMs = max(state.lastPushMs, maxMs)
        saveState(state, accountId: accountId)
        return true
    }

    // MARK: - 触发

    func kickForCurrentUser() {
        guard let uid = SessionManager.shared.currentUser?.id else { return }
        kickIfNeeded(userId: uid)
    }

    /// force 为手动立即同步（绕过本启动已同步去重与仅 WiFi 门）；
    /// road 为整轮入口已定死的路，传入时不再选第二次。
    func kickIfNeeded(userId: Int, force: Bool = false,
                      road resolvedRoad: (kind: BearySyncTransportKind, transport: BearySyncTransport?)? = nil,
                      bypassLaunchDedupe: Bool = false,
                      onWifiBlocked: (() -> Void)? = nil) {
        // 同步分片（2026-12-19）：日记本/归属/封面接四路
        // transport——选路与正文同一口径，非本地路跑交换腿；
        // 仅本机不跑，绝不绕路直连 Beary 服务器。
        // 仅 WiFi：自动轮次不跑（手动 force 不拦），与日记腿同口径。
        if !force, BearySyncPreferences.autoSyncBlockedByWifiOnly() {
            onWifiBlocked?()
            return
        }
        let road = resolvedRoad ?? BearyEntrySync.shared.resolveRoad(accountId: userId)
        guard road.transport != nil || BearySyncRouter.allowsBearyServerSync(kind: road.kind) else {
            // 本轮不跑（本地路）：清组合态里该腿的旧失败登记，
            // 不把没跑的轮次留成失败；在途轮次的登记不动，
            // 等它自己收尾汇报。
            queue.async { [weak self] in
                guard let self = self, self.syncingAccountId != userId else { return }
                BearyEntrySync.shared.reportLegCleared(.books, accountId: userId)
            }
            return
        }
        let identity = road.transport.map { BearyTransportCommitIdentity(accountId: userId, transport: $0) }
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.syncingAccountId == userId {
                self.needsKick = true
                if force { self.needsForceKick = true }
                return
            }
            if self.syncedAccountIdThisLaunch == userId && !self.needsKick && !force && !bypassLaunchDedupe {
                return
            }
            self.syncingAccountId = userId
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.needsForceKick = false
            self.runCounter += 1
            self.currentRunId = self.runCounter
            let runId = self.currentRunId
            BearyEntrySync.shared.reportLegStarted(.books, accountId: userId, runId: runId, roadKind: road.kind)
            // 路在 kick 时已定死，队列上不再选第二次。
            if let transport = road.transport {
                self.runTransport(accountId: userId, runId: runId, transport: transport, identity: identity)
            } else if BearySyncRouter.allowsBearyServerSync(kind: road.kind) {
                self.run(accountId: userId, runId: runId)
            } else {
                self.finishRun(accountId: userId, runId: runId, synced: false, abandoned: true)
            }
        }
    }

    /// 本地本有改动（建/改名/指派/解绑）：防抖后跑一轮；已在跑时只记 needsKick，跑完再跑。
    func noteLocalChange(accountId: Int?) {
        guard let accountId = accountId else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.needsKick = true
            self.pendingChangeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.kickIfNeeded(userId: accountId)
            }
            self.pendingChangeWorkItem = item
            self.queue.asyncAfter(deadline: .now() + BearyBookSync.changeDebounceSeconds, execute: item)
        }
    }

    /// 本地删了一本：记入待删队（落盘，带删本毫秒），下轮先推墓碑再拉取。
    func noteLocalDelete(bookId: String, accountId: Int?) {
        guard let accountId = accountId else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            var state = self.loadState(accountId: accountId)
            if state.pendingDeletes[bookId] == nil {
                state.pendingDeletes[bookId] = Int64((Date().timeIntervalSince1970 * 1000).rounded())
                self.saveState(state, accountId: accountId)
            }
        }
        kickIfNeeded(userId: accountId)
    }

    func noteLoggedOut() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.syncingAccountId = nil
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.pendingChangeWorkItem?.cancel()
            self.pendingChangeWorkItem = nil
        }
    }

    // MARK: - 一轮同步：先推墓碑 → 拉取合并 → 推本 → 推映射（本先行，服务端指派验本存在）

    /// transport 交换一轮：本地全集交 transport 合并存回，
    /// 合并集落盘；失败静默，下次 kick 重试。
    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport,
                              identity: BearyTransportCommitIdentity?) {
        guard let identity, identity.isCurrent(transport: transport) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        let local = localSnapshot(accountId: accountId)
        guard identity.isCurrent(transport: transport) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        transport.syncBooks(local) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(let merged):
                    let applied = identity.commit(transport: transport) {
                        self.applyExchangeResult(merged, accountId: accountId)
                    }
                    self.finishRun(accountId: accountId, runId: runId, synced: applied)
                case .failure:
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                }
            }
        }
    }

    private func run(accountId: Int, runId: Int) {
        drainPendingDeletes(accountId: accountId) { [weak self] in
            guard let self = self else { return }
            self.pull(accountId: accountId) { [weak self] outcome in
                guard let self = self else { return }
                self.pushBooks(accountId: accountId, forcePushIds: outcome?.forcePushBookIds ?? []) { [weak self] booksPushed in
                    guard let self = self else { return }
                    guard booksPushed else {
                        self.queue.async { self.finishRun(accountId: accountId, runId: runId, synced: false) }
                        return
                    }
                    self.pushAssignments(accountId: accountId, forcePushIds: outcome?.forcePushAssignmentIds ?? []) { [weak self] assignmentsPushed in
                        guard let self = self else { return }
                        self.queue.async {
                            self.finishRun(accountId: accountId, runId: runId, synced: outcome != nil && assignmentsPushed)
                        }
                    }
                }
            }
        }
    }

    /// abandoned 指本轮没跑成（路落本地）：清组合态登记，
    /// 不记失败。其余收尾把成败汇报组合态——日记本失败显示失败。
    private func finishRun(accountId: Int, runId: Int, synced: Bool, abandoned: Bool = false) {
        // 看门狗已放弃本轮（或新轮已开跑）：迟到收尾不碰新轮
        // 在途标志、不覆盖看门狗落的失败终态（数据已照常落盘）。
        guard currentRunId == runId, syncingAccountId == accountId else { return }
        syncingAccountId = nil
        if synced {
            syncedAccountIdThisLaunch = accountId
        }
        if needsKick {
            // 紧接着再跑一轮：不先报收尾免得状态闪一下终态，
            // 新轮次的开始汇报会接管登记；新轮次若落本地，
            // kickIfNeeded 的清登记会收口。
            // 待跑轮次被仅 WiFi 拦下时把本轮成败报出去，
            // 不让组合态一直停在同步中。
            let finishedRunId = runId
            let pendingForce = needsForceKick
            needsForceKick = false
            needsKick = false
            kickIfNeeded(userId: accountId, force: pendingForce, bypassLaunchDedupe: true, onWifiBlocked: {
                if abandoned {
                    BearyEntrySync.shared.reportLegCleared(.books, accountId: accountId, runId: finishedRunId)
                } else {
                    BearyEntrySync.shared.reportLegFinished(.books, accountId: accountId, runId: finishedRunId, succeeded: synced)
                }
            })
            return
        }
        if abandoned {
            BearyEntrySync.shared.reportLegCleared(.books, accountId: accountId, runId: runId)
        } else {
            BearyEntrySync.shared.reportLegFinished(.books, accountId: accountId, runId: runId, succeeded: synced)
        }
    }

    /// 看门狗放弃卡死的一轮（组合态侧调用）：清在途标志，
    /// 下一次 kick 能重新开跑；迟到回包照常落盘，收尾汇报
    /// 凭 runId 对不上新登记、不会改回状态。
    func abandonStuckRun(runId: Int) {
        queue.async { [weak self] in
            guard let self = self, self.currentRunId == runId else { return }
            let stuckAccountId = self.syncingAccountId
            self.syncingAccountId = nil
            self.currentRunId = 0
            if self.needsKick, let stuckAccountId = stuckAccountId {
                self.needsKick = false
                let pendingForce = self.needsForceKick
                self.needsForceKick = false
                self.kickIfNeeded(userId: stuckAccountId, force: pendingForce)
            }
        }
    }

    private func drainPendingDeletes(accountId: Int, completion: @escaping () -> Void) {
        let state = loadState(accountId: accountId)
        drainPendingDeleteList(Array(state.pendingDeletes.keys), index: 0, accountId: accountId, completion: completion)
    }

    private func drainPendingDeleteList(_ ids: [String], index: Int, accountId: Int, completion: @escaping () -> Void) {
        guard index < ids.count else {
            completion()
            return
        }
        let bookId = ids[index]
        BearyAPI.shared.deleteBook(bookId: bookId) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                switch result {
                case .success:
                    var state = self.loadState(accountId: accountId)
                    state.pendingDeletes.removeValue(forKey: bookId)
                    self.saveState(state, accountId: accountId)
                case .failure:
                    break
                }
                self.drainPendingDeleteList(ids, index: index + 1, accountId: accountId, completion: completion)
            }
        }
    }

    private func pull(accountId: Int, completion: @escaping (BearyBookSyncMergeOutcome?) -> Void) {
        let state = loadState(accountId: accountId)
        pullPage(accountId: accountId, since: state.lastPullMs, sinceId: nil, collectedBooks: [], collectedAssignments: [], completion: completion)
    }

    private func pullPage(
        accountId: Int,
        since: Int64,
        sinceId: String?,
        collectedBooks: [BearyBookSyncRecord],
        collectedAssignments: [BearyBookAssignmentRecord],
        completion: @escaping (BearyBookSyncMergeOutcome?) -> Void
    ) {
        BearyAPI.shared.fetchBooks(since: since, sinceId: sinceId, limit: BearyBookSync.pageLimit) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                completion(nil)
            case .success(let list):
                let batchBooks = list.books ?? []
                let batchAssignments = list.assignments ?? []
                let allBooks = collectedBooks + batchBooks
                let allAssignments = collectedAssignments + batchAssignments
                if list.hasMore == true, let last = batchAssignments.last {
                    self.pullPage(accountId: accountId, since: last.updatedAt, sinceId: last.entryId, collectedBooks: allBooks, collectedAssignments: allAssignments, completion: completion)
                } else {
                    self.queue.async {
                        completion(self.applyPulledRecords(allBooks, assignments: allAssignments, accountId: accountId))
                    }
                }
            }
        }
    }

    /// 拉取结果落盘：本合并且 + 映射合并且一次写盘；成功才推水位。
    /// 本地库写盘失败时返回 nil（整轮记不成功，下次 kick 重试）。
    private func applyPulledRecords(_ books: [BearyBookSyncRecord], assignments: [BearyBookAssignmentRecord], accountId: Int) -> BearyBookSyncMergeOutcome? {
        // D24：落盘前钳未来时间戳，水位不被推到未来。
        let books = books.map { BearyClockClamp.bookRecord($0) }
        let assignments = assignments.map {
            BearyClockClamp.assignmentRecord($0)
        }
        let localState = BearyDiaryBookStore.loadState(accountId: accountId)
        let outcome = BearyBookSync.merge(books: books, assignments: assignments, localState: localState)
        let applied = BearyDiaryBookStore.applySyncedBooks(
            bookUpserts: outcome.bookUpserts,
            deletedBookIds: outcome.deletedBookIds,
            assignmentChanges: outcome.assignmentChanges,
            forAccount: accountId)
        guard applied else { return nil }
        var state = loadState(accountId: accountId)
        let maxMs = (books.map { $0.updatedAt } + assignments.map { $0.updatedAt }).max() ?? state.lastPullMs
        if maxMs > state.lastPullMs {
            state.lastPullMs = maxMs
            saveState(state, accountId: accountId)
        }
        return outcome
    }

    private func pushBooks(accountId: Int, forcePushIds: Set<String>, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let localState = BearyDiaryBookStore.loadState(accountId: accountId)
            let state = self.loadState(accountId: accountId)
            // 顺序取本在完整本地列表里的下标（不是脏列表里的下标），推上服务端。
            let dirty = localState.books.enumerated().compactMap { (offset, book) -> BearyDiaryBook? in
                // 脏 = 时间戳比水位新／强制推／本地有封面图文件但无 R2 key
                // （离线保存或旧客户端封面：推本时先上传拿 key 再推）。
                let needsCoverUpload = book.customCoverImageFileName != nil && book.customCoverImageKey == nil
                guard BearyBookSync.updatedAtMs(of: book) > state.lastPushMs || forcePushIds.contains(book.id) || needsCoverUpload else { return nil }
                var ordered = book
                ordered.sortOrder = offset
                return ordered
            }
            self.pushBookList(dirty, index: 0, accountId: accountId, pushedMaxMs: state.lastPushMs, completion: completion)
        }
    }

    private func pushBookList(_ books: [BearyDiaryBook], index: Int, accountId: Int, pushedMaxMs: Int64, completion: @escaping (Bool) -> Void) {
        guard index < books.count else {
            queue.async { [weak self] in
                guard let self = self else { return }
                var state = self.loadState(accountId: accountId)
                if pushedMaxMs > state.lastPushMs {
                    state.lastPushMs = pushedMaxMs
                    self.saveState(state, accountId: accountId)
                }
            }
            completion(true)
            return
        }
        let book = books[index]
        // 自愈：本地有封面图文件但无 R2 key（离线保存／旧客户端封面）时，
        // 先上传拿 key、落盘（改名即刷新 updatedAt、记一笔，key 随即能传播），
        // 再推本；上传失败不拦推本，下轮再试。
        if book.customCoverImageFileName != nil, book.customCoverImageKey == nil,
           let fileName = book.customCoverImageFileName,
           let data = BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: fileName) {
            BearyBookSync.uploadCoverImageData(data) { [weak self] key in
                guard let self = self else { return }
                var bookToPush = book
                if let key = key,
                   BearyDiaryBookStore.renameBook(accountId: accountId, bookId: book.id, name: book.name, coverTheme: book.coverTheme, customCoverImageFileName: fileName, customCoverImageKey: key, customCoverColorHex: book.customCoverColorHex, coverFont: book.coverFont),
                   var refreshed = BearyDiaryBookStore.loadBooks(accountId: accountId).first(where: { $0.id == book.id }) {
                    // 重读会带回库里的旧 sortOrder；推本的顺序以脏列表下标为准，补回去。
                    refreshed.sortOrder = book.sortOrder
                    bookToPush = refreshed
                }
                self.upsertBookAndContinue(bookToPush, books: books, index: index, accountId: accountId, pushedMaxMs: pushedMaxMs, completion: completion)
            }
            return
        }
        upsertBookAndContinue(book, books: books, index: index, accountId: accountId, pushedMaxMs: pushedMaxMs, completion: completion)
    }

    /// 推一本并继续下一本（upsert 用书上最新的 key/color；失败整轮记不成功）。
    private func upsertBookAndContinue(_ book: BearyDiaryBook, books: [BearyDiaryBook], index: Int, accountId: Int, pushedMaxMs: Int64, completion: @escaping (Bool) -> Void) {
        let ms = BearyBookSync.updatedAtMs(of: book)
        BearyAPI.shared.upsertBook(bookId: book.id, name: book.name, coverTheme: book.coverTheme, coverImageKey: book.customCoverImageKey, coverColorHex: book.customCoverColorHex, coverFont: book.coverFont, sortOrder: book.sortOrder, updatedAtMs: ms) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.pushBookList(books, index: index + 1, accountId: accountId, pushedMaxMs: max(pushedMaxMs, ms), completion: completion)
            case .failure:
                completion(false)
            }
        }
    }

    private func pushAssignments(accountId: Int, forcePushIds: Set<String>, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let localState = BearyDiaryBookStore.loadState(accountId: accountId)
            let state = self.loadState(accountId: accountId)
            var dirtyIds = localState.assignmentUpdatedAt.keys.filter { entryId in
                (localState.assignmentUpdatedAt[entryId] ?? 0) > state.lastPushMs || forcePushIds.contains(entryId)
            }
            // 只留在这台手机的篇，指派记录（entryId＋bookId）也不出境：
            // 篇本身不去服务端，归属痕迹同样不去。关掉只留本机时隐私页
            // 同值重记指派时间戳（水位可能已越过旧时间戳），恢复后照常推。
            if !dirtyIds.isEmpty {
                let deviceOnlyIds = Entry.deviceOnlyIds(
                    in: BearyDiaryBookStore.localEntries(accountId: accountId))
                if !deviceOnlyIds.isEmpty {
                    dirtyIds.removeAll { deviceOnlyIds.contains($0) }
                }
            }
            self.pushAssignmentList(dirtyIds.sorted(), index: 0, accountId: accountId, pushedMaxMs: state.lastPushMs, completion: completion)
        }
    }

    private func pushAssignmentList(_ entryIds: [String], index: Int, accountId: Int, pushedMaxMs: Int64, completion: @escaping (Bool) -> Void) {
        guard index < entryIds.count else {
            queue.async { [weak self] in
                guard let self = self else { return }
                var state = self.loadState(accountId: accountId)
                if pushedMaxMs > state.lastPushMs {
                    state.lastPushMs = pushedMaxMs
                    self.saveState(state, accountId: accountId)
                }
            }
            completion(true)
            return
        }
        let entryId = entryIds[index]
        let localState = BearyDiaryBookStore.loadState(accountId: accountId)
        guard let ms = localState.assignmentUpdatedAt[entryId] else {
            // 映射时间戳丢了（理论上不应发生）：跳过本条，继续推其余条。
            pushAssignmentList(entryIds, index: index + 1, accountId: accountId, pushedMaxMs: pushedMaxMs, completion: completion)
            return
        }
        let bookId = localState.assignments[entryId]
        BearyAPI.shared.assignBook(entryId: entryId, bookId: bookId, updatedAtMs: ms) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.pushAssignmentList(entryIds, index: index + 1, accountId: accountId, pushedMaxMs: max(pushedMaxMs, ms), completion: completion)
            case .failure:
                completion(false)
            }
        }
    }
}
