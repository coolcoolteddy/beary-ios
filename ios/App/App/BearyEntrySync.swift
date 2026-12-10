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
//     插回后触发 BearyLANReconciler（原 client_req 重发云端，
//     拿到云端 id 后把本地 id 从 lan- 改写成云端 id）；
//   - 冲突仍走现有 newest wins + 败者进快照，LAN 从不在设备时钟上仲裁，
//     云端时间戳是最终裁决。

/// 第四轮审计 15：只读同步状态模型——设置页据此展示四态，不弹打扰性提示。
/// 状态由日记腿与回收站腿共同决定（取较差者）：任一腿在途即正在同步，
/// 任一腿失败即同步失败，两腿都已提交成功才算已同步。
enum BearySyncState {
    /// 使用本地内容：本启动尚未同步成功过（首启、未登录、或同步从未跑完）。
    case usingLocal
    /// 正在同步：任一腿在途。
    case syncing
    /// 已同步：日记腿与回收站腿本启动都已提交成功。
    case synced
    /// 同步失败：任一腿失败（拉取失败、写盘失败、超限、游标缺失），下次触发重跑。
    case failed

    var displayText: String {
        switch self {
        case .usingLocal: return "使用本地内容"
        case .syncing: return "正在同步"
        case .synced: return "已同步"
        case .failed: return "同步失败"
        }
    }
}

extension Notification.Name {
    /// 第四轮审计 15：同步状态变迁广播（主线程发出；设置页据此刷新同步状态行）。
    static let bearySyncStateDidChange = Notification.Name("bearySyncStateDidChange")
    /// 发布后补拉待办变迁广播（主线程发出；时间线据此刷新当日面板）。
    /// userInfo: ["dayKey": String, "resolved": Bool]——resolved=true 指
    /// 该日待办已清干净（已落盘 / 已删 / 触顶摘除），时间线凭它决定是否
    /// 静默重拉该日；resolved=false 是该日新出现待办，只刷新表头“同步中”。
    static let bearyPendingRefetchDidChange = Notification.Name("bearyPendingRefetchDidChange")
    /// 发布后单篇补拉落盘广播（主线程发出；本地通知据此撤掉该日 21:00 提醒）。
    /// userInfo: ["accountId": Int, "dayKey": String]——dayKey 是本篇的本地日（与每晚提醒标识同口径）。
    static let bearyPublishedEntryDidLand = Notification.Name("bearyPublishedEntryDidLand")
}

/// 登录后全量同步编排：后台翻页拉取 + 整批提交，不碰任何 UI。
final class BearyEntrySync {
    static let shared = BearyEntrySync()

    private let queue = DispatchQueue(label: "com.beary.entry-sync", qos: .utility)
    private var syncingAccountId: Int?
    private var syncedAccountIdThisLaunch: Int?
    // 回收站腿（与日记腿同批触发、各自独立成败：日记已同步不影响回收站重试，反之亦然）。
    private var trashSyncingAccountId: Int?
    private var trashSyncedAccountIdThisLaunch: Int?
    /// 第四轮审计 15：各腿失败账号（拉取失败、写盘失败、超限、游标缺失时记；
    /// 重跑 kick 与提交成功时清）。只读状态模型据此算失败态。
    private var diaryFailedAccountId: Int?
    private var trashFailedAccountId: Int?
    /// 第四轮审计 15：只读同步状态快照（主线程读）——设置页据此展示四态。
    /// 各腿状态变迁时由同步串行队列算好、dispatch 到主线程更新并广播。
    private(set) var currentSyncState: BearySyncState = .usingLocal
    /// 数据状态页：失败腿标题（主线程读，与 currentSyncState 同批更新；
    /// 取值“日记”/“回收站”，空即两腿都未失败——失败原因只记到腿一级，
    /// 更细的原因（拉取/写盘/超限/游标）现行同步代码不存，不编造）。
    private(set) var currentFailedLegTitles: [String] = []

    /// 各账号最近一轮 kick 定下的路（只在同步串行队列上写，锁保护读）：
    /// 组合态与上次同步时间据此判断回收站腿是否参与（iCloud 路不跑
    /// 回收站腿，P2）。未 kick 过的账号按 .local 算。
    private let roadKindLock = NSLock()
    private var roadKindByAccount: [Int: BearySyncTransportKind] = [:]

    /// 当前账号最近一轮的路（设置页状态行读；未登录时 .local）。
    var currentRoadKind: BearySyncTransportKind {
        guard let accountId = SessionManager.shared.currentUser?.id else { return .local }
        return roadKind(for: accountId)
    }

    private func roadKind(for accountId: Int) -> BearySyncTransportKind {
        roadKindLock.lock()
        defer { roadKindLock.unlock() }
        return roadKindByAccount[accountId] ?? .local
    }

    // MARK: LAN routing (piece 2)

    /// Test seam: when set, the next kick uses this transport for both legs
    /// instead of resolving a road (loopback tests inject the harness
    /// client here). Production never sets it. Tests clear it in tearDown.
    var testTransportOverride: BearySyncTransport?

    /// The background task attached to a user-tapped manual LAN sync
    /// (syncNow). Completed when the combined sync state leaves .syncing;
    /// nil once completed, or when the round was a plain cloud kick.
    /// Only set on the sync queue. Stored as the base BGTask type:
    /// BGContinuedProcessingTask needs iOS 26 (deployment target is 16),
    /// so continued-specific API is only touched behind #available.
    private var manualBackgroundTask: BGTask?

