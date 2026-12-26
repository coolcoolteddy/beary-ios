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

/// 这一天的歌：本地元信息（不是正文）。
struct BearySong: Codable, Equatable {
    var id: String
    var title: String
    var artist: String
    var artworkURL: String?
    var previewURL: String?
    var appleMusicURL: String?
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

/// 本机草稿歌曲 sidecar：按草稿身份存，不进草稿的跨端 payload。
/// 旧全局 pending 无可证实的归属，不自动绑定或删除。
enum BearyDraftSongStore {
    // 草稿库已是单一本机桶；同一草稿 id 在游客登录切换后仍代表同一篇。
    private static func key(draftId: String) -> String {
        "beary.song.draft.v1.\(draftId)"
    }

    static func song(draftId: String, defaults: UserDefaults = .standard) -> BearySong? {
        guard let data = defaults.data(forKey: key(draftId: draftId)) else {
            return nil
        }
        return try? JSONDecoder().decode(BearySong.self, from: data)
    }

    static func set(_ song: BearySong?, draftId: String, defaults: UserDefaults = .standard) {
        let storageKey = key(draftId: draftId)
        if let song, let data = try? JSONEncoder().encode(song) {
            defaults.set(data, forKey: storageKey)
        } else if song == nil {
            defaults.removeObject(forKey: storageKey)
        }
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

/// Single-use identity bound when a picker controller is presented, not when
/// its delegate later returns data. Unrelated controllers cannot consume it.
struct BearyVideoPickerBinding {
    private var controller: ObjectIdentifier?
    private var scope: BearyVideoPickerPresentation?

    mutating func bind(controller: ObjectIdentifier, scope: BearyVideoPickerPresentation) {
        self.controller = controller
        self.scope = scope
    }

    mutating func take(controller: ObjectIdentifier) -> BearyVideoPickerPresentation? {
        guard self.controller == controller else { return nil }
        let result = scope
        self.controller = nil
        self.scope = nil
        return result
    }
}
