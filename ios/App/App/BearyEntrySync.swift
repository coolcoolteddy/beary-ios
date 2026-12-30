import BackgroundTasks
import Foundation
import UIKit

// ===== 登录后全量同步编排 =====
// 用户原话：登录后立即读取云端的所有日记，存到本地。
//
// 纯存储核（日文件读写、回收站整桶读写、写盘成败报告）见 BearyEntrySyncStore.swift；
// 本文件只做编排：后台翻页拉取 + 整批提交，不碰任何 UI。
//
// scope 选择（服务端实证，teddy_beary/worker.js GET /beary/api/entries）：
//   - .timeline：仅以 author_id = session.id 过滤，不限 publish_at——
//     私密 + 已公开 + 投递中（publish_at > now）全含，是“自己全部日记”的完整口径；
//   - .mine：另加 publish_at <= now，会漏掉未送达（投递中）的日记，故不选。
// 全量同步用 .timeline 且不带 date 参数（带 date 会按北京日界过滤当天），
// limit 50 + before/before_id 游标（created_at DESC, id DESC）翻页到空为止。
//
// 与内存日缓存的关系：落盘是 dayEntriesCache 的持久层，不是第二套真相——
//   读顺序永远是内存 → 落盘 → 网络；每次网络日成功都同时写内存与落盘；
//   全量同步只写落盘（时间线页的内存由切日时的落盘读取与静默刷新接管，
//   当日新鲜度仍由切日静默刷新保证，不由同步推送）。
//
// 触发点：SceneDelegate 的 onUserChanged 回调——登录成功后的 refreshMe
// 与冷启动的 refreshMe 都汇到这里。user != nil 时 kick，nil 时复位。
// 节流：同一启动内同一账号只跑一次（onUserChanged 在每次 refreshMe 成功时都触发，
// 前台刷新不重复跑）；账号变化时重跑；在途时不重复触发。
// 5-27 重跑入口：被写盘守卫挡下的同步未置 synced 标志，前台恢复 / 时间线
// 下拉刷新时调 kickForCurrentUser() 即可补一次 kick（内部去重已覆盖已同步
// 与在途两种情况）；接线点在 SceneDelegate / 时间线文件，不在本文件，见
// kickForCurrentUser 的注释（待协调人转交 W10 / W2 接线）。
//
// 失败静默：任一页失败、401、游标缺失即中止，不弹 toast、不阻塞，下次触发
// 重跑。第四轮增量 01：分批持久化取代整批提交——每页拉完即按日并入落盘
// （不攒全量进内存、不设页数/篇数上限），失败时只记失败态、已落盘的有效页
// 保留，下次 kick 续跑（同 epoch 且其间无本地写盘时用进度文件里的游标接着
// 拉，否则从头重跑）；带删除行为的收尾（精确集合重写、清旧日文件）只在整轮
// 拉完且完整性校验通过后做。第四轮增量 04：entries 缺字段（nil）绝不等同
// 于空列表、分组跳过数大于 0 即中止并记失败态。第四轮增量 11：kick 时捕获
// authEpoch 与任务代次，分页回调与最终提交前双重校验，旧任务回包丢弃。
// 第四轮审计 15：静默仍是设计意图，另加只读状态模型（见 BearySyncState）
// 供设置页展示四态，失败只改状态、不弹打扰性提示。
//
// 登出：同步桶按草稿口径保留（现行登出只清当前账号图片缓存，草稿与搜索桶均保留；
// 同步桶只含本账号自己的日记，与草稿同级敏感度；下次登录全量覆盖写入，
// 他人账号的桶在任何情况下都不动）。
//
// 并发说明：落盘写是单文件原子写（.atomic）；同步提交与时间线日写透若在
// 同一时刻写同一日文件，后写者胜，双方都是服务端派生数据，
// 下次切日静默刷新会纠正任何残差。
//
// 回收站同步（登录后全量同步扩展，与日记同步同批触发、各自独立成败）：
//   - 接口：GET /beary/api/trash?limit=50&before&before_id（deleted_at DESC, id DESC），
//     before 传末条 deleted_at 毫秒字符串，beforeId 传其 id；独立端点、独立模型 TrashItem；
//   - 桶：Application Support / beary_trash_sync_<uid>/trash.json 单文件整桶（服务端序），
//     与日记桶绝不混写；空数组文件即“已同步、回收站为空”，只有缺失/损坏才回网络；
//   - 读：回收站页进页先读本地秒显（不转菊花），再静默整桶重拉对齐；
//   - 写：删帖进桶（removeDeletedEntry 旁路）、恢复/彻底删除清桶；失败回滚靠下次刷新纠正。
//   - 提交守卫（5-26）：与日记腿同款写盘代际——同步拉取开始后发生过任何
//     trash.json 写盘，本次提交跳过保旧盘（不抹同步途中删帖进桶的记录），下次 kick 重跑。
//
// 路由（LAN piece 2）：每轮只选一次路（kickIfNeeded），整轮走到底——
//   - LAN：有已配对的 peer 已连接（BearyLANSync.isAvailable）且该 peer 的
//     首次全量同步已被用户明确确认（BearyLANPairingManager），否则走云端；
//     测试可注入 testTransportOverride 代替真连接；
//   - 云端：原有 BearyAPI.shared 路径，一行未动；
//   - LAN 轮次用自己的 lanEpoch 身份，不用云端 authEpoch——云端 401 / 登出 /
//     切账号不杀 LAN 轮次，LAN 断开也不杀云端轮次；取消配对 / 登出时
//     lanEpoch 递增，旧 LAN 回包全部丢弃；
//   - 收尾不变：两腿的 complete 标记照常写，lastCombinedSyncDate 仍是
//     LAN 与云端共用的去重时间戳——云端 fetchEntriesSince 在 LAN 同步后
//     拿到空页即停；
//   - 云端收尾后要保护本地 LAN-only 条目（finish 时 finalize 会删掉云端
//     没给的 lan 条目）：收尾前先把本地 lan 条目捞出来，校验通过后再插回；
//     lan 条目留在本地（媒体迁移片6：重发服务器的调和路已删）；
//   - 冲突仍走现有 newest wins + 败者进快照，LAN 从不在设备时钟上仲裁，
//     云端时间戳是最终裁决。