    /// 数据状态页：两腿最近一次都 complete 的时间——各腿状态文件
    /// （BearySyncStateStore，complete/partial）里的 updatedAt，取较晚者；
    /// 任一腿缺失或为 partial 时，没有确认过的整合同步时间，返回 nil。
    /// iCloud 路只认日记腿（回收站不同步，P2），日记 complete 即回时间。
    /// 只读磁盘状态文件，不碰内存同步态。同步读盘：只在后台队列或测试里调；
    /// 主线程调用方走下面的异步版。
    func lastCombinedSyncDate() -> Date? {
        guard let accountId = SessionManager.shared.currentUser?.id else { return nil }
        guard let diary = BearySyncStateStore.load(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId)),
              diary.status == "complete" else { return nil }
        if roadKind(for: accountId) == .iCloud {
            return Date(timeIntervalSince1970: diary.updatedAt)
        }
        guard let trash = BearySyncStateStore.load(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId)),
              trash.status == "complete" else { return nil }
        return Date(timeIntervalSince1970: max(diary.updatedAt, trash.updatedAt))
    }

    /// 异步版 lastCombinedSyncDate：两腿状态文件都在后台读，结果回主线程；
    /// 任一腿缺失／partial／读失败即回 nil（与同步版同口径；iCloud 路
    /// 只读日记腿）。
    /// 第三轮 B 项：数据状态页原来在主线程同步读两腿状态文件，改走本函数。
    func lastCombinedSyncDate(completion: @escaping (Date?) -> Void) {
        guard let accountId = SessionManager.shared.currentUser?.id else {
            DispatchQueue.main.async { completion(nil) }
            return
        }
        let iCloudOnly = roadKind(for: accountId) == .iCloud
        let group = DispatchGroup()
        var diaryDate: TimeInterval?
        var trashDate: TimeInterval?
        group.enter()
        BearySyncStateStore.loadAsync(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId)) { record in
            if let record = record, record.status == "complete" {
                diaryDate = record.updatedAt
            }
            group.leave()
        }
        if !iCloudOnly {
            group.enter()
            BearySyncStateStore.loadAsync(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId)) { record in
                if let record = record, record.status == "complete" {
                    trashDate = record.updatedAt
                }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            guard let diary = diaryDate else {
                completion(nil)
                return
            }
            if iCloudOnly {
                completion(Date(timeIntervalSince1970: diary))
                return
            }
            guard let trash = trashDate else {
                completion(nil)
                return
            }
            completion(Date(timeIntervalSince1970: max(diary, trash)))
        }
    }
    /// 日记写盘代际：每次日记落盘写（发布/编辑 upsert、删帖、日加载写透）
    /// 都在同步串行队列上 +1；全量同步开始时记下基线，提交前比对——
    /// 拉取开始后发生过写盘即旧快照已过期，跳过本次提交保旧盘，下次 kick 重跑。
    private var diaryWriteSequence = 0
    private var diarySyncStartSequence: [Int: Int] = [:]
    /// 退出清理代次（本支新增）：purge 某账号快照时该账号代次 +1；写盘
    /// 投递时捕获、执行时复核——退出前已入队、退出后才执行的写盘一律
    /// 丢弃，不重建已清缓存。按账号分桶：定向清 A 不影响 B 的在途写盘。
    /// 只在内存里记（重启后队列本就为空，无需落盘）。
    private let purgeGenerationLock = NSLock()
    private var purgeGenerationByAccount: [Int: Int] = [:]
    /// 发布后补拉待办（第三批体验检查第 1 项）：在途重拉的账号集合
    /// （只在同步串行队列上读写）；重拉按入队快照逐条跑完一轮即停，
    /// 不无限循环、不重复触发。
    private var refetchDrainingAccountIds = Set<Int>()
    /// 待办日集合（主线程读）：当前账号下有补拉待办的北京日；时间线凭它
    /// 在当日面板表头标“同步中”。只在主线程更新，随待办变化广播
    /// bearyPendingRefetchDidChange。
    private(set) var pendingRefetchDayKeys: Set<String> = []
    private var pendingRefetchAccountId: Int?

    /// 该日是否有发布后补拉待办（落盘前不把这篇当作不存在）。
    /// 账号绑定：切号后旧账号的集合不再生效，新账号由 kick 时重推。
    func hasPendingRefetch(dayKey: String) -> Bool {
        guard pendingRefetchAccountId == SessionManager.shared.currentUser?.id else { return false }
        return pendingRefetchDayKeys.contains(dayKey)
    }

    /// 退出/401 清理某账号快照时调：先令该账号排队写盘失效，再删文件
    /// （调用方 SessionManager.purgeLocalSnapshots，须在删文件前调）。
    func bumpPurgeGeneration(forAccountId accountId: Int) {
        purgeGenerationLock.lock()
        purgeGenerationByAccount[accountId, default: 0] += 1
        purgeGenerationLock.unlock()
    }

    /// 当前清理代次（投递/回调守卫读；任意线程可调，锁保护）。
    func purgeGeneration(forAccountId accountId: Int) -> Int {
        purgeGenerationLock.lock()
        defer { purgeGenerationLock.unlock() }
        return purgeGenerationByAccount[accountId, default: 0]
    }
    /// 5-26 回收站腿提交守卫基线：kick 时记下 BearyTrashSyncStore 的写盘
    /// 代际（见桶的 noteTrashWrite），finishTrashRun 提交前比对。
    private var trashSyncStartSequence: [Int: Int] = [:]
    // MARK: - 分批同步运行态（第四轮增量 01/11）

    /// 一次日记同步的在途运行态：只在同步串行队列上读写；分页回调与收尾
    /// 凭对象身份 + 任务身份（epoch + 代次）双重校验，旧任务回包一律丢弃。
    private final class DiarySyncRun {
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
    private final class TrashSyncRun {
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
    private var diarySyncGeneration = 0
    private var trashSyncGeneration = 0
    private var diarySyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    private var trashSyncIdentity: [Int: BearySyncTaskIdentity] = [:]
    private var diaryRuns: [Int: DiarySyncRun] = [:]
    private var trashRuns: [Int: TrashSyncRun] = [:]

    private init() {}

    /// 主线程落盘写统一投递口：JSON 编解码 + 写盘走同步串行队列，不卡主线程；
    /// 调用方内存态已同步更新，落盘随后跟进（下次静默刷新/重跑自对齐）。
    /// 退出清理代次：投递时捕获、执行时复核——退出前已入队、退出后才执行
    /// 的写盘一律丢弃，不重建已清缓存（见 bumpPurgeGeneration）。
    func runDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            work()
        }
    }

    /// 日记落盘写投递口：与 runDiskWrite 同款走同步队列，另记写盘代际，
    /// 供全量同步提交守卫判断快照是否过期。退出清理代次同款复核。
    func runDiaryDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            self.diaryWriteSequence += 1
            work()
        }
    }

    /// 回收站落盘写投递口：走同步队列，不卡主线程。代际不在此记——
    /// 各回收站写入口（prependDeleted／saveAll／removeItem）已在写锁内
    /// 记一次（见 noteTrashWrite），本入口再记会重复计数（回收站页
    /// 恢复写走 runDiskWrite 同款口径，见 BearyTrashViewController）。
    /// 首个调用方：时间线删帖进桶（26-25）。
    /// 退出清理代次同款复核。
    func runTrashDiskWrite(accountId: Int, _ work: @escaping () -> Void) {
        let generation = purgeGeneration(forAccountId: accountId)
        queue.async { [weak self] in
            guard let self = self, generation == self.purgeGeneration(forAccountId: accountId) else { return }
            work()
        }
    }

    /// 第四轮审计 15：按当前账号算组合状态并推到主线程快照＋广播。
    /// 在同步串行队列上调用；切号后到达的旧账号状态不覆盖新账号快照。
    private func publishCombinedSyncState(for accountId: Int) {
        let state: BearySyncState
        if syncingAccountId == accountId || trashSyncingAccountId == accountId {
            state = .syncing
        } else if diaryFailedAccountId == accountId || trashFailedAccountId == accountId {
            state = .failed
        } else if syncedAccountIdThisLaunch == accountId
                    && (roadKind(for: accountId) == .iCloud || trashSyncedAccountIdThisLaunch == accountId) {
            // iCloud 路的回收站腿不跑（P2）：已同步只认日记腿。
            state = .synced
        } else {
            state = .usingLocal
        }
        lastCombinedSyncState = state
        // LAN piece 2: a manual round finished — complete its background
        // task (success = synced). Only when the state leaves .syncing.
        if state != .syncing, let task = manualBackgroundTask {
            manualBackgroundTask = nil
            let success = state == .synced
            if #available(iOS 26.0, *), let continued = task as? BGContinuedProcessingTask {
                continued.progress.completedUnitCount = BearyLANBackgroundSync.progressTotalUnitCount
            }
            DispatchQueue.main.async { task.setTaskCompleted(success: success) }
        }
        // 失败腿在同步串行队列上算好、随状态一起推到主线程（主线程不直接读
        // 两腿失败账号，避免与队列写竞态）；状态不变只换腿时也要更新标题，
        // 故标题赋值放在状态去重守卫之前。
        let failedLegTitles: [String] = [
            diaryFailedAccountId == accountId ? "日记" : nil,
            trashFailedAccountId == accountId ? "回收站" : nil,
        ].compactMap { $0 }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            // LAN piece 2: manual sync fallback task — the round is over,
            // release the background time (before the account guard: the
            // task belongs to the finished round, not to the current user).
            if self.manualFallbackTaskId != .invalid {
                UIApplication.shared.endBackgroundTask(self.manualFallbackTaskId)
                self.manualFallbackTaskId = .invalid
            }
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            self.currentFailedLegTitles = failedLegTitles
            guard self.currentSyncState != state else { return }
            self.currentSyncState = state
            NotificationCenter.default.post(name: .bearySyncStateDidChange, object: nil)
        }
    }

    /// 游客局域网身份守卫：登录用户须 id 对得上；游客轮次（accountId == -1）
    /// 须当前仍是未登录态——登录后 -1 轮次即旧身份，不提交。
    private static func accountMatchesCurrentUser(_ accountId: Int) -> Bool {
        if accountId == BearyGuestLANIdentity.accountId {
            return SessionManager.shared.currentUser == nil
        }
        return SessionManager.shared.currentUser?.id == accountId
    }

    /// 5-27 重跑入口：前台恢复 / 时间线下拉刷新时调本方法即可补一次 kick。
    /// 内部去重已覆盖：已同步（synced 标志）→ 不跑；在途 → 不重复；
    /// 曾被写盘守卫挡下（未置 synced）→ 重跑。未登录时只走局域网（哨兵 -1），
    /// 没连上配对对端即不跑，不发云请求。
    /// 接线（须在主线程调；currentUser 读取口径与全站一致）：
    ///   SceneDelegate.sceneWillEnterForeground 内加一行：
    ///       BearyEntrySync.shared.kickForCurrentUser()
    ///   BearyTimelineViewController.pullToRefresh 内加一行：同上。
    /// 接线点在他人文件内，本支不改，待协调人转交 W10 / W2。
    func kickForCurrentUser() {
        // 游客也走局域网同步（Li 2026-12-08 定）：无账号用哨兵 -1；
        // 云路在 kickIfNeeded 里对游客直接拦掉，绝不发无会话的云请求。
        let uid = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        kickIfNeeded(userId: uid)
    }

    /// Manual "立即同步" (user-tapped, settings page): forces a fresh round
    /// even when this launch already synced. The tap itself is the first-
    /// sync confirmation for the connected peer, so the gate in resolveRoad
    /// does not block a manual sync. On the LAN road the round also runs
    /// under a BGContinuedProcessingTask probe (falls back to
    /// beginBackgroundTask when the system refuses the submission) so the
    /// transfer survives the user backgrounding the app mid-round. The round
    /// itself always starts immediately in the foreground — the task is only
    /// a keep-alive, never the trigger.
    /// Must be called on the main thread (currentUser read + background task).
    func syncNow() {
        // 游客手动同步也走哨兵 -1；没连上对端时 kickIfNeeded 内直接拦掉，不走云。
        let uid = SessionManager.shared.currentUser?.id ?? BearyGuestLANIdentity.accountId
        // Manual sync bypasses the first-sync gate: check availability on
        // the raw transport (override first in tests), confirm the peer,
        // then let the forced kick resolve the road (now confirmed).
        let lan: BearyLANSync?
        if let override = testTransportOverride as? BearyLANSync {
            lan = override
        } else {
            lan = BearySyncRouter.lanTransport(for: uid)
        }
        if let lan, lan.isAvailable, let peerId = lan.connectedPeerDeviceId {
            BearyLANPairingManager.shared.markFirstSyncConfirmed(peerDeviceId: peerId)
            let submitted = BearyLANBackgroundSync.runManualSync { [weak self] task in
                self?.attachManualBackgroundTask(task)
            }
            if !submitted {
                attachManualBackgroundTaskFallback()
            }
        }
        kickIfNeeded(userId: uid, force: true)
    }

    /// Attaches a continued task to the in-flight manual round (called from
    /// the BG launch handler, any thread). If no round is in flight (the
    /// round already finished before the handler fired), the task completes
    /// immediately with the last known outcome instead of lingering.
    /// Takes the base BGTask type (iOS 26 continued type is only touched
    /// behind #available, see BearyLANBackgroundSync).
    private func attachManualBackgroundTask(_ task: BGTask) {
        queue.async { [weak self] in
            guard let self = self else {
                task.setTaskCompleted(success: false)
                return
            }
            if self.syncingAccountId == nil && self.trashSyncingAccountId == nil {
                task.setTaskCompleted(success: self.lastCombinedSyncState == .synced)
                return
            }
            task.expirationHandler = { [weak self] in
                self?.queue.async { [weak self] in
                    guard let self = self else { return }
                    self.manualBackgroundTask = nil
                }
                task.setTaskCompleted(success: false)
            }
            self.manualBackgroundTask = task
        }
    }

    /// Fallback when the system refused the continued task: a plain
    /// beginBackgroundTask (~30s) keeps the round alive briefly. Main thread
    /// only (UIApplication). The id is released when the combined state is
    /// published (see publishCombinedSyncState) or on expiry.
    private func attachManualBackgroundTaskFallback() {
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = UIApplication.shared.beginBackgroundTask {
            UIApplication.shared.endBackgroundTask(taskId)
        }
        manualFallbackTaskId = taskId
    }

    /// The beginBackgroundTask id from the fallback path (.invalid = none).
    /// Main thread only.
    private var manualFallbackTaskId: UIBackgroundTaskIdentifier = .invalid

    /// Last combined state as computed on the sync queue (publishCombinedSyncState).
    /// Lets the BG launch handler report the true outcome when it fires
    /// after the round already finished (currentSyncState lives on main and
    /// is not safe to read from the sync queue).
    private var lastCombinedSyncState: BearySyncState = .usingLocal

    func kickIfNeeded(userId: Int, force: Bool = false) {
        queue.async { [weak self] in
            guard let self = self else { return }
            // LAN piece 2: the road is resolved ONCE per kick and both legs
            // keep it for the whole round (never switched mid-round).
            // `force` (manual sync) clears the synced-this-launch flags
            // first so the round re-runs even when this launch already
            // synced.
            if force {
                self.syncedAccountIdThisLaunch = nil
                self.trashSyncedAccountIdThisLaunch = nil
            }
            let road = self.resolveRoad(accountId: userId)
            // 记下本轮的路：组合态与上次同步时间据此判断回收站腿是否参与。
            self.roadKindLock.lock()
            self.roadKindByAccount[userId] = road.kind
            self.roadKindLock.unlock()
            // 游客只有局域网一路：没连上配对对端就不跑，绝不 fallback 到云
            // （无会话的云请求只会 401）。路在每轮开头定死，之后对端断开
            // 也只会让 LAN 拉取失败，不会中途切到云。
            if userId == BearyGuestLANIdentity.accountId && road.transport == nil { return }
            // 本地路不发任何服务端请求：两条腿都不跑；补拉待办照常排空
            // （本地数据已在盘上）、组合态照常更新（显“使用本地内容”）。
            // iCloud 路不跑回收站腿（P2）：旧回收站失败态不带进本轮，
            // 否则一次 LAN 回收站失败会让之后所有 iCloud 轮次都显失败。
            if road.kind == .iCloud {
                self.trashFailedAccountId = nil
            }
            // 日记腿（守卫口径与原来完全一致：同一启动同一账号只跑一次，在途不重复）。
            if road.kind != .local && self.syncingAccountId != userId && self.syncedAccountIdThisLaunch != userId {
                self.syncingAccountId = userId
                // 重跑清掉上次的失败态，状态行先显“正在同步”。
                self.diaryFailedAccountId = nil
                // 提交守卫基线：记下拉取开始时的写盘代际。
                self.diarySyncStartSequence[userId] = self.diaryWriteSequence
                // r17-C2：换盘中途崩溃的恢复（活盘缺失且 .bak 存在即搬回）。
                BearyEntrySyncStore.recoverIfNeeded(accountId: userId)
                // 第四轮增量 11：kick 时捕获各路自己的 epoch 与任务代次。
                // LAN 轮次捕获 lanEpoch、iCloud 轮次捕获 iCloudEpoch——
                // 云端 401 / 登出 / 切号不杀别路的轮次；Apple ID 变更时
                // iCloudEpoch 递增，旧 iCloud 回包丢弃。进度恢复只认同路
                // 的 epoch：换路后旧游标作废、从头重拉（合并是 additive，
                // 正确但多一轮）。
                self.diarySyncGeneration += 1
                let diaryEpoch = BearySyncRouter.epoch(for: road.kind)
                let diaryIdentity = BearySyncTaskIdentity(epoch: diaryEpoch, generation: self.diarySyncGeneration)
                self.diarySyncIdentity[userId] = diaryIdentity
                let diaryRun = DiarySyncRun(accountId: userId, identity: diaryIdentity, transportKind: road.kind, transport: road.transport)
                diaryRun.purgeGeneration = self.purgeGeneration(forAccountId: userId)
                // 第四轮增量 01：可恢复游标——同 epoch、其间无本地写盘且同启动
                // 才续跑，否则丢弃旧进度从头拉（快照已过期，续跑会丢新发布/
                // 复活已删帖）。审计新一轮 P1-1：epoch 与 writeSequence 都是
                // 内存计数，重启后归零重取，单凭它们会误认跨重启的旧进度，
                // 故再核 launchToken——跨启动一律作废、从第一页重核。
                if let progress = BearyEntrySyncStore.loadDiaryProgress(accountId: userId),
                   progress.epoch == diaryIdentity.epoch,
                   progress.writeSequence == self.diaryWriteSequence,
                   progress.launchToken == BearySyncLaunchIdentity.token {
                    diaryRun.before = progress.before
                    diaryRun.beforeId = progress.beforeId
                    diaryRun.pageCount = progress.pageCount
                    diaryRun.totalFetched = progress.totalFetched
                    diaryRun.seenDayKeys = Set(progress.seenDayKeys)
                    for (dayKey, ids) in progress.entryIdsByDay { diaryRun.entryIdsByDay[dayKey] = Set(ids) }
                } else {
                    BearyEntrySyncStore.clearDiaryProgress(accountId: userId)
                }
                self.diaryRuns[userId] = diaryRun
                self.fetchDiaryPage(run: diaryRun)
            }
            // 回收站腿：同批触发，失败不拖日记腿，下次 kick 独立重跑。
            // 本地路不跑；iCloud 路不跑（回收站同步是 P2，iCloud 的
            // fetchTrash 直接失败，跑了只会记失败态）。
            if road.kind != .local && road.kind != .iCloud && self.trashSyncingAccountId != userId && self.trashSyncedAccountIdThisLaunch != userId {
                self.trashSyncingAccountId = userId
                self.trashFailedAccountId = nil
                // 5-26 提交守卫基线：记下拉取开始时的回收站写盘代际。
                self.trashSyncStartSequence[userId] = BearyTrashSyncStore.currentWriteSequence()
                // 第四轮增量 11：同日记腿，捕获各路自己的 epoch 与任务代次。
                self.trashSyncGeneration += 1
                let trashEpoch = BearySyncRouter.epoch(for: road.kind)
                let trashIdentity = BearySyncTaskIdentity(epoch: trashEpoch, generation: self.trashSyncGeneration)
                self.trashSyncIdentity[userId] = trashIdentity
                let trashRun = TrashSyncRun(accountId: userId, identity: trashIdentity, transportKind: road.kind, transport: road.transport)
                trashRun.purgeGeneration = self.purgeGeneration(forAccountId: userId)
                if let progress = BearyTrashSyncStore.loadTrashProgress(accountId: userId),
                   progress.epoch == trashIdentity.epoch,
                   progress.writeSequence == BearyTrashSyncStore.currentWriteSequence(),
                   progress.launchToken == BearySyncLaunchIdentity.token {
                    trashRun.before = progress.before
                    trashRun.beforeId = progress.beforeId
                    trashRun.pageCount = progress.pageCount
                    trashRun.totalFetched = progress.totalFetched
                    trashRun.seenIds = Set(progress.seenIds)
                } else {
                    BearyTrashSyncStore.clearTrashProgress(accountId: userId)
                }
                self.trashRuns[userId] = trashRun
                self.fetchTrashPage(run: trashRun)
            }
            // 发布后补拉待办：与全量同步守卫无关——本启动已同步过也照样重拉
            // （回前台 / 下拉刷新都经 kickForCurrentUser 进这里）；先推主线
            // 程快照（跨启动残留的待办也要在当日面板标“同步中”），再重拉。
            self.publishPendingRefetch(accountId: userId)
            self.drainPendingRefetch(accountId: userId)
            self.publishCombinedSyncState(for: userId)
        }
    }

    func noteLoggedOut() {
        // LAN piece 2：登出即失效在途 LAN 轮次——必须在调用时立刻做，
        // 不能排进同步队列等排空：队列里若还积压着上一轮的活，bump 会
        // 滞后落到下一轮里（测试里 tearDown 的 logout bump 落到下个测试，
        // testUnpairBumpsLANEpoch 由此多 +2；生产里同理，登出后旧轮次
        // 回包可能在 bump 前到达并通过身份校验提交）。invalidateLANRuns
        // 自带锁，任意线程调用都安全；其余清态仍在队列上做。
        BearySyncRouter.invalidateLANRuns()
        queue.async { [weak self] in
            guard let self = self else { return }
            self.syncingAccountId = nil
            self.syncedAccountIdThisLaunch = nil
            self.trashSyncingAccountId = nil
            self.trashSyncedAccountIdThisLaunch = nil
            self.diaryFailedAccountId = nil
            self.trashFailedAccountId = nil
            self.diarySyncStartSequence.removeAll()
            self.trashSyncStartSequence.removeAll()
            // 第四轮增量 11：退出时令全部在途同步任务整体失效——已发请求的
            // 回包到达时凭任务身份校验丢弃，不提交、不记已同步。
            self.diaryRuns.removeAll()
            self.trashRuns.removeAll()
            self.diarySyncIdentity.removeAll()
            self.trashSyncIdentity.removeAll()
            // LAN piece 2：登出即停全部 LAN 连接（轮次失效已在调用时做过）。
            BearySyncRouter.stopAllLANTransports()
            // 发布后补拉待办：退出即停整轮重拉（在途回包由主线程账号守卫拦下）；
            // 待办文件随账号桶由 purgeAccount 清掉，主线程快照同步清空。
            self.refetchDrainingAccountIds.removeAll()
            DispatchQueue.main.async {
                self.currentFailedLegTitles = []
                self.pendingRefetchAccountId = nil
                self.pendingRefetchDayKeys = []
                guard self.currentSyncState != .usingLocal else { return }
                self.currentSyncState = .usingLocal
                NotificationCenter.default.post(name: .bearySyncStateDidChange, object: nil)
            }
        }
    }

    /// r17-C2 中断记 partial（已在同步队列上调用）：仍有可读旧数据时把状态记为
    /// partial（盘上是上一份完整版本，仍可读；无可读数据时不记状态，下次 kick 从头跑）。
    private func markDiaryPartial(accountId: Int) {
        guard let count = BearyEntrySyncStore.readableDataSummary(accountId: accountId) else { return }
        _ = BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: accountId), status: "partial", itemCount: count)
    }

    private func markTrashPartial(accountId: Int) {
        guard let count = BearyTrashSyncStore.readableDataSummary(accountId: accountId) else { return }
        _ = BearySyncStateStore.save(stateURL: BearyTrashSyncStore.stateFileURL(accountId: accountId), status: "partial", itemCount: count)
    }

    // MARK: - LAN routing helpers (piece 2)

    /// Resolves the road for one round (kick) or one single-entry fetch.
    /// Test override wins; otherwise BearySyncRouter.selectTransportKind
    /// 定路：iCloud（1.0 默认路）> LAN（须配对对端已连且首轮同步已确认）
    /// > 本地路。.cloud 永不返回（服务器同步已停）。
    private func resolveRoad(accountId: Int) -> (kind: BearySyncTransportKind, transport: BearySyncTransport?) {
        if let override = testTransportOverride {
            return (override.transportKind, override)
        }
        let iCloudTransport = BearySyncRouter.iCloudTransport(for: accountId)
        let iCloudAvailable = iCloudTransport?.isAvailable ?? false
        let lanTransport = BearySyncRouter.lanTransport(for: accountId)
        // LAN 路须同时满足“对端已连”与“首轮同步已确认”：两个条件合成
        // 一个 bool 传给 selectTransportKind 的两处入参（纯函数的两处
        // 入参在单测里是独立的，生产里 LAN 的两项须同时成立）。
        let lanReady: Bool = {
            guard let lan = lanTransport, lan.isAvailable,
                  let peerId = lan.connectedPeerDeviceId else { return false }
            return BearyLANPairingManager.shared.isFirstSyncConfirmed(peerDeviceId: peerId)
        }()
        let kind = BearySyncRouter.selectTransportKind(
            iCloudAvailable: iCloudAvailable,
            lanAvailable: lanReady,
            firstSyncConfirmed: lanReady)
        switch kind {
        case .iCloud: return (.iCloud, iCloudTransport)
        case .lan: return (.lan, lanTransport)
        default: return (.local, nil)
        }
    }

    /// Run-identity check for fetch/finish guards. Each road compares
    /// against its own epoch (LAN -> lanEpoch, iCloud -> iCloudEpoch,
    /// cloud -> authEpoch) — one road's logout must never kill another
    /// road's round.
    private func identityMatches(_ identity: BearySyncTaskIdentity, kind: BearySyncTransportKind) -> Bool {
        let expectedEpoch = BearySyncRouter.epoch(for: kind)
        return identity.epoch == expectedEpoch
    }

    /// One diary page on the run's road. A transport road calls the
    /// same-shaped transport method and rewrites already-reconciled lan ids
    /// before the caller merges (so a peer's stale lan copy merges onto the
    /// cloud id). No transport means the local road: fail closed, never
    /// fall back to BearyAPI (server sync is out; the local road sends no
    /// server request). Rounds on the local road never reach here (see
    /// kickIfNeeded) — this is the guard, not a path.
    private func fetchDiaryPageEntries(run: DiarySyncRun, completion: @escaping (Result<EntryList, APIError>) -> Void) {
        if let transport = run.transport {
            transport.fetchEntries(scope: .timeline, limit: BearySyncTransportDefaults.pageLimit, before: run.before, beforeId: run.beforeId) { result in
                completion(result.map { list in
                    var resolved = list
                    resolved.entries = BearyLANIdMap.resolvedEntries(list.entries ?? [], accountId: run.accountId)
                    return resolved
                })
            }
        } else {
            completion(.failure(.network(NSError(domain: "BearyEntrySync", code: 0,
                                                 userInfo: [NSLocalizedDescriptionKey: "no transport for local road"]))))
        }
    }

    /// One trash page on the run's road (same split as the diary page).
    private func fetchTrashPageEntries(run: TrashSyncRun, completion: @escaping (Result<TrashPage, APIError>) -> Void) {
        if let transport = run.transport {
            transport.fetchTrash(before: run.before, beforeId: run.beforeId) { result in
                completion(result.map { page in
                    var resolved = page
                    resolved.items = BearyLANIdMap.resolvedTrashItems(page.items, accountId: run.accountId)
                    return resolved
                })
            }
        } else {
            completion(.failure(.network(NSError(domain: "BearyEntrySync", code: 0,
                                                 userInfo: [NSLocalizedDescriptionKey: "no transport for local road"]))))
        }
    }

    /// Single-entry fetch on the current road (no run involved: the road is
    /// resolved per call). A lan id only exists on the peer, so it goes LAN
    /// whenever a transport exists for the account — even when the
    /// round-level gate would pick cloud (this is a single read of an entry
    /// the peer already holds, not a full sync). Other ids resolve the road
    /// normally; a LAN fetch failure falls through to the pending-refetch
    /// queue exactly like a cloud failure.
    /// 注意：下面 BearyAPI.shared 的回补是刻意保留的，不在本地路守卫之列——
    /// 它是发布后单篇补拉（upsertPublished）：云端路发布的篇靠它把 store
    /// 副本落盘；拦掉它，云端路发布的篇永不到本地 store（时间线仍能从服务
    /// 端直读，但离线 store 副本就丢了）。本地路守卫只管两条同步腿的页拉
    /// 取（见 fetchDiaryPageEntries／fetchTrashPageEntries），不管这条
    /// 发布补拉路。
    private func fetchEntryOnRoad(id: String, accountId: Int, completion: @escaping (Result<Entry, APIError>) -> Void) {
        if BearyLANIdMap.isLanId(id),
           let lan = testTransportOverride ?? BearySyncRouter.lanTransport(for: accountId),
           lan.isAvailable {
            lan.fetchEntry(id: id) { result in
                completion(result.map { BearyLANIdMap.resolvedEntry($0, accountId: accountId) })
            }
            return
        }
        let road = resolveRoad(accountId: accountId)
        if let transport = road.transport {
            transport.fetchEntry(id: id) { result in
                completion(result.map { BearyLANIdMap.resolvedEntry($0, accountId: accountId) })
            }
        } else {
            BearyAPI.shared.fetchEntry(id: id, completion: completion)
        }
    }

    /// Re-inserts LAN-only entries a cloud finish dropped from the day
    /// files. Skips any entry whose lan id already maps to a cloud id that
    /// the round fetched (stale lan copy — the cloud copy is the one to
    /// keep), and skips any entry whose cloud id is already on disk. The
    /// insert goes through saveDay, so the completion marker count moves
    /// with the day count and stays consistent.
    /// Only called on the sync queue, after the finish (success or fail).
    private func reinsertPreservedLanEntries(_ preserved: [Entry], accountId: Int, fetchedIds: Set<String>) {
        var byDay: [String: [Entry]] = [:]
        for entry in preserved {
            guard let id = entry.id, BearyLANIdMap.isLanId(id),
                  let createdAt = entry.createdAt,
                  let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: entry.tzName) else {
                continue
            }
            // A lan id that already reconciled to a cloud id the round
            // fetched is a stale copy: the cloud copy is the one to keep.
            if let cloudId = BearyLANIdMap.cloudId(forLanId: id, accountId: accountId),
               fetchedIds.contains(cloudId) {
                continue
            }
            byDay[dayKey, default: []].append(entry)
        }
        for (dayKey, entries) in byDay {
            guard var dayEntries = BearyEntrySyncStore.loadDay(accountId: accountId, dayKey: dayKey) else { continue }
            let existingIds = Set(dayEntries.compactMap { $0.id })
            for entry in entries where entry.id.map({ !existingIds.contains($0) }) == true {
                dayEntries.append(entry)
            }
            dayEntries.sort { (a, b) in
                if a.createdAt != b.createdAt { return (a.createdAt ?? 0) > (b.createdAt ?? 0) }
                return (a.id ?? "") > (b.id ?? "")
            }
            _ = BearyEntrySyncStore.saveDay(accountId: accountId, dayKey: dayKey, entries: dayEntries)
        }
    }

    /// Re-inserts LAN-only trash items a cloud finish dropped from the
    /// trash bucket (same rules as the diary leg: a stale lan copy whose
    /// cloud id was fetched is not revived).
    /// Only called on the sync queue, after the finish (success or fail).
    private func reinsertPreservedLanTrashItems(_ preserved: [TrashItem], accountId: Int, fetchedIds: Set<String>) {
        guard var items = BearyTrashSyncStore.loadAll(accountId: accountId) else { return }
        let existingIds = Set(items.map { $0.id })
        var changed = false
        for item in preserved {
            if let cloudId = BearyLANIdMap.cloudId(forLanId: item.id, accountId: accountId),
               fetchedIds.contains(cloudId) {
                continue
            }
            guard !existingIds.contains(item.id) else { continue }
            items.append(item)
            changed = true
        }
        if changed {
            _ = BearyTrashSyncStore.saveAll(accountId: accountId, items: items)
        }
    }

    /// 发布成功：onPublished 只给 entryId，单篇拉取后 upsert 落盘。
    /// 第三批体验检查第 1 项：拉取失败或落盘写失败不再静默丢弃——记入
    /// 持久化补拉待办，下次 kick / 回前台时重拉并落盘；落盘成功即摘待办。
    /// completion 在落盘完成后调（第 25 轮 54：调用方据此重算提醒，不再固定等 2 秒）；
    /// 拉取失败／账号已变时也调（落盘不会再发生）；写盘被新代际丢弃时不调，
    /// 该情形由切号／同步的重算兜底。
    func upsertPublished(entryId: String, accountId: Int, completion: (() -> Void)? = nil) {
        fetchEntryOnRoad(id: entryId, accountId: accountId) { result in
            // 回调线程不固定；账号守卫在主线程做（与全站 currentUser 读取口径一致），
            // 落盘写走同步队列（不卡主线程，同时记写盘代际供提交守卫判断）。
            DispatchQueue.main.async {
                guard SessionManager.shared.currentUser?.id == accountId else { completion?(); return }
                switch result {
                case .failure:
                    BearyEntrySync.shared.enqueuePendingRefetch(entryId: entryId, accountId: accountId)
                    completion?()
                case .success(let entry):
                    BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                        // r17-C2：落盘写返回结果，失败记日志并记待办（下次 kick 重拉）。
                        let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                        if ok {
                            BearyEntrySync.shared.dequeuePendingRefetch(entryId: entryId, accountId: accountId)
                            // 本地通知：单篇已落盘，广播本篇本地日——
                            // 发布成功时已撤过，但落盘完成前的重算若跑过可能暂补回，
                            // 本地通知收到广播再撤一次闭合竞态（用服务端条目的
                            // createdAt 定日，不用今天）。不直接调 BearyLocalNotifications：
                            // 该文件不在测试 target 清单里，直接引用会让 test 构建红，故走广播解耦。
                            if let createdAt = entry.createdAt,
                               let dayKey = BearyBeijingDay.dayKey(ofMs: createdAt, tzName: TimeZone.current.identifier) {
                                NotificationCenter.default.post(
                                    name: .bearyPublishedEntryDidLand,
                                    object: nil,
                                    userInfo: ["accountId": accountId, "dayKey": dayKey])
                            }
                        } else {
                            BearyLog.debug(tag: "BearyEntrySync", "upsertEntry failed account=%d entry=%@", accountId, entry.id ?? "-")
                            BearyEntrySync.shared.enqueuePendingRefetch(entryId: entryId, accountId: accountId)
                        }
                        DispatchQueue.main.async { completion?() }
                    }
                }
            }
        }
    }

    /// 补拉失败记待办：入队 + 推主线程快照（时间线标“同步中”）。
    /// 待办文件读写走同步串行队列（与落盘写同一队列，不另起锁）。
    func enqueuePendingRefetch(entryId: String, accountId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            // 待发布回取的当日桶 key：按查看设备时区（与时间线 device-today 一致）。
            let dayKey = BearyBeijingDay.dayKey(ofMs: Date.nowMs, tzName: TimeZone.current.identifier) ?? ""
            if BearyEntrySyncStore.addPendingPublishRefetch(accountId: accountId, entryId: entryId, dayKey: dayKey) {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch enqueued account=%d entry=%@", accountId, entryId)
            } else {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch enqueue failed account=%d entry=%@", accountId, entryId)
            }
            self.publishPendingRefetch(accountId: accountId)
        }
    }

    /// 补拉落盘成功摘待办：摘队 + 推主线程快照（时间线清“同步中”并重拉该日）。
    func dequeuePendingRefetch(entryId: String, accountId: Int) {
        queue.async { [weak self] in
            guard let self = self else { return }
            _ = BearyEntrySyncStore.removePendingPublishRefetch(accountId: accountId, entryId: entryId)
            self.publishPendingRefetch(accountId: accountId)
        }
    }

    /// 待办文件变了之后同步主线程快照（只在同步串行队列上调）：读盘取当日
    /// 集合，变了才更新并广播——只广播变了的日：新出现的日（resolved=false）
    /// 与刚清干净的日（resolved=true）；attempts 自增不广播，不扰动时间线。
    private func publishPendingRefetch(accountId: Int) {
        let items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        let dayKeys = Set(items.map { $0.dayKey })
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            let oldKeys = self.pendingRefetchAccountId == accountId ? self.pendingRefetchDayKeys : []
            self.pendingRefetchAccountId = accountId
            self.pendingRefetchDayKeys = dayKeys
            for dayKey in oldKeys.symmetricDifference(dayKeys) {
                let resolved = !dayKeys.contains(dayKey)
                NotificationCenter.default.post(name: .bearyPendingRefetchDidChange, object: nil, userInfo: ["dayKey": dayKey, "resolved": resolved])
            }
        }
    }

    /// 发布后补拉待办重拉（kick / 回前台触发点调；只在同步串行队列上调）：
    /// 按入队快照逐条单篇拉取，跑完一轮即停；在途不重复触发。
    private func drainPendingRefetch(accountId: Int) {
        guard !refetchDrainingAccountIds.contains(accountId) else { return }
        let items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        guard !items.isEmpty else { return }
        refetchDrainingAccountIds.insert(accountId)
        // 退出清理代次：快照取自 kick 时，写盘前按它复核——退出后才执行的
        // 写盘一律丢弃，不重建已清缓存（与 runDiaryDiskWrite 同款）。
        drainPendingRefetchItems(items, index: 0, accountId: accountId, purgeGeneration: purgeGeneration(forAccountId: accountId))
    }

    private func drainPendingRefetchItems(_ items: [BearyEntrySyncStore.PendingPublishRefetch], index: Int, accountId: Int, purgeGeneration: Int) {
        // 只在同步串行队列上调；跑完快照即清在途标志。
        guard index < items.count else {
            refetchDrainingAccountIds.remove(accountId)
            return
        }
        let item = items[index]
        fetchEntryOnRoad(id: item.entryId, accountId: accountId) { [weak self] result in
            guard let self = self else { return }
            // 账号守卫在主线程做（与 upsertPublished 同口径）；切号即停整轮。
            DispatchQueue.main.async {
                guard SessionManager.shared.currentUser?.id == accountId else {
                    self.queue.async { self.refetchDrainingAccountIds.remove(accountId) }
                    return
                }
                self.queue.async {
                    self.finishPendingRefetchItem(item, accountId: accountId, result: result, purgeGeneration: purgeGeneration)
                    self.drainPendingRefetchItems(items, index: index + 1, accountId: accountId, purgeGeneration: purgeGeneration)
                }
            }
        }
    }

    /// 单条重拉收尾（只在同步串行队列上调）：落盘成功或 404（服务端已删）
    /// 即摘待办；其他失败记一次 attempts，触顶即摘（不再无限重发）。
    /// 写盘前验退出清理代次并记写盘代际（与 runDiaryDiskWrite 同款，否
    /// 则全量同步提交守卫看不到这次写盘）。
    private func finishPendingRefetchItem(_ item: BearyEntrySyncStore.PendingPublishRefetch, accountId: Int, result: Result<Entry, APIError>, purgeGeneration: Int) {
        var items = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: accountId)
        // 该条可能已被 upsertPublished 成功分支摘掉——不在队里即跳过。
        guard let idx = items.firstIndex(where: { $0.entryId == item.entryId }) else { return }
        switch result {
        case .success(let entry):
            guard purgeGeneration == self.purgeGeneration(forAccountId: accountId) else { return }
            diaryWriteSequence += 1
            if BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) {
                items.remove(at: idx)
                _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
                publishPendingRefetch(accountId: accountId)
            } else {
                BearyLog.debug(tag: "BearyEntrySync", "pending refetch upsert failed account=%d entry=%@", accountId, item.entryId)
                bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
            }
        case .failure(let error):
            if case .notFound = error {
                // LAN piece 2：lan id 在云端 404 不代表已删——云端根本没有
                // 这个 id（只在 peer 上）；记一次 attempts 留待重拉，满了
                // 再摘（下次全量同步仍会从 peer 拉回）。
                if BearyLANIdMap.isLanId(item.entryId) {
                    bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
                } else {
                    items.remove(at: idx)
                    _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
                    publishPendingRefetch(accountId: accountId)
                }
            } else {
                bumpPendingRefetchAttempt(items: &items, index: idx, accountId: accountId)
            }
        }
    }

    /// 单条重拉失败记一次 attempts（只在同步串行队列上调）：触顶即摘待办，
    /// 不再无限重发（下次全量同步仍会拉回）；未触顶只存盘、不广播。
    private func bumpPendingRefetchAttempt(items: inout [BearyEntrySyncStore.PendingPublishRefetch], index: Int, accountId: Int) {
        items[index].attempts += 1
        if items[index].attempts >= BearyEntrySyncStore.publishRefetchMaxAttempts {
            BearyLog.debug(tag: "BearyEntrySync", "pending refetch attempts exhausted account=%d entry=%@", accountId, items[index].entryId)
            items.remove(at: index)
        }
        _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: accountId, items: items)
        publishPendingRefetch(accountId: accountId)
    }

    /// 编辑成功：onUpdated 直接给完整 Entry，upsert 落盘。
    func upsertEdited(entry: Entry, accountId: Int) {
        DispatchQueue.main.async {
            guard SessionManager.shared.currentUser?.id == accountId else { return }
            BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                let ok = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
                if !ok { BearyLog.debug(tag: "BearyEntrySync", "upsertEntry failed account=%d entry=%@", accountId, entry.id ?? "-") }
            }
        }
    }

    /// 第四轮增量 01：分批持久化翻页——每页拉完即按日并入落盘，不攒全量
    /// 进内存，不设页数/篇数上限；满页但游标未前进即中止，防服务端循环。
    private func fetchDiaryPage(run: DiarySyncRun) {
        fetchDiaryPageEntries(run: run) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                // 第四轮增量 11：回包先验任务身份——旧任务（退出/重登/切号/
                // 新一轮 kick 后到达）一律丢弃，不碰缓存、不记已同步。
                // LAN piece 2：身份校验按本轮的路走——LAN 轮次验 lanEpoch，
                // 云端轮次验 authEpoch（见 identityMatches）。
                // 丢弃时必须中止本轮：静默 return 会让在途标志永远不清、
                // 状态永远卡在同步中、下次 kick 也被在途守卫拦住（主线
                // testFullLANKick 超时即此症状）；abandon 对已被新一轮
                // 替换的任务是空操作，对仍在途的旧任务清标志并发状态。
                guard self.diaryRuns[run.accountId] === run,
                      self.diarySyncIdentity[run.accountId] == run.identity,
                      self.identityMatches(run.identity, kind: run.transportKind) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "diary page reply discarded, stale run identity, abandoning sync")
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // 退出清理代次：快照已在退出时被清掉——本轮回包不得再写盘
                // 重建，丢弃旧任务（不记失败态，下次 kick 重跑）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                switch result {
                case .failure:
                    // 静默中止：只记失败态供设置页展示，不弹提示，下次触发重跑；
                    // 已落盘的有效页保留，进度文件在，下次 kick 可续跑。
                    self.abandonDiaryRun(run, failed: true)
                case .success(let list):
                    // 第四轮增量 04：entries 缺字段绝不能等同于空列表——服务端
                    // 恒下发数组（worker listPayload），nil 说明回包形状异常，
                    // 中止本次同步并记失败态，不清缓存、不记已同步。
                    guard let page = list.entries else {
                        BearyLog.debug(tag: "BearyEntrySync", message: "diary page entries missing, aborting sync")
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    let grouped = BearyEntrySyncStore.groupByDay(page)
                    // 第四轮增量 04：有条目无法归日即终止本次同步——不做带删除
                    // 行为的收尾、不记已同步、记失败态；已落盘的页是有效服务端
                    // 数据的 additive 合并，保留。
                    if grouped.skippedCount > 0 {
                        BearyLog.debug(tag: "BearyEntrySync", "diary page has %d ungroupable entries, aborting sync", grouped.skippedCount)
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    // 写盘代际守卫：拉取开始后发生过本地写盘，旧快照已过期——
                    // 停止续拉、不做收尾、不记已同步（不记失败态，下次 kick 重跑）。
                    if let start = self.diarySyncStartSequence[run.accountId], start != self.diaryWriteSequence {
                        self.abandonDiaryRun(run, failed: false)
                        return
                    }
                    guard BearyEntrySyncStore.mergeDayPage(accountId: run.accountId, grouped: grouped.grouped) else {
                        self.abandonDiaryRun(run, failed: true)
                        return
                    }
                    run.pageCount += 1
                    run.totalFetched += page.count
                    for (dayKey, entries) in grouped.grouped {
                        run.seenDayKeys.insert(dayKey)
                        var ids = run.entryIdsByDay[dayKey] ?? Set<String>()
                        for entry in entries { if let id = entry.id { ids.insert(id) } }
                        run.entryIdsByDay[dayKey] = ids
                    }
                    if page.count < 50 {
                        self.finishDiaryRun(run)
                    } else if let last = page.last, let lastCreated = last.createdAt, let lastId = last.id {
                        // 无进展保护：满页但游标与本页入参相同，服务端在原地打转。
                        if run.before == lastCreated && run.beforeId == lastId {
                            BearyLog.debug(tag: "BearyEntrySync", message: "diary page cursor did not advance, aborting sync")
                            self.abandonDiaryRun(run, failed: true)
                            return
                        }
                        run.before = lastCreated
                        run.beforeId = lastId
                        if !BearyEntrySyncStore.saveDiaryProgress(accountId: run.accountId, progress: run.progressSnapshot(writeSequence: self.diaryWriteSequence)) {
                            BearyLog.debug(tag: "BearyEntrySync", message: "diary progress save failed, resume unavailable")
                        }
                        self.fetchDiaryPage(run: run)
                    } else {
                        // 满页却无游标（末条缺 createdAt/id）：无法续翻，中止记失败态。
                        BearyLog.debug(tag: "BearyEntrySync", message: "diary page has no cursor for next page, aborting sync")
                        self.abandonDiaryRun(run, failed: true)
                    }
                }
            }
        }
    }

    /// 收尾（第四轮增量 01）：把每见日重写为本次拉到的精确集合、清未见日文件、
    /// 再做完整性校验；任一步失败即不记已同步、记失败态。收尾前在主线程做
    /// 账号守卫、再验一次 epoch 与任务代次。
    private func finishDiaryRun(_ run: DiarySyncRun) {
        // 代际守卫（同 meSeq 口径）：登出/切号后到达的旧同步不提交。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard Self.accountMatchesCurrentUser(run.accountId) else {
                self.queue.async { self.abandonDiaryRun(run, failed: false) }
                return
            }
            // LAN piece 2：按本轮的路验 epoch（LAN 轮次验 lanEpoch）。
            guard self.identityMatches(run.identity, kind: run.transportKind) else {
                self.queue.async { self.abandonDiaryRun(run, failed: false) }
                return
            }
            self.queue.async {
                // 收尾前再验一次任务身份；不符即旧任务，须中止本轮而不
                // 是静默 return（同拉取回包守卫：否则在途标志不清、状
                // 态卡在同步中）。
                guard self.diaryRuns[run.accountId] === run,
                      self.diarySyncIdentity[run.accountId] == run.identity else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "diary finish discarded, stale run identity, abandoning sync")
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // 退出清理代次：收尾写盘前再验一次——主线程守卫在退出前跑过
                // 时，提交块仍可能排在清理之后，不得重建已清缓存。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                // LAN piece 2：云端／iCloud 收尾前捞出本地 lan 条目——finalize 与
                // cleanup 只认本轮拉到的集合，云端／iCloud 没给的 lan 条目会被删掉；
                // 校验通过后再插回（见本函数尾部的 reinsertPreservedLanEntries）。
                // LAN 收尾不用捞：LAN 拉回的集合本身就含 lan 条目。
                // iCloud 轮次的推阶段会把 lan 条目推上 zone，正常在拉回集合里，
                // 这里只是兜底（推阶段跳过的篇不被收尾误删）。
                let preservedLanEntries = run.transportKind != .lan
                    ? BearyLANIdMap.localLanEntries(accountId: run.accountId) : []
                // 提交守卫：拉取开始后发生过本地写盘（发布/编辑/删帖/日加载写透），
                // 旧快照已过期——跳过本次提交保旧盘（不丢新发布、不复活已删帖），
                // 不记已同步，下次 kick 重跑；无基线记录时不拦截（只走正常提交）。
                if let start = self.diarySyncStartSequence[run.accountId], start != self.diaryWriteSequence {
                    // r17-C2：写盘守卫挡下的提交同样是中断——旧盘仍是上一份完整版本，记 partial。
                    self.markDiaryPartial(accountId: run.accountId)
                    self.abandonDiaryRun(run, failed: false)
                    return
                }
                self.diarySyncStartSequence[run.accountId] = nil
                var ok = true
                for dayKey in run.seenDayKeys {
                    let ids = run.entryIdsByDay[dayKey] ?? Set<String>()
                    if !BearyEntrySyncStore.finalizeDay(accountId: run.accountId, dayKey: dayKey, entryIds: ids) {
                        ok = false
                        break
                    }
                }
                if ok {
                    ok = BearyEntrySyncStore.cleanupDaysNotIn(accountId: run.accountId, seenDayKeys: run.seenDayKeys)
                }
                if ok {
                    ok = self.verifyDiaryFinalState(run: run)
                }
                // C3：收尾校验通过即存档完整，写完整性标记（总数 = 本轮拉到的
                // 总篇数，verifyDiaryFinalState 已核对与落盘一致）；标记写入
                // 失败同样算收尾失败（磁盘满时标记落不了盘却记 complete，会让
                // 读档方拒绝使用归档、本次启动又跳过自动同步）；任一步失败即
                // 删标记，半截盘不认完整，下次读存档回落网络重拉。
                // r17-C2：收尾成败同时记状态文件——成功记 complete，失败记 partial。
                if ok {
                    ok = BearyEntrySyncStore.writeCompletion(accountId: run.accountId, entryCount: run.totalFetched)
                }
                if ok {
                    _ = BearySyncStateStore.save(stateURL: BearyEntrySyncStore.stateFileURL(accountId: run.accountId), status: "complete", itemCount: run.totalFetched)
                } else {
                    BearyEntrySyncStore.removeCompletion(accountId: run.accountId)
                    self.markDiaryPartial(accountId: run.accountId)
                }
                self.diaryRuns[run.accountId] = nil
                self.diarySyncIdentity[run.accountId] = nil
                BearyEntrySyncStore.clearDiaryProgress(accountId: run.accountId)
                if self.syncingAccountId == run.accountId { self.syncingAccountId = nil }
                if ok {
                    self.diaryFailedAccountId = nil
                    self.syncedAccountIdThisLaunch = run.accountId
                    // 发布后补拉待办：本轮全量同步已拉回的篇不再待补拉——
                    // 把已在拉到集合里的待办摘掉（“同步中”后缀随之清掉，
                    // 不等下次 kick 的重拉）；本轮没拉到的待办留待重拉。
                    let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                    if !fetchedIds.isEmpty {
                        var pending = BearyEntrySyncStore.loadPendingPublishRefetch(accountId: run.accountId)
                        let before = pending.count
                        pending.removeAll { fetchedIds.contains($0.entryId) }
                        if pending.count != before {
                            _ = BearyEntrySyncStore.savePendingPublishRefetch(accountId: run.accountId, items: pending)
                            self.publishPendingRefetch(accountId: run.accountId)
                        }
                    }
                } else {
                    self.diaryFailedAccountId = run.accountId
                }
                // LAN piece 2：收尾（无论成败）后把云端／iCloud 收尾前捞出的 lan 条目
                // 插回——finalize/cleanup 只认本轮拉到的集合，没给的 lan 条目会被
                // 删掉；插回时跳过已在拉到集合里的云端 id（陈旧 lan 副本不复活）。
                // 失败轮次也插回：lan 条目在收尾失败时同样不能丢，下次 kick 仍会重拉。
                if run.transportKind != .lan, !preservedLanEntries.isEmpty {
                    let fetchedIds = Set(run.entryIdsByDay.values.flatMap { $0 })
                    self.reinsertPreservedLanEntries(preservedLanEntries, accountId: run.accountId, fetchedIds: fetchedIds)
                }
                // LAN piece 2：云端轮次收尾成功——轮到 reconciler 把 lan 条目
                // 用原 client_req 重发云端、拿云端 id（见 BearyLANReconciler）。
                // iCloud 轮次不触发：reconciler 会把 lan 条目重发服务器，zone
                // 里旧的 lan-id 记录随即成孤儿、下一轮拉回后与云端 id 的副本
                // 重复（同一篇出现两次）。
                if ok && run.transportKind == .cloud {
                    BearySyncRouter.onCloudDiaryRoundFinished?(run.accountId)
                }
                self.publishCombinedSyncState(for: run.accountId)
            }
        }
    }

    /// 最终完整性校验：收尾后重读见日文件，条数与 id 集合须与本次拉到的完全一致。
    private func verifyDiaryFinalState(run: DiarySyncRun) -> Bool {
        var total = 0
        for dayKey in run.seenDayKeys {
            guard let entries = BearyEntrySyncStore.loadDay(accountId: run.accountId, dayKey: dayKey) else { return false }
            let ids = Set(entries.compactMap { $0.id })
            guard ids == (run.entryIdsByDay[dayKey] ?? Set<String>()) else { return false }
            total += entries.count
        }
        return total == run.totalFetched
    }

    /// 中止一次日记同步：清在途标志与运行态。failed=true 记失败态（设置页可见，
    /// 下次 kick 重跑，进度文件保留可续跑）；failed=false 是陈旧任务丢弃，
    /// 不记失败态。已落盘的页是有效服务端数据的 additive 合并，保留。
    /// 调用方须在同步串行队列上；非当前任务（已被新一轮替换）时不做任何事。
    private func abandonDiaryRun(_ run: DiarySyncRun, failed: Bool) {
        guard diaryRuns[run.accountId] === run else { return }
        diaryRuns[run.accountId] = nil
        diarySyncIdentity[run.accountId] = nil
        diarySyncStartSequence[run.accountId] = nil
        if syncingAccountId == run.accountId { syncingAccountId = nil }
        if failed {
            diaryFailedAccountId = run.accountId
            // r17-C2：分页/写盘中断记 partial（盘上是上一份完整版本，仍可读）。
            self.markDiaryPartial(accountId: run.accountId)
        }
        publishCombinedSyncState(for: run.accountId)
    }

    /// 回收站翻页链（第四轮增量 01：分批持久化——每页拉完即并入 trash.json，
    /// 不攒全量进内存，不设页数/篇数上限；与日记腿同款失败口径：任一页失败、
    /// 游标缺失即中止记失败态，已落盘的有效页保留，下次触发重跑）。
    /// R16-13：TrashPage 解码器已收紧——items / hasMore 缺失即抛解码失败，
    /// 经 request 走 .failure(.decoding) 到本函数的 .failure 分支静默中止
    /// 记失败态，不再把异常回包当成“回收站为空”覆写本地快照；服务端恒下发
    /// 两字段（worker GET /beary/api/trash），缺失只会是回包形状异常。
    private func fetchTrashPage(run: TrashSyncRun) {
        fetchTrashPageEntries(run: run) { [weak self] result in
            guard let self = self else { return }
            self.queue.async {
                // 第四轮增量 11：回包先验任务身份——旧任务回包一律丢弃。
                // LAN piece 2：按本轮的路验 epoch（见 identityMatches）。
                // 丢弃时必须中止本轮（同日记腿）：静默 return 会让回收站
                // 腿永远卡在同步中、状态永远到不了已同步。
                guard self.trashRuns[run.accountId] === run,
                      self.trashSyncIdentity[run.accountId] == run.identity,
                      self.identityMatches(run.identity, kind: run.transportKind) else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "trash page reply discarded, stale run identity, abandoning sync")
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // 退出清理代次：快照已在退出时被清掉——本轮回包不得再写盘
                // 重建，丢弃旧任务（不记失败态，下次 kick 重跑）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                switch result {
                case .failure:
                    // 静默中止：只记失败态供设置页展示，不弹提示，下次触发重跑。
                    self.abandonTrashRun(run, failed: true)
                case .success(let page):
                    // LAN piece 2：已调和过的 lan id 先改写成云端 id 再合并，
                    // 免得 peer 的陈旧 lan 副本与云端副本并存。
                    let items = BearyLANIdMap.resolvedTrashItems(page.items, accountId: run.accountId)
                    // 审计新一轮 #4：写盘代际守卫与读-改-写同锁——锁外的预检拦不住
                    // 检查与写盘之间的主线程删帖进桶（旧快照会覆盖刚进桶的条目），
                    // 故基线直接传进 store，锁内验代际：过期报 stale 按过期放弃，
                    // 写盘失败报 failed 记失败态。无基线记录时不拦截（只走正常提交）。
                    let mergeOutcome = BearyTrashSyncStore.mergeTrashPage(accountId: run.accountId, items: items, unchangedSince: self.trashSyncStartSequence[run.accountId])
                    if mergeOutcome == .stale {
                        self.abandonTrashRun(run, failed: false)
                        return
                    }
                    guard mergeOutcome == .done else {
                        self.abandonTrashRun(run, failed: true)
                        return
                    }
                    run.pageCount += 1
                    run.totalFetched += items.count
                    for item in items { run.seenIds.insert(item.id) }
                    if items.count < 50 {
                        self.finishTrashRun(run)
                    } else if let last = items.last, let lastDeletedAt = last.deletedAt {
                        // 无进展保护：满页但游标与本页入参相同，服务端在原地打转。
                        if run.before == "\(lastDeletedAt)" && run.beforeId == last.id {
                            BearyLog.debug(tag: "BearyEntrySync", message: "trash page cursor did not advance, aborting sync")
                            self.abandonTrashRun(run, failed: true)
                            return
                        }
                        run.before = "\(lastDeletedAt)"
                        run.beforeId = last.id
                        if !BearyTrashSyncStore.saveTrashProgress(accountId: run.accountId, progress: run.progressSnapshot(writeSequence: BearyTrashSyncStore.currentWriteSequence())) {
                            BearyLog.debug(tag: "BearyEntrySync", message: "trash progress save failed, resume unavailable")
                        }
                        self.fetchTrashPage(run: run)
                    } else {
                        // 满页却无游标（末条缺 deletedAt）：无法续翻，中止记失败态。
                        BearyLog.debug(tag: "BearyEntrySync", message: "trash page has no cursor for next page, aborting sync")
                        self.abandonTrashRun(run, failed: true)
                    }
                }
            }
        }
    }

    /// 收尾（第四轮增量 01）：把 trash.json 重写为本次拉到的精确集合、再做
    /// 完整性校验；任一步失败即不记已同步、记失败态。收尾前在主线程做账号
    /// 守卫、再验一次 epoch 与任务代次。
    private func finishTrashRun(_ run: TrashSyncRun) {
        // 代际守卫（同日记腿）：登出/切号后到达的旧同步不提交。
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            guard Self.accountMatchesCurrentUser(run.accountId) else {
                self.queue.async { self.abandonTrashRun(run, failed: false) }
                return
            }
            // LAN piece 2：按本轮的路验 epoch（LAN 轮次验 lanEpoch）。
            guard self.identityMatches(run.identity, kind: run.transportKind) else {
                self.queue.async { self.abandonTrashRun(run, failed: false) }
                return
            }
            self.queue.async {
                // 收尾前再验一次任务身份；不符即旧任务，须中止本轮而不
                // 是静默 return（同日记腿收尾守卫）。
                guard self.trashRuns[run.accountId] === run,
                      self.trashSyncIdentity[run.accountId] == run.identity else {
                    BearyLog.debug(tag: "BearyEntrySync", message: "trash finish discarded, stale run identity, abandoning sync")
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // 退出清理代次：收尾写盘前再验一次（同日记腿）。
                if self.purgeGeneration(forAccountId: run.accountId) != run.purgeGeneration {
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                // LAN piece 2：同日记腿——云端／iCloud 收尾前捞出本地 lan 回收站条目
                // （finalize 只认本轮拉到的集合，没给的 lan 条目会被删掉）。
                let preservedLanTrashItems = run.transportKind != .lan
                    ? (BearyTrashSyncStore.loadAll(accountId: run.accountId) ?? []).filter { BearyLANIdMap.isLanId($0.id) }
                    : []
                // 5-26 提交守卫（与日记腿同款）：拉取开始后发生过回收站写盘
                // （删帖进桶 prependDeleted、恢复/彻底删除、静默刷新对齐均经
                // saveAll 记代际），旧快照已过期——跳过本次提交保旧盘
                // （不抹掉同步途中删帖进桶的记录），不记已同步，下次 kick
                // 重跑；无基线记录时不拦截（只走正常提交）。
                // 审计新一轮 #4：代际检查须与收尾的读-改-写同锁——收尾是过滤型
                // 写盘，锁外预检拦不住的窗口会把同步途中删帖进桶的条目滤掉，
                // 故基线传进 store 锁内验（stale 按过期放弃，failed 记失败态）。
                let baseline = self.trashSyncStartSequence[run.accountId]
                self.trashSyncStartSequence[run.accountId] = nil
                let finalizeOutcome = BearyTrashSyncStore.finalizeTrash(accountId: run.accountId, seenIds: run.seenIds, unchangedSince: baseline)
                if finalizeOutcome == .stale {
                    // r17-C2：写盘守卫挡下的提交同样是中断——旧桶仍是上一份完整版本，记 partial。
                    self.markTrashPartial(accountId: run.accountId)
                    self.abandonTrashRun(run, failed: false)
                    return
                }
                var ok = (finalizeOutcome == .done)
                if ok {
                    ok = self.verifyTrashFinalState(run: run)
                }
                // r17-C2：收尾成败同时记状态文件——成功记 complete，失败记 partial。
                if ok {
                    _ = BearySyncStateStore.save(stateURL: BearyTrashSyncStore.stateFileURL(accountId: run.accountId), status: "complete", itemCount: run.totalFetched)
                } else {
                    self.markTrashPartial(accountId: run.accountId)
                }
                self.trashRuns[run.accountId] = nil
                self.trashSyncIdentity[run.accountId] = nil
                BearyTrashSyncStore.clearTrashProgress(accountId: run.accountId)
                if self.trashSyncingAccountId == run.accountId { self.trashSyncingAccountId = nil }
                if ok {
                    self.trashFailedAccountId = nil
                    self.trashSyncedAccountIdThisLaunch = run.accountId
                } else {
                    self.trashFailedAccountId = run.accountId
                }
                // LAN piece 2：同日记腿——收尾（无论成败）后把捞出的 lan
                // 回收站条目插回；已在拉到集合里的云端 id 对应的陈旧 lan
                // 副本不复活。
                if run.transportKind != .lan, !preservedLanTrashItems.isEmpty {
                    self.reinsertPreservedLanTrashItems(preservedLanTrashItems, accountId: run.accountId, fetchedIds: run.seenIds)
                }
                self.publishCombinedSyncState(for: run.accountId)
            }
        }
    }

    /// 最终完整性校验：收尾后重读 trash.json，条数与 id 集合须与本次拉到的完全一致。
    private func verifyTrashFinalState(run: TrashSyncRun) -> Bool {
        guard let items = BearyTrashSyncStore.loadAll(accountId: run.accountId) else { return false }
        let ids = Set(items.map { $0.id })
        return ids == run.seenIds && items.count == run.totalFetched
    }

    /// 中止一次回收站同步：清在途标志与运行态（口径同日记腿 abandonDiaryRun）。
    /// 调用方须在同步串行队列上；非当前任务时不做任何事。
    private func abandonTrashRun(_ run: TrashSyncRun, failed: Bool) {
        guard trashRuns[run.accountId] === run else { return }
        trashRuns[run.accountId] = nil
        trashSyncIdentity[run.accountId] = nil
        trashSyncStartSequence[run.accountId] = nil
        if trashSyncingAccountId == run.accountId { trashSyncingAccountId = nil }
        if failed {
            trashFailedAccountId = run.accountId
            // r17-C2：分页/写盘中断记 partial（桶里是上一份完整版本，仍可读）。
            self.markTrashPartial(accountId: run.accountId)
        }
        publishCombinedSyncState(for: run.accountId)
    }
}

