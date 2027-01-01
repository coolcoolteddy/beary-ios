import UIKit
import ImageIO

// Widget and Share compile BearyPaths without the app broadcast layer.
extension BearyPaths {
    static func requestRestoreRetry() {
        DispatchQueue.main.async {
            if restoreAdmission.blocked { BearyBroadcast.post(name: retryRestore, object: nil) }
        }
    }
}

/// The existing durable unresolved-clear marker, shared by UI and store
/// admission. It is not an authorization to re-enumerate/delete local data.
enum BearyLocalClearDurableState {
    static let inflightKey = "beary_clear_local_data_inflight"
    static var hasUnresolved: Bool {
        UserDefaults.standard.bool(forKey: inflightKey)
    }
    // Local queued mutations need the lifetime of an actual clear request,
    // not the durable unresolved flag (a failed clear still permits new local
    // writing). This is runtime admission for the same clear authority; there
    // is no second durable marker or retrospective deletion permission.
    struct LocalMutationTicket: Equatable {
        fileprivate let generation: UInt64
    }
    private static let localMutationLock = NSCondition()
    private static var admittedLocalMutations = 0
    private static var localMutationGeneration: UInt64 = 0
    private static var localClearRunning = false

    static func captureLocalMutation() -> LocalMutationTicket? {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        guard !localClearRunning else { return nil }
        return LocalMutationTicket(generation: localMutationGeneration)
    }

    static func acceptsLocalMutation(_ ticket: LocalMutationTicket?) -> Bool {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        guard let ticket else { return false }
        return !localClearRunning && ticket.generation == localMutationGeneration
    }

    /// One lifecycle event for the same durable marker. The explicit clear
    /// entry posts it synchronously on main after marking, before its worker.
    static let didBeginNotification = Notification.Name("bearyLocalClearDidBegin")

    /// Claim a finite synchronous mutation under its original runtime ticket.
    /// A clear may retire new admission during work, but its background worker
    /// drains admitted work before touching the destination files. No authority
    /// lock is held during I/O or when calling an existing store.
    static func withLocalMutation<T>(_ ticket: LocalMutationTicket?, _ work: () -> T) -> T? {
        localMutationLock.lock()
        guard let ticket, !localClearRunning, ticket.generation == localMutationGeneration else {
            localMutationLock.unlock()
            return nil
        }
        admittedLocalMutations += 1
        localMutationLock.unlock()
        defer {
            localMutationLock.lock()
            admittedLocalMutations -= 1
            localMutationLock.broadcast()
            localMutationLock.unlock()
        }
        return work()
    }

    /// Only the clear worker waits; no UI/store lock held while waiting.
    static var explicitClearDrained: Bool {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        return localClearRunning && admittedLocalMutations == 0 && hasUnresolved
    }

    static func drainAdmittedLocalMutations() {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        while admittedLocalMutations > 0 { localMutationLock.wait() }
    }

    static func markUnresolved() {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        BearyPeoplePublicationFence.shared.retirePreparedRow()
        // The confirmed clear worker retires the exact DAV domain after draining.
        localMutationGeneration &+= 1
        localClearRunning = true
        UserDefaults.standard.set(true, forKey: inflightKey)
    }
    static func markCompleted() {
        defer { BearyPaths.requestRestoreRetry() }
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        UserDefaults.standard.removeObject(forKey: inflightKey)
        localClearRunning = false
    }
    static func markFailed() {
        localMutationLock.lock()
        defer { localMutationLock.unlock() }
        // Keep the durable marker for explicit retry, but allow new local
        // writes in the new runtime generation. Old tickets stay retired.
        localClearRunning = false
    }
}

// ===== 原生编辑器草稿 v3（多槽）=====
// 单桶（2026-12-15）：草稿文件与图片目录恒本地桶
//（beary_draft_v3_-1.json、beary_draft_images_-1/），不认账号；
// 未登录／身份未确认（accountId == nil）同归本地桶，照常读写。
// 旧全局文件（beary_draft_v3.json）与旧全局图片目录在 setAccount(_:) 时
// 一次性迁移到当前账号名下，迁移后旧全局文件即消失；已分桶后不再动旧路径。
// 退出只清内存态（本存储本身无内存态，调用方在内存的编辑中草稿由容器
// 刷新接管），文件归属其账号、退出不删。
// v3 = v2 字段（正文 + 心情 + 图片项数组（本地文件名 / 服务端 key / 上传状态
// / 实况视频 key / 待传实况视频本地 mov 文件名，见 B1）
// + clientReq（本篇草稿创建时生成一次，发布重试全程复用，拿到 entry id 才换）
// + updatedAt）+ weather + recipientId + quoteId
// + 引用展示快照（作者名 / 作者头像 / 日期 / 正文 / 图片 key / 是否公开 / 已删标记）
// + 写给展示快照（收信人展示名 / 头像路径；只为恢复 chip 显示，不作身份依据）。
// + 可见性分段 index（0 私密 / 1 公开；老草稿缺本键时按 0 私密解码）。
// + tzName（创建草稿时的设备时区 IANA 标识；老草稿缺本键时按 nil 解码，发布时取设备时区回落）。
// 排序：updatedAt 倒序（同秒按 draftId 升序兜底，保证顺序稳定）；草稿箱按此顺序列出全部。
// 迁移：v3 文件不存在时，首次读取把旧 v2 单槽文件 beary_draft_v2.json 迁入 v3
// （有实质内容才迁：正文非空，或心情、图片、引用、写给、天气任一非空；
// 空白旧槽只删文件不建篇）；v3 写盘成功后删除旧 v2 文件，写盘失败则保留旧文件
// 供下次启动重试。更早的 v1（UserDefaults beary_native_draft_v1）同口径迁入，
// 成功后删 v1 键。迁移逻辑只在本文件内，旧 v2 类型不向外暴露。
// 约束：部署目标 iOS 15.0、Swift 5.0——只用闭包回调，不用 async/await，不用 if-let 简写。

// MARK: - 草稿文件存储（原子写 + v2/v1 迁移）

enum BearyDraftStore {

