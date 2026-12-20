import UIKit

/// 日记置顶共享口径（2026-11-03 Li 定；2026-12-08 Li 改定最多 3 篇，覆盖单槽位口径；
///   2026-12-07 个人页重构：入口与徽标随个人页头部撤掉，搬到时间线）：
/// - 置顶排序在时间线／日记本内列表／标签列表三处生效（2026-12-15
///   预览定版①）：置顶篇带图钉＋橙色“置顶”标识，置顶区排在列表最前面，
///   置顶／取消时行飞到置顶区／原日期位置；其余列表顺序不动。
/// - 置顶／取消置顶入口在日记卡片 ⋯ 菜单（时间线、日记本内列表、标签
///   列表三处同款，2026-12-10 Li 定菜单统一）：未置顶显“置顶”，已置顶
///   显“取消置顶”，只对本人日记出现，点按即时生效（乐观更新）。
/// - 置顶标识：时间线卡片与详情／搜索等卡片均画图钉与“置顶”文字（卡片徽标按 isPinned，不再限 .profile 模式）。
/// - 上限接统一门（2026-12-11 Li 定，覆盖 2026-12-08「不走 Plus 门」）：
///   免费最多 3 篇、Plus 不限，免费档已满 3 篇时点按第 4 篇只弹
///   toast“最多置顶 3 篇”，不调接口、不改本地态。
///   服务端 pinMax 仍为 3、满了回 pin_limit 码兜底。
/// - 仅本人可置顶自己的日记（菜单行门禁＋服务端作者校验）。
/// - 图标走官方 icon_pin（BearyFeedIconCache／BearyIconImages 同款缓存口径），不得自绘。
/// - 本文件在 App target 与 BearyCoreTests target 都编（#1037 起进测试 target；
///   依赖的 SessionManager／BearyConfirmSheet 在测试包内用最小替身，见 BearyCoreTests.swift）。
enum BearyDiaryPin {

    /// 置顶上限（数值登记在 BearyPlusGate.freePinLimit；
    /// 测试 target 的 BearyPlusGate 替身同步同值）。
    static var maxPinnedCount: Int { BearyPlusGate.freePinLimit }

    /// 本账号的置顶记忆：已知的置顶篇 id 集合（最多 3 个）。
    /// 供时间线“当前列表未必含全部置顶篇”时判断上限用：列表里没有的置顶篇
    /// 靠记忆补数；服务端仍是最终依据，记忆只作上限判断用。
    /// 只在“见到置顶篇”时写入，缺失不清除（列表未必含全部置顶篇，缺失 ≠ 未置顶）。
    /// 第九轮 01：按用户 id 分桶保存（草稿桶 BearyDraftStore.setAccount 同款口径，
    /// 内存态不跨账号）。切号即重置：快照读的是当前登录账号的分桶，换号后读到
    /// 的是新号的分桶（初始为空），A 的置顶 id 再也不会在 B 账号下计入上限；
    /// 旧号分桶保留、切回即恢复。
    private static var pinnedEntryIdsByUserId: [Int: Set<String>] = [:]

    /// 当前账号的置顶记忆：登录走用户 id，游客走本地 -1 桶（与收藏/
    /// 上锁同口径）；两桶互不串，登录后读的是账号桶、游客桶原样保留。
    static var currentPinnedEntryIds: Set<String> {
        get {
            let userId = SessionManager.localAccountId
            return pinnedEntryIdsByUserId[userId] ?? []
        }
        set {
            let userId = SessionManager.localAccountId
            if newValue.isEmpty {
                pinnedEntryIdsByUserId.removeValue(forKey: userId)
            } else {
                pinnedEntryIdsByUserId[userId] = newValue
            }
        }
    }

    /// 从列表同步记忆：把列表里全部 isPinned 的篇并进记忆；列表里已不置顶的篇
    /// 从记忆里去掉——列表是最新的事实来源（另一台设备取消置顶后，记忆不
    /// 再占名额）。删掉的日记不会再出现在列表里，残留的记忆 id 只在本次
    /// 启动内有效（内存态，重启即清），服务端仍是最终依据。
    static func noteEntries(_ entries: [Entry]) {
        var ids = currentPinnedEntryIds
        for entry in entries {
            guard let id = entry.id, !id.isEmpty else { continue }
            if entry.isPinned {
                ids.insert(id)
            } else {
                ids.remove(id)
            }
        }
        currentPinnedEntryIds = ids
    }

    /// 置顶／取消置顶成功后同步记忆。
    static func notePinResult(entryId: String, pinned: Bool) {
        var ids = currentPinnedEntryIds
        if pinned {
            ids.insert(entryId)
        } else {
            ids.remove(entryId)
        }
        currentPinnedEntryIds = ids
    }

    /// 本人判定（isMine 或 authorId == 当前登录用户；游客本地篇
    /// authorId == -1 且未登录同为本人，与详情页 isAuthor 同口径）。
    static func isOwn(_ entry: Entry) -> Bool {
        if entry.authorId == SessionManager.localAccountId && SessionManager.shared.currentUser == nil {
            return true
        }
        return entry.isMine == true || (entry.authorId != nil && entry.authorId == SessionManager.shared.currentUser?.id)
    }

