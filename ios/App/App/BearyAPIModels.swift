import Foundation
import CryptoKit
import ImageIO
import UIKit

// O-2 拆分：日记／标签／搜索／账户等数据模型（自 BearyAPI.swift 纯搬移，零行为变化）

// MARK: - 数据模型

struct EmoteCount: Codable {
    var emote: String?
    var count: Int?
    var mine: Bool?
}

struct Quote: Codable {
    var id: String?
    var content: String?
    var images: [String]?
    /// 被引用篇自己的图片尺寸（直传引用分支用它，不再误用宿主 entry.imgDims）。
    /// 实测：工作区 worker 的 attachQuotes 目前不返回 img_dims（直传 quote 只有 id/author/content/images/
    /// created_at/is_public/gone/locked），故本字段现阶段恒为 nil；字段先行补位，待服务端透传后直接可用。
    /// 当前引用缩略图已固定 42x42，不依赖本字段（旧 stripW 的 153 兜底宽已随 strip 函数一并删除）。
    var imgDims: [String: [Int]]?
    var createdAt: Int?
    var isPublic: Bool?
    /// 服务端 attachQuotes 直传的引用态（F3 收尾补解码）：gone=原篇已删，locked=原篇未公开。
    var gone: Bool?
    var locked: Bool?
    var authorName: String?
    var authorAvatar: String?
    /// iCity viewer 判定用：被引篇作者 id / 是否为当前查看者本人（服务端按 viewer 下发；
    /// 缺失时调用方按 fail-closed 处理，不凭正文非空推断作者身份）。
    /// 默认 nil：本地构造引用体（如编辑器回传）可省略，解码缺失时同为 nil。
    var authorId: Int? = nil
    var isMine: Bool? = nil
    /// 引用规则简化（2026-10-31）：后端直传的被引篇作者 handle（来源行用）与
    /// 最近一次公开时间（locked 体区分曾公开/从未公开用；毫秒，nil 即从未公开）。
    var authorHandle: String? = nil
    var publishedAt: Int? = nil
    /// 好友第一期：被引篇可见性三档（private/friends/public；服务端未透传时 nil，
    /// 调用方按旧 locked/isPublic 口径兜底，绝不凭缺失推断为仅好友）。
    var visibility: String? = nil
    /// 被引篇的日记时区（服务端 attachQuotes 透传 tz_name；缺失回落 Asia/Shanghai）。
    var tzName: String? = nil
    /// 被引篇展示用时区（来源行日期用）。
    var diaryTimeZone: TimeZone { BearyBeijingDay.timeZone(tzName: tzName) }

    /// 引用有效公开态：公开即 true；仅好友/私密一律 false（fail-closed）。
    /// 本文件双 target 编译，直接实现。
    var isEffectivelyPublic: Bool {
        return isPublic == true
    }
}

extension Quote {
    /// 本地回填（2026-12-21）：纯本地后引用只存 quoteId、没有内容快照，
    /// 渲染时按 id 查本地桶把被引篇转成引用体。暗格／上锁篇不转
    /// （isContentVisible 为假返回 nil），不借引用露原文。
    /// 本地桶只装自己的日记，isMine 缺失按本人计（显式 false 尊重原值），
    /// 否则私密自引会被引用门判成他人未公开占位。
    init?(localEntry entry: Entry) {
        guard BearyQuoteSearchLogic.canPreview(entry), let id = entry.id else { return nil }
        self.init(
            id: id,
            content: entry.content,
            images: entry.images,
            imgDims: entry.imgDims,
            createdAt: entry.createdAt,
            isPublic: entry.isPublic,
            gone: nil,
            locked: nil,
            authorName: entry.authorName,
            authorAvatar: entry.authorAvatar,
            authorId: entry.authorId,
            isMine: entry.isMine ?? true,
            authorHandle: entry.authorHandle,
            publishedAt: entry.publishedAt,
            visibility: entry.visibility,
            tzName: entry.tzName
        )
    }
}


/// 视频日记新建／编辑载荷（Codable，convertFromSnakeCase 直解）：
/// key = 服务端视频 key，posterKey = 首帧封面图片 key，
/// duration = 秒数（≤60）。新建非 nil 才发 video 键；编辑三态见
/// BearyAPI.updateEntry（非 nil 发对象、clearVideo 发显式 null、都无则省略）。
struct EntryVideo: Codable {
    var key: String
    var posterKey: String
    var duration: Int
}

/// Transient exclusions for optimistic map removal. No positive display authority.
struct DiaryMapDeleteAttempts {
    private var pendingDeletes: [String: UUID] = [:]
    var excluded: Set<String> { Set(pendingDeletes.keys) }

    mutating func begin(_ id: String) -> UUID {
        let ticket = UUID()
        pendingDeletes[id] = ticket
        return ticket
    }

    mutating func settle(_ id: String, ticket: UUID) -> Bool {
        guard pendingDeletes[id] == ticket else { return false }
        pendingDeletes[id] = nil
        return true
    }
}

/// One negative signal, never a source of display fields. Keep the version
/// floor even after retirement so an older primary cannot replay a clear.
struct DiaryMapDenial: Equatable {
    private struct Version: Equatable {
        let id: String
        let created: Int
        let updated: Int
        let locked: Bool
        let archived: Bool
        let lockTime: Int?
        let archiveTime: Int?

        init?(_ entry: Entry) {
            guard let id = entry.id, !id.isEmpty, !entry.isPlaceholder, !entry.isSample,
                  let created = entry.createdAt, let updated = entry.updatedAt, updated > 0,
                  entry.isFaceLocked || entry.isArchived,
                  (entry.faceLocked ?? 0) == (entry.isFaceLocked ? 1 : 0),
                  (entry.archived ?? 0) == (entry.isArchived ? 1 : 0),
                  (entry.faceLockedAt ?? 0) <= updated, (entry.archivedAt ?? 0) <= updated else { return nil }
            self.id = id
            self.created = created
            self.updated = updated
            locked = entry.isFaceLocked
            archived = entry.isArchived
            lockTime = entry.faceLockedAt
            archiveTime = entry.archivedAt
        }
    }

