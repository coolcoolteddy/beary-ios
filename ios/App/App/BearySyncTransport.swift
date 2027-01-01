import CryptoKit
import Security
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
    case webDAV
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
/// One immutable UI projection of the existing local bookmark table.
/// The owner travels with the table so a delayed callback cannot present
/// another session's result, even if the underlying local bucket is shared.
struct BearyBookmarkProjection: Equatable {
    struct Owner: Equatable {
        let accountId: Int
        let sessionGeneration: Int
        let authEpoch: Int
    }

    let owner: Owner
    let live: [String: Int]

    func contains(_ entryId: String?) -> Bool {
        Self.contains(entryId, in: live)
    }

    static func contains(_ entryId: String?, in live: [String: Int]) -> Bool {
        guard let entryId, !entryId.isEmpty else { return false }
        return live[entryId] != nil
    }

    var orderedEntryIds: [String] {
        Self.orderedEntryIds(in: live)
    }

    static func orderedEntryIds(in live: [String: Int]) -> [String] {
        live.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.map { $0.key }
    }
}

/// Coalesce asynchronous favorites reads to the latest actual projection.
/// The UI may remove canceled rows immediately while disk reads are pending.
struct BearyBookmarkProjectionLoadGate {
    struct Request: Equatable {
        let sequence: Int
        let projection: BearyBookmarkProjection
    }

    struct Completion {
        let accepted: Bool
        let next: Request?
    }

    private var sequence = 0
    private var queued: BearyBookmarkProjection?
    private(set) var active: Request?

    mutating func request(_ projection: BearyBookmarkProjection) -> Request? {
        queued = projection
        guard active == nil else { return nil }
        return startQueued()
    }

    mutating func finish(_ request: Request, current: BearyBookmarkProjection) -> Completion? {
        guard active == request else { return nil }
        active = nil
        let accepted = request.projection == current && (queued == nil || queued == current)
        queued = accepted ? nil : current
        return Completion(accepted: accepted, next: startQueued())
    }

    private mutating func startQueued() -> Request? {
        guard let projection = queued else { return nil }
        queued = nil
        guard !projection.live.isEmpty else { return nil }
        sequence += 1
        let request = Request(sequence: sequence, projection: projection)
        active = request
        return request
    }
}

enum BearyBookmarkSyncStore {

    /// Notification name for bookmark changes. Same raw value as the
    /// app-only `.bearyBookmarksChanged` (defined in BearyDeveloperMode.swift,
    /// which the test target does not compile); Notification.Name compares
    /// by raw value, so observers of either name see the post.
    static let bookmarksChangedName = Notification.Name("bearyBookmarksChanged")

    /// The physical bookmark bucket is always -1. All read/merge/write
    /// operations, including repair and explicit clear, use this one lock.
    private static let stateLock = NSLock()
    private static var quarantinedDuringMutation = false
    // One generation for the physical -1 bucket, independent of login ID.
    private static var clearGeneration = UUID()

    static func remoteAdmission() -> UUID {
        withStateLock { clearGeneration }
    }

    static func remoteAdmissionIsCurrent(_ admission: UUID) -> Bool {
        withStateLock { admission == clearGeneration }
    }

    private static func withStateLock<T>(_ work: () -> T) -> T {
        stateLock.lock()
        let result = work()
        let notifyCorruption = quarantinedDuringMutation
        quarantinedDuringMutation = false
        stateLock.unlock()
        if notifyCorruption { BearyAuxStoreGuard.noteCorruption() }
        return result
    }

    @discardableResult
    private static func quarantineLocked(_ key: String) -> Bool {
        let defaults = UserDefaults.standard
        let stamp = Int(Date().timeIntervalSince1970)
        let isolated = quarantineVerifiedValue(key: key,
            read: { defaults.object(forKey: $0) },
            write: { key, value in
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }, makeDestination: { key + ".corrupt-\(stamp)-\(UUID().uuidString)" })
        if isolated { quarantinedDuringMutation = true }
        return isolated
    }

    /// Keep the original until its exact raw copy is independently readable.
    /// Failed isolation must never grant permission to overwrite the primary.
    static func quarantineVerifiedValue(key: String, read: (String) -> Any?,
                                        write: (String, Any?) -> Void,
                                        makeDestination: () -> String) -> Bool {
        guard let original = read(key) as? NSObject else { return false }
        for _ in 0..<3 {
            let destination = makeDestination()
            guard destination != key, read(destination) == nil else { continue }
            write(destination, original)
            guard let copied = read(destination) as? NSObject,
                  original.isEqual(copied),
                  let stillOriginal = read(key) as? NSObject,
                  original.isEqual(stillOriginal) else { return false }
            write(key, nil)
            return read(key) == nil
        }
        return false
    }

