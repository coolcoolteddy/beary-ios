import Foundation

// ===== LAN sync piece 1: transport abstraction =====
//
// Sync is three layers: local store (BearyEntrySyncStore) -> merge/verify
// (BearyEntrySync) -> transport (BearyAPI). LAN only swaps the bottom layer:
// a LAN transport returns the same Entry / TrashPage JSON shapes as the cloud
// API, so mergeDayPage / verifyDiaryFinalState run untouched.
//
// This protocol mirrors the BearyAPI read/write operations the sync and
// publish paths use (see DEPENDENCIES.md b-2). Signatures intentionally match
// BearyAPI (including the 20+ parameter publishEntry / updateEntry lists) so
// a cloud adapter can conform later without changing any call site; the cloud
// side stays as BearyAPI.shared in this PR and no cloud adapter is added.
//
// Deliberately NOT mirrored: fetchEntriesSince -- it has no callers anywhere
// (BearyAPI wrapper only); the sync loop pages with fetchEntries.
// Diary notes (fetch/create/deleteDiaryNote) are not in v1; they ride a later
// piece if the sync surface grows to cover them.
//
// Media: uploadImage keeps the cloud base64 dataUrl contract so a cloud
// adapter is a straight pass-through; a LAN implementation decodes the dataUrl
// back to bytes internally and streams raw bytes. uploadMedia /
// uploadMediaFile are the raw-byte entry points (LAN-native; a future cloud
// adapter can base64-encode inside them). Chunked media copies the landed
// video-diary pattern (BearyVideoDiary.swift: init -> part -> complete, part
// numbers from 1, per-part sha256 as etag, resume by offset).

/// Publish reply envelope (LAN-local mirror of `CreateResponse`).
///
/// `CreateResponse` lives in `BearyNativeCommon.swift`, which the test target
/// does not compile, so the transport carries its own copy with the exact
/// same JSON shape (`id` / `publish_at` / `edit_deadline` / `deduped`, all
/// optional). A future cloud adapter maps `CreateResponse` onto this type.
public struct BearyPublishResult: Decodable {
    public var id: String?
    public var publishAt: Int?
    public var editDeadline: Int?
    public var deduped: Bool?
}

/// Upload reply envelope (LAN-local mirror of `UploadResponse`, same reason
/// and same JSON shape: `key` / `live_key` / `library_full` / `duplicate`).
public struct BearyUploadResult: Decodable {
    public var key: String?
    public var liveKey: String?
    public var libraryFull: Bool?
    public var duplicate: Bool?
}

/// Which road a transport uses. Routing (BearySyncRouter) picks WebDAV
/// when it is configured and switched on, iCloud when the iCloud account
/// is available, LAN when a paired peer is connected and its first sync
/// is confirmed, otherwise local-only.
/// The cloud road (BearyAPI.shared) is dormant: server sync is out
/// (Li 2026-12-08) and `.cloud` is never selected — it stays in the enum
/// so the dormant server code keeps compiling.
enum BearySyncTransportKind {
    case cloud
    case lan
    case iCloud
    case local
}

// MARK: - 设备时钟快一年防护（D24，Li 2026-12-20 批准轻量版）

/// 入库时间戳钳制：对端／导入数据的时间戳超过本机时间＋容差时，
/// 钳到本机时间＋容差再进合并，合并算法本身一字不动——快一年
/// 的设备不再在 LWW 里永久胜出，容差过后本机正常编辑即可胜出。
///
/// 容差取 24 小时：绝对毫秒时间戳不受时区影响，正常 NTP 偏差
/// 只有秒级；24 小时盖住手动把时钟设成另一时区墙钟、日期型
/// 导入跨日界、以及明天日期的日记，代价是快时钟版本最多多
/// 胜一天。容差再大（数天）会让快几天设备继续压本机编辑，
/// 再小（分钟级）会把跨时区日期型导入误钳到今天。
///
/// 原始值记在本机 UserDefaults 侧表（kind＋id＋field →
/// [原始值, 钳后值]），不进同步载荷、不改 CloudKit schema。
/// 同一原始值再次入库（iCloud 镜像每轮重读、LAN 重交换）回
/// 首次钳后值，不随每轮 now 往前滑——否则钳后值永远是
/// now＋容差，本机编辑永远追不上。侧表上限 2048 条，超限
/// 淘汰钳后值最旧的；被淘汰的未来记录再入库会重新钳一次，
/// 只影响极端量级下的收敛速度，不丢内容。
enum BearyClockClamp {

    /// 容差毫秒（24 小时，理由见类型注释）。
    static let toleranceMs: Int64 = 24 * 60 * 60 * 1000

    private static let tableKey = "beary.clockClamp.originals.v1"
    private static let maxRecorded = 2048
    private static let lock = NSLock()
    private static var cachedTable: [String: [String]]?

