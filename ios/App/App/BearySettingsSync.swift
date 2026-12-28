import Foundation
import UIKit

// ===== 设置同步（2026-12-07）：跨设备偏好同步 =====
// 触发点：登录／切号（SceneDelegate onUserChanged）、回前台（sceneWillEnterForeground）、
// 设置改动后（各偏好 setter 调 noteLocalChange，2 秒防抖批量上传，不逐字同步）。
// 合并：per-key last-write-wins，见 BearySettingsSyncMerge；服务端同款白名单、
// 同款 LWW，POST 回全量当前值、一趟闭环。失败静默（只记日志），下次 kick 重试，
// 不弹 toast、不挡用户。
// 账号隔离（本地化批4支18 分桶）：可同步值与记账 meta 按账号分桶存
// UserDefaults（beary_settings_bucket_<uid>，游客 -1 桶），全局键只是
// 当前桶的工作副本；切号先把工作副本存回旧桶、再载入新桶（无桶重置
// 默认值，不把上一账号的值与时间戳带给新账号推上服务端）。同步以当前
// 桶为准，在途回包与应用前复核账号 id + 桶归属，旧号回包直接丢弃。
// 游客态（-1 桶）改动照常记进游客桶、不串到登录账号；分片第一片
// 起游客也能经 iCloud 路同步设置（同步不需 beary 登录，设置随
// Apple ID 走），服务器路仍只对登录账号跑（休眠路）。
// 分片第一片（2026-12-17）设置先接 iCloud；同步分片（2026-12-19
// Li 定）补齐 WebDAV／Dropbox／局域网三路——选路与日记同一轮
// 口径（resolveRoad 一次定路），任一非本地路都跑 transport 设置
// 腿，绝不绕路直连服务器、也不绕开选定路线偷走别的路。
// 主题与回收站到期提醒已入分桶／快照／应用／记账，服务端白名单
// 已部署补两键，正常上传／应用，见 SyncMerge。
// 本地时间戳记在 UserDefaults 的 beary_settings_sync_meta 里（key → 毫秒，
// 当前桶的工作副本，切桶时随桶存取），只单调递增写——用户在同步途中
// 又改了同一项时，远端旧戳不得盖掉本地新戳。

final class BearySettingsSync {
    static let shared = BearySettingsSync()

    /// 本地改动后批量上传的防抖间隔。
    private static let changeDebounceInterval: TimeInterval = 2
    /// 各键本地写入毫秒时间戳的 UserDefaults 键（同步记账用，不参与同步本身）。
    private static let metaDefaultsKey = "beary_settings_sync_meta"
    /// 当前全局值归属账号的 UserDefaults 键；缺失 = 升级前遗留全局值。
    private static let bucketOwnerDefaultsKey = "beary_settings_bucket_owner"

    private static func bucketDefaultsKey(userId: Int) -> String {
        "beary_settings_bucket_\(userId)"
    }

    /// 当前桶归属（nil = 遗留全局值尚未归属）。只在主线程读写：
    /// setAccount 与各偏好 setter 都在主线程。
    private var bucketOwner: Int? {
        get {
            UserDefaults.standard.object(forKey: Self.bucketOwnerDefaultsKey) as? Int
        }
        set {
            if let newValue = newValue {
                UserDefaults.standard.set(newValue, forKey: Self.bucketOwnerDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.bucketOwnerDefaultsKey)
            }
        }
    }

    private let queue = DispatchQueue(label: "com.beary.settingsSync")
    private var inFlight = false
    private var pendingKick = false
    /// 在途轮次的账号与轮次号（只在自家队列上读写）：组合态
    /// 汇报凭它对账，收尾时知道报给哪个账号。
    private var inFlightAccountId: Int?
    private var runCounter = 0
    private var currentRunId = 0
    private var debounceWorkItem: DispatchWorkItem?
    /// 远端应用期间 setter 不重复记本地改动（只在主线程读写：setter 与应用都在主线程）。
    private var suppressLocalChangeNotes = false
    private var restoringKey: String?

    private init() {
        // iCloud 变可用时补踢设置腿：探针未就绪的 kick 选不到
        // iCloud 路，靠这次补踢把首轮拉取跑起来。shared 首次被
        // 回前台／登录 kick 触及时注册；探针若更早变可用，那次
        // kick 选路时已能选到 iCloud，不漏。
        BearySyncRouter.onICloudBecameAvailable = {
            BearySettingsSync.shared.kickForCurrentUser()
        }
    }

    // MARK: - 触发

    /// 偏好 setter 在写档后调：只记时间戳＋防抖排队，不立即发请求。
    /// 分桶外的键直接忽略；等服务端白名单的键只记账不排队上传。
    func noteLocalChange(key: String) {
        guard BearySettingsSyncKeys.isBucketed(key) else { return }
        if Thread.isMainThread && (suppressLocalChangeNotes || restoringKey == key) { return }
        stampMeta(key: key, updatedAtMs: Self.nowMs())
        scheduleChangeSync(key: key)
    }