/// C3 地图日记入口（r17）：地图页从全量日记派生地点组展示；账号、数据范围、
/// 排序与游标一致的请求共用在途结果，不重复发网络、不各持一份重复内存全文。
///
/// 措辞修正：两页现行都不写盘，只各持一份内存全文——本修法去掉的是重复
/// 网络请求与重复内存全文，不是“去掉重复写盘”。存档读的是既有按日落盘
/// （BearyEntrySyncStore），不新增写盘口。
///
/// 取数顺序（同一请求键内）：
///   1. 内存短缓存：60 秒内同一账号同一 scope 的完整网络结果，直接复用；
///   2. 按日存档：仅 timeline scope 时读盘；完整（完成标记＋篇数对上）
///      即直接回；半截盘先把可读日当部分结果画出来、后台再拉网络补全，
///      不整单丢弃；无标记／无可读日才回落网络；
///   3. 网络游标分页：limit 50、上限 10 页（与两页现行 cap 同值），在途的
///      同键请求挂到同一批回包上，不另发请求。
/// 截断语义统一（落地前置）：地图此前截断直接成表无标记。
/// 现统一由本加载器出 isCapped（第 10 页仍满 50 篇）与续拉游标
/// （resumeBefore/resumeBeforeId/resumePage），地图据此补截断标记并得续拉游标。
///
/// 校验与清理：每次交付前校验账号（当前登录 id == 发起时 id）与会话代次
/// （BearyAPI.authEpoch，退出/401 时递增）；任一不符即丢弃，不写回页面。
/// 内存短缓存与在途表只活内存，退出/401 时由 SessionManager 的
/// purgeLocalSnapshotsForCurrentAccount 调 invalidateAll() 清掉（盘上按日
/// 存档走既有的 BearyEntrySyncStore.purgeAccount）；切账号不走 purge，
/// 靠请求键里的 viewerId 与代次校验隔离，旧账号结果不会递给新账号。
/// 调用方须在主线程调 load/loadResuming/invalidateAll；回包一律回主线程。
final class BearySharedEntryLoader {
    static let shared = BearySharedEntryLoader()

