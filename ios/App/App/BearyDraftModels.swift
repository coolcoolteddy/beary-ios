import Foundation

/// Visual image drag preview is not a draft mutation. Only an ended gesture
/// with the same ordered identities and document/owner authority can commit.
struct BearyImageReorderScope: Equatable {
    let documentGeneration: Int
    let ownerAccountId: Int?
    let currentAccountId: Int?
    let authEpoch: Int
}

/// Preview callbacks belong to an actual document and session, not the
/// physical single bucket or an optional draft ID.
struct BearyPickerPreviewScope: Equatable {
    let document: BearyImageReorderScope
    let sessionGeneration: Int
    let verifiedOwner: Int
    let localMutationTicket: BearyLocalClearDurableState.LocalMutationTicket

    /// Local preview is document-bound, not a network authorization grant.
    /// Both nil account identities represent only the current anonymous
    /// local editor; a known different account still fails closed.
    static func localOwner(document: BearyImageReorderScope, localAccountId: Int, clearRunning: Bool) -> Int? {
        guard !clearRunning else { return nil }
        let owner = document.ownerAccountId ?? localAccountId
        return owner == (document.currentAccountId ?? localAccountId) ? owner : nil
    }

    func permits(current: BearyPickerPreviewScope?, itemStillPresent: Bool, untouched: Bool) -> Bool {
        current == self && itemStillPresent && untouched
    }
}

enum BearyImageReorderAdmission {
    static func allows(isClosing: Bool, isPublishing: Bool, isDraftExitSaving: Bool,
                       editOriginFrozen: Bool, originMismatch: Bool) -> Bool {
        !isClosing && !isPublishing && !isDraftExitSaving && !editOriginFrozen && !originMismatch
    }

    /// A physical local bucket is not proof of a guest identity. The new
    /// accessible action only accepts the established confirmed guest
    /// predicate or a resolved, current account.
    static func accessibleOwner(currentUserId: Int?, confirmedLocalGuest: Bool,
                                identityResolved: Bool, authUnknown: Bool,
                                cloudSessionExpired: Bool, localAccountId: Int) -> Int? {
        guard !authUnknown, !cloudSessionExpired else { return nil }
        if confirmedLocalGuest {
            return currentUserId == nil ? localAccountId : nil
        }
        guard identityResolved, let currentUserId, currentUserId > 0 else { return nil }
        return currentUserId
    }
}

enum BearyImageReorderDirection: CaseIterable, Equatable {
    case earlier, later

    func target(from index: Int, count: Int) -> Int? {
        guard count > 0, (0..<count).contains(index) else { return nil }
        let target = self == .earlier ? index - 1 : index + 1
        return (0..<count).contains(target) ? target : nil
    }
}

struct BearyImageReorderTransaction<ID: Hashable> {
    let original: [ID]
    let scope: BearyImageReorderScope
    private(set) var preview: [ID]

    init(original: [ID], scope: BearyImageReorderScope) {
        self.original = original
        self.scope = scope
        preview = original
    }

    func matches(current: [ID], scope: BearyImageReorderScope) -> Bool {
        current == original && self.scope == scope
    }

    mutating func move(_ id: ID, to target: Int) -> Bool {
        guard preview.indices.contains(target), let current = preview.firstIndex(of: id),
              current != target else { return false }
        preview.remove(at: current)
        preview.insert(id, at: target)
        return true
    }

    mutating func moveAdjacent(_ id: ID, direction: BearyImageReorderDirection) -> Bool {
        guard let index = preview.firstIndex(of: id),
              let target = direction.target(from: index, count: preview.count) else { return false }
        return move(id, to: target)
    }

    func committedOrder(current: [ID], scope: BearyImageReorderScope, ended: Bool) -> [ID]? {
        guard ended, matches(current: current, scope: scope), preview != original,
              Set(original).count == original.count else { return nil }
        return preview
    }
}

/// Each replacement of the editor document (even reopening the same draft)
/// invalidates the callbacks that belonged to the previous in-memory document.
struct BearyDraftDocumentIdentity {
    private(set) var generation = 0

    mutating func replace() {
        generation &+= 1
    }

    func matches(_ generation: Int) -> Bool {
        self.generation == generation
    }
}

/// 逐字节点：插入指向左邻，删除用墓碑。种子节点 id 按下标确定，
/// 两边正文一致时种子完全重合、合并去重。
struct BearyRealtimeNode: Codable, Equatable {
    var id: String
    var left: String?
    var char: String
    var deleted: Bool
}

/// 会话内文档：节点集合并集即合并，同位置并发插入按 id 排序，
/// 两边结果一致、不丢字。
struct BearyRealtimeDocument {
    private(set) var nodes: [String: BearyRealtimeNode] = [:]
    private var seq = 0
    let deviceTag: String

    init(text: String, deviceTag: String) {
        self.deviceTag = deviceTag
        var left: String? = nil
        for (index, char) in text.enumerated() {
            let id = "seed:\(index)"
            nodes[id] = BearyRealtimeNode(id: id, left: left, char: String(char), deleted: false)
            left = id
        }
    }

    /// 可见节点顺序：从根出发深度优先，子节点按 id 降序
    /// （新插入的排在左邻之后、旧兄弟之前，RGA 常规序）。
    var visibleNodes: [BearyRealtimeNode] {
        var children: [String: [BearyRealtimeNode]] = [:]
        for node in nodes.values {
            children[node.left ?? "", default: []].append(node)
        }
        for key in children.keys {
            children[key]?.sort { $0.id > $1.id }
        }
        var result: [BearyRealtimeNode] = []
        // A long seed or a large frame must not exhaust the worker stack.
        var stack = Array((children[""] ?? []).reversed())
        while let node = stack.popLast() {
            guard !node.id.isEmpty else { continue }
            if !node.deleted { result.append(node) }
            if let siblings = children[node.id] { stack.append(contentsOf: siblings.reversed()) }
        }
        return result
    }

    var text: String { visibleNodes.map(\.char).joined() }

    /// 本地文本变化 → 逐字操作（公共前缀/后缀差分）。
    /// 拼音组词由调用方守卫：markedTextRange 非空时不调用，
    /// 提交后整词一次性进来。
    mutating func applyLocalChange(newText: String) -> [BearyRealtimeNode] {
        let old = visibleNodes
        let oldChars = old.map(\.char)
        let newChars = newText.map { String($0) }
        var prefix = 0
        while prefix < oldChars.count, prefix < newChars.count,
              oldChars[prefix] == newChars[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < oldChars.count - prefix, suffix < newChars.count - prefix,
              oldChars[oldChars.count - 1 - suffix] == newChars[newChars.count - 1 - suffix] {
            suffix += 1
        }
        var ops: [BearyRealtimeNode] = []
        for index in prefix..<(oldChars.count - suffix) {
            var node = old[index]
            node.deleted = true
            nodes[node.id] = node
            ops.append(node)
        }
        var left: String? = prefix > 0 ? old[prefix - 1].id : nil
        for index in prefix..<(newChars.count - suffix) {
            seq += 1
            let id = "\(deviceTag):\(seq)"
            let node = BearyRealtimeNode(id: id, left: left, char: newChars[index], deleted: false)
            nodes[id] = node
            ops.append(node)
            left = id
        }
        return ops
    }

    /// 远端操作合并：集合并集，墓碑优先。
    mutating func merge(_ incoming: [BearyRealtimeNode]) {
        for node in incoming {
            if let existing = nodes[node.id] {
                if node.deleted, !existing.deleted {
                    nodes[node.id] = node
                }
            } else {
                nodes[node.id] = node
            }
        }
    }

    /// 光标锚点：光标前一个可见节点 id（文首为 nil）。
    func anchor(beforeUTF16Offset offset: Int) -> String? {
        var count = 0
        var anchor: String? = nil
        for node in visibleNodes {
            if count >= offset { break }
            count += node.char.utf16.count
            anchor = node.id
        }
        return anchor
    }

    /// 锚点 → UTF-16 偏移（对方光标定位，锚点被删也停在原位附近）。
    func utf16Offset(afterAnchor anchor: String?) -> Int {
        guard let anchor else { return 0 }
        var count = 0
        for node in visibleNodes {
            count += node.char.utf16.count
            if node.id == anchor { return count }
        }
        return count
    }
}

/// Value snapshots keep the worker's last acknowledged graph separate
/// from a projection awaiting the editor. Used only on the session queue.
struct BearyRealtimeReplica {
    struct Input {
        let version: UUID
        let text: String
        let cursor: Int
    }