/// 只读同步状态模型——设置页与同步条据此展示四态，不弹打扰性提示。
/// 状态由全部七条腿共同决定（取较差者）：任一腿在途即正在同步，
/// 任一腿失败即同步失败；日记与回收站都已提交成功、且其余腿无在途
/// 无失败才算已同步（草稿等腿失败不再假装已同步，Li 2026-12-19 定）。
enum BearySyncState: String {
    /// 使用本地内容：本启动尚未同步成功过（首启、未登录、或同步从未跑完）。
    case usingLocal
    /// 正在同步：任一腿在途。
    case syncing
    /// 已同步：日记与回收站本启动都已提交成功，其余腿无在途无失败。
    case synced
    /// 同步失败：任一腿失败，下次触发重跑。
    case failed

    var displayText: String {
        switch self {
        case .usingLocal: return NSLocalizedString("settings.sync.using_local", comment: "")
        case .syncing: return NSLocalizedString("settings.lan_sync.sync_started", comment: "")
        case .synced: return NSLocalizedString("settings.sync.synced", comment: "")
        case .failed: return NSLocalizedString("settings.data_status.sync_failed", comment: "")
        }
    }
}

extension Notification.Name {
    /// 第四轮审计 15：同步状态变迁广播（主线程发出；设置页据此刷新同步状态行）。
    static let bearySyncStateDidChange = Notification.Name("bearySyncStateDidChange")
    /// 组合态发布广播（主线程发出，currentUser 守卫之前）：带账号与状态，
    /// 局域网页据此直接刷新同步状态与上次同步时间——游客轮次 accountId
    /// 为哨兵 -1，守卫后的 bearySyncStateDidChange 发不出来，页面只能靠
    /// 这条按账号过滤的广播。守卫后的快照更新与旧广播口径不变。
    /// userInfo: ["accountId": Int, "state": String（BearySyncState rawValue）,
    /// "failedLegTitles": [String]]
    static let bearySyncStateDidPublish = Notification.Name("bearySyncStateDidPublish")
    /// 同步完成广播（主线程发出，currentUser 守卫之前）：组合态离开
    /// .syncing 时发一次，时间线/合集据此静默重拉本地数据——游客轮次
    /// accountId 为哨兵 -1，守卫后的 bearySyncStateDidChange 发不出来。
    /// userInfo: ["accountId": Int, "diaryFailed": Bool]——日记腿失败时
    /// 盘上无新数据，接收方跳过刷新；回收站腿单独失败仍刷新。
    static let bearySyncDidComplete = Notification.Name("bearySyncDidComplete")
    /// 清除本机数据完成广播（主线程发出）：单桶全清、不分账号，
    /// 接收方不得按账号号过滤——此前借 bearySyncDidComplete 带
    /// 单桶号 -1 广播，登录态时间线按真号守卫直接丢弃，清后
    /// 旧日记仍挂在内存表上，退 App 重进才消失（2026-12-23
    /// 真机）。收到即清内存缓存并重拉到空态。
    static let bearyLocalDataDidClear = Notification.Name("bearyLocalDataDidClear")
    /// 发布后补拉待办变迁广播（主线程发出；时间线据此刷新当日面板）。
    /// userInfo: ["dayKey": String, "resolved": Bool]——resolved=true 指
    /// 该日待办已清干净（已落盘 / 已删 / 触顶摘除），时间线凭它决定是否
    /// 静默重拉该日；resolved=false 是该日新出现待办，只刷新表头“同步中”。
    static let bearyPendingRefetchDidChange = Notification.Name("bearyPendingRefetchDidChange")
    /// 发布后单篇补拉落盘广播（主线程发出；本地通知据此撤掉该日 21:00 提醒）。
    /// userInfo: ["accountId": Int, "dayKey": String]——dayKey 是本篇的本地日（与每晚提醒标识同口径）。
    static let bearyPublishedEntryDidLand = Notification.Name("bearyPublishedEntryDidLand")
    /// 本地活盘日内容变迁广播（主线程发出）：bumpRevision 收口发出，
    /// 发布／编辑／删除／上锁／进暗格／批量／导入／同步落盘全覆盖——
    /// 同步关或同步状态未变时手表／小组件也靠它刷新，不等同步广播。
    /// userInfo: ["accountId": Int]
    static let bearyLocalEntriesDidChange = Notification.Name("bearyLocalEntriesDidChange")
    /// Privacy projections must be invalidated even when only the trash
    /// bucket or delete/purge authority changes.
    static let bearyPeoplePrivacySourcesDidChange = Notification.Name("bearyPeoplePrivacySourcesDidChange")
}