    /// 一次全量取数的结果（完整或中断后的部分结果）。
    struct SharedEntryLoad {
        /// 全量日记（服务端序 created_at DESC, id DESC；部分结果时为已收页）。
        var entries: [Entry]
        /// 是否触顶：10 页拉满且第 10 页仍满 50 篇（仅展示最近拉取的 500 篇）。
        var isCapped: Bool
        /// 是否中断后的部分结果（失败发生在已收页之后，或翻页提前终止：
        /// 满页无可用游标、游标未推进——结果可能不完整，不当完整结果）。
        var isPartial: Bool
        /// 中断续拉游标（isPartial 时有效；触顶完整时亦带末页游标供按需续拉新一批）。
        var resumeBefore: Int?
        var resumeBeforeId: String?
        var resumePage: Int
        /// 来源：存档 / 网络 / 内存短缓存（仅用于区分，不作行为分支）。
        var source: Source
        enum Source { case archive, network, memory }
    }

    /// 请求键：数据范围（scope 文本 + 作者 id）+ 观看者账号。
    /// timeline 与 author(authorId) 是不同范围，不共用；同一作者、同一
    /// 观看者、同一排序与游标的请求才共用在途结果。
    struct RequestKey: Hashable {
        var scopeKey: String
        var viewerId: Int?
    }

