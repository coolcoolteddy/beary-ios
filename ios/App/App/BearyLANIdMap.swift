import Foundation

// ===== Placeholder id mapping (lan-<uuid> / legacy dav-<uuid>) =====
//
// ID-MAPPING RULE (the whole contract, in one place):
//
// A placeholder id (`lan-<uuid>`, formerly also `dav-<uuid>`) is a
// peer-local placeholder, never a cloud id. The durable identity of a
// placeholder-published entry is its publish `client_req` (the same
// dedup key the cloud publish uses: one client_req is idempotent, the
// server answers `deduped: true` with the one cloud id when the same
// entry goes up twice).
//
// - The placeholder id is DETERMINISTIC in the client_req: prefix + the
//   first 32 hex chars of SHA-256(client_req), formatted as a UUID
//   (8-4-4-4-12). The same publish therefore gets the same placeholder
//   id on every peer, and a retried publish upserts instead of
//   duplicating. A publish with no client_req (never happens on the LAN
//   publish path, which always sends one) falls back to a random UUID.
// - The RECEIVING peer records placeholderId -> clientReq when it serves
//   a LAN publish (BearyLANLocalStoreServer.servePublishEntry); the
//   SENDING peer records the same pair when the publish reply comes back
//   (BearyPublishCenter.runPost). Either side can therefore reconcile.
// - Reconciliation (BearyLANReconciler, after a successful CLOUD diary
//   round): each still-unmapped local lan entry is re-published to the
//   cloud with its ORIGINAL client_req. The cloud dedupes, returns one
//   cloud id, and the device records lanId -> cloudId and rewrites the
//   local entry id to the cloud id. If the peer already pushed the same
//   entry, the second publish returns the same cloud id with
//   `deduped: true` — no duplicate entry is ever created.
// - While an entry is still lan-local, a CLOUD finish must not drop it:
//   BearyEntrySync preserves local lan entries across cloud finalize
//   (re-inserted after verify, marker count maintained by saveDay), and a
//   LAN fetch rewrites any lan id that already maps to a cloud id before
//   merging (see resolvedEntries), so a peer's stale lan copy never
//   duplicates the cloud copy.
// - LAN never arbitrates on device clocks: conflict resolution stays the
//   existing newest-wins + loser-to-snapshot merge, and the cloud
//   timestamp is final. This map only translates ids, it never decides
//   which version wins.
//
// One parameterized core (prefix + file name) serves both maps
// (2026-12-20 收口第5项：原 BearyLANIdMap / BearyWebDAVIdMap 双胞胎
// 合并）。WebDAV 写侧已随 #3931 删除路线退役，只剩读侧 resolved*
// 处理旧 dav 副本（见 BearyWebDAVIdMap.swift 的退役条件）。
//
// Storage: one small JSON file per account, next to the diary sync bucket
// (purged with the account). No Keychain: placeholder ids and
// client_reqs are not secrets, and the map is useless without the entry
// bodies beside it.

/// Parameterized placeholder-id map: prefix + on-disk file name are the
/// only differences between the LAN map and the legacy WebDAV map.
final class BearyPlaceholderIdMap {

    /// Prefix every placeholder id of this map carries (`lan-` / `dav-`).
    let prefix: String
    private let fileName: String
    private let lock = NSLock()

    init(prefix: String, fileName: String) {
        self.prefix = prefix
        self.fileName = fileName
    }

    /// Hex chars taken from SHA-256(clientReq) to build the deterministic id.
    private static let deterministicHexLength = 32

    /// UUID group lengths for the 8-4-4-4-12 layout of the deterministic id.
    private static let uuidGroupLengths = [8, 4, 4, 4, 12]

    /// True when this id was assigned by this map's road (never send it to
    /// the cloud as-is; reconcile it first).
    func isPlaceholderId(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return id.hasPrefix(prefix)
    }

    /// The placeholder id for a publish: deterministic in the client_req
    /// when one is present, a random UUID otherwise.
    func placeholderId(forClientReq clientReq: String?) -> String {
        guard let clientReq, !clientReq.isEmpty else {
            return prefix + UUID().uuidString
        }
        let hex = BearyCrypto.sha256Hex(clientReq)
        let head = String(hex.prefix(Self.deterministicHexLength))
        var groups: [String] = []
        var start = head.startIndex
        for length in Self.uuidGroupLengths {
            let end = head.index(start, offsetBy: length)
            groups.append(String(head[start..<end]))
            start = end
        }
        return prefix + groups.joined(separator: "-")
    }