    static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1000)
    }

    /// 钳一个毫秒时间戳。nowMs 可注入供单测；生产取本机时间。
    static func clampMs(_ ms: Int64, kind: String, id: String,
                        field: String, nowMs: Int64? = nil) -> Int64 {
        let now = nowMs ?? Self.nowMs()
        let cap = now > Int64.max - toleranceMs
            ? Int64.max : now + toleranceMs
        lock.lock()
        defer { lock.unlock() }
        var table = loadTableLocked()
        let key = tableEntryKey(kind: kind, id: id, field: field)
        if let recorded = table[key], recorded.count == 2,
           let original = Int64(recorded[0]),
           let clamped = Int64(recorded[1]) {
            // 同一原始值重入库：回首次钳后值，不往前滑；本机
            // 时间追近原始值、落入容差内时也不跳回原始值。
            if original == ms { return clamped }
            // 输入已是钳后值（本机时钟又往回拨时 cap 变小）：
            // 不把钳后值当新原始值再钳一层。
            if clamped == ms { return ms }
        }
        guard ms > cap else { return ms }
        table[key] = [String(ms), String(cap)]
        if table.count > maxRecorded {
            let evictCount = table.count - maxRecorded
            let oldest = table.sorted {
                (Int64($0.value.last ?? "") ?? 0)
                    < (Int64($1.value.last ?? "") ?? 0)
            }.prefix(evictCount).map { $0.key }
            for evictKey in oldest { table.removeValue(forKey: evictKey) }
        }
        cachedTable = table
        UserDefaults.standard.set(table, forKey: tableKey)
        return cap
    }

    /// 钳可选 Int 毫秒（Entry／TrashItem 字段形态）。
    static func clampMs(_ ms: Int?, kind: String, id: String,
                        field: String, nowMs: Int64? = nil) -> Int? {
        guard let ms else { return nil }
        return Int(clampMs(Int64(ms), kind: kind, id: id,
                           field: field, nowMs: nowMs))
    }

    /// 回收站保留期起点：未来删除时间按现在计（不加容差），
    /// 还剩天数最多是完整保留期，不随快时钟多出一年。
    static func retentionStartMs(deletedAtMs: Int64,
                                 nowMs: Int64? = nil) -> Int64 {
        min(deletedAtMs, nowMs ?? Self.nowMs())
    }

    /// 已记原始值（诊断／单测读回；无记录回 nil）。
    static func recordedOriginalMs(kind: String, id: String,
                                   field: String) -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        let key = tableEntryKey(kind: kind, id: id, field: field)
        guard let recorded = loadTableLocked()[key],
              let first = recorded.first else { return nil }
        return Int64(first)
    }

    /// 清侧表（单测隔离用；生产不调——清掉后未来记录重入库
    /// 会按新 now 重新钳，粘性失效）。
    static func resetForTests() {
        lock.lock()
        defer { lock.unlock() }
        cachedTable = [:]
        UserDefaults.standard.removeObject(forKey: tableKey)
    }

    private static func tableEntryKey(kind: String, id: String,
                                      field: String) -> String {
        // id 可能含分隔符，base64 后拼键防撞键。
        let encodedId = Data(id.utf8).base64EncodedString()
        return "\(kind)|\(field)|\(encodedId)"
    }

    private static func loadTableLocked() -> [String: [String]] {
        if let cachedTable { return cachedTable }
        let table = UserDefaults.standard
            .dictionary(forKey: tableKey) as? [String: [String]] ?? [:]
        cachedTable = table
        return table
    }

    // MARK: 各记录形态的入库钳制（合并前调用，算法不动）

    static func entry(_ entry: Entry, nowMs: Int64? = nil) -> Entry {
        let nowMs = nowMs ?? Self.nowMs()
        var out = entry
        let id = entry.id ?? ""
        out.createdAt = clampMs(entry.createdAt, kind: "entry",
                                id: id, field: "createdAt", nowMs: nowMs)
        out.publishAt = clampMs(entry.publishAt, kind: "entry",
                                id: id, field: "publishAt", nowMs: nowMs)
        out.updatedAt = clampMs(entry.updatedAt, kind: "entry",
                                id: id, field: "updatedAt", nowMs: nowMs)
        out.publishedAt = clampMs(entry.publishedAt, kind: "entry",
                                  id: id, field: "publishedAt", nowMs: nowMs)
        out.pinnedAt = clampMs(entry.pinnedAt, kind: "entry",
                               id: id, field: "pinnedAt", nowMs: nowMs)
        out.archivedAt = clampMs(entry.archivedAt, kind: "entry",
                                 id: id, field: "archivedAt", nowMs: nowMs)
        out.faceLockedAt = clampMs(entry.faceLockedAt, kind: "entry",
                                   id: id, field: "faceLockedAt", nowMs: nowMs)
        out.editDeadline = clampMs(entry.editDeadline, kind: "entry",
                                   id: id, field: "editDeadline", nowMs: nowMs)
        if var quote = entry.quote {
            let quoteId = quote.id ?? id
            quote.createdAt = clampMs(quote.createdAt, kind: "quote",
                                      id: quoteId, field: "createdAt",
                                      nowMs: nowMs)
            quote.publishedAt = clampMs(quote.publishedAt, kind: "quote",
                                        id: quoteId, field: "publishedAt",
                                        nowMs: nowMs)
            out.quote = quote
        }
        return out
    }

    static func trashItem(_ item: TrashItem,
                          nowMs: Int64? = nil) -> TrashItem {
        let nowMs = nowMs ?? Self.nowMs()
        var out = item
        out.createdAt = clampMs(item.createdAt, kind: "trash",
                                id: item.id, field: "createdAt", nowMs: nowMs)
        out.publishAt = clampMs(item.publishAt, kind: "trash",
                                id: item.id, field: "publishAt", nowMs: nowMs)
        out.deletedAt = clampMs(item.deletedAt, kind: "trash",
                                id: item.id, field: "deletedAt", nowMs: nowMs)
        if let snapshot = item.entrySnapshot {
            out.entrySnapshot = entry(snapshot, nowMs: nowMs)
        }
        return out
    }

    static func bookmark(_ record: BearyBookmarkSyncRecord,
                         nowMs: Int64? = nil) -> BearyBookmarkSyncRecord {
        var out = record
        out.bookmarkedAt = clampMs(record.bookmarkedAt, kind: "bookmark",
                                   id: record.entryId,
                                   field: "bookmarkedAt", nowMs: nowMs)
        return out
    }

    static func purge(_ record: BearyPurgeSyncRecord,
                      nowMs: Int64? = nil) -> BearyPurgeSyncRecord {
        var out = record
        out.purgedAt = clampMs(record.purgedAt, kind: "purge",
                               id: record.entryId, field: "purgedAt",
                               nowMs: nowMs)
        return out
    }

    static func attachment(_ record: BearyAttachmentSyncRecord,
                           nowMs: Int64? = nil) -> BearyAttachmentSyncRecord {
        var out = record
        out.updatedAt = clampMs(record.updatedAt, kind: "attachment",
                                id: record.attachmentId,
                                field: "updatedAt", nowMs: nowMs)
        return out
    }

    static func draftRecord(_ record: BearyDraftSyncRecord,
                            nowMs: Int64? = nil) -> BearyDraftSyncRecord {
        var out = record
        out.updatedAt = clampMs(record.updatedAt, kind: "draft",
                                id: record.draftId, field: "updatedAt",
                                nowMs: nowMs)
        return out
    }

    static func bookRecord(_ record: BearyBookSyncRecord,
                           nowMs: Int64? = nil) -> BearyBookSyncRecord {
        var out = record
        out.updatedAt = clampMs(record.updatedAt, kind: "book",
                                id: record.bookId, field: "updatedAt",
                                nowMs: nowMs)
        return out
    }

    static func assignmentRecord(
        _ record: BearyBookAssignmentRecord,
        nowMs: Int64? = nil) -> BearyBookAssignmentRecord {
        var out = record
        out.updatedAt = clampMs(record.updatedAt, kind: "assignment",
                                id: record.entryId, field: "updatedAt",
                                nowMs: nowMs)
        return out
    }

    static func bookSet(_ set: BearyBookSyncSet,
                        nowMs: Int64? = nil) -> BearyBookSyncSet {
        let nowMs = nowMs ?? Self.nowMs()
        var out = set
        out.books = set.books.map { bookRecord($0, nowMs: nowMs) }
        out.assignments = set.assignments.map {
            assignmentRecord($0, nowMs: nowMs)
        }
        return out
    }

    static func setting(_ entry: BearySettingsSyncEntry,
                        nowMs: Int64? = nil) -> BearySettingsSyncEntry {
        BearySettingsSyncEntry(
            key: entry.key, value: entry.value,
            updatedAtMs: clampMs(entry.updatedAtMs, kind: "setting",
                                 id: entry.key, field: "updatedAtMs",
                                 nowMs: nowMs))
    }

    static func profileAssets(_ set: BearyProfileAssetsSet,
                              nowMs: Int64? = nil) -> BearyProfileAssetsSet {
        let nowMs = nowMs ?? Self.nowMs()
        var out = set
        out.avatar.updatedAt = clampMs(set.avatar.updatedAt,
                                       kind: "avatar", id: "avatar",
                                       field: "updatedAt", nowMs: nowMs)
        out.comments = set.comments.map { record in
            var copy = record
            copy.createdAt = clampMs(record.createdAt, kind: "comment",
                                     id: record.uuid, field: "createdAt",
                                     nowMs: nowMs)
            return copy
        }
        return out
    }
}

// MARK: - 解码失败隔离（毒丸保活）

/// 远端逐条解码失败的隔离计数（WebDAV／iCloud 共用）。
///
/// 背景：日记／回收站拉取集合会被收尾（finalize）当成全集，集合里
/// 缺一条，本机那条就会被当成对端已删清掉。所以逐条解码失败绝不
/// 静默跳过——前 `failureThreshold` 轮整轮失败、不进收尾，本机与
/// 远端坏条目都不动，失败态经组合同步态可见（日记／回收站腿）。
/// 但一条永久损坏的远端条目不能把整条腿卡死到永远：第
/// `failureThreshold + 1` 轮起该 id 进入隔离——本机副本（如有）
/// 作为保留篇并入返回集合，收尾不会删它；其余条目照常同步；
/// 坏条目本身不删、不覆盖、不记索引（etag／changeTag 不接受），
/// 每轮仍重新尝试解码，远端修好（指纹变化或解码成功）即自动
/// 解除隔离。重试只随正常 kick 发生，不在轮内循环、不静默无限
/// 重试。计数按账号＋路＋腿＋id＋远端指纹持久化，进程重启不清零。
enum BearySyncDecodeQuarantine {

    /// 整轮失败报错的轮数上限；超过即隔离该 id、其余照常同步。
    static let failureThreshold = 3

    private static let lock = NSLock()

    private static func key(accountId: Int, road: String, leg: String) -> String {
        "beary.sync.decodeQuarantine.\(accountId).\(road).\(leg)"
    }

    /// 记一次解码失败。返回 true 表示该 id 已隔离（调用方应保留
    /// 本机副本并继续本轮）；false 表示整轮失败报错。指纹与上次
    /// 不同（远端条目已变）时计数从 1 重来。
    static func recordFailure(accountId: Int, road: String, leg: String,
                              id: String, fingerprint: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let defaultsKey = key(accountId: accountId, road: road, leg: leg)
        var table = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
        let previous = table[id]
        let previousCount = (previous?.first == fingerprint) ? (Int(previous?[1] ?? "") ?? 0) : 0
        let count = previousCount + 1
        table[id] = [fingerprint, String(count)]
        UserDefaults.standard.set(table, forKey: defaultsKey)
        return count > failureThreshold
    }