    // The newest version identifies a cached signal, not the union of
    // protections. Only a strict primary may acknowledge each one.
    private enum Requirement: Equatable {
        case unseen, pending, cleared
    }

    private struct Observation: Equatable {
        let revision: Int
        let publication: Int
        let attempt: UUID
        let unlocked: Bool
        let restored: Bool
    }

    // Keep only protection metadata. Older pages can repeat any earlier
    // revision, including one already cleared by a strict read.
    private var signals: [Int: Version]
    private var observed: Observation?
    private var lock: Requirement
    private var archive: Requirement
    private let attempt = UUID()
    private let accountId: Int
    private let publication: Int?
    private let version: Version?

    init(_ entry: Entry, accountId: Int, publication: Int?, previous: Self? = nil) {
        self.accountId = accountId
        self.publication = publication
        signals = previous?.signals ?? [:]
        observed = previous?.observed
        lock = entry.isFaceLocked ? .pending : (previous?.lock ?? .unseen)
        archive = entry.isArchived ? .pending : (previous?.archive ?? .unseen)
        let next = Version(entry)
        if let previous {
            // A delayed signal must never lower a newer floor or resolve ambiguity.
            guard previous.accountId == accountId, let old = previous.version, let next,
                  previous.publication != nil,
                  old.id == next.id, old.created == next.created,
                  previous.signals[next.updated] == nil || previous.signals[next.updated] == next,
                  old.updated != next.updated || old == next else { version = nil; return }
            version = old.updated > next.updated ? old : next
        } else {
            version = next
        }
        if let next { signals[next.updated] = next }
    }

    func recognizes(_ entry: Entry) -> Bool {
        guard version != nil, let signal = Version(entry) else { return false }
        return matches(entry) || signals[signal.updated] == signal
    }

    /// Raw observations are negative evidence only. Unlike a cache replay,
    /// a protected primary after a clear is a real withdrawal. Explicit edits
    /// still create their own attempt even for identical bytes.
    @discardableResult
    static func ingest(_ batch: [Entry], accountId: Int, publication: Int, primary: Bool,
                       into ledger: inout [String: Self]) -> Bool {
        var changed = false
        for entry in batch {
            guard (entry.faceLocked ?? 0) != 0 || (entry.archived ?? 0) != 0,
                  let id = entry.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let prior = ledger[id]
            if let prior {
                // An unversioned or conflicting hold already blocks all reads.
                guard prior.version != nil else { continue }
                let reasserted = primary && ((entry.isFaceLocked && prior.lock == .cleared)
                    || (entry.isArchived && prior.archive == .cleared))
                if prior.recognizes(entry) && !reasserted { continue }
            }
            ledger[id] = Self(entry, accountId: accountId, publication: publication, previous: prior)
            changed = true
        }
        return changed
    }

    /// Called only for unique eligible rows from the strict primary read.
    mutating func superseded(by row: Entry, accountId: Int, publication: Int) -> Bool {
        guard self.accountId == accountId, let prior = self.publication, publication > prior,
              let version, row.isMapEligible, row.id == version.id, row.createdAt == version.created,
              let revision = row.updatedAt, revision > version.updated,
              row.faceLockedAt == nil || lock == .unseen,
              row.archivedAt == nil || archive == .unseen else { return false }
        let unlocked = row.faceLocked == 0
        let restored = row.archived == 0
        if let observed {
            // Re-reading identical evidence is safe. Never combine two
            // conflicting versions of one revision, or replay a prior attempt.
            let replay = observed.attempt == attempt && revision == observed.revision
                && publication >= observed.publication
                && unlocked == observed.unlocked && restored == observed.restored
            guard replay || (revision > observed.revision && publication > observed.publication) else { return false }
        }
        observed = Observation(revision: revision, publication: publication, attempt: attempt,
                               unlocked: unlocked, restored: restored)
        if lock == .pending && unlocked { lock = .cleared }
        if archive == .pending && restored { archive = .cleared }
        return lock != .pending && archive != .pending
    }

    func matches(_ cached: Entry) -> Bool {
        guard let version else { return false }
        return version == Version(cached)
    }
}

struct Entry: Codable {
    var id: String?
    var authorId: Int?
    var authorName: String?
    var authorAvatar: String?
    var authorCover: String?
    var content: String?
    /// A4-App（App 端标题，不依赖卡片渲染子项）：服务端 title 字段透传用；
    /// 卡片渲染与空标题占位均未定，本处只做模型字段，不做任何展示回退。
    var title: String?
    /// 搜索命中片段（服务端 /beary/api/search 下发；未部署前为 nil，行内由
    /// BearySearchSnippet 就地从全文算——只做模型字段，不做展示回退）。
    var snippet: String?
    var images: [String]?
    /// 实况映射（服务端 live_videos，convertFromSnakeCase 直解）：静态图 key →
    /// 视频 key（视频 key = 静态图 key + "_live"）；nil/空 = 旧纯静态图，按无
    /// 实况处理。无实况的图不出现在映射里。
    var liveVideos: [String: String]?
    /// 视频日记（服务端 video_key / video_poster_key / video_duration /
    /// video_url / video_poster_url，convertFromSnakeCase 直解）：单段最长
    /// 60 秒的视频日记，nil = 无视频；poster 是图片 key，封面走现有图片
    /// 加载器；video_url 是约 24 小时有效的签名链接。
    var videoKey: String?
    var videoPosterKey: String?
    var videoDuration: Int?
    var videoUrl: String?
    var videoPosterUrl: String?
    var imgDims: [String: [Int]]?
    /// 日记标签（2026-11-18 标签完整版）：服务端 beary_entry_tags 关联表下发，
    /// convertFromSnakeCase 直解；无标签为空数组（富化恒给字段），旧数据缺字段时 nil 按无标签处理。
    var tags: [String]?
    var weather: String?
    /// 天气气温（摄氏度整数，后端 temperature_c；字段未上线时服务端不回传即 nil，卡片不显示气温）。
    var temperatureC: Int?
    /// 批 E 日记位置（2026-11-14 Li 改版：地点改存经纬度，推翻方案 A 只存文本口径；
    /// 服务端字段 location_name / location_district / location_lat / location_lng
    /// 经 convertFromSnakeCase 直解；服务端未透传时为 nil，展示层按无位置处理）。
    var locationName: String?
    var locationDistrict: String?
    /// 日记地点经纬度（2026-11-14 Li 定，见 BearyLocation.swift；旧日记无本字段时为 nil，
    /// 只显示原存地名）。
    var locationLatitude: Double?
    var locationLongitude: Double?
    /// 2026-11-19 七组版：定位地址精度分级字段（服务端 entries 列
    /// location_country / location_region / location_city / location_street，
    /// convertFromSnakeCase 直解；后端未部署前不回传即 nil，显示层向粗回退）。
    var locationCountry: String?
    var locationRegion: String?
    var locationCity: String?
    var locationStreet: String?
    var quoteId: String?
    var quote: Quote?
    var createdAt: Int?
    var publishAt: Int?
    var editDeadline: Int?
    /// 冲突清单第 4 条：最后一次编辑时刻（毫秒，后端 updated_at；未编辑过为 nil）。
    /// 公开内容凭它显示「编辑于 X」；卡片不加「已修订」标记。
    var updatedAt: Int?
    var isPublic: Bool?
    /// iCity：最近一次公开时间（毫秒；私密态为 nil；服务端按 24 小时冷却刷新）。
    var publishedAt: Int?
    /// 好友第一期：可见性三档（private/friends/public；旧行缺失时 nil，调用方
    /// 按 isPublic 兜底：true=公开、其余=私密，不把缺失误标为仅好友）。
    var visibility: String?