    private struct Waiter {
        var epoch: Int
        var viewerId: Int?
        var completion: (SharedEntryLoad?) -> Void
    }

    private struct InFlight {
        var waiters: [Waiter]
        /// 本次加载的唯一标识：退出/401 清理只清表不取消网络任务，
        /// 旧回调回包时凭它校验——同键的新加载已占位时旧结果不得结算。
        var loadId: UUID
    }

    private struct MemoryEntry {
        var load: SharedEntryLoad
        var epoch: Int
        var viewerId: Int?
        var fetchedAt: Date
    }

    /// 分页常量：与两页现行 cap 同值（10 页 × 50 篇）。
    static let pageLimit = 50
    static let maxPages = 10
    /// 内存短缓存有效期：连续打开地图只同步一次；过期后重新取数，
    /// 不拿旧内存当长期真相（长期真相仍是存档与网络）。
    static let memoryTTL: TimeInterval = 60

    private let archiveQueue = DispatchQueue(label: "com.beary.shared-entry-archive", qos: .utility)
    private var memoryCache: [RequestKey: MemoryEntry] = [:]
    private var inFlight: [RequestKey: InFlight] = [:]

    private init() {}

    /// 请求键：scope 文本 + 作者 id（timeline 无作者 id）。
    static func key(for scope: BearyAPI.Scope, viewerId: Int?) -> RequestKey {
        let authorPart = scope.authorId.map { "\($0)" } ?? "-"
        return RequestKey(scopeKey: "\(scope.rawValue):\(authorPart)", viewerId: viewerId)
    }