    /// 解码成功（或远端条目已消失）时清掉该 id 的计数。
    static func clear(accountId: Int, road: String, leg: String, id: String) {
        lock.lock()
        defer { lock.unlock() }
        let defaultsKey = key(accountId: accountId, road: road, leg: leg)
        var table = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
        guard table.removeValue(forKey: id) != nil else { return }
        UserDefaults.standard.set(table, forKey: defaultsKey)
    }

    /// 清掉远端已不存在的 id 的计数，防孤儿记录长期占着。
    static func prune(accountId: Int, road: String, leg: String, liveIds: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        let defaultsKey = key(accountId: accountId, road: road, leg: leg)
        var table = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: [String]] ?? [:]
        let before = table.count
        table = table.filter { liveIds.contains($0.key) }
        guard table.count != before else { return }
        UserDefaults.standard.set(table, forKey: defaultsKey)
    }

    /// 清一个账号的全部隔离计数（测试隔离用；生产不调——计数留着
    /// 才能跨重启防毒丸，账号桶清理不依赖它）。
    static func purge(accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        let prefix = "beary.sync.decodeQuarantine.\(accountId)."
        for defaultsKey in UserDefaults.standard.dictionaryRepresentation().keys
        where defaultsKey.hasPrefix(prefix) {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }

    /// 整轮失败的解码错误：带路／腿／id，日志与失败态可定位坏条目；
    /// 不带正文内容。
    static func decodingError(road: String, leg: String, id: String) -> APIError {
        .decoding(DecodingError.dataCorrupted(DecodingError.Context(
            codingPath: [],
            debugDescription: "\(road) \(leg) item \(id) does not decode; round aborted, local data preserved")))
    }
}

/// Success of a chunked media upload: the key the peer stored the media
/// under, plus the poster key for video (nil for photos).
struct BearyMediaUploadSuccess {
    let key: String
    let posterKey: String?
}

/// Resume state for a chunked media upload. Mirrors
/// 旧服务器分片续传态: uploadId empty means no session yet;
/// nextPartIndex is the next part to send (confirmed parts are not resent);
/// etags maps confirmed part numbers (from 1) to their sha256 hex, handed
/// back verbatim at complete time.
struct BearyMediaResumeState {
    var uploadId: String?
    var partSize: Int = 0
    var totalParts: Int = 0
    var nextPartIndex: Int = 0
    var etags: [Int: String] = [:]
}

// MARK: - 收藏同步记录 Bookmark

/// One bookmark state for one diary, shared by the iCloud and LAN roads.
/// `bookmarkedAt` is the last toggle time in milliseconds (the same clock
/// BearyBookmarkStore writes); `deleted` is 0 for a live bookmark and 1 for
/// an un-bookmark tombstone. A tombstone is kept durably on both sides: it
/// is the only thing that stops a re-bookmark from resurrecting after the
/// other side already forgot it. The record carries no diary content, so a
/// tombstone for an entry the receiver no longer has is harmless.
struct BearyBookmarkSyncRecord: Codable, Equatable {
    var entryId: String
    var bookmarkedAt: Int64
    var deleted: Int

    /// Merges two bookmark sets entry by entry, last writer wins on
    /// bookmarkedAt; on an exact tie the tombstone wins, so an un-bookmark
    /// is never resurrected by a same-millisecond bookmark.
    static func merge(local: [BearyBookmarkSyncRecord], remote: [BearyBookmarkSyncRecord]) -> [BearyBookmarkSyncRecord] {
        var byId: [String: BearyBookmarkSyncRecord] = [:]
        for record in local { byId[record.entryId] = record }
        for record in remote {
            guard let existing = byId[record.entryId] else {
                byId[record.entryId] = record
                continue
            }
            if record.bookmarkedAt > existing.bookmarkedAt
                || (record.bookmarkedAt == existing.bookmarkedAt && record.deleted != 0 && existing.deleted == 0) {
                byId[record.entryId] = record
            }
        }
        return Array(byId.values)
    }
}

/// Wire wrapper: the LAN road moves the whole set in one message
/// (bookmarks are few; no paging), the same shape the iCloud road reads
/// back from its mirror.
struct BearyBookmarkSyncList: Codable {
    var bookmarks: [BearyBookmarkSyncRecord]
}

// MARK: - 彻底删除墓碑记录 EntryPurge

/// One permanent-delete tombstone, shared by the iCloud and LAN
/// roads. Semantics (settled 2026-12-20): purge always wins over
/// an offline edit — a device that meets a tombstone for a local
/// entry deletes the local copy and never pushes it back — and
/// tombstones are never pruned, so a device offline for years
/// still converges instead of resurrecting the entry. The record
/// carries no diary content. `purgedAt` is milliseconds;
/// `deviceId` names the purging device for diagnosis only and
/// never decides the winner (any tombstone wins).
struct BearyPurgeSyncRecord: Codable, Equatable {
    var entryId: String
    var purgedAt: Int64
    var deviceId: String

    /// Union of two tombstone sets; the same entry keeps the
    /// earliest purge (the first permanent delete is the fact,
    /// later duplicates add nothing).
    static func merge(local: [BearyPurgeSyncRecord],
                      remote: [BearyPurgeSyncRecord]) -> [BearyPurgeSyncRecord] {
        var byId: [String: BearyPurgeSyncRecord] = [:]
        for record in local + remote where !record.entryId.isEmpty {
            if let existing = byId[record.entryId],
               existing.purgedAt <= record.purgedAt {
                continue
            }
            byId[record.entryId] = record
        }
        return Array(byId.values)
    }
}

/// Wire wrapper: the LAN road moves the whole tombstone set in
/// one message (ids only, no paging), the same shape the iCloud
/// road reads back from its mirror.
struct BearyPurgeSyncList: Codable {
    var purges: [BearyPurgeSyncRecord]
}

// MARK: - 文件附件同步记录 EntryAttachment

/// One file-attachment state, shared by the iCloud and LAN
/// roads (2026-12-20 severe 3). Bytes are content-addressed
/// by `contentHash` (sha256 hex) and ride each road's media
/// leg; this record is the meta. `deleted` is 1 for an
/// attachment tombstone, kept durably like the purge
/// tombstones so a deleted attachment is not resurrected by
/// a device that still holds it. Large attachments show
/// progress only through the existing sync bar (the leg is
/// in flight until bytes land) — no dialog, no extra copy.
struct BearyAttachmentSyncRecord: Codable, Equatable {
    var attachmentId: String
    var entryId: String
    var contentHash: String
    var fileName: String
    var storedName: String
    var size: Int64
    var mimeType: String?
    var updatedAt: Int64
    var deleted: Int

    /// Per-attachment last-writer-wins on updatedAt; on an
    /// exact tie the tombstone wins, and two live records at
    /// the same millisecond break the tie on a symmetric
    /// total order over every remaining field, so both
    /// devices pick the same winner whichever side arrived
    /// first (first-in-wins never converges). Output is
    /// sorted by attachmentId for a stable set order.
    static func merge(local: [BearyAttachmentSyncRecord],
                      remote: [BearyAttachmentSyncRecord])
        -> [BearyAttachmentSyncRecord] {
        func wins(_ record: BearyAttachmentSyncRecord,
                  over existing: BearyAttachmentSyncRecord) -> Bool {
            if record.updatedAt != existing.updatedAt {
                return record.updatedAt > existing.updatedAt
            }
            if (record.deleted != 0) != (existing.deleted != 0) {
                return record.deleted != 0
            }
            // Lexicographic over every remaining field except
            // size: size is derived from the bytes behind
            // contentHash, not an independent version field,
            // and a remote record may declare it wrong (R3
            // audit 01 S-02). Comparing it would let a larger
            // lying size beat the locally corrected record at
            // the same timestamp forever; excluding it lets
            // the corrected incumbent win and push back.
            // (Swift tuple comparison stops at six elements,
            // this order has six.)
            func greater<T: Comparable>(_ a: T, _ b: T) -> Bool? {
                a == b ? nil : a > b
            }
            if let r = greater(record.contentHash, existing.contentHash) { return r }
            if let r = greater(record.entryId, existing.entryId) { return r }
            if let r = greater(record.fileName, existing.fileName) { return r }
            if let r = greater(record.storedName, existing.storedName) { return r }
            if let r = greater(record.mimeType ?? "", existing.mimeType ?? "") { return r }
            return record.deleted > existing.deleted
        }
        var byId: [String: BearyAttachmentSyncRecord] = [:]
        for record in local + remote where !record.attachmentId.isEmpty {
            guard let existing = byId[record.attachmentId] else {
                byId[record.attachmentId] = record
                continue
            }
            if wins(record, over: existing) {
                byId[record.attachmentId] = record
            }
        }
        return byId.values.sorted { $0.attachmentId < $1.attachmentId }
    }
}