    enum Decision { case acceptedExact, notApplied, unknown }
    enum Result: Equatable { case committed, retry, retired, freeze, obsolete }

    private struct Stage {
        let id: UUID
        let delivery: BearyRealtimeDelivery
        let graph: BearyRealtimeDocument
    }

    private(set) var document: BearyRealtimeDocument
    private(set) var localVersion: UUID
    private(set) var deferred: Input?
    private(set) var isFrozen = false
    private var stage: Stage?
    var awaitingEditor: Bool { stage != nil }

    init(text: String, tag: String, version: UUID) {
        document = BearyRealtimeDocument(text: text, deviceTag: tag)
        localVersion = version
    }

    // The local version belongs to this subscription, never a connection.
    // No diff or transmission is allowed during the editor's decision.
    mutating func record(_ input: Input, live: Bool) -> [BearyRealtimeNode]? {
        guard !isFrozen else { return nil }
        guard !awaitingEditor else {
            deferred = input
            return nil
        }
        let wasDeferred = deferred != nil
        deferred = nil
        // Transport changes must not discard node IDs, tombstones or the
        // device counter. Only transmission depends on readiness.
        var next = document
        let ops = next.applyLocalChange(newText: input.text)
        guard next.text.utf8.elementsEqual(input.text.utf8) else {
            // Ordinary offline edits can retry with the next full snapshot.
            // Never transmit an inexact live or deferred diff.
            if live || wasDeferred { isFrozen = true }
            return nil
        }
        document = next
        localVersion = input.version
        return live ? ops : []
    }

    mutating func project(_ pendingNodes: [BearyRealtimeNode], for delivery: BearyRealtimeDelivery)
        -> (id: UUID, text: String)? {
        guard !isFrozen, !awaitingEditor, !pendingNodes.isEmpty else { return nil }
        var graph = document
        graph.merge(pendingNodes)
        let id = UUID()
        stage = Stage(id: id, delivery: delivery, graph: graph)
        return (id, graph.text)
    }

    mutating func acknowledge(_ id: UUID, decision: Decision, active: BearyRealtimeDelivery?) -> Result {
        guard let current = stage, current.id == id else { return .obsolete }
        stage = nil
        guard let active, current.delivery.subscription == active.subscription else { return .obsolete }
        switch decision {
        case .unknown:
            isFrozen = true
            return .freeze
        case .notApplied:
            return current.delivery == active ? .retry : .retired
        case .acceptedExact:
            // The editor already displayed this graph. Retiring the transport
            // revokes ownership of its queue prefix, not the visible node IDs.
            document = current.graph
            return current.delivery == active ? .committed : .retired
        }
    }
}

/// A callback belongs to one presentation of one in-memory document.
/// Owner is the original account/session/clear authority, never reissued here.
struct BearyRealtimeScope<Owner: Equatable>: Equatable {
    enum Subject: Equatable {
        case draft(String, clientReq: String?)
        case entry(String)

        var key: String {
            switch self {
            case .draft(let id, _), .entry(let id): return id
            }
        }
    }

    let subject: Subject
    let document: Int
    let presentation: UUID
    let owner: Owner
    let lanEpoch: Int

    func accepts(_ current: Self?, subscription: UUID, active: UUID?) -> Bool {
        self == current && subscription == active
    }
}

/// A deferred IME/Writing Tools commit has no text of its own. It may
/// consume only the operations of the same subscription and connection.
struct BearyRealtimeDelivery: Equatable {
    let subscription: UUID
    let revision: UUID

    func permitsReplacement(active: Self?, local: String, current: String, merged: String) -> Bool {
        self == active && current.utf8.elementsEqual(local.utf8)
            && !merged.utf8.elementsEqual(local.utf8)
    }
}

/// Immediate revocation across the editor and the serial network queue.
/// A new connection never inherits queued deliveries from its predecessor.
final class BearyRealtimeLifetime {
    let subscription = UUID()
    private let lock = NSLock()
    private var revision: UUID? = UUID()
    private var inputVersion = UUID()

    var localVersion: UUID {
        lock.lock()
        defer { lock.unlock() }
        return inputVersion
    }

    func noteInput() -> UUID? {
        lock.lock()
        defer { lock.unlock() }
        guard revision != nil else { return nil }
        inputVersion = UUID()
        return inputVersion
    }

    var current: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    func rotate() {
        lock.lock()
        defer { lock.unlock() }
        if revision != nil { revision = UUID() }
    }

    @discardableResult
    func stop() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard revision != nil else { return false }
        revision = nil
        return true
    }
}

/// 这一天的歌：本地元信息（不是正文）。
struct BearySong: Codable, Equatable {
    var id: String
    var title: String
    var artist: String
    var artworkURL: String?
    var previewURL: String?
    var appleMusicURL: String?
}

/// A song is metadata, never an audio asset. Absent envelope is legacy
/// ignorance; an envelope with a required null song is explicit removal.
struct BearyDiarySongSync: Codable, Equatable {
    let counter: UInt64
    let operation: UUID
    let song: BearySong?

    private enum CodingKeys: String, CodingKey { case counter, operation, song }
    init(counter: UInt64, operation: UUID = UUID(), song: BearySong?) {
        self.counter = counter
        self.operation = operation
        self.song = song
    }
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        counter = try box.decode(UInt64.self, forKey: .counter)
        operation = try box.decode(UUID.self, forKey: .operation)
        song = try box.decode(BearySong?.self, forKey: .song)
    }
    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(counter, forKey: .counter)
        try box.encode(operation, forKey: .operation)
        try box.encode(song, forKey: .song)
    }
    var isValid: Bool {
        counter > 0 && counter < UInt64(Int64.max) && (song?.isWellFormedForImport ?? true)
    }
    func outranks(_ other: Self) -> Bool {
        counter > other.counter || (counter == other.counter && operation.uuidString > other.operation.uuidString)
    }
    static func admits(_ entry: Entry, accountId: Int) -> Bool {
        guard entry.id?.isEmpty == false, let created = entry.createdAt, created > 0,
              entry.isSyncable, entry.isContentExposable,
              entry.authorId == accountId, entry.isMine == true else { return false }
        return accountId > 0 || accountId == -1
    }
}

/// The v2 envelope is the only current published-song authority. The
/// version combines a clear epoch with a monotonically increasing revision.
struct BearySongVersion: Codable, Equatable {
    let epoch: String
    let revision: UInt64
}

extension BearySong {
    /// 外部来源（备份包／JSON／Markdown 导入）歌曲的形状校验：
    /// id／标题／艺人非空且不过长，链接只认 http(s)。本机选歌
    /// 路径不走这里，目录回包口径不变。
    var isWellFormedForImport: Bool {
        func text(_ value: String, max: Int) -> Bool {
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && value.count <= max
        }
        func link(_ value: String?) -> Bool {
            guard let value else { return true }
            guard value.count <= 2048, let url = URL(string: value),
                  let scheme = url.scheme?.lowercased() else { return false }
            return scheme == "http" || scheme == "https"
        }
        return text(id, max: 512) && text(title, max: 512)
            && text(artist, max: 512)
            && link(artworkURL) && link(previewURL) && link(appleMusicURL)
    }
}

/// String dictionaries retain literal keys under convertFromSnakeCase.
/// Read one song from this same decoder before aliases can collapse. Keep
/// BearySong's local coding keys and both backup encoders unchanged.
private struct BearyBackupSongValue: Decodable {
    let song: BearySong

    private enum Field: Decodable {
        case text(String), null, other

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .null }
            else if let text = try? value.decode(String.self) { self = .text(text) }
            else { self = .other }
        }
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.singleValueContainer().decode([String: Field].self)
        let invalid = DecodingError.dataCorrupted(.init(
            codingPath: decoder.codingPath, debugDescription: "Invalid or ambiguous backup song field"))
        func required(_ key: String) throws -> String {
            guard case .text(let value) = fields[key] else { throw invalid }
            return value
        }
        func link(_ snake: String, _ local: String, _ camel: String) throws -> String? {
            var found = false
            var result: String?
            for (key, field) in fields {
                guard key == snake || key == local || key == camel else {
                    // A noncanonical spelling such as artwork__url must not
                    // shadow a real link or silently become a missing link.
                    if key.filter({ $0 != "_" }).lowercased() == local.lowercased() { throw invalid }
                    continue
                }
                switch field {
                case .null:
                    guard result == nil else { throw invalid }
                case .text(let value):
                    if found {
                        guard let result, result.utf8.elementsEqual(value.utf8) else { throw invalid }
                    }
                    result = value
                case .other: throw invalid
                }
                found = true
            }
            return result
        }
        song = try BearySong(
            id: required("id"), title: required("title"), artist: required("artist"),
            artworkURL: link("artwork_url", "artworkURL", "artworkUrl"),
            previewURL: link("preview_url", "previewURL", "previewUrl"),
            appleMusicURL: link("apple_music_url", "appleMusicURL", "appleMusicUrl"))
    }
}