    /// E1-4：草稿整库读写后台队列（串行）。草稿箱删除/撤销走 saveAsync/deleteAsync，
    /// 主线程只更新 UI；编辑器侧 save/delete 已改走本队列（ioQueue 串行，
    /// 收尾已对齐；旧“暂未改走本队列”备注作废）。
    static let ioQueue = DispatchQueue(label: "beary.draftStore.io", qos: .userInitiated)

    /// 整库事务锁：读路径也可能修复/迁移并写盘，必须与普通增删、导入、
    /// 同步合并和损坏库清除使用同一把锁。内部 save/load 可重入（读路径
    /// 迁移需调用 saveAll）；锁内不等待 ioQueue 或同步引擎队列。
    static let writeLock = NSRecursiveLock()

    /// B5：最近一次已确认的整库快照——按「账号 + 成功提交版本」共享。
    /// 草稿箱每次打开、编辑器写后回读确认都要整库解码；版本未变时直接复用
    /// 上次已确认的列表，跳过 JSON 解码。缓存只存解码前的原始草稿，
    /// 每次命中仍重跑 sortedNormalized（图片在盘与否重查），故图片被
    /// sweep/删图清掉后不会拿旧引用冒充在盘。首次打开缓存为空，仍读正式文件；
    /// 写盘失败不 bump 版本、不动缓存，lastLoadError 原样保留。
    /// cacheLock 只包版本计数与缓存本身的短临界区，不包任何磁盘 I/O，
    /// 固定锁序 writeLock → cacheLock，cacheLock 内不调用写路径。
    private static let cacheLock = NSLock()
    private static var committedVersion: UInt64 = 0
    // 清除限定的入场代次，独立于普通草稿写盘版本；与 cacheLock 同一短临界区。
    private static var checkpointClearAdmission: UInt64 = 0
    private static var cachedDraftsAccountId: Int?
    private static var cachedDraftsVersion: UInt64 = 0
    private static var cachedDraftsRaw: [BearyDraft]?

    /// 成功提交一次写盘即 bump 版本——旧快照随即失效，下次读重新解码。
    /// 所有 v3 文件变更点都要经过这里（saveAll 成功、删空清文件、
    /// clear、清损坏库、setAccount 旧全局迁移落盘）。
    static let committedWriteNotification = Notification.Name("bearyDraftCommittedWrite")

    static func noteCommittedWrite() {
        cacheLock.lock()
        committedVersion += 1
        cacheLock.unlock()
        // Delivery after releasing both cache and caller write locks; no
        // observer performs I/O synchronously in the committing transaction.
        DispatchQueue.main.async {
            BearyBroadcast.post(name: committedWriteNotification)
        }
    }

    static func currentCommittedVersion() -> UInt64 {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return committedVersion
    }

    static func currentCheckpointClearAdmission() -> UInt64 {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return checkpointClearAdmission
    }

    static func isCheckpointClearAdmissionCurrent(_ admission: UInt64) -> Bool {
        currentCheckpointClearAdmission() == admission
    }