struct BearyAttachmentSyncList: Codable {
    var attachments: [BearyAttachmentSyncRecord]
}

// MARK: - 收藏同步状态 BookmarkSyncStore

/// The bookmark sync state both roads read and write: the live table plus
/// the un-bookmark tombstone table, both in UserDefaults per account.
/// Lives here (not in BearyBookmarkStore) because the test target compiles
/// BearyEntrySync and BearyLANSync but not BearyBookmarkStore — this file
/// is in both targets, and this type only touches symbols the test target
/// already has (UserDefaults, BearyEntrySyncStore, the record above).
/// BearyBookmarkStore (app target only) stays the UI-facing API and
/// delegates its table reads/writes here; its menuAction keeps the
/// BearyConfirmSheet/BearyToast UI that the test target never sees.
enum BearyBookmarkSyncStore {

    /// Notification name for bookmark changes. Same raw value as the
    /// app-only `.bearyBookmarksChanged` (defined in BearyDeveloperMode.swift,
    /// which the test target does not compile); Notification.Name compares
    /// by raw value, so observers of either name see the post.
    static let bookmarksChangedName = Notification.Name("bearyBookmarksChanged")

    /// Live table key (entryId -> bookmarkedAt ms).
    static func key(accountId: Int) -> String {
        "beary.v2.bookmarks.-1"
    }

    /// Un-bookmark tombstone table key (entryId -> un-bookmarkedAt ms).
    static func removedKey(accountId: Int) -> String {
        "beary.v2.bookmarks.removed.-1"
    }

    /// That account's live table (display read): a corrupt table
    /// is quarantined and healed from last-good; unrecoverable
    /// reads as empty for display. Write paths use the strict
    /// read and abort instead of overwriting the whole table.
    static func bookmarks(accountId: Int) -> [String: Int] {
        strictTable(forKey: key(accountId: accountId)) ?? [:]
    }

    /// That account's tombstone table (display read, same guard).
    static func removedTable(accountId: Int) -> [String: Int] {
        strictTable(forKey: removedKey(accountId: accountId)) ?? [:]
    }