/// 真备份包里的歌曲段一条：song 为 nil 是已删墓碑，带 epoch＋
/// revision 恢复合并时防旧包把已删歌曲复活。旧包无此段、旧版
/// 读新包忽略未知键，格式版本不升（与 transcriptSidecars 同口径）。
struct BearySongBackupRecord: Codable, Equatable {
    var entryId: String
    var song: BearySong?
    var epoch: String
    var revision: UInt64

    private enum CodingKeys: String, CodingKey {
        case entryId, song, epoch, revision
    }

    init(entryId: String, song: BearySong?, epoch: String, revision: UInt64) {
        self.entryId = entryId
        self.song = song
        self.epoch = epoch
        self.revision = revision
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        entryId = try box.decode(String.self, forKey: .entryId)
        // 墓碑显式 null 与缺键同义，都解为 nil。
        song = try box.decodeIfPresent(BearyBackupSongValue.self, forKey: .song)?.song
        epoch = try box.decode(String.self, forKey: .epoch)
        revision = try box.decode(UInt64.self, forKey: .revision)
    }

    func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(entryId, forKey: .entryId)
        // 墓碑写显式 null，不靠缺键猜。
        try box.encode(song, forKey: .song)
        try box.encode(epoch, forKey: .epoch)
        try box.encode(revision, forKey: .revision)
    }
}

/// 真备份包里的草稿歌段一条（草稿歌无 revision，恢复只补缺）。
struct BearyDraftSongBackupRecord: Codable, Equatable {
    var draftId: String
    var song: BearySong
}

extension BearyDraftSongBackupRecord {
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        draftId = try box.decode(String.self, forKey: .draftId)
        song = try box.decode(BearyBackupSongValue.self, forKey: .song).song
    }
}

struct BearySongReceipt: Equatable {
    let song: BearySong?
    let version: BearySongVersion
    let operationID: String?
}

/// Missing checkpoint intent means legacy/no change. Within a present
/// intent, explicit null differs from missing/corrupt data. A retry owns
/// only its exact operation receipt, not any coincidentally equal song.
struct BearyEditSongIntent: Codable, Equatable {
    let original: BearySong?
    let desired: BearySong?
    let expectedVersion: BearySongVersion
    let mutationID: UUID

    init(original: BearySong?, desired: BearySong?, expectedVersion: BearySongVersion,
         mutationID: UUID = UUID()) {
        self.original = original
        self.desired = desired
        self.expectedVersion = expectedVersion
        self.mutationID = mutationID
    }

    var operationID: String { "edit:" + mutationID.uuidString }

    func isCompleted(by receipt: BearySongReceipt) -> Bool {
        receipt.version.epoch == expectedVersion.epoch
            && receipt.version.revision > expectedVersion.revision
            && receipt.operationID == operationID && receipt.song == desired
    }

    func admits(_ receipt: BearySongReceipt) -> Bool {
        (receipt.version == expectedVersion && receipt.song == original) || isCompleted(by: receipt)
    }

    private enum CodingKeys: String, CodingKey { case original, desired, expectedVersion, mutationID }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        original = try values.decode(BearySong?.self, forKey: .original)
        desired = try values.decode(BearySong?.self, forKey: .desired)
        expectedVersion = try values.decode(BearySongVersion.self, forKey: .expectedVersion)
        mutationID = try values.decode(UUID.self, forKey: .mutationID)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(original, forKey: .original)
        try values.encode(desired, forKey: .desired)
        try values.encode(expectedVersion, forKey: .expectedVersion)
        try values.encode(mutationID, forKey: .mutationID)
    }
}

/// v1 is only a legacy import/compatibility projection. It never overrides
/// an existing v2 envelope, including malformed v2 or a post-clear envelope.
/// Each change atomically encodes all values, counters and receipt together.
enum BearyPublishedSongStore {
    private struct Record: Codable, Equatable {
        let song: BearySong?
        let revision: UInt64
        let operationID: String?
        var sync: BearyDiarySongSync?
        var syncOwner: Int?
        private enum CodingKeys: String, CodingKey { case song, revision, operationID, sync, syncOwner }
        init(song: BearySong?, revision: UInt64, operationID: String?,
             sync: BearyDiarySongSync? = nil, syncOwner: Int? = nil) {
            self.song = song
            self.revision = revision
            self.operationID = operationID
            self.sync = sync
            self.syncOwner = syncOwner
        }
        init(from decoder: Decoder) throws {
            let box = try decoder.container(keyedBy: CodingKeys.self)
            song = try box.decode(BearySong?.self, forKey: .song)
            revision = try box.decode(UInt64.self, forKey: .revision)
            operationID = try box.decode(String?.self, forKey: .operationID)
            sync = try box.decodeIfPresent(BearyDiarySongSync.self, forKey: .sync)
            syncOwner = try box.decodeIfPresent(Int.self, forKey: .syncOwner)
        }
        func encode(to encoder: Encoder) throws {
            var box = encoder.container(keyedBy: CodingKeys.self)
            try box.encode(song, forKey: .song)
            try box.encode(revision, forKey: .revision)
            try box.encode(operationID, forKey: .operationID)
            try box.encodeIfPresent(sync, forKey: .sync)
            try box.encodeIfPresent(syncOwner, forKey: .syncOwner)
        }
    }
    private struct State: Codable, Equatable {
        var epoch: String
        var sequence: UInt64
        var records: [String: Record]

        var isValid: Bool {
            guard epoch == "legacy-v1" || UUID(uuidString: epoch) != nil else { return false }
            var usedRevisions = Set<UInt64>()
            for (id, record) in records {
                guard !id.isEmpty, record.revision <= sequence,
                      record.sync.map({ $0.isValid && $0.song == record.song }) != false,
                      record.syncOwner == nil || record.sync != nil,
                      record.operationID?.hasPrefix("terminal-purge:") != true ||
                        (record.song == nil && record.sync == nil && record.syncOwner == nil) else { return false }
                if record.revision == 0 {
                    guard epoch == "legacy-v1", record.operationID == nil,
                          record.song != nil else { return false }
                } else {
                    guard let operation = record.operationID, !operation.isEmpty,
                          usedRevisions.insert(record.revision).inserted else { return false }
                }
            }
            return true
        }
        func receipt(_ id: String) -> BearySongReceipt {
            let record = records[id]
            return BearySongReceipt(song: record?.song,
                version: BearySongVersion(epoch: epoch, revision: record?.revision ?? 0),
                operationID: record?.operationID)
        }
        mutating func apply(_ song: BearySong?, operation: String, to id: String,
                            received: BearyDiarySongSync? = nil, owner: Int? = nil) -> Bool {
            guard sequence < UInt64.max else { return false }
            let previous = records[id]
            let sync: BearyDiarySongSync?
            if operation.hasPrefix("terminal-purge:") { sync = nil }
            else if let received { sync = received }
            else if (song != nil || operation.hasPrefix("edit:") &&
                        (previous?.song != nil || previous?.sync != nil)),
                    song?.isWellFormedForImport != false {
                let counter = previous?.sync?.counter ?? 0
                // Clock exhaustion must never veto the ordinary local edit.
                sync = counter < UInt64(Int64.max) - 1
                    ? BearyDiarySongSync(counter: counter + 1, song: song) : nil
            } else {
                // Keep existing local songs that cannot pass import validation.
                // Never export their metadata as a valid remote operation.
                sync = nil
            }
            sequence += 1
            records[id] = Record(song: song, revision: sequence, operationID: operation,
                                 sync: sync, syncOwner: sync == nil ? nil : (owner ?? previous?.syncOwner))
            return true
        }
        var legacyProjection: [String: BearySong] {
            records.compactMapValues { $0.song }
        }