/// 日记／回收站之外的七条腿：各自在自己的单例／文件里跑数据面，
/// 成败统一汇报到 BearyEntrySync 的组合态（一个状态、一条发布广播），
/// 不再各自静默失败。标题复用现行文案键，不新增 key。
enum BearySyncLeg: String, CaseIterable {
    case settings
    case drafts
    case books
    case bookmark
    case profileAssets
    case attachments
    case templates

    var title: String {
        switch self {
        case .settings: return NSLocalizedString("drawer.settings", comment: "")
        case .drafts: return NSLocalizedString("settings.data_status.drafts", comment: "")
        case .books: return NSLocalizedString("books.title", comment: "")
        case .bookmark: return NSLocalizedString("drawer.favorites", comment: "")
        case .profileAssets: return NSLocalizedString("profile.page_title", comment: "")
        case .attachments: return NSLocalizedString("attachment.title", comment: "")
        case .templates: return NSLocalizedString("template.picker.title", comment: "")
        }
    }
}

/// 登录后全量同步编排：后台翻页拉取 + 整批提交，不碰任何 UI。
final class BearyEntrySync {
    static let shared = BearyEntrySync()

    /// 媒体迁移片6：登录态 kick 时的旁路钩子（AppDelegate 接历史
    /// 媒体迁移；本文件在测试 target 里，不能直引隐私页文件类型，
    /// 故走闭包注入，与 BearyAPI.localLockOverlay 同款）。
    static var onKickForLoggedInUser: ((Int) -> Void)?

    /// 设置腿触发钩子（AppDelegate 接 BearySettingsSync）：设置同步
    /// 文件不在测试 target 里，本文件不能直引，故走闭包注入（同上）。
    /// 入参为账号与本轮已定死的路，设置腿不再自己选路。
    static var onKickSettingsLeg: ((Int, (kind: BearySyncTransportKind, transport: BearySyncTransport?)) -> Void)?
    /// 设置腿看门狗放弃钩子（AppDelegate 接）：腿超时判失败时清其
    /// 在途标志，免得下一次 kick 永远只记待跑。
    static var onAbandonStuckSettingsLeg: ((Int) -> Void)?