    /// 全量取数：内存 → 存档（仅 timeline；完整直接回、半截先画再补）→ 网络（在途共用）。
    /// completion 在主线程调；半截盘时先调一次部分结果（isPartial），网络终态
    /// 再调一次，其余情形只调一次；nil 表示首页面失败（无任何数据可展示）。
    /// 调用方须容忍两次回包、以终态为准（两页的 applySharedLoad 均已按此
    /// 处理：部分结果先画、终态再替换）。
    func load(scope: BearyAPI.Scope, completion: @escaping (SharedEntryLoad?) -> Void) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.load(scope: scope, completion: completion) }
            return
        }
        let viewerId = SessionManager.shared.currentUser?.id
        let epoch = BearyAPI.shared.authEpoch
        let key = Self.key(for: scope, viewerId: viewerId)
        let waiter = Waiter(epoch: epoch, viewerId: viewerId, completion: completion)
        if let cached = memoryCache[key],
           cached.epoch == epoch,
           cached.viewerId == viewerId,
           Date().timeIntervalSince(cached.fetchedAt) < Self.memoryTTL {
            var hit = cached.load
            hit.source = .memory
            deliver(waiter: waiter, load: hit)
            return
        }
        if inFlight[key] != nil {
            inFlight[key]?.waiters.append(waiter)
            return
        }
        let loadId = UUID()
        inFlight[key] = InFlight(waiters: [waiter], loadId: loadId)
        // 存档路：仅本人 timeline scope 时读盘。完整存档直接回；半截盘
        // （完成标记＋篇数对不上）不再整单丢弃——先把可读日画出来，
        // 再走网络补全（缓存优先：先画缓存、后台再刷新）。无可读日才走网络。
        if case .timeline = scope, let uid = viewerId {
            archiveQueue.async { [weak self] in
                let complete = BearyEntrySyncStore.loadAllEntries(accountId: uid)
                let readable = complete ?? BearyEntrySyncStore.loadReadableEntries(accountId: uid)
                DispatchQueue.main.async { [weak self] in
                    guard let self = self else { return }
                    if let entries = complete {
                        let load = SharedEntryLoad(
                            entries: entries, isCapped: false, isPartial: false,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.finish(key: key, load: load, cache: false, loadId: loadId)
                    } else if let entries = readable {
                        // 半截盘先画：只结算给在途等待者，不清在途表、不进
                        // 内存短缓存，随后网络补全再结算一次终态。
                        let partial = SharedEntryLoad(
                            entries: entries, isCapped: false, isPartial: true,
                            resumeBefore: nil, resumeBeforeId: nil, resumePage: 1, source: .archive
                        )
                        self.deliverKeepingFlight(key: key, load: partial, loadId: loadId)
                        self.startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId)
                    } else {
                        self.startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId)
                    }
                }
            }
            return
        }
        startNetwork(key: key, scope: scope, fromPage: nil, existing: [], seenIds: [], loadId: loadId)
    }

    /// 中断续拉：从上轮成功页的游标继续翻页，existing 为已收页（调用方持有），
    /// 回包为合并后的全量（完整或再次中断的部分结果）。不参与在途共用
    /// （续拉是失败恢复路，极少并发），完整回包仍进内存短缓存。
    func loadResuming(
        scope: BearyAPI.Scope,
        resumeBefore: Int,
        resumeBeforeId: String,
        resumePage: Int,
        existing: [Entry],
        completion: @escaping (SharedEntryLoad?) -> Void
    ) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in
                self?.loadResuming(scope: scope, resumeBefore: resumeBefore, resumeBeforeId: resumeBeforeId, resumePage: resumePage, existing: existing, completion: completion)
            }
            return
        }
        let viewerId = SessionManager.shared.currentUser?.id
        let epoch = BearyAPI.shared.authEpoch
        let key = Self.key(for: scope, viewerId: viewerId)
        let waiter = Waiter(epoch: epoch, viewerId: viewerId, completion: completion)
        var seenIds = Set<String>()
        for entry in existing {
            if let id = entry.id, !id.isEmpty { seenIds.insert(id) }
        }
        let page = (before: resumeBefore, beforeId: resumeBeforeId, number: resumePage)
        fetchNetworkPage(key: key, scope: scope, page: page, collected: existing, seenIds: seenIds) { [weak self] load in
            guard let self = self else { return }
            if let load = load, !load.isPartial {
                self.memoryCache[key] = MemoryEntry(load: load, epoch: epoch, viewerId: viewerId, fetchedAt: Date())
            }
            self.deliver(waiter: waiter, load: load)
        }
    }

    /// 退出/401 清理：清内存短缓存与在途表；在途等待者按失败结算（nil），
    /// 页面走既有失败态，不悬在加载态。
    func invalidateAll() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.invalidateAll() }
            return
        }
        memoryCache.removeAll()
        let pending = inFlight
        inFlight.removeAll()
        for (_, flight) in pending {
            for waiter in flight.waiters {
                deliver(waiter: waiter, load: nil)
            }
        }
    }

    // MARK: - 内部分页（与两页现行分页同口径）

    private func startNetwork(key: RequestKey, scope: BearyAPI.Scope, fromPage: (before: Int, beforeId: String, number: Int)?, existing: [Entry], seenIds: Set<String>, loadId: UUID) {
        fetchNetworkPage(key: key, scope: scope, page: fromPage, collected: existing, seenIds: seenIds) { [weak self] load in
            guard let self = self else { return }
            if let load = load {
                self.finish(key: key, load: load, cache: !load.isPartial, loadId: loadId)
            } else {
                self.finish(key: key, load: nil, cache: false, loadId: loadId)
            }
        }
    }

    /// 递归翻页：page == nil 时从头拉；page 有值时从游标续拉。
    /// 末页不满 50 篇即收尾；满 50 篇且页数到 10 即截断（isCapped）；
    /// 任一页失败时，已收页作部分结果回（isPartial + 续拉游标），
    /// 首页面失败则整体失败（nil）。
    /// 满 50 篇却无可用游标（末条缺 createdAt/id）或新游标与本页游标
    /// 相同（未推进）时停翻，按中断的部分结果回（isPartial），不当完整结果。
    private func fetchNetworkPage(
        key: RequestKey,
        scope: BearyAPI.Scope,
        page: (before: Int, beforeId: String, number: Int)?,
        collected: [Entry],
        seenIds: Set<String>,
        completion: @escaping (SharedEntryLoad?) -> Void
    ) {
        let pageNumber = page?.number ?? 1
        BearyAPI.shared.fetchEntries(scope: scope, limit: Self.pageLimit, before: page?.before, beforeId: page?.beforeId) { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .failure:
                    if collected.isEmpty {
                        completion(nil)
                    } else {
                        completion(SharedEntryLoad(
                            entries: collected, isCapped: false, isPartial: true,
                            resumeBefore: page?.before, resumeBeforeId: page?.beforeId,
                            resumePage: pageNumber, source: .network
                        ))
                    }
                case .success(let list):
                    let pageEntries = list.entries ?? []
                    var nextCollected = collected
                    var nextSeenIds = seenIds
                    for entry in pageEntries {
                        if let id = entry.id, !id.isEmpty {
                            if nextSeenIds.contains(id) { continue }
                            nextSeenIds.insert(id)
                        }
                        nextCollected.append(entry)
                    }
                    let last = pageEntries.last
                    let isFullPage = pageEntries.count >= Self.pageLimit
                    // 满页但末条无可用游标（缺 createdAt 或 id 为空）：续翻无
                    // 入口，结果可能不完整，按中断的部分结果回，不当完整结果。
                    let hasCursor = last?.createdAt != nil && !(last?.id ?? "").isEmpty
                    if isFullPage, pageNumber < Self.maxPages, hasCursor,
                       let cursor = last?.createdAt, let lastId = last?.id {
                        // 推进校验：新游标与本页请求游标相同即服务端未推进
                        // （重复返回同一页），停翻并按部分结果回，避免翻到
                        // 10 页才停、空耗请求。
                        if page?.before == cursor && page?.beforeId == lastId {
                            BearyLog.debug(tag: "BearyEntrySync", message: "shared load cursor did not advance, stopping as partial")
                            completion(SharedEntryLoad(
                                entries: nextCollected, isCapped: false, isPartial: true,
                                resumeBefore: page?.before, resumeBeforeId: page?.beforeId,
                                resumePage: pageNumber, source: .network
                            ))
                            return
                        }
                        let nextPage = (before: cursor, beforeId: lastId, number: pageNumber + 1)
                        self.fetchNetworkPage(key: key, scope: scope, page: nextPage, collected: nextCollected, seenIds: nextSeenIds, completion: completion)
                        return
                    }
                    let capped = isFullPage && pageNumber >= Self.maxPages
                    let noCursorTruncated = isFullPage && pageNumber < Self.maxPages && !hasCursor
                    if noCursorTruncated {
                        BearyLog.debug(tag: "BearyEntrySync", message: "shared load full page has no cursor, stopping as partial")
                    }
                    // 触顶时亦带末页游标：地图“加载更多”从该游标续拉新一批
                    // （resumePage 从 1 重新计）；末页满页却无游标时不留入口。
                    completion(SharedEntryLoad(
                        entries: nextCollected, isCapped: capped, isPartial: noCursorTruncated,
                        resumeBefore: capped ? last?.createdAt : (noCursorTruncated ? page?.before : nil),
                        resumeBeforeId: capped ? last?.id : (noCursorTruncated ? page?.beforeId : nil),
                        resumePage: noCursorTruncated ? pageNumber : 1, source: .network
                    ))
                }
            }
        }
    }

    /// 半截盘先画：把一次中间结果发给当前在途等待者（逐个校验账号与
    /// 会话代次，同 deliver），但不清除在途表、不进内存短缓存——随后
    /// 的网络终态仍由 finish 结算给同一批等待者。加载标识对不上
    /// （在途表已被新加载或 invalidateAll 清掉）时直接丢弃。
    private func deliverKeepingFlight(key: RequestKey, load: SharedEntryLoad, loadId: UUID) {
        guard let flight = inFlight[key], flight.loadId == loadId else { return }
        for waiter in flight.waiters {
            deliver(waiter: waiter, load: load)
        }
    }

    /// 在途结算：发给全部等待者（逐个校验账号与会话代次），完整网络结果进内存短缓存。
    /// 先校验加载标识：旧加载的迟到回调（退出后重登同号、新请求已占同键）
    /// 不得结算新加载的等待者，也不得清掉新加载的在途表——直接丢弃。
    private func finish(key: RequestKey, load: SharedEntryLoad?, cache: Bool, loadId: UUID) {
        guard let flight = inFlight[key], flight.loadId == loadId else { return }
        inFlight[key] = nil
        if let load = load, cache, !load.isPartial, let first = flight.waiters.first {
            // 缓存记发起者的账号与代次（不用结算时现值：中途换号后结算的旧
            // 回包不得以新号名义入缓存）；下次命中时再由 load 的校验兜底。
            memoryCache[key] = MemoryEntry(load: load, epoch: first.epoch, viewerId: first.viewerId, fetchedAt: Date())
        }
        for waiter in flight.waiters {
            deliver(waiter: waiter, load: load)
        }
    }

    /// 交付守卫：账号或会话代次已变（退出/切号/401 后）的旧回包一律丢弃，
    /// 按失败结算（nil），不得写回新会话的页面。
    private func deliver(waiter: Waiter, load: SharedEntryLoad?) {
        guard waiter.epoch == BearyAPI.shared.authEpoch,
              SessionManager.shared.currentUser?.id == waiter.viewerId else {
            waiter.completion(nil)
            return
        }
        waiter.completion(load)
    }
}