    // MARK: - Persistent map (placeholderId -> clientReq, -> cloudId)

    /// One account's map. Codable as plain JSON; small enough to rewrite
    /// whole. On-disk keys: the two legacy spellings (…ByLanId in
    /// lan_id_map.json, …ByDavId in webdav_id_map.json) both decode;
    /// encoding writes both spellings with the same values so an older
    /// build reading either file still sees its keys (unknown keys are
    /// ignored by the synthesized legacy decoder).
    struct Record: Codable {
        var clientReqByPlaceholderId: [String: String] = [:]
        var cloudIdByPlaceholderId: [String: String] = [:]

        private enum CodingKeys: String, CodingKey {
            case clientReqByLanId
            case cloudIdByLanId
            case clientReqByDavId
            case cloudIdByDavId
        }

        init() {}

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            clientReqByPlaceholderId =
                try container.decodeIfPresent([String: String].self, forKey: .clientReqByLanId)
                ?? container.decodeIfPresent([String: String].self, forKey: .clientReqByDavId)
                ?? [:]
            cloudIdByPlaceholderId =
                try container.decodeIfPresent([String: String].self, forKey: .cloudIdByLanId)
                ?? container.decodeIfPresent([String: String].self, forKey: .cloudIdByDavId)
                ?? [:]
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(clientReqByPlaceholderId, forKey: .clientReqByLanId)
            try container.encode(cloudIdByPlaceholderId, forKey: .cloudIdByLanId)
            try container.encode(clientReqByPlaceholderId, forKey: .clientReqByDavId)
            try container.encode(cloudIdByPlaceholderId, forKey: .cloudIdByDavId)
        }
    }

    private func fileURL(accountId: Int) -> URL? {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent(fileName)
    }

    func load(accountId: Int) -> Record {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data) else {
            return Record()
        }
        return record
    }

    @discardableResult
    func save(accountId: Int, record: Record) -> Bool {
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(record, encoder: JSONEncoder()) else { return false }
        do {
            try FileManager.ensureDirectory(at: url.deletingLastPathComponent())
            try data.writeAtomically(to: url)
            return true
        } catch {
            return false
        }
    }

    /// Records a publish: this placeholder id stands for this client_req.
    /// No-op when either side is missing (a random-UUID fallback id has no
    /// durable identity to record).
    func notePublished(accountId: Int, placeholderId: String, clientReq: String?) {
        guard isPlaceholderId(placeholderId), let clientReq, !clientReq.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.clientReqByPlaceholderId[placeholderId] = clientReq
        _ = save(accountId: accountId, record: record)
    }

    /// Records a successful reconciliation: this placeholder id is now
    /// this cloud id.
    func noteCloudId(accountId: Int, placeholderId: String, cloudId: String) {
        guard isPlaceholderId(placeholderId), !cloudId.isEmpty, !isPlaceholderId(cloudId) else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.cloudIdByPlaceholderId[placeholderId] = cloudId
        _ = save(accountId: accountId, record: record)
    }

    /// The cloud id a placeholder id already reconciled to (nil = still
    /// placeholder-local).
    func cloudId(forPlaceholderId placeholderId: String, accountId: Int) -> String? {
        guard isPlaceholderId(placeholderId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByPlaceholderId[placeholderId]
    }

    /// The client_req a placeholder id stands for (nil = unknown, cannot
    /// reconcile).
    func clientReq(forPlaceholderId placeholderId: String, accountId: Int) -> String? {
        guard isPlaceholderId(placeholderId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).clientReqByPlaceholderId[placeholderId]
    }

    /// Reverse lookup: the placeholder id that reconciled to this cloud
    /// id, if any.
    func placeholderId(forCloudId cloudId: String, accountId: Int) -> String? {
        guard !cloudId.isEmpty, !isPlaceholderId(cloudId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByPlaceholderId.first(where: { $0.value == cloudId })?.key
    }

    // MARK: - Local placeholder entries

    /// Day-file suffix (day files are `<YYYY-MM-DD>.json`).
    private static let dayFileSuffix = ".json"
    /// A day key is exactly ten chars (`YYYY-MM-DD`).
    private static let dayKeyLength = 10

    /// Every entry in this account's local archive that still carries a
    /// placeholder id of this map. Reads day files directly (no
    /// completion-marker requirement: a partial archive left by an
    /// interrupted round still holds entries worth reconciling). Used by
    /// the preservation step and the reconciler; never by the merge path
    /// itself.
    func localPlaceholderEntries(accountId: Int) -> [Entry] {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return [] }
        let names = FileManager.default.fileNames(in: dir)
        var out: [Entry] = []
        for name in names where name.hasSuffix(Self.dayFileSuffix) {
            let dayKey = String(name.dropLast(Self.dayFileSuffix.count))
            guard dayKey.count == Self.dayKeyLength else { continue }
            guard let entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            out.append(contentsOf: entries.filter { isPlaceholderId($0.id) })
        }
        return out
    }

    // MARK: - Id resolution at merge time

    /// Rewrites one fetched entry's id when its placeholder id already has
    /// a cloud id. Entries without a mapping pass through untouched.
    func resolvedEntry(_ entry: Entry, accountId: Int) -> Entry {
        guard let id = entry.id, isPlaceholderId(id),
              let cloudId = cloudId(forPlaceholderId: id, accountId: accountId) else {
            return entry
        }
        var resolved = entry
        resolved.id = cloudId
        return resolved
    }

    /// Same as resolvedEntry, for a whole fetched page. Call on fetched
    /// entries before groupByDay/mergeDayPage so a peer's stale
    /// placeholder copy merges onto the cloud id instead of duplicating it.
    func resolvedEntries(_ entries: [Entry], accountId: Int) -> [Entry] {
        return entries.map { resolvedEntry($0, accountId: accountId) }
    }

    /// Same as resolvedEntry, for trash items (id is a var on TrashItem).
    func resolvedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        return items.map { item in
            guard isPlaceholderId(item.id),
                  let cloudId = cloudId(forPlaceholderId: item.id, accountId: accountId) else {
                return item
            }
            var resolved = item
            if resolved.entrySnapshot?.id == item.id { resolved.entrySnapshot?.id = cloudId }
            resolved.id = cloudId
            return resolved
        }
    }
}