    let queue = DispatchQueue(label: "com.beary.entry-sync", qos: .utility)
    var syncingAccountId: Int?
    var syncedAccountIdThisLaunch: Int?
    // 回收站腿（与日记腿同批触发、各自独立成败：日记已同步不影响回收站重试，反之亦然）。
    var trashSyncingAccountId: Int?
    var trashSyncedAccountIdThisLaunch: Int?
    // 收藏腿（与日记腿同批触发、各自独立成败；单次往返、无分页。
    // 成败汇报组合态：失败显示失败，不再静默）。
    var bookmarkSyncingAccountId: Int?
    var bookmarkSyncedAccountIdThisLaunch: Int?
    // profile-assets 腿（头像／表情／评论通用腿，与收藏腿同批触发、
    // 各自独立成败；成败同样汇报组合态）。
    var profileAssetsSyncingAccountId: Int?
    var profileAssetsSyncedAccountIdThisLaunch: Int?
    // 附件腿（2026-12-20 严重3）：与收藏腿同批触发；大附件
    // 字节在途期间组合态停在同步中，同步条即进度，不弹窗
    // 不加文案（Li 定）。
    var attachmentSyncingAccountId: Int?
    var attachmentSyncedAccountIdThisLaunch: Int?
    /// 第四轮审计 15：各腿失败账号（拉取失败、写盘失败、超限、游标缺失时记；
    /// 重跑 kick 与提交成功时清）。只读状态模型据此算失败态。
    var diaryFailedAccountId: Int?
    var trashFailedAccountId: Int?
    /// 第四轮审计 15：只读同步状态快照（主线程读）——设置页据此展示四态。
    /// 各腿状态变迁时由同步串行队列算好、dispatch 到主线程更新并广播。
    var currentSyncState: BearySyncState = .usingLocal
    /// 数据状态页：失败腿标题（主线程读，与 currentSyncState 同批更新；
    /// 空即各腿都未失败——失败原因只记到腿一级，不编造更细原因）。
    var currentFailedLegTitles: [String] = []
    /// 各账号最近一次发布的组合态快照（主线程读写，publish 时在
    /// currentUser 守卫之前更新）：局域网页按 effectiveAccountId 直读，
    /// 游客 -1 与登录账号互不串扰，广播错过时进页也能读到终态。
    /// 只存状态与失败腿标题，不存内容；切号不清（按账号键隔离）。
    var publishedSyncStates: [Int: BearySyncState] = [:]
    var publishedFailedLegTitles: [Int: [String]] = [:]
    /// 本轮失败的大白话原因（主线程快照，按账号隔离；空即没失败）。
    /// 此前失败原因在 .failure 分支被直接丢弃，用户只看到「同步失败」，
    /// 不知道哪条路、为什么——本字段把路＋腿＋原因一起带出来。
    var publishedSyncFailureTexts: [Int: String] = [:]
    var currentSyncFailureText: String?
    /// 正在同步的腿标题（主线程快照）：同步页状态行据此写清在同步什么。
    var publishedSyncingLegTitles: [Int: [String]] = [:]
    /// 局域网页专用快照：只含走局域网路的腿。组合态不分路，
    /// iCloud 路的设置腿失败曾被局域网页误显为「设置未完成」
    /// （2026-12-20 Li 截图：上次局域网同步停在前一天、iPad 在线）。
    var publishedLANFailedLegTitles: [Int: [String]] = [:]
    var publishedLANSyncingLegTitles: [Int: [String]] = [:]
    /// 本轮开始时间（主线程快照）：同步页状态行显示已用秒数，
    /// 卡住时一眼能看出卡了多久。
    var publishedSyncStartedAt: [Int: Date] = [:]
    /// 队列侧失败原因（publish 时算进快照；重跑 kick 与成功时清）。
    var diaryFailureReasonText: String?
    var trashFailureReasonText: String?
    /// 队列侧本轮开始时间（publish 时推快照）。
    var syncRoundStartedAtByAccount: [Int: Date] = [:]
    /// 上一轮离开同步态的时刻：腿间短间隔（日记收尾、设置开跑）
    /// 再进同步态视为同一轮，秒表不从 0 重闪（2026-12-20 Li 反馈
    /// 已用 0/1 秒反复闪）。
    var syncRoundEndedAtByAccount: [Int: Date] = [:]
    /// 五条外腿的在途／失败登记（只在同步串行队列上读写）：各腿
    /// 开始／收尾时汇报，publishCombinedSyncState 据此算组合态。
    /// runId 防旧轮次迟到收尾清掉新轮次登记（看门狗放弃后尤甚）。
    var extraLegSyncing: [Int: Set<BearySyncLeg>] = [:]
    var extraLegFailed: [Int: Set<BearySyncLeg>] = [:]
    var extraLegRunIds: [String: Int] = [:]
    /// 各外腿本轮走的路（key 同 extraLegRunIds）：失败归因到路，
    /// 局域网页只认局域网路的失败，不替 iCloud 路背锅。
    var extraLegRoadKinds: [String: BearySyncTransportKind] = [:]
    var extraLegWatchdogs: [String: DispatchWorkItem] = [:]
    /// 本轮有日记／回收站腿真跑过的账号：上次同步时间与同步日志
    /// 只认这类轮次的收尾跳变，设置等单腿轮次不冒充整轮同步。
    var diaryTrashRoundAccounts: Set<Int> = []
    // Sync queue only. Registered legs retain their existing watchdog and run ID.
    var pendingLANTrash: [Int: () -> Void] = [:]
    var pendingLANExports: [Int: [(leg: BearySyncLeg, runId: Int, start: (Bool) -> Void)]] = [:]
    /// 手动同步（force）轮次的账号（只在同步串行队列上读写）：
    /// 手动轮次同步条照常显正在同步，不走 iCloud 无变化抑制。
    var manualSyncAccounts: Set<Int> = []
    /// 腿看门狗：单腿超过上限还没收尾即判失败落终态，不许无限
    /// 「正在同步」。WebDAV/Dropbox 整轮串行请求、CloudKit 引擎
    /// 等待都没有轮次级上限，一条半死不活的路能转几十分钟。
    static let legTimeoutSeconds: TimeInterval = 300
    var diaryWatchdogWorkItems: [Int: DispatchWorkItem] = [:]
    var trashWatchdogWorkItems: [Int: DispatchWorkItem] = [:]