    /// Strict table read: absent key is a true empty table; a
    /// present value that is not a [String: Int] table is
    /// quarantined, then healed from the last-good copy when one
    /// exists; otherwise nil so the caller aborts its write
    /// instead of replacing the whole table from an empty read.
    private static func strictTable(forKey storeKey: String) -> [String: Int]? {
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: storeKey) else { return [:] }
        if let table = value as? [String: Int] { return table }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        if let backup = defaults.object(forKey: backupKey) as? [String: Int] {
            defaults.set(backup, forKey: storeKey)
            return backup
        }
        if defaults.object(forKey: backupKey) != nil {
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: backupKey)
        }
        return nil
    }

    /// Write both tables with the corruption guard: if either
    /// existing table is corrupt, quarantine it and abort the
    /// whole write; on success keep last-good copies of both.
    @discardableResult
    private static func saveTables(live: [String: Int], removed: [String: Int], accountId: Int) -> Bool {
        let liveKey = key(accountId: accountId)
        let removedStoreKey = removedKey(accountId: accountId)
        guard strictTable(forKey: liveKey) != nil,
              strictTable(forKey: removedStoreKey) != nil else { return false }
        UserDefaults.standard.set(live, forKey: liveKey)
        UserDefaults.standard.set(removed, forKey: removedStoreKey)
        UserDefaults.standard.set(live, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: liveKey))
        UserDefaults.standard.set(removed, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: removedStoreKey))
        return true
    }

    /// Flip the bookmark state (bookmark <-> un-bookmark), returning the new
    /// state. Un-bookmarking writes a tombstone (un-bookmark time in ms) so
    /// the other side's older bookmark loses the LWW; re-bookmarking clears
    /// the tombstone. Writes tables only — the caller posts
    /// .bearyBookmarksChanged.
    @discardableResult
    static func toggle(entryId: String, accountId: Int) -> Bool {
        guard !entryId.isEmpty else { return false }
        // Corrupt table with no last-good: abort the toggle and
        // report the pre-toggle state; the original table is
        // quarantined, not overwritten from an empty read.
        guard var table = strictTable(forKey: key(accountId: accountId)),
              var removed = strictTable(forKey: removedKey(accountId: accountId)) else {
            return bookmarks(accountId: accountId)[entryId] != nil
        }
        let now = Date.nowMs
        let bookmarked: Bool
        if table[entryId] != nil {
            table.removeValue(forKey: entryId)
            removed[entryId] = now
            bookmarked = false
        } else {
            table[entryId] = now
            removed.removeValue(forKey: entryId)
            bookmarked = true
        }
        guard saveTables(live: table, removed: removed, accountId: accountId) else {
            return bookmarks(accountId: accountId)[entryId] != nil
        }
        return bookmarked
    }

    /// This device's full bookmark set (live + tombstones), without the
    /// device-only filter.
    static func allRecords(accountId: Int) -> [BearyBookmarkSyncRecord] {
        var records: [BearyBookmarkSyncRecord] = []
        for (entryId, at) in bookmarks(accountId: accountId) {
            records.append(BearyBookmarkSyncRecord(entryId: entryId, bookmarkedAt: Int64(at), deleted: 0))
        }
        for (entryId, at) in removedTable(accountId: accountId) {
            records.append(BearyBookmarkSyncRecord(entryId: entryId, bookmarkedAt: Int64(at), deleted: 1))
        }
        return records
    }

    static func completeExportRecords(accountId: Int) -> [BearyBookmarkSyncRecord]? {
        func read(_ storeKey: String) -> [String: Int]? {
            let defaults = UserDefaults.standard
            guard let value = defaults.object(forKey: storeKey) else {
                return BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey) ? nil : [:]
            }
            return value as? [String: Int]
        }
        guard let live = read(key(accountId: accountId)),
              let removed = read(removedKey(accountId: accountId)) else { return nil }
        return live.map { BearyBookmarkSyncRecord(entryId: $0.key, bookmarkedAt: Int64($0.value), deleted: 0) }
            + removed.map { BearyBookmarkSyncRecord(entryId: $0.key, bookmarkedAt: Int64($0.value), deleted: 1) }
    }

    /// Sync set (live + tombstones) for the iCloud/LAN roads:
    /// “只留在这台手机” diaries produce no sync content — their bookmarks
    /// never leave this device. Entries the store cannot find (not synced
    /// here yet / deleted) are still sent; the peer stores them and the
    /// favorites list simply does not show them. A corrupt day file
    /// (loadEntries returns nil) fails closed: nothing is sent this round.
    /// Call on a sync/LAN queue (loadEntries reads disk synchronously).
    static func syncRecords(accountId: Int) -> [BearyBookmarkSyncRecord] {
        let all = allRecords(accountId: accountId)
        guard !all.isEmpty else { return [] }
        let ids = Set(all.map { $0.entryId })
        guard let entries = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: ids) else { return [] }
        let deviceOnlyIds = Entry.deviceOnlyIds(in: entries)
        guard !deviceOnlyIds.isEmpty else { return all }
        return all.filter { !deviceOnlyIds.contains($0.entryId) }
    }

    /// 游客收藏并入账号桶：游客 live＋墓碑全集按已有 LWW merge
    /// 并入（同 id 新者胜、同毫秒墓碑胜），示例篇收藏不并。
    /// 写回并回读核对后才清游客双表——清源防再登录别的账号时
    /// 串并；任一步对不上保留游客表、下次登录重试（幂等）。
    /// 无游客记录时空操作回 true。
    /// 单桶迁移：存量账号收藏双表并入单桶（LWW，墓碑同毫秒胜），源键不删。
    @discardableResult
    static func mergeLegacyBookmarks(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == BearyEntrySyncStore.localBucketAccountId { return true }
        // Target tables strict first: a display read would
        // quarantine a corrupt table and the later save guard
        // would see a missing key and let the merge overwrite.
        guard strictTable(forKey: key(accountId: BearyEntrySyncStore.localBucketAccountId)) != nil,
              strictTable(forKey: removedKey(accountId: BearyEntrySyncStore.localBucketAccountId)) != nil
        else { return false }
        // Source tables present but corrupt: abort the merge so
        // it retries later instead of treating them as empty and
        // marking the migration done (source values are kept).
        let sourceLiveValue = UserDefaults.standard.object(forKey: "beary.v2.bookmarks.\(sourceAccountId)")
        let sourceRemovedValue = UserDefaults.standard.object(forKey: "beary.v2.bookmarks.removed.\(sourceAccountId)")
        guard (sourceLiveValue == nil || sourceLiveValue as? [String: Int] != nil),
              (sourceRemovedValue == nil || sourceRemovedValue as? [String: Int] != nil) else { return false }
        let live = sourceLiveValue as? [String: Int] ?? [:]
        let removed = sourceRemovedValue as? [String: Int] ?? [:]
        var records: [BearyBookmarkSyncRecord] = []
        for (entryId, at) in live where !Entry.sampleEntryIds.contains(entryId) {
            records.append(BearyBookmarkSyncRecord(entryId: entryId, bookmarkedAt: Int64(at), deleted: 0))
        }
        for (entryId, at) in removed where !Entry.sampleEntryIds.contains(entryId) {
            records.append(BearyBookmarkSyncRecord(entryId: entryId, bookmarkedAt: Int64(at), deleted: 1))
        }
        guard !records.isEmpty else { return true }
        let merged = BearyBookmarkSyncRecord.merge(
            local: allRecords(accountId: BearyEntrySyncStore.localBucketAccountId), remote: records)
        var newLive: [String: Int] = [:]
        var newRemoved: [String: Int] = [:]
        for record in merged {
            if record.deleted == 0 { newLive[record.entryId] = Int(record.bookmarkedAt) }
            else { newRemoved[record.entryId] = Int(record.bookmarkedAt) }
        }
        guard saveTables(live: newLive, removed: newRemoved,
                         accountId: BearyEntrySyncStore.localBucketAccountId),
              bookmarks(accountId: BearyEntrySyncStore.localBucketAccountId) == newLive,
              removedTable(accountId: BearyEntrySyncStore.localBucketAccountId) == newRemoved else { return false }
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.bookmarksChangedName, object: nil)
        }
        return true
    }

    @discardableResult
    static func mergeGuestBookmarks(into accountId: Int) -> Bool {
        let guestAccountId = BearyEntrySyncStore.localBucketAccountId
        if accountId == guestAccountId { return true }
        guard accountId != guestAccountId else { return false }
        guard strictTable(forKey: key(accountId: accountId)) != nil,
              strictTable(forKey: removedKey(accountId: accountId)) != nil else { return false }
        let guestRecords = allRecords(accountId: guestAccountId)
            .filter { !Entry.sampleEntryIds.contains($0.entryId) }
        guard !guestRecords.isEmpty else { return true }
        let merged = BearyBookmarkSyncRecord.merge(
            local: allRecords(accountId: accountId), remote: guestRecords)
        var live: [String: Int] = [:]
        var removed: [String: Int] = [:]
        for record in merged {
            if record.deleted == 0 {
                live[record.entryId] = Int(record.bookmarkedAt)
            } else {
                removed[record.entryId] = Int(record.bookmarkedAt)
            }
        }
        guard saveTables(live: live, removed: removed, accountId: accountId),
              bookmarks(accountId: accountId) == live,
              removedTable(accountId: accountId) == removed else { return false }
        // 单桶后 guest 即活桶，不清源。
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.bookmarksChangedName, object: nil)
        }
        return true
    }

    /// Merge a peer's bookmark set into the local tables (LWW, see
    /// BearyBookmarkSyncRecord.merge): winners go to the live/tombstone
    /// tables; .bearyBookmarksChanged is posted (on the main thread) only
    /// when something changed. The peer's set is already filtered on its
    /// side (device-only never sent), so this merges as-is — a record only
    /// carries entryId + time, no diary content.
    @discardableResult
    static func applyRemote(_ remote: [BearyBookmarkSyncRecord], accountId: Int) -> Bool {
        // D24：入库前钳未来时间戳（合并算法不动）。
        let remote = remote.map { BearyClockClamp.bookmark($0) }
        // Local table corrupt with no last-good: abort this merge
        // round instead of rebuilding from empty + remote and
        // dropping local-only bookmarks and tombstones.
        guard strictTable(forKey: key(accountId: accountId)) != nil,
              strictTable(forKey: removedKey(accountId: accountId)) != nil else { return false }
        let merged = BearyBookmarkSyncRecord.merge(local: allRecords(accountId: accountId), remote: remote)
        let mergedMap = Dictionary(uniqueKeysWithValues: merged.map { ($0.entryId, $0) })
        let oldMap = Dictionary(uniqueKeysWithValues: allRecords(accountId: accountId).map { ($0.entryId, $0) })
        guard mergedMap != oldMap else { return false }
        var live: [String: Int] = [:]
        var removed: [String: Int] = [:]
        for record in merged {
            if record.deleted == 0 {
                live[record.entryId] = Int(record.bookmarkedAt)
            } else {
                removed[record.entryId] = Int(record.bookmarkedAt)
            }
        }
        guard saveTables(live: live, removed: removed, accountId: accountId) else { return false }
        DispatchQueue.main.async {
            BearyBroadcast.post(name: Self.bookmarksChangedName, object: nil)
        }
        return true
    }
}

// MARK: - 删除墓碑传播记录

/// 本地墓碑的传播待办（批1止血支3）：删除的唯一真相是本地回收站桶
/// （trash.json 里的条目＋日文件摘篇），同步路的推阶段每轮都从桶里
/// 重新导出待删集合——iCloud 推阶段删 zone 记录、WebDAV 推 trash
/// 文件并删 entries 文件、局域网对端拉取时 finalize 掉本机副本，
/// 都是持久重试，不需要服务端 PendingDelete。
/// 本表只记桶表达不了的三件事：
/// - delete：局域网对端还没收到显式 deleteEntry（对端离线时留着，
///   连上重试；无配对对端时由传播层清掉，桶本身仍是墓碑）；
/// - restore：恢复还没被远端确认（日记腿拉回集合含该 id 才清；
///   清掉前收尾把本机恢复篇当保留篇，不被 finalize 掉）；
/// - purge：彻底删除的永久墓碑（只记 id、无正文）：回收站条目
///   删掉后这是唯一能拦住远端旧副本复活、并让各路推阶段继续删
///   远端 entries／trash／zone 副本的记录，故不清（同收藏墓碑口径）。
/// 同一篇同时只记一种：后来的意图覆盖先前的（删→恢复→删），
/// purge 覆盖一切且不被 delete／restore 覆盖。
/// purge 值带时间戳与设备（2026-12-20 严重2）：`purge|<毫秒>|<设备id>`，
/// 只留本机／本地独有篇的 purge 记 `purge-local|...` 永不外发
/// （它从未出境，外发墓碑反而露存在）；旧版裸 `purge` 存量在
/// 首次读全集时播种补时间戳（补播时刻，本机设备）后写回。
/// 墓碑永不清理（Li 定）：本表无任何过期删除路径。
enum BearyTombstoneStore {

    enum Kind: String {
        case delete
        case restore
        case purge
    }

    private static let lock = NSLock()

    private static func key(accountId: Int) -> String {
        "beary.tombstone.pending.-1"
    }

    /// Display read: a corrupt table is quarantined and healed
    /// from last-good; unrecoverable reads as empty. Write paths
    /// use loadStrict and abort instead of overwriting the whole
    /// tombstone table (purge tombstones included) from empty.
    private static func load(accountId: Int) -> [String: String] {
        loadStrict(accountId: accountId) ?? [:]
    }

