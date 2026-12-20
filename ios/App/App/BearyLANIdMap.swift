import Foundation

// ===== LAN sync piece 2: lan-<uuid> id mapping =====
//
// ID-MAPPING RULE (the whole contract, in one place):
//
// A `lan-<uuid>` id is a peer-local placeholder, never a cloud id. The
// durable identity of a LAN-published entry is its publish `client_req`
// (the same dedup key the cloud publish uses: one client_req is idempotent,
// the server answers `deduped: true` with the one cloud id when the same
// entry goes up twice).
//
// - The lan id is DETERMINISTIC in the client_req: `lan-` + the first 32
//   hex chars of SHA-256(client_req), formatted as a UUID (8-4-4-4-12).
//   The same publish therefore gets the same lan id on every peer, and a
//   retried LAN publish upserts instead of duplicating. A publish with no
//   client_req (never happens on the LAN publish path, which always sends
//   one) falls back to a random UUID, as piece 1 did.
// - The RECEIVING peer records lanId -> clientReq when it serves a LAN
//   publish (BearyLANLocalStoreServer.servePublishEntry); the SENDING peer
//   records the same pair when the publish reply comes back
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
// Storage: one small JSON file per account, next to the diary sync bucket
// (purged with the account). No Keychain: lan ids and client_reqs are not
// secrets, and the map is useless without the entry bodies beside it.

enum BearyLANIdMap {

    /// Prefix every LAN-assigned entry id carries.
    static let lanPrefix = "lan-"

    /// Hex chars taken from SHA-256(clientReq) to build the deterministic id.
    private static let deterministicHexLength = 32

    /// UUID group lengths for the 8-4-4-4-12 layout of the deterministic id.
    private static let uuidGroupLengths = [8, 4, 4, 4, 12]

    /// True when this id was assigned by a LAN peer (never send it to the
    /// cloud as-is; reconcile it first).
    static func isLanId(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return id.hasPrefix(lanPrefix)
    }

    /// The lan id for a publish: deterministic in the client_req when one is
    /// present, a random UUID otherwise (piece-1 behaviour for the no-req
    /// case, which the LAN publish path never hits).
    static func lanId(forClientReq clientReq: String?) -> String {
        guard let clientReq, !clientReq.isEmpty else {
            return lanPrefix + UUID().uuidString
        }
        let hex = BearyCrypto.sha256Hex(clientReq)
        let head = String(hex.prefix(deterministicHexLength))
        var groups: [String] = []
        var start = head.startIndex
        for length in uuidGroupLengths {
            let end = head.index(start, offsetBy: length)
            groups.append(String(head[start..<end]))
            start = end
        }
        return lanPrefix + groups.joined(separator: "-")
    }

    // MARK: - Persistent map (lanId -> clientReq, lanId -> cloudId)

    /// One account's map. Codable as plain JSON; small enough to rewrite whole.
    struct Record: Codable {
        var clientReqByLanId: [String: String] = [:]
        var cloudIdByLanId: [String: String] = [:]
    }

    private static let fileName = "lan_id_map.json"
    private static let lock = NSLock()

    private static func fileURL(accountId: Int) -> URL? {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return nil }
        return dir.appendingPathComponent(fileName)
    }

    static func load(accountId: Int) -> Record {
        guard let url = fileURL(accountId: accountId),
              let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(Record.self, from: data) else {
            return Record()
        }
        return record
    }

    @discardableResult
    static func save(accountId: Int, record: Record) -> Bool {
        guard let url = fileURL(accountId: accountId),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeObject(record, encoder: JSONEncoder()) else { return false }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// Records a LAN publish: this lan id stands for this client_req.
    /// No-op when either side is missing (a random-UUID fallback id has no
    /// durable identity to record).
    static func notePublished(accountId: Int, lanId: String, clientReq: String?) {
        guard isLanId(lanId), let clientReq, !clientReq.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.clientReqByLanId[lanId] = clientReq
        _ = save(accountId: accountId, record: record)
    }

    /// Records a successful reconciliation: this lan id is now this cloud id.
    static func noteCloudId(accountId: Int, lanId: String, cloudId: String) {
        guard isLanId(lanId), !cloudId.isEmpty, !isLanId(cloudId) else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.cloudIdByLanId[lanId] = cloudId
        _ = save(accountId: accountId, record: record)
    }

    /// The cloud id a lan id already reconciled to (nil = still lan-local).
    static func cloudId(forLanId lanId: String, accountId: Int) -> String? {
        guard isLanId(lanId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByLanId[lanId]
    }

    /// The client_req a lan id stands for (nil = unknown, cannot reconcile).
    static func clientReq(forLanId lanId: String, accountId: Int) -> String? {
        guard isLanId(lanId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).clientReqByLanId[lanId]
    }

    /// Reverse lookup: the lan id that reconciled to this cloud id, if any.
    static func lanId(forCloudId cloudId: String, accountId: Int) -> String? {
        guard !cloudId.isEmpty, !isLanId(cloudId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByLanId.first(where: { $0.value == cloudId })?.key
    }

    // MARK: - Local lan entries

    /// Day-file suffix (day files are `<YYYY-MM-DD>.json`).
    private static let dayFileSuffix = ".json"
    /// A day key is exactly ten chars (`YYYY-MM-DD`).
    private static let dayKeyLength = 10

    /// Every entry in this account's local archive that still carries a lan
    /// id. Reads day files directly (no completion-marker requirement: a
    /// partial archive left by an interrupted LAN round still holds lan
    /// entries worth reconciling). Used by the preservation step and the
    /// reconciler; never by the merge path itself.
    static func localLanEntries(accountId: Int) -> [Entry] {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [Entry] = []
        for name in names where name.hasSuffix(dayFileSuffix) {
            let dayKey = String(name.dropLast(dayFileSuffix.count))
            guard dayKey.count == dayKeyLength else { continue }
            guard let entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            out.append(contentsOf: entries.filter { isLanId($0.id) })
        }
        return out
    }

    // MARK: - Id resolution at merge time

    /// Rewrites one fetched entry's id when its lan id already has a cloud
    /// id. Entries without a mapping pass through untouched.
    static func resolvedEntry(_ entry: Entry, accountId: Int) -> Entry {
        guard let id = entry.id, isLanId(id),
              let cloudId = cloudId(forLanId: id, accountId: accountId) else {
            return entry
        }
        var resolved = entry
        resolved.id = cloudId
        return resolved
    }

    /// Same as resolvedEntry, for a whole fetched page. Call on LAN-fetched
    /// entries before groupByDay/mergeDayPage so a peer's stale lan copy
    /// merges onto the cloud id instead of duplicating it.
    static func resolvedEntries(_ entries: [Entry], accountId: Int) -> [Entry] {
        return entries.map { resolvedEntry($0, accountId: accountId) }
    }

    /// Same as resolvedEntry, for trash items (id is a var on TrashItem).
    static func resolvedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        return items.map { item in
            guard isLanId(item.id),
                  let cloudId = cloudId(forLanId: item.id, accountId: accountId) else {
                return item
            }
            var resolved = item
            resolved.id = cloudId
            return resolved
        }
    }
}