        func hasTerminalPurge(_ entryID: String) -> Bool {
            guard let record = records[entryID], record.song == nil else { return false }
            return record.operationID?.hasPrefix("terminal-purge:") == true
        }
    }

    private static let legacyKey = "beary.song.byEntry.v1"
    private static let authorityKey = "beary.song.byEntry.v2"
    private static let lock = NSLock()
    // Process-local invalidation only, protected by the existing writer lock.
    // Never wait for song decoding on a timeline cache lookup.
    private static var presentationGeneration: UInt64 = 0
    static func presentationRevision() -> UInt64? {
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        return presentationGeneration
    }

    private static func state(_ defaults: UserDefaults) -> State? {
        if let object = defaults.object(forKey: authorityKey) {
            guard let data = object as? Data, let decoded = try? JSONDecoder().decode(State.self, from: data),
                  decoded.isValid else { return nil }
            return decoded
        }
        let legacy: [String: BearySong]
        if let object = defaults.object(forKey: legacyKey) {
            guard let data = object as? Data,
                  let decoded = try? JSONDecoder().decode([String: BearySong].self, from: data),
                  !decoded.keys.contains("") else { return nil }
            legacy = decoded
        } else { legacy = [:] }
        return State(epoch: "legacy-v1", sequence: 0,
                     records: legacy.mapValues { Record(song: $0, revision: 0, operationID: nil) })
    }

    /// V2 is written/read back first; the legacy projection is for rollback
    /// display only. A downgraded writer cannot replace v2 on upgrade.
    private static func persist(_ value: State, defaults: UserDefaults) -> Bool {
        guard value.isValid, let data = try? JSONEncoder().encode(value),
              let legacyData = try? JSONEncoder().encode(value.legacyProjection) else { return false }
        // A failed readback or mirror can still leave a changed authority.
        presentationGeneration &+= 1
        defaults.set(data, forKey: authorityKey)
        guard state(defaults) == value else { return false }
        defaults.set(legacyData, forKey: legacyKey)
        guard let mirrored = defaults.data(forKey: legacyKey),
              let decoded = try? JSONDecoder().decode([String: BearySong].self, from: mirrored)
        else { return false }
        return decoded == value.legacyProjection
    }

    static func read(entryID: String?, defaults: UserDefaults = .standard) -> BearySongReceipt? {
        guard let entryID, !entryID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return state(defaults)?.receipt(entryID)
    }

    static func canCommit(_ intent: BearyEditSongIntent, entryID: String,
                          defaults: UserDefaults = .standard) -> Bool {
        guard !entryID.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let value = state(defaults), !value.hasTerminalPurge(entryID) else { return false }
        return intent.admits(value.receipt(entryID))
    }

    /// Caller owns original clear admission and actual primary success.
    static func commit(_ intent: BearyEditSongIntent, entryID: String,
                       defaults: UserDefaults = .standard, isCurrent: () -> Bool = { true }) -> BearySongReceipt? {
        guard !entryID.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard isCurrent(), var value = state(defaults), !value.hasTerminalPurge(entryID),
              intent.admits(value.receipt(entryID)) else { return nil }
        if !intent.isCompleted(by: value.receipt(entryID)) {
            guard value.apply(intent.desired, operation: intent.operationID, to: entryID) else { return nil }
        }
        guard isCurrent(), persist(value, defaults: defaults) else { return nil }
        return value.receipt(entryID)
    }

    /// Preserve the existing new-publication assignment behavior, but
    /// every write now advances the same revision as edits. This is NOT a
    /// primary publication receipt: late ACK/orphan resolution belongs to
    /// the existing cross-writer publication transaction work.
    @discardableResult
    static func setPublished(_ song: BearySong?, entryID: String,
                             defaults: UserDefaults = .standard,
                             isCurrent: () -> Bool = { true }) -> Bool {
        guard !entryID.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        // No overwrite of a malformed authority, even if legacy bytes read.
        guard isCurrent(), var value = state(defaults), !value.hasTerminalPurge(entryID),
              value.apply(song, operation: "publish:" + UUID().uuidString, to: entryID)
        else { return false }
        return isCurrent() && persist(value, defaults: defaults)
    }

    /// A publication retry may repair its own rollback mirror, never
    /// replace a later selection, removal, or another entry's record.
    static func completeNewPublication(_ song: BearySong, entryID: String, clientRequest: String,
                                       owner: Int, defaults: UserDefaults = .standard,
                                       isCurrent: () -> Bool) -> Bool {
        guard !entryID.isEmpty, !clientRequest.isEmpty else { return false }
        let operation = "publish-entry:" + clientRequest
        lock.lock()
        defer { lock.unlock() }
        guard isCurrent(), var value = state(defaults), !value.hasTerminalPurge(entryID) else { return false }
        if let existing = value.records[entryID] {
            guard existing.operationID == operation, existing.song == song,
                  existing.syncOwner == nil || existing.syncOwner == owner else { return false }
        } else {
            guard value.apply(song, operation: operation, to: entryID, owner: owner) else { return false }
        }
        return isCurrent() && persist(value, defaults: defaults) && isCurrent()
    }

    enum PurgeRecordEvidence { case absent, present, unreadable }

    static func purgeRecordEvidence(entryID: String, defaults: UserDefaults = .standard) -> PurgeRecordEvidence {
        lock.lock()
        defer { lock.unlock() }
        guard let value = state(defaults) else { return .unreadable }
        if value.records[entryID]?.song != nil || value.hasTerminalPurge(entryID) { return .present }
        // A v2 receipt can survive a failed legacy-mirror write. Repair a
        // positively matching old song, but never create records for absent rows.
        guard let raw = defaults.object(forKey: legacyKey) else { return .absent }
        guard let bytes = raw as? Data,
              let old = try? JSONDecoder().decode([String: BearySong].self, from: bytes) else { return .unreadable }
        return old[entryID] == nil ? .absent : .present
    }

    /// Only the verified terminal diary cleanup may call this. It shares
    /// the existing single-bucket ID namespace and writer lock; a terminal
    /// nil record also fences late publish/edit/import/backup writers.
    static func retireForVerifiedTerminalPurge(entryID: String, owner: Int,
                                               defaults: UserDefaults = .standard,
                                               isCurrent: () -> Bool) -> Bool {
        guard !entryID.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard isCurrent(), var value = state(defaults) else { return false }
        // A song already bound to another owner is not a deletion grant.
        // Unbound legacy records still require the caller's namespace proof.
        if let bound = value.records[entryID]?.syncOwner, bound != owner { return isCurrent() }
        // Do not manufacture empty records for an ordinary songless diary.
        // A positively matching old mirror is also actual song evidence;
        // preserve the terminal fence even when v2 previously lacked the row.
        if !value.hasTerminalPurge(entryID) {
            var hadSong = value.records[entryID]?.song != nil
            if !hadSong, let raw = defaults.object(forKey: legacyKey) {
                guard let bytes = raw as? Data,
                      let old = try? JSONDecoder().decode([String: BearySong].self, from: bytes) else { return false }
                hadSong = old[entryID] != nil
            }
            guard hadSong else { return isCurrent() }
            guard value.apply(nil, operation: "terminal-purge:" + UUID().uuidString, to: entryID) else { return false }
        }
        // Idempotent retries still repair/verify the rollback mirror when a
        // prior authority write succeeded but its mirror did not.
        guard isCurrent(), persist(value, defaults: defaults), defaults.synchronize(),
              state(defaults) == value,
              let mirrored = defaults.data(forKey: legacyKey),
              let decoded = try? JSONDecoder().decode([String: BearySong].self, from: mirrored),
              decoded == value.legacyProjection else { return false }
        return isCurrent()
    }

    // A legacy publish:nil exists even on diaries where no song was ever
    // selected. Only an actual edit tombstone is evidence of old cancellation.
    private static func hasSyncIntent(_ record: Record) -> Bool {
        record.sync != nil || record.song != nil || record.operationID?.hasPrefix("edit:") == true
    }

