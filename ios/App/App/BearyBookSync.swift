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
    var paperStyleValue: Int? = nil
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
    /// Only a modern transport's observed durable remote tombstone may
    /// acknowledge a pending local deletion. Merged/local echoes leave nil.
    var confirmedDeleteStamps: [String: Int64]? = nil
    var confirmedLiveStamps: [String: Int64]? = nil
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
    private var manualLANRunId: Int?
    private var deferredOrdinaryKick: (() -> Void)?
    private struct Owner: Equatable {
        let accountId: Int
        let sessionGeneration: Int
        let authEpoch: Int
        let purgeGeneration: Int
        let clearEpoch: Int
        let admittedAtCapture: Bool

        static func capture(_ accountId: Int) -> Self {
            Self(accountId: accountId, sessionGeneration: SessionManager.shared.currentSessionGeneration,
                 authEpoch: BearyAPI.shared.authEpoch,
                 purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                 clearEpoch: BearyCloudKitCheckpointStore.currentClearEpoch,
                 admittedAtCapture: !BearyLocalClearDurableState.hasUnresolved)
        }

        var isCurrent: Bool {
            let account = SessionManager.shared.currentUser?.id
                ?? (SessionManager.shared.isConfirmedLocalGuest ? SessionManager.localAccountId : nil)
            return admittedAtCapture && account == accountId
                && !BearyLocalClearDurableState.hasUnresolved
                && SessionManager.shared.currentSessionGeneration == sessionGeneration
                && BearyAPI.shared.authEpoch == authEpoch
                && BearyEntrySync.shared.purgeGeneration(forAccountId: accountId) == purgeGeneration
                && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
        }
    }
    private var lastUnconfirmedOwner: Owner?
    private var lastUnconfirmedDeletes: [String: Int64] = [:]
    private var lastUnconfirmedTime: Date?

    /// 同步水位（只在同步串行队列上读写，不另加锁）。
    private struct SyncState: Codable, Equatable {
        var lastPullMs: Int64 = 0
        var lastPushMs: Int64 = 0
        /// Local requests still requiring real per-version remote evidence.
        var pendingDeletes: [String: Int64] = [:]
        /// Retained tombstones relay to later peers even after a true ACK.
        /// Optional for old files; pending v1 values are included on read.
        var retainedDeletes: [String: Int64]? = nil
        // Dormant unversioned DELETE may be attempted once for a stamp; its
        // ambiguous Void response never settles the retained request.
        var legacyAttemptedDeletes: [String: Int64]? = nil

        var allDeletes: [String: Int64] {
            BearyBookSync.mergeDeletionStamps(retainedDeletes ?? [:], pendingDeletes)
        }
        var valid: Bool {
            pendingDeletes.allSatisfy { !$0.key.isEmpty && $0.value > 0 }
                && (retainedDeletes ?? [:]).allSatisfy { !$0.key.isEmpty && $0.value > 0 }
                && (legacyAttemptedDeletes ?? [:]).allSatisfy { !$0.key.isEmpty && $0.value > 0 }
        }
    }

    static func mergeDeletionStamps(_ first: [String: Int64], _ second: [String: Int64]) -> [String: Int64] {
        first.merging(second, uniquingKeysWith: max)
    }

    static func deletionSet(_ stamps: [String: Int64]) -> BearyBookSyncSet {
        BearyBookSyncSet(books: stamps.map { id, ms in
            BearyBookSyncRecord(bookId: id, name: "", coverTheme: "", sortOrder: 0, updatedAt: ms, deleted: 1)
        })
    }

    static func sentDeletionStamps(pending: [String: Int64], exported: BearyBookSyncSet) -> [String: Int64] {
        let records = Dictionary(grouping: exported.books, by: \.bookId)
        return pending.filter { id, stamp in
            records[id]?.count == 1 && records[id]?.first?.deleted == 1
                && records[id]?.first?.updatedAt == stamp
        }
    }

    private static func knownPaper(_ value: Int?) -> Int? {
        value.flatMap { BearyBookPaperStyle(rawValue: $0)?.rawValue }
    }

    static func persistedLiveMatches(_ book: BearyDiaryBook, record: BearyBookSyncRecord) -> Bool {
        var expected = record
        // Old/unextended transports cannot furnish proof of this optional
        // value, but still prove their original book fields.
        expected.paperStyleValue = knownPaper(record.paperStyleValue) ?? knownPaper(book.paperStyleValue)
        return record.deleted == 0 && book.id == record.bookId
            && updatedAtMs(of: book) == record.updatedAt && tieKey(of: book) == tieKey(of: expected)
    }

    /// A truly newer live winner can supersede a pending deletion, but a
    /// merged local live echo is not remote evidence. Keep the tombstone
    /// for relay even after a newer remote live version is proven.
    static func supersededDeletionIds(current: [String: Int64], pendingAtStart: [String: Int64],
                                      returned: BearyBookSyncSet, live: [BearyDiaryBook]) -> Set<String> {
        let remote = Dictionary(grouping: returned.books, by: \.bookId)
        let persisted = Dictionary(grouping: live, by: \.id)
        return Set(current.compactMap { id, stamp -> String? in
            guard pendingAtStart[id] == stamp, let confirmed = returned.confirmedLiveStamps?[id],
                  confirmed > stamp, let records = remote[id], records.count == 1,
                  records[0].deleted == 0, records[0].updatedAt == confirmed,
                  let books = persisted[id], books.count == 1,
                  persistedLiveMatches(books[0], record: records[0]) else { return nil }
            return id
        })
    }

    /// A current pending stamp is settled only against the exact outgoing
    /// operation, a distinct real remote proof, and a verified local absence.
    static func settledDeletionIds(current: [String: Int64], sent: [String: Int64],
                                   returned: BearyBookSyncSet, absent: Set<String>) -> Set<String> {
        let grouped = Dictionary(grouping: returned.books, by: \.bookId)
        return Set(current.compactMap { id, stamp -> String? in
            guard sent[id] == stamp, absent.contains(id),
                  let confirmed = returned.confirmedDeleteStamps?[id], confirmed >= stamp,
                  let records = grouped[id], records.count == 1,
                  records[0].deleted == 1, records[0].updatedAt == confirmed else { return nil }
            return id
        })
    }

    private static func stateFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("beary_book_sync_\(accountId).json")
    }

    // Publication must not infer deletion from a missing catalog row, a
    // recovery copy or an in-flight noteLocalDelete. Never sync onto our
    // queue from the book commit lock.
    static func durableDeletion(accountId: Int, bookId: String) -> Data? {
        guard !bookId.isEmpty, let url = stateFileURL(accountId: accountId),
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let names = try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path),
              !names.contains(where: { $0.hasPrefix(url.lastPathComponent + ".corrupt-") ||
                  $0.hasPrefix(url.lastPathComponent + ".lastgood.corrupt-") }),
              let bytes = try? Data(contentsOf: url),
              !BearyStoreSchema.isNewerThanSupported(bytes),
              let state = try? BearyJSON.decoder.decode(SyncState.self, from: bytes),
              state.valid, state.allDeletes[bookId] != nil else { return nil }
        return bytes
    }

    private func loadState(accountId: Int) -> SyncState? {
        guard let url = BearyBookSync.stateFileURL(accountId: accountId) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard !BearyStoreSchema.isNewerThanSupported(data),
                  let state = try? BearyJSON.decoder.decode(SyncState.self, from: data),
                  state.valid else { return nil }
            return state
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // No primary plus recovery evidence is not an empty deletion ledger.
            return BearyAuxStoreGuard.completeExportFile(SyncState.self, at: url, empty: SyncState())
        } catch { return nil }
    }

    @discardableResult
    private func saveState(_ state: SyncState, accountId: Int) -> Bool {
        guard let url = BearyBookSync.stateFileURL(accountId: accountId),
              let current = loadState(accountId: accountId), state.valid,
              BearyStoreSchema.mayWrite(to: url) else { return false }
        var next = state
        // A watermark update or stale legacy callback must not discard the
        // last tombstone, even if it intentionally settled a pending request.
        next.retainedDeletes = Self.mergeDeletionStamps(current.allDeletes, state.allDeletes)
        guard let data = BearyStoreSchema.encodeObject(next, encoder: BearyJSON.encoder) else { return false }
        do {
            try data.writeAtomically(to: url)
            let stored = try Data(contentsOf: url)
            guard try BearyJSON.decoder.decode(SyncState.self, from: stored) == next else { return false }
        } catch { return false }
        BearyAuxStoreGuard.saveLastGood(data, for: url)
        return true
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
        book.paperStyleValue = knownPaper(record.paperStyleValue)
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
         record.coverColorHex ?? "", record.coverFont ?? "", knownPaper(record.paperStyleValue).map(String.init) ?? ""]
    }

    /// 本地本内容键：字段与记录版一一对应。
    static func tieKey(of book: BearyDiaryBook) -> [String] {
        [book.name, book.coverTheme, book.customCoverImageKey ?? "",
         book.customCoverColorHex ?? "", book.coverFont ?? "", knownPaper(book.paperStyleValue).map(String.init) ?? ""]
    }

    /// 远端本 + 远端映射与本地 state 合并（last-write-wins 按 updatedAt 毫秒；
    /// 同毫秒内容键字典序大者胜：远端胜覆盖、本地胜 forcePush）。
    /// 指派只合并且到合并且后本地在位的本上——
    /// 本还没到的指派先跳过（本在同一回包里，下轮拉取会补上；本已删的指派
    /// 服务端删本时已写墓碑，不会以活指派回来）。
    static func merge(
        books: [BearyBookSyncRecord],
        assignments: [BearyBookAssignmentRecord],
        localState: BearyDiaryBookStore.State,
        retainDAVUnassignments: Set<String> = []
    ) -> BearyBookSyncMergeOutcome {
        var outcome = BearyBookSyncMergeOutcome()
        var localById: [String: BearyDiaryBook] = [:]
        for book in localState.books {
            localById[book.id] = book
        }
        for incoming in books {
            var record = incoming
            let local = localById[record.bookId]
            record.paperStyleValue = record.deleted == 0
                ? (knownPaper(incoming.paperStyleValue) ?? knownPaper(local?.paperStyleValue)) : nil
            if record.deleted != 0 {
                if let local = local {
                    if updatedAtMs(of: local) > record.updatedAt {
                        outcome.forcePushBookIds.insert(record.bookId)
                    } else {
                        outcome.deletedBookIds.append(record.bookId)
                    }
                } else if record.deleted == 1,
                          (record.bookId == BearyDiaryBookStore.defaultLifeBookId ||
                           record.bookId == BearyDiaryBookStore.defaultWorkBookId) {
                    // A valid default-book tombstone must reach the store even
                    // when the book was never seeded on this device. The store uses
                    // this existing deletion outcome to persist defaultsSeeded.
                    outcome.deletedBookIds.append(record.bookId)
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
                } else if retainDAVUnassignments.contains(record.entryId),
                          record.deleted == 1, record.bookId == nil, record.updatedAt > 0 {
                    // DAV installs a complete authenticated generation. An
                    // already-absent assignment still needs the deletion stamp
                    // so future peers cannot resurrect an older relationship.
                    if localTs < record.updatedAt {
                        outcome.assignmentChanges.append(BearyBookAssignmentChange(entryId: record.entryId, bookId: nil, updatedAt: record.updatedAt))
                    } else if localTs > record.updatedAt {
                        outcome.forcePushAssignmentIds.insert(record.entryId)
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

    struct CoverApplication {
        let record: BearyBookSyncRecord
        let bytes: Data
        let isRepair: Bool
    }

    /// The metadata LWW result, not the remotes' ID alone, controls cover
    /// application. Equal metadata with a different hash is unresolved;
    /// it cannot overwrite a valid local cover. Only an explicitly named
    /// content-addressed pointer may be repaired at the same version.
    static func coverApplications(set: BearyBookSyncSet, outcome: BearyBookSyncMergeOutcome,
                                  baseline: BearyDiaryBookStore.State,
                                  readCover: (String) -> Data?) -> [CoverApplication]? {
        let localById = Dictionary(grouping: baseline.books, by: \.id)
        let winners = Dictionary(grouping: outcome.bookUpserts, by: \.id)
        var applications: [CoverApplication] = []
        for record in set.books where record.deleted == 0 {
            guard let hash = record.coverHash else { continue }
            if outcome.deletedBookIds.contains(record.bookId) { continue }
            guard (localById[record.bookId]?.count ?? 0) <= 1 else { return nil }
            let current = localById[record.bookId]?.first
            let remoteWins = winners[record.bookId]?.count == 1
                && winners[record.bookId]?.first == book(from: record)
            // The loser is never even admitted to byte staging.
            if !remoteWins && outcome.forcePushBookIds.contains(record.bookId) { continue }
            let localData = current?.customCoverImageFileName.flatMap(readCover)
            if !remoteWins {
                guard let current, persistedLiveMatches(current, record: record) else { continue }
                if let localData, !localData.isEmpty, BearyCrypto.sha256Hex(localData) == hash { continue }
                guard current.customCoverImageFileName == BearyDiaryBookStore.versionedCoverFileName(bookId: record.bookId, hash: hash)
                else { return nil }
            }
            if let localData, !localData.isEmpty, BearyCrypto.sha256Hex(localData) == hash {
                applications.append(CoverApplication(record: record, bytes: localData, isRepair: !remoteWins))
            } else {
                guard let bytes = set.coverDataByHash[hash], !bytes.isEmpty,
                      BearyCrypto.sha256Hex(bytes) == hash else { return nil }
                applications.append(CoverApplication(record: record, bytes: bytes, isRepair: !remoteWins))
            }
        }
        return applications
    }

    /// 全集交换合并（transport 腿用）：本与归属各自 per-id LWW
    /// 按 updatedAt 毫秒，同毫秒墓碑胜、活记录同毫秒内容键字典
    /// 序大者胜（不看本地／远端位置）；封面字节取并集、只留合并后活本引用
    /// 的哈希。墓碑不清理（防长期离线设备复活已删本/归属）。
    static func mergedSet(local: BearyBookSyncSet, remote: BearyBookSyncSet) -> BearyBookSyncSet {
        var booksById: [String: BearyBookSyncRecord] = [:]
        for incoming in remote.books {
            var record = incoming
            record.paperStyleValue = record.deleted == 0 ? knownPaper(record.paperStyleValue) : nil
            booksById[record.bookId] = record
        }
        for incoming in local.books {
            var record = incoming
            record.paperStyleValue = record.deleted == 0 ? knownPaper(record.paperStyleValue) : nil
            guard var existing = booksById[record.bookId] else {
                booksById[record.bookId] = record
                continue
            }
            // Only live records can supplement an omitted optional field;
            // never attach paper metadata to a tombstone.
            if record.deleted == 0 && existing.deleted == 0 {
                let localPaper = record.paperStyleValue, remotePaper = existing.paperStyleValue
                record.paperStyleValue = localPaper ?? remotePaper
                existing.paperStyleValue = remotePaper ?? localPaper
                booksById[record.bookId] = existing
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
    func localSnapshot(accountId: Int) -> BearyBookSyncSet? {
        guard let localState = BearyDiaryBookStore.completeExportState(accountId: accountId),
              let state = loadState(accountId: accountId) else { return nil }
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
                paperStyleValue: Self.knownPaper(book.paperStyleValue), coverHash: coverHash, sortOrder: offset,
                updatedAt: Self.updatedAtMs(of: book), deleted: 0)
        }
        // Equal-time deletion wins; a genuinely newer live book stays live
        // under the existing LWW policy. The old proof remains retained.
        books = Self.mergedSet(local: Self.deletionSet(state.allDeletes),
                               remote: BearyBookSyncSet(books: books)).books
        // 排除集走共享口径（活篇＋回收站＋purge 集）；算不出
        // fail-closed 整份快照不发，不拿猜测的过滤结果外泄。
        guard let proof = BearyEntrySync.diaryAdmission(
            accountId: accountId) else { return nil }
        let assignments: [BearyBookAssignmentRecord] = localState.assignmentUpdatedAt
            .filter { proof.permits(.assignment, $0.key) }
            .map { entryId, ms in
                let bookId = localState.assignments[entryId]
                return BearyBookAssignmentRecord(
                    entryId: entryId, bookId: bookId, updatedAt: ms,
                    deleted: bookId == nil ? 1 : 0)
            }
        let referenced = Set(books.compactMap(\.coverHash))
        return BearyBookSyncSet(books: books, assignments: assignments,
                                coverDataByHash: coverData.filter { referenced.contains($0.key) })
    }

    /// A LAN peer response proves only this peer's actual durable local
    /// tombstones. Never reflect an incoming caller-provided proof.
    func serveExchange(remote: BearyBookSyncSet, accountId: Int) -> BearyBookSyncSet? {
        let owner = Owner.capture(accountId)
        let authority = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        return queue.sync {
            guard owner.isCurrent, authority.isCurrentLANPeer(), Self.validBookRecords(remote.books),
                  let local = localSnapshot(accountId: accountId) else { return nil }
            let clampedRemote = BearyClockClamp.bookSet(remote)
            let merged = BearyClockClamp.bookSet(Self.mergedSet(local: local, remote: clampedRemote))
            let observedDeletes = Dictionary(uniqueKeysWithValues: clampedRemote.books.filter { $0.deleted == 1 }.map { ($0.bookId, $0.updatedAt) })
            guard applyExchangeResult(merged, accountId: accountId, owner: owner, sentPending: [:],
                                      pendingAtStart: [:], observedDeletes: observedDeletes),
                  owner.isCurrent, authority.isCurrentLANPeer(),
                  let state = loadState(accountId: accountId),
                  let actual = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return nil }
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId) else { return nil }
            var response = merged
            response.assignments.removeAll { !proof.permits(.assignment, $0.entryId) }
            let live = Set(actual.books.map(\.id))
            response.confirmedDeleteStamps = Dictionary(uniqueKeysWithValues: merged.books.compactMap { record -> (String, Int64)? in
                guard record.deleted == 1, !live.contains(record.bookId),
                      state.allDeletes[record.bookId] == record.updatedAt else { return nil }
                return (record.bookId, record.updatedAt)
            })
            let persisted = Dictionary(grouping: actual.books, by: \.id)
            response.confirmedLiveStamps = Dictionary(uniqueKeysWithValues: merged.books.compactMap { record -> (String, Int64)? in
                guard record.deleted == 0, let rows = persisted[record.bookId], rows.count == 1,
                      Self.persistedLiveMatches(rows[0], record: record) else { return nil }
                return (record.bookId, record.updatedAt)
            })
            return response
        }
    }

    private static func validBookRecords(_ books: [BearyBookSyncRecord]) -> Bool {
        Set(books.map(\.bookId)).count == books.count
            && books.allSatisfy { !$0.bookId.isEmpty && $0.updatedAt > 0 && (0...1).contains($0.deleted) }
    }

    /// Apply the current retained deletion fence again at commit time, not
    /// just the snapshot sent earlier. Remote deletion proof is persisted
    /// before local live rows are removed; never lose the only relay copy.
    @discardableResult
    private func applyExchangeResult(_ returned: BearyBookSyncSet, accountId: Int,
                                     owner: Owner, sentPending: [String: Int64],
                                     pendingAtStart: [String: Int64],
                                     observedDeletes: [String: Int64] = [:],
                                     retainDAVUnassignments: Set<String> = [],
                                     davAdmissionCurrent: () -> Bool = { true }) -> Bool {
        guard owner.isCurrent && davAdmissionCurrent(), Self.validBookRecords(returned.books),
              let admission = BearyDiaryBookStore.editorAdmission(),
              var state = loadState(accountId: accountId),
              let localState = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return false }
        let set = BearyClockClamp.bookSet(returned)
        let incomingDeletes = Dictionary(uniqueKeysWithValues: set.books.filter { $0.deleted == 1 }.map { ($0.bookId, $0.updatedAt) })
        let retained = Self.mergeDeletionStamps(state.allDeletes,
            Self.mergeDeletionStamps(incomingDeletes, observedDeletes))
        state.retainedDeletes = retained
        guard owner.isCurrent && davAdmissionCurrent(), saveState(state, accountId: accountId), owner.isCurrent && davAdmissionCurrent() else { return false }
        let fenced = Self.mergedSet(local: Self.deletionSet(retained), remote: set)
        let outcome = Self.merge(books: fenced.books, assignments: fenced.assignments, localState: localState,
                                 retainDAVUnassignments: retainDAVUnassignments)
        guard let covers = Self.coverApplications(set: fenced, outcome: outcome, baseline: localState,
            readCover: { BearyDiaryBookStore.loadCoverImageData(accountId: accountId, fileName: $0) }),
            owner.isCurrent && davAdmissionCurrent(), BearyDiaryBookStore.applySyncedBooks(
                bookUpserts: outcome.bookUpserts,
                deletedBookIds: outcome.deletedBookIds,
                assignmentChanges: outcome.assignmentChanges,
                forAccount: accountId, expectedBaseline: localState, verifiedCovers: covers,
                admission: admission, ownerIsCurrent: { owner.isCurrent && davAdmissionCurrent() }), owner.isCurrent && davAdmissionCurrent() else { return false }
        guard owner.isCurrent && davAdmissionCurrent(), var latest = loadState(accountId: accountId),
              let actual = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return false }
        let absent = Set(latest.pendingDeletes.keys).subtracting(actual.books.map(\.id))
        let settled = Self.settledDeletionIds(current: latest.pendingDeletes, sent: sentPending,
                                              returned: returned, absent: absent)
        let newerLive = Self.supersededDeletionIds(current: latest.pendingDeletes,
            pendingAtStart: pendingAtStart, returned: returned, live: actual.books)
        latest.pendingDeletes = latest.pendingDeletes.filter { !settled.contains($0.key) && !newerLive.contains($0.key) }
        let maxMs = (set.books.map { $0.updatedAt } + set.assignments.map { $0.updatedAt }).max() ?? 0
        latest.lastPullMs = max(latest.lastPullMs, maxMs)
        latest.lastPushMs = max(latest.lastPushMs, maxMs)
        guard davAdmissionCurrent(), owner.isCurrent, saveState(latest, accountId: accountId), owner.isCurrent, davAdmissionCurrent() else { return false }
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
                      manualLANScope: BearyLANSync.MediaAdmission? = nil,
                      retainedIdentity: BearyTransportCommitIdentity? = nil,
                      retainedOwnerAdmission: (() -> Bool)? = nil,
                      replayLANScope: BearyLANSync.MediaAdmission? = nil,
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
        if let manualLANScope {
            guard let lan = road.transport as? BearyLANSync, road.kind == .lan,
                  manualLANScope.allows(lan) else { return }
        }
        if let retainedIdentity {
            guard let transport = road.transport,
                  retainedIdentity.isCurrent(transport: transport),
                  retainedOwnerAdmission?() == true else { return }
        }
        let identity = retainedIdentity ?? road.transport.map { BearyTransportCommitIdentity(accountId: userId, transport: $0) }
        let ordinaryLANScope = replayLANScope ?? (road.transport as? BearyLANSync).map { BearyLANSync.MediaAdmission($0) }
        let owner = Owner.capture(userId)
        queue.async { [weak self] in
            guard let self = self, owner.isCurrent else { return }
            if let retainedIdentity {
                guard let transport = road.transport, retainedIdentity.isCurrent(transport: transport),
                      retainedOwnerAdmission?() == true else { return }
            }
            if let manualLANScope {
                guard let lan = road.transport as? BearyLANSync,
                      manualLANScope.allows(lan), owner.isCurrent else { return }
            }
            if self.syncingAccountId == userId {
                // A second manual tap never authorizes a generic replay.
                if manualLANScope != nil { return }
                // Ordinary independent save/delete requests retain their own
                // route and authority, rather than inheriting the LAN tap.
                if self.manualLANRunId == self.currentRunId || retainedIdentity != nil {
                    guard let transport = road.transport, let identity,
                          identity.isCurrent(transport: transport), owner.isCurrent else { return }
                    if let scope = ordinaryLANScope {
                        guard let lan = transport as? BearyLANSync, scope.allows(lan) else { return }
                    }
                    let originalOwnerCurrent = { owner.isCurrent && (retainedOwnerAdmission?() != false) }
                    self.deferredOrdinaryKick = { [weak self] in
                        guard let self, originalOwnerCurrent(), identity.isCurrent(transport: transport) else { return }
                        if let scope = ordinaryLANScope {
                            guard let lan = transport as? BearyLANSync, scope.allows(lan) else { return }
                        }
                        self.kickIfNeeded(userId: userId, force: force, road: road,
                                          bypassLaunchDedupe: true,
                                          retainedIdentity: identity,
                                          retainedOwnerAdmission: originalOwnerCurrent,
                                          replayLANScope: ordinaryLANScope,
                                          onWifiBlocked: onWifiBlocked)
                    }
                    return
                }
                self.needsKick = true
                if force { self.needsForceKick = true }
                return
            }
            if self.syncedAccountIdThisLaunch == userId && !self.needsKick && !force && !bypassLaunchDedupe {
                return
            }
            if !force, !bypassLaunchDedupe, !self.needsKick,
               let state = self.loadState(accountId: userId), !state.pendingDeletes.isEmpty,
               self.lastUnconfirmedOwner == owner, self.lastUnconfirmedDeletes == state.pendingDeletes,
               let last = self.lastUnconfirmedTime, Date().timeIntervalSince(last) >= 0,
               Date().timeIntervalSince(last) < 30 { return }
            // A replacement owner must not consume the retiring owner's deferred request.
            if let previous = self.syncingAccountId, previous != userId {
                self.deferredOrdinaryKick = nil
            }
            self.syncingAccountId = userId
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.needsForceKick = false
            self.runCounter += 1
            self.currentRunId = self.runCounter
            self.manualLANRunId = manualLANScope == nil ? nil : self.currentRunId
            let runId = self.currentRunId
            BearyEntrySync.shared.reportLegStarted(.books, accountId: userId, runId: runId, roadKind: road.kind)
            // 路在 kick 时已定死，队列上不再选第二次。
            if let transport = road.transport {
                self.runTransport(accountId: userId, runId: runId, transport: transport, identity: identity, owner: owner,
                                  manualLANScope: manualLANScope ?? replayLANScope,
                                  retainedOwnerAdmission: retainedOwnerAdmission)
            } else if BearySyncRouter.allowsBearyServerSync(kind: road.kind) {
                self.run(accountId: userId, runId: runId, owner: owner)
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
                guard let self else { return }
                // A manual run can finish between scheduling and this
                // ordinary save's debounce. Preserve the actual dirty intent.
                self.needsKick = true
                self.kickIfNeeded(userId: accountId)
            }
            self.pendingChangeWorkItem = item
            self.queue.asyncAfter(deadline: .now() + BearyBookSync.changeDebounceSeconds, execute: item)
        }
    }

    /// 本地删了一本：记入待删队（落盘，带删本毫秒），下轮先推墓碑再拉取。
    func noteLocalDelete(bookId: String, accountId: Int?) {
        guard let accountId, !bookId.isEmpty else { return }
        let owner = Owner.capture(accountId)
        let requestedMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        queue.async { [weak self] in
            // The caller already committed the local book deletion. Record
            // its intent in the captured account ledger even if that user
            // signed out before this queue ran. This is not a remote write
            // or acknowledgement. A full clear/local-delete transaction is
            // still a separate authority and must own both files.
            guard let self, var state = self.loadState(accountId: accountId) else { return }
            let old = state.allDeletes[bookId] ?? 0
            let stamp = max(requestedMs, old == Int64.max ? old : old + 1)
            state.pendingDeletes[bookId] = stamp
            guard self.saveState(state, accountId: accountId) else { return }
            // A stale account/clear/route must not start transport work.
            guard owner.isCurrent else { return }
            self.lastUnconfirmedOwner = nil
            self.kickIfNeeded(userId: accountId, bypassLaunchDedupe: true)
        }
    }

    func noteLoggedOut() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.deferredOrdinaryKick = nil
            self.manualLANRunId = nil
            self.syncingAccountId = nil
            self.syncedAccountIdThisLaunch = nil
            self.needsKick = false
            self.lastUnconfirmedOwner = nil
            self.lastUnconfirmedDeletes = [:]
            self.lastUnconfirmedTime = nil
            self.pendingChangeWorkItem?.cancel()
            self.pendingChangeWorkItem = nil
        }
    }

    // MARK: - 一轮同步：先推墓碑 → 拉取合并 → 推本 → 推映射（本先行，服务端指派验本存在）

    /// transport 交换一轮：本地全集交 transport 合并存回，
    /// 合并集落盘；失败静默，下次 kick 重试。
    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport,
                              identity: BearyTransportCommitIdentity?, owner: Owner,
                              manualLANScope: BearyLANSync.MediaAdmission? = nil,
                              retainedOwnerAdmission: (() -> Bool)? = nil) {
        guard retainedOwnerAdmission?() != false, let identity, identity.isCurrent(transport: transport), owner.isCurrent,
              let state = loadState(accountId: accountId), let local = localSnapshot(accountId: accountId) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        let pendingAtStart = state.pendingDeletes
        let sentPending = Self.sentDeletionStamps(pending: pendingAtStart, exported: local)
        guard retainedOwnerAdmission?() != false, identity.isCurrent(transport: transport), owner.isCurrent else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        let completion: (Result<BearyBookSyncSet, APIError>) -> Void = { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard retainedOwnerAdmission?() != false else {
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                    return
                }
                if let manualLANScope {
                    guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan)
                    else { self.finishRun(accountId: accountId, runId: runId, synced: false); return }
                }
                guard owner.isCurrent, self.currentRunId == runId,
                      self.syncingAccountId == accountId else {
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                    return
                }
                var applied = false
                if case .success(let merged) = result {
                    applied = identity.commit(transport: transport) {
                        guard retainedOwnerAdmission?() != false else { return false }
                        if let manualLANScope {
                            guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan) else { return false }
                        }
                        return self.applyExchangeResult(merged, accountId: accountId, owner: owner, sentPending: sentPending,
                                                 pendingAtStart: pendingAtStart)
                    }
                }
                let current = self.loadState(accountId: accountId)
                let unconfirmed = current?.pendingDeletes ?? pendingAtStart
                if owner.isCurrent, !unconfirmed.isEmpty {
                    self.lastUnconfirmedOwner = owner
                    self.lastUnconfirmedDeletes = unconfirmed
                    self.lastUnconfirmedTime = Date()
                }
                // No launch-success dedupe or false green when a required
                // deletion version is still without a real remote receipt.
                self.finishRun(accountId: accountId, runId: runId,
                               synced: applied && current != nil && unconfirmed.isEmpty)
            }
        }
        if let manualLANScope {
            guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan) else {
                finishRun(accountId: accountId, runId: runId, synced: false)
                return
            }
            lan.syncBooks(local, scope: manualLANScope, completion: completion)
        } else {
            transport.syncBooks(local, completion: completion)
        }
    }

    private func run(accountId: Int, runId: Int, owner: Owner) {
        drainPendingDeletes(accountId: accountId, owner: owner) { [weak self] in
            guard let self, owner.isCurrent else { return }
            self.pull(accountId: accountId, owner: owner) { [weak self] outcome in
                guard let self, owner.isCurrent else { return }
                self.pushBooks(accountId: accountId, forcePushIds: outcome?.forcePushBookIds ?? []) { [weak self] booksPushed in
                    guard let self, owner.isCurrent else { return }
                    guard booksPushed else {
                        self.queue.async { self.finishRun(accountId: accountId, runId: runId, synced: false) }
                        return
                    }
                    self.pushAssignments(accountId: accountId, forcePushIds: outcome?.forcePushAssignmentIds ?? []) { [weak self] assignmentsPushed in
                        guard let self else { return }
                        self.queue.async {
                            let unresolved = self.loadState(accountId: accountId)?.pendingDeletes
                            if owner.isCurrent, let unresolved, !unresolved.isEmpty {
                                self.lastUnconfirmedOwner = owner
                                self.lastUnconfirmedDeletes = unresolved
                                self.lastUnconfirmedTime = Date()
                            }
                            self.finishRun(accountId: accountId, runId: runId,
                                           synced: owner.isCurrent && outcome != nil && assignmentsPushed && unresolved?.isEmpty == true)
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
        if manualLANRunId == runId {
            manualLANRunId = nil
            // A scheduled ordinary work item still runs independently; it
            // is not a reason to immediately reselect a road from this tap.
            needsKick = false
            needsForceKick = false
        }
        if let deferred = deferredOrdinaryKick {
            deferredOrdinaryKick = nil
            needsKick = false
            needsForceKick = false
            if abandoned {
                BearyEntrySync.shared.reportLegCleared(.books, accountId: accountId, runId: runId)
            } else {
                BearyEntrySync.shared.reportLegFinished(.books, accountId: accountId, runId: runId, succeeded: synced)
            }
            deferred()
            return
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
            if self.manualLANRunId == runId {
                self.manualLANRunId = nil
                self.needsKick = false
                self.needsForceKick = false
            }
            if let deferred = self.deferredOrdinaryKick {
                self.deferredOrdinaryKick = nil
                self.needsKick = false
                self.needsForceKick = false
                deferred()
                return
            }
            if self.needsKick, let stuckAccountId = stuckAccountId {
                self.needsKick = false
                let pendingForce = self.needsForceKick
                self.needsForceKick = false
                self.kickIfNeeded(userId: stuckAccountId, force: pendingForce)
            }
        }
    }

    private func drainPendingDeletes(accountId: Int, owner: Owner, completion: @escaping () -> Void) {
        guard owner.isCurrent, let state = loadState(accountId: accountId) else { completion(); return }
        drainPendingDeleteList(Array(state.pendingDeletes.keys), index: 0,
                               accountId: accountId, owner: owner, completion: completion)
    }

    private func drainPendingDeleteList(_ ids: [String], index: Int, accountId: Int,
                                        owner: Owner, completion: @escaping () -> Void) {
        guard owner.isCurrent, index < ids.count else { completion(); return }
        let bookId = ids[index]
        guard var state = loadState(accountId: accountId), let stamp = state.pendingDeletes[bookId],
              state.legacyAttemptedDeletes?[bookId] != stamp,
              let primary = BearyDiaryBookStore.completeExportState(accountId: accountId),
              !primary.books.contains(where: { $0.id == bookId }) else {
            drainPendingDeleteList(ids, index: index + 1, accountId: accountId, owner: owner, completion: completion)
            return
        }
        // Legacy DELETE sends no stamp and returns only Void. Record the
        // attempted version before invoking it, not a claimed remote ACK.
        var attempted = state.legacyAttemptedDeletes ?? [:]
        attempted[bookId] = stamp
        state.legacyAttemptedDeletes = attempted
        guard owner.isCurrent, saveState(state, accountId: accountId), owner.isCurrent else { completion(); return }
        BearyAPI.shared.deleteBook(bookId: bookId) { [weak self] _ in
            guard let self else { return }
            self.queue.async {
                self.drainPendingDeleteList(ids, index: index + 1, accountId: accountId, owner: owner, completion: completion)
            }
        }
    }

    private func pull(accountId: Int, owner: Owner, completion: @escaping (BearyBookSyncMergeOutcome?) -> Void) {
        guard owner.isCurrent, let state = loadState(accountId: accountId) else { completion(nil); return }
        pullPage(accountId: accountId, owner: owner, since: state.lastPullMs, sinceId: nil,
                 collectedBooks: [], collectedAssignments: [], completion: completion)
    }

    private func pullPage(
        accountId: Int,
        owner: Owner,
        since: Int64,
        sinceId: String?,
        collectedBooks: [BearyBookSyncRecord],
        collectedAssignments: [BearyBookAssignmentRecord],
        completion: @escaping (BearyBookSyncMergeOutcome?) -> Void
    ) {
        guard owner.isCurrent else { completion(nil); return }
        BearyAPI.shared.fetchBooks(since: since, sinceId: sinceId, limit: BearyBookSync.pageLimit) { [weak self] result in
            guard let self = self, owner.isCurrent else { completion(nil); return }
            switch result {
            case .failure:
                completion(nil)
            case .success(let list):
                let batchBooks = list.books ?? []
                let batchAssignments = list.assignments ?? []
                let allBooks = collectedBooks + batchBooks
                let allAssignments = collectedAssignments + batchAssignments
                if list.hasMore == true, let last = batchAssignments.last {
                    self.pullPage(accountId: accountId, owner: owner, since: last.updatedAt, sinceId: last.entryId, collectedBooks: allBooks, collectedAssignments: allAssignments, completion: completion)
                } else {
                    self.queue.async {
                        completion(self.applyPulledRecords(allBooks, assignments: allAssignments, accountId: accountId, owner: owner))
                    }
                }
            }
        }
    }

    /// 拉取结果落盘：本合并且 + 映射合并且一次写盘；成功才推水位。
    /// 本地库写盘失败时返回 nil（整轮记不成功，下次 kick 重试）。
    private func applyPulledRecords(_ books: [BearyBookSyncRecord], assignments: [BearyBookAssignmentRecord],
                                    accountId: Int, owner: Owner) -> BearyBookSyncMergeOutcome? {
        guard owner.isCurrent, let state = loadState(accountId: accountId),
              let local = BearyDiaryBookStore.completeExportState(accountId: accountId) else { return nil }
        // Every page can repeat the same books. Coalesce exact repeats, not
        // conflicting variants. Legacy payload contains no remote ACK proof.
        let groups = Dictionary(grouping: books, by: \.bookId)
        guard groups.values.allSatisfy({ group in
            guard let first = group.first else { return false }
            return group.allSatisfy { $0 == first }
        }) else { return nil }
        let unique = groups.values.compactMap(\.first)
        let set = BearyClockClamp.bookSet(BearyBookSyncSet(books: unique, assignments: assignments))
        let fenced = Self.mergedSet(local: Self.deletionSet(state.allDeletes), remote: set)
        let outcome = Self.merge(books: fenced.books, assignments: fenced.assignments, localState: local)
        guard applyExchangeResult(set, accountId: accountId, owner: owner, sentPending: [:], pendingAtStart: [:]) else { return nil }
        return outcome
    }

    private func pushBooks(accountId: Int, forcePushIds: Set<String>, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let localState = BearyDiaryBookStore.loadState(accountId: accountId)
            guard let state = self.loadState(accountId: accountId) else { completion(false); return }
            // 顺序取本在完整本地列表里的下标（不是脏列表里的下标），推上服务端。
            let dirty = localState.books.enumerated().compactMap { (offset, book) -> BearyDiaryBook? in
                // 脏 = 时间戳比水位新／强制推／本地有封面图文件但无 R2 key
                // （离线保存或旧客户端封面：推本时先上传拿 key 再推）。
                let needsCoverUpload = book.customCoverImageFileName != nil && book.customCoverImageKey == nil
                if let deletedAt = state.allDeletes[book.id], deletedAt >= Self.updatedAtMs(of: book) { return nil }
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
                guard var state = self.loadState(accountId: accountId) else { return }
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
        let owner = Owner.capture(accountId)
        queue.async { [weak self] in
            guard let self = self, owner.isCurrent else { completion(false); return }
            let localState = BearyDiaryBookStore.loadState(accountId: accountId)
            guard let state = self.loadState(accountId: accountId) else { completion(false); return }
            var dirtyIds = localState.assignmentUpdatedAt.keys.filter { entryId in
                (localState.assignmentUpdatedAt[entryId] ?? 0) > state.lastPushMs || forcePushIds.contains(entryId)
            }
            // 只留在这台手机的篇，指派记录（entryId＋bookId）也不出境：
            // 篇本身不去服务端，归属痕迹同样不去，进回收站后同样
            // 不去（排除集走共享口径：活篇＋回收站＋purge 集）。
            // 关掉只留本机时隐私页同值重记指派时间戳（水位可能已
            // 越过旧时间戳），恢复后照常推。排除集算不出
            // fail-closed：本轮一条不推，下次 kick 重试。
            guard !dirtyIds.isEmpty else { completion(true); return }
            guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId) else {
                completion(false)
                return
            }
            dirtyIds.removeAll { !proof.permits(.assignment, $0) }
            self.pushAssignmentList(dirtyIds.sorted(), owner: owner, proof: proof, index: 0, accountId: accountId, pushedMaxMs: state.lastPushMs, completion: completion)
        }
    }

    static func finishAssignmentPush(isCurrent: () -> Bool, persist: () -> Bool, completion: (Bool) -> Void) {
        completion(isCurrent() && persist() && isCurrent())
    }

    private func pushAssignmentList(_ entryIds: [String], owner: Owner, proof: BearyEntrySync.DiaryAdmission, index: Int, accountId: Int, pushedMaxMs: Int64, completion: @escaping (Bool) -> Void) {
        guard owner.isCurrent, proof.current else { completion(false); return }
        guard index < entryIds.count else {
            queue.async { [weak self] in
                Self.finishAssignmentPush(isCurrent: { owner.isCurrent && proof.current }, persist: {
                    guard let self, var state = self.loadState(accountId: accountId) else { return false }
                    guard pushedMaxMs > state.lastPushMs else { return true }
                    state.lastPushMs = pushedMaxMs
                    return self.saveState(state, accountId: accountId)
                }, completion: completion)
            }
            return
        }
        let entryId = entryIds[index]
        let localState = BearyDiaryBookStore.loadState(accountId: accountId)
        guard let ms = localState.assignmentUpdatedAt[entryId] else {
            // 映射时间戳丢了（理论上不应发生）：跳过本条，继续推其余条。
            pushAssignmentList(entryIds, owner: owner, proof: proof, index: index + 1, accountId: accountId, pushedMaxMs: pushedMaxMs, completion: completion)
            return
        }
        let bookId = localState.assignments[entryId]
        guard proof.permits(.assignment, entryId),
              owner.isCurrent, BearyAPI.shared.authAccountId == accountId
        else { completion(false); return }
        BearyAPI.shared.assignBook(entryId: entryId, bookId: bookId, updatedAtMs: ms) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.pushAssignmentList(entryIds, owner: owner, proof: proof, index: index + 1, accountId: accountId, pushedMaxMs: max(pushedMaxMs, ms), completion: completion)
            case .failure:
                completion(false)
            }
        }
    }
}

extension BearyBookSync {
    func davSnapshot(_ account:Int) -> BearyBookSyncSet? {
        let gate = BearyPaths.restoreAdmission,permit = BearyPaths.restoreAdmission.davPermit
        return queue.sync { gate.carryingDAV(permit) { localSnapshot(accountId:account) } }
    }
    func davInstall(_ set:BearyBookSyncSet,prior:BearyBookSyncSet,account:Int,authorized:() -> Bool) -> Bool {
        let owner = Owner.capture(account)
        let permit = BearyPaths.restoreAdmission.davPermit
        return queue.sync { BearyPaths.restoreAdmission.carryingDAV(permit) {
            guard authorized(),owner.isCurrent,let local = localSnapshot(accountId:account) else { return false }
            for book in set.books {
                let value = local.books.filter { $0.bookId == book.bookId }.map(DAVGeneration.localBookContent)
                let previous = prior.books.filter { $0.bookId == book.bookId }.map(DAVGeneration.localBookContent)
                guard value == [DAVGeneration.localBookContent(book)] || value == previous else { return false }
            }
            for a in set.assignments {
                let value = local.assignments.filter { $0.entryId == a.entryId }
                guard value == [a] || value == prior.assignments.filter({ $0.entryId == a.entryId }) else { return false }
            }
            let merged = Self.mergedSet(local:local,remote:set)
            let deleted = Dictionary(uniqueKeysWithValues:set.books.filter { $0.deleted == 1 }.map { ($0.bookId,$0.updatedAt) })
            // The day writer has installed the owners before this step.
            // Admission must be current here; never persist a tombstone for
            // a locked/device-only/purged or otherwise inadmissible entry.
            guard authorized(),let proof = BearyEntrySync.diaryAdmission(accountId:account),
                  set.assignments.allSatisfy({ proof.permits(.assignment,$0.entryId) }),
                  proof.current else { return false }
            let unbound = Set(set.assignments.filter { $0.deleted == 1 && $0.bookId == nil && $0.updatedAt > 0 }.map(\.entryId))
            guard authorized(),proof.current,
                  applyExchangeResult(merged,accountId:account,owner:owner,sentPending:[:],pendingAtStart:[:],observedDeletes:deleted,
                                      retainDAVUnassignments:unbound,davAdmissionCurrent:{ authorized() && proof.current }),
                  authorized(),owner.isCurrent,let read = localSnapshot(accountId:account) else { return false }
            let actualBooks = read.books.map(DAVGeneration.localBookContent)
            return set.books.allSatisfy { actualBooks.contains(DAVGeneration.localBookContent($0)) } &&
                   set.assignments.allSatisfy { read.assignments.contains($0) }
        } }
    }
}