/// LAN facade over the shared core (prefix `lan-`, lan_id_map.json).
/// Call sites keep the LAN names; the contract lives in the core header.
enum BearyLANIdMap {

    private static let core = BearyPlaceholderIdMap(prefix: "lan-", fileName: "lan_id_map.json")

    /// Prefix every LAN-assigned entry id carries.
    static let lanPrefix = "lan-"

    typealias Record = BearyPlaceholderIdMap.Record

    static func isLanId(_ id: String?) -> Bool { core.isPlaceholderId(id) }

    static func lanId(forClientReq clientReq: String?) -> String {
        core.placeholderId(forClientReq: clientReq)
    }

    static func load(accountId: Int) -> Record { core.load(accountId: accountId) }

    @discardableResult
    static func save(accountId: Int, record: Record) -> Bool {
        core.save(accountId: accountId, record: record)
    }

    static func notePublished(accountId: Int, lanId: String, clientReq: String?) {
        core.notePublished(accountId: accountId, placeholderId: lanId, clientReq: clientReq)
    }

    static func noteCloudId(accountId: Int, lanId: String, cloudId: String) {
        core.noteCloudId(accountId: accountId, placeholderId: lanId, cloudId: cloudId)
    }

    static func cloudId(forLanId lanId: String, accountId: Int) -> String? {
        core.cloudId(forPlaceholderId: lanId, accountId: accountId)
    }

    static func clientReq(forLanId lanId: String, accountId: Int) -> String? {
        core.clientReq(forPlaceholderId: lanId, accountId: accountId)
    }

    static func lanId(forCloudId cloudId: String, accountId: Int) -> String? {
        core.placeholderId(forCloudId: cloudId, accountId: accountId)
    }

    static func localLanEntries(accountId: Int) -> [Entry] {
        core.localPlaceholderEntries(accountId: accountId)
    }

    static func resolvedEntry(_ entry: Entry, accountId: Int) -> Entry {
        core.resolvedEntry(entry, accountId: accountId)
    }

    static func resolvedEntries(_ entries: [Entry], accountId: Int) -> [Entry] {
        core.resolvedEntries(entries, accountId: accountId)
    }

    static func resolvedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        core.resolvedTrashItems(items, accountId: accountId)
    }
}