    /// 引用规则简化来源行：被引篇作者 handle（后端直传时才有；缺失时来源行不编造）。
    var authorHandle: String? = nil
    /// 日记时区（2026-11-21 v21 §二，17:02 Li 改）：创建草稿时的设备时区 IANA 标识
    /// （服务端 tz_name；旧行缺失时 nil，展示与分组回落 Asia/Shanghai）。
    /// 写在异地、发在异地时以创建草稿时的设备时区为准，之后编辑/发布都不改。
    var tzName: String? = nil
    /// 展示用时区：有值用写下时的时区标识，缺失回落 Asia/Shanghai（存量行保持现有显示不变）。
    var diaryTimeZone: TimeZone { BearyBeijingDay.timeZone(tzName: tzName) }
    /// 展示用日历（公历、周一起始，与 BearyBeijingDay 同口径）。
    var diaryCalendar: Calendar { BearyBeijingDay.calendar(tzName: tzName) }
    /// iCity @：被 @ 者 id（可空）与显示名（卡片/详情 @ 标签用）。
    var mentionedUserId: Int?
    var mentionedName: String?
    var isLocked: Bool?
    var isMine: Bool?
    /// 日记置顶（后端并行施工中）：个人页 scope=author 列表下发 pinned 0/1 与
    /// pinned_at（毫秒，null = 未置顶）；时间线／搜索等其他列表不带置顶排序。
    var pinned: Int?
    var pinnedAt: Int?
    /// 置顶判定：只认显式 1；缺失／其他值一律不算（fail-closed）。
    var isPinned: Bool { pinned == 1 }
    /// 日记归档（2026-12-07）：列表下发 archived 0/1 与 archived_at
    /// （毫秒，null = 未归档）；旧回包缺字段时 nil，按未归档算。
    var archived: Int?
    var archivedAt: Int?
    /// 归档判定：只认显式 1；缺失／其他值一律不算（fail-closed，与 isPinned 同口径）。
    var isArchived: Bool { archived == 1 }
    /// 日记上锁（2026-12-11）：face_locked 0/1 与 face_locked_at（毫秒，
    /// null = 未上锁）；纯本地＋同步标记，服务端没有这列（convertFromSnakeCase
    /// 直解；旧回包／旧同步记录缺字段时 nil，按未上锁算）。
    /// 注意：Entry 另有服务端字段 isLocked（原篇未公开的可见性标记），与
    /// 本地上锁无关，不要混用。
    var faceLocked: Int?
    var faceLockedAt: Int?
    /// 上锁判定：只认显式 1；缺失／其他值一律不算（fail-closed，与 isArchived 同口径）。
    var isFaceLocked: Bool { faceLocked == 1 }
    /// 示例日记 id 唯一定义（收口 2026-12-20）：全仓只留这一处，
    /// 播种／同步排除／统计／通知／地图等一律引它，不再各写一份集合。
    /// 本文件双 target 编译，测试 target 也引得到（示例播种文件不在
    /// 测试 target 里，旧注释的耦合顾虑由此消掉）。
    static let sampleEntryIds: Set<String> = ["sample-1", "sample-2", "sample-3"]
    /// 示例篇判定：只认示例 id 集合。
    var isSample: Bool { Self.sampleEntryIds.contains(id ?? "") }
    /// 私密占位判定：只认显式 true（字段声明见下方 placeholder）。
    var isPlaceholder: Bool { placeholder == true }
    /// 本人浏览面可见档：不在暗格、未上锁。示例／占位照旧可见
    /// （收藏、引用、记忆等本人浏览面现行口径，行为不变；
    /// 搜索／个人页／导出／通知另排示例，见各调用处）；
    /// 与 isContentExposable 的差别只在示例／占位，选档时看清。
    var isContentVisible: Bool { !isArchived && !isFaceLocked }
    /// 内容可露档：暗格、上锁、示例、占位全排除。小组件内容、回顾
    /// 统计等对外露正文处走这一档（原 isWidgetContentVisible 另不排
    /// 占位，占位本无正文日期，收紧为全排除，内容不因此多露）。
    var isContentExposable: Bool { isContentVisible && !isSample && !isPlaceholder }
    /// 可计档（热力／篇数／连续）：上锁计入只计篇数日期不露
    /// 正文（2026-12-19 Li 定），暗格、占位、示例不计。
    /// 原 isWidgetCountable／isMapCountable 与此逐字同口径，已删名。
    var isCountable: Bool { !isArchived && !isPlaceholder && !isSample }

    /// WatchConnectivity leaves this phone. Device-only is an explicit
    /// privacy promise; localOrigin alone is not a propagation restriction.
    var isWatchSummaryEligible: Bool { isContentExposable && isSyncable }