// MARK: - 地图全量取数共用起步（十六遍第 7 条）

extension BearySharedEntryLoader {
    /// 地图 `fetchAllEntries` 的共用起步：代次＋游标复位＋共用加载＋代次守卫分发。
    /// 游标字段仍归各页持有——共享单例不能代持各页游标；
    /// 各页的成表消费（`applySharedLoad`）与加载态各留自己的。
    /// 语义与原代码逐行一致：`load` 的 completion 本已在主线程调（半截盘时两次），
    /// 原代码仍包一层 `DispatchQueue.main.async`，这里照旧保留。
    static func startFreshLoad(
        scope: BearyAPI.Scope,
        generation: inout Int,
        collected: inout [Entry],
        resumeBefore: inout Int?,
        resumeBeforeId: inout String?,
        resumePage: inout Int,
        interrupted: inout Bool,
        isCurrentGeneration: @escaping (Int) -> Bool,
        apply: @escaping (SharedEntryLoad?) -> Void
    ) {
        generation += 1
        collected = []
        resumeBefore = nil
        resumeBeforeId = nil
        resumePage = 1
        interrupted = false
        let capturedGeneration = generation
        shared.load(scope: scope) { load in
            DispatchQueue.main.async {
                guard isCurrentGeneration(capturedGeneration) else { return }
                apply(load)
            }
        }
    }
}