    /// 各账号最近一轮 kick 定下的路（只在同步串行队列上写，锁保护读）：
    /// 组合态与上次同步时间据此判断回收站腿是否参与（iCloud 路不跑
    /// 回收站腿，P2）。未 kick 过的账号按 .local 算。
    let roadKindLock = NSLock()
    var roadKindByAccount: [Int: BearySyncTransportKind] = [:]
    /// 本轮 LAN 对端设备 id（kick 定路时捕获，只在同步串行队列上读写）：
    /// 轮次收尾时据此把上次局域网同步时间记到该对端名下；收尾时对端
    /// 可能已断开，届时现读 connectedPeerDeviceId 会读空、记不上。
    var lanPeerIdByAccount: [Int: String] = [:]

    /// 展示用有效账号：已登录取账号 id；已确认游客取本地桶 -1；
    /// 身份未确认（冷启动未回包／authUnknown 且无旧用户）回 nil，
    /// 不拿游客桶冒充当前身份。authUnknown 且有旧用户时 currentUser
    /// 保持旧值，与顶栏保持旧态同口径。
    var displayAccountId: Int? {
        if let accountId = SessionManager.shared.currentUser?.id { return accountId }
        guard SessionManager.shared.identityResolved else { return nil }
        return SessionManager.localAccountId
    }

    /// 展示用组合态：已登录走 currentSyncState（发布 guard 口径不变）；
    /// 已确认游客读 publishedSyncStates[-1]（游客轮次只发布到这里，
    /// 此前设置行恒显「使用本地内容」）；身份未确认回 .usingLocal。
    var displaySyncState: BearySyncState {
        // 开发者模式难触发预览：只改展示态，不写真实同步状态。
        if BearyDevPreviewState.syncFailedPreview { return .failed }
        if BearyDevPreviewState.staleSyncPreview { return .synced }
        guard let accountId = displayAccountId else { return .usingLocal }
        if accountId != SessionManager.localAccountId { return currentSyncState }
        return publishedSyncStates[accountId] ?? .usingLocal
    }

    /// 展示用失败腿标题，与 displaySyncState 同口径。
    var displayFailedLegTitles: [String] {
        if BearyDevPreviewState.syncFailedPreview {
            return [NSLocalizedString("search.result.diary", comment: ""),
                    NSLocalizedString("timeline.drawer.trash", comment: "")]
        }
        guard let accountId = displayAccountId else { return [] }
        if accountId != SessionManager.localAccountId { return currentFailedLegTitles }
        return publishedFailedLegTitles[accountId] ?? []
    }

    /// 展示用失败原因全文（路＋腿＋大白话原因），口径同 displaySyncState。
    var displaySyncFailureText: String? {
        guard let accountId = displayAccountId else { return nil }
        if accountId != SessionManager.localAccountId { return currentSyncFailureText }
        return publishedSyncFailureTexts[accountId]
    }