    private static func publishChange() {
        BearyBroadcast.post(name: bookmarksChangedName, object: nil)
    }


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
        withStateLock { strictTable(forKey: key(accountId: accountId)) ?? [:] }
    }

    /// That account's tombstone table (display read, same guard).
    static func removedTable(accountId: Int) -> [String: Int] {
        withStateLock { strictTable(forKey: removedKey(accountId: accountId)) ?? [:] }
    }

    /// Strict table read: absent key is a true empty table; a
    /// present value that is not a [String: Int] table is
    /// quarantined, then healed from the last-good copy when one
    /// exists; otherwise nil so the caller aborts its write
    /// instead of replacing the whole table from an empty read.
    private static func strictTable(forKey storeKey: String) -> [String: Int]? {
        guard !BearyPaths.restoreAdmission.blocked else { return nil }
        let defaults = UserDefaults.standard
        if let value = defaults.object(forKey: storeKey) {
            if let table = value as? [String: Int] { return table }
            guard quarantineLocked(storeKey), defaults.object(forKey: storeKey) == nil else { return nil }
        } else if !BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey) {
            return [:]
        }
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        if let backup = defaults.object(forKey: backupKey) as? [String: Int] {
            guard defaults.object(forKey: storeKey) == nil else { return nil }
            defaults.set(backup, forKey: storeKey)
            guard (defaults.object(forKey: storeKey) as? [String: Int]) == backup else { return nil }
            return backup
        }
        if defaults.object(forKey: backupKey) != nil {
            quarantineLocked(backupKey)
        }
        return nil
    }

    /// Write all four keys, verify the exact transaction, and restore the
    /// pre-commit snapshot if any readback differs. The caller holds the
    /// physical bucket lock; no observers can read an in-process half write.
    /// This is not a durable cross-process journal.
    private static func saveTables(live: [String: Int], removed: [String: Int], accountId: Int) -> Bool {
        guard !BearyPaths.restoreAdmission.blocked else { return false }
        let liveKey = key(accountId: accountId)
        let removedStoreKey = removedKey(accountId: accountId)
        guard strictTable(forKey: liveKey) != nil,
              strictTable(forKey: removedStoreKey) != nil else { return false }
        let defaults = UserDefaults.standard
        return publishVerifiedTables(
            desired: [(liveKey, live), (removedStoreKey, removed),
                      (BearyAuxStoreGuard.lastGoodKey(forKey: liveKey), live),
                      (BearyAuxStoreGuard.lastGoodKey(forKey: removedStoreKey), removed)],
            read: { defaults.object(forKey: $0) },
            write: { key, value in
                if let value { defaults.set(value, forKey: key) }
                else { defaults.removeObject(forKey: key) }
            }, onRollbackUnverified: { quarantinedDuringMutation = true })
    }

    /// Injected storage functions make publication/rollback testable without
    /// actual user defaults. Unknown old backup values are preserved raw.
    static func publishVerifiedTables(desired: [(String, [String: Int])],
                                      read: (String) -> Any?,
                                      write: (String, Any?) -> Void,
                                      onRollbackUnverified: () -> Void = {}) -> Bool {
        guard desired.count == 4, Set(desired.map { $0.0 }).count == 4 else { return false }
        let before = desired.map { read($0.0) }
        func sameRaw(_ lhs: Any?, _ rhs: Any?) -> Bool {
            if lhs == nil || rhs == nil { return lhs == nil && rhs == nil }
            guard let lhs = lhs as? NSObject else { return false }
            return lhs.isEqual(rhs)
        }
        func rollback() -> Bool {
            for (index, item) in desired.enumerated() { write(item.0, before[index]) }
            if !desired.enumerated().allSatisfy({ sameRaw(read($0.element.0), before[$0.offset]) }) {
                onRollbackUnverified()
            }
            return false
        }
        // Do not replace last-good copies before both primary tables verify.
        for (key, table) in desired.prefix(2) { write(key, table) }
        guard desired.prefix(2).allSatisfy({ (read($0.0) as? [String: Int]) == $0.1 }) else { return rollback() }
        for (key, table) in desired.dropFirst(2) { write(key, table) }
        guard desired.allSatisfy({ (read($0.0) as? [String: Int]) == $0.1 }) else { return rollback() }
        return true
    }

    /// Existing clear-device path only. Same physical live/removed keys and
    /// their existing recovery/quarantine suffixes, no new deletion scope.
    /// The whole-library caller publishes its usual post-clear notification.
    static func clearLocalBookmarkTables() -> Bool {
        withStateLock {
            // Invalidate admitted exchanges before touching either table.
            clearGeneration = UUID()
            let defaults = UserDefaults.standard
            let live = key(accountId: -1)
            let removed = removedKey(accountId: -1)
            let matches: (String) -> Bool = { value in
                value == live || value == removed || value.hasPrefix(live + ".") || value.hasPrefix(removed + ".")
            }
            for key in defaults.dictionaryRepresentation().keys where matches(key) {
                defaults.removeObject(forKey: key)
            }
            return !defaults.dictionaryRepresentation().keys.contains(where: matches)
        }
    }

    enum Mutation: Equatable {
        case unchanged(Bool)
        case changed(Bool)
        case failed
    }

    /// Explicit set is idempotent for a menu action whose label was captured
    /// before another local or remote change. Retain the established toggle
    /// and LWW tombstone semantics using the same exact write path.
    static func setBookmarked(entryId: String, accountId: Int, bookmarked: Bool,
                              admission: UUID? = nil, mayCommit: (() -> Bool)? = nil) -> Mutation {
        mutate(entryId: entryId, accountId: accountId, desired: bookmarked, admission: admission, mayCommit: mayCommit)
    }

    /// Command acknowledgements must never turn an unavailable display table
    /// into a false "not bookmarked". Verify both tables and clear admission
    /// under the same physical bucket lock as the actual write.
    static func confirmedBookmarkState(entryId: String, accountId: Int, admission: UUID,
                                       mayRead: () -> Bool) -> Bool? {
        withStateLock {
            guard admission == clearGeneration, mayRead(), !entryId.isEmpty,
                  let live = strictTable(forKey: key(accountId: accountId)),
                  let removed = strictTable(forKey: removedKey(accountId: accountId)),
                  mayRead() else { return nil }
            return confirmedLiveState(entryId: entryId, live: live, removed: removed)
        }
    }

    static func confirmedLiveState(entryId: String, live: [String: Int]?, removed: [String: Int]?) -> Bool? {
        guard !entryId.isEmpty, let live, let removed,
              live[entryId] == nil || removed[entryId] == nil else { return nil }
        return live[entryId] != nil
    }

    @discardableResult
    static func toggle(entryId: String, accountId: Int) -> Bool {
        guard !entryId.isEmpty else { return false }
        switch mutate(entryId: entryId, accountId: accountId, desired: nil) {
        case .changed(let bookmarked), .unchanged(let bookmarked): return bookmarked
        case .failed: return bookmarks(accountId: accountId)[entryId] != nil
        }
    }

    private static func mutate(entryId: String, accountId: Int, desired: Bool?,
                               admission: UUID? = nil, mayCommit: (() -> Bool)? = nil) -> Mutation {
        let result = withStateLock {
            guard admission == nil || admission == clearGeneration else { return Mutation.failed }
            return mutateLocked(entryId: entryId, accountId: accountId, desired: desired, mayCommit: mayCommit)
        }
        if case .changed = result { publishChange() }
        return result
    }

    private static func mutateLocked(entryId: String, accountId: Int, desired: Bool?,
                                     mayCommit: (() -> Bool)?) -> Mutation {
        guard mayCommit?() ?? true, !entryId.isEmpty,
              var table = strictTable(forKey: key(accountId: accountId)),
              var removed = strictTable(forKey: removedKey(accountId: accountId)) else { return .failed }
        let current = table[entryId] != nil
        let bookmarked = desired ?? !current
        guard current != bookmarked else { return .unchanged(current) }
        guard let now = nextLocalStamp(previous: table[entryId] ?? removed[entryId]) else { return .failed }
        if bookmarked {
            table[entryId] = now
            removed.removeValue(forKey: entryId)
        } else {
            table.removeValue(forKey: entryId)
            removed[entryId] = now
        }
        guard mayCommit?() ?? true,
              saveTables(live: table, removed: removed, accountId: accountId) else { return .failed }
        return .changed(bookmarked)
    }

    /// Keep local LWW versions distinct even for two actions in the same
    /// millisecond or after the device clock moves backwards.
    private static func nextLocalStamp(previous: Int?) -> Int? {
        guard let previous else { return Date.nowMs }
        guard previous < Int.max else { return nil }
        return max(Date.nowMs, previous + 1)
    }

    struct BatchReceipt: Equatable {
        let entryId: String
        let bookmarked: Bool
        let writtenAt: Int
    }

    /// An empty receipt is a successful no-op. A nil receipt means no
    /// verified transaction; never show a successful batch in that case.
    static func setBatchBookmarked(entryIds: [String], accountId: Int, bookmarked: Bool,
                                   admission: UUID, mayCommit: () -> Bool) -> [BatchReceipt]? {
        let result: [BatchReceipt]? = withStateLock {
            guard admission == clearGeneration, mayCommit(),
                  !entryIds.isEmpty, entryIds.allSatisfy({ !$0.isEmpty }),
                  var live = strictTable(forKey: key(accountId: accountId)),
                  var removed = strictTable(forKey: removedKey(accountId: accountId)) else { return nil }
            var receipts = [BatchReceipt]()
            for id in Set(entryIds).sorted() {
                guard let current = confirmedLiveState(entryId: id, live: live, removed: removed) else { return nil }
                guard current != bookmarked else { continue }
                guard let stamp = nextLocalStamp(previous: live[id] ?? removed[id]) else { return nil }
                if bookmarked {
                    live[id] = stamp
                    removed.removeValue(forKey: id)
                } else {
                    live.removeValue(forKey: id)
                    removed[id] = stamp
                }
                receipts.append(BatchReceipt(entryId: id, bookmarked: bookmarked, writtenAt: stamp))
            }
            guard mayCommit(), receipts.isEmpty || saveTables(live: live, removed: removed, accountId: accountId) else { return nil }
            return receipts
        }
        if let result, !result.isEmpty { publishChange() }
        return result
    }

    /// Reverse only the exact versions committed by this batch. Later
    /// local or remote changes are not undone. All eligible inverses share
    /// one verified transaction; report conflicts as (partial) failure.
    static func undoBatchBookmarks(_ receipts: [BatchReceipt], accountId: Int,
                                   admission: UUID, mayCommit: () -> Bool) -> Bool {
        let result: (allRestored: Bool, changed: Bool) = withStateLock {
            guard admission == clearGeneration, mayCommit(),
                  var live = strictTable(forKey: key(accountId: accountId)),
                  var removed = strictTable(forKey: removedKey(accountId: accountId)) else { return (false, false) }
            var allRestored = true
            var changed = false
            for receipt in receipts {
                let id = receipt.entryId
                guard confirmedLiveState(entryId: id, live: live, removed: removed) == receipt.bookmarked,
                      (receipt.bookmarked ? live[id] : removed[id]) == receipt.writtenAt else {
                    allRestored = false
                    continue
                }
                guard let stamp = nextLocalStamp(previous: receipt.writtenAt) else { return (false, false) }
                if receipt.bookmarked {
                    live.removeValue(forKey: id)
                    removed[id] = stamp
                } else {
                    live[id] = stamp
                    removed.removeValue(forKey: id)
                }
                changed = true
            }
            guard mayCommit(), !changed || saveTables(live: live, removed: removed, accountId: accountId) else { return (false, false) }
            return (allRestored, changed)
        }
        if result.changed { publishChange() }
        return result.allRestored
    }

    /// Atomic display/sync snapshot of both tables, not two unrelated reads.
    static func allRecords(accountId: Int) -> [BearyBookmarkSyncRecord] {
        withStateLock {
            let live = strictTable(forKey: key(accountId: accountId)) ?? [:]
            let removed = strictTable(forKey: removedKey(accountId: accountId)) ?? [:]
            return records(live: live, removed: removed)
        }
    }

    private static func records(live: [String: Int], removed: [String: Int]) -> [BearyBookmarkSyncRecord] {
        live.map { BearyBookmarkSyncRecord(entryId: $0.key, bookmarkedAt: Int64($0.value), deleted: 0) }
            + removed.map { BearyBookmarkSyncRecord(entryId: $0.key, bookmarkedAt: Int64($0.value), deleted: 1) }
    }

    static func completeExportRecords(accountId: Int) -> [BearyBookmarkSyncRecord]? {
        guard !BearyPaths.restoreAdmission.blocked else { return nil }
        return withStateLock {
            func read(_ storeKey: String) -> [String: Int]? {
                let defaults = UserDefaults.standard
                guard let value = defaults.object(forKey: storeKey) else {
                    return BearyAuxStoreGuard.hasExportRecoveryEvidence(forKey: storeKey) ? nil : [:]
                }
                return value as? [String: Int]
            }
            guard let live = read(key(accountId: accountId)),
                  let removed = read(removedKey(accountId: accountId)) else { return nil }
            return records(live: live, removed: removed)
        }
    }

    /// Sync set (live + tombstones) for the iCloud/LAN roads:
    /// “只留在这台手机” diaries produce no sync content — their bookmarks
    /// never leave this device, including after the diary moves to trash
    /// (shared exclusion set: live + trash + purge, see
    /// BearyEntrySync.syncExcludedEntryIds). Unknown owners remain local until verified. An unreadable archive
    /// fails closed: nothing is sent this round.
    /// Call on a sync/LAN queue (the exclusion set reads disk synchronously).
    static func syncRecords(accountId: Int) -> [BearyBookmarkSyncRecord] {
        syncRecordsIfReadable(accountId: accountId) ?? []
    }

    static func syncRecordsIfReadable(accountId: Int) -> [BearyBookmarkSyncRecord]? {
        let snapshot: [BearyBookmarkSyncRecord]? = withStateLock {
            guard let live = strictTable(forKey: key(accountId: accountId)),
                  let removed = strictTable(forKey: removedKey(accountId: accountId)) else { return nil }
            return records(live: live, removed: removed)
        }
        guard let all = snapshot else { return nil }
        guard !all.isEmpty else { return [] }
        guard let proof = BearyEntrySync.diaryAdmission(accountId: accountId) else { return nil }
        return all.filter { proof.permits(.bookmark, $0.entryId) }
    }

    static func compareDAVBookmarks(_ desired:[BearyBookmarkSyncRecord],prior:[BearyBookmarkSyncRecord],
                                    account:Int,authorized:() -> Bool) -> Bool {
        let result:MergeCommit = withStateLock {
            guard authorized(),let live = strictTable(forKey:key(accountId:account)),
                  let removed = strictTable(forKey:removedKey(accountId:account)) else { return .failed }
            let actual = records(live:live,removed:removed)
            for r in desired {
                let found = actual.filter { $0.entryId == r.entryId }
                guard found == [r] || found == prior.filter({ $0.entryId == r.entryId }) else { return .failed }
            }
            guard authorized() else { return .failed }
            return mergeRecordsLocked(desired,accountId:account)
        }
        switch result { case .failed:return false;case .changed:publishChange();case .unchanged:break }
        guard authorized(),let observed = syncRecordsIfReadable(accountId:account) else { return false }
        return desired.allSatisfy { observed.contains($0) }
    }
    private enum MergeCommit {
        case unchanged, changed, failed
    }

    /// Same physical table transaction for remote and migration ingestion.
    private static func mergeRecordsLocked(_ remote: [BearyBookmarkSyncRecord],
                                           accountId: Int) -> MergeCommit {
        guard let previousLive = strictTable(forKey: key(accountId: accountId)),
              let previousRemoved = strictTable(forKey: removedKey(accountId: accountId)) else { return .failed }
        guard !remote.isEmpty else { return .unchanged }
        let merged = BearyBookmarkSyncRecord.merge(
            local: records(live: previousLive, removed: previousRemoved), remote: remote)
        var live: [String: Int] = [:]
        var removed: [String: Int] = [:]
        for record in merged {
            if record.deleted == 0 { live[record.entryId] = Int(record.bookmarkedAt) }
            else { removed[record.entryId] = Int(record.bookmarkedAt) }
        }
        guard live != previousLive || removed != previousRemoved else { return .unchanged }
        return saveTables(live: live, removed: removed, accountId: accountId) ? .changed : .failed
    }

    /// Legacy account keys are read-only migration sources. Keep them intact
    /// on every path; only the verified central bucket may publish changes.
    @discardableResult
    static func mergeLegacyBookmarks(from sourceAccountId: Int) -> Bool {
        if sourceAccountId == BearyEntrySyncStore.localBucketAccountId { return true }
        let result: MergeCommit = withStateLock {
            let sourceLiveValue = UserDefaults.standard.object(forKey: "beary.v2.bookmarks.\(sourceAccountId)")
            let sourceRemovedValue = UserDefaults.standard.object(forKey: "beary.v2.bookmarks.removed.\(sourceAccountId)")
            guard (sourceLiveValue == nil || sourceLiveValue as? [String: Int] != nil),
                  (sourceRemovedValue == nil || sourceRemovedValue as? [String: Int] != nil) else { return .failed }
            let sourceRecords = records(live: sourceLiveValue as? [String: Int] ?? [:],
                                        removed: sourceRemovedValue as? [String: Int] ?? [:])
                .filter { !Entry.sampleEntryIds.contains($0.entryId) }
            return mergeRecordsLocked(sourceRecords, accountId: BearyEntrySyncStore.localBucketAccountId)
        }
        if case .changed = result { publishChange() }
        if case .failed = result { return false }
        return true
    }

    /// Single physical bucket: the guest records are already in the live
    /// bucket. Keep the existing merge and no source removal semantics.
    @discardableResult
    static func mergeGuestBookmarks(into accountId: Int) -> Bool {
        let guestAccountId = BearyEntrySyncStore.localBucketAccountId
        if accountId == guestAccountId { return true }
        let result: MergeCommit = withStateLock {
            guard let live = strictTable(forKey: key(accountId: guestAccountId)),
                  let removed = strictTable(forKey: removedKey(accountId: guestAccountId)) else { return .failed }
            let guest = records(live: live, removed: removed)
                .filter { !Entry.sampleEntryIds.contains($0.entryId) }
            return mergeRecordsLocked(guest, accountId: accountId)
        }
        if case .changed = result { publishChange() }
        if case .failed = result { return false }
        return true
    }

    enum RemoteMergeOutcome: Equatable {
        case unchanged, changed, failed, stale
    }

    /// A transport gate can hold its existing lifetime/peer permission for
    /// the short merge. Return before the broadcast so observers never run
    /// while the transport or physical table lock is held.
    typealias RemoteCommitGate = (() -> RemoteMergeOutcome) -> RemoteMergeOutcome?

    static func mergeRemote(_ remote: [BearyBookmarkSyncRecord], accountId: Int,
                            admission: UUID,
                            commitIfAuthorized: RemoteCommitGate? = nil) -> RemoteMergeOutcome {
        let clamped = remote.map { BearyClockClamp.bookmark($0) }
        let commit: () -> RemoteMergeOutcome = {
            withStateLock {
                guard admission == clearGeneration else { return .stale }
                switch mergeRecordsLocked(clamped, accountId: accountId) {
                case .changed: return .changed
                case .unchanged: return .unchanged
                case .failed: return .failed
                }
            }
        }
        let result: RemoteMergeOutcome
        if let commitIfAuthorized {
            result = commitIfAuthorized(commit) ?? .stale
        } else {
            result = commit()
        }
        if result == .changed { publishChange() }
        return result
    }

    /// Immediate ingestion compatibility (legacy import/test callers).
    /// In-flight exchanges must carry admission captured before sending.
    @discardableResult
    static func applyRemote(_ remote: [BearyBookmarkSyncRecord], accountId: Int) -> Bool {
        mergeRemote(remote, accountId: accountId, admission: remoteAdmission()) == .changed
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
    private static let peopleRevisionLock = NSLock()
    private static var peopleRevision = 0

    // Legacy .delete values do not carry a revision. Give only pending DAV
    // restores a durable nonce. Re-recording the same value retires it too.
    struct DAVDelete: Codable, Equatable {
        let account:Int
        let id:String
        let token:UUID
    }
    private static func davKey(_ account:Int,_ id:String) -> String {
        key(accountId:account)+".davRestore."+BearyCrypto.sha256Hex(Data(id.utf8))
    }
    private static func davTable(_ account:Int,_ defaults:UserDefaults) -> [String:String]? {
        let k = key(accountId:account),b = BearyAuxStoreGuard.lastGoodKey(forKey:k)
        guard !defaults.dictionaryRepresentation().keys.contains(where:{ $0.hasPrefix(k+".corrupt-") || $0.hasPrefix(b+".corrupt-") }) else { return nil }
        if defaults.object(forKey:k) == nil && defaults.object(forKey:b) == nil { return [:] }
        guard let a = defaults.object(forKey:k) as? [String:String],let copy = defaults.object(forKey:b) as? [String:String],a == copy,
              a.allSatisfy({ !$0.key.isEmpty && kind(of:$0.value) != nil }) else { return nil }
        return a
    }
    // A verified incoming trash row may establish a missing delete, never
    // promote an arbitrary existing trash row or replace restore/purge.
    static func establishDAVDelete(account:Int,id:String,revision:Int,authorized:() -> Bool,
                                   defaults:UserDefaults = .standard) -> Bool {
        guard lock.try() else { return false };defer { lock.unlock() }
        guard !id.isEmpty,currentPeopleExposureRevision() == revision,authorized(),
              var table = davTable(account,defaults) else { return false }
        if let existing = table[id] { return existing == Kind.delete.rawValue }
        let primary = key(accountId:account)
        table[id] = Kind.delete.rawValue
        defaults.removeObject(forKey:davKey(account,id))
        defaults.set(table,forKey:primary)
        defaults.set(table,forKey:BearyAuxStoreGuard.lastGoodKey(forKey:primary))
        notePeopleExposureChange()
        return defaults.synchronize() && davTable(account,defaults) == table && authorized()
    }
    static func captureDAVDelete(account:Int,id:String,revision:Int,defaults:UserDefaults = .standard) -> DAVDelete? {
        lock.lock();defer { lock.unlock() }
        guard !id.isEmpty,currentPeopleExposureRevision() == revision,davTable(account,defaults)?[id] == Kind.delete.rawValue else { return nil }
        let k = davKey(account,id),token = UUID()
        defaults.set(token.uuidString,forKey:k)
        guard defaults.synchronize(),defaults.string(forKey:k) == token.uuidString else { return nil }
        return DAVDelete(account:account,id:id,token:token)
    }
    // Caller holds the trash lock. The same lock as record, purge and clear
    // stays held from exact-kind validation through the physical operation.
    static func withDAVDelete(_ lease:DAVDelete,revision:Int,finish:Bool,allowCompleted:Bool = false,defaults:UserDefaults = .standard,
                              journal:DAVRestoreJournal? = nil,authorized:() -> Bool,apply:() -> Bool) -> Bool {
        guard lock.try() else { return false };defer { lock.unlock() }
        let k = davKey(lease.account,lease.id),token = lease.token.uuidString,done = "done-"+token
        let primary = key(accountId:lease.account),backup = BearyAuxStoreGuard.lastGoodKey(forKey:primary)
        guard currentPeopleExposureRevision() == revision,authorized(),journal == nil || journal?.binding.marker == lease,
              let phase = defaults.string(forKey:k),phase == token || phase == done else { return false }
        if !finish {
            guard phase == token,davTable(lease.account,defaults)?[lease.id] == Kind.delete.rawValue,
                  journal == nil || journal?.phase == .prepared else { return false }
            return authorized() && apply() && authorized()
        }
        // Only the transaction that verified the day and trash is allowed to
        // repair the primary/backup split. Preserve every unrelated key.
        func state() -> ([String:String],Bool,Bool)? {
            guard !defaults.dictionaryRepresentation().keys.contains(where:{ $0.hasPrefix(primary+".corrupt-") || $0.hasPrefix(backup+".corrupt-") }),
                  var a = defaults.object(forKey:primary) as? [String:String],
                  var b = defaults.object(forKey:backup) as? [String:String] else { return nil }
            let first = a.removeValue(forKey:lease.id),second = b.removeValue(forKey:lease.id)
            guard a == b,a.allSatisfy({ !$0.key.isEmpty && kind(of:$0.value) != nil }),
                  first == nil || first == Kind.delete.rawValue,second == nil || second == Kind.delete.rawValue else { return nil }
            return (a,first != nil,second != nil)
        }
        guard let (table,a,b) = state() else { return false }
        let repairing = allowCompleted && (journal?.phase?.rawValue ?? -1) >= DAVRestoreJournal.Phase.trash.rawValue
        if phase == done && (a || b) { return false }
        if phase == done && journal == nil { return allowCompleted && !a && !b && authorized() && apply() }
        guard (a && b && phase == token) || repairing,authorized(),apply(),authorized(),
              journal == nil || journal?.advance(.trash,authorized:authorized) == true else { return false }
        func mayWrite() -> Bool {
            guard authorized(),defaults.string(forKey:k) == phase,let (now,_,_) = state() else { return false }
            return now == table
        }
        guard mayWrite() else { return false }
        if a { defaults.set(table,forKey:primary);notePeopleExposureChange() }
        #if DEBUG
        if journal?.stop?(.primaryWrite) == true { return false }
        #endif
        guard defaults.synchronize(),defaults.object(forKey:primary) as? [String:String] == table,
              journal == nil || journal?.advance(.primary,authorized:authorized) == true,mayWrite() else { return false }
        if b { defaults.set(table,forKey:backup);notePeopleExposureChange() }
        #if DEBUG
        if journal?.stop?(.backupWrite) == true { return false }
        #endif
        guard defaults.synchronize(),davTable(lease.account,defaults) == table,
              journal == nil || journal?.advance(.backup,authorized:authorized) == true,mayWrite() else { return false }
        defaults.set(done,forKey:k)
        #if DEBUG
        if journal?.stop?(.tokenWrite) == true { return false }
        #endif
        guard defaults.synchronize(),davTable(lease.account,defaults) == table,defaults.string(forKey:k) == done,authorized() else { return false }
        return journal?.advance(.done,authorized:authorized) ?? true
    }
    static func currentPeopleExposureRevision() -> Int {
        peopleRevisionLock.withLock { peopleRevision }
    }

    /// External privacy publication fails closed if a tombstone read/write
    /// already owns this lock, rather than waiting for storage work on main.
    /// Real writers hold this same lock across primary/backup mutation, so
    /// a short admitted submission cannot race an unannounced table change.
    static func performIfPeopleExposureCurrent(_ expected: Int, onBusy: () -> Void = {},
                                               _ submission: () -> Void) -> Bool {
        guard lock.try() else { onBusy(); return false }
        defer { lock.unlock() }
        guard currentPeopleExposureRevision() == expected else { return false }
        submission()
        return true
    }

    // Separate revision lock avoids readers reentering the table lock from
    // a main-thread notification delivered while a storage transaction owns it.
    private static func notePeopleExposureChange() {
        peopleRevisionLock.withLock { peopleRevision += 1 }
        DispatchQueue.main.async {
            BearyBroadcast.post(name: .bearyPeoplePrivacySourcesDidChange)
        }
    }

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
        notePeopleExposureChange()
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        if let backup = defaults.object(forKey: backupKey) as? [String: String] {
            defaults.set(backup, forKey: storeKey)
            notePeopleExposureChange()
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
        notePeopleExposureChange()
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
            UserDefaults.standard.removeObject(forKey:davKey(accountId,entryId))
            records[entryId] = kind.rawValue
        }
        save(accountId: accountId, records)
    }

    enum PurgeRemovalOutcome {
        case registered
        case barrierOnly
        case removed
        case unchanged
        case uncertain
    }

    // Local companion to the terminal table. Never accepted from a replica.
    // Under the same lock, stage before publishing either copy of the barrier.
    private static func receiptKey(_ account: Int) -> String {
        key(accountId: account) + ".cleanup.v1"
    }

    private static func signingKey(create: Bool) -> SymmetricKey? {
        #if BEARY_HOSTLESS_RECEIPTS
        return HostlessReceiptKey.load(create: create)
        #else
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "beary.terminal.cleanup.v1",
            kSecAttrAccount as String: "local",
            kSecAttrSynchronizable as String: false
        ]
        var read = query
        read[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &value)
        if status == errSecSuccess, let data = value as? Data, data.count == 32 {
            return SymmetricKey(data: data)
        }
        guard status == errSecItemNotFound, create else { return nil }
        var add = query
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecValueData as String] = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { return nil }
        return signingKey(create: false)
        #endif
    }

    private static func proof(_ account: Int, _ id: String, _ barrier: String) -> Data {
        Data("cleanup-v1|\(account)|\(id.utf8.count)|\(id)|\(barrier)".utf8)
    }

    // An extension of the existing local cleanup receipt, not a transport
    // field. "|" cannot occur in a valid diary ID. Old readers ignore a
    // companion key (it has no corresponding raw tombstone).
    private static let liveSongPrefix = "live-song|"
    private static func liveSongKey(_ id: String) -> String { liveSongPrefix + id }

    private struct LiveSongReceipt: Codable, Equatable {
        let createdAt: Int
        let mac: Data
    }

    enum LiveSongCleanupProof { case absent, verified(Int), invalid }

    private static func liveSongProof(_ account: Int, _ id: String, _ barrier: String, _ createdAt: Int) -> Data {
        Data("cleanup-live-song-v1|\(account)|\(id.utf8.count)|\(id)|\(createdAt)|\(barrier)".utf8)
    }

    private static func receipts(_ account: Int) -> [String: Data]? {
        guard let raw = UserDefaults.standard.object(forKey: receiptKey(account)) else { return [:] }
        guard let table = raw as? [String: Data] else { return nil }
        // A downgraded reader may have acknowledged only the base receipt.
        // An orphan companion grants no cleanup and cannot block another purge.
        return table.filter { name, _ in
            !name.hasPrefix(liveSongPrefix) || table[String(name.dropFirst(liveSongPrefix.count))] != nil
        }
    }

    // Under the tombstone lock. Never synthesize a second witness from a fallback.
    private static func originals(_ account: Int) -> [String: String]? {
        let defaults = UserDefaults.standard
        let primaryKey = key(accountId: account)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: primaryKey)
        let first = defaults.object(forKey: primaryKey)
        let second = defaults.object(forKey: backupKey)
        guard !defaults.dictionaryRepresentation().keys.contains(where: {
            $0.hasPrefix(primaryKey + ".corrupt-") || $0.hasPrefix(backupKey + ".corrupt-")
        }) else { return nil }
        if first == nil && second == nil {
            return receipts(account)?.isEmpty == true ? [:] : nil
        }
        guard let primary = first as? [String: String], let copy = second as? [String: String],
              primary == copy, primary.allSatisfy({ !$0.key.isEmpty && kind(of: $0.value) != nil })
        else { return nil }
        return primary
    }

    private static func stage(_ ids: Set<String>, account: Int, records: [String: String], authorized: () -> Bool) -> Bool {
        guard !ids.isEmpty else { return true }
        guard let original = originals(account), var table = receipts(account), let secret = signingKey(create: table.isEmpty) else { return false }
        for id in ids {
            guard let raw = records[id], let parsed = parsePurge(raw),
                  parsed.purgedAt > 0, !parsed.deviceId.isEmpty else { return false }
            let bytes = proof(account, id, raw)
            if let old = table[id] {
                guard original[id] == raw, HMAC<SHA256>.isValidAuthenticationCode(old, authenticating: bytes, using: secret) else { return false }
            }
            table[id] = Data(HMAC<SHA256>.authenticationCode(for: bytes, using: secret))
        }
        guard authorized() else { return false }
        UserDefaults.standard.set(table, forKey: receiptKey(account))
        return receipts(account) == table
    }

    private static func verifiedLocked(_ account: Int) -> Set<String>? {
        guard let table = receipts(account) else { return nil }
        if table.isEmpty { return [] }
        let backup = BearyAuxStoreGuard.lastGoodKey(forKey: key(accountId: account))
        guard let secret = signingKey(create: false), let primary = originals(account),
              let copy = UserDefaults.standard.object(forKey: backup) as? [String: String] else { return nil }
        var result = Set<String>()
        for (id, mac) in table {
            guard !id.hasPrefix(liveSongPrefix),
                  let raw = primary[id], raw == copy[id], parsePurge(raw) != nil,
                  HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: proof(account, id, raw),
                                                        using: secret) else { continue }
            result.insert(id)
        }
        return result
    }

    // Read-only proof for ordinary backups. Never synthesize missing stamps
    // from a legacy or device-only purge, or from a healed display table.
    static func backupPurgeStamps(_ account: Int) -> [String: String]? {
        lock.lock()
        defer { lock.unlock() }
        guard let table = originals(account) else { return nil }
        return table.filter { _, raw in
            guard let mark = parsePurge(raw) else { return false }
            return !mark.localOnly && mark.purgedAt > 0 && !mark.deviceId.isEmpty
        }
    }

    // Called only with the strictly captured live owner still present,
    // after the original peer terminal barrier is durably read back.
    static func rememberLiveSongCleanup(_ id: String, account: Int, createdAt: Int, authorized: () -> Bool) -> Bool {
        guard BearyDiaryAttachmentStore.isValidSyncId(id), createdAt > 0 else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard authorized(), verifiedLocked(account)?.contains(id) == true,
              let raw = originals(account)?[id], let purge = parsePurge(raw), !purge.localOnly,
              let secret = signingKey(create: false), var table = receipts(account) else { return false }
        let name = liveSongKey(id)
        let bytes = liveSongProof(account, id, raw, createdAt)
        let receipt = LiveSongReceipt(createdAt: createdAt,
            mac: Data(HMAC<SHA256>.authenticationCode(for: bytes, using: secret)))
        if let existing = table[name] {
            guard let prior = try? JSONDecoder().decode(LiveSongReceipt.self, from: existing),
                  prior == receipt else { return false }
            // A prior attempt may have written but failed to synchronize.
            return authorized() && UserDefaults.standard.synchronize() && receipts(account) == table
        }
        guard let encoded = try? JSONEncoder().encode(receipt), authorized() else { return false }
        let prior = table
        table[name] = encoded
        let defaults = UserDefaults.standard
        defaults.set(table, forKey: receiptKey(account))
        if defaults.synchronize(), receipts(account) == table { return authorized() }
        defaults.set(prior, forKey: receiptKey(account))
        _ = defaults.synchronize()
        return false
    }

    static func liveSongCleanupProof(_ id: String, account: Int) -> LiveSongCleanupProof {
        lock.lock()
        defer { lock.unlock() }
        guard let table = receipts(account) else { return .invalid }
        guard let bytes = table[liveSongKey(id)] else { return .absent }
        guard verifiedLocked(account)?.contains(id) == true, let raw = originals(account)?[id],
              let purge = parsePurge(raw), !purge.localOnly, let secret = signingKey(create: false),
              let receipt = try? JSONDecoder().decode(LiveSongReceipt.self, from: bytes), receipt.createdAt > 0,
              HMAC<SHA256>.isValidAuthenticationCode(receipt.mac,
                  authenticating: liveSongProof(account, id, raw, receipt.createdAt), using: secret) else { return .invalid }
        return .verified(receipt.createdAt)
    }

    static func pendingCleanup(_ account: Int) -> Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        return verifiedLocked(account)
    }

    static func acknowledgeCleanup(_ id: String, account: Int, authorized: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard verifiedLocked(account)?.contains(id) == true, var table = receipts(account),
              table[id] != nil, authorized() else { return false }
        let prior = table
        table.removeValue(forKey: id)
        table.removeValue(forKey: liveSongKey(id))
        let defaults = UserDefaults.standard
        defaults.set(table, forKey: receiptKey(account))
        if defaults.synchronize(), receipts(account) == table { return true }
        defaults.set(prior, forKey: receiptKey(account))
        return false
    }

    /// Called with the trash write lock held (trash -> tombstone lock order).
    /// A purge must have a readable committed resurrection barrier before
    /// its trash record can be removed. Never recover or overwrite a damaged
    /// table in this destructive path.
    static func withVerifiedPurge(accountId: Int, entryId: String, localOnly: Bool,
                                  allowLocalOnlyUpgrade: Bool = true, retainCleanup: Bool = false, authorized: () -> Bool = { false },
                                  defaults: UserDefaults = .standard,
                                  confirmPersistence: (UserDefaults) -> Bool = { $0.synchronize() },
                                  remote: BearyPurgeSyncRecord? = nil,
                                  admitBarrier: () -> Bool = { true },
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
        if let remote {
            guard !localOnly,!allowLocalOnlyUpgrade,remote.entryId == entryId,
                  remote.purgedAt > 0,!remote.deviceId.isEmpty else { return false }
            if let prior = (priorPrimary as? [String:String])?[entryId],let old = parsePurge(prior),
               old.purgedAt > 0 && old.purgedAt < remote.purgedAt { return false }
            if let backup = priorBackup as? [String:String],backup != (priorPrimary as? [String:String]) { return false }
            records[entryId] = purgeValue(purgedAt:remote.purgedAt,deviceId:remote.deviceId,localOnly:false)
        }
        let oldProof = defaults.object(forKey: receiptKey(accountId))
        if retainCleanup {
            guard defaults === UserDefaults.standard,
                  stage([entryId], account: accountId, records: records, authorized: authorized) else { return false }
        }
        func restorePrior() {
            if retainCleanup { defaults.set(oldProof, forKey: receiptKey(accountId)) }
            if let priorPrimary { defaults.set(priorPrimary, forKey: storeKey) }
            else { defaults.removeObject(forKey: storeKey) }
            if let priorBackup { defaults.set(priorBackup, forKey: backupKey) }
            else { defaults.removeObject(forKey: backupKey) }
            _ = defaults.synchronize()
        }
        if retainCleanup && !authorized() {
            defaults.set(oldProof, forKey: receiptKey(accountId))
            return false
        }
        guard admitBarrier() else { return false }
        defaults.set(records, forKey: storeKey)
        defaults.set(records, forKey: backupKey)
        notePeopleExposureChange()
        guard confirmPersistence(defaults),
              defaults.object(forKey: storeKey) as? [String: String] == records,
              defaults.object(forKey: backupKey) as? [String: String] == records else {
            restorePrior()
            return false
        }
        switch removeTrash() {
        case .barrierOnly:
            return remote != nil
        case .registered, .removed:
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
    // DAV must retain the original remote stamp, including across retries.
    // No destructive callback is allowed while the tombstone lock is held.
    static func verifyDAVBarrier(_ record:BearyPurgeSyncRecord,account:Int,
                                 retaining:Set<String>,authorized:() -> Bool,
                                 defaults:UserDefaults = .standard,
                                 persist:(UserDefaults) -> Bool = { $0.synchronize() }) -> Bool {
        guard !retaining.contains(record.entryId),authorized(),record.purgedAt > 0,
              !record.deviceId.isEmpty,BearyClockClamp.purge(record) == record else { return false }
        return withVerifiedPurge(accountId:account,entryId:record.entryId,localOnly:false,
            allowLocalOnlyUpgrade:false,defaults:defaults,confirmPersistence:persist,remote:record,admitBarrier:authorized) {
                .barrierOnly
            } && authorized() && hasDAVBarrier(record,account:account,defaults:defaults)
    }

    static func hasDAVBarrier(_ record:BearyPurgeSyncRecord,account:Int,defaults:UserDefaults = .standard) -> Bool {
        lock.lock();defer { lock.unlock() }
        let primary = key(accountId:account),backup = BearyAuxStoreGuard.lastGoodKey(forKey:primary)
        guard let a = defaults.object(forKey:primary) as? [String:String],
              let b = defaults.object(forKey:backup) as? [String:String],a == b else { return false }
        return a[record.entryId] == purgeValue(purgedAt:record.purgedAt,deviceId:record.deviceId,localOnly:false)
    }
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
                                  accountId: Int, retaining: Set<String> = [], authorized: () -> Bool = { false }) -> Set<String> {
        // D24：入库前钳未来时间戳（合并算法不动）。
        let remote = remote.map { BearyClockClamp.purge($0) }
        lock.lock()
        defer { lock.unlock() }
        guard let issued = receipts(accountId), var records = originals(accountId) else { return [] }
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
                if issued[record.entryId] != nil { continue }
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
        guard stage(retaining, account: accountId, records: records, authorized: authorized) else { return [] }
        let defaults = UserDefaults.standard
        let primary = key(accountId: accountId)
        guard authorized() else {
            defaults.set(issued, forKey: receiptKey(accountId))
            return []
        }
        defaults.set(records, forKey: primary)
        defaults.set(records, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: primary))
        notePeopleExposureChange()
        return newIds
    }

    /// 传播确认后清待办（purge 墓碑不清，见类型注释）。
    static func clear(_ kind: Kind, entryId: String, accountId: Int) {
        guard kind != .purge else { return }
        lock.lock()
        defer { lock.unlock() }
        var records = load(accountId: accountId)
        guard records[entryId] == kind.rawValue else { return }
        UserDefaults.standard.removeObject(forKey:davKey(accountId,entryId))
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

    /// Read-only authoritative tombstone proof, no last-good recovery.
    /// Unknown values, damaged recovery evidence or a backup-only table
    /// are not permission to show a diary that may already be deleted.
    static func strictPeopleBlockedIds(accountId: Int, defaults: UserDefaults = .standard) -> Set<String>? {
        guard let records = strictBackupVoiceTombstones(accountId: accountId, defaults: defaults) else { return nil }
        return strictPeopleBlockedIds(in: records)
    }

    // Share one strict table read when an operation also needs to
    // distinguish purge, pending delete and pending restore.
    static func strictPeopleBlockedIds(in records: [String: Kind]) -> Set<String> {
        Set(records.filter { $0.value != .restore }.keys)
    }

    /// Strict current table: distinct deletion and purge are not interchangeable
    /// for a backup voice owner. Never heal a table during this proof.
    static func strictBackupVoiceTombstones(accountId: Int, defaults: UserDefaults = .standard) -> [String: Kind]? {
        lock.lock()
        defer { lock.unlock() }
        let storeKey = key(accountId: accountId)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: storeKey)
        func valid(_ table: [String: String]) -> Bool {
            table.allSatisfy { !$0.key.isEmpty && kind(of: $0.value) != nil }
        }
        // A healed primary does not establish what was lost in the
        // quarantined original. Keep the projection denied until resolved.
        guard !defaults.dictionaryRepresentation().keys.contains(where: {
            $0.hasPrefix(storeKey + ".corrupt-") || $0.hasPrefix(backupKey + ".corrupt-")
        }) else { return nil }
        guard let raw = defaults.object(forKey: storeKey) else {
            guard defaults.object(forKey: backupKey) == nil else { return nil }
            return [:]
        }
        guard let primary = raw as? [String: String], valid(primary) else { return nil }
        if let rawBackup = defaults.object(forKey: backupKey) {
            guard let backup = rawBackup as? [String: String], valid(backup), backup == primary else { return nil }
        }
        return primary.compactMapValues { kind(of: $0) }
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
        UserDefaults.standard.removeObject(forKey:davKey(accountId,entryId))
        records.removeValue(forKey: entryId)
        save(accountId: accountId, records)
    }

    /// 整表清（单测隔离／账号数据清理用；生产删除路径不调）：
    /// 明确清理语义，连 last-good 与隔离副本一并清，防清完
    /// 又被自愈复活。
    static func clearAll(accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        UserDefaults.standard.removeObject(forKey: receiptKey(accountId))
        let prefix = key(accountId:accountId)+".davRestore."
        for name in UserDefaults.standard.dictionaryRepresentation().keys where name.hasPrefix(prefix) { UserDefaults.standard.removeObject(forKey:name) }
        UserDefaults.standard.removeObject(forKey: key(accountId: accountId))
        BearyAuxStoreGuard.clearDefaultsGuard(forKey: key(accountId: accountId))
        notePeopleExposureChange()
    }
}