    /// A duplicate live ID may retain an older, less protected copy. Unlike
    /// the display archive, do not pick one ambiguous version for the Watch.
    static func watchSummaryEntries(in primaryRows: [Entry], blockedIds: Set<String>) -> [Entry] {
        let byId = Dictionary(grouping: primaryRows.filter { $0.id?.isEmpty == false }, by: { $0.id ?? "" })
        return primaryRows.filter { entry in
            guard let id = entry.id, !id.isEmpty, !blockedIds.contains(id),
                  byId[id]?.count == 1 else { return false }
            return entry.isWatchSummaryEligible
        }.sorted { a, b in
            if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
            return (a.id ?? "") > (b.id ?? "")
        }
    }

    /// Watch is an exposure surface, not the phone's aggregate statistics.
    /// Even a count must use the same visible population as its snapshot.
    static func watchWeekCount(in entries: [Entry], dayKeys: Set<String>) -> Int {
        entries.filter { entry in
            guard entry.isWatchSummaryEligible, entry.isCountable,
                  let ms = entry.createdAt,
                  let key = BearyBeijingDay.dayKey(ofMs: ms, tzName: entry.tzName) else { return false }
            return dayKeys.contains(key)
        }.count
    }
    /// 系统搜索（Spotlight）可进（2026-12-20 D11，Li 定 opt-in）：
    /// 内容可露档（暗格、上锁、占位、示例全排除）之外，只排除
    /// 用户亲手定的只留本机（deviceOnly）；localOrigin 是同步
    /// 收尾的本地保留标记、不是传播限制，索引不出设备，游客/
    /// 未同步用户的本地新篇照常可进（专家 F16-2，与手表摘要
    /// isWatchSummaryEligible 同口径）。进索引的也只写标题与
    /// 日期（见 BearySpotlightIndex）。
    var isSpotlightIndexable: Bool {
        guard let id = id, !id.isEmpty else { return false }
        return isContentExposable && !isDeviceOnly
    }
    /// 地名、坐标和同组篇数均属内容。旧记录可缺保护位，未知值不展示。
    /// 只留本机仍可在本机看地图，不复用对外传播条件。
    var isMapEligible: Bool {
        isContentExposable && id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            && (faceLocked ?? 0) == 0 && (archived ?? 0) == 0
    }

    static func mapEntries(in primaryRows: [Entry], blockedIds: Set<String>) -> [Entry] {
        // 先查重再过滤，不能让同 ID 的普通副本盖过上锁行。
        let counts = primaryRows.reduce(into: [String: Int]()) { counts, row in
            if let id = row.id { counts[id, default: 0] += 1 }
        }
        return primaryRows.filter { entry in
            guard let id = entry.id, counts[id] == 1, !blockedIds.contains(id) else { return false }
            return entry.isMapEligible
        }
    }

    /// 只留在这台手机（2026-12-09 暗格）：纯本地标记，服务端没有这列；
    /// convertFromSnakeCase 直解（device_only），服务端回包不带即 nil。
    /// 打开后这篇不同步到其他设备；同步合并与落盘时以本地值为准，
    /// 服务端版不覆盖（见 BearyEntrySyncStore.saveDay）。
    var deviceOnly: Bool?
    /// 只留本机判定：只认显式 true；缺失／false 一律不算（fail-closed）。
    var isDeviceOnly: Bool { deviceOnly == true }
    /// 本地独有标记（片5 登录并入）：纯本地字段，服务端不下发
    /// （convertFromSnakeCase 直解 local_origin，回包不带即 nil）。
    /// 游客／导入等只存在于本机的篇落盘时置 true；同步收尾
    /// （finalize／cleanup）凭它保留不删，服务端／iCloud／LAN
    /// 拉回同 id 篇时显式清除（见 mergeDayPage）。与 deviceOnly
    /// 正交：localOrigin 篇照常随 iCloud／LAN 同步，只是不自动
    /// 上传服务端。
    var localOrigin: Bool?
    /// 本地独有判定：只认显式 true；缺失／false 一律不算（fail-closed）。
    var isLocalOrigin: Bool { localOrigin == true }
    /// 本地保留档：只留本机或尚待确认的本地版本。
    /// 同步收尾／本地权威判定使用此档，不是对端传播权限。
    var isLocalOnly: Bool { isDeviceOnly || isLocalOrigin }
    /// isLocalOnly 的旧名（同步收尾调用点在用），转调唯一入口。
    var isLocalOnlyEntry: Bool { isLocalOnly }
    /// 对端传播档（iCloud／LAN）：正文、回收站、附件和删除墓碑
    /// 同一权限，只挡显式只留本机。localOrigin 不是从未外发的证据。
    var isSyncable: Bool { !isDeviceOnly }
    /// 只留本机 id 集合（收藏／评论／日记本指派等附属记录的
    /// 排除集）：构造口径一处，附属腿不再各写一份 filter。
    static func deviceOnlyIds(in entries: [Entry]) -> Set<String> {
        Set(entries.filter { $0.isDeviceOnly }.compactMap { $0.id })
    }
    /// MCP 止血版本指纹基线（纯本地字段，服务端不下发，
    /// convertFromSnakeCase 直解 server_baseline_fingerprint）：
    /// 本地副本分叉时服务端版的内容指纹（口径见
    /// BearyEntrySyncStore.contentFingerprint）。同 id 合并凭它
    /// 判定谁改过：服务端指纹仍等于基线＝只有本地改过，本地胜；
    /// 本地指纹仍等于基线＝只有服务端改过，服务端胜；两边都
    /// 偏离基线＝真双改冲突，输家存冲突快照。无基线的老分叉
    /// 默认本地胜并在首次合并时补记基线。收藏／上锁先落本地的
    /// 副本同样记基线，服务端之后更新能正常盖回显示。
    var serverBaselineFingerprint: String? = nil
    /// iCity 私密占位：服务端对非作者的私密单篇只下发 {placeholder: true, id, published: 0}，
    /// 详情页凭此只显一句“该日记已设为私密”，不带标题／封面／时间／作者名。
    var placeholder: Bool?
    /// 占位文案（服务端 message 字段；详情占位展示仍走本地文案口径，
    /// 见 BearyDetailViewController.showPlaceholder，本字段只作模型透传）。
    var message: String?
    var recipientId: Int?
    var recipientName: String?
    var emotes: [EmoteCount]?
    /// 语音转录独立字段（本地字段，服务端暂无此列；convertFromSnakeCase
    /// 直解 transcript_text，服务端将来下发同名字段即自动对齐）。
    /// 可编辑、进本地搜索；字数统计只算 content，不算本字段。
    /// 同步落盘时入盘版为 nil 沿用旧盘（见 BearyEntrySyncStore.saveDay）。
    var transcriptText: String? = nil
    /// Transport-only song envelope. The published-song sidecar remains the
    /// local edit authority; sync strips this value before writing day rows.
    var songMetadata: BearyDiarySongSync? = nil
    /// 语音日记哈希引用（本地化批4支16）：voiceKey = 音频字节 sha256
    /// 内容哈希（与图片／视频同口径，进媒体缓存、三路同步按哈希搬字节）；
    /// voiceDuration 秒数；voiceFileExtension 源扩展名（m4a/mp3/…，
    /// 哈希文件无扩展名，落回语音库时靠它命名）。服务端暂无此列，
    /// convertFromSnakeCase 直解（voice_key 等），旧记录缺键按 nil。
    /// 入盘版没带且不比旧盘新时沿用旧盘（见 BearyEntrySyncStore.saveDay）；
    /// 严格更新的入盘版 voiceKey 为 nil 即对端已移除语音，本地文件随删。
    var voiceKey: String? = nil
    var voiceDuration: Int? = nil
    var voiceFileExtension: String? = nil
}