    /// 展示用正在同步的腿标题，口径同 displaySyncState。
    var displaySyncingLegTitles: [String] {
        guard let accountId = displayAccountId else { return [] }
        return publishedSyncingLegTitles[accountId] ?? []
    }

    /// 展示用本轮开始时间，口径同 displaySyncState。
    var displaySyncStartedAt: Date? {
        guard let accountId = displayAccountId else { return nil }
        return publishedSyncStartedAt[accountId]
    }

    /// 同步真实进度计数（Li 2026-12-21）：按账号隔离、锁保护，
    /// 任意线程可记（CloudKit delegate／发送队列／日记分页）；
    /// 变化时借组合态广播刷新同步条（观察方只重读展示快照）。
    /// 轮次离开同步态时由 publish 清掉，下一轮从零数。
    let syncWorkLock = NSLock()
    var syncWorkProgressByAccount: [Int: BearySyncWorkProgress] = [:]
    /// 进度广播合并（2026-12-23 性能）：noteSyncWork 每批记录都
    /// 往主线程发一广播，观察方（同步条刷新/文案 morph）逐批重排；
    /// 同步大批时主线程被进度刷新淹没。按账号合并到至多约 4 次/秒，
    /// 窗口内变化只排一次尾随广播，最后一批计数不丢（观察方读
    /// displaySyncWorkProgress 现值）。以下两表只在 syncWorkLock 内读写。
    var syncWorkLastPublishAtByAccount: [Int: TimeInterval] = [:]
    var syncWorkPublishScheduledAccounts: Set<Int> = []

    /// 展示用真实进度，口径同 displaySyncState。
    var displaySyncWorkProgress: BearySyncWorkProgress? {
        guard let accountId = displayAccountId else { return nil }
        return syncWorkLock.withLock { syncWorkProgressByAccount[accountId] }
    }

