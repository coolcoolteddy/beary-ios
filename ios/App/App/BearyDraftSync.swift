import Foundation

// ===== 草稿同步 v1（2026-12-07，sync-additions item 1/5）=====
// 同步文字、元数据与媒体字节（摆设审计第 4 条补字节腿）：标题/正文 +
// payload JSON（图片 key、标签、天气、位置、可见性、时区、引用快照、
// 视频 key、mediaHashes 清单）；字节按内容哈希走既有媒体腿——iCloud
// Draft 记录 mediaHashes/mediaAssets 平行列表、LAN negotiate/commit
// + 媒体会话。未上传的本地文件在出集时物化进内容寻址媒体缓存并补
// key（只改出集副本，不改本地草稿）；只留本机草稿整条不进集，
// 字节同样不外发。失败整腿重试，本地草稿与字节不动。
// 合并 last-write-wins 按 updatedAt（毫秒），同毫秒按 BearySyncTieBreak
// 内容键字典序定胜负（墓碑 tie 仍胜活记录）；删除走墓碑（deleted=1），供其他
// 设备传播删除；upsert 会清掉墓碑（复活）。
//
// 触发与 BearyEntrySync 同口径：登录后 kick、回前台 kick、本地草稿改动后 kick
// （3 秒防抖合批）；退出登录复位。失败静默，下次 kick 重试，不弹 toast。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await。

// MARK: - 线路类型

/// 服务端 beary_drafts 行（GET /beary/api/drafts 回包元素；updatedAt 为毫秒）。
struct BearyDraftSyncRecord: Codable, Equatable {
    var draftId: String
    var title: String?
    var content: String
    var payload: String
    var updatedAt: Int64
    var deleted: Int
}

/// A merged projection is not a remote acknowledgement.
struct BearyDraftExchangeReceipt {
    let records: [BearyDraftSyncRecord]
    let confirmedRemoteRecords: [BearyDraftSyncRecord]

    static func unproven(_ records: [BearyDraftSyncRecord]) -> Self {
        Self(records: records, confirmedRemoteRecords: [])
    }
}

struct BearyDraftDeletionLease: Equatable {
    let account: [String: Int64]
    let local: [String: Int64]

    var stamps: [String: Int64] {
        BearyDraftSync.mergedPendingDeleteMs(account, local)
    }
}

enum BearyDraftDeletionSettlement {
    /// Neither an older nor an equal-time live reply can revive a deletion.
    static func recordsForApply(_ records: [BearyDraftSyncRecord],
                                pending: [String: Int64]) -> [BearyDraftSyncRecord] {
        records.filter { record in
            guard record.deleted == 0, let stamp = pending[record.draftId] else { return true }
            return record.updatedAt > stamp
        }
    }

    /// Only an actual remote receipt can confirm the newest pending stamp;
    /// a live winner additionally needs the matching persisted local row.
    static func confirmedDeletionIDs(receipt: BearyDraftExchangeReceipt,
                                     pending: [String: Int64],
                                     persistedAbsent: Set<String>, persistedLive: Set<String>) -> Set<String> {
        let returned = Dictionary(grouping: receipt.records, by: \.draftId)
        let proved = Dictionary(grouping: receipt.confirmedRemoteRecords, by: \.draftId)
        let confirmed: [String] = proved.compactMap { id, values in
            guard values.count == 1, let record = values.first,
                  let stamp = pending[id], returned[id]?.count == 1,
                  returned[id]?.first == record else { return nil }
            if record.deleted == 1, record.updatedAt >= stamp, persistedAbsent.contains(id) { return id }
            if record.deleted == 0, record.updatedAt > stamp, persistedLive.contains(id) { return id }
            return nil
        }
        return Set(confirmed)
    }
}

struct BearyDraftExchangeOwner {
    let accountId: Int
    let authEpoch: Int
    let sessionGeneration: Int
    let clearEpoch: Int
    let admittedAtCapture: Bool

    // Capture before the source request or LAN decode/queue handoff, not
    // when the old payload is ready for commit.
    init(accountId: Int) {
        self.accountId = accountId
        authEpoch = BearyAPI.shared.authEpoch
        sessionGeneration = SessionManager.shared.currentSessionGeneration
        clearEpoch = BearyCloudKitCheckpointStore.currentClearEpoch
        admittedAtCapture = !BearyLocalClearDurableState.hasUnresolved
    }

    func isCurrent() -> Bool {
        let current = SessionManager.shared.currentUser?.id
            ?? (SessionManager.shared.identityResolved ? SessionManager.localAccountId : nil)
        return admittedAtCapture && !BearyLocalClearDurableState.hasUnresolved
            && current == accountId && BearyAPI.shared.authEpoch == authEpoch
            && SessionManager.shared.currentSessionGeneration == sessionGeneration
            && BearyCloudKitCheckpointStore.currentClearEpoch == clearEpoch
    }
}

/// Same-version media recovery has no authority to replace a draft.
enum BearyDraftAssetPushPlan: Equatable {
    case skip
    case replace
    case repairAssets([String])

    static func decide(local: BearyDraftSyncRecord, remote: BearyDraftSyncRecord,
                       localHashes: [String], remoteHashes: [String],
                       mirrorHashes: [String]) -> Self {
        guard local.draftId == remote.draftId else { return .skip }
        if local.updatedAt > remote.updatedAt
            || (local.updatedAt == remote.updatedAt && local.deleted != 0 && remote.deleted == 0) {
            return .replace
        }
        guard local.updatedAt == remote.updatedAt, local.deleted == 0, remote.deleted == 0 else {
            return .skip
        }
        let missing = Set(localHashes).intersection(remoteHashes).subtracting(mirrorHashes).sorted()
        return missing.isEmpty ? .skip : .repairAssets(missing)
    }
}

/// Build an append-only asset array without depending on archived CKAsset
/// URLs. Every retained hash must have verified local bytes before sending.
enum BearyDraftAssetReattachment {
    static func build(existing: [String], requested: [String], remoteOwned: Set<String>,
                      verifiedURL: (String) -> URL?) -> [(String, URL)]? {
        guard Set(existing).count == existing.count,
              existing.allSatisfy({ remoteOwned.contains($0) }) else { return nil }
        var result: [(String, URL)] = []
        for hash in existing {
            guard let url = verifiedURL(hash) else { return nil }
            result.append((hash, url))
        }
        var seen = Set(existing)
        for hash in requested where remoteOwned.contains(hash) && seen.insert(hash).inserted {
            guard let url = verifiedURL(hash) else { continue }
            result.append((hash, url))
        }
        return result.count > existing.count ? result : nil
    }
}

/// Identity, rather than equal content or timestamps, owns the provider
/// lease. The optional mirror baseline may legitimately be absent.
enum BearyDraftSendOwnership {
    static func sameIdentity<T: AnyObject>(current: T?, sent: T?) -> Bool {
        switch (current, sent) {
        case (.none, .none): return true
        case (.some(let current), .some(let sent)): return current === sent
        default: return false
        }
    }
}

/// One SDK engine's serial send lifecycle. If a second will-send arrives
/// before the first did-send, fail closed for draft leases until both end.
struct BearyDraftSendCycle {
    let engineID: ObjectIdentifier
    let token = UUID()
    private(set) var depth = 1
    private(set) var ambiguous = false

    init(engine: AnyObject) { engineID = ObjectIdentifier(engine) }

    func permits(engine: AnyObject, token: UUID) -> Bool {
        engineID == ObjectIdentifier(engine) && self.token == token && !ambiguous
    }

    mutating func overlap() {
        depth += 1
        ambiguous = true
    }

    mutating func finish(engine: AnyObject) -> Bool {
        guard engineID == ObjectIdentifier(engine), depth > 0 else { return false }
        depth -= 1
        return depth == 0
    }
}

/// 草稿全集交换线形（WebDAV drafts.json 与 LAN opSyncDrafts 共用）。
struct BearyDraftSyncList: Codable {
    var drafts: [BearyDraftSyncRecord]
}

/// GET /beary/api/drafts 回包。
struct BearyDraftSyncListResponse: Decodable {
    var drafts: [BearyDraftSyncRecord]?
    var hasMore: Bool?
}

/// POST /beary/api/drafts 回包（applied=false = 服务端已有更新版本，本次忽略）。
struct BearyDraftSyncOkResponse: Decodable {
    var ok: Bool?
    var applied: Bool?
}

// MARK: - payload（随 BearyDraft 走的元数据；本机文件名一律不进 payload）

/// 图项的同步形态：只留服务端 key 与上传态；localFile/liveVideoFile/
/// originalFile 是本机路径，不同步（远端合并且本地同 key 项会从本机补回文件）。
struct BearyDraftSyncImage: Codable {
    var serverKey: String?
    var liveVideoKey: String?
    var state: BearyDraftImageState
    var uploadMode: String?
    var originalBytes: Int?
    var originalOversize: Bool
}

/// 视频项的同步形态：只留服务端 key 与元数据；localFile/posterFile 不同步。
struct BearyDraftSyncVideo: Codable {
    var serverKey: String?
    var posterKey: String?
    var duration: Int?
    var width: Int?
    var height: Int?
    var state: BearyDraftImageState
    var isOriginal: Bool
}