/// 标签完整版（2026-11-18）：GET /beary/api/tags 的单条——标签名 + 该标签的本人篇数。
struct BearyTag: Decodable {
    var tag: String
    var count: Int?
}


struct TlCounts: Decodable {
    var total: Int?
    var priv: Int?
    var pub: Int?
    var nextPub: Int?
}

struct EntryList: Decodable {
    var entries: [Entry]?
    // W12 立规矩：mailboxCount 里的 "mailbox" 是内部标识符（与服务端
    // 字段口径对齐），不得进入任何用户侧字符串；字段名一律不改
    // （测试与服务端口径在用）。用户侧文案已 grep 确认无“信箱”“出土”，
    // 后续新增文案也不得复用该标识作展示文案。
    var mailboxCount: Int?
    var trashCount: Int?
    var tlCounts: TlCounts?
    var deliveredTotal: Int?
    /// 旧附加字段（已删模块：客户端不再渲染它；字段仅保留解码兼容，
    /// 服务端停发后自然为 nil）。
    var recentPublished: [Entry]?
    var cloudSongIncomplete: Bool? = nil
}






struct SearchUser: Codable {
    var id: Int?
    var displayName: String?
    var handle: String?
    var avatarUrl: String?
    var coverUrl: String?
}

struct SearchResult: Decodable {
    var users: [SearchUser]?
    var entries: [Entry]?
    var mine: [Entry]?
}


struct MeUser: Decodable {
    /// Settings presents this beside a masked email. Never supply the missing local part.
    var settingsDisplayName: String? {
        let address = email?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty, !name.dropFirst().contains("@"),
              name.lowercased() != address?.components(separatedBy: "@").first?.lowercased()
        else { return nil }
        return name
    }

    var id: Int?
    var email: String?
    var displayName: String?
    var handle: String?
    var avatar: String?
    var coverVer: Int?
    var createdAt: Int?
    var plus: Bool?
    var plusUntil: Int?
    var plusFree: Bool?
    /// Plus 来源（服务端 /me 下发 plus_source）：testflight 早期支持／
    /// redeem_code 兑换码／purchase 购买／gift 赠送；旧服务端不下发
    /// 时为 nil，Plus 页不显来源文案、不编造。带默认值，保管库恢复等
    /// 成员逐项构造可省略。
    var plusSource: String? = nil
    var isAdmin: Bool?
    /// F 批账号页补充（模型字段补充，BearyAPI.swift 不新增方法）：服务端旧版 /me 曾下发
    /// serial_id（TD-000001 式），现行 /me 不再下发；字段留作可选，服务端将来恢复下发时
    /// 账号页 ID 行直接显示它，未下发时账号页按 @handle / 数字 id 回退，绝不编造。
    var serialId: String?
    /// 2026-11-19 七组版：ID 卡背面数据（服务端 diff 在
    /// ~/workspace/settings-reorg-server-diff/，只备不部署——后端未部署前
    /// /me 不下发这三项，均为 nil，ID 卡上显“–”，绝不编造）。
    /// accountRegion：最近一次登录会话的地区；handleChangeCount：改名次数
    /// （handle_history 计数）；handleChangedAt：上次改名时间（毫秒时间戳）。
    var accountRegion: String?
    var handleChangeCount: Int?
    var handleChangedAt: Int?
}

struct MeResponse: Decodable {
    var user: MeUser?
}

/// TF 早期支持永久 Plus 认领回包（POST /api/account/plus-testflight-claim）。
/// status：granted 已发永久／already 本账号已认领／ineligible 不合资格／
/// claimed_by_other 该 App 交易已绑其他账号／closed 认领已截止。
/// ineligible 与 claimed_by_other 以 ok=false 回，调用方按 status 判终局，
/// 不按 ok 一刀切。unsupported（Xcode 环境／认领截止未设）非终局，
/// 调用方不落标记、下次再试。
struct TestFlightClaimResponse: Decodable {
    var ok: Bool?
    var status: String?
    var plusUntil: Int?
    var plusSource: String?
    var error: String?
    var message: String?
}

/// 圣诞活动领取回包（POST /api/account/christmas-2026/claim）。
/// status：granted 已发天数／already_claimed 本账号已领过（days
/// 为当初发放天数）／permanent 永久 Plus 只记集齐不发天数／
/// expired 领取已截止。days 为本次或当初发放的 Plus 天数。
struct ChristmasClaimResponse: Decodable {
    var ok: Bool?
    var status: String?
    var days: Int?
    var plusUntil: Int?
    var error: String?
    var message: String?
}