    static func syncRecordIDs() -> Set<String>? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = state(.standard) else { return nil }
        return Set(value.records.compactMap { id, record in
            !value.hasTerminalPurge(id) && hasSyncIntent(record) ? id : nil
        })
    }

    /// Only pre-admitted physical ordinary rows. Do not run row/peer/trash
    /// checks while holding the song lock; the outer scope rechecks them.
    static func syncRows(_ entries: [Entry], accountId: Int,
                         allowLegacyBinding: Bool, ownerCurrent: () -> Bool) -> [Entry]? {
        lock.lock()
        defer { lock.unlock() }
        guard ownerCurrent(), var value = state(.standard) else { return nil }
        var changed = false
        let rows = entries.map { source -> Entry in
            var row = source
            row.songMetadata = nil
            guard BearyDiarySongSync.admits(row, accountId: accountId),
                  let id = row.id, !value.hasTerminalPurge(id), var record = value.records[id],
                  hasSyncIntent(record),
                  record.syncOwner == accountId || (record.syncOwner == nil && allowLegacyBinding),
                  record.song?.isWellFormedForImport != false else { return row }
            if record.sync == nil {
                record.sync = BearyDiarySongSync(counter: 1, song: record.song)
                changed = true
            }
            if record.syncOwner == nil {
                record.syncOwner = accountId
                changed = true
            }
            value.records[id] = record
            row.songMetadata = record.sync
            return row
        }
        guard ownerCurrent(), !changed || persist(value, defaults: .standard) else { return nil }
        return rows
    }

    /// Called after exact day primary receipt and strict ordinary source check.
    /// The old v2 editor authority remains independent of peer versions.
    static func mergeSync(_ entries: [Entry], accountId: Int,
                          onSongCollision: (() -> Void)? = nil,
                          allowLegacyBinding: Bool, ownerCurrent: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard ownerCurrent(), var value = state(.standard) else { return false }
        var changed = false
        for entry in entries {
            guard BearyDiarySongSync.admits(entry, accountId: accountId),
                  let id = entry.id, !value.hasTerminalPurge(id),
                  let incoming = entry.songMetadata, incoming.isValid else { continue }
            if var local = value.records[id] {
                guard local.syncOwner == accountId || (local.syncOwner == nil && allowLegacyBinding) else { continue }
                if let stamp = local.sync {
                    if stamp.counter == incoming.counter && stamp.operation == incoming.operation {
                        // An inconsistent CloudKit identity must not discard the
                        // rest of this page or replace a local song with a cancellation.
                        if stamp.song != incoming.song {
                            guard let onSongCollision else { return false }
                            onSongCollision()
                        }
                        continue
                    }
                    guard incoming.outranks(stamp) else { continue }
                } else if hasSyncIntent(local) {
                    // A provable old song/edit has no comparable peer clock.
                    // Keep it and bind a real successor once. Ordinary nil
                    // publications carry no such evidence, so accept incoming.
                    guard local.song?.isWellFormedForImport != false,
                          incoming.counter < UInt64(Int64.max) - 1 else { continue }
                    local.sync = BearyDiarySongSync(counter: incoming.counter + 1, song: local.song)
                    local.syncOwner = accountId
                    value.records[id] = local
                    changed = true
                    continue
                }
            }
            guard value.apply(incoming.song, operation: "sync:" + incoming.operation.uuidString,
                              to: id, received: incoming, owner: accountId) else { return false }
            changed = true
        }
        return ownerCurrent() && (!changed || persist(value, defaults: .standard))
    }

    /// 备份收集：只收已含篇（含回收站篇）的记录，墓碑一并带回；
    /// authority 损坏回 nil，收集层整包失败不静默漏段。
    static func backupRecords(entryIDs: Set<String>,
                              defaults: UserDefaults = .standard) -> [BearySongBackupRecord]? {
        lock.lock()
        defer { lock.unlock() }
        guard let value = state(defaults) else { return nil }
        return value.records
            .filter { entryIDs.contains($0.key) }
            .map { BearySongBackupRecord(entryId: $0.key, song: $0.value.song,
                                         epoch: value.epoch, revision: $0.value.revision) }
            .sorted { $0.entryId < $1.entryId }
    }

    /// 恢复合并判定（纯函数供单测）：本机无记录才跨 epoch 补入；
    /// 同 epoch 按 revision 新者胜、平局留本机；异 epoch 且本机
    /// 已有记录（活歌或墓碑）一律留本机——歌曲记录没有墙钟，
    /// revision 跨 epoch 不可比，宁可不盖也不让旧包回滚／复活。
    static func backupRecordWins(localEpoch: String, localRevision: UInt64,
                                 localHasRecord: Bool,
                                 incoming: BearySongBackupRecord) -> Bool {
        guard localHasRecord else { return true }
        guard incoming.epoch == localEpoch else { return false }
        return incoming.revision > localRevision
    }

    /// 恢复合并歌曲段，返回实际应用的活歌数；authority 损坏或
    /// 落盘失败回 nil。形状不合法的活歌条跳过不应用。
    static func mergeBackupRecords(_ records: [BearySongBackupRecord],
                                   defaults: UserDefaults = .standard) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard var value = state(defaults) else { return nil }
        var applied = 0
        var changed = false
        for record in records where !record.entryId.isEmpty {
            guard !value.hasTerminalPurge(record.entryId) else { continue }
            if let song = record.song, !song.isWellFormedForImport { continue }
            let local = value.records[record.entryId]
            guard backupRecordWins(localEpoch: value.epoch,
                                   localRevision: local?.revision ?? 0,
                                   localHasRecord: local != nil,
                                   incoming: record) else { continue }
            guard value.apply(record.song, operation: "backup-restore:" + UUID().uuidString,
                              to: record.entryId) else { return nil }
            changed = true
            if record.song != nil { applied += 1 }
        }
        if changed, !persist(value, defaults: defaults) { return nil }
        return applied
    }

    /// 导入认回（JSON／Markdown）：本机该篇从未有过歌曲记录才补，
    /// 已有活歌不盖、已删墓碑不复活。
    @discardableResult
    static func fillIfAbsent(_ song: BearySong, entryID: String,
                             defaults: UserDefaults = .standard) -> Bool {
        guard !entryID.isEmpty, song.isWellFormedForImport else { return false }
        let record = BearySongBackupRecord(entryId: entryID, song: song,
                                           epoch: "import", revision: 0)
        return (mergeBackupRecords([record], defaults: defaults) ?? 0) > 0
    }

    /// Only the existing explicit diary-clear worker invokes this after its
    /// shared admission drain. Keep a new empty authority epoch; old receipts
    /// and retained v1 bytes cannot resurrect songs on a retry or restart.
    static func clearDiarySongs(defaults: UserDefaults = .standard) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let generation = State(epoch: UUID().uuidString, sequence: 0, records: [:])
        guard persist(generation, defaults: defaults) else { return false }
        defaults.removeObject(forKey: legacyKey)
        return state(defaults) == generation && defaults.object(forKey: legacyKey) == nil
    }
}

/// In-memory control intent only. A pending preview may be stopped; this does
/// not claim that audio has started. Old end/failure events cannot clear a newer request.
struct BearySongPlaybackState {
    enum Action: Equatable { case play, pause, openExternal, unavailable }

    struct Request: Equatable {
        let songID: String
        let id: UUID
    }

    private(set) var active: Request?

    func action(for song: BearySong) -> Action {
        if active?.songID == song.id { return .pause }
        if let raw = song.previewURL, URL(string: raw) != nil { return .play }
        if let raw = song.appleMusicURL, URL(string: raw) != nil { return .openExternal }
        return .unavailable
    }

    mutating func begin(songID: String) -> Request {
        let request = Request(songID: songID, id: UUID())
        active = request
        return request
    }

    @discardableResult
    mutating func finish(_ request: Request) -> Bool {
        guard active == request else { return false }
        active = nil
        return true
    }
}

/// In-memory editor transport intent. Exact owner and full song identity are
/// required; no stored position, no authority transfer on an equal song ID.
struct BearySongEditorPreviewIntent {
    let owner: UUID
    let song: BearySong
    private(set) var paused = false

    init(owner: UUID, song: BearySong) {
        self.owner = owner
        self.song = song
    }

    func matches(owner: UUID, song: BearySong) -> Bool {
        self.owner == owner && self.song == song
    }

    mutating func togglePause(owner: UUID, song: BearySong) -> Bool {
        guard matches(owner: owner, song: song) else { return false }
        paused.toggle()
        return true
    }

    static func fraction(elapsed: Double, duration: Double) -> Double? {
        guard duration.isFinite, duration > 0, elapsed.isFinite, elapsed >= 0 else { return nil }
        return min(1, elapsed / duration)
    }
}