    private static func loadStrict(accountId: Int) -> [String: String]? {
        let storeKey = key(accountId: accountId)
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: storeKey) else { return [:] }
        if let table = value as? [String: String] { return table }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        if let backup = defaults.object(forKey: backupKey) as? [String: String] {
            defaults.set(backup, forKey: storeKey)
            return backup
        }
        if defaults.object(forKey: backupKey) != nil {
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: backupKey)
        }
        return nil
    }

    @discardableResult
    private static func save(accountId: Int, _ records: [String: String]) -> Bool {
        guard loadStrict(accountId: accountId) != nil else { return false }
        let storeKey = key(accountId: accountId)
        if records.isEmpty {
            UserDefaults.standard.removeObject(forKey: storeKey)
            UserDefaults.standard.removeObject(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey))
        } else {
            UserDefaults.standard.set(records, forKey: storeKey)
            UserDefaults.standard.set(records, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey))
        }
        return true
    }

    /// This device's stable id for tombstone diagnosis (own
    /// UUID, not the vendor id; survives in UserDefaults).
    static func deviceId() -> String {
        let key = "beary.device.id"
        if let existing = UserDefaults.standard.string(forKey: key),
           !existing.isEmpty {
            return existing
        }
        let created = UUID().uuidString
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    private static func purgeValue(purgedAt: Int64, deviceId: String,
                                   localOnly: Bool) -> String {
        "\(localOnly ? "purge-local" : "purge")|\(purgedAt)|\(deviceId)"
    }

    /// Parses any purge-shaped value (legacy bare `purge`
    /// included, timestamp 0 until seeded).
    private static func parsePurge(_ value: String) -> (purgedAt: Int64, deviceId: String, localOnly: Bool)? {
        if value == Kind.purge.rawValue { return (0, "", false) }
        let parts = value.split(separator: "|", maxSplits: 2).map(String.init)
        guard parts.count == 3, parts[0] == "purge" || parts[0] == "purge-local",
              let purgedAt = Int64(parts[1]) else { return nil }
        return (purgedAt, parts[2], parts[0] == "purge-local")
    }

    private static func kind(of value: String) -> Kind? {
        if parsePurge(value) != nil { return .purge }
        return Kind(rawValue: value)
    }

    static func record(_ kind: Kind, entryId: String, accountId: Int) {
        record(kind, entryId: entryId, accountId: accountId, localOnly: false)
    }

    /// `localOnly` only applies to purge: an explicitly device-only
    /// entry's tombstone stays local and is excluded from every sync
    /// set. Local origin is not a privacy flag. A later syncable
    /// purge of the same id upgrades the record.
    static func record(_ kind: Kind, entryId: String, accountId: Int,
                       localOnly: Bool) {
        guard !entryId.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        // 系统记录无用户重试：隔离完成后以恢复/真空表继续记，
        // 新墓碑不丢、原表在隔离键保留；隔离失败时 save 守卫
        // 仍会中止，不整表覆盖坏值。
        var records = load(accountId: accountId)
        if let existing = records[entryId], let parsed = parsePurge(existing) {
            if kind != .purge { return }
            if !parsed.localOnly || localOnly { return }
        }
        if kind == .purge {
            records[entryId] = purgeValue(
                purgedAt: Int64(Date.nowMs),
                deviceId: deviceId(), localOnly: localOnly)
        } else {
            records[entryId] = kind.rawValue
        }
        save(accountId: accountId, records)
    }

    enum PurgeRemovalOutcome {
        case removed
        case unchanged
        case uncertain
    }

    /// Called with the trash write lock held (trash -> tombstone lock order).
    /// A purge must have a readable committed resurrection barrier before
    /// its trash record can be removed. Never recover or overwrite a damaged
    /// table in this destructive path.
    static func withVerifiedPurge(accountId: Int, entryId: String, localOnly: Bool,
                                  allowLocalOnlyUpgrade: Bool = true,
                                  defaults: UserDefaults = .standard,
                                  confirmPersistence: (UserDefaults) -> Bool = { $0.synchronize() },
                                  removeTrash: () -> PurgeRemovalOutcome) -> Bool {
        guard !entryId.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        let storeKey = key(accountId: accountId)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        let priorPrimary = defaults.object(forKey: storeKey)
        let priorBackup = defaults.object(forKey: backupKey)
        func valid(_ table: [String: String]) -> Bool {
            table.allSatisfy { !$0.key.isEmpty && kind(of: $0.value) != nil }
        }
        var records: [String: String]
        if let priorPrimary {
            guard let table = priorPrimary as? [String: String], valid(table) else { return false }
            records = table
        } else {
            guard priorBackup == nil, !defaults.dictionaryRepresentation().keys.contains(where: {
                $0.hasPrefix(storeKey + ".corrupt-") || $0.hasPrefix(backupKey + ".corrupt-")
            }) else { return false }
            records = [:]
        }
        if let priorBackup {
            guard let backup = priorBackup as? [String: String], valid(backup) else { return false }
        }
        if let previous = records[entryId], let purge = parsePurge(previous) {
            // Do not reinterpret an existing syncable tombstone as private.
            guard !localOnly || purge.localOnly else { return false }
            // A remote request is never authority to publish a historical
            // device-local purge, even when the live/trash item is absent.
            if purge.localOnly && !localOnly && !allowLocalOnlyUpgrade { return false }
            if purge.localOnly != localOnly || purge.purgedAt <= 0 || purge.deviceId.isEmpty {
                records[entryId] = purgeValue(
                    purgedAt: purge.purgedAt > 0 ? purge.purgedAt : Int64(Date.nowMs),
                    deviceId: purge.deviceId.isEmpty ? deviceId() : purge.deviceId,
                    localOnly: localOnly)
            }
        } else {
            records[entryId] = purgeValue(purgedAt: Int64(Date.nowMs),
                                         deviceId: deviceId(), localOnly: localOnly)
        }
        func restorePrior() {
            if let priorPrimary { defaults.set(priorPrimary, forKey: storeKey) }
            else { defaults.removeObject(forKey: storeKey) }
            if let priorBackup { defaults.set(priorBackup, forKey: backupKey) }
            else { defaults.removeObject(forKey: backupKey) }
            _ = defaults.synchronize()
        }
        defaults.set(records, forKey: storeKey)
        defaults.set(records, forKey: backupKey)
        guard confirmPersistence(defaults),
              defaults.object(forKey: storeKey) as? [String: String] == records,
              defaults.object(forKey: backupKey) as? [String: String] == records else {
            restorePrior()
            return false
        }
        switch removeTrash() {
        case .removed:
            return true
        case .unchanged:
            // Exact raw values, including old local-only timestamps and device IDs.
            restorePrior()
            return false
        case .uncertain:
            // If the write may have committed, keep the resurrection barrier.
            // The caller must leave media intact and report failure.
            return false
        }
    }

    /// The full syncable purge set (local-only excluded).
    /// Legacy bare `purge` values are seeded with a timestamp
    /// and this device id on first read and written back, so
    /// every tombstone that leaves the device carries both.
    static func purgeRecords(accountId: Int) -> [BearyPurgeSyncRecord] {
        lock.lock()
        defer { lock.unlock() }
        var records = load(accountId: accountId)
        var seeded = false
        var result: [BearyPurgeSyncRecord] = []
        for (entryId, value) in records {
            guard let parsed = parsePurge(value), !parsed.localOnly else { continue }
            var purgedAt = parsed.purgedAt
            var device = parsed.deviceId
            if purgedAt <= 0 || device.isEmpty {
                if purgedAt <= 0 {
                    purgedAt = Int64(Date.nowMs)
                }
                if device.isEmpty { device = deviceId() }
                records[entryId] = purgeValue(
                    purgedAt: purgedAt, deviceId: device, localOnly: false)
                seeded = true
            }
            result.append(BearyPurgeSyncRecord(
                entryId: entryId, purgedAt: purgedAt, deviceId: device))
        }
        if seeded { save(accountId: accountId, records) }
        return result
    }

    /// Merges remote tombstones into the local table (union,
    /// earliest purge kept) and returns the ids that are new
    /// here, so the caller can delete the local copies —
    /// purge always wins over an offline edit. A local-only
    /// tombstone upgraded by a remote one counts as known
    /// (the entry is already gone locally).
    @discardableResult
    static func applyRemotePurges(_ remote: [BearyPurgeSyncRecord],
                                  accountId: Int) -> Set<String> {
        // D24：入库前钳未来时间戳（合并算法不动）。
        let remote = remote.map { BearyClockClamp.purge($0) }
        lock.lock()
        defer { lock.unlock() }
        var records = load(accountId: accountId)
        var newIds = Set<String>()
        for record in remote where !record.entryId.isEmpty {
            if let value = records[record.entryId],
               let parsed = parsePurge(value) {
                // purgedAt 0 是坏字段兜底的未知值，不当最早
                // 盖掉本地真实时间；deviceId 两边都空时填
                // 本机 id——`purge|<毫秒>|` 解析不出来，墓碑
                // 会整条消失。
                let localAt = parsed.purgedAt > 0 ? parsed.purgedAt : Int64.max
                let remoteAt = record.purgedAt > 0 ? record.purgedAt : Int64.max
                if remoteAt < localAt || parsed.localOnly {
                    let device = !record.deviceId.isEmpty
                        ? record.deviceId
                        : (parsed.deviceId.isEmpty
                            ? deviceId() : parsed.deviceId)
                    records[record.entryId] = purgeValue(
                        purgedAt: min(remoteAt, localAt) == Int64.max
                            ? 0 : min(remoteAt, localAt),
                        deviceId: device,
                        localOnly: false)
                }
                continue
            }
            records[record.entryId] = purgeValue(
                purgedAt: record.purgedAt,
                deviceId: record.deviceId.isEmpty
                    ? deviceId() : record.deviceId,
                localOnly: false)
            newIds.insert(record.entryId)
        }
        save(accountId: accountId, records)
        return newIds
    }

    /// 传播确认后清待办（purge 墓碑不清，见类型注释）。
    static func clear(_ kind: Kind, entryId: String, accountId: Int) {
        guard kind != .purge else { return }
        lock.lock()
        defer { lock.unlock() }
        var records = load(accountId: accountId)
        guard records[entryId] == kind.rawValue else { return }
        records.removeValue(forKey: entryId)
        save(accountId: accountId, records)
    }

    static func ids(_ kind: Kind, accountId: Int) -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return Set(load(accountId: accountId)
            .filter { Self.kind(of: $0.value) == kind }.keys)
    }

    /// Publication is not permitted to infer absence from a corrupt or
    /// backup-only tombstone table. Do not heal or mutate it on this path.
    static func publicationTombstonesAreClear(entryIds: Set<String>, accountId: Int,
                                             allowRestored: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let storeKey = key(accountId: accountId)
        let defaults = UserDefaults.standard
        guard let value = defaults.object(forKey: storeKey) else {
            return defaults.object(forKey: BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)) == nil
        }
        guard let records = value as? [String: String] else { return false }
        return entryIds.allSatisfy { id in
            guard let value = records[id] else { return true }
            return allowRestored && kind(of: value) == .restore
        }
    }

    static func records(accountId: Int) -> [String: Kind] {
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).compactMapValues { Self.kind(of: $0) }
    }

    /// 摘掉单条记录（彻底删除写盘失败回滚 purge 记录用）。
    static func remove(entryId: String, accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        var records = load(accountId: accountId)
        records.removeValue(forKey: entryId)
        save(accountId: accountId, records)
    }

    /// 整表清（单测隔离／账号数据清理用；生产删除路径不调）：
    /// 明确清理语义，连 last-good 与隔离副本一并清，防清完
    /// 又被自愈复活。
    static func clearAll(accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: key(accountId: accountId))
        BearyAuxStoreGuard.clearDefaultsGuard(forKey: key(accountId: accountId))
    }
}