    private func scheduleChangeSync(key: String) {
        guard BearySettingsSyncKeys.isSyncable(key) else { return }
        queue.async { [weak self] in
            guard let self = self else { return }
            self.debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in self?.kickForCurrentUser() }
            self.debounceWorkItem = workItem
            self.queue.asyncAfter(deadline: .now() + Self.changeDebounceInterval, execute: workItem)
        }
    }

    /// 登录／切号／退出时切桶（SceneDelegate onUserChanged 在 kick 前调，
    /// 主线程）：旧桶工作副本存回、新桶载入全局键并应用副作用（主题、
    /// 语言、提醒重排照常）。游客传 -1（SessionManager.localAccountId）。
    func setAccount(userId: Int) {
        dispatchPrecondition(condition: .onQueue(.main))
        let owner = bucketOwner
        let targetBucket = Self.loadBucket(userId: userId)
        switch BearySettingsBucketPlan.decide(
            owner: owner, target: userId,
            targetBucketExists: targetBucket != nil,
            guestId: SessionManager.localAccountId) {
        case .alreadyLoaded, .stayLegacyGuest:
            return
        case .adoptLegacy:
            bucketOwner = userId
            saveCurrentBucket(userId: userId)
        case .loadBucket:
            if let owner = owner { saveCurrentBucket(userId: owner) }
            bucketOwner = userId
            applyBucket(targetBucket)
        case .resetToDefaults:
            if let owner = owner { saveCurrentBucket(userId: owner) }
            bucketOwner = userId
            applyBucket(nil)
        }
    }

    /// 桶内容：values = 分桶键字符串值，meta = 各键毫秒时间戳。
    private struct Bucket {
        var values: [String: String]
        var meta: [String: Double]
    }

    private static func loadBucket(userId: Int) -> Bucket? {
        let storeKey = bucketDefaultsKey(userId: userId)
        guard let value = UserDefaults.standard.object(forKey: storeKey) else {
            return nil
        }
        guard let raw = value as? [String: Any],
              let values = raw["values"] as? [String: String],
              let meta = raw["meta"] as? [String: Double] else {
            // 桶损坏（形状不对）：隔离原值保留，目标账号按
            // 默认值载入（meta 空、同步拉取时远端新戳胜出
            // 自愈）；绝不拿当前全局值冒充目标桶——那是上一
            // 账号的设置，写回目标桶即跨账号污染。旧桶工作
            // 副本在 loadBucket 路径先存回旧账号，不受影响。
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: storeKey)
            return Bucket(
                values: Dictionary(uniqueKeysWithValues: Self.defaultEntries().map { ($0.key, $0.value) }),
                meta: [:])
        }
        return Bucket(values: values, meta: meta)
    }

    /// 记账 meta 读：键上有值却不是 [String: Double] 时隔离
    /// 原值保留并用 last-good 自愈，恢复不了回空表（原值在
    /// 隔离键，不被下一次记账整表覆盖）。
    private static func loadMeta() -> [String: Double] {
        guard let value = UserDefaults.standard.object(forKey: Self.metaDefaultsKey) else { return [:] }
        if let meta = value as? [String: Double] { return meta }
        BearyAuxStoreGuard.quarantineDefaultsValue(forKey: Self.metaDefaultsKey)
        let backupKey = BearyAuxStoreGuard.lastGoodKey(forKey: Self.metaDefaultsKey)
        if let backup = UserDefaults.standard.object(forKey: backupKey) as? [String: Double] {
            UserDefaults.standard.set(backup, forKey: Self.metaDefaultsKey)
            return backup
        }
        if UserDefaults.standard.object(forKey: backupKey) != nil {
            BearyAuxStoreGuard.quarantineDefaultsValue(forKey: backupKey)
        }
        return [:]
    }

    /// 最近改动一行（D9 增量）：记账 meta 里时间戳最大的一项；
    /// 没有记账（从未改过）回 nil。只读既有记账，不新记一份。
    static func mostRecentLocalChange() -> (key: String, updatedAtMs: Int64)? {
        guard let latest = loadMeta().max(by: { $0.value < $1.value }), latest.value > 0 else { return nil }
        return (latest.key, Int64(latest.value))
    }

    /// 记账 meta 写：同存 last-good 供损坏自愈。
    private static func saveMeta(_ meta: [String: Double]) {
        UserDefaults.standard.set(meta, forKey: Self.metaDefaultsKey)
        UserDefaults.standard.set(meta, forKey: BearyAuxStoreGuard.lastGoodKey(forKey: Self.metaDefaultsKey))
    }

    /// 把当前工作副本（全局值 + meta）存回指定账号的桶。
    private func saveCurrentBucket(userId: Int) {
        let values = Dictionary(uniqueKeysWithValues: Self.bucketValues().map { ($0.key, $0.value) })
        let meta = Self.loadMeta()
        UserDefaults.standard.set(
            ["values": values, "meta": meta.filter { BearySettingsSyncKeys.isBucketed($0.key) }],
            forKey: Self.bucketDefaultsKey(userId: userId))
    }

    /// 载入桶（nil = 默认值重置）：抑制记账地逐键应用，meta 换成桶内
    /// 记账；桶里缺的键按默认值应用，不留上一账号残值。
    private func applyBucket(_ bucket: Bucket?) {
        suppressLocalChangeNotes = true
        defer { suppressLocalChangeNotes = false }
        for entry in Self.defaultEntries() {
            let value = bucket?.values[entry.key] ?? entry.value
            _ = Self.applyLocal(BearySettingsSyncEntry(key: entry.key, value: value, updatedAtMs: 0))
        }
        Self.saveMeta(bucket?.meta ?? [:])
    }

    /// 当前有效账号：已登录取账号 id；已确认游客取本地桶 -1
    /// （同步不需登录）；身份未确认回 nil，不拿游客桶冒充。
    private static func currentAccountId() -> Int? {
        if let userId = SessionManager.shared.currentUser?.id { return userId }
        guard SessionManager.shared.identityResolved else { return nil }
        return SessionManager.localAccountId
    }

    /// 回前台触发：按当前账号跑一轮（游客同跑，身份未确认静默跳过）。
    func kickForCurrentUser() {
        guard let userId = Self.currentAccountId() else { return }
        kick(userId: userId)
    }

    /// 登录／切号／整轮入口触发：直接给 id，不依赖 SessionManager
    /// 的更新时序；road 为整轮入口已定死的路，传入时不再选第二次。
    func kickIfNeeded(userId: Int,
                      road resolvedRoad: (kind: BearySyncTransportKind, transport: BearySyncTransport?)? = nil) {
        kick(userId: userId, road: resolvedRoad)
    }

    /// 退出登录：丢弃待跑的 kick，在途回包由账号复核挡下。
    func noteLoggedOut() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.pendingKick = false
            self.debounceWorkItem?.cancel()
            self.debounceWorkItem = nil
        }
    }

    // MARK: - 同步

    private func kick(userId: Int,
                      road resolvedRoad: (kind: BearySyncTransportKind, transport: BearySyncTransport?)? = nil) {
        // 选路与日记同一口径（一次定路、整轮走到底）：任一非本地
        // 路都跑 transport 设置腿（游客可用）；服务器路休眠永不选，
        // 旧服务器腿保留作休眠兜底；仅本机不跑，绝不绕路直连服务器。
        // 仅 WiFi 门在整轮入口与日记腿同口径把关，单腿防抖触发
        // （noteLocalChange）走 kickForCurrentUser 时在此拦。
        if resolvedRoad == nil, BearySyncPreferences.autoSyncBlockedByWifiOnly() { return }
        let road = resolvedRoad ?? BearyEntrySync.shared.resolveRoad(accountId: userId)
        let transport = road.transport
        guard transport != nil || BearySyncRouter.allowsBearyServerSync(kind: road.kind) else {
            // 本轮不跑（本地路）：清组合态里设置腿的旧失败登记；
            // 在途轮次的登记不动，等它自己收尾汇报。
            queue.async { [weak self] in
                guard let self = self, !self.inFlight else { return }
                BearyEntrySync.shared.reportLegCleared(.settings, accountId: userId)
            }
            return
        }
        let identity = transport.map { BearyTransportCommitIdentity(accountId: userId, transport: $0) }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.inFlight else {
                self.pendingKick = true
                return
            }
            self.inFlight = true
            self.inFlightAccountId = userId
            self.runCounter += 1
            self.currentRunId = self.runCounter
            let runId = self.currentRunId
            BearyEntrySync.shared.reportLegStarted(.settings, accountId: userId, runId: runId, roadKind: road.kind)
            self.runSync(userId: userId, runId: runId, transport: transport, identity: identity)
        }
    }

    private func runSync(userId: Int, runId: Int, transport: BearySyncTransport?, identity: BearyTransportCommitIdentity?) {
        // 桶归属与本轮账号对不上（切号竞态）：工作副本是别人的，
        // 不拿它快照上传；切桶后的 kick 会按新号再跑一轮。
        guard bucketOwner == nil || bucketOwner == userId else {
            finishSync(accountId: userId, runId: runId, succeeded: nil)
            return
        }
        let local = Self.localSnapshot()
        if let transport = transport {
            guard let identity, identity.isCurrent(transport: transport) else {
                finishSync(accountId: userId, runId: runId, succeeded: nil)
                return
            }
            runTransportSync(userId: userId, runId: runId, local: local, transport: transport, identity: identity)
            return
        }
        BearyAPI.shared.fetchSettings { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearySettingsSync", "fetch failed error=%@", error.localizedDescription)
                self.finishSync(accountId: userId, runId: runId, succeeded: false)
            case .success(let response):
                let remote = (response.settings ?? []).compactMap { dto -> BearySettingsSyncEntry? in
                    guard let key = dto.key, let value = dto.value, let updatedAt = dto.updatedAt else { return nil }
                    return BearySettingsSyncEntry(key: key, value: value, updatedAtMs: updatedAt)
                }
                self.applyPlan(local: local, remote: remote, userId: userId, runId: runId)
            }
        }
    }

    /// transport 腿一轮（四路共用）：本地快照交 transport
    /// 先推后拉，回来的是对端全集，本机按 per-key LWW 合并应用。
    /// 推判定在 transport 内（shouldPushSetting：未打戳默认值不推、
    /// 相等不推）；这里只应用远端新值，不重复推。失败静默记日志，
    /// 下次 kick 重试，不挡本地设置。
    private func runTransportSync(userId: Int, runId: Int, local: [BearySettingsSyncEntry], transport: BearySyncTransport, identity: BearyTransportCommitIdentity) {
        transport.syncSettings(local) { [weak self] result in
            guard let self = self else { return }
            self.queue.async { [weak self] in
                guard let self = self else { return }
                switch result {
                case .failure(let error):
                    BearyLog.debug(tag: "BearySettingsSync", "transport settings sync failed error=%@", error.localizedDescription)
                    self.finishSync(accountId: userId, runId: runId, succeeded: false)
                case .success(let remote):
                    let freshLocal = Self.localSnapshot()
                    // D24：合并前钳未来时间戳（合并算法不动）。
                    let clampedRemote = remote.map { BearyClockClamp.setting($0) }
                    let plan = BearySettingsSyncMerge.plan(local: freshLocal, remote: clampedRemote)
                    self.applyRemote(plan.toApply, userId: userId, authorization: (identity, transport)) { applied in
                        self.finishSync(accountId: userId, runId: runId, succeeded: applied)
                    }
                }
            }
        }
    }

    /// 一轮合并：先应用远端新值，再推本地新值；POST 回的全量再做一次只应用的合并
    ///（覆盖 GET 与 POST 之间别的设备又写了的竞态；本地在同步途中被改过时，
    /// 防抖 kick 会再跑一轮补推，这里不重复推）。
    private func applyPlan(local: [BearySettingsSyncEntry], remote: [BearySettingsSyncEntry], userId: Int, runId: Int) {
        // D24：合并前钳未来时间戳（合并算法不动）。
        let remote = remote.map { BearyClockClamp.setting($0) }
        let plan = BearySettingsSyncMerge.plan(local: local, remote: remote)
        applyRemote(plan.toApply, userId: userId)
        let now = Self.nowMs()
        let uploadEntries = plan.toUpload.map { entry in
            entry.updatedAtMs == 0
                ? BearySettingsSyncEntry(key: entry.key, value: entry.value, updatedAtMs: now)
                : entry
        }
        guard !uploadEntries.isEmpty else {
            finishSync(accountId: userId, runId: runId, succeeded: true)
            return
        }
        BearyAPI.shared.upsertSettings(uploadEntries) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let error):
                BearyLog.debug(tag: "BearySettingsSync", "upsert failed error=%@", error.localizedDescription)
                self.finishSync(accountId: userId, runId: runId, succeeded: false)
                return
            case .success(let response):
                for entry in uploadEntries {
                    self.stampMeta(key: entry.key, updatedAtMs: entry.updatedAtMs)
                }
                let returned = (response.settings ?? []).compactMap { dto -> BearySettingsSyncEntry? in
                    guard let key = dto.key, let value = dto.value, let updatedAt = dto.updatedAt else { return nil }
                    return BearySettingsSyncEntry(key: key, value: value, updatedAtMs: updatedAt)
                }
                let freshLocal = Self.localSnapshot()
                let clampedReturned = returned.map { BearyClockClamp.setting($0) }
                let secondPlan = BearySettingsSyncMerge.plan(local: freshLocal, remote: clampedReturned)
                self.applyRemote(secondPlan.toApply, userId: userId)
            }
            if case .success = result {
                self.finishSync(accountId: userId, runId: runId, succeeded: true)
            }
        }
    }

    /// LAN 对端设置交换（peer 侧）：对端全集与本机快照按 per-key
    /// LWW 合并，远端新值应用到本机（applyRemote 自带账号复核），
    /// 回合并集供对端应用本机新值，一次往返双向收敛。桶归属与
    /// 对端账号对不上时回 nil（响亮失败，不拿别人的桶交换）。
    func serveExchange(remote: [BearySettingsSyncEntry], accountId: Int) -> [BearySettingsSyncEntry]? {
        let peerIdentity = BearyTransportCommitIdentity.captureLANPeer(accountId: accountId)
        guard bucketOwner == nil || bucketOwner == accountId else { return nil }
        let local = Self.localSnapshot()
        // D24：交换前钳未来时间戳，回合并集亦为钳后值。
        let remote = remote.map { BearyClockClamp.setting($0) }
        let merged = BearySettingsSyncMerge.mergedSet(local: local, remote: remote)
            .map { BearyClockClamp.setting($0) }
        let plan = BearySettingsSyncMerge.plan(local: local, remote: merged)
        applyRemote(plan.toApply, userId: accountId, peerAuthorization: peerIdentity)
        return merged
    }

    /// 收尾汇报组合态：succeeded 为 nil 指本轮没跑成（桶归属
    /// 对不上），清登记不记失败；其余成败如实汇报，设置失败
    /// 显示失败、不再静默。待跑轮次紧接着开跑时不先报收尾，
    /// 新轮次的开始汇报接管登记，免得状态闪一下终态。
    private func finishSync(accountId: Int, runId: Int, succeeded: Bool?) {
        queue.async { [weak self] in
            guard let self = self else { return }
            // 看门狗已放弃本轮（或新轮已开跑）：迟到收尾不碰新轮
            // 在途标志、不覆盖看门狗落的失败终态。
            guard self.inFlight, self.inFlightAccountId == accountId,
                  self.currentRunId == runId else { return }
            let finishedAccountId = accountId
            let finishedRunId = runId
            self.inFlight = false
            self.inFlightAccountId = nil
            if self.pendingKick {
                self.pendingKick = false
                if let currentId = Self.currentAccountId(),
                   !BearySyncPreferences.autoSyncBlockedByWifiOnly() {
                    // 待跑的 kick 按最新账号与最新路线跑（新的一轮，
                    // 选路只选一次）；落本地路则清登记收口。被仅
                    // WiFi 拦下时落到下面把本轮成败报出去。
                    let road = BearyEntrySync.shared.resolveRoad(accountId: currentId)
                    let transport = road.transport
                    if transport != nil || BearySyncRouter.allowsBearyServerSync(kind: road.kind) {
                        self.inFlight = true
                        self.inFlightAccountId = currentId
                        self.runCounter += 1
                        self.currentRunId = self.runCounter
                        let nextRunId = self.currentRunId
                        BearyEntrySync.shared.reportLegStarted(.settings, accountId: currentId, runId: nextRunId, roadKind: road.kind)
                        self.runSync(userId: currentId, runId: nextRunId, transport: transport, identity: transport.map { BearyTransportCommitIdentity(accountId: currentId, transport: $0) })
                        return
                    }
                    BearyEntrySync.shared.reportLegCleared(.settings, accountId: currentId)
                }
            }
            if let succeeded = succeeded {
                BearyEntrySync.shared.reportLegFinished(.settings, accountId: finishedAccountId, runId: finishedRunId, succeeded: succeeded)
            } else {
                BearyEntrySync.shared.reportLegCleared(.settings, accountId: finishedAccountId, runId: finishedRunId)
            }
        }
    }

    /// 看门狗放弃卡死的一轮（组合态侧经钩子调用）：清在途
    /// 标志，下一次 kick 能重新开跑；迟到回包照常应用，
    /// 收尾汇报凭 runId 对不上新登记、不会改回状态。
    func abandonStuckRun(runId: Int) {
        queue.async { [weak self] in
            guard let self = self, self.currentRunId == runId else { return }
            self.inFlight = false
            self.inFlightAccountId = nil
            self.currentRunId = 0
            if self.pendingKick {
                self.pendingKick = false
                self.kickForCurrentUser()
            }
        }
    }

    // MARK: - 远端应用

    /// 远端值应用到本地：走各偏好的 setter（副作用如语言重建、提醒重排照常触发），
    /// 只在主线程跑；应用前复核账号，切号后旧号回包直接丢弃。
    private func applyRemote(_ entries: [BearySettingsSyncEntry], userId: Int,
                             authorization: (BearyTransportCommitIdentity, BearySyncTransport)? = nil,
                             peerAuthorization: BearyTransportCommitIdentity? = nil,
                             completion: ((Bool) -> Void)? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, Self.currentAccountId() == userId,
                  self.bucketOwner == nil || self.bucketOwner == userId else {
                completion?(false)
                return
            }
            guard peerAuthorization?.isCurrentLANPeer() != false else {
                completion?(false)
                return
            }
            let apply = {
                self.suppressLocalChangeNotes = true
                defer { self.suppressLocalChangeNotes = false }
                for entry in entries where Self.applyLocal(entry) {
                    self.stampMeta(key: entry.key, updatedAtMs: entry.updatedAtMs)
                }
                return true
            }
            if let (identity, transport) = authorization {
                completion?(identity.commit(transport: transport, apply))
            } else {
                completion?(apply())
            }
        }
    }

    @discardableResult
    private static func applyLocal(_ entry: BearySettingsSyncEntry) -> Bool {
        switch entry.key {
        case "beary_upload_quality":
            guard let value = BearyUploadQuality(rawValue: entry.value) else { return false }
            BearyUploadQuality.setCurrent(value)
            return true
        case "beary_live_photo_autoplay_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyLivePhotoAutoplay.setEnabled(enabled)
            return true
        case "beary_auto_fetch_location_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setLocationEnabled(enabled)
            return true
        case "beary_auto_fetch_weather_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyAutoFetch.setWeatherEnabled(enabled)
            return true
        case "beary_app_language":
            guard let mode = BearyAppLanguage.Mode(rawValue: entry.value) else { return false }
            BearyAppLanguage.setMode(mode)
            return true
        case "beary.localNotifications.dailyReminder":
            return applyNotification(entry, kind: .dailyReminder)
        case "beary.localNotifications.pastDay":
            return applyNotification(entry, kind: .pastDay)
        case "beary.localNotifications.trashExpiry":
            return applyNotification(entry, kind: .trashExpiry)
        case "beary_sound_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySoundPlayer.setEnabled(enabled)
            return true
        case "beary_haptics_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyHaptics.setEnabled(enabled)
            return true
        case "beary_image_layout":
            guard let value = BearyImageLayout(rawValue: entry.value) else { return false }
            BearyImageLayout.setCurrent(value)
            return true
        case BearySettingsSyncKeys.themeKey:
            guard entry.value == "system" || entry.value == "light" || entry.value == "dark" else { return false }
            BearyTheme.applyToKeyWindow(mode: entry.value)
            return true
        default:
            // 未知键（服务端白名单先行、App 尚未落地）：不应用。
            return false
        }
    }

    private static func applyNotification(_ entry: BearySettingsSyncEntry, kind: BearyLocalNotifications.Kind) -> Bool {
        guard let enabled = boolValue(entry.value) else { return false }
        // 值相同不重复调 setter（setEnabled 每次都重排提醒，免一次无谓重算）。
        guard BearyLocalNotifications.shared.isEnabled(kind) != enabled else { return true }
        BearyLocalNotifications.shared.setEnabled(enabled, for: kind)
        return true
    }

    private static func boolValue(_ value: String) -> Bool? {
        if value == "true" { return true }
        if value == "false" { return false }
        return nil
    }

    // MARK: - 真备份快照（D25）

    /// 备份专用键（只进真备份包，不进设置同步白名单、不分桶）：
    /// 纯本机显示／手感偏好，换机恢复应带过去，但不值得为它们
    /// 扩同步白名单（小组件摘录本就是纯本机口径）。
    private static let backupOnlyKeys: Set<String> = [
        "beary_festival_fall_enabled",
        "beary_widget_show_excerpts",
        "beary.sync.pref.wifiOnly",
        "beary_app_icon_name",
    ]

    /// 备份包里的设置段：分桶键全量＋备份专用键当前值，每键
    /// 带真实修改时刻（分桶键取 meta，备份专用键无 meta 记账、
    /// 以收集时刻为戳），恢复逐键 LWW 不回滚较新的设置。
    /// 不进备份的键与理由：生物识别锁／锁宽限／隐私遮罩（安全
    /// 类，换机须本人重新开启，不随包静默打开）；语音转录同意
    /// （账号类同意，须本人在本机重新同意）；iCloud／局域网／
    /// 同步开关（安全与同步状态，恢复不静默开同步）；诊断／开发者模式（本机状态）；游客备份提示
    /// 与最近同步时刻（本机记账）。
    static func backupSnapshot() -> [(key: String, value: String, updatedAtMs: Int64?)] {
        // 振动已进分桶键（bucketValues），不在此重复 append。
        let meta = loadMeta()
        let collectedAt = nowMs()
        var values: [(key: String, value: String, updatedAtMs: Int64?)] =
            bucketValues().map { entry in
                // meta 为 0＝从未改过：不带戳，恢复以 exportedAt
                // 为上界，换机首恢复照常带过去。
                let stamp = Int64(meta[entry.key] ?? 0)
                return (key: entry.key, value: entry.value,
                        updatedAtMs: stamp > 0 ? stamp : nil)
            }
        values.append(("beary_festival_fall_enabled",
                       BearyFestivalFallSettings.isEnabled ? "true" : "false",
                       collectedAt))
        values.append(("beary_widget_show_excerpts",
                       BearyWidgetExcerpts.isEnabled ? "true" : "false",
                       collectedAt))
        values.append(("beary.sync.pref.wifiOnly",
                       BearySyncPreferences.wifiOnly ? "true" : "false",
                       collectedAt))
        // App 图标：空串＝默认图标；圣诞帽是节日期间自动戴的，
        // 按默认图标记，恢复后由季节逻辑自行戴帽。
        // 备份收集在后台队列，图标名是 UIKit 状态，回主线程读。
        let iconName: String? = Thread.isMainThread
            ? UIApplication.shared.alternateIconName
            : DispatchQueue.main.sync { UIApplication.shared.alternateIconName }
        values.append(("beary_app_icon_name",
                       iconName == BearyChristmasHat.alternateIconName
                           ? "" : (iconName ?? ""), collectedAt))
        return values
    }

    /// 备份专用键的应用（恢复时逐键走这里，不走同步 applyLocal，
    /// 远端同步永远带不进这些键）。未知值跳过回 false。
    private static func applyBackupOnly(_ entry: BearySettingsSyncEntry) -> Bool {
        switch entry.key {
        case "beary_festival_fall_enabled":
            guard let enabled = boolValue(entry.value) else { return false }
            BearyFestivalFallSettings.setEnabled(enabled)
            return true
        case "beary_widget_show_excerpts":
            // Only the device's explicit privacy switch may enable excerpts.
            guard entry.value == "false", BearyWidgetExcerpts.isEnabled else { return false }
            BearyWidgetExcerpts.setEnabled(false)
            // 与隐私页开关同口径：立即重写快照，关时旧摘录当场剥离。
            BearyWidgetSnapshotWriter.refresh()
            return true
        case "beary.sync.pref.wifiOnly":
            guard let enabled = boolValue(entry.value) else { return false }
            BearySyncPreferences.wifiOnly = enabled
            return true
        default:
            return false
        }
    }

    private static func backupValue(_ key: String) -> String? {
        switch key {
        case "beary_festival_fall_enabled": return String(BearyFestivalFallSettings.isEnabled)
        case "beary_widget_show_excerpts": return String(BearyWidgetExcerpts.isEnabled)
        case "beary.sync.pref.wifiOnly": return String(BearySyncPreferences.wifiOnly)
        case "beary_app_icon_name":
            let icon = UIApplication.shared.alternateIconName
            return icon == BearyChristmasHat.alternateIconName ? "" : (icon ?? "")
        default: return bucketValues(only: key).first?.value
        }
    }

    // Keep the existing icon whitelist and Plus gate. Wait for UIKit's
    // readback before counting the change or committing its timestamp.
    private static func applyBackupAppIcon(name: String, completion: @escaping (Bool) -> Void) {
        let freeNames: Set<String> = ["", "AppIconCrayon"]
        let plusNames: Set<String> = [
            "AppIconBlueprint", "AppIconPixel",
            "AppIconDoodle", "AppIconKids", "AppIconSticker",
        ]
        let app = UIApplication.shared
        guard freeNames.contains(name) || (plusNames.contains(name)
            && BearyPlusGate.canUsePlusFeature(user: SessionManager.shared.currentUser)) else {
            completion(false)
            return
        }
        let started = BearySettingsIconChange.shared.start(
            target: name.isEmpty ? nil : name, current: { app.alternateIconName },
            canChange: app.supportsAlternateIcons,
            request: { target, reply in app.setAlternateIconName(target, completionHandler: reply) }
        ) { completion($0 == .changed) }
        if !started { completion(false) }
    }

    /// Restore only a unique winner. Check the same restore scope at each
    /// side effect, including after a language rebuild or system icon prompt.
    static func applyBackupSnapshot(
        _ entries: [(key: String, value: String, updatedAtMs: Int64?)],
        exportedAtMs: Int64?, accountId: Int, isCurrent: @escaping () -> Bool,
        completion: @escaping (_ changed: Int, _ failed: Int, _ cancelled: Bool) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        let owner = shared.bucketOwner
        func current() -> Bool {
            isCurrent() && currentAccountId() == accountId && shared.bucketOwner == owner
                && (owner == accountId || (owner == nil && accountId == SessionManager.localAccountId))
        }
        var changed = 0, failed = 0
        let winners = BearySettingsBackupMerge.winners(
            entries.filter { backupOnlyKeys.contains($0.key) || BearySettingsSyncKeys.isBucketed($0.key) },
            exportedAtMs: exportedAtMs, latestAllowedMs: nowMs() + BearyClockClamp.toleranceMs)
        // Check the asynchronous icon request last, after any synchronous
        // setter that could change the current owner or receipt.
        let iconKey = "beary_app_icon_name"
        for entry in winners.filter({ $0.key != iconKey }) + winners.filter({ $0.key == iconKey }) {
            guard current() else { completion(changed, failed, true); return }
            let key = entry.key
            guard let previous = backupValue(key),
                  let local = Int64(exactly: loadMeta()[key] ?? 0), local >= 0 else { continue }
            if key == "beary_widget_show_excerpts" {
                // A valid opt-out wins even over a newer local opt-in. Never
                // promote an archived opt-in to device-local permission.
                guard entry.value == "false" else { continue }
            } else if BearySettingsBackupMerge.stampToApply(
                localUpdatedAtMs: local, entryUpdatedAtMs: entry.updatedAtMs,
                exportedAtMs: exportedAtMs) == nil { continue }
            guard current() else { completion(changed, failed, true); return }
            if previous == entry.value {
                // A matching value acknowledges its version without a setter.
                shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
                continue
            }
            if key == iconKey {
                applyBackupAppIcon(name: entry.value) { success in
                    guard current() else { completion(changed, failed, true); return }
                    guard success else { completion(changed, failed + 1, false); return }
                    BearyChristmasHat.noteManualIconSelection()
                    shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
                    completion(changed + 1, failed, false)
                }
                return
            }
            let backupOnly = backupOnlyKeys.contains(key)
            let success: Bool
            if backupOnly {
                success = applyBackupOnly(entry)
            } else {
                // Keep the original version. Schedule the usual debounce only
                // after the setter has actually committed this value.
                let prior = shared.restoringKey
                shared.restoringKey = key
                defer { shared.restoringKey = prior }
                success = applyLocal(entry)
            }
            guard current() else { completion(changed, failed, true); return }
            guard success, backupValue(key) == entry.value else { failed += 1; continue }
            guard current() else { completion(changed, failed, true); return }
            shared.stampMeta(key: key, updatedAtMs: entry.updatedAtMs)
            if !backupOnly { shared.scheduleChangeSync(key: key) }
            changed += 1
        }
        completion(changed, failed, !current())
    }

    // MARK: - 本地快照与记账

    /// 全部可同步键的当前本地值（字符串形态，含 meta 时间戳）。
    /// 等服务端白名单的键也在快照里，合并层按 isSyncable 过滤，
    /// 服务端开通后挪进 syncable 即自动参与，不用改快照。
    private static func localSnapshot() -> [BearySettingsSyncEntry] {
        let meta = loadMeta()
        return bucketValues().map {
            BearySettingsSyncEntry(key: $0.key, value: $0.value, updatedAtMs: Int64(meta[$0.key] ?? 0))
        }
    }

    /// 全部分桶键的当前值（字符串形态）：分桶存取与同步快照共用。
    private static func bucketValues(only key: String? = nil) -> [(key: String, value: String)] {
        var values: [(key: String, value: String)] = []
        func add(_ name: String, _ value: @autoclosure () -> String) {
            if key == nil || key == name { values.append((name, value())) }
        }
        add("beary_upload_quality", BearyUploadQuality.current.rawValue)
        add("beary_live_photo_autoplay_enabled", BearyLivePhotoAutoplay.isEnabled ? "true" : "false")
        add("beary_auto_fetch_location_enabled", BearyAutoFetch.isLocationEnabled ? "true" : "false")
        add("beary_auto_fetch_weather_enabled", BearyAutoFetch.isWeatherEnabled ? "true" : "false")
        add("beary_app_language", BearyAppLanguage.mode.rawValue)
        add("beary.localNotifications.dailyReminder", BearyLocalNotifications.shared.isEnabled(.dailyReminder) ? "true" : "false")
        add("beary.localNotifications.pastDay", BearyLocalNotifications.shared.isEnabled(.pastDay) ? "true" : "false")
        add("beary.localNotifications.trashExpiry", BearyLocalNotifications.shared.isEnabled(.trashExpiry) ? "true" : "false")
        add("beary_sound_enabled", BearySoundPlayer.isEnabled ? "true" : "false")
        add("beary_haptics_enabled", BearyHaptics.isEnabled ? "true" : "false")
        add("beary_image_layout", BearyImageLayout.current.rawValue)
        add(BearySettingsSyncKeys.themeKey, BearyTheme.mode)
        return values
    }

    /// 分桶键默认值（新账号无桶时重置用，与各偏好未写档口径一致：
    /// 上传原图、实况关、定位开、语言跟随、提醒 dailyReminder 与
    /// trashExpiry 默认开其余关、音效开、振动开、排版横列、主题跟随系统）。
    private static func defaultEntries() -> [(key: String, value: String)] {
        [
            ("beary_upload_quality", BearyUploadQuality.original.rawValue),
            ("beary_live_photo_autoplay_enabled", "false"),
            ("beary_auto_fetch_location_enabled", "true"),
            ("beary_auto_fetch_weather_enabled", "true"),
            ("beary_app_language", BearyAppLanguage.Mode.system.rawValue),
            ("beary.localNotifications.dailyReminder", BearyLocalNotifications.Kind.dailyReminder.defaultEnabled ? "true" : "false"),
            ("beary.localNotifications.pastDay", BearyLocalNotifications.Kind.pastDay.defaultEnabled ? "true" : "false"),
            (BearySettingsSyncKeys.trashExpiryKey, BearyLocalNotifications.Kind.trashExpiry.defaultEnabled ? "true" : "false"),
            ("beary_sound_enabled", "true"),
            ("beary_haptics_enabled", "true"),
            ("beary_image_layout", BearyImageLayout.row.rawValue),
            (BearySettingsSyncKeys.themeKey, "system"),
        ]
    }

    // Serialize the metadata update with the main-thread preference and bucket
    // writes. A second restore must observe the first receipt immediately.
    private func stampMeta(key: String, updatedAtMs: Int64) {
        let ownerAtStamp = bucketOwner
        let session = SessionManager.shared.currentSessionGeneration
        let epoch = SessionManager.shared.currentAuthEpoch
        let write = { [weak self] in
            guard let self, self.bucketOwner == ownerAtStamp,
                  SessionManager.shared.currentSessionGeneration == session,
                  SessionManager.shared.currentAuthEpoch == epoch else { return }
            var meta = Self.loadMeta()
            guard Double(updatedAtMs) > (meta[key] ?? 0) else { return }
            meta[key] = Double(updatedAtMs)
            Self.saveMeta(meta)
        }
        if Thread.isMainThread { write() }
        else { DispatchQueue.main.async(execute: write) }
    }

    private static func nowMs() -> Int64 {
        Int64(Date.nowMs)
    }
}