    /// 除目标篇外已知的置顶篇 id 集合：本页列表里的置顶篇＋共享记忆，并集去重。
    static func pinnedIds(excluding entryId: String, in entries: [Entry]) -> Set<String> {
        var ids = Set(entries.filter { $0.id != entryId && $0.isPinned }.compactMap { $0.id })
        ids.formUnion(currentPinnedEntryIds.filter { $0 != entryId })
        return ids
    }

    /// 除目标篇外已置顶的篇数（列表＋记忆并集）。
    static func pinnedCount(excluding entryId: String, in entries: [Entry]) -> Int {
        pinnedIds(excluding: entryId, in: entries).count
    }

    /// 是否已满上限（目标篇除外）：满了再置顶只弹 toast，不调接口。
    /// 上限接统一门（2026-12-11 Li 定）：免费 3 篇、Plus 不限，
    /// toast「最多置顶 3 篇」只在真拦时弹。
    static func isAtPinLimit(excluding entryId: String, in entries: [Entry]) -> Bool {
        BearyPlusGateLogic.isAtPinLimit(
            pinnedCountExcludingTarget: pinnedCount(excluding: entryId, in: entries),
            maxPinnedCount: maxPinnedCount,
            canUsePlus: BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser))
    }

    /// 是否需要同步服务端置顶（与批量置顶同口径）：已登录且非
    /// 本地独有／只留本机篇才调服务端——发布已不走服务端，本地新篇
    /// 服务端无此篇，调 pin 必 404 回滚，置顶永远落不了地。
    static func needsServer(_ entry: Entry) -> Bool {
        // 本地先行（批2 D）：同步路由永不选 Beary 服务器路
        // （BearySyncRouter 只选 iCloud/WebDAV/Dropbox/LAN/仅本机），
        // 置顶只落本地桶、靠同步路对账，不直写服务器、不进
        // 离线 outbox、失败不回滚。路由将来启用服务器路时在此恢复。
        false
    }

    /// 置顶落盘的账号桶：游客本地篇 -1，其余当前账号（未登录回落 -1）。
    static func pinAccountId(for entry: Entry) -> Int {
        if entry.authorId == SessionManager.localAccountId && SessionManager.shared.currentUser == nil {
            return SessionManager.localAccountId
        }
        return SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
    }

    /// 跨 id 同一篇判定（clientReq 版与 lan-/dav- 版并存时 id 去重失效）：
    /// 精确 createdAt＋标题＋正文全等，且至少一份带跨通道信号
    /// （lan-/dav- 前缀或本地独有标记），图片 basename 集／标签集
    /// 冲突即否决、一方缺失不否决；空正文无图不做模糊判定，防误杀
    /// 两篇真同文同时的独立日记。
    static func isSameEntryAcrossIds(_ a: Entry, _ b: Entry) -> Bool {
        guard let aId = a.id, let bId = b.id, !aId.isEmpty, !bId.isEmpty, aId != bId else { return false }
        guard let aCreated = a.createdAt, aCreated == b.createdAt else { return false }
        let aContent = (a.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let bContent = (b.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard aContent == bContent else { return false }
        guard (a.title ?? "") == (b.title ?? "") else { return false }
        let aImages = Set((a.images ?? []).map { ($0 as NSString).lastPathComponent })
        let bImages = Set((b.images ?? []).map { ($0 as NSString).lastPathComponent })
        guard !aContent.isEmpty || !aImages.isEmpty else { return false }
        if !aImages.isEmpty && !bImages.isEmpty && aImages != bImages { return false }
        let aTags = Set(a.tags ?? []), bTags = Set(b.tags ?? [])
        if !aTags.isEmpty && !bTags.isEmpty && aTags != bTags { return false }
        let crossChannel = aId.hasPrefix("lan-") || aId.hasPrefix("dav-")
            || bId.hasPrefix("lan-") || bId.hasPrefix("dav-")
            || a.isLocalOnlyEntry || b.isLocalOnlyEntry
        return crossChannel
    }

    /// 置顶失败 toast 文案：401／404／403／503 按接口口径分流，其余走通用失败文案；
    /// 限流沿用项目现有 rate_limited／429 文案。带码的 403 经通用路 mapStatus
    /// （codeFirst）解成 .server(code, 403)，可按业务码分流（rate_limited／
    /// pin_limit 等）；未列出的码走通用文案，不编造服务端码。
    static func errorMessage(for error: APIError, pinning: Bool) -> String {
        switch error {
        case .unauthorized:
            return BearyRepeatedCopy.loginRequired
        case .notFound:
            return NSLocalizedString("diary.pin.not_found", comment: "")
        case .http(let status, _) where status == 403:
            return NSLocalizedString("diary.pin.author_only", comment: "")
        case .http(let status, _) where status == 503:
            return NSLocalizedString("diary.pin.unavailable", comment: "")
        case .server(let code, _) where code == "rate_limited":
            return BearyRepeatedCopy.tooFrequentRetryLater
        case .server(let code, _) where code == "pin_limit":
            // pin_limit 只在置顶已满 3 篇时回（服务端 pinMax == 3）；
            // 文案走 diary_pin.limit_reached（Li 定版“最多置顶 3 篇”）。
            // 英文为 agent 译法，待 Li 纠正。
            return NSLocalizedString("diary_pin.limit_reached", comment: "")
        case .http(let status, _) where status == 429:
            return BearyRepeatedCopy.tooFrequentRetryLater
        default:
            return pinning ? NSLocalizedString("diary.pin.failed", comment: "") : NSLocalizedString("diary.pin.unpin_failed", comment: "")
        }
    }
}