/// Permanent revocation belongs to a transport instance, not a UI run ID.
/// A transient engine rebuild must not revoke this lifetime. New transports
/// get a fresh instance; an old reference never becomes active again.
final class BearyTransportLifetime: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var revoked = false

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !revoked
    }

    func revoke() {
        lock.lock()
        revoked = true
        lock.unlock()
    }

    /// Media publication already owns its own lock: never wait on lifetime here.
    func tryPerformIfActive<T>(_ action: () -> T) -> T? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        guard !revoked else { return nil }
        return action()
    }

    func performIfActive<T>(_ action: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard !revoked else { return nil }
        return action()
    }
}

protocol BearySyncTransport: AnyObject {

    /// Road this transport uses (routing + status display read this).
    var transportKind: BearySyncTransportKind { get }

    /// True when this transport can serve a sync round right now (LAN: a
    /// paired peer is connected; cloud: always true while logged in).
    var isAvailable: Bool { get }
    var lifecycle: BearyTransportLifetime? { get }
    var isLifecycleActive: Bool { get }

    // MARK: - Reads (same shapes as BearyAPI)

    /// Paged entry fetch. Mirrors BearyAPI.fetchEntries: limit is clamped
    /// 1...50 by the implementation; since and before are never sent together.
    func fetchEntries(
        scope: BearyAPI.Scope,
        limit: Int,
        before: Int?,
        beforeId: String?,
        since: Int?,
        sinceId: String?,
        vis: String?,
        forceRefresh: Bool,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    )

    /// Single entry. Mirrors BearyAPI.fetchEntry.
    func fetchEntry(id: String, completion: @escaping (Result<Entry, APIError>) -> Void)

    /// Trash page. Mirrors BearyAPI.fetchTrash (limit fixed at 50 server-side;
    /// before is the previous page's last deleted_at in milliseconds, as a string).
    func fetchTrash(before: String?, beforeId: String?, completion: @escaping (Result<TrashPage, APIError>) -> Void)

    // MARK: - Writes (same shapes as BearyAPI, BearyNativeCommon extension)