    func noteSyncWork(accountId: Int, _ update: (inout BearySyncWorkProgress) -> Void) {
        let changed = syncWorkLock.withLock { () -> Bool in
            var progress = syncWorkProgressByAccount[accountId] ?? BearySyncWorkProgress()
            let before = progress
            update(&progress)
            syncWorkProgressByAccount[accountId] = progress
            return progress != before
        }
        guard changed else { return }
        let now = Date().timeIntervalSince1970
        // 0=立刻发，1=排一次尾随，2=尾随已排、本次合并掉。
        let action: Int = syncWorkLock.withLock {
            let last = syncWorkLastPublishAtByAccount[accountId] ?? 0
            if now - last >= 0.25 {
                syncWorkLastPublishAtByAccount[accountId] = now
                return 0
            }
            if syncWorkPublishScheduledAccounts.contains(accountId) {
                return 2
            }
            syncWorkPublishScheduledAccounts.insert(accountId)
            return 1
        }
        if action == 0 {
            Self.postSyncWorkProgress(accountId: accountId)
            return
        }
        // 窗口内已排尾随的重复变化不重复排；尾随到时清标记并
        // 记发布时刻，下一批重新计窗。
        guard action == 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let shouldPost: Bool = self.syncWorkLock.withLock {
                guard self.syncWorkPublishScheduledAccounts.remove(accountId) != nil
                else { return false }
                self.syncWorkLastPublishAtByAccount[accountId] =
                    Date().timeIntervalSince1970
                return true
            }
            if shouldPost {
                Self.postSyncWorkProgress(accountId: accountId)
            }
        }
    }

    private static func postSyncWorkProgress(accountId: Int) {
        DispatchQueue.main.async {
            BearyBroadcast.post(
                name: .bearySyncStateDidPublish, object: nil,
                userInfo: ["accountId": accountId,
                           "state": BearySyncState.syncing.rawValue,
                           "failedLegTitles": [String]()])
        }
    }

    func clearSyncWorkProgress(accountId: Int) {
        syncWorkLock.withLock { syncWorkProgressByAccount[accountId] = nil }
    }

    /// 当前展示账号最近一轮的路（设置页状态行读；身份未确认时 .local）。
    var currentRoadKind: BearySyncTransportKind {
        guard let accountId = displayAccountId else { return .local }
        return roadKind(for: accountId)
    }

    // MARK: LAN routing (piece 2)

    /// Test seam: when set, the next kick uses this transport for both legs
    /// instead of resolving a road (loopback tests inject the harness
    /// client here). Production never sets it. Tests clear it in tearDown.
    // Queue-confined observation only. Real timers always run.
    var testWatchdogScheduled: ((String, TimeInterval) -> Void)?
    #if DEBUG
    // Hostless tests supply both roads, never a preselected winner.
    struct TestRoads {
        let cloud: BearySyncTransport
        let lan: BearySyncTransport
        let pairing: BearyLANPairingManager
        let peer: String
        let resolved: () -> Void
    }
    var testRoads: TestRoads?
    #endif
    var testTransportOverride: BearySyncTransport?

    /// The background task attached to a user-tapped manual LAN sync
    /// (syncNow). Completed when the combined sync state leaves .syncing;
    /// nil once completed, or when the round was a plain cloud kick.
    /// Only set on the sync queue. Stored as the base BGTask type:
    /// BGContinuedProcessingTask needs iOS 26 (deployment target is 16),
    /// so continued-specific API is only touched behind #available.
    var manualBackgroundTask: BGTask?
    /// 日记写盘代际：每次日记落盘写（发布/编辑 upsert、删帖、日加载写透）
    /// 都在同步串行队列上 +1；全量同步开始时记下基线，提交前比对——
    /// 拉取开始后发生过写盘即旧快照已过期，跳过本次提交保旧盘，下次 kick 重跑。
    var diaryWriteSequence = 0
    var diarySyncStartSequence: [Int: Int] = [:]
    /// 退出清理代次（本支新增）：purge 某账号快照时该账号代次 +1；写盘
    /// 投递时捕获、执行时复核——退出前已入队、退出后才执行的写盘一律
    /// 丢弃，不重建已清缓存。按账号分桶：定向清 A 不影响 B 的在途写盘。
    /// 只在内存里记（重启后队列本就为空，无需落盘）。
    let purgeGenerationLock = NSLock()
    var purgeGenerationByAccount: [Int: Int] = [:]
    /// 本地桶并入代次（片5）：每次 mergeLocalBucketThenKick 与
    /// noteLoggedOut 立刻 +1（锁保护、任意线程），在途并入凭
    /// shouldContinue 复核——切号／退出后旧并入中止，不串桶。
    let localBucketMergeGenerationLock = NSLock()
    var localBucketMergeGeneration = 0
    /// 发布后补拉待办（第三批体验检查第 1 项）：各账号在途请求的唯一标记
    /// （只在同步串行队列上读写）；重拉按入队快照逐条跑完一轮即停，
    /// 不无限循环、不重复触发。
    let refetchAttempts = RefetchAttempts()
    /// outbox 退避定时器（本地化批2支5）：按账号一支，到期在同步
    /// 队列上再 kick。只在同步串行队列上读写；登出全取消，成功
    /// 摘空脏表时取消该账号一支。进程被杀即丢——重启后首个 kick
    /// 读持久脏表重新判定退避并重设定时器，不靠内存恢复。
    var outboxRetryWorkItems: [Int: DispatchWorkItem] = [:]
    /// 待办日集合（主线程读）：当前账号下有补拉待办的北京日；时间线凭它
    /// 在当日面板表头标“同步中”。只在主线程更新，随待办变化广播
    /// bearyPendingRefetchDidChange。
    var pendingRefetchDayKeys: Set<String> = []
    var pendingRefetchAccountId: Int?
    /// 5-26 回收站腿提交守卫基线：kick 时记下 BearyTrashSyncStore 的写盘
    /// 代际（见桶的 noteTrashWrite），finishTrashRun 提交前比对。
    var trashSyncStartSequence: [Int: Int] = [:]
    // MARK: - 分批同步运行态（第四轮增量 01/11）

    /// 一次日记同步的在途运行态：只在同步串行队列上读写；分页回调与收尾
    /// 凭对象身份 + 任务身份（epoch + 代次）双重校验，旧任务回包一律丢弃。
    final class DiarySyncRun {
        let accountId: Int
        let identity: BearySyncTaskIdentity
        /// Road for this round, resolved once at kick (never switched
        /// mid-round). .cloud means the existing BearyAPI.shared calls
        /// (dormant, never resolved now); .lan / .iCloud mean `transport`
        /// below; .local runs no legs.
        let transportKind: BearySyncTransportKind
        /// Transport for this round (nil on the cloud / local roads).
        let transport: BearySyncTransport?
        var before: Int?
        var beforeId: String?
        var pageCount = 0
        var totalFetched = 0
        var seenDayKeys: Set<String> = []
        var entryIdsByDay: [String: Set<String>] = [:]
        /// 退出清理代次（kick 时捕获）：回调/收尾执行时复核——快照已在退出时
        /// 被清掉时，本轮回包不得再写盘重建，丢弃旧任务。
        var purgeGeneration = 0
        var committedLANRows = false

        init(accountId: Int, identity: BearySyncTaskIdentity, transportKind: BearySyncTransportKind, transport: BearySyncTransport?) {
            self.accountId = accountId
            self.identity = identity
            self.transportKind = transportKind
            self.transport = transport
        }

        /// 当前进度快照（供可恢复游标落盘）。
        func progressSnapshot(writeSequence: Int) -> DiarySyncProgress {
            DiarySyncProgress(
                epoch: identity.epoch,
                writeSequence: writeSequence,
                launchToken: BearySyncLaunchIdentity.token,
                before: before,
                beforeId: beforeId,
                pageCount: pageCount,
                totalFetched: totalFetched,
                seenDayKeys: Array(seenDayKeys),
                entryIdsByDay: entryIdsByDay.mapValues { Array($0) }
            )
        }
    }

    /// 一次回收站同步的在途运行态（同日记腿）。
    final class TrashSyncRun {
        let accountId: Int
        let identity: BearySyncTaskIdentity
        /// Road for this round (same as DiarySyncRun: resolved once at kick).
        let transportKind: BearySyncTransportKind
        /// Transport for this round (nil on the cloud / local roads).
        let transport: BearySyncTransport?
        var before: String?
        var beforeId: String?
        var pageCount = 0
        var totalFetched = 0
        var seenIds: Set<String> = []
        /// 退出清理代次（kick 时捕获，同日记腿）。
        var purgeGeneration = 0
        var committedLANRows = false

        init(accountId: Int, identity: BearySyncTaskIdentity, transportKind: BearySyncTransportKind, transport: BearySyncTransport?) {
            self.accountId = accountId
            self.identity = identity
            self.transportKind = transportKind
            self.transport = transport
        }

        func progressSnapshot(writeSequence: Int) -> TrashSyncProgress {
            TrashSyncProgress(
                epoch: identity.epoch,
                writeSequence: writeSequence,
                launchToken: BearySyncLaunchIdentity.token,
                before: before,
                beforeId: beforeId,
                pageCount: pageCount,
                totalFetched: totalFetched,
                seenIds: Array(seenIds)
            )
        }
    }

    /// 第四轮增量 11：各腿当前任务身份（kick 时捕获 epoch + 代次）与代次计数。
    /// 分页回调凭 diaryRuns / trashRuns 的对象身份 + 本表身份双重校验。
    var diarySyncGeneration = 0
    var trashSyncGeneration = 0
    var bookmarkSyncGeneration = 0
    var profileAssetsSyncGeneration = 0
    var attachmentSyncGeneration = 0
    var diarySyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    var trashSyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    var bookmarkSyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    var profileAssetsSyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    var attachmentSyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    var diaryRuns: [Int: DiarySyncRun] = [:]
    var trashRuns: [Int: TrashSyncRun] = [:]

    init() {}

    // Only the sync queue changes the binding. UIKit and the end closure
    // stay on main. Object identity survives reuse of a system task ID.
    var manualFallback: ManualFallback?

    final class ManualFallback {
        let accountId: Int
        let epoch: Int
        let purge: Int
        private var end: (() -> Void)?
        private var finished = false
        var expiredOnSyncQueue = false // Access only on the sync queue.

        init(accountId: Int, epoch: Int, purge: Int) {
            self.accountId = accountId
            self.epoch = epoch
            self.purge = purge
        }

        func install(_ release: () -> (() -> Void)?) -> Bool {
            dispatchPrecondition(condition: .onQueue(.main))
            guard let action = release() else { return false }
            if finished { action(); return false }
            end = action
            return true
        }

        func finish() {
            dispatchPrecondition(condition: .onQueue(.main))
            guard !finished else { return }
            finished = true
            let action = end
            end = nil
            action?()
        }
    }

    /// Last combined state as computed on the sync queue (publishCombinedSyncState).
    /// Lets the BG launch handler report the true outcome when it fires
    /// after the round already finished (currentSyncState lives on main and
    /// is not safe to read from the sync queue).
    var lastCombinedSyncState: BearySyncState = .usingLocal
}