/// 本机草稿歌曲 sidecar：按草稿身份存，不进草稿的跨端 payload。
/// 旧全局 pending 无可证实的归属，不自动绑定或删除。
enum BearyDraftSongStore {
    // 草稿库已是单一本机桶；同一草稿 id 在游客登录切换后仍代表同一篇。
    private static let prefix = "beary.song.draft.v1."
    private static let lock = NSLock()
    private static func key(draftId: String) -> String { prefix + draftId }

    /// Corrupt or unavailable bytes are not proof the user removed a song.
    static func matchesPublication(_ expected: BearySong?, draftId: String,
                                   defaults: UserDefaults = .standard) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let raw = defaults.object(forKey: key(draftId: draftId)) else { return expected == nil }
        guard let data = raw as? Data, let song = try? JSONDecoder().decode(BearySong.self, from: data) else { return false }
        return song == expected
    }

    static func song(draftId: String, defaults: UserDefaults = .standard) -> BearySong? {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: key(draftId: draftId)) else { return nil }
        return try? JSONDecoder().decode(BearySong.self, from: data)
    }

    @discardableResult
    static func set(_ song: BearySong?, draftId: String, defaults: UserDefaults = .standard) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let storageKey = key(draftId: draftId)
        guard let song else {
            defaults.removeObject(forKey: storageKey)
            return defaults.object(forKey: storageKey) == nil
        }
        guard let data = try? JSONEncoder().encode(song) else { return false }
        defaults.set(data, forKey: storageKey)
        guard let actual = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(BearySong.self, from: actual) else { return false }
        return decoded == song
    }

    /// 备份收集：只收已含草稿的歌，按 draftId 排序稳定可比对。
    static func backupRecords(draftIDs: Set<String>,
                              defaults: UserDefaults = .standard) -> [BearyDraftSongBackupRecord] {
        draftIDs.sorted().compactMap { draftId in
            song(draftId: draftId, defaults: defaults).map {
                BearyDraftSongBackupRecord(draftId: draftId, song: $0)
            }
        }
    }

    /// 恢复合并：本机该草稿已有歌不盖（草稿本体 LWW 胜出才进
    /// 这里，本机歌与胜出草稿同源），只补缺；返回补入数。
    static func mergeBackupRecords(_ records: [BearyDraftSongBackupRecord],
                                   defaults: UserDefaults = .standard) -> Int {
        var applied = 0
        for record in records where !record.draftId.isEmpty
            && record.song.isWellFormedForImport {
            guard song(draftId: record.draftId, defaults: defaults) == nil else { continue }
            if set(record.song, draftId: record.draftId, defaults: defaults) {
                applied += 1
            }
        }
        return applied
    }

    /// Called only by the explicit diary-clear worker after admissions drain.
    static func clearDiarySongs(defaults: UserDefaults = .standard) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            defaults.removeObject(forKey: key)
        }
        return !defaults.dictionaryRepresentation().keys.contains(where: { $0.hasPrefix(prefix) })
    }
}

// O-2 拆分：草稿模型 v3（自 BearyDraftFiles.swift 纯搬移，零行为变化）

// MARK: - 草稿模型 v3

/// 落盘的上传状态只有三态：上传中是内存态，杀 App 后重读一律按 pending 续传。
/// unreadable 不是第四个落盘态：读库归一化时派生（本地文件在、但读不出图片头），
/// 仅内存态；编码时按 .failed 写回，磁盘上永不出现 "unreadable"，旧版本读库
/// 不会因未知 rawValue 丢整库；下次读库仍由文件重算。
enum BearyDraftImageState: String, Codable {
    case pending
    case uploaded
    case failed
    case unreadable

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        // 内存态不落盘：写回时按 .failed，本地文件与 key 原样保留，
        // 下次读库归一化重算可读性，仍派生为 .unreadable。
        try container.encode(self == .unreadable ? BearyDraftImageState.failed.rawValue : rawValue)
    }
}

struct BearyDraftImageItem: Codable {
    var localFile: String?
    var serverKey: String?
    var state: BearyDraftImageState
    /// 实况视频 key（已上传实况项才有；老草稿缺本键时按 nil 解码，即纯静态）。
    var liveVideoKey: String? = nil
    /// B1：待上传实况视频的本地 mov 文件名（与静图同 stem 的 <uuid>.mov，
    /// 见 BearyDraftImageStore.videoFileName；老草稿缺本键时按 nil 解码）。
    /// 上传成功后清掉（视频已在服务端，只留 liveVideoKey）；文件随
    /// deletePair/sweep 与静图同生同灭。
    var liveVideoFile: String? = nil
    /// 原图上传方式（rawValue：original/compressed），nil=未确认或无需确认
    ///（裁剪项/老草稿/已上传项）。老草稿缺本键时按 nil 解码。
    var uploadMode: String? = nil
    /// 原图本地文件名（与静图同 stem 的 <uuid>.orig；nil=无原图）。
    var originalFile: String? = nil
    /// 原图字节数（弹窗展示用；恢复时不重读文件）。老草稿缺本键时按 nil 解码。
    var originalBytes: Int? = nil
    /// 原图是否超 5MB 已自动回落压缩（弹窗脚注计数用；老草稿缺本键按 false）。
    var originalOversize: Bool = false
}

/// 视频日记草稿项（单段，最长 60 秒）：localFile = 待传的压缩 mp4
/// 本地文件名（<uuid>.mp4，见 BearyDraftImageStore.saveDiaryVideo）；
/// 原图路 localFile = 待传的原图 mov/mp4 本地文件名
/// （<uuid>.mov/.mp4，见 saveDiaryVideoOriginalFile），isOriginal 区分；
/// posterFile = 首帧封面 JPEG 本地文件名（<uuid>_poster.jpg）；
/// serverKey/posterKey = 已上传后的服务端 key；duration 秒数；
/// state 与图片项同款三态（pending=待传、uploaded=已传、failed=失败，
/// 杀 App 后重读一律按 pending 续传）。老草稿缺本键按 nil 解码，不用迁移。
struct BearyDraftVideoItem: Codable {
    var localFile: String? = nil
    var serverKey: String? = nil
    var posterKey: String? = nil
    var posterFile: String? = nil
    var duration: Int? = nil
    /// 视频宽高（像素；续传时上传 body 用；老草稿缺键时按 nil 解码，
    /// 恢复时以封面图像素尺寸回落）。
    var width: Int? = nil
    var height: Int? = nil
    var state: BearyDraftImageState = .pending
    /// 原图标记（true=原图直通文件，false=720p 压缩 mp4；老草稿缺键按 false）。
    var isOriginal: Bool = false
    /// 分片上传会话 id（原图续传用；nil=未建会话）。
    var uploadId: String? = nil
    /// 下一片序号（已确认的片不用重发；杀 App 后从这里续传）。
    var nextPartIndex: Int = 0
    /// 单片字节数（客户端按 originalPartBytes 定，5MB；续传时沿用，
    /// 服务端 init 不回 part_size）。
    var partSize: Int = 0
    /// 总片数（init 时算出；续传时沿用）。
    var totalParts: Int = 0
    /// 已确认片的 etag（key=服务端片号，从 1 开始；complete 时原样交回；
    /// 杀 App 续传时 etag 不能丢，否则 complete 会 400 part mismatch；
    /// 老草稿缺键时按 [:] 解码）。
    var partEtags: [Int: String] = [:]
    /// 原图文件字节数（100MB 上限判定与进度用）。
    var fileSize: Int? = nil
    /// 原图 mime（video/quicktime / video/mp4；续传时上传 body 用）。
    var mimeType: String? = nil
}

/// The live editor and durable checkpoint agree on tag changes. A missing
/// legacy field is not an explicit request to remove tags.
enum BearyEditCheckpointTagIdentity {
    static func differs(_ tags: [String]?, original: [String]) -> Bool {
        tags.map { $0 != original } ?? false
    }
}

