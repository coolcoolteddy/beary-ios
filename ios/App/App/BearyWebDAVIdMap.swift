import Foundation

// ===== WebDAV 同步：dav-<uuid> id 映射 =====
//
// 与 BearyLANIdMap 同款契约，只换前缀：
// - dav id 是发布占位符，永不是云端 id；一篇的持久身份是发布 client_req
//   （云端发布同款去重键：同一 client_req 只得一个 id，重发即 upsert）。
// - dav id 由 client_req 确定性生成：`dav-` + SHA-256(client_req) 前 32
//   位十六进制，按 UUID 的 8-4-4-4-12 排布。同一篇在任何设备上得同一
//   个 dav id；无 client_req 时退回随机 UUID（发布路永远带 client_req，
//   走不到这支）。
// - v1 不建 reconciler（云端路休眠，.cloud 永不选）：映射只记录
//   davId -> clientReq，供以后跨路对账用；fetched 端的 resolved* 与
//   LAN 同款挂在 BearyEntrySync 的三处拉取点，已有云端 id 的 dav 副本
//   合并时直接落到云端 id 上，不重复。
//
// 存储：每账号一个小 JSON 文件（webdav_id_map.json），放日记同步桶旁，
// 随账号清掉。不走钥匙串：dav id 与 client_req 不是秘密，没正文也无用。

enum BearyWebDAVIdMap {

    /// 每个 WebDAV 分配的 entry id 携带的前缀。
    static let davPrefix = "dav-"

    /// SHA-256(clientReq) 取前多少位十六进制拼确定性 id。
    private static let deterministicHexLength = 32

    /// UUID 分组长度（8-4-4-4-12）。
    private static let uuidGroupLengths = [8, 4, 4, 4, 12]

    /// 这串 id 是不是 WebDAV 分配的。
    static func isDavId(_ id: String?) -> Bool {
        guard let id, !id.isEmpty else { return false }
        return id.hasPrefix(davPrefix)
    }

    /// 发布的 dav id：有 client_req 即确定性生成，否则随机 UUID。
    static func davId(forClientReq clientReq: String?) -> String {
        guard let clientReq, !clientReq.isEmpty else {
            return davPrefix + UUID().uuidString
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
        return davPrefix + groups.joined(separator: "-")
    }

    // MARK: - 持久映射（davId -> clientReq，davId -> cloudId）

    /// 一账号的映射。纯 JSON，整份重写。
    struct Record: Codable {
        var clientReqByDavId: [String: String] = [:]
        var cloudIdByDavId: [String: String] = [:]
    }

    private static let fileName = "webdav_id_map.json"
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

    /// 记录一次 WebDAV 发布：这个 dav id 代表这个 client_req。
    /// 任一为空即不记（随机 UUID 的 id 没有持久身份可记）。
    static func notePublished(accountId: Int, davId: String, clientReq: String?) {
        guard isDavId(davId), let clientReq, !clientReq.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.clientReqByDavId[davId] = clientReq
        _ = save(accountId: accountId, record: record)
    }

    /// 记录一次对账：这个 dav id 现在是这个云端 id。
    static func noteCloudId(accountId: Int, davId: String, cloudId: String) {
        guard isDavId(davId), !cloudId.isEmpty, !isDavId(cloudId) else { return }
        lock.lock()
        defer { lock.unlock() }
        var record = load(accountId: accountId)
        record.cloudIdByDavId[davId] = cloudId
        _ = save(accountId: accountId, record: record)
    }

    /// 这个 dav id 已对账到的云端 id（nil = 还没对账）。
    static func cloudId(forDavId davId: String, accountId: Int) -> String? {
        guard isDavId(davId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByDavId[davId]
    }

    /// 这个 dav id 代表的 client_req（nil = 未知，对不了账）。
    static func clientReq(forDavId davId: String, accountId: Int) -> String? {
        guard isDavId(davId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).clientReqByDavId[davId]
    }

    /// 反查：对账到这个云端 id 的 dav id（有才回）。
    static func davId(forCloudId cloudId: String, accountId: Int) -> String? {
        guard !cloudId.isEmpty, !isDavId(cloudId) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return load(accountId: accountId).cloudIdByDavId.first(where: { $0.value == cloudId })?.key
    }

    // MARK: - 本地 dav 条目

    /// 日文件后缀（日文件是 `<YYYY-MM-DD>.json`）。
    private static let dayFileSuffix = ".json"
    /// 日 key 恰好十个字符（`YYYY-MM-DD`）。
    private static let dayKeyLength = 10

    /// 本账号本地归档里还挂着 dav id 的全部日记。直接读日文件（不要求
    /// 完整性标记：半截归档里的 dav 条目同样值得对账）。只供对账与保
    /// 护步骤用，不走合并路本身。
    static func localDavEntries(accountId: Int) -> [Entry] {
        guard let dir = BearyEntrySyncStore.accountDir(accountId: accountId) else { return [] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var out: [Entry] = []
        for name in names where name.hasSuffix(dayFileSuffix) {
            let dayKey = String(name.dropLast(dayFileSuffix.count))
            guard dayKey.count == dayKeyLength else { continue }
            guard let entries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            out.append(contentsOf: entries.filter { isDavId($0.id) })
        }
        return out
    }

    // MARK: - 合并时 id 归一

    /// 拉到的某篇：它的 dav id 已有云端 id 即改写成云端 id；没映射即原样过。
    static func resolvedEntry(_ entry: Entry, accountId: Int) -> Entry {
        guard let id = entry.id, isDavId(id),
              let cloudId = cloudId(forDavId: id, accountId: accountId) else {
            return entry
        }
        var resolved = entry
        resolved.id = cloudId
        return resolved
    }

    /// 整页同款：拉取后、合并前调，旧 dav 副本合到云端 id 上，不重复。
    static func resolvedEntries(_ entries: [Entry], accountId: Int) -> [Entry] {
        return entries.map { resolvedEntry($0, accountId: accountId) }
    }

    /// 回收站同款（TrashItem.id 是 var）。
    static func resolvedTrashItems(_ items: [TrashItem], accountId: Int) -> [TrashItem] {
        return items.map { item in
            guard isDavId(item.id),
                  let cloudId = cloudId(forDavId: item.id, accountId: accountId) else {
                return item
            }
            var resolved = item
            resolved.id = cloudId
            return resolved
        }
    }
}