/// 草稿元数据全量（BearyDraft 除标题/正文/updatedAt 之外的可同步字段；
/// lastPublishFailure/sourcePublished 是本机发布态，不同步）。
struct BearyDraftSyncPayload: Codable {
    var images: [BearyDraftSyncImage]
    var video: BearyDraftSyncVideo?
    var weather: String?
    var temperature: Int?
    var locationName: String?
    var locationDistrict: String?
    var locationLatitude: Double?
    var locationLongitude: Double?
    var locationCountry: String?
    var locationRegion: String?
    var locationCity: String?
    var locationStreet: String?
    var visibilitySegmentIndex: Int
    var tags: [String]?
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
    var quoteVisibility: String?
    var quoteDeleted: Bool
    var tzName: String?
    var clientReq: String
    /// 语音/附件/日记日期元数据（专家审计 20 主要3）：此前
    /// payload 无此三项，远端整篇覆盖会把本地语音、附件、
    /// 选定日期抹掉。只同步元数据，字节腿未接（见 PR 未做）；
    /// 老 payload 缺键按 nil 解码。
    var voice: BearyDraftVoiceItem? = nil
    var attachments: [BearyDiaryAttachment]? = nil
    var diaryDate: String? = nil
    var diaryInstantMs: Int? = nil
    /// 媒体字节清单（摆设审计第 4 条）：本草稿引用的全部内容
    /// 哈希（图/实况/视频/海报/附件/语音），字节腿按
    /// 此清单搬运；老 payload 缺键按 nil 解码（字节腿无清单
    /// 可搬，元数据照常合并，下轮出集补齐）。
    var mediaHashes: [String]? = nil
    /// 语音字节内容哈希（voiceId 不是哈希，单列；字节落
    /// 媒体缓存后对端装回语音库）。老 payload 缺键 nil。
    var voiceHash: String? = nil
    /// 日记本与自动值来源随草稿同步（2026-12-22）；老 payload 缺键 nil。
    var bookId: String? = nil
    var weatherAutoFilled: Bool? = nil
    var locationAutoFilled: Bool? = nil
}

// MARK: - 合并结果

struct BearyDraftSyncMergeOutcome {
    var upserts: [BearyDraft] = []
    var deletedIds: [String] = []
    /// 本地赢过远端记录的草稿：服务端仍是旧版，须在本轮推上去收敛。
    var forcePushIds: Set<String> = []
}

// MARK: - 同步引擎

final class BearyDraftSync {
    static let shared = BearyDraftSync()
    private init() {}

    /// GET 单页行数（与服务端 limit 上限一致）。
    static let pageLimit = 50
    /// 本地改动后合批防抖（秒）：编辑器连续保存只在停笔后跑一轮。
    static let changeDebounceSeconds: TimeInterval = 3

    private let queue = DispatchQueue(label: "beary.draftSync")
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

    /// 同步水位（只在同步串行队列上读写，不另加锁）。
    private struct SyncState: Codable, Equatable {
        var lastPullMs: Int64 = 0
        var lastPushMs: Int64 = 0
        var pendingDeletes: [String] = []
        /// 待删墓碑毫秒（draftId -> 删除时刻）；老队列无此表，
        /// 迁移时以 lastPushMs 充数（不制造假最新墓碑盖远端新改）。
        var pendingDeleteMs: [String: Int64] = [:]
    }

    private static func stateFileURL(accountId: Int) -> URL? {
        guard let base = BearyPaths.appSupport else { return nil }
        return base.appendingPathComponent("beary_draft_sync_\(accountId).json")
    }

    private func loadState(accountId: Int) -> SyncState {
        // 损坏守卫（专家审计 20 主要9）：状态文件在却解不出与
        // 真没有严格区分——此前回空状态，pendingDeletes 墓碑
        // 丢失且下一次 saveState 整表覆盖坏文件。损坏先隔离、
        // last-good 自愈；双坏回空，原文件已隔离保留。
        guard let url = BearyDraftSync.stateFileURL(accountId: accountId),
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

    /// Settlement must not interpret a quarantined/missing state as empty.
    private func strictState(accountId: Int) -> SyncState? {
        guard let url = Self.stateFileURL(accountId: accountId) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            guard !BearyStoreSchema.isNewerThanSupported(data) else { return nil }
            return try BearyJSON.decoder.decode(SyncState.self, from: data)
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            return BearyAuxStoreGuard.completeExportFile(SyncState.self, at: url, empty: SyncState())
        } catch { return nil }
    }

    @discardableResult
    private func saveState(_ state: SyncState, accountId: Int) -> Bool {
        guard let url = BearyDraftSync.stateFileURL(accountId: accountId),
              // D23 高版本只读先判，免得把高版本当损坏隔离；再走
              // 损坏守卫：现有文件损坏时隔离并中止覆盖（20 主要9）。
              // 对象信封只并入 schemaVersion 键，SyncState 解码照常。
              BearyStoreSchema.mayWrite(to: url),
              BearyAuxStoreGuard.mayOverwriteFile(at: url, validate: {
                  (try? BearyJSON.decoder.decode(SyncState.self, from: $0)) != nil
              }),
              let data = BearyStoreSchema.encodeObject(state, encoder: BearyJSON.encoder) else { return false }
        do {
            try data.writeAtomically(to: url)
            guard try Data(contentsOf: url) == data, strictState(accountId: accountId) == state else { return false }
        } catch { return false }
        BearyAuxStoreGuard.saveLastGood(data, for: url)
        return true
    }

    // MARK: - 纯函数：编码 / 解码 / 合并（可单测）

    /// 草稿 updatedAt（秒）转线路毫秒。
    static func updatedAtMs(of draft: BearyDraft) -> Int64 {
        return draft.updatedAt.clampedMsFromSeconds
    }

    /// 草稿引用的媒体内容哈希清单（只认 64 位十六进制哈希
    /// key，服务端旧 key 不进字节腿）。voiceHash 由出集物化
    /// 传入（语音文件不在媒体缓存时现算现装）。
    static func mediaHashes(for draft: BearyDraft, voiceHash: String? = nil) -> [String] {
        var hashes: [String] = []
        func add(_ key: String?) {
            guard let key, BearyCloudKitSync.isContentHash(key),
                  !hashes.contains(key) else { return }
            hashes.append(key)
        }
        for item in draft.images {
            add(item.serverKey)
            add(item.liveVideoKey)
        }
        add(draft.video?.serverKey)
        add(draft.video?.posterKey)
        for attachment in draft.attachments ?? [] {
            add(attachment.contentHash)
        }
        add(voiceHash)
        return hashes
    }

    /// payload JSON 里的媒体清单（iCloud 映射/LAN 协商用；
    /// 解不出回空，不拦元数据腿）。
    static func mediaHashes(inPayload payload: String, cloudLegacyReferences: Bool = false) -> [String] {
        guard let data = payload.data(using: .utf8),
              let decoded = try? BearyJSON.decoder.decode(
                BearyDraftSyncPayload.self, from: data) else { return [] }
        var owned = Set(decoded.images.flatMap { [$0.serverKey, $0.liveVideoKey].compactMap { $0 } })
        if let key = decoded.video?.serverKey { owned.insert(key) }
        if let key = decoded.video?.posterKey { owned.insert(key) }
        if let key = decoded.voiceHash { owned.insert(key) }
        owned.formUnion((decoded.attachments ?? []).compactMap { $0.contentHash })
        // CloudKit older payloads may genuinely predate the explicit
        // directory. Their actual image/video/attachment keys are still
        // authorities for byte recovery. Do not broaden an explicit empty,
        // null, or malformed manifest, and do not include quote snapshots.
        if cloudLegacyReferences, decoded.mediaHashes == nil,
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           object["media_hashes"] == nil, object["mediaHashes"] == nil {
            if decoded.voice == nil, let voiceHash = decoded.voiceHash {
                var nonVoice = Set(decoded.images.flatMap { [$0.serverKey, $0.liveVideoKey].compactMap { $0 } })
                if let key = decoded.video?.serverKey { nonVoice.insert(key) }
                if let key = decoded.video?.posterKey { nonVoice.insert(key) }
                nonVoice.formUnion((decoded.attachments ?? []).compactMap { $0.contentHash })
                if !nonVoice.contains(voiceHash) { owned.remove(voiceHash) }
            }
            return owned.filter { BearyCloudKitSync.isContentHash($0) }.sorted()
        }
        return (decoded.mediaHashes ?? []).filter {
            owned.contains($0) && BearyCloudKitSync.isContentHash($0)
        }
    }