/// 语音日记草稿项：voiceId = 录音文件在语音库里的 id（录音时新取的
/// UUID；发布成功后改名 entryId，见 BearyVoiceStore.adopt）；
/// duration 秒数；fileExtension 录音文件扩展名（录音固定 m4a，
/// 导入跟源文件走）。老草稿缺本键按 nil 解码，即无录音。
/// 本 struct 放这里（不放 BearyVoiceDiary.swift）：BearyDraftFiles.swift
/// 进测试 target 编译，BearyVoiceDiary.swift 不进——放那边测试 target
/// 编 BearyDraft 时报 cannot find type 'BearyDraftVoiceItem' in scope
/// （2026-12-08 v1 PR CI 实证，与 BearyDraftVideoItem 同款放法）。
struct BearyDraftVoiceItem: Codable {
    var voiceId: String
    var duration: Int
    var fileExtension: String = "m4a"
    /// 语音转录独立字段（不进正文、字数统计不算）：转录文本镜像，
    /// 状态机与分段进度在语音库 sidecar（BearyTranscriptStore）；
    /// 老草稿缺本键按 nil 解码，即未转录。
    var transcriptText: String? = nil
    /// 转录状态 rawValue（none/transcribing/failed/done）镜像。
    var transcriptState: String? = nil
    /// 是否已插入正文镜像（老草稿缺键按 false）。
    var transcriptInserted: Bool = false
    /// Digest of audio for the last confirmed transcript; old drafts lack proof.
    var transcriptSourceHash: String? = nil
}

/// Local proof of a proposed or acknowledged primary transaction. For a
/// local publish this receipt is durable before the primary write. A retry
/// may only finish sidecars of this exact draft, account and primary version;
/// absent primary is ambiguous and never authorizes replay.
struct BearyPublishReceipt: Codable, Equatable {
    let entryId: String
    let clientReq: String
    let accountId: Int
    let draftFingerprint: String?
    let primaryFingerprint: String?
    let createdAt: Int?
    let updatedAt: Int?
    let deviceOnly: Bool
    let voiceKey: String?
    let transcriptText: String?

    init(entryId: String, clientReq: String, accountId: Int,
         draftFingerprint: String?, expectedEntry: Entry?) {
        self.entryId = entryId
        self.clientReq = clientReq
        self.accountId = accountId
        self.draftFingerprint = draftFingerprint
        primaryFingerprint = expectedEntry.map { BearyEntrySyncStore.contentFingerprint($0) }
        createdAt = expectedEntry?.createdAt
        updatedAt = expectedEntry?.updatedAt ?? expectedEntry?.createdAt
        deviceOnly = expectedEntry?.isDeviceOnly ?? false
        voiceKey = expectedEntry?.voiceKey
        transcriptText = expectedEntry?.transcriptText
    }

    func permitsInitialLocalWrite(accountId: Int, clientReq: String, draftFingerprint: String?,
                                  entry: Entry, existingRemainderIsClear: Bool) -> Bool {
        guard entryId == clientReq, entry.id == entryId, existingRemainderIsClear else { return false }
        return permitsSidecarRetry(accountId: accountId, clientReq: clientReq,
            draftFingerprint: draftFingerprint, current: entry, resolvedId: entryId,
            trashed: false, purged: false)
    }

    func permitsSidecarRetry(accountId: Int, clientReq: String, draftFingerprint: String?,
                             current: Entry?, resolvedId: String, trashed: Bool, purged: Bool) -> Bool {
        guard self.accountId == accountId, self.clientReq == clientReq,
              let originalDraft = self.draftFingerprint, originalDraft == draftFingerprint,
              let expected = primaryFingerprint, let createdAt, let updatedAt,
              let current, current.id == resolvedId, current.isContentVisible,
              !current.isPlaceholder, !trashed, !purged,
              current.createdAt == createdAt,
              (current.updatedAt ?? current.createdAt) == updatedAt,
              current.isDeviceOnly == deviceOnly, current.voiceKey == voiceKey,
              current.transcriptText == transcriptText else { return false }
        return BearyEntrySyncStore.contentFingerprint(current) == expected
    }
}

extension BearyDraft {
    var publicationFingerprint: String? {
        var copy = quoteReferenceOnly
        copy.updatedAt = 0
        copy.lastPublishFailure = nil
        copy.sourcePublished = false
        copy.committedReceipt = nil
        copy.syncBaseUpdatedAt = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let bytes = try? encoder.encode(copy) else { return nil }
        return BearyCrypto.sha256Hex(bytes)
    }

    /// Quoted entries are live references, never owned draft media or text.
    /// Keep the legacy Codable fields for reading old stores and wire payloads.
    var quoteReferenceOnly: BearyDraft {
        var copy = self
        copy.quoteAuthorName = nil
        copy.quoteAuthorAvatar = nil
        copy.quoteCreatedAt = nil
        copy.quoteContent = nil
        copy.quoteImages = []
        copy.quoteIsPublic = nil
        copy.quoteVisibility = nil
        return copy
    }

    /// 清单 19：草稿卡字数 = 编辑器圆环口径（committedTextCount），两处口径
    /// 以编辑器为准：拼音组词串（marked text）不计、首尾空白照计（不 trim；
    /// trim 只用于发布 2000 上限判定 trimmedContent，不用于圆环）。
    /// 落盘时 content 已是 committedContent（组词串在存时已去掉），故对现行
    /// 草稿本值即 content.count；但口径以此函数为准，不再由卡片各自对原串
    /// count——任一处改口径只改这里。注意：已存串本身不带 marked 区间信息，
    /// P1-15 之前存的含组词串老草稿无法事后剥离，见本条 PR 说明。
    var editorWordCount: Int {
        return content.count
    }
}

struct BearyDraft: Codable {
    var draftId: String
    var content: String
    /// A4-App：编辑器标题（默认 nil，老草稿缺本键时按 nil 解码，旧构造点不用改）。
    var title: String? = nil
    var images: [BearyDraftImageItem]
    /// 视频日记草稿项（单段；老草稿缺本键时按 nil 解码，即无视频）。
    var video: BearyDraftVideoItem? = nil
    /// 语音日记草稿项（单段；老草稿缺本键时按 nil 解码，即无录音；
    /// 定义见本文件 BearyDraftVoiceItem）。
    var voice: BearyDraftVoiceItem? = nil
    /// 文件附件（存本地，不走服务端；nil=无附件，老草稿缺键按 nil 解码）。
    var attachments: [BearyDiaryAttachment]? = nil
    var clientReq: String
    var updatedAt: TimeInterval
    var weather: String?
    /// 天气气温（摄氏度整数；老草稿缺本键时按 nil 解码，气温步进器不显示数值）。
    var temperature: Int? = nil
    /// 批 E 草稿位置（两段文本＋经纬度，2026-11-14 Li 定改存经纬度；老草稿缺本键时按 nil 解码，位置行不显示）。
    var locationName: String? = nil
    var locationDistrict: String? = nil
    var locationLatitude: Double? = nil
    var locationLongitude: Double? = nil
    /// 2026-11-19 七组版：定位地址精度分级字段（随地点一起存，取自 placemark；
    /// 老草稿缺本键时按 nil 解码，显示层向粗回退）。
    var locationCountry: String? = nil
    var locationRegion: String? = nil
    var locationCity: String? = nil
    var locationStreet: String? = nil
    /// 草稿可见性分段 index（历史字段：0 私密 / 1 公开 / 2 仅好友；可见性已删，
    /// 新草稿一律写 0；老草稿缺本键时按 0 解码）。
    var visibilitySegmentIndex: Int = 0
    /// 标签完整版（2026-11-18）：草稿里选中的标签列；老草稿缺本键时按 nil 解码，即无标签。
    var tags: [String]? = nil
    var recipientId: Int?
    var recipientName: String?
    var recipientAvatar: String?
    var quoteId: String?
    var quoteAuthorName: String?
    var quoteAuthorAvatar: String?
    var quoteCreatedAt: Int?
    var quoteContent: String?
    var quoteImages: [String]
    var quoteIsPublic: Bool?
    /// 审计 2026-11-02 第十节：引用来源三档（草稿往返保留；
    /// 老草稿缺本键时按 nil 解码，还原口径与旧版一致，不凭空变档）。
    var quoteVisibility: String? = nil
    var quoteDeleted: Bool
    /// 最近一次后台发布失败的文案（nil = 无失败记录）：发布中心失败时写，
    /// 新一轮发布开始时清、成功后草稿随篇删除。草稿箱据此出失败行与重试入口；
    /// 老草稿缺本键时按 nil 解码。重启后仍在，故“只重试新篇”不依赖内存态。
    var lastPublishFailure: String? = nil
    /// 最近一次失败时原日记是否已公开（部分成功态）：只重试新篇的依据；
    /// 与 lastPublishFailure 同写同清，老草稿缺省 false。
    var sourcePublished: Bool = false
    var committedReceipt: BearyPublishReceipt? = nil
    /// 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识
    /// （草稿创建时取一次，之后编辑/发布都不改；老草稿缺本键时按 nil 解码，
    /// 发布时取设备时区作回落）。
    var tzName: String? = nil