    /// Publish a diary entry. Parameter list mirrors BearyAPI.publishEntry
    /// one-for-one so a cloud adapter is a pass-through.
    /// imgDims: image key -> [width, height] measured at ingest
    /// (补修组C); transports store it on the entry so the image
    /// strip can size slots on first frame. Nil/empty = unknown.
    func publishEntry(
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        published: Int?,
        mentionedUserId: Int?,
        title: String?,
        clientReq: String,
        locationName: String?,
        locationDistrict: String?,
        locationLatitude: Double?,
        locationLongitude: Double?,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        temperature: Int?,
        liveVideos: [String: String]?,
        imgDims: [String: [Int]]?,
        visibility: String?,
        tags: [String]?,
        date: String?,
        timeZoneName: String?,
        video: EntryVideo?,
        publishQuote: Bool,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyPublishResult, APIError>) -> Void
    )

    /// Edit a published entry. Parameter list mirrors BearyAPI.updateEntry
    /// one-for-one.
    func updateEntry(
        id: String,
        content: String,
        images: [String],
        weather: String?,
        quoteId: String?,
        title: String?,
        mentionedUserId: Int?,
        clearMentioned: Bool,
        locationName: String?,
        locationDistrict: String?,
        clearLocationName: Bool,
        clearLocationDistrict: Bool,
        locationLatitude: Double?,
        locationLongitude: Double?,
        clearLocationCoords: Bool,
        locationCountry: String?,
        locationRegion: String?,
        locationCity: String?,
        locationStreet: String?,
        clearLocationDetail: Bool,
        temperature: Int?,
        liveVideos: [String: String]?,
        tags: [String]?,
        baselineUpdatedAt: Int?,
        force: Bool,
        silentImageSwap: Bool,
        video: EntryVideo?,
        clearVideo: Bool,
        completion: @escaping (Result<Void, APIError>) -> Void
    )

    /// Delete one entry (moves it to trash on the peer). Mirrors
    /// BearyAPI.deleteEntry.
    func deleteEntry(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    /// Permanently delete one trash item. Mirrors BearyAPI.purgeTrash.
    func purgeTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    /// Restore one trash item back to a live entry on the peer.
    /// No server mirror: the server road is dormant and restore is
    /// local-first; iCloud／WebDAV propagate a restore through the
    /// sync round's push phase, only the LAN road needs this op.
    func restoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void)

    // MARK: - Bookmarks

    /// One bookmark exchange: hand the transport this device's full bookmark
    /// set (live + tombstones, already filtered for device-only entries) and
    /// get back the other side's merged full set; the caller merges it
    /// locally with BearyBookmarkSyncStore.applyRemote. One round trip, no
    /// paging — bookmark sets are small.
    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void)

    // MARK: - Profile assets

    /// One profile-assets exchange (avatar／comment sets, see
    /// BearyProfileAssetsSync.swift): hand the transport this device's
    /// full set and get back the other side's merged full set; the
    /// caller merges it locally with BearyProfileAssetsStore.applyRemote.
    /// Missing media bytes are filled in inside the exchange by each
    /// road (iCloud CKAsset, LAN inline bytes for the avatar-sized
    /// asset, WebDAV media/<hash>) and land in the persistent
    /// small-asset directory before completion. One round trip.
    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void)

    // MARK: - Settings

    /// One settings exchange: hand the transport this device's
    /// whitelisted settings snapshot (BearySettingsSyncKeys.syncable
    /// only — device-bound and device-security keys never enter this
    /// leg) and get back the merged full set; the caller merges
    /// per-key last-write-wins with BearySettingsSyncMerge.plan.
    /// All four roads implement it (iCloud records, WebDAV／Dropbox
    /// settings.json, LAN opSyncSettings); the dormant server road
    /// inherits the loud-failure default.
    func syncSettings(_ local: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void)

    // MARK: - Drafts

    /// One draft exchange: hand the transport this device's full
    /// draft set (live records + delete tombstones) and get back
    /// the merged full set; the caller applies it with
    /// BearyDraftSync.applyExchangeResult. Per-id last-write-wins
    /// on updatedAt milliseconds, tombstone wins an exact tie.
    /// All four roads implement it; the dormant server road
    /// inherits the loud-failure default.
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void)

    // MARK: - Diary books

    /// One diary-book exchange: hand the transport this device's
    /// full set (books + assignments + cover bytes by hash, delete
    /// and unassign tombstones included) and get back the merged
    /// set; the caller applies it with
    /// BearyBookSync.applyExchangeResult. Per-id last-write-wins,
    /// tombstone wins an exact tie. All four roads implement it.
    func syncBooks(_ local: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void)

    // MARK: - Purge tombstones

    /// One purge-tombstone exchange: hand the transport this
    /// device's full syncable tombstone set and get back the
    /// merged full set; the caller merges it locally with
    /// BearyTombstoneStore.applyRemotePurges and deletes the
    /// local copies of newly tombstoned entries (purge always
    /// wins). Runs before the diary leg pushes anything, so an
    /// offline edit meeting a tombstone is deleted locally and
    /// never pushed back. Tombstones are never pruned.
    func syncPurges(_ local: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void)

    // MARK: - File attachments

    /// One attachment exchange: hand the transport this
    /// device's full attachment set (live + tombstones,
    /// device-only entries already filtered) and get back
    /// the merged full set; missing bytes are filled inside
    /// the exchange by each road (iCloud CKAsset, LAN media
    /// sessions by hash) and land in the entry attachment
    /// directories before completion. The caller applies
    /// the merged set with
    /// BearyDiaryAttachmentStore.applyRemoteAttachments.
    func syncAttachments(_ local: [BearyAttachmentSyncRecord], completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void)

    // MARK: - Custom templates

    /// One custom-template exchange: hand the transport this
    /// device's full template set (live + delete tombstones) and
    /// get back the merged full set; the caller applies it with
    /// BearyTemplateSync.applyExchangeResult. Per-id
    /// last-write-wins, tombstone wins an exact tie. iCloud and
    /// LAN implement it; the dormant server road inherits the
    /// loud-failure default.
    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<[BearyTemplateSyncRecord], APIError>) -> Void)

    // MARK: - Media

    /// Upload one image (plus optional thumbnail / live-video bytes) using the
    /// cloud base64 dataUrl contract. A LAN implementation decodes the dataUrl
    /// back to bytes and streams them raw; the caller never sees the difference.
    /// Returns the in-flight task when the transport has one (cloud), nil otherwise.
    @discardableResult
    func uploadImage(
        dataUrl: String,
        width: Int,
        height: Int,
        thumbDataUrl: String?,
        videoDataUrl: String?,
        fingerprint: String?,
        uploadProgress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    ) -> URLSessionDataTask?

    /// Upload media as raw bytes (LAN-native entry point). The transport chunks
    /// the bytes over the wire (init -> part -> complete) and resumes by offset;
    /// small media still goes through the same session so the wire path is one.
    func uploadMedia(
        data: Data,
        mimeType: String,
        width: Int,
        height: Int,
        thumbData: Data?,
        liveVideoData: Data?,
        fingerprint: String?,
        progress: ((Int64, Int64) -> Void)?,
        completion: @escaping (Result<BearyUploadResult, APIError>) -> Void
    )

    /// Upload a video file as raw bytes, streamed part by part from disk (the
    /// whole file is never loaded into memory). Mirrors
    /// posterData is the first-frame JPEG
    /// (<= 2MB) sent with init; onResumeState fires after every confirmed part
    /// so the caller can persist the resume state (killing the app mid-upload
    /// resumes from nextPartIndex instead of restarting); isCancelled is
    /// checked before every part.
    func uploadMediaFile(
        fileURL: URL,
        mimeType: String,
        duration: Int,
        width: Int,
        height: Int,
        fileSize: Int,
        posterData: Data,
        resume: BearyMediaResumeState,
        progress: @escaping (_ sentBytes: Int64, _ totalBytes: Int64) -> Void,
        onResumeState: @escaping (_ state: BearyMediaResumeState) -> Void,
        isCancelled: @escaping () -> Bool,
        completion: @escaping (Result<BearyMediaUploadSuccess, APIError>) -> Void
    )
}

// MARK: - Defaults shared by every transport

extension BearySyncTransport {
    var lifecycle: BearyTransportLifetime? { nil }
    var isLifecycleActive: Bool { lifecycle?.isActive ?? true }


    /// Default no-op for roads that do not sync bookmarks (server road):
    /// a syncBookmarks call on such a road always fails loudly instead of
    /// silently dropping the set, so the leg retries on a road that has it.
    func syncBookmarks(_ local: [BearyBookmarkSyncRecord], completion: @escaping (Result<[BearyBookmarkSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "bookmark sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync profile assets (server
    /// road): fail loudly instead of silently dropping the set, so the
    /// leg retries on a road that has it. iCloud／LAN／WebDAV all
    /// implement it for real.
    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "profile-assets sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync settings (server
    /// road): fail loudly instead of silently dropping the snapshot.
    func syncSettings(_ local: [BearySettingsSyncEntry], completion: @escaping (Result<[BearySettingsSyncEntry], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "settings sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync drafts (server
    /// road): fail loudly instead of silently dropping the set.
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "draft sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync diary books
    /// (server road): fail loudly instead of dropping the set.
    func syncBooks(_ local: BearyBookSyncSet, completion: @escaping (Result<BearyBookSyncSet, APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "book sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not exchange purge
    /// tombstones (server road): fail loudly instead of
    /// silently dropping the set.
    func syncPurges(_ local: [BearyPurgeSyncRecord], completion: @escaping (Result<[BearyPurgeSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "purge sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync attachments
    /// (server road): fail loudly instead of dropping the set.
    func syncAttachments(_ local: [BearyAttachmentSyncRecord], completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "attachment sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync templates
    /// (server road): fail loudly instead of silently dropping
    /// the set, so the leg retries on a road that has it.
    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<[BearyTemplateSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "template sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that propagate restore through the
    /// sync round (iCloud／WebDAV): fail loudly so the pending
    /// restore record stays until a diary round confirms it.
    func restoreTrash(id: String, completion: @escaping (Result<Void, APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "restoreTrash is not supported by this transport"]))))
    }

    /// fetchEntries with the same defaults as BearyAPI.fetchEntries, so call
    /// sites that only page (the sync loop) stay short.
    func fetchEntries(
        scope: BearyAPI.Scope,
        limit: Int = BearySyncTransportDefaults.pageLimit,
        before: Int? = nil,
        beforeId: String? = nil,
        completion: @escaping (Result<EntryList, APIError>) -> Void
    ) {
        fetchEntries(
            scope: scope, limit: limit, before: before, beforeId: beforeId,
            since: nil, sinceId: nil, vis: nil, forceRefresh: false,
            completion: completion
        )
    }
}

/// Named constants for the transport defaults above. Kept in one place so no
/// call site spells a bare page size.
enum BearySyncTransportDefaults {
    /// Sync pages fetch 50 entries at a time (same as the cloud sync loop).
    static let pageLimit = 50
}