    /// 命中则返回已确认的原始草稿（未归一化，调用方仍走 sortedNormalized）；
    /// 未命中返回 nil，调用方读正式文件。
    private static func cachedRawDrafts(forAccount accountId: Int?) -> [BearyDraft]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let raw = cachedDraftsRaw,
              cachedDraftsAccountId == accountId,
              cachedDraftsVersion == committedVersion else { return nil }
        return raw
    }

    /// 缓存优先 18：同步试读内存缓存（草稿箱进页先画缓存用）——只读已确认
    /// 的快照并重跑 sortedNormalized，不碰磁盘解码、不改读取代次与部分
    /// 恢复记录；未命中返回 nil，调用方再走后台读盘对齐。
    static func cachedDrafts(forAccount accountId: Int?) -> [BearyDraft]? {
        let version = currentCommittedVersion()
        guard let raw = cachedRawDrafts(forAccount: accountId) else { return nil }
        let normalized = sortedNormalized(raw, forAccount: accountId)
        // 归一化可能跨过本机清除；不把已经失效的缓存返回给入口。
        guard currentCommittedVersion() == version else { return nil }
        return normalized
    }

    /// 回填缓存：只有自本次读开始版本未变时才存（其间有写提交则丢弃本次结果，
    /// 下次读重新解码，不拿旧数据冒充新版本）。
    private static func storeCachedRawDrafts(_ drafts: [BearyDraft], forAccount accountId: Int?, readVersion: UInt64) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard committedVersion == readVersion else { return }
        cachedDraftsAccountId = accountId
        cachedDraftsVersion = readVersion
        cachedDraftsRaw = drafts
    }

    /// 读失败时清缓存：损坏的库不得用旧快照冒充成功，下次读重新走正式文件。
    private static func clearCachedDrafts() {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        cachedDraftsRaw = nil
        cachedDraftsAccountId = nil
        cachedDraftsVersion = 0
    }

    /// 所有整库清除路径使用同一写锁下的清除失效口径。仅缓存/诊断失效，
    /// 不提供对长时间在途草稿快照或其他 store 写入的全局授权。
    static func invalidateDraftClearStateUnderWriteLock() {
        // 清除先令缓存版本和检查点入场身份同时失效，再脱离 cacheLock 做后续 I/O。
        cacheLock.lock()
        committedVersion += 1
        checkpointClearAdmission += 1
        cachedDraftsRaw = nil
        cachedDraftsAccountId = nil
        cachedDraftsVersion = 0
        cacheLock.unlock()
        loadGeneration += 1
        lastLoadError = nil
        lastPartialRecovery = nil
        lastEditCheckpointError = nil
    }

    /// 仅显式本机全清调用；原设置清除前缀与范围不变。
    /// 单桶 JSON、损坏备份、临时文件、草稿图片/附件和编辑检查点
    /// 在实际整库写锁内处理，不能绕过旧缓存/诊断的失效。
    static func clearExplicitLocalBucketDraftFiles() -> Int {
        writeLock.lock()
        defer { writeLock.unlock() }
        invalidateDraftClearStateUnderWriteLock()
        defer { invalidateDraftClearStateUnderWriteLock() }
        let prefixes = [
            "beary_draft_v3_-1",
            "beary_draft_images_-1",
            "beary_draft_attachments_-1",
            "beary_edit_checkpoint_-1_",
        ]
        // Only the original explicit clear, after draining admitted writers.
        guard BearyLocalClearDurableState.explicitClearDrained,
              let base = BearyPaths.appSupport,
              let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return 1 }
        // Persist retirement before removing the current primary. A failed
        // fence must not expose an older source on the next cold read.
        do {
            try retirementBytes.writeAtomically(to: base.appendingPathComponent(retirementName))
            // Only the fully drained, explicit clear can repair prior retirement
            // evidence. Never follow a directory or symbolic link as a marker.
            if names.contains(previousRetirementName) {
                let prior = base.appendingPathComponent(previousRetirementName)
                let values = try prior.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink == false else { return 1 }
                let bytes = try Data(contentsOf: prior) // local-first: allow local draft retirement evidence
                if bytes != retirementBytes { try retirementBytes.writeAtomically(to: prior) }
            }
            guard legacyRetired(in: base) == true else { return 1 }
        } catch { return 1 }
        var failures = 0
        for name in names where prefixes.contains(where: { name.hasPrefix($0) }) {
            do {
                try FileManager.default.removeItem(at: base.appendingPathComponent(name))
            } catch {
                failures += 1
            }
        }
        return failures
    }

    private static let fileName = "beary_draft_v3.json"
    private static let legacyV2FileName = "beary_draft_v2.json"
    static let v1Key = "beary_native_draft_v1"

    /// 单桶口径：恒本地桶。默认即 localAccountId——游客首启／/me 未回包
    /// 时 setAccount 还没被调，草稿也必须能存（151 反馈：空正文＋自动
    /// 地点触发保存、账号为 nil 时写盘恒失败，关闭被拦死循环）。
    static var currentAccountId: Int? = SessionManager.localAccountId

    /// 引导试写旧写盘口 saveTrialDraftToLegacyGlobal 已删：试写屏现只计字数
    /// （见 BearyOnboardingViewController），不再写旧全局文件；该函数已无调用点，
    /// 审计追加清理即删。登录迁移（setAccount）只服务真实旧全局草稿。

    static func fileURL() -> URL? {
        return fileURL(for: currentAccountId)
    }

    /// 捕获账号版路径：后台写任务专用，目的目录只由入队时捕获的账号决定。
    static func fileURL(for accountId: Int?, createDirectory: Bool = true) -> URL? {
        // 单桶：入参只作兼容保留，nil（身份未确认）与真账号同归本地桶。
        _ = accountId
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        if createDirectory, !FileManager.default.fileExists(atPath: base.path) {
            try? FileManager.ensureDirectory(at: base)
        }
        return base.appendingPathComponent("beary_draft_v3_-1.json")
    }

    /// 旧全局 v3 文件路径（仅迁移源，不再作为读写路径）。
    static func legacyGlobalFileURL() -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent(fileName)
    }

    static func legacyV2FileURL() -> URL? {
        guard let base = BearyPaths.restoredStoreRoot else { return nil }
        return base.appendingPathComponent(legacyV2FileName)
    }

    /// draftId 口径：新建篇时生成一次的 UUID，之后全程不变，是多槽的唯一键。
    static func newDraftId() -> String {
        return UUID().uuidString
    }

    /// clientReq 口径与服务端一致：^[A-Za-z0-9_-]{8,64}$；"n" + 32 位 hex = 33 位。
    static func newClientReq() -> String {
        return "n" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
    }

    /// G4：草稿库读取失败类型。文件不存在不是错误（首启即无文件），
    /// 只有文件存在却读不出/解不出才算失败，且绝不以空数组冒充无草稿。
    enum LoadError: Error {
        /// 损坏诊断（审计四轮 05）：只记备份地址不够——清库前须复核当时那份文件，
        /// 故同时绑定诊断时的账号、文件 URL、文件指纹（大小＋修改时间）与读取代次。
        case corruptStore(backupURL: URL?, accountId: Int?, fileURL: URL?, fingerprint: String?, generation: Int)
        case legacyCorrupt(backupURL: URL?)
        /// 部分恢复已读出好草稿、但回写失败：原文件与备份都在，好草稿随
        /// 失败带回供草稿箱先预览，不把好草稿藏起来（见 A1）。
        case partialSaveFailed(drafts: [BearyDraft], kept: Int, skipped: Int, backupURL: URL?)
    }

    /// G4：最近一次 loadAll/loadAllResult 的失败；成功读取后清零。
    /// loadAll() 为兼容老调用方仍返回数组，失败时返回 [] 但同时置本标记；
    /// 草稿箱等调用方须在 loadAll() 后检查本标记，失败时出“草稿读取失败”态，
    /// 不得出“暂无草稿”空态；或直接改用 loadAllResult()（见 G4 交接说明）。
    static var lastLoadError: LoadError?

    /// 审计四轮 05：读取代次——每次 loadAllResult(forAccount:) 调用 +1，损坏诊断
    /// 里记下当时代次；清除时复核诊断仍是最新一次读取留下的，旧诊断删不了新文件。
    private static var loadGeneration = 0

    /// 文件指纹（大小＋修改时间）：诊断时拍下，清除前重算比对——文件被重写过
    /// （如已恢复写入健康内容）就指纹不符，拒绝删除。读不到属性时返回 nil，
    /// 清除侧一律按无法复核处理。
    static func fileFingerprint(at url: URL) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date else { return nil }
        return "\(size.intValue)-\(mtime.timeIntervalSince1970)"
    }

    /// A1：最近一次部分恢复的实际结果（kept = 找回的好草稿数，
    /// skipped = 没读出来的坏条数）；本次读取非部分恢复时为 nil，
    /// 草稿箱据此写实际结果，不报“全部找回”也不报“全部丢失”。
    private(set) static var lastPartialRecovery: (kept: Int, skipped: Int)?

    /// 读全部（带失败区分）：v3 文件优先（updatedAt 倒序）；无 v3 时走一次旧数据迁移。
    /// 启动时首次读取即触发迁移，调用方无需另调迁移入口。
    /// v3 文件存在却读不出/解不出时：原文件保留不动、另存一份备份、返回失败；
    /// 旧源存在却解不出时同样返回失败（v2 备份同理，v1 在 UserDefaults 内无文件可备）。
    static func loadAllResult() -> Result<[BearyDraft], LoadError> {
        return loadAllResult(forAccount: currentAccountId)
    }

    /// 捕获账号版读库（后台写任务与草稿箱读取专用）：读路径与归一化一律用捕获账号，
    /// 执行中不再重读 currentAccountId；迁移判定逻辑本身与读路径版一致
    /// （v3 优先、无 v3 走旧源迁移、损坏保原文件并返回失败）。
    /// 读路径 loadAll/loadAllResult() 保持现行语义（读当前账号），不受影响。
    /// 审计四轮 06：草稿箱 loadDrafts 用本函数传捕获账号，不再读执行时刻的当前账号。
    static func loadAllResult(forAccount accountId: Int?) -> Result<[BearyDraft], LoadError> {
        writeLock.lock()
        defer { writeLock.unlock() }
        // 审计四轮 05：每次读取代次 +1，损坏诊断记当时代次，供清除时复核。
        loadGeneration += 1
        // A1：本次读取先清部分恢复记录，只在本次真的走部分恢复时再置位，
        // 不让上一次的找回数漏到下一次干净读取的文案里。
        lastPartialRecovery = nil
        // 单桶：nil（游客首启／身份未确认）归一本地桶，与 -1 同一份库、
        // 同一份缓存键，不再读空写失败。
        let accountId = accountId ?? SessionManager.localAccountId
        // B5：账号 + 成功提交版本未变时，复用最近一次已确认的列表，跳过整库解码。
        let readVersion = currentCommittedVersion()
        // A remaining slot requires physical proof from the v3 file, not a
        // cached list. Once consumed, the usual fast cache resumes.
        if !legacySlotsMayRemain(), let cached = cachedRawDrafts(forAccount: accountId) {
            lastLoadError = nil
            return .success(sortedNormalized(cached, forAccount: accountId))
        }
        if let url = fileURL(for: accountId), FileManager.default.fileExists(atPath: url.path) {
            // D23：信封／裸数组兼容解码；整份无坏条直读成功。
            if let data = try? Data(contentsOf: url),
               let decoded = BearyStoreSchema.decodeArray(
                   BearyDraft.self, from: data, decoder: JSONDecoder()),
               decoded.badRawItems.isEmpty {
                if legacySlotsMayRemain(), legacyRetired() == false,
                   !BearyPaths.restoreAdmission.blocked, let legacyURL = legacyV2FileURL() {
                    let ticket = BearyLocalClearDurableState.captureLocalMutation()
                    _ = BearyLocalClearDurableState.withLocalMutation(ticket) {
                        migrateLegacyDrafts(from: legacyURL).consume(confirmedIn: decoded.items)
                    }
                }
                storeCachedRawDrafts(decoded.items, forAccount: accountId, readVersion: readVersion)
                lastLoadError = nil
                return .success(sortedNormalized(decoded.items, forAccount: accountId))
            }
            // 单条坏数据不再拖垮整库：逐条容错，好的留下、坏的隔离；
            // 原文件先备份、好数据立即回写，坏数据只留在备份与隔离文件里。
            // 回写失败或备份失败则落回原损坏路径（原文件与备份都在，不丢数据）。
            // 高版本文件回写被 saveAll 守卫拒绝，走 partialSaveFailed 预览、
            // 原文件原样保留（只读不写）。
            if let data = try? Data(contentsOf: url),
               let decoded = BearyStoreSchema.decodeArray(
                   BearyDraft.self, from: data, decoder: JSONDecoder()),
               !decoded.badRawItems.isEmpty {
                let good = decoded.items
                let skipped = decoded.badRawItems.count
                BearyStoreSchema.quarantineBadItems(decoded.badRawItems, beside: url)
                if !good.isEmpty {
                    // 第九轮 03：备份是部分恢复的前提——备份失败时绝不以部分
                    // 数据覆盖原文件（被跳过草稿的原始数据只在备份里才有）。
                    // A1：备份失败或回写失败都不再落回整库损坏——已读出的
                    // 好草稿随 partialSaveFailed 带回供草稿箱先预览（见下）。
                    lastPartialRecovery = (kept: good.count, skipped: skipped)
                    let backup = backupCorruptFile(at: url)
                    if backup != nil, saveAll(good, files: .live(accountId), affected: good) {
                        BearyLog.debug(tag: "BearyDraft", message: "partial v3 store recovered: kept \(good.count), skipped \(skipped), backup=\(backup?.path ?? "nil")")
                        lastLoadError = nil
                        return .success(sortedNormalized(good, forAccount: accountId))
                    }
                    // A1：回写失败——不落回“整库损坏、好草稿全藏”的旧口径。
                    // 原文件与备份都在，不丢数据；已读出的好草稿随失败带回，
                    // 草稿箱先预览，不把好草稿藏起来。
                    BearyLog.debug(tag: "BearyDraft", message: "partial v3 store recovery save failed: kept \(good.count), skipped \(skipped), original kept")
                    let err = LoadError.partialSaveFailed(drafts: sortedNormalized(good, forAccount: accountId), kept: good.count, skipped: skipped, backupURL: backup)
                    lastLoadError = err
                    return .failure(err)
                }
            }
            let backup = backupCorruptFile(at: url)
            BearyLog.debug(tag: "BearyDraft", message: "corrupt v3 store, original kept")
            // 审计四轮 05：诊断绑定账号＋文件＋指纹＋代次，供清除时复核。
            let err = LoadError.corruptStore(backupURL: backup, accountId: accountId, fileURL: url, fingerprint: fileFingerprint(at: url), generation: loadGeneration)
            // B5：读失败时清缓存，损坏的库不得用旧快照冒充成功。
            clearCachedDrafts()
            lastLoadError = err
            return .failure(err)
        }
        // S1：迁移窗口读穿——setAccount 的旧全局 v3 迁移在后台排队，窗口内
        // 目标文件尚未建好时，直接读旧全局 v3 文件返回（只读不搬不删，搬文件
        // 仍归后台迁移任务）；窗口外旧文件已搬走，本分支永不命中。v3 比 v2/v1
        // 新，本分支在旧源迁移之前。旧文件损坏时与目标文件同口径：备份后返
        // 回失败，不以空数组冒充无草稿。
        guard let legacyTicket = BearyLocalClearDurableState.captureLocalMutation(),
              let retired = legacyRetired(), let v2 = legacyV2FileURL() else {
            clearCachedDrafts()
            let error = LoadError.legacyCorrupt(backupURL: nil)
            lastLoadError = error
            return .failure(error)
        }
        if retired {
            storeCachedRawDrafts([], forAccount: accountId, readVersion: readVersion)
            lastLoadError = nil
            return .success([])
        }
        if let legacyURL = legacyGlobalFileURL(), FileManager.default.fileExists(atPath: legacyURL.path) {
            if let data = try? Data(contentsOf: legacyURL),
               let drafts = BearyStoreSchema.decodeArrayStrict(
                   BearyDraft.self, from: data, decoder: JSONDecoder()) {
                lastLoadError = nil
                return .success(sortedNormalized(drafts, forAccount: accountId))
            }
            let backup = backupCorruptFile(at: legacyURL)
            BearyLog.debug(tag: "BearyDraft", message: "corrupt legacy global v3 store, original kept")
            let err = LoadError.corruptStore(backupURL: backup, accountId: accountId, fileURL: legacyURL, fingerprint: fileFingerprint(at: legacyURL), generation: loadGeneration)
            // B5：读失败时清缓存（与 v3 损坏路径同口径）。
            clearCachedDrafts()
            lastLoadError = err
            return .failure(err)
        }
        let migrated = migrateLegacyDrafts(from: v2)
        if migrated.failed > 0 {
            // Installing a partial primary would hide the unreadable source
            // permanently. Preserve both originals and use the recovery preview.
            clearCachedDrafts()
            let backup = migrated.failedFile.flatMap { backupCorruptFile(at: $0) }
            let good = sortedNormalized(migrated.drafts, forAccount: accountId)
            let error: LoadError = good.isEmpty ? .legacyCorrupt(backupURL: backup)
                : .partialSaveFailed(drafts: good, kept: good.count, skipped: migrated.failed, backupURL: backup)
            lastLoadError = error
            return .failure(error)
        }
        if migrated.v2 != nil || migrated.v1 != nil {
            guard BearyLocalClearDurableState.withLocalMutation(legacyTicket, {
                guard saveAll(migrated.drafts, forAccount: accountId) else { return false }
                migrated.consume(confirmedIn: migrated.drafts)
                return true
            }) == true else {
                clearCachedDrafts()
                let good = sortedNormalized(migrated.drafts, forAccount: accountId)
                let error = LoadError.partialSaveFailed(drafts: good, kept: good.count, skipped: 0, backupURL: nil)
                lastLoadError = error
                return .failure(error)
            }
            lastLoadError = nil
            return .success(sortedNormalized(migrated.drafts, forAccount: accountId))
        }
        storeCachedRawDrafts([], forAccount: accountId, readVersion: readVersion)
        lastLoadError = nil
        return .success([])
    }

    /// Only backup may exclude confirmed retired sources. Deletion, cleanup
    /// and publication callers still require the full physical evidence below.
    static func activeBackupDrafts(forAccount accountId: Int, inventory: PhysicalExportInventory) -> [BearyDraft]? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let retired = legacyRetired() else { return nil }
        if !retired { return completeExportDrafts(forAccount: accountId, requireOwnedFile: true) }
        guard retiredV1IsReadable(), inventory.isCurrent(),
              let current = fileURL(for: accountId, createDirectory: false),
              current.deletingLastPathComponent().standardizedFileURL.path == inventory.base.standardizedFileURL.path
        else { return nil }
        return readCompleteDraftFiles([current], current: current, requireOwnedFile: true, retired: true)
    }

    /// Physical inventory reads actual v3 bytes, never the cache or a salvaged subset.
    static func completeExportDrafts(forAccount accountId: Int, requireOwnedFile: Bool = false) -> [BearyDraft]? {
        // Ordinary global-file migration holds this lock. Export must not
        // read a source just as that migration moves it to its destination.
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let current = fileURL(for: accountId, createDirectory: false),
              let legacy = legacyGlobalFileURL(), let v2 = legacyV2FileURL(),
              let retired = legacyRetired(),
              UserDefaults.standard.object(forKey: v1Key) == nil else { return nil }

        // v1/v2 sources must finish ordinary migration even when a current v3
        // file already exists. Export never migrates or silently ignores them.
        do {
            _ = try FileManager.default.attributesOfItem(atPath: v2.path)
            return nil
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain
                && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // No v2 source: continue checking both v3 files.
        } catch { return nil }

        return readCompleteDraftFiles([current, legacy], current: current,
                                      requireOwnedFile: requireOwnedFile, retired: retired)
    }

    private static func readCompleteDraftFiles(_ files: [URL], current: URL,
                                               requireOwnedFile: Bool, retired: Bool) -> [BearyDraft]? {
        var found: [BearyDraft]?
        for url in files {
            do {
                if retired && url != current {
                    _ = try FileManager.default.attributesOfItem(atPath: url.path)
                    return nil
                }
                let data = try Data(contentsOf: url)
                if requireOwnedFile && url != current { return nil }
                // Two v3 sources are ambiguous; the ordinary merge preserves
                // conflicting versions, so a backup must wait for that merge.
                guard found == nil,
                      let drafts = BearyStoreSchema.decodeArrayForCompleteExport(
                        BearyDraft.self, from: data, decoder: JSONDecoder()) else { return nil }
                found = drafts
            } catch let error as NSError
                where error.domain == NSCocoaErrorDomain
                    && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                continue
            } catch { return nil }
        }
        return (found ?? []).sorted {
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt > $1.updatedAt }
            return $0.draftId < $1.draftId
        }
    }

    /// Deletion settlement needs a physical complete source, including proof
    /// that an ordinary earlier read did not salvage away a damaged row.
    /// Recovery evidence is conservatively unresolved, never an empty store.
    static func strictDeletionSettlementDrafts(forAccount accountId: Int, requireOwnedFile: Bool = false) -> [BearyDraft]? {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let current = fileURL(for: accountId, createDirectory: false),
              let legacy = legacyGlobalFileURL(), let v2 = legacyV2FileURL() else { return nil }
        let prefixes = [current, legacy, v2].map { $0.lastPathComponent }
        do {
            let names = try FileManager.default.contentsOfDirectory(atPath: current.deletingLastPathComponent().path)
            guard !names.contains(where: { name in
                prefixes.contains { name.hasPrefix($0 + ".bad-") || name.hasPrefix($0 + ".corrupt-") ||
                    (requireOwnedFile && name == $0 + ".tmp") }
            }) else { return nil }
        } catch let error as NSError where error.domain == NSCocoaErrorDomain
            && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
            // Entire directory absent; completeExportDrafts still verifies
            // every current and legacy source (including UserDefaults v1).
        } catch { return nil }
        return completeExportDrafts(forAccount: accountId, requireOwnedFile: requireOwnedFile)
    }

    /// 读全部（兼容老调用方）：失败时返回 []，但 lastLoadError 会置失败标记，
    /// 调用方不得把该 [] 当成“无草稿”。
    static func loadAll() -> [BearyDraft] {
        switch loadAllResult() {
        case .success(let drafts):
            return drafts
        case .failure:
            return []
        }
    }

    /// 捕获账号版整库读（编辑器直接 ioQueue 块专用）：与 loadAll() 同款失败返回 []，
    /// 但读盘账号取入队时捕获值，执行中不再重读 currentAccountId。
    static func loadAll(forAccount accountId: Int?) -> [BearyDraft] {
        switch loadAllResult(forAccount: accountId) {
        case .success(let drafts):
            return drafts
        case .failure:
            return []
        }
    }

    /// 损坏文件备份：复制一份（原文件保留不动），名如
    /// beary_draft_v3.json.corrupt-<unix 秒>-<UUID>.bak；复制失败返回 nil 但原文件仍在。
    /// A1：只认“备份成功”——复制后回读比对整份字节，读不出或不完整都算
    /// 备份失败（坏备份不如没有，调用方凭 nil 决定不回写、原件留原处）。
    /// R23-#4：文件名加 UUID，同一秒内重复备份也不覆盖旧备份；创建用
    /// “目标已存在即换新 UUID 重试”，绝不先删同名文件；成功后裁剪同前缀
    /// 旧备份（最多 maxCorruptBackups 份、总计 maxCorruptBackupTotalBytes），
    /// 只删本文件的旧 .bak，不动其他账号或其他文件。
    static func backupCorruptFile(at url: URL) -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        let dir = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".corrupt-"
        // 不覆盖创建：UUID 撞名几无可能，仍以“已存在换新 UUID 重试”兜底。
        var backupURL: URL?
        for _ in 0..<3 {
            let candidate = dir.appendingPathComponent(prefix + "\(stamp)-\(UUID().uuidString).bak")
            guard !FileManager.default.fileExists(atPath: candidate.path) else { continue }
            do {
                try FileManager.default.copyItem(at: url, to: candidate)
                backupURL = candidate
                break
            } catch {
                // 复制失败：候选名是刚生成的 UUID、复制前确认不存在，失败后
                // 若残留半份文件，删掉它，不留坏备份冒充备份成功。
                try? FileManager.default.removeItem(at: candidate)
                return nil
            }
        }
        guard let backup = backupURL else { return nil }
        guard let original = try? Data(contentsOf: url),
              let copied = try? Data(contentsOf: backup),
              copied == original else {
            try? FileManager.default.removeItem(at: backup)
            return nil
        }
        pruneCorruptBackups(in: dir, prefix: prefix, keeping: backup)
        return backup
    }

    /// R23-#4：损坏备份上限——同文件前缀（同一账号同一库文件；其他账号
    /// 文件名前缀不同，不会误删）最多保留 maxCorruptBackups 份、总计不超
    /// maxCorruptBackupTotalBytes；超了删最旧的，本次新备份永留。
    /// 只删同目录、同前缀的 .bak；清理尽力而为，失败不影响本次备份成功。
    private static let maxCorruptBackups = 10
    private static let maxCorruptBackupTotalBytes: UInt64 = 5 * 1024 * 1024

    private static func pruneCorruptBackups(in dir: URL, prefix: String, keeping latest: URL) {
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey]) else { return }
        var entries: [(url: URL, date: Date, size: UInt64)] = []
        var totalSize: UInt64 = 0
        for item in items where item.lastPathComponent.hasPrefix(prefix) && item.pathExtension == "bak" {
            guard let values = try? item.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey]) else { continue }
            let date = values.creationDate ?? values.contentModificationDate ?? Date.distantPast
            let size = UInt64(max(0, values.fileSize ?? 0))
            entries.append((url: item, date: date, size: size))
            totalSize += size
        }
        entries.sort(by: { first, second in
            if first.date != second.date { return first.date < second.date }
            return first.url.lastPathComponent < second.url.lastPathComponent
        })
        var keptCount = entries.count
        var keptSize = totalSize
        for entry in entries {
            guard keptCount > maxCorruptBackups || keptSize > maxCorruptBackupTotalBytes else { break }
            guard entry.url != latest else { continue }
            if (try? FileManager.default.removeItem(at: entry.url)) != nil {
                keptCount -= 1
                keptSize = keptSize >= entry.size ? keptSize - entry.size : 0
            }
        }
    }

    /// 归一化 + 倒序：本地文件已不在磁盘的项——有 key 则退为纯 key 项（走远程图），
    /// 无 key 则转为失败态图项保留（localFile/serverKey 双空、state=.failed，
    /// 草稿箱按此三元组识别并出“草稿保存失败，请重试”，不得直接丢弃，见 G6）；
    /// 本地文件在、但读不出图片头（损坏/截断）且仍待上传的项派生为 .unreadable
    /// （内存态，不落盘），草稿箱出“有图片无法恢复，请重新选择”；已上传项
    /// （服务端已有副本）不因此改态，本地副本损坏不丢内容；
    /// 同秒按 draftId 升序兜底。
    private static func sortedNormalized(_ drafts: [BearyDraft]) -> [BearyDraft] {
        return sortedNormalized(drafts, forAccount: currentAccountId)
    }

    private static func sortedNormalized(_ drafts: [BearyDraft], forAccount accountId: Int?) -> [BearyDraft] {
        var out: [BearyDraft] = []
        for draftValue in drafts {
            out.append(normalized(draftValue, forAccount: accountId))
        }
        out.sort(by: { first, second in
            if first.updatedAt != second.updatedAt {
                return first.updatedAt > second.updatedAt
            }
            return first.draftId < second.draftId
        })
        return out
    }

    private static func normalized(_ draft: BearyDraft) -> BearyDraft {
        return normalized(draft, forAccount: currentAccountId)
    }

    private static func normalized(_ draft: BearyDraft, forAccount accountId: Int?) -> BearyDraft {
        var out = draft.quoteReferenceOnly
        var kept: [BearyDraftImageItem] = []
        for item in draft.images {
            if let name = item.localFile {
                if let url = BearyDraftImageStore.fileURL(for: name, accountId: accountId),
                   FileManager.default.fileExists(atPath: url.path) {
                    // 可读性校验：文件在还不够，读不出图片头（损坏/截断）且仍待上传
                    // 时派生为 .unreadable，不再按“已存本机，待上传”显示；已上传项
                    // 服务端已有副本，本地副本损坏不改态、不丢内容。
                    if (item.state == .pending || item.state == .failed),
                       !BearyDraftImageStore.isImageReadable(at: url) {
                        var unreadable = item
                        unreadable.state = .unreadable
                        kept.append(unreadable)
                    } else {
                        kept.append(item)
                    }
                } else if let key = item.serverKey {
                    // B1：静图已丢但 key 还在时，实况视频文件若还在也一并保留
                    //（上传成功过的 liveVideoKey 本就随本分支保留；待传视频
                    // 文件还在即可续传，不因静图文件丢失而丢弃）。
                    var keptVideoFile: String?
                    if let videoName = item.liveVideoFile,
                       let videoURL = BearyDraftImageStore.fileURL(for: videoName, accountId: accountId),
                       FileManager.default.fileExists(atPath: videoURL.path) {
                        keptVideoFile = videoName
                    }
                    kept.append(BearyDraftImageItem(localFile: nil, serverKey: key, state: .uploaded, liveVideoKey: item.liveVideoKey, liveVideoFile: keptVideoFile))
                } else {
                    // G6：本地文件已删且无服务端 key——转为失败态图项并保留提示，
                    // 而非丢弃；草稿箱现有识别逻辑（state==.failed 且双空）可直接认出。
                    kept.append(BearyDraftImageItem(localFile: nil, serverKey: nil, state: .failed))
                }
            } else {
                kept.append(item)
            }
        }
        out.images = kept
        return out
    }

    /// 原子写：先把完整 JSON 写进临时文件，再替换目标文件；已有文件用 replaceItemAt
    /// （替换本身原子），无文件直接移动；失败清临时文件，旧草稿不受损。返回成败，
    /// 供迁移判断是否可删旧源；save 的 Bool 返回即源于此（日常调用方也可忽略返回值、
    /// 靠回读验证，但失败时应优先用返回值出红字/toast）。
    static func saveAll(_ drafts: [BearyDraft]) -> Bool {
        return saveAll(drafts, forAccount: currentAccountId)
    }

    // The same locked transaction is used by the live store and temporary
    // test libraries. Nothing is installed until ownership has been fenced.
    struct CommitFiles {
        let destination: () -> URL?
        let voiceDirectory: URL?
        let load: () -> [BearyDraft]?
        let version: () -> UInt64
        let committed: () -> Void
        let localSave: (String) -> Void
        var unlinkProof: (URL) -> Bool = BearyRecordingRecovery.Marker.unlinkProof

        static func live(_ accountId: Int?) -> Self {
            Self(destination: { BearyDraftStore.fileURL(for: accountId) },
                 voiceDirectory: BearyVoiceFileNaming.directory,
                 load: { try? BearyDraftStore.loadAllResult(forAccount: accountId).get() },
                 version: BearyDraftStore.currentCommittedVersion,
                 committed: BearyDraftStore.noteCommittedWrite,
                 localSave: { BearyDraftSync.shared.noteLocalSave(draftId: $0, accountId: accountId) })
        }

        // An outgoing row is evidence even when a previous build failed
        // to withdraw at first save. Never infer ownership from equal bytes.
        func retire(_ rows: [BearyDraft]) -> Bool {
            Set(rows.compactMap { $0.voice?.voiceId }).allSatisfy {
                BearyRecordingRecovery.Marker.withdraw($0, in: voiceDirectory, unlink: unlinkProof)
            }
        }

        // Bulk writers (including backup restore) need the actual outgoing
        // file under the lock, not a merge snapshot taken before staging.
        // Salvage still quarantines bad rows and retains its original backup.
        func existingRows() -> [BearyDraft]? {
            guard let destination = destination(), destination.isFileURL else { return nil }
            do {
                let data = try Data(contentsOf: destination) // local-first: allow local draft ownership inventory
                return BearyStoreSchema.decodeArrayForCompleteExport(BearyDraft.self, from: data, decoder: JSONDecoder())
            } catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code) {
                return []
            } catch { return nil }
        }
    }

    static func saveAll(_ drafts: [BearyDraft], forAccount accountId: Int?) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return saveAll(drafts, files: .live(accountId))
    }

    static func saveAll(_ drafts: [BearyDraft], forAccount accountId: Int?,
                        restore: @escaping (URL, URL) -> Bool) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        return saveAll(drafts, files: .live(accountId), restore: restore)
    }

    static func saveAll(_ drafts: [BearyDraft], files: CommitFiles, affected: [BearyDraft]? = nil,
                        restore: ((URL, URL) -> Bool)? = nil) -> Bool {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard let url = files.destination(),
              BearyStoreSchema.mayWrite(to: url),
              let data = BearyStoreSchema.encodeArray(drafts.map(\.quoteReferenceOnly), encoder: JSONEncoder()),
              let transitions = affected ?? files.existingRows().map({ $0 + drafts }) else { return false }
        // The strict restore source rejects an existing .tmp. Never mask
        // that evidence or make our own staging input look like one.
        let tmp = restore == nil ? url.appendingPathExtension("tmp")
            : BearyPaths.temporary.appendingPathComponent("restore-draft-" + UUID().uuidString)
        do {
            try data.writeAtomically(to: tmp)
            // A failed final swap can leave an inert marker. Do not reissue
            // the proof on ambiguous failure. The original audio stays intact.
            guard files.retire(transitions) else {
                try? FileManager.default.removeItem(at: tmp)
                return false
            }
            if let restore {
                defer { try? FileManager.default.removeItem(at: tmp) }
                guard restore(tmp, url) else { return false }
            } else {
                try FileManager.replaceItemOrMove(at: tmp, to: url)
            }
            files.committed()
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    // MARK: - 编辑检查点（审计四轮增量 09）

    /// 编辑中日记的本地临时检查点：只存未提交的修改，不进正常草稿箱、
    /// 不改变服务器上的原文。崩溃/进程被杀后重进编辑器可恢复。
    struct BearyEditCheckpoint: Codable {
        var entryId: String
        var accountId: Int
        var content: String
        var title: String?
        var weather: String?
        var temperature: Int?
        /// 标签完整版（2026-11-18）：检查点里的标签列；老检查点缺本键按 nil 解码，不覆盖原标签。
        var tags: [String]? = nil
        var locationName: String?
        var locationDistrict: String?
        var locationLatitude: Double?
        var locationLongitude: Double?
        /// 2026-11-19 七组版：定位地址精度分级字段；老检查点缺本键时按 nil 解码。
        var locationCountry: String? = nil
        var locationRegion: String? = nil
        var locationCity: String? = nil
        var locationStreet: String? = nil
        var images: [BearyDraftImageItem]
        var quoteId: String? = nil
        var mentionedUserId: Int? = nil
        var mentionCleared: Bool = false
        /// 用户改选的日记日期（yyyy-MM-dd；nil＝未改日期。老检查点
        /// 缺本键时按 nil 解码）。
        var diaryDate: String? = nil
        var diaryInstantMs: Int? = nil
        /// Independent video snapshot; missing fields on old checkpoints
        /// preserve the original video. Explicit removal is recorded separately.
        var video: BearyDraftVideoItem? = nil
        var videoRemoved: Bool? = nil
        var referencedVideoFiles: Set<String> {
            Set([video?.localFile, video?.posterFile].compactMap { $0 })
        }
        /// 语音改动（07 主要 5）：新录一段随检查点恢复；移除原录音
        /// 记 voiceRemoved。老检查点缺键按 nil／false 解码。
        var voice: BearyDraftVoiceItem? = nil
        var voiceRemoved: Bool = false
        // Local-only recovery marker: an old removal bool had no recording
        // identity. Keep uncertainty across another checkpoint/restart without
        // re-creating a destructive removal intent.
        var voiceRefillUnknown: Bool? = nil

        var needsUnknownVoiceRefill: Bool {
            voiceRemoved || voiceRefillUnknown == true
        }

        var stagedVoiceAfterUnknownRefill: BearyDraftVoiceItem? {
            guard needsUnknownVoiceRefill, let voice,
                  UUID(uuidString: voice.voiceId) != nil,
                  voice.voiceId.lowercased() != entryId.sanitizedFileStem(replacingWith: "-").lowercased() else { return nil }
            return voice
        }
        /// 文件附件终态列；老检查点缺键为 nil（不覆盖原列）。
        var attachments: [BearyDiaryAttachment]? = nil
        var attachmentOriginals: [BearyDiaryAttachment]? = nil
        var bookSelectionChanged: Bool? = nil
        var bookId: String? = nil
        var songIntent: BearyEditSongIntent? = nil
        // A digest only: do not duplicate the original diary in a checkpoint.
        var originalEntryStamp: String? = nil
        // Exact resolved primary intent, recorded before the diary write; nil on legacy checkpoints.
        var pendingPrimaryStamp: String? = nil
    var pendingMoveNonce: UUID? = nil
        var updatedAt: TimeInterval

        /// 空检查点：标题与正文双空（去首尾空白后）。正文空时发布按钮禁用、
        /// 提交走不到 performUpdate，这种快照没有任何可提交的修改，只会在
        /// 下次打开编辑器时误弹恢复框、一点「恢复」就把原文盖空。
        var isEmptyText: Bool {
            content.trimmed.isEmpty
                && (title ?? "").trimmed.isEmpty
                && images.isEmpty && video == nil && videoRemoved != true
                && voice == nil && !voiceRemoved
                && (attachments?.isEmpty ?? true) && diaryDate == nil && diaryInstantMs == nil && songIntent == nil
        }
    }

    /// 编辑检查点损坏诊断（审计三轮 03）：解码失败或身份不符时登记——原始文件与
    /// 损坏备份都保留，只有用户明确放弃或提交成功才清检查点（见 clearEditCheckpoint）。
    /// loadEditCheckpoint 返 nil 时调用方可凭此区分“无检查点”与“检查点已损坏”。
    enum EditCheckpointLoadError {
        case corrupt(backupURL: URL?, accountId: Int?, fileURL: URL, entryId: String)
        case identityMismatch(backupURL: URL?, accountId: Int?, fileURL: URL, entryId: String)

        var entryId: String {
            switch self {
            case .corrupt(_, _, _, let entryId): return entryId
            case .identityMismatch(_, _, _, let entryId): return entryId
            }
        }
    }

    /// 最近一次 loadEditCheckpoint 的损坏诊断；成功读到健康检查点后清零。
    static var lastEditCheckpointError: EditCheckpointLoadError?

}
