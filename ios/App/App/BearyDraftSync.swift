import Foundation

// ===== 草稿同步 v1（2026-12-07，sync-additions item 1/5）=====
// 只同步文字与元数据：标题/正文 + payload JSON（图片服务端 key、标签、天气、
// 位置、可见性、时区、引用快照、视频 key）。媒体字节不同步——草稿图在编辑器里
// 已走既有上传路先行上传（serverKey 落盘后才随 payload 同步）；未上传的图只留
// 本地文件，不进 payload（服务端也会剥掉本机文件名字段，见 sanitizeDraftPayload）。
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

    /// 同步水位（只在同步串行队列上读写，不另加锁）。
    private struct SyncState: Codable {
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

    private func saveState(_ state: SyncState, accountId: Int) {
        guard let url = BearyDraftSync.stateFileURL(accountId: accountId),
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

    // MARK: - 纯函数：编码 / 解码 / 合并（可单测）

    /// 草稿 updatedAt（秒）转线路毫秒。
    static func updatedAtMs(of draft: BearyDraft) -> Int64 {
        return Int64((draft.updatedAt * 1000).rounded())
    }

    /// 草稿 → payload JSON（本机文件名字段不进 payload）。
    static func payloadJSON(for draft: BearyDraft) -> String? {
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
            diaryDate: draft.diaryDate)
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
        return draft
    }

    /// 远端赢时的合并：远端全文为准；同 serverKey 的本地图项/视频保留本机文件
    /// （localFile/liveVideoFile/posterFile）；本地独有的待传项（无 serverKey、
    /// 只在本机存在）追加保留，不丢本地未上传的工作；已上传但远端列表里没有的
    /// 图按远端为准（不复活，字节在服务端还在，引用可由远端版本决定）。
    static func mergedDraft(remote: BearyDraft, local: BearyDraft) -> BearyDraft {
        var out = remote
        var localByKey: [String: BearyDraftImageItem] = [:]
        for item in local.images {
            if let key = item.serverKey {
                localByKey[key] = item
            }
        }
        var images: [BearyDraftImageItem] = []
        for item in remote.images {
            if let key = item.serverKey, let localItem = localByKey[key] {
                images.append(localItem)
            } else {
                images.append(item)
            }
        }
        for item in local.images where item.serverKey == nil {
            images.append(item)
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
        if out.voice == nil { out.voice = local.voice }
        if out.diaryDate == nil { out.diaryDate = local.diaryDate }
        let localAttachmentIds = Set((local.attachments ?? []).map { $0.id })
        let mergedAttachments = (local.attachments ?? [])
            + (out.attachments ?? []).filter {
                !localAttachmentIds.contains($0.id)
            }
        out.attachments = mergedAttachments.nilIfEmpty
        out.deviceOnly = local.deviceOnly
        return out
    }

    /// 草稿记录内容键（tie-break 用）：标题／正文／payload 逐字段比。
    /// payload 先规范化（键排序重序列化）：JSONEncoder 不保证键序，
    /// 同一版 payload 两次编码键序可不同、远端存的又是另一台设备
    /// 编的——不规范化同版键也不同，会无谓 upsert／forcePush 互推。
    static func tieKey(of record: BearyDraftSyncRecord) -> [String] {
        [record.title ?? "", record.content, canonicalPayload(record.payload)]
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
    static func merge(records: [BearyDraftSyncRecord], localDrafts: [BearyDraft]) -> BearyDraftSyncMergeOutcome {
        var outcome = BearyDraftSyncMergeOutcome()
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
                    outcome.upserts.append(mergedDraft(remote: remote, local: local))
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
        for record in remote { byId[record.draftId] = record }
        for record in local {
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
    static func record(for draft: BearyDraft) -> BearyDraftSyncRecord? {
        // 只留本机草稿绝不进同步集（20 主要3 共享门）：此前
        // localSnapshot 全量取草稿，只留本机正文照样外发。
        guard !draft.deviceOnly,
              let payload = payloadJSON(for: draft) else { return nil }
        return BearyDraftSyncRecord(
            draftId: draft.draftId, title: draft.title, content: draft.content,
            payload: payload, updatedAt: updatedAtMs(of: draft), deleted: 0)
    }

    /// 本地全集快照：全部草稿记录 + 待删墓碑（同 id 墓碑替代
    /// 活记录，不双状态进腿）。本地库读不出回 nil，整轮不跑。
    func localSnapshot(accountId: Int) -> [BearyDraftSyncRecord]? {
        guard case .success(let drafts) = BearyDraftStore.loadAllResult(forAccount: accountId) else {
            return nil
        }
        let state = loadState(accountId: accountId)
        var records = drafts.compactMap { Self.record(for: $0) }
        let tombstoneIds = Set(state.pendingDeletes)
        records.removeAll { tombstoneIds.contains($0.draftId) }
        for draftId in state.pendingDeletes {
            let ms = state.pendingDeleteMs[draftId] ?? state.lastPushMs
            records.append(BearyDraftSyncRecord(
                draftId: draftId, title: nil, content: "", payload: "{}",
                updatedAt: ms, deleted: 1))
        }
        return records
    }

    /// LAN peer 草稿交换：对端全集与本机快照合并落盘，回合并集。
    /// 本机库读不出／写盘失败回 nil（响亮失败，不回残缺集）。
    func serveExchange(remote: [BearyDraftSyncRecord], accountId: Int) -> [BearyDraftSyncRecord]? {
        // 与本机同步轮次同队列串行，状态文件/草稿库不并发写。
        queue.sync {
            guard let local = localSnapshot(accountId: accountId) else { return nil }
            // D24：交换前钳未来时间戳，水位不被推到未来。
            let remote = remote.map { BearyClockClamp.draftRecord($0) }
            let merged = Self.mergedSet(local: local, remote: remote)
                .map { BearyClockClamp.draftRecord($0) }
            guard applyExchangeResult(merged, accountId: accountId) else { return nil }
            return merged
        }
    }

    /// 交换结果落盘：远端记录经现行 merge() 合并（墓碑删本地、
    /// 远端新版覆盖并保留本机图文件）；成功后清掉已被合并集
    /// 确认的待删（墓碑在集内、或被更新的活记录取代复活），
    /// 水位推到集内最大毫秒。须在同步队列或 peer 服务队列调。
    @discardableResult
    func applyExchangeResult(_ records: [BearyDraftSyncRecord], accountId: Int) -> Bool {
        // D24：落盘前钳未来时间戳（合并算法不动）。
        let records = records.map { BearyClockClamp.draftRecord($0) }
        guard case .success(let localDrafts) = BearyDraftStore.loadAllResult(forAccount: accountId) else {
            return false
        }
        // 墓碑 payload 是占位 "{}"，merge() 先 draft(from:) 解
        // payload，解不出会跳过墓碑——墓碑单独分流，不进 merge。
        let tombstones = records.filter { $0.deleted != 0 }
        let live = records.filter { $0.deleted == 0 }
        let outcome = Self.merge(records: live, localDrafts: localDrafts)
        var deletedIds = outcome.deletedIds
        let localById = Dictionary(uniqueKeysWithValues: localDrafts.map { ($0.draftId, $0) })
        for tombstone in tombstones {
            if let local = localById[tombstone.draftId],
               !local.deviceOnly,
               Self.updatedAtMs(of: local) <= tombstone.updatedAt {
                deletedIds.append(tombstone.draftId)
            }
        }
        guard BearyDraftStore.applySyncedDrafts(
            upserts: outcome.upserts, deletedIds: deletedIds, forAccount: accountId) else {
            return false
        }
        var state = loadState(accountId: accountId)
        let mergedIds = Set(records.map { $0.draftId })
        state.pendingDeletes.removeAll { mergedIds.contains($0) }
        state.pendingDeleteMs = state.pendingDeleteMs.filter {
            state.pendingDeletes.contains($0.key)
        }
        let maxMs = records.map { $0.updatedAt }.max() ?? 0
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
                guard let self = self, self.syncingAccountId != userId else { return }
                BearyEntrySync.shared.reportLegCleared(.drafts, accountId: userId)
            }
            return
        }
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
            BearyEntrySync.shared.reportLegStarted(.drafts, accountId: userId, runId: runId, roadKind: road.kind)
            // 路在 kick 时已定死（整轮入口传入或本腿选一次），
            // 队列上不再选第二次，整轮走到底。
            if let transport = road.transport {
                self.runTransport(accountId: userId, runId: runId, transport: transport)
            } else if BearySyncRouter.allowsBearyServerSync(kind: road.kind) {
                self.run(accountId: userId, runId: runId)
            } else {
                self.finishRun(accountId: userId, runId: runId, synced: false, abandoned: true)
            }
        }
    }

    /// 本地草稿有改动（保存）：防抖后跑一轮；已在跑时只记 needsKick，跑完再跑。
    /// 本地免登：未登录的本地桶（localAccountId）不同步，登录后迁移进真号桶再同步。
    func noteLocalChange(accountId: Int?) {
        guard let accountId = accountId, accountId != SessionManager.localAccountId else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.needsKick = true
            self.pendingChangeWorkItem?.cancel()
            let item = DispatchWorkItem { [weak self] in
                self?.kickIfNeeded(userId: accountId)
            }
            self.pendingChangeWorkItem = item
            self.queue.asyncAfter(deadline: .now() + BearyDraftSync.changeDebounceSeconds, execute: item)
        }
    }

    /// 本地删了一篇草稿：记入待删队（落盘），下轮先推墓碑再拉取。
    /// 本地免登：本地桶的删除不同步（服务端还没有这篇草稿）。
    func noteLocalDelete(draftId: String, accountId: Int?) {
        guard let accountId = accountId, accountId != SessionManager.localAccountId else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            var state = self.loadState(accountId: accountId)
            if !state.pendingDeletes.contains(draftId) {
                state.pendingDeletes.append(draftId)
                state.pendingDeleteMs[draftId] = Int64((Date().timeIntervalSince1970 * 1000).rounded())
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

    // MARK: - 一轮同步：先推墓碑 → 拉取合并 → 推本地改动

    /// transport 交换一轮：本地全集交 transport 合并存回，回来
    /// 的合并集落盘；失败静默，下次 kick 重试（待删不清、水位不动）。
    private func runTransport(accountId: Int, runId: Int, transport: BearySyncTransport) {
        guard let local = localSnapshot(accountId: accountId) else {
            finishRun(accountId: accountId, runId: runId, synced: false)
            return
        }
        transport.syncDrafts(local) { [weak self] result in
            guard let self else { return }
            self.queue.async {
                switch result {
                case .success(let merged):
                    let applied = self.applyExchangeResult(merged, accountId: accountId)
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
        drainPendingDeleteList(state.pendingDeletes, index: 0, accountId: accountId, completion: completion)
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
                    var state = self.loadState(accountId: accountId)
                    state.pendingDeletes.removeAll(where: { $0 == draftId })
                    self.saveState(state, accountId: accountId)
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
        guard case .success(let localDrafts) = BearyDraftStore.loadAllResult(forAccount: accountId) else {
            return nil
        }
        let outcome = BearyDraftSync.merge(records: records, localDrafts: localDrafts)
        let applied = BearyDraftStore.applySyncedDrafts(upserts: outcome.upserts, deletedIds: outcome.deletedIds, forAccount: accountId)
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