/// 验码完整响应体（accounts /api/account/verify）。
/// 成功：ok=true，另带 isNew；失败体：error/message 由本文件
/// verify() 转成 .server(展示文案)，不走通用 mapStatus（避免 401 清用户态）。

struct VerifyResponse: BearyOKEnvelope {
    var ok: Bool?
    var isNew: Bool?
    var error: String?
    var message: String?
}

/// People faces are derived, never authorization to expose a diary.
struct BearyFacePhotoRef: Codable, Hashable {
    var entryId: String
    var imageKey: String
}

struct BearyFaceGroup: Codable {
    var id: String
    var personId: String?
    var photos: [BearyFacePhotoRef]
    var featureData: Data?
    var ignored: Bool
    /// Exact source of the stored feature. Legacy groups without this
    /// proof retain their photos/names but must not participate in matching.
    var featureSource: BearyFacePhotoRef? = nil
}

struct BearyPerson: Codable, Equatable {
    var id: String
    var name: String
    var birthdayMonth: Int?
    var birthdayDay: Int?
    var birthdayYear: Int?
    var reminderOn: Bool
    var createdAt: Int
    // Explicit retention keeps the original revocable portrait, without copying bytes.
    var retainedMentionID: String? = nil
    var portraitID: String { retainedMentionID ?? id }
    var isDerived: Bool { id.hasPrefix("mention.") }
}

/// One record per local owner. Never infer ownership of the old unscoped array.
struct BearyPeopleDirectory: Equatable {
    static let prefix = "beary.people.owner.v2."
    let owner: Int
    var people: [BearyPerson] = []
    var dismissed: Set<String> = []
    var hidden: Set<String> = []
    var visible: [BearyPerson] { people.filter { !hidden.contains($0.id) } }
    var key: String { Self.prefix + String(owner) }
    var idPrefix: String { "local.\(owner)." }

    private struct Record: Codable {
        let owner: Int
        let snapshot: Data
        let dismissed: Set<String>
        let hidden: Set<String>
    }

    private var valid: Bool {
        let ids = Set(people.map(\.id))
        return ids.count == people.count && hidden.isSubset(of: ids)
            && Set(people.map(\.portraitID)).count == people.count
            && people.allSatisfy {
                $0.id.hasPrefix(idPrefix) && !$0.name.isEmpty &&
                    ($0.retainedMentionID == nil || $0.retainedMentionID == BearyMentionIndex.key($0.name, owner: owner))
            }
    }

    static func read(_ owner: Int, defaults: UserDefaults = .standard,
                     decode: (Data) throws -> [BearyPerson] = { try JSONDecoder().decode([BearyPerson].self, from: $0) }) -> Self? {
        let empty = Self(owner: owner)
        guard let raw = defaults.object(forKey: empty.key) else { return empty }
        guard let data = raw as? Data, let record = try? JSONDecoder().decode(Record.self, from: data),
              record.owner == owner, let people = try? decode(record.snapshot) else { return nil }
        let result = Self(owner: owner, people: people, dismissed: record.dismissed, hidden: record.hidden)
        return result.valid ? result : nil
    }

    static func clearOwners(defaults: UserDefaults) -> Bool {
        let keys = defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }
        keys.forEach { defaults.removeObject(forKey: $0) }
        return keys.allSatisfy { defaults.object(forKey: $0) == nil }
    }

    /// Caller serializes under the existing names lock and clear admission.
    func install(replacing old: Self, defaults: UserDefaults = .standard,
                 admitted: () -> Bool, write: (Data, String) -> Void) -> Bool {
        guard valid, old.owner == owner, self != old, Self.read(owner, defaults: defaults) == old,
              let snapshot = try? JSONEncoder().encode(people),
              let data = try? JSONEncoder().encode(Record(owner: owner, snapshot: snapshot,
                                                         dismissed: dismissed, hidden: hidden)),
              admitted() else { return false }
        write(data, key)
        return Self.read(owner, defaults: defaults) == self
    }

    mutating func add(_ name: String, now: Int, retaining evidence: BearyPerson? = nil) -> BearyPerson? {
        guard !name.isEmpty else { return nil }
        let matches = visible.filter { $0.name == name }
        if !matches.isEmpty { return matches.count == 1 ? matches.first : nil }
        var person = BearyPerson(id: idPrefix + UUID().uuidString, name: name, reminderOn: true, createdAt: now)
        if let evidence {
            guard evidence.name == name, evidence.id == BearyMentionIndex.key(name, owner: owner),
                  !dismissed.contains(evidence.id) else { return nil }
            person.retainedMentionID = evidence.id
        }
        people.append(person)
        return person
    }

    /// Hide and suppress re-derivation in one write. Group and avatar references
    /// keep their immutable IDs. A later new person never inherits those IDs.
    mutating func hide(_ person: BearyPerson) -> Bool {
        let key = BearyMentionIndex.key(person.name, owner: owner)
        if person.isDerived {
            guard person.id == key, !visible.contains(where: { $0.name == person.name }),
                  !dismissed.contains(key) else { return false }
        } else {
            guard visible.contains(person) else { return false }
            hidden.insert(person.id)
        }
        dismissed.insert(key)
        return true
    }
}

enum BearyPickedPortrait {
    static func jpeg(_ url: URL) -> Data? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard url.isFileURL, let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(url as CFURL, options),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0, w <= 80_000_000 / h else { return nil }
        let resize: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: 256]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, resize as CFDictionary),
              let jpeg = UIImage(cgImage: thumbnail).jpegData(compressionQuality: 0.84),
              jpeg.count <= BearyPersonAvatar.byteLimit else { return nil }
        return jpeg
    }
}

/// No face inference. A linked photo is a revocable reference, never a copy.
enum BearyPersonAvatar: Codable, Equatable {
    case neutral
    case linked(BearyFacePhotoRef, groupID: String?)
    case picked(Data, anchor: String?)

    // Only a new, explicit selection on a manual profile may use its
    // ordinary mentions. Never infer that intent from an old untagged link.
    case manualLink(BearyFacePhotoRef, personID: String)