    /// 只留在这台手机：开着时不预上传服务端、不走任何同步路，发布只存本地
    /// （草稿 v3 新字段，旧草稿解码缺省为 false；见 BearyComposerViewController）。
    var deviceOnly: Bool = false

    /// 用户选定的日记日期（yyyy-MM-dd，按 tzName 计日；nil＝发布
    /// 当天。老草稿缺本键时按 nil 解码）。
    var diaryDate: String? = nil
    var diaryInstantMs: Int? = nil
    /// 所属日记本（2026-12-22）：恢复回原本，不再靠“上次用的本”；
    /// 老草稿缺键 nil＝未分类/沿用会话。仅选本不算内容。
    var bookId: String? = nil
    /// 天气/地点是否自动填入（来源随草稿存）：自动值无权单独建草稿；
    /// 老草稿缺键 nil＝来源不明，按手动计（不静默删存量）。
    var weatherAutoFilled: Bool? = nil
    var locationAutoFilled: Bool? = nil
    /// 上次与同步端共同基线的 updatedAt（秒）：双端都改过基线才冲突留副本；
    /// 本机字段不同步。老草稿缺键 nil。
    var syncBaseUpdatedAt: TimeInterval? = nil

    /// 有实质内容：空白篇（全空）不迁入、不展示为有效草稿。
    /// （旧口径“只选心情、没写字的日记不保存”随 entry.mood 字段删除而作废。）
    /// G19：写给口径与草稿箱摘要兜底统一——recipientId != nil 或
    /// recipientName 非空即算有内容（只存了收信人快照、尚未写字也算）。
    var hasContent: Bool {
        if !content.trimmed.isEmpty {
            return true
        }
        // 自动天气/地点不算内容（2026-12-22 空草稿根治）；手动才算。
        if (weather != nil && weatherAutoFilled != true)
            || ((locationName != nil || locationLatitude != nil) && locationAutoFilled != true)
            || recipientId != nil || quoteId != nil {
            return true
        }
        if !(title ?? "").trimmed.isEmpty || !(tags ?? []).isEmpty || diaryDate != nil {
            return true
        }
        if let name = recipientName, !name.isEmpty {
            return true
        }
        if video != nil {
            return true
        }
        if voice != nil {
            return true
        }
        if !(attachments ?? []).isEmpty {
            return true
        }
        return !images.isEmpty
    }
}

/// The original video's identity is independent of refill availability.
enum BearyDraftVideoRecovery {
    enum Intent: Equatable {
        case none
        case localPair(video: String, poster: String, duration: Int)
        case uploadedReference(key: String, posterKey: String, duration: Int)
        case unresolved
    }

    /// Local identifiers are an explicit replacement intent. Never collapse
    /// one missing half into a key-only or no-video publication.
    static func intent(_ video: BearyDraftVideoItem?,
                       hasLocalVideo: Bool, hasLocalPoster: Bool) -> Intent {
        guard let video else { return .none }
        guard let duration = video.duration, duration >= 0 else { return .unresolved }
        if video.localFile != nil || video.posterFile != nil {
            guard let file = video.localFile?.nonBlank, let poster = video.posterFile?.nonBlank,
                  hasLocalVideo, hasLocalPoster else { return .unresolved }
            return .localPair(video: file, poster: poster, duration: duration)
        }
        guard let key = video.serverKey?.nonBlank,
              let posterKey = video.posterKey?.nonBlank else { return .unresolved }
        return .uploadedReference(key: key, posterKey: posterKey, duration: duration)
    }

    static func needsFailedRow(_ video: BearyDraftVideoItem, hasLocalVideo: Bool,
                               hasLocalPoster: Bool) -> Bool {
        intent(video, hasLocalVideo: hasLocalVideo, hasLocalPoster: hasLocalPoster) == .unresolved
    }
}

enum BearyEditVideoIntent {
    case unchanged, removed, replacement, unresolved

    static func classify(_ video: BearyDraftVideoItem?, removed: Bool?,
                         originalKey: String?) -> Self {
        guard let video else {
            return removed == true && originalKey?.nonBlank != nil ? .removed : .unchanged
        }
        if let key = video.serverKey?.nonBlank, key == originalKey { return .unchanged }
        guard video.duration != nil else { return .unresolved }
        if video.serverKey?.nonBlank != nil {
            return video.posterKey?.nonBlank != nil ? .replacement : .unresolved
        }
        guard video.localFile?.nonBlank != nil,
              video.posterFile?.nonBlank != nil || video.posterKey?.nonBlank != nil else {
            return .unresolved
        }
        return .replacement
    }
}

enum BearyVideoReplacementGate {
    static func canInstall(expectedGeneration: Int, currentGeneration: Int,
                           expectedItem: ObjectIdentifier?, currentItem: ObjectIdentifier?,
                           hasDurableVideo: Bool, hasPoster: Bool) -> Bool {
        expectedGeneration == currentGeneration && expectedItem == currentItem
            && hasDurableVideo && hasPoster
    }
}

struct BearyVideoPickScope: Equatable {
    let generation: Int
    let documentGeneration: Int
    let ownerAccountId: Int?
    let currentAccountId: Int?
    let authEpoch: Int
    var expectedVideoItem: ObjectIdentifier? = nil
}

/// Picker presentation identity is deliberately independent of an active
/// video operation. Opening a photo-only picker or canceling cannot cancel
/// an earlier accepted video which is still preparing.
struct BearyVideoPickerPresentation: Equatable {
    let documentGeneration: Int
    let ownerAccountId: Int?
    let currentAccountId: Int?
    let authEpoch: Int
    var replacementItem: ObjectIdentifier? = nil
    // Only the album picker binds this local source ticket. File imports
    // retain their existing presentation/operation contract.
    var localPreviewScope: BearyPickerPreviewScope? = nil

    func operation(generation: Int) -> BearyVideoPickScope {
        BearyVideoPickScope(generation: generation, documentGeneration: documentGeneration,
            ownerAccountId: ownerAccountId, currentAccountId: currentAccountId, authEpoch: authEpoch,
            expectedVideoItem: replacementItem)
    }

    func acceptVideo(current: Self, activeGeneration: inout Int) -> BearyVideoPickScope? {
        guard self == current else { return nil }
        activeGeneration &+= 1
        return operation(generation: activeGeneration)
    }
}

/// The album picker has one aggregate limit. Keep the two independent
/// allowances from presentation and also check the editor before each insert.
struct BearyAlbumPickerCapacity: Equatable {
    enum Filter: Equatable { case photos, videos, mixed }

    private(set) var imageSlots: Int
    private(set) var canAddVideo: Bool

    init(imageCount: Int, maxImages: Int, hasVideo: Bool) {
        imageSlots = max(0, maxImages - imageCount)
        canAddVideo = !hasVideo
    }

    var selection: (filter: Filter, limit: Int)? {
        guard imageSlots > 0 else { return canAddVideo ? (.videos, 1) : nil }
        return canAddVideo ? (.mixed, imageSlots + 1) : (.photos, imageSlots)
    }

    mutating func takeImage(current: Self) -> Bool {
        guard imageSlots > 0, current.imageSlots > 0 else { return false }
        imageSlots -= 1
        return true
    }

    mutating func takeVideo(current: Self) -> Bool {
        guard canAddVideo, current.canAddVideo else { return false }
        canAddVideo = false
        return true
    }
}

/// Single-use identity bound when a picker controller is presented, not when
/// its delegate later returns data. Unrelated controllers cannot consume it.
struct BearyVideoPickerBinding {
    private var controller: ObjectIdentifier?
    private var scope: BearyVideoPickerPresentation?
    private var albumCapacity: BearyAlbumPickerCapacity?

    mutating func bind(controller: ObjectIdentifier, scope: BearyVideoPickerPresentation,
                       albumCapacity: BearyAlbumPickerCapacity? = nil) {
        self.controller = controller
        self.scope = scope
        self.albumCapacity = albumCapacity
    }

    func albumCapacity(for controller: ObjectIdentifier) -> BearyAlbumPickerCapacity? {
        self.controller == controller ? albumCapacity : nil
    }

    mutating func take(controller: ObjectIdentifier) -> BearyVideoPickerPresentation? {
        guard self.controller == controller else { return nil }
        let result = scope
        self.controller = nil
        self.scope = nil
        self.albumCapacity = nil
        return result
    }
}