/// Permanent revocation belongs to a transport instance, not a UI run ID.
/// A transient engine rebuild must not revoke this lifetime. New transports
/// get a fresh instance; an old reference never becomes active again.
final class BearyTransportLifetime: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    // A read of the revocation bit can occur with a diary store lock held.
    // A commit may need that same store lock. Never wait for the commit
    // gate to read the bit; the state mutex never wraps a callback or I/O.
    private let stateLock = NSLock()
    private var revoked = false

    var isActive: Bool {
        stateLock.withLock { !revoked }
    }

    func revoke() {
        lock.lock()
        defer { lock.unlock() }
        stateLock.withLock { revoked = true }
    }

    /// Media publication already owns its own lock: never wait on lifetime here.
    func tryPerformIfActive<T>(_ action: () -> T) -> T? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        guard isActive else { return nil }
        return action()
    }

    func performIfActive<T>(_ action: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return nil }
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

    /// Admitted diary comments and comment media only.
    func syncProfileAssets(_ local: BearyProfileAssetsSet, completion: @escaping (Result<BearyProfileAssetsSet, APIError>) -> Void)

    // MARK: - Drafts

    /// One draft exchange: hand the transport this device's full
    /// draft set (live records + delete tombstones) and get back
    /// the merged full set; the caller applies it with
    /// BearyDraftSync.applyExchangeResult. Per-id last-write-wins
    /// on updatedAt milliseconds, tombstone wins an exact tie.
    /// All four roads implement it; the dormant server road
    /// inherits the loud-failure default.
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void)
    func syncDraftsWithReceipt(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<BearyDraftExchangeReceipt, APIError>) -> Void)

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
    func syncAttachments(_ inventory: BearyDiaryAttachmentStore.TransportInventory, completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void)

    // MARK: - Custom templates

    /// One custom-template exchange: hand the transport this
    /// device's full template set (live + delete tombstones) and
    /// get back the merged full set; the caller applies it with
    /// BearyTemplateSync.applyExchangeResult. Per-id
    /// last-write-wins, tombstone wins an exact tie. iCloud and
    /// LAN implement it; the dormant server road inherits the
    /// loud-failure default.
    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<BearyTemplateSyncExchange, APIError>) -> Void)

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

    /// Default no-op for roads that do not sync drafts (server
    /// road): fail loudly instead of silently dropping the set.
    func syncDrafts(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<[BearyDraftSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "draft sync is not supported by this transport"]))))
    }

    /// The legacy merged reply is only a projection, not a durable remote ACK.
    func syncDraftsWithReceipt(_ local: [BearyDraftSyncRecord], completion: @escaping (Result<BearyDraftExchangeReceipt, APIError>) -> Void) {
        syncDrafts(local) { result in completion(result.map { BearyDraftExchangeReceipt.unproven($0) }) }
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
    func syncAttachments(_ inventory: BearyDiaryAttachmentStore.TransportInventory, completion: @escaping (Result<[BearyAttachmentSyncRecord], APIError>) -> Void) {
        completion(.failure(.network(NSError(domain: "BearySyncTransport", code: 0, userInfo: [NSLocalizedDescriptionKey: "attachment sync is not supported by this transport"]))))
    }

    /// Default no-op for roads that do not sync templates
    /// (server road): fail loudly instead of silently dropping
    /// the set, so the leg retries on a road that has it.
    func syncTemplates(_ local: [BearyTemplateSyncRecord], completion: @escaping (Result<BearyTemplateSyncExchange, APIError>) -> Void) {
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