    /// Strip legacy reference snapshots before comparing/relaying a peer's
    /// payload, preserving unknown metadata and user-authored fields.
    static func referenceOnlyRecord(_ record: BearyDraftSyncRecord) -> BearyDraftSyncRecord {
        guard record.deleted == 0,
              let data = record.payload.data(using: .utf8),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return record
        }
        var changed = false
        for key in ["quote_author_name", "quote_author_avatar", "quote_created_at",
                    "quote_content", "quote_is_public", "quote_visibility",
                    "quoteAuthorName", "quoteAuthorAvatar", "quoteCreatedAt",
                    "quoteContent", "quoteIsPublic", "quoteVisibility"] {
            if object.removeValue(forKey: key) != nil { changed = true }
        }
        for key in ["quote_images", "quoteImages"] {
            if let images = object[key] as? [String], !images.isEmpty {
                object[key] = [String]()
                changed = true
            }
        }
        for key in ["media_hashes", "mediaHashes"] {
            if let hashes = object[key] as? [String] {
                let owned = mediaHashes(inPayload: record.payload)
                if hashes != owned {
                    object[key] = owned
                    changed = true
                }
            }
        }
        guard changed,
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let payload = String(data: data, encoding: .utf8) else { return record }
        var out = record
        out.payload = payload
        return out
    }

    /// 草稿 → payload JSON（本机文件名字段不进 payload）。
    static func payloadJSON(for source: BearyDraft, voiceHash: String? = nil) -> String? {
        let draft = source.quoteReferenceOnly
        let payload = BearyDraftSyncPayload(
            images: draft.images.map { item in
                BearyDraftSyncImage(
                    serverKey: item.serverKey,
                    liveVideoKey: item.liveVideoKey,
                    state: item.state,
                    uploadMode: item.uploadMode,
                    originalBytes: item.originalBytes,
                    originalOversize: item.originalOversize)
            },
            video: draft.video.map { video in
                BearyDraftSyncVideo(
                    serverKey: video.serverKey,
                    posterKey: video.posterKey,
                    duration: video.duration,
                    width: video.width,
                    height: video.height,
                    state: video.state,
                    isOriginal: video.isOriginal)
            },
            weather: draft.weather,
            temperature: draft.temperature,
            locationName: draft.locationName,
            locationDistrict: draft.locationDistrict,
            locationLatitude: draft.locationLatitude,
            locationLongitude: draft.locationLongitude,
            locationCountry: draft.locationCountry,
            locationRegion: draft.locationRegion,
            locationCity: draft.locationCity,
            locationStreet: draft.locationStreet,
            visibilitySegmentIndex: draft.visibilitySegmentIndex,
            tags: draft.tags,
            recipientId: draft.recipientId,
            recipientName: draft.recipientName,
            recipientAvatar: draft.recipientAvatar,
            quoteId: draft.quoteId,
            quoteAuthorName: draft.quoteAuthorName,
            quoteAuthorAvatar: draft.quoteAuthorAvatar,
            quoteCreatedAt: draft.quoteCreatedAt,
            quoteContent: draft.quoteContent,
            quoteImages: draft.quoteImages,
            quoteIsPublic: draft.quoteIsPublic,
            quoteVisibility: draft.quoteVisibility,
            quoteDeleted: draft.quoteDeleted,
            tzName: draft.tzName,
            clientReq: draft.clientReq,
            voice: draft.voice,
            attachments: draft.attachments,
            diaryDate: draft.diaryDate,
            diaryInstantMs: draft.diaryInstantMs,
            mediaHashes: mediaHashes(for: draft, voiceHash: voiceHash),
            voiceHash: voiceHash,
            bookId: draft.bookId,
            weatherAutoFilled: draft.weatherAutoFilled,
            locationAutoFilled: draft.locationAutoFilled)
        guard let data = try? BearyJSON.encoder.encode(payload) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 服务端记录 → 本地草稿（图/视频项只有服务端 key，无本机文件；
    /// payload 解不出时返回 nil，调用方跳过该行、不整批作废）。
    static func draft(from record: BearyDraftSyncRecord) -> BearyDraft? {
        guard let data = record.payload.data(using: .utf8),
              let payload = try? BearyJSON.decoder.decode(BearyDraftSyncPayload.self, from: data) else {
            return nil
        }
        var draft = BearyDraft(
            draftId: record.draftId,
            content: record.content,
            images: payload.images.map { item in
                BearyDraftImageItem(
                    localFile: nil,
                    serverKey: item.serverKey,
                    state: item.state,
                    liveVideoKey: item.liveVideoKey,
                    liveVideoFile: nil,
                    uploadMode: item.uploadMode,
                    originalFile: nil,
                    originalBytes: item.originalBytes,
                    originalOversize: item.originalOversize)
            },
            clientReq: payload.clientReq,
            updatedAt: TimeInterval(record.updatedAt) / 1000,
            weather: payload.weather,
            recipientId: payload.recipientId,
            recipientName: payload.recipientName,
            recipientAvatar: payload.recipientAvatar,
            quoteId: payload.quoteId,
            quoteAuthorName: payload.quoteAuthorName,
            quoteAuthorAvatar: payload.quoteAuthorAvatar,
            quoteCreatedAt: payload.quoteCreatedAt,
            quoteContent: payload.quoteContent,
            quoteImages: payload.quoteImages,
            quoteIsPublic: payload.quoteIsPublic,
            quoteDeleted: payload.quoteDeleted)
        draft.title = record.title
        draft.temperature = payload.temperature
        draft.locationName = payload.locationName
        draft.locationDistrict = payload.locationDistrict
        draft.locationLatitude = payload.locationLatitude
        draft.locationLongitude = payload.locationLongitude
        draft.locationCountry = payload.locationCountry
        draft.locationRegion = payload.locationRegion
        draft.locationCity = payload.locationCity
        draft.locationStreet = payload.locationStreet
        draft.visibilitySegmentIndex = payload.visibilitySegmentIndex
        draft.tags = payload.tags
        draft.quoteVisibility = payload.quoteVisibility
        draft.tzName = payload.tzName
        draft.voice = payload.voice
        draft.attachments = payload.attachments
        draft.diaryDate = payload.diaryDate
        draft.diaryInstantMs = payload.diaryInstantMs
        draft.bookId = payload.bookId
        draft.weatherAutoFilled = payload.weatherAutoFilled
        draft.locationAutoFilled = payload.locationAutoFilled
        // 远端版即共同基线（冲突判定用，本机字段）。
        draft.syncBaseUpdatedAt = TimeInterval(record.updatedAt) / 1000
        if let video = payload.video {
            var videoItem = BearyDraftVideoItem()
            videoItem.serverKey = video.serverKey
            videoItem.posterKey = video.posterKey
            videoItem.duration = video.duration
            videoItem.width = video.width
            videoItem.height = video.height
            videoItem.state = video.state
            videoItem.isOriginal = video.isOriginal
            draft.video = videoItem
        }
        return draft.quoteReferenceOnly
    }

    /// 远端赢时的合并：远端全文为准；同 serverKey 的本地图项/视频保留本机文件
    /// （localFile/liveVideoFile/posterFile）；本地独有的待传项（无 serverKey、
    /// 只在本机存在）追加保留，不丢本地未上传的工作；已上传但远端列表里没有的
    /// 图按远端为准（不复活，字节在服务端还在，引用可由远端版本决定）。
    static func mergedDraft(remote: BearyDraft, local: BearyDraft,
                            materializedLocal: BearyDraft? = nil) -> BearyDraft {
        var out = remote
        // Only the locally generated outgoing projection of this exact
        // version can identify a pending item before the stored key exists.
        // Never infer that identity from untrusted remote content or text.
        let projected = materializedLocal.flatMap {
            $0.draftId == local.draftId && $0.clientReq == local.clientReq &&
                updatedAtMs(of: $0) == updatedAtMs(of: local) &&
                $0.images.count == local.images.count ? $0.images : nil
        }
        var consumed = Set<Int>()
        var images: [BearyDraftImageItem] = []
        for item in remote.images {
            guard let key = item.serverKey,
                  let index = local.images.indices.first(where: { index in
                      guard !consumed.contains(index) else { return false }
                      let candidate = local.images[index]
                      if let stored = candidate.serverKey {
                          return stored == key &&
                              (candidate.liveVideoKey ?? projected?[index].liveVideoKey) == item.liveVideoKey
                      }
                      return BearyCloudKitSync.isContentHash(key) &&
                          projected?[index].serverKey == key &&
                          projected?[index].liveVideoKey == item.liveVideoKey &&
                          // A missing local live component is not equivalent
                          // to a remote still photo.
                          (candidate.liveVideoFile == nil || item.liveVideoKey != nil)
                  }) else {
                images.append(item)
                continue
            }
            consumed.insert(index)
            var matched = local.images[index]
            if matched.serverKey == nil {
                // Byte-backed outgoing projection was accepted with this
                // key; keep its local filenames for editing/preview.
                matched.serverKey = key
                matched.state = .uploaded
            }
            if matched.liveVideoKey == nil { matched.liveVideoKey = item.liveVideoKey }
            images.append(matched)
        }
        // Match by occurrence, not by a set of hashes: intentionally repeated
        // images and unmatched local pending work must survive.
        for index in local.images.indices where local.images[index].serverKey == nil && !consumed.contains(index) {
            images.append(local.images[index])
        }
        out.images = images
        if let remoteVideo = out.video {
            if let localVideo = local.video,
               let remoteKey = remoteVideo.serverKey,
               remoteKey == localVideo.serverKey {
                out.video = localVideo
            }
        } else if let localVideo = local.video, localVideo.serverKey == nil {
            out.video = localVideo
        }
        // 语音/附件/日期不被远端整篇覆盖抹掉（20 主要3）：
        // 远端无此项保留本地；附件按 id 并集（本地项带本机
        // 字节引用，远端同 id 不覆盖本地项）；只留本机标记
        // 以本地为准，远端记录永远不能把它改回可同步。
        if out.voice == nil {
            out.voice = local.voice
        } else if var remoteVoice = out.voice,
                  let localVoice = local.voice,
                  remoteVoice.voiceId == localVoice.voiceId,
                  (remoteVoice.transcriptText ?? "").isEmpty,
                  let localText = localVoice.transcriptText,
                  !localText.isEmpty,
                  localVoice.transcriptState != "transcribing" {
            // 旧版设备推的 voice 无转录字段：同录音的本地转录
            // 文本补回，不被远端整篇覆盖抹掉（R3 10 B-M01）。
            // 只补文本：state／inserted 与远端正文绑定，不整包
            // 复制（在途态补过去会对端误判仍在转录）；补入后
            // state 归一 done，与镜像播种同口径。远端文本非空
            // 时仍按整篇 LWW，不逐字段拼接。
            remoteVoice.transcriptText = localText
            remoteVoice.transcriptState = "done"
            out.voice = remoteVoice
        }
        if out.diaryDate == nil && out.diaryInstantMs == nil {
            out.diaryDate = local.diaryDate
            if let instant = local.diaryInstantMs {
                out.diaryInstantMs = instant
                out.tzName = local.tzName
            }
        }
        let localAttachmentIds = Set((local.attachments ?? []).map { $0.id })
        let mergedAttachments = (local.attachments ?? [])
            + (out.attachments ?? []).filter {
                !localAttachmentIds.contains($0.id)
            }
        out.attachments = mergedAttachments.nilIfEmpty
        out.deviceOnly = local.deviceOnly
        out.committedReceipt = remote.clientReq == local.clientReq ? local.committedReceipt : nil
        return out.quoteReferenceOnly
    }

    /// 草稿记录内容键（tie-break 用）：标题／正文／payload 逐字段比。
    /// payload 先规范化（键排序重序列化）：JSONEncoder 不保证键序，
    /// 同一版 payload 两次编码键序可不同、远端存的又是另一台设备
    /// 编的——不规范化同版键也不同，会无谓 upsert／forcePush 互推。
    static func tieKey(of record: BearyDraftSyncRecord) -> [String] {
        [record.title ?? "", record.content, canonicalPayload(referenceOnlyRecord(record).payload)]
    }

    /// 本地草稿内容键：payload 现编后同样规范化，与远端记录同口径比。
    static func tieKey(of draft: BearyDraft) -> [String] {
        [draft.title ?? "", draft.content, canonicalPayload(payloadJSON(for: draft) ?? "")]
    }

    /// payload JSON 规范化：解析后按 sortedKeys 重序列化；
    /// 解不出（非 JSON）原样返回，仍是确定性键。
    static func canonicalPayload(_ payload: String) -> String {
        guard let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let out = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: out, encoding: .utf8) else { return payload }
        return text
    }

    /// 一批远端记录与本地草稿合并（last-write-wins 按 updatedAt 毫秒；
    /// 同毫秒内容键字典序大者胜：远端胜覆盖、本地胜 forcePush
    /// 带出去，两台设备必收敛同一版；内容键相同不动）。
    static func merge(records: [BearyDraftSyncRecord], localDrafts: [BearyDraft],
                      materializedLocalRecords: [BearyDraftSyncRecord] = []) -> BearyDraftSyncMergeOutcome {
        var outcome = BearyDraftSyncMergeOutcome()
        let localProjections = Dictionary(grouping: materializedLocalRecords.filter { $0.deleted == 0 }, by: \.draftId)
        var localById: [String: BearyDraft] = [:]
        for draft in localDrafts {
            localById[draft.draftId] = draft
        }
        for record in records {
            guard let remote = draft(from: record) else { continue }
            let local = localById[record.draftId]
            // 只留本机草稿不被远端覆盖/删除（20 主要3）：它从
            // 不外发，远端同 id 记录只可能是旧副本或毒记录。
            if let local = local, local.deviceOnly { continue }
            if record.deleted != 0 {
                if let local = local {
                    if updatedAtMs(of: local) > record.updatedAt {
                        outcome.forcePushIds.insert(record.draftId)
                    } else {
                        outcome.deletedIds.append(record.draftId)
                    }
                }
                continue
            }
            if let local = local {
                let localMs = updatedAtMs(of: local)
                if BearySyncTieBreak.candidateWins(
                    candidateStamp: record.updatedAt, candidateKey: tieKey(of: record),
                    existingStamp: localMs, existingKey: tieKey(of: local)) {
                    // 双端冲突留副本（2026-12-22）：本地与远端都改过共同
                    // 基线且内容不同，本地版另存确定性 id 副本不覆盖；
                    // 顺序同步（本地未改过基线）不造副本。
                    let baseMs = local.syncBaseUpdatedAt.map { Int64(($0 * 1000).rounded()) }
                    if let baseMs = baseMs, localMs != baseMs, record.updatedAt != baseMs,
                       local.content != remote.content || (local.title ?? "") != (remote.title ?? "") {
                        var copy = local
                        copy.draftId = local.draftId + "-conflict-" + String(localMs)
                        copy.clientReq = copy.draftId
                        copy.syncBaseUpdatedAt = nil
                        if localById[copy.draftId] == nil {
                            outcome.upserts.append(copy)
                            outcome.forcePushIds.insert(copy.draftId)
                        }
                    }
                    let projection = localProjections[local.draftId].flatMap { rows in
                        rows.count == 1 ? draft(from: rows[0]) : nil
                    }
                    outcome.upserts.append(mergedDraft(remote: remote, local: local, materializedLocal: projection))
                } else if tieKey(of: record) == tieKey(of: local),
                          record.updatedAt == localMs,
                          local.syncBaseUpdatedAt.map({ Int64(($0 * 1000).rounded()) }) != record.updatedAt {
                    // 同版同毫秒回读：内容不动，共同基线推进到本版
                    // （首次记下、旧基线过期也推进；不推进的话本地
                    // 改过已推送后，对端顺序改版会被误判双改造副本）。
                    var based = local
                    based.syncBaseUpdatedAt = TimeInterval(record.updatedAt) / 1000
                    outcome.upserts.append(based)
                } else if BearySyncTieBreak.candidateWins(
                    candidateStamp: localMs, candidateKey: tieKey(of: local),
                    existingStamp: record.updatedAt, existingKey: tieKey(of: record)) {
                    outcome.forcePushIds.insert(record.draftId)
                }
            } else {
                outcome.upserts.append(remote)
            }
        }
        return outcome
    }

    /// 全集交换合并（transport 腿用）：per-id LWW 按 updatedAt
    /// 毫秒；同毫秒墓碑胜活记录，活记录同毫秒内容键字典序大者
    /// 胜（与 merge() 同口径，不看本地／远端位置）。返回集即
    /// transport 存回远端／回给调用方的全集（含墓碑，不清理——
    /// 清了长期离线设备会复活已删草稿）。
    static func mergedSet(local: [BearyDraftSyncRecord],
                          remote: [BearyDraftSyncRecord]) -> [BearyDraftSyncRecord] {
        var byId: [String: BearyDraftSyncRecord] = [:]
        for record in remote.map({ referenceOnlyRecord($0) }) { byId[record.draftId] = record }
        for record in local.map({ referenceOnlyRecord($0) }) {
            guard let existing = byId[record.draftId] else {
                byId[record.draftId] = record
                continue
            }
            if BearySyncTieBreak.candidateWins(
                candidateStamp: record.updatedAt, candidateKey: tieKey(of: record),
                candidateDeleted: record.deleted != 0,
                existingStamp: existing.updatedAt, existingKey: tieKey(of: existing),
                existingDeleted: existing.deleted != 0) {
                byId[record.draftId] = record
            }
        }
        return byId.values.sorted { $0.draftId < $1.draftId }
    }

    /// 本地草稿 -> 同步记录（payload 编不出回 nil，该篇本轮不进腿）。
    static func record(for draft: BearyDraft, voiceHash: String? = nil) -> BearyDraftSyncRecord? {
        // 只留本机草稿绝不进同步集（20 主要3 共享门）：此前
        // localSnapshot 全量取草稿，只留本机正文照样外发。
        guard !draft.deviceOnly,
              let payload = payloadJSON(for: draft, voiceHash: voiceHash) else { return nil }
        return BearyDraftSyncRecord(
            draftId: draft.draftId, title: draft.title, content: draft.content,
            payload: payload, updatedAt: updatedAtMs(of: draft), deleted: 0)
    }

    /// 出集物化（摆设审计第 4 条）：未上传的本地媒体文件读
    /// 字节进内容寻址媒体缓存、给副本补哈希 key，语音/附件
    /// 同样装入缓存并算哈希。只改出集副本，本地草稿与原
    /// 文件不动；读不到字节的项原样出集（元数据先行，字节
    /// 下轮重试，不因一份坏文件拦整条草稿）。大文件流式装入
    /// （installMediaFile），不整份进内存。
    static func materializedImageKey(
        _ item: BearyDraftImageItem,
        cachePreview: (String) -> String?,
        cacheOriginal: (String) -> String?
    ) -> String? {
        if let key = item.serverKey { return key }
        if item.uploadMode == "original" {
            // The original mode is deliberate. Never silently export the
            // smaller preview when its full-quality bytes are unavailable.
            return item.originalFile.flatMap(cacheOriginal)
        }
        // A pending photo with an original but no chosen quality must not be
        // permanently assigned the preview key before the choice is made.
        if item.uploadMode == nil, item.originalFile != nil { return nil }
        return item.localFile.flatMap(cachePreview)
    }

    static func materializedForSync(
        _ draft: BearyDraft, accountId: Int
    ) -> (draft: BearyDraft, voiceHash: String?) {
        guard !draft.deviceOnly else { return (draft, nil) }
        var out = draft
        let clearTicket = BearyLocalClearDurableState.captureLocalMutation()
        func cacheFile(_ url: URL?) -> String? {
            guard let url, FileManager.default.fileExists(atPath: url.path),
                  let hash = BearyDiaryAttachmentStore.fileHash(at: url)
            else { return nil }
            if BearyCloudKitSync.localMediaFileURL(forKey: hash) == nil {
                _ = BearyCloudKitSync.installMediaFile(
                    from: url, expectedHash: hash)
            }
            return BearyCloudKitSync.localMediaFileURL(forKey: hash) != nil
                ? hash : nil
        }
        func cacheOriginal(_ name: String) -> String? {
            // Reuse the publishing path's privacy and image validation. Raw
            // original bytes may include GPS and must never enter sync cache.
            guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
                  let raw = BearyDraftImageStore.originalData(for: name, accountId: accountId),
                  let stripped = BearyOriginalImageData.strippedGPSData(raw),
                  let mime = BearyOriginalImageData.mimeType(of: stripped),
                  BearyOriginalImageData.originalUploadMimeTypes.contains(mime),
                  let size = BearyOriginalImageData.pixelSize(of: stripped),
                  size.width > 0, size.height > 0,
                  BearyLocalClearDurableState.acceptsLocalMutation(clearTicket)
            else { return nil }
            let key = BearyCloudKitSync.cacheMediaData(stripped, editorClearTicket: clearTicket)
            guard BearyLocalClearDurableState.acceptsLocalMutation(clearTicket),
                  BearyCloudKitSync.localMediaFileURL(forKey: key) != nil else { return nil }
            return key
        }
        for index in out.images.indices {
            if out.images[index].serverKey == nil,
               let hash = materializedImageKey(out.images[index], cachePreview: { name in
                   cacheFile(BearyDraftImageStore.fileURL(for: name, accountId: accountId, createDirectory: false))
               }, cacheOriginal: cacheOriginal) {
                out.images[index].serverKey = hash
                out.images[index].state = .uploaded
            }
            if out.images[index].liveVideoKey == nil,
               let name = out.images[index].liveVideoFile,
               let hash = cacheFile(BearyDraftImageStore.fileURL(
                   for: name, accountId: accountId)) {
                out.images[index].liveVideoKey = hash
            }
        }
        if var video = out.video {
            if video.serverKey == nil, let name = video.localFile,
               let hash = cacheFile(BearyDraftImageStore.fileURL(
                   for: name, accountId: accountId)) {
                video.serverKey = hash
                video.state = .uploaded
            }
            if video.posterKey == nil, let name = video.posterFile,
               let hash = cacheFile(BearyDraftImageStore.fileURL(
                   for: name, accountId: accountId)) {
                video.posterKey = hash
            }
            out.video = video
        }
        if var attachments = out.attachments {
            for index in attachments.indices {
                let dir = BearyDiaryAttachmentStore.draftDirectory(
                    forAccount: accountId)
                guard let dir,
                      BearyDiaryAttachmentStore.isAllowedStoredName(
                        attachments[index].storedName, in: dir)
                else { continue }
                let url = dir.appendingPathComponent(
                    attachments[index].storedName)
                if let hash = cacheFile(url) {
                    attachments[index].contentHash = hash
                }
            }
            out.attachments = attachments
        }
        var voiceHash: String? = nil
        if let voice = out.voice,
           BearyDiaryAttachmentStore.isValidSyncId(voice.voiceId) {
            let ext = voice.fileExtension.lowercased()
            if ["m4a", "m4b", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac"]
                .contains(ext),
               let base = BearyPaths.restoredStoreRoot {
                let url = base.appendingPathComponent(
                    "beary_voice_-1", isDirectory: true)
                    .appendingPathComponent("\(voice.voiceId).\(ext)")
                voiceHash = cacheFile(url)
            }
        }
        return (out, voiceHash)
    }

    /// Keep legacy best-effort sidecar copies inside the existing writer lock.
    /// Hash/copy cost remains an independent performance validation item.
    /// 字节落位（交换回集后）：媒体缓存里的语音/附件字节装
    /// 回各自目录（图/视频/引用图按哈希 key 直读缓存，不用
    /// 装）。装不上不回滚草稿合并——引用保留，下轮字节腿
    /// 重试；已有文件不覆盖。
    static func installDraftMediaBytes(
        records: [BearyDraftSyncRecord], accountId: Int, shouldContinue: () -> Bool
    ) {
        for record in records where record.deleted == 0 {
            guard shouldContinue() else { return }
            guard let data = record.payload.data(using: .utf8),
                  let payload = try? BearyJSON.decoder.decode(
                    BearyDraftSyncPayload.self, from: data) else { continue }
            if let voice = payload.voice, let hash = payload.voiceHash,
               BearyCloudKitSync.isContentHash(hash),
               BearyDiaryAttachmentStore.isValidSyncId(voice.voiceId),
               let cached = BearyCloudKitSync.localMediaFileURL(forKey: hash),
               let base = BearyPaths.restoredStoreRoot {
                let ext = voice.fileExtension.lowercased()
                if ["m4a", "m4b", "mp3", "wav", "aac", "caf", "aiff", "aif", "flac"]
                    .contains(ext) {
                    let dir = base.appendingPathComponent(
                        "beary_voice_-1", isDirectory: true)
                    guard shouldContinue() else { return }
                    try? FileManager.ensureDirectory(at: dir)
                    let dest = dir.appendingPathComponent(
                        "\(voice.voiceId).\(ext)")
                    if !FileManager.default.fileExists(atPath: dest.path),
                       BearyDiaryAttachmentStore.fileHash(at: cached) == hash, shouldContinue() {
                        try? FileManager.default.copyItem(at: cached, to: dest)
                    }
                }
            }
            for attachment in payload.attachments ?? [] {
                guard shouldContinue() else { return }
                guard let hash = attachment.contentHash,
                      BearyCloudKitSync.isContentHash(hash),
                      let cached = BearyCloudKitSync.localMediaFileURL(
                        forKey: hash),
                      let dir = BearyDiaryAttachmentStore.draftDirectory(
                        forAccount: accountId),
                      BearyDiaryAttachmentStore.isAllowedStoredName(
                        attachment.storedName, in: dir)
                else { continue }
                let dest = dir.appendingPathComponent(attachment.storedName)
                if !FileManager.default.fileExists(atPath: dest.path),
                   BearyDiaryAttachmentStore.fileHash(at: cached) == hash, shouldContinue() {
                    try? FileManager.default.copyItem(at: cached, to: dest)
                }
            }
        }
    }

    /// 本地全集快照：全部草稿记录 + 待删墓碑（同 id 墓碑替代
    /// 活记录，不双状态进腿）。本地库读不出回 nil，整轮不跑。
    func localSnapshot(accountId: Int, shouldContinue: () -> Bool) -> [BearyDraftSyncRecord]? {
        return versionedLocalSnapshot(accountId: accountId, shouldContinue: shouldContinue)?.records
    }

    // Shared CloudKit/LAN candidate set. Reject local rows before any media access.
    static func outboundRecords(_ drafts: [BearyDraft], accountId: Int, shouldContinue: () -> Bool,
                                materialize: (BearyDraft, Int) -> (draft: BearyDraft, voiceHash: String?))
        -> [BearyDraftSyncRecord] {
        drafts.compactMap { draft -> BearyDraftSyncRecord? in
            guard shouldContinue(), !draft.deviceOnly else { return nil }
            let materialized = materialize(draft, accountId)
            return Self.record(
                for: materialized.draft, voiceHash: materialized.voiceHash)
        }
    }

    private func versionedLocalSnapshot(accountId: Int, shouldContinue: () -> Bool) -> (records: [BearyDraftSyncRecord], version: UInt64, lease: BearyDraftDeletionLease)? {
        guard shouldContinue(), let snapshot = BearyDraftStore.syncSnapshot(forAccount: accountId) else { return nil }
        let drafts = snapshot.drafts
        // The outgoing snapshot carries both exact persisted journal stamps.
        guard let lease = deletionLease(accountId: accountId) else { return nil }
        let pendingMs = lease.stamps
        var records = Self.outboundRecords(drafts, accountId: accountId, shouldContinue: shouldContinue,
                                           materialize: Self.materializedForSync)
        let tombstoneIds = Set(pendingMs.keys)
        records.removeAll { tombstoneIds.contains($0.draftId) }
        for (draftId, ms) in pendingMs {
            records.append(BearyDraftSyncRecord(
                draftId: draftId, title: nil, content: "", payload: "{}",
                updatedAt: ms, deleted: 1))
        }
        guard shouldContinue(), BearyDraftStore.currentCommittedVersion() == snapshot.version else { return nil }
        return (records, snapshot.version, lease)
    }

    /// LAN negotiate（摆设审计第 4 条）：只算合并预览与字节
    /// want/offer，不落盘——字节补齐后 commit 才正式交换。
    /// want=对端集引用、本机媒体缓存缺的哈希；offer=合并集
    /// 引用、对端 present 清单缺且本机有字节的哈希。
    func serveNegotiate(
        remote: [BearyDraftSyncRecord], presentHashes: [String],
        accountId: Int, owner: BearyDraftExchangeOwner
    ) -> (merged: [BearyDraftSyncRecord], wantHashes: [String],
          offerHashes: [String])? {
        queue.sync {
            guard owner.accountId == accountId, owner.isCurrent(),
                  let local = localSnapshot(accountId: accountId, shouldContinue: owner.isCurrent) else {
                return nil
            }
            let remote = remote.map { BearyClockClamp.draftRecord($0) }
            let merged = Self.mergedSet(local: local, remote: remote)
                .map { BearyClockClamp.draftRecord($0) }
            func hashes(of records: [BearyDraftSyncRecord]) -> Set<String> {
                Set(records.filter { $0.deleted == 0 }
                    .flatMap { Self.mediaHashes(inPayload: $0.payload) })
            }
            let present = Set(presentHashes)
            let want = hashes(of: remote).filter {
                BearyCloudKitSync.localMediaFileURL(forKey: $0) == nil
            }.sorted()
            let offer = hashes(of: merged).filter {
                !present.contains($0)
                    && BearyCloudKitSync.localMediaFileURL(forKey: $0) != nil
            }.sorted()
            guard owner.isCurrent() else { return nil }
            return (merged, want, offer)
        }
    }

    /// LAN peer 草稿交换：对端全集与本机快照合并落盘，回合并集。
    /// 本机库读不出／写盘失败回 nil（响亮失败，不回残缺集）。
    func serveExchange(remote: [BearyDraftSyncRecord], accountId: Int,
                       owner: BearyDraftExchangeOwner) -> [BearyDraftSyncRecord]? {
        // 与本机同步轮次同队列串行，状态文件/草稿库不并发写。
        queue.sync {
            guard owner.accountId == accountId, owner.isCurrent(),
                  let snapshot = versionedLocalSnapshot(accountId: accountId, shouldContinue: owner.isCurrent) else { return nil }
            // D24：交换前钳未来时间戳，水位不被推到未来。
            let remote = remote.map { BearyClockClamp.draftRecord($0) }
            let merged = Self.mergedSet(local: snapshot.records, remote: remote)
                .map { BearyClockClamp.draftRecord($0) }
            guard applyExchangeResult(.unproven(merged), accountId: accountId,
                expectedVersion: snapshot.version, lease: snapshot.lease,
                materializedLocalRecords: snapshot.records, owner: owner),
                  owner.isCurrent() else { return nil }
            return merged
        }
    }

    /// Keep LAN pending deletions even after a successful exchange: its
    /// merged reply does not prove durable remote deletion retention.
    @discardableResult
    private func applyExchangeResult(_ receipt: BearyDraftExchangeReceipt, accountId: Int,
                                     expectedVersion: UInt64, lease: BearyDraftDeletionLease,
                                     materializedLocalRecords: [BearyDraftSyncRecord],
                                     owner: BearyDraftExchangeOwner) -> Bool {
        guard owner.accountId == accountId, owner.isCurrent() else { return false }
        let now = Int64((Date().timeIntervalSince1970 * 1000).rounded())
        let receipt = BearyDraftExchangeReceipt(
            records: receipt.records.map { BearyClockClamp.draftRecord($0, nowMs: now) },
            confirmedRemoteRecords: receipt.confirmedRemoteRecords.map { BearyClockClamp.draftRecord($0, nowMs: now) })
        guard owner.isCurrent(), deletionLease(accountId: accountId) == lease,
              let snapshot = BearyDraftStore.syncSnapshot(forAccount: accountId),
              snapshot.version == expectedVersion else { return false }
        let pending = lease.stamps
        let records = BearyDraftDeletionSettlement.recordsForApply(receipt.records, pending: pending)
        let localDrafts = snapshot.drafts
        let tombstones = records.filter { $0.deleted != 0 }
        let live = records.filter { $0.deleted == 0 }
        let outcome = Self.merge(records: live, localDrafts: localDrafts,
                                 materializedLocalRecords: materializedLocalRecords)
        var deletedIds = outcome.deletedIds
        let localById = Dictionary(localDrafts.map { ($0.draftId, $0) }, uniquingKeysWith: { first, _ in first })
        for tombstone in tombstones {
            if let local = localById[tombstone.draftId], !local.deviceOnly,
               Self.updatedAtMs(of: local) <= tombstone.updatedAt {
                deletedIds.append(tombstone.draftId)
            }
        }
        let needsSettlement = receipt.confirmedRemoteRecords.contains(where: { pending[$0.draftId] != nil })
        // Keep the original best-effort media and deletion receipt semantics.
        // The same clear writer lock encloses the real apply and sidecar copy:
        // an admitted local clear cannot leave this old copy behind.
        BearyDraftStore.writeLock.lock()
        defer { BearyDraftStore.writeLock.unlock() }
        guard owner.isCurrent() else { return false }
        guard !needsSettlement || BearyDraftStore.strictDeletionSettlementDrafts(forAccount: accountId) != nil else { return false }
        guard owner.isCurrent(), deletionLease(accountId: accountId) == lease,
              BearyDraftStore.applySyncedDrafts(upserts: outcome.upserts, deletedIds: deletedIds,
                  forAccount: accountId, expectedVersion: snapshot.version) else { return false }
        let committedVersion = expectedVersion &+ 1
        func current() -> Bool {
            owner.isCurrent() && BearyDraftStore.currentCommittedVersion() == committedVersion
        }
        guard current(), deletionLease(accountId: accountId) == lease else { return false }
        Self.installDraftMediaBytes(records: records, accountId: accountId, shouldContinue: current)
        guard current(), deletionLease(accountId: accountId) == lease else { return false }
        var confirmed = Set<String>()
        if needsSettlement {
            guard let persisted = BearyDraftStore.strictDeletionSettlementDrafts(forAccount: accountId),
                  BearyDraftStore.currentCommittedVersion() == committedVersion else { return false }
            var verifiedLive = Set<String>()
            let persistedById = Dictionary(grouping: persisted, by: \.draftId)
            for remote in receipt.confirmedRemoteRecords where remote.deleted == 0 {
                guard let stamp = pending[remote.draftId], remote.updatedAt > stamp,
                      Self.draft(from: remote) != nil,
                      let rows = persistedById[remote.draftId], rows.count == 1, let draft = rows.first,
                      !draft.deviceOnly, Self.updatedAtMs(of: draft) == remote.updatedAt,
                      Self.tieKey(of: draft) == Self.tieKey(of: remote) else { continue }
                verifiedLive.insert(remote.draftId)
            }
            let persistedAbsent = Set(pending.keys.filter { persistedById[$0] == nil })
            confirmed = BearyDraftDeletionSettlement.confirmedDeletionIDs(
                receipt: receipt, pending: pending, persistedAbsent: persistedAbsent,
                persistedLive: verifiedLive)
        }
        guard owner.isCurrent(), deletionLease(accountId: accountId) == lease,
              BearyDraftStore.currentCommittedVersion() == committedVersion else { return false }
        // Only the unchanged leased stamps with remote confirmation settle.
        guard var state = strictState(accountId: accountId),
              owner.isCurrent(), Self.pendingDeleteMsMap(state) == lease.account,
              BearyDraftStore.currentCommittedVersion() == committedVersion else { return false }
        state.pendingDeletes.removeAll { confirmed.contains($0) }
        // Old journal entries used lastPushMs as their missing stamp. Adopt
        // that exact leased stamp before advancing the watermarks, otherwise
        // a retained unconfirmed deletion would silently become a newer one.
        state.pendingDeleteMs = lease.account.filter { state.pendingDeletes.contains($0.key) }
        // An unproven local echo (or a legacy LAN merged reply) has no
        // authority to advance a remote cursor.
        let maxMs = receipt.confirmedRemoteRecords.map { $0.updatedAt }.max() ?? 0
        state.lastPullMs = max(state.lastPullMs, maxMs)
        state.lastPushMs = max(state.lastPushMs, maxMs)
        // Settle the second bucket before advancing the account cursor. A
        // failed second primary write therefore cannot advance that cursor.
        if accountId != SessionManager.localAccountId {
            guard var localState = strictState(accountId: SessionManager.localAccountId),
                  owner.isCurrent(), Self.pendingDeleteMsMap(localState) == lease.local,
                  BearyDraftStore.currentCommittedVersion() == committedVersion else { return false }
            let before = localState.pendingDeletes.count
            localState.pendingDeletes.removeAll { confirmed.contains($0) }
            if localState.pendingDeletes.count != before {
                localState.pendingDeleteMs = lease.local.filter { localState.pendingDeletes.contains($0.key) }
                guard saveState(localState, accountId: SessionManager.localAccountId) else { return false }
            }
        }
        guard owner.isCurrent(), BearyDraftStore.currentCommittedVersion() == committedVersion,
              saveState(state, accountId: accountId) else { return false }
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
                      deletionOwner: BearyDraftExchangeOwner? = nil,
                      manualLANScope: BearyLANSync.MediaAdmission? = nil,
                      retainedIdentity: BearyTransportCommitIdentity? = nil,
                      retainedOwnerAdmission: (() -> Bool)? = nil,
                      replayLANScope: BearyLANSync.MediaAdmission? = nil,
                      onWifiBlocked: (() -> Void)? = nil) {
        guard !BearyPaths.restoreAdmission.blocked else { onWifiBlocked?(); return }
        if let deletionOwner, deletionOwner.accountId != userId { return }
        // 同步分片（2026-12-19）：草稿接四路 transport——选路与
        // 正文同一口径（resolveRoad 一次定路），非本地路跑交换腿；
        // 仅本机不跑，绝不绕路直连 Beary 服务器（服务器腿只剩
        // 休眠 .cloud 兜底，永不选）。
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
                guard let self = self, deletionOwner?.isCurrent() != false,
                      self.syncingAccountId != userId else { return }
                BearyEntrySync.shared.reportLegCleared(.drafts, accountId: userId)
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
        let owner = deletionOwner ?? BearyDraftExchangeOwner(accountId: userId)
        queue.async { [weak self] in
            // 删除请求排队期间可能已切换会话，不能改动新轮次的在途标志。
            guard let self = self, deletionOwner?.isCurrent() != false else { return }
            if let retainedIdentity {
                guard let transport = road.transport, retainedIdentity.isCurrent(transport: transport),
                      retainedOwnerAdmission?() == true else { return }
            }
            if let manualLANScope {
                guard let lan = road.transport as? BearyLANSync,
                      manualLANScope.allows(lan), owner.isCurrent() else { return }
            }
            if self.syncingAccountId == userId {
                // A second manual tap never authorizes a generic replay.
                if manualLANScope != nil { return }
                // Ordinary independent save/delete requests retain their own
                // route and authority, rather than inheriting the LAN tap.
                if self.manualLANRunId == self.currentRunId || retainedIdentity != nil {
                    guard let transport = road.transport, let identity,
                          identity.isCurrent(transport: transport), owner.isCurrent() else { return }
                    if let scope = ordinaryLANScope {
                        guard let lan = transport as? BearyLANSync, scope.allows(lan) else { return }
                    }
                    let originalOwnerCurrent = { owner.isCurrent() && (retainedOwnerAdmission?() != false) }
                    self.deferredOrdinaryKick = { [weak self] in
                        guard let self, originalOwnerCurrent(), identity.isCurrent(transport: transport) else { return }
                        if let scope = ordinaryLANScope {
                            guard let lan = transport as? BearyLANSync, scope.allows(lan) else { return }
                        }
                        self.kickIfNeeded(userId: userId, force: force, road: road,
                                          bypassLaunchDedupe: true,
                                          deletionOwner: deletionOwner,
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
            BearyEntrySync.shared.reportLegStarted(.drafts, accountId: userId, runId: runId, roadKind: road.kind)
            // 路在 kick 时已定死（整轮入口传入或本腿选一次），
            // 队列上不再选第二次，整轮走到底。
            if let transport = road.transport {
                self.runTransport(accountId: userId, runId: runId, transport: transport, identity: identity, owner: owner,
                                  manualLANScope: manualLANScope ?? replayLANScope,
                                  retainedOwnerAdmission: retainedOwnerAdmission)
            } else if BearySyncRouter.allowsBearyServerSync(kind: road.kind) {
                self.run(accountId: userId, runId: runId)
            } else {
                self.finishRun(accountId: userId, runId: runId, synced: false, abandoned: true)
            }
        }
    }

    /// 单桶口径下存储层传来的恒是本地桶 id，同步账号须换成
    /// 当前登录真号；已是真号原样用，未登录回 nil。
    static func resolvedSyncAccountId(_ accountId: Int?, currentUserId: Int?) -> Int? {
        if let accountId = accountId, accountId != SessionManager.localAccountId {
            return accountId
        }
        return currentUserId
    }

    /// 两份待删表合并（同 id 取较新删除毫秒）。
    static func mergedPendingDeleteMs(_ a: [String: Int64],
                                      _ b: [String: Int64]) -> [String: Int64] {
        var out = a
        for (id, ms) in b {
            out[id] = max(out[id] ?? ms, ms)
        }
        return out
    }

    private func deletionLease(accountId: Int) -> BearyDraftDeletionLease? {
        guard let state = strictState(accountId: accountId),
              let localState = accountId == SessionManager.localAccountId
                ? state : strictState(accountId: SessionManager.localAccountId) else { return nil }
        return BearyDraftDeletionLease(account: Self.pendingDeleteMsMap(state),
                                       local: Self.pendingDeleteMsMap(localState))
    }

    private static func pendingDeleteMsMap(_ state: SyncState) -> [String: Int64] {
        var out: [String: Int64] = [:]
        for draftId in state.pendingDeletes {
            out[draftId] = state.pendingDeleteMs[draftId] ?? state.lastPushMs
        }
        return out
    }

    private func scheduleChangeKick(accountId: Int) {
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
            self.queue.asyncAfter(deadline: .now() + BearyDraftSync.changeDebounceSeconds, execute: item)
        }
    }

    /// 本地草稿有改动（保存）：防抖后跑一轮；已在跑时只记 needsKick，跑完再跑。
    /// 未登录不跑，登录后的同步轮次会带上本地全集。
    func noteLocalChange(accountId: Int?) {
        guard let accountId = Self.resolvedSyncAccountId(
            accountId, currentUserId: SessionManager.shared.currentUser?.id) else { return }
        scheduleChangeKick(accountId: accountId)
    }

    /// 本地保存一篇：先摘掉同 id 待删墓碑（撤销删除／删后重存
    /// 不能被旧墓碑再删掉），再按改动防抖同步。
    func noteLocalSave(draftId: String, accountId: Int?) {
        let resolved = Self.resolvedSyncAccountId(
            accountId, currentUserId: SessionManager.shared.currentUser?.id)
        queue.async { [weak self] in
            guard let self = self else { return }
            for stateAccountId in Set([resolved, SessionManager.localAccountId].compactMap { $0 }) {
                var state = self.loadState(accountId: stateAccountId)
                guard state.pendingDeletes.contains(draftId) else { continue }
                state.pendingDeletes.removeAll { $0 == draftId }
                state.pendingDeleteMs.removeValue(forKey: draftId)
                self.saveState(state, accountId: stateAccountId)
            }
        }
        if let resolved = resolved {
            scheduleChangeKick(accountId: resolved)
        }
    }

    /// 本地删了一篇草稿：记入待删队（落盘）并踢一轮同步推墓碑。
    /// 登录态记真号 state；未登录记本地桶 state，登录后快照
    /// 合并带上（见 localSnapshot），不让远端副本复活。
    func noteLocalDelete(draftId: String, accountId: Int?) {
        let resolved = Self.resolvedSyncAccountId(
            accountId, currentUserId: SessionManager.shared.currentUser?.id)
        let stateAccountId = resolved ?? SessionManager.localAccountId
        let owner = resolved.map { BearyDraftExchangeOwner(accountId: $0) }
        queue.async { [weak self] in
            guard let self = self, var state = self.strictState(accountId: stateAccountId) else { return }
            if !state.pendingDeletes.contains(draftId) {
                state.pendingDeletes.append(draftId)
            }
            // 重复记删也刷新删除毫秒（取较新），旧毫秒可能输给远端新版。
            let nowMs = Int64((Date().timeIntervalSince1970 * 1000).rounded())
            state.pendingDeleteMs[draftId] = max(state.pendingDeleteMs[draftId] ?? nowMs, nowMs)
            guard self.saveState(state, accountId: stateAccountId),
                  let owner, owner.isCurrent() else { return }
            // 仅 WiFi 或本地路可能拦下本次请求，保留下次普通触发的重试机会。
            if self.syncedAccountIdThisLaunch == owner.accountId {
                self.syncedAccountIdThisLaunch = nil
            }
            self.kickIfNeeded(userId: owner.accountId, bypassLaunchDedupe: true, deletionOwner: owner)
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
            self.pendingChangeWorkItem?.cancel()
            self.pendingChangeWorkItem = nil
        }
    }

    // MARK: - 一轮同步：先推墓碑 → 拉取合并 → 推本地改动

    /// transport 交换一轮：本地全集交 transport 合并存回，回来
    /// 的合并集落盘；失败静默，下次 kick 重试（待删不清、水位不动）。
    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport,
                              identity: BearyTransportCommitIdentity?, owner: BearyDraftExchangeOwner,
                              manualLANScope: BearyLANSync.MediaAdmission? = nil,
                              retainedOwnerAdmission: (() -> Bool)? = nil) {
        guard retainedOwnerAdmission?() != false, let identity, identity.isCurrent(transport: transport), owner.isCurrent() else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard let snapshot = versionedLocalSnapshot(accountId: accountId, shouldContinue: owner.isCurrent) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        guard retainedOwnerAdmission?() != false, identity.isCurrent(transport: transport), owner.isCurrent() else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        let completion: (Result<BearyDraftExchangeReceipt, APIError>) -> Void = { [weak self] result in
            guard let self else { return }
            self.queue.async {
                guard retainedOwnerAdmission?() != false else {
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                    return
                }
                if let manualLANScope {
                    guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan),
                          self.currentRunId == runId, self.syncingAccountId == accountId
                    else { self.finishRun(accountId: accountId, runId: runId, synced: false); return }
                }
                switch result {
                case .success(let receipt):
                    let applied = identity.commit(transport: transport) {
                        guard retainedOwnerAdmission?() != false else { return false }
                        if let manualLANScope {
                            guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan) else { return false }
                        }
                        guard self.applyExchangeResult(receipt, accountId: accountId,
                            expectedVersion: snapshot.version, lease: snapshot.lease,
                            materializedLocalRecords: snapshot.records, owner: owner) else { return false }
                        // An isolated CloudKit record can leave a pending
                        // deletion despite a successful local projection.
                        // Do not display full completion for that cloud leg.
                        // LAN's status still describes its peer exchange.
                        return transport.transportKind != .iCloud
                            || self.deletionLease(accountId: accountId)?.stamps.isEmpty == true
                    }
                    self.finishRun(accountId: accountId, runId: runId, synced: applied)
                case .failure:
                    self.finishRun(accountId: accountId, runId: runId, synced: false)
                }
            }
        }
        if let manualLANScope {
            guard let lan = transport as? BearyLANSync, manualLANScope.allows(lan) else {
                finishRun(accountId: accountId, runId: runId, synced: false)
                return
            }
            lan.syncDrafts(snapshot.records, scope: manualLANScope) {
                completion($0.map { BearyDraftExchangeReceipt.unproven($0) })
            }
        } else {
            transport.syncDraftsWithReceipt(snapshot.records, completion: completion)
        }
    }

    private func run(accountId: Int, runId: Int) {
        drainPendingDeletes(accountId: accountId) { [weak self] in
            guard let self = self else { return }
            self.pull(accountId: accountId) { [weak self] outcome in
                guard let self = self else { return }
                self.push(accountId: accountId, forcePushIds: outcome?.forcePushIds ?? []) { [weak self] pushed in
                    guard let self = self else { return }
                    self.queue.async {
                        self.finishRun(accountId: accountId, runId: runId, synced: outcome != nil && pushed)
                    }
                }
            }
        }
    }

    /// abandoned 指本轮没跑成（路落本地）：清组合态登记，
    /// 不记失败。其余收尾把成败汇报组合态——草稿失败显示失败。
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
                BearyEntrySync.shared.reportLegCleared(.drafts, accountId: accountId, runId: runId)
            } else {
                BearyEntrySync.shared.reportLegFinished(.drafts, accountId: accountId, runId: runId, succeeded: synced)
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
                    BearyEntrySync.shared.reportLegCleared(.drafts, accountId: accountId, runId: finishedRunId)
                } else {
                    BearyEntrySync.shared.reportLegFinished(.drafts, accountId: accountId, runId: finishedRunId, succeeded: synced)
                }
            })
            return
        }
        if abandoned {
            BearyEntrySync.shared.reportLegCleared(.drafts, accountId: accountId, runId: runId)
        } else {
            BearyEntrySync.shared.reportLegFinished(.drafts, accountId: accountId, runId: runId, succeeded: synced)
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

    private func drainPendingDeletes(accountId: Int, completion: @escaping () -> Void) {
        // 服务器腿同样合并本地桶 state 的墓碑（登出时删的），
        // 不然 pull 会把远端副本拉回复活。
        let state = loadState(accountId: accountId)
        let localState = accountId == SessionManager.localAccountId
            ? state : loadState(accountId: SessionManager.localAccountId)
        let ids = Array(Set(state.pendingDeletes + localState.pendingDeletes))
        drainPendingDeleteList(ids, index: 0, accountId: accountId, completion: completion)
    }

    private func drainPendingDeleteList(_ ids: [String], index: Int, accountId: Int, completion: @escaping () -> Void) {
        guard index < ids.count else {
            completion()
            return
        }
        let draftId = ids[index]
        BearyAPI.shared.deleteDraft(draftId: draftId) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                switch result {
                case .success:
                    for stateAccountId in Set([accountId, SessionManager.localAccountId]) {
                        var state = self.loadState(accountId: stateAccountId)
                        guard state.pendingDeletes.contains(draftId) else { continue }
                        state.pendingDeletes.removeAll(where: { $0 == draftId })
                        state.pendingDeleteMs.removeValue(forKey: draftId)
                        self.saveState(state, accountId: stateAccountId)
                    }
                case .failure:
                    break
                }
                self.drainPendingDeleteList(ids, index: index + 1, accountId: accountId, completion: completion)
            }
        }
    }

    private func pull(accountId: Int, completion: @escaping (BearyDraftSyncMergeOutcome?) -> Void) {
        let state = loadState(accountId: accountId)
        pullPage(accountId: accountId, since: state.lastPullMs, sinceId: nil, collected: [], completion: completion)
    }

    private func pullPage(accountId: Int, since: Int64, sinceId: String?, collected: [BearyDraftSyncRecord], completion: @escaping (BearyDraftSyncMergeOutcome?) -> Void) {
        BearyAPI.shared.fetchDrafts(since: since, sinceId: sinceId, limit: BearyDraftSync.pageLimit) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                completion(nil)
            case .success(let list):
                let batch = list.drafts ?? []
                let all = collected + batch
                if list.hasMore == true, let last = batch.last {
                    self.pullPage(accountId: accountId, since: last.updatedAt, sinceId: last.draftId, collected: all, completion: completion)
                } else {
                    self.queue.async {
                        completion(self.applyPulledRecords(all, accountId: accountId))
                    }
                }
            }
        }
    }

    /// 拉取结果落盘：远端合并且 + 墓碑删除一次写盘；成功才推水位。
    /// 本地库读不出/写盘失败时返回 nil（整轮记不成功，下次 kick 重试）。
    private func applyPulledRecords(_ records: [BearyDraftSyncRecord], accountId: Int) -> BearyDraftSyncMergeOutcome? {
        // D24：落盘前钳未来时间戳，水位不被推到未来。
        let records = records.map { BearyClockClamp.draftRecord($0) }
        guard let snapshot = BearyDraftStore.syncSnapshot(forAccount: accountId) else { return nil }
        let outcome = BearyDraftSync.merge(records: records, localDrafts: snapshot.drafts)
        let applied = BearyDraftStore.applySyncedDrafts(
            upserts: outcome.upserts, deletedIds: outcome.deletedIds,
            forAccount: accountId, expectedVersion: snapshot.version)
        guard applied else { return nil }
        var state = loadState(accountId: accountId)
        let maxMs = records.map { $0.updatedAt }.max() ?? state.lastPullMs
        if maxMs > state.lastPullMs {
            state.lastPullMs = maxMs
            saveState(state, accountId: accountId)
        }
        return outcome
    }

    private func push(accountId: Int, forcePushIds: Set<String>, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard case .success(let localDrafts) = BearyDraftStore.loadAllResult(forAccount: accountId) else {
                completion(false)
                return
            }
            let state = self.loadState(accountId: accountId)
            let dirty = localDrafts.filter { draft in
                BearyDraftSync.updatedAtMs(of: draft) > state.lastPushMs || forcePushIds.contains(draft.draftId)
            }
            self.pushDraftList(dirty, index: 0, accountId: accountId, pushedMaxMs: state.lastPushMs, completion: completion)
        }
    }

    private func pushDraftList(_ drafts: [BearyDraft], index: Int, accountId: Int, pushedMaxMs: Int64, completion: @escaping (Bool) -> Void) {
        guard index < drafts.count else {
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
        let draft = drafts[index]
        guard let payload = BearyDraftSync.payloadJSON(for: draft) else {
            // payload 编不出来（理论上不应发生）：跳过本篇，继续推其余篇。
            pushDraftList(drafts, index: index + 1, accountId: accountId, pushedMaxMs: pushedMaxMs, completion: completion)
            return
        }
        let ms = BearyDraftSync.updatedAtMs(of: draft)
        BearyAPI.shared.upsertDraft(draftId: draft.draftId, title: draft.title, content: draft.content, payload: payload, updatedAtMs: ms) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success:
                self.pushDraftList(drafts, index: index + 1, accountId: accountId, pushedMaxMs: max(pushedMaxMs, ms), completion: completion)
            case .failure:
                completion(false)
            }
        }
    }
}