    static func selection(_ ref: BearyFacePhotoRef, for person: BearyPerson, groupID: String?) -> Self {
        if person.isDerived { return .linked(ref, groupID: nil) }
        if let groupID { return .linked(ref, groupID: groupID) }
        return .manualLink(ref, personID: person.id)
    }

    func authorized(for person: BearyPerson, owner: Int, index: BearyMentionIndex,
                    mentions: [Entry], owned: Set<BearyFacePhotoRef>, groups: [BearyFaceGroup]) -> Bool {
        let personID = person.id
        let manual = personID.hasPrefix(BearyPeopleDirectory(owner: owner).idPrefix)
        let evidence = index.byName[person.name]
        let original = evidence?.id == person.portraitID
            && person.portraitID == BearyMentionIndex.key(person.name, owner: owner)
            && (manual || person.isDerived)
        func contains(_ ref: BearyFacePhotoRef, in entries: [Entry]) -> Bool {
            guard owned.contains(ref) else { return false }
            return entries.contains {
                $0.id == ref.entryId && $0.authorId == owner && $0.isMine != false
                    && $0.isContentExposable && $0.images?.contains(ref.imageKey) == true
            }
        }
        switch self {
        case .neutral: return true
        case let .picked(bytes, anchor):
            guard !bytes.isEmpty, bytes.count <= Self.byteLimit else { return false }
            guard let anchor else { return manual }
            return original && evidence?.entries.contains { $0.id == anchor && $0.isContentExposable } == true
        case let .manualLink(ref, selectedID):
            return manual && selectedID == personID && contains(ref, in: mentions)
        case let .linked(ref, groupID):
            if let groupID {
                return manual && owned.contains(ref) && groups.contains {
                    $0.id == groupID && $0.personId == personID && !$0.ignored && $0.photos.contains(ref)
                }
            }
            return original && contains(ref, in: evidence?.entries ?? [])
        }
    }

    static let byteLimit = 192 * 1024
}

/// Construct before filtering by person or by naming state. A visible photo
/// in two groups is ambiguous even when one group is unnamed, clipped,
/// ignored, or has the same damaged group ID. Keep no hidden photo references.
struct BearyPortraitGroups {
    let visible: [BearyFaceGroup]
    let owner: Int
    private let allowed: Set<BearyFacePhotoRef>
    private var conflicts = Set<BearyFacePhotoRef>()

    init(raw: [BearyFaceGroup], owner: Int, allowed: Set<BearyFacePhotoRef>) {
        self.owner = owner
        self.allowed = allowed
        visible = BearyPeopleExposurePolicy.visibleGroups(raw, allowed: allowed)
        var seen = Set<BearyFacePhotoRef>()
        for group in visible {
            for ref in Set(group.photos) where !seen.insert(ref).inserted {
                conflicts.insert(ref)
            }
        }
    }

    var named: [BearyFaceGroup] { visible.filter { $0.personId != nil && !$0.ignored } }

    func detail(for personID: String) -> [BearyFaceGroup] {
        visible.filter { $0.personId == personID && !$0.ignored }
    }

    func permits(_ ref: BearyFacePhotoRef) -> Bool {
        allowed.contains(ref) && !conflicts.contains(ref)
    }

    func confirmedSource(for person: BearyPerson, currentOwner: Int) -> BearyFacePhotoRef? {
        guard owner == currentOwner, !person.isDerived,
              person.id.hasPrefix(BearyPeopleDirectory(owner: owner).idPrefix) else { return nil }
        var result: BearyFacePhotoRef?
        for group in visible where group.personId == person.id && !group.ignored {
            guard BearyPeopleExposurePolicy.canMatchFeature(group, allowed: allowed),
                  group.featureData?.isEmpty == false, let source = group.featureSource else { continue }
            guard permits(source) else { return nil }
            if result == nil { result = source }
        }
        return result
    }
}

/// One bounded atomic record per owner and person. No original picked file,
/// metadata, library identifier, URL or derived profile name is retained.
struct BearyPersonAvatarFiles {
    let directory: URL

    func location(owner: Int, id: String) -> URL {
        let digest = SHA256.hash(data: Data("\(owner):\(id)".utf8))
        return directory.appendingPathComponent(digest.map { String(format: "%02x", $0) }.joined())
    }

    func read(owner: Int, id: String) throws -> BearyPersonAvatar? {
        let url = location(owner: owner, id: id)
        do {
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= 2 * BearyPersonAvatar.byteLimit else { throw CocoaError(.fileReadCorruptFile) }
            return try JSONDecoder().decode(BearyPersonAvatar.self, from: Data(contentsOf: url))
        } catch let error as NSError where Self.missing(error) {
            return nil
        }
    }

    /// Compare the exact previous record, including absence. A failed read is
    /// never interpreted as an empty slot. UI edits are serialized on main.
    func commit(_ value: BearyPersonAvatar?, replacing previous: BearyPersonAvatar?,
                owner: Int, id: String, admitted: () -> Bool) throws -> Bool {
        guard try read(owner: owner, id: id) == previous, admitted() else { return false }
        try replace(value, owner: owner, id: id)
        return try read(owner: owner, id: id) == value
    }

    func replace(_ avatar: BearyPersonAvatar?, owner: Int, id: String) throws {
        let url = location(owner: owner, id: id)
        guard let avatar else { try remove(url); return }
        if case let .picked(bytes, _) = avatar, bytes.isEmpty || bytes.count > BearyPersonAvatar.byteLimit {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let data = try JSONEncoder().encode(avatar)
        guard data.count <= 2 * BearyPersonAvatar.byteLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    func clear() throws { try remove(directory) }

    private static func missing(_ error: NSError) -> Bool {
        error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)
    }

    private func remove(_ url: URL) throws {
        do { try FileManager.default.removeItem(at: url) }
        catch let error as NSError where Self.missing(error) { return }
    }
}

/// A callback may consume exactly its own request, once. Cancelling or
/// replacing it retires the old provider even for the same profile.
struct BearyAvatarRequest {
    private(set) var pending: UUID?
    mutating func begin() -> UUID {
        let token = UUID()
        pending = token
        return token
    }
    mutating func cancel() { pending = nil }
    mutating func consume(_ token: UUID) -> Bool {
        guard pending == token else { return false }
        cancel()
        return true
    }
}

/// An in-memory index over the already verified, newest-first People snapshot.
/// A spelling is evidence for a mention, never a face match or a person merge.
struct BearyMentionIndex {
    struct Evidence {
        let id: String
        let name: String
        var entries: [Entry]
    }
    private(set) var byName: [String: Evidence] = [:]

    static func key(_ name: String, owner: Int) -> String {
        let normalized = name.precomposedStringWithCanonicalMapping
        return "mention." + Data(SHA256.hash(data: Data("\(owner):\(normalized)".utf8))).base64EncodedString()
    }

    /// Same start, UTF-16 limit and punctuation boundary as currentMentionQuery.
    /// Reject a whole malformed token, including mail, handles inside URLs,
    /// repeated @ and overlong names, rather than taking a plausible prefix.
    static func names(in text: String) -> Set<String> {
        guard text.contains("@") else { return [] }
        var result = Set<String>()
        for word in text.split(whereSeparator: { $0.isWhitespace }) where word.first == "@" {
            let tail = word.dropFirst()
            let name = tail.prefix { !$0.isPunctuation && $0 != "\u{FFFC}" }
            guard !name.isEmpty, name.utf16.count <= 20,
                  name.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) }),
                  !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  tail.dropFirst(name.count).allSatisfy({ $0.isPunctuation && $0 != "@" }) else { continue }
            result.insert(String(name))
        }
        return result
    }

    init(entries: [Entry], owner: Int) {
        for entry in entries where entry.isContentExposable && entry.id?.isEmpty == false
            && entry.authorId == owner && entry.isMine != false {
            let names = Self.names(in: entry.title ?? "").union(Self.names(in: entry.content ?? ""))
            for name in names {
                byName[name, default: Evidence(id: Self.key(name, owner: owner),
                                               name: name, entries: [])].entries.append(entry)
            }
        }
    }

    func candidates(manualNames: Set<String>, dismissed: Set<String>) -> [Evidence] {
        byName.values.filter { !manualNames.contains($0.name) && !dismissed.contains($0.id) }
    }
}

enum BearyPeopleExposurePolicy {
    /// Raw primary rows may contain duplicate IDs after a date move.
    /// A tie is not proof of current visibility; omit that ambiguous ID.
    static func visibleEntries(_ raw: [Entry], blockedIds: Set<String> = []) -> [Entry] {
        // Compare all versions before checking visibility. A newer row supersedes
        // an older tie, but a tie at the newest timestamp hides the entire ID.
        var latestByID: [String: (index: Int, tied: Bool)] = [:]
        for index in raw.indices {
            guard let id = raw[index].id, !id.isEmpty, !blockedIds.contains(id) else { continue }
            if let previous = latestByID[id] {
                let stamp = raw[index].updatedAt ?? 0
                let best = raw[previous.index].updatedAt ?? 0
                if stamp < best { continue }
                if stamp == best {
                    latestByID[id] = (previous.index, true)
                    continue
                }
            }
            latestByID[id] = (index, false)
        }
        // Sort offsets, keeping the full diary rows in their original buffer.
        let indices = latestByID.values.compactMap { candidate -> Int? in
            guard !candidate.tied else { return nil }
            let latest = raw[candidate.index]
            guard latest.isContentExposable else { return nil }
            return candidate.index
        }
        return indices.sorted { (raw[$0].createdAt ?? 0) > (raw[$1].createdAt ?? 0) }.map { raw[$0] }
    }

    static func allowedRefs(entries: [Entry]) -> Set<BearyFacePhotoRef> {
        Set(entries.filter { $0.isContentExposable && $0.id?.isEmpty == false }.flatMap { entry in
            (entry.images ?? []).filter { !$0.isEmpty }.map {
                BearyFacePhotoRef(entryId: entry.id ?? "", imageKey: $0)
            }
        })
    }

    static func hasAuthorizedFeatureSource(_ group: BearyFaceGroup, allowed: Set<BearyFacePhotoRef>) -> Bool {
        guard group.featureData != nil, let source = group.featureSource else { return false }
        return group.photos.contains(source) && allowed.contains(source)
    }

    static func canMatchFeature(_ group: BearyFaceGroup, allowed: Set<BearyFacePhotoRef>) -> Bool {
        hasAuthorizedFeatureSource(group, allowed: allowed)
            && !group.photos.isEmpty && group.photos.allSatisfy { allowed.contains($0) }
    }

    static func splitGroup(_ group: BearyFaceGroup, photo: BearyFacePhotoRef, id: String) -> BearyFaceGroup {
        // Only the exact source may retain that feature after splitting.
        let exact = group.featureSource == photo && group.featureData != nil
        return BearyFaceGroup(id: id, personId: group.personId, photos: [photo],
                              featureData: exact ? group.featureData : nil, ignored: group.ignored,
                              featureSource: exact ? photo : nil)
    }

    /// Only whole, currently exposed groups for this person are mergeable.
    /// A partially projected group may still show its allowed photos, but must
    /// never make an otherwise impossible merge appear actionable.
    static func mergeableGroups(_ raw: [BearyFaceGroup], personId: String,
                                allowed: Set<BearyFacePhotoRef>) -> [BearyFaceGroup] {
        raw.filter { $0.personId == personId && !$0.ignored
            && !$0.photos.isEmpty && $0.photos.allSatisfy { allowed.contains($0) } }
    }

    static func visibleGroups(_ raw: [BearyFaceGroup], allowed: Set<BearyFacePhotoRef>) -> [BearyFaceGroup] {
        raw.compactMap { group in
            var current = group
            current.photos = group.photos.filter { allowed.contains($0) }
            guard !current.photos.isEmpty else { return nil }
            // Old group feature provenance is not tracked. Never use a
            // feature if any of its original references are unauthorized.
            if current.photos.count != group.photos.count || !canMatchFeature(group, allowed: allowed) {
                current.featureData = nil
                current.featureSource = nil
            }
            return current
        }
    }
}
