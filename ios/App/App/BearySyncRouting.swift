import Foundation

/// 局域网同步开关（局域网同步页，总开关，默认关）。
/// 本机偏好，不同设备各开各的：不记 BearySettingsSync、不调服务端
/// （开关本身不同步；设置同步白名单也不收它）。开后局域网同步页起停
/// BearyLANSync 会话；启动时接线（冷启动/登录后起会话）归路由片。
enum BearyLANSyncEnabled {
    private static let key = "beary_lan_sync_enabled"
    static let didChangeNotification = Notification.Name("bearyLANSyncEnabledDidChange")

    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    static func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        UserDefaults.standard.set(enabled, forKey: key)
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }
}

// ===== LAN sync piece 2: per-round transport selection =====
//
// One rule, decided once per sync round (never per page: switching roads
// mid-round would scramble cursors and the generation guards):
//   WebDAV when it is configured and switched on; else iCloud when the
//   iCloud account is available; else LAN when a paired peer is connected
//   AND the first full sync with that peer has been explicitly confirmed;
//   otherwise local-only (nothing is fetched or pushed this round).
// WebDAV takes the iCloud slot: switching it on pauses iCloud, switching
// it off restores iCloud (the iCloud switch itself is untouched).
// The cloud road (BearyAPI.shared) is dormant — server sync is out
// (Li 2026-12-08) — and is never selected; WebDAV, LAN and iCloud are
// the only roads that go through a BearySyncTransport.
//
// First-sync gate: pairing alone never starts a full sync. The user
// confirms once per peer (markFirstSyncConfirmed, asked by the settings
// page; a user-tapped manual sync also counts as confirmation). The
// confirmation is persisted in UserDefaults — it is a preference, not a
// credential — so it survives restarts; unpairing clears it. Until it is
// confirmed, auto rounds fall back to cloud and LAN stays silent.
//
// LAN run identity: LAN rounds carry their own epoch, separate from the
// cloud authEpoch, so a cloud 401 / logout / account switch never kills an
// in-flight LAN round (and a LAN disconnect never kills a cloud round).
// The epoch only moves on unpair / logout (invalidateLANRuns), which is
// also what drops stale LAN callbacks.
//
// Auto LAN sync: when the peer connects, the router kicks a fresh round
// (dedup guards in BearyEntrySync make the extra kick a no-op when a round
// is already in flight or already synced this launch). Without this, a
// login-time kick would almost always run before the peer finishes
// connecting and the round would silently stay on cloud.

enum BearySyncRouter {

    // MARK: - Pure selection (unit-tested, no I/O)

    /// The road for one round. WebDAV first when it is configured and
    /// switched on, then iCloud when the account is available, then LAN
    /// (needs both a connected peer and an explicitly confirmed first
    /// sync), otherwise local-only. The server road (.cloud) is dormant
    /// and never returned.
    static func selectTransportKind(iCloudAvailable: Bool, lanAvailable: Bool, firstSyncConfirmed: Bool, preferLAN: Bool = false, webdavAvailable: Bool = false, dropboxAvailable: Bool = false) -> BearySyncTransportKind {
        // preferLAN：局域网页手动同步、配对对端刚连上时置真。iCloud
        // 可用就恒选 iCloud 会把 LAN 整路饿死——安卓对端只能走 LAN，
        // 配对了却永远收不到一轮（流程断点 10-2）。普通自动轮次仍
        // WebDAV／iCloud 优先（1.0 默认路）。
        if preferLAN && lanAvailable && firstSyncConfirmed { return .lan }
        if dropboxAvailable { return .dropbox }
        if webdavAvailable { return .webdav }
        if iCloudAvailable { return .iCloud }
        if lanAvailable && firstSyncConfirmed { return .lan }
        return .local
    }

    /// 路线门（本地化批3 A）：草稿／日记本／设置等旁路同步是否允许
    /// 直连 Beary 服务器。只有当前路线确为 Beary 云（.cloud）才放行；
    /// iCloud／WebDAV／Dropbox／LAN／仅本机一律禁止直连——选了非云
    /// 路线，数据（含草稿位置坐标、封面图、设置）不得再经 Beary
    /// 服务器。现行选路永不返回 .cloud（服务器同步已停），故本门
    /// 现行恒拦；将来云路恢复时按已解析路线自动放行，不用改调用方。
    /// 以日记同步已解析的路线为准，未解析（冷启动首轮前）默认
    /// .local fail-closed：宁可这轮不推，也不先把数据发去服务器。
    static func allowsBearyServerSync(kind: BearySyncTransportKind) -> Bool {
        kind == .cloud
    }

    static func allowsBearyServerSync(accountId: Int) -> Bool {
        allowsBearyServerSync(kind: BearyEntrySync.shared.roadKind(for: accountId))
    }

    // MARK: - LAN run identity

    private static let epochLock = NSLock()
    private static var _lanEpoch = 0

    /// Current LAN epoch. LAN run identities capture this at kick; any
    /// invalidation bumps it and their callbacks are dropped.
    static var lanEpoch: Int {
        epochLock.lock()
        defer { epochLock.unlock() }
        return _lanEpoch
    }

    /// Drops every in-flight LAN round: call on unpair and on logout.
    /// The next kick captures the new epoch.
    static func invalidateLANRuns() {
        epochLock.lock()
        _lanEpoch += 1
        epochLock.unlock()
    }

    // MARK: - iCloud run identity

    private static var _iCloudEpoch = 0

    /// Current iCloud epoch. Same shape as the LAN epoch, separate counter:
    /// only an Apple-ID change moves it (see invalidateICloudRuns).
    /// beary 登出不碰它——iCloud 轮次不依赖 beary 登录。
    static var iCloudEpoch: Int {
        epochLock.lock()
        defer { epochLock.unlock() }
        return _iCloudEpoch
    }

    /// Drops every in-flight iCloud round: call only on Apple-ID change
    /// (via the transport's onAccountChange). The next kick captures the
    /// new epoch. beary 登出不调——登出不杀 iCloud 轮次。
    static func invalidateICloudRuns() {
        epochLock.lock()
        _iCloudEpoch += 1
        epochLock.unlock()
    }

    /// The epoch a round of this kind captures for its identity checks.
    /// .cloud keeps the auth epoch (dormant road); .local has no rounds.
    static func epoch(for kind: BearySyncTransportKind) -> Int {
        switch kind {
        case .lan: return lanEpoch
        case .iCloud: return iCloudEpoch
        case .webdav: return webdavEpoch
        case .dropbox: return dropboxEpoch
        default: return BearyAPI.shared.authEpoch
        }
    }

    // MARK: - WebDAV run identity

    private static var _webdavEpoch = 0

    /// Current WebDAV epoch. Same shape as the iCloud epoch, separate
    /// counter: only a config change / disconnect moves it (see
    /// invalidateWebDAVRuns). beary 登出不碰它——WebDAV 轮次不依赖
    /// beary 登录（与 iCloud 同口径）。
    static var webdavEpoch: Int {
        epochLock.lock()
        defer { epochLock.unlock() }
        return _webdavEpoch
    }

    /// Drops every in-flight WebDAV round: call on config change,
    /// switch-off and disconnect. The next kick captures the new epoch.
    /// beary 登出不调——登出不杀 WebDAV 轮次。
    static func invalidateWebDAVRuns() {
        epochLock.lock()
        _webdavEpoch += 1
        epochLock.unlock()
    }

    // MARK: - WebDAV transport lifecycle (one per account)

    private static var webdavTransports: [Int: BearyWebDAVSync] = [:]

    /// The WebDAV transport for this account, creating it when WebDAV is
    /// configured and switched on. Nil otherwise — no probe, no transport
    /// to select. Unlike LAN there is no pairing and no first-sync gate:
    /// the settings page only lets the switch on after a passed connection
    /// test, so a created transport is usable from the first kick.
    /// WebDAV has no listener to start and nothing to stop: dropping it
    /// just forgets the instance.
    static func webdavTransport(for accountId: Int) -> BearyWebDAVSync? {
        transportLock.lock()
        if let existing = webdavTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        guard BearyWebDAVEnabled.isEnabled, BearyWebDAVSettings.load() != nil else {
            return nil
        }
        let transport = BearyWebDAVSync(accountId: accountId)
        transportLock.lock()
        if let raced = webdavTransports[accountId] {
            transportLock.unlock()
            return raced
        }
        webdavTransports[accountId] = transport
        transportLock.unlock()
        return transport
    }

    /// Drops the cached WebDAV transport (config change / disconnect path).
    /// The next kick recreates it. beary 登出不调——WebDAV 不依赖 beary 登录。
    static func dropWebDAVTransport(for accountId: Int) {
        transportLock.lock()
        webdavTransports.removeValue(forKey: accountId)
        transportLock.unlock()
    }

    // MARK: - Dropbox run identity + transport lifecycle

    private static var _dropboxEpoch = 0

    static var dropboxEpoch: Int {
        epochLock.lock()
        defer { epochLock.unlock() }
        return _dropboxEpoch
    }

    /// Drops every in-flight Dropbox round: call on connect/disconnect
    /// and switch-off. beary 登出不调——Dropbox 不依赖 beary 登录。
    static func invalidateDropboxRuns() {
        epochLock.lock()
        _dropboxEpoch += 1
        epochLock.unlock()
    }

    private static var dropboxTransports: [Int: BearyWebDAVSync] = [:]

    /// The Dropbox transport for this account (file-sync engine with
    /// backend=.dropbox), creating it when connected and switched on.
    static func dropboxTransport(for accountId: Int) -> BearyWebDAVSync? {
        transportLock.lock()
        if let existing = dropboxTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        guard BearyDropboxEnabled.isEnabled, BearyDropboxAccount.isConnected else {
            return nil
        }
        let transport = BearyWebDAVSync(accountId: accountId, backend: .dropbox)
        transportLock.lock()
        if let raced = dropboxTransports[accountId] {
            transportLock.unlock()
            return raced
        }
        dropboxTransports[accountId] = transport
        transportLock.unlock()
        return transport
    }

    static func dropDropboxTransport(for accountId: Int) {
        transportLock.lock()
        dropboxTransports.removeValue(forKey: accountId)
        transportLock.unlock()
    }

    // MARK: - LAN transport lifecycle (one per account)

    private static let transportLock = NSLock()
    private static var lanTransports: [Int: BearyLANSync] = [:]

    /// The LAN transport for this account, creating and starting it when the
    /// account has at least one pairing. Nil when nothing is paired — no
    /// listener, no browsing, no transport to select.
    /// Starts the listener + browser on first creation; when the peer
    /// connects, a fresh round is kicked (see the header note).
    static func lanTransport(for accountId: Int) -> BearyLANSync? {
        // 开关关了就真停：不建、不起监听/浏览，已建的也停掉丢弃
        // （流程断点 10-3；旧实现只查配对记录，关开关后仍可被发现、
        // 仍自动同步）。
        guard BearyLANSyncEnabled.isEnabled else {
            stopLANTransport(for: accountId)
            return nil
        }
        transportLock.lock()
        if let existing = lanTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        guard !BearyLANPairingManager.shared.pairedDevices(accountId: accountId).isEmpty else {
            return nil
        }
        let transport = BearyLANSync(
            accountId: accountId,
            peerServer: BearyLANLocalStoreServer(accountId: accountId),
            pairingManager: BearyLANPairingManager.shared
        )
        transport.onAvailabilityChanged = { available in
            guard available else { return }
            DispatchQueue.main.async {
                // 对端连上即跑一轮 LAN（强制、优先 LAN）：两个 App 都开
                // 时自动同步的口径；iCloud 可用时普通 kick 恒走 iCloud，
                // 不强制 LAN 对端永远等不到（流程断点 10-2）。
                // 对端刚连上：先把只留本机篇在对端留下的副本删掉
                // （转换时对端离线没删成的），再跑同步轮次。
                BearyDeviceOnlyRemotePurge.retryPending(accountId: accountId, includeServer: false)
                BearyTombstonePropagation.retryPending(accountId: accountId)
                BearyEntrySync.shared.kickForCurrentUser(preferLAN: true, force: true)
            }
        }
        transportLock.lock()
        if let raced = lanTransports[accountId] {
            // Another thread created one first: keep the stored instance,
            // stop the duplicate (it never served a round).
            transportLock.unlock()
            transport.stop()
            return raced
        }
        lanTransports[accountId] = transport
        transportLock.unlock()
        transport.start()
        return transport
    }

    /// Stops and drops the cached LAN transport (logout / unpair of the last
    /// peer). The next kick recreates it if pairings remain.
    static func stopLANTransport(for accountId: Int) {
        transportLock.lock()
        let transport = lanTransports.removeValue(forKey: accountId)
        transportLock.unlock()
        transport?.stop()
    }

    /// Stops every cached LAN transport (logout path).
    static func stopAllLANTransports() {
        transportLock.lock()
        let transports = Array(lanTransports.values)
        lanTransports.removeAll()
        transportLock.unlock()
        for transport in transports {
            transport.stop()
        }
    }

    // MARK: - iCloud transport lifecycle (one per account)

    private static var iCloudTransports: [Int: BearyCloudKitSync] = [:]

    /// iCloud 探针变可用时的补踢钩子（设置腿注册，见上）。
    static var onICloudBecameAvailable: (() -> Void)?

    /// The iCloud transport for this account, creating it when iCloud sync
    /// is enabled. Nil when the user turned iCloud sync off (the kill
    /// switch in BearyCloudKitSync.isEnabled). Unlike LAN there is no
    /// pairing and no first-sync gate: iCloud is the 1.0 default road
    /// (Li 2026-12-09), so the transport exists from the first kick and
    /// its availability probe decides whether a round can run.
    /// The probe starts on first creation; when it flips to available, a
    /// fresh round is kicked (same shape as the LAN hook).
    static func iCloudTransport(for accountId: Int) -> BearyCloudKitSync? {
        // 开关检查前置于缓存命中：关掉后直达调用也拿不到旧 transport，
        // 顺手丢弃缓存停引擎（同步页关开关另有 dropAll 兜底）。
        guard BearyCloudKitSync.isEnabled else {
            dropICloudTransport(for: accountId)
            return nil
        }
        transportLock.lock()
        if let existing = iCloudTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        let transport = BearyCloudKitSync(accountId: accountId)
        transport.onAvailabilityChanged = { available in
            guard available else { return }
            DispatchQueue.main.async {
                BearyDeviceOnlyRemotePurge.retryPending(accountId: accountId, includeServer: false)
                BearyTombstonePropagation.retryPending(accountId: accountId)
                BearyEntrySync.shared.kickForCurrentUser()
                // 设置腿同理：探针未就绪时 kick 选不到 iCloud 路，
                // 变可用时经钩子补踢一轮（分片第一片）。钩子由
                // BearySettingsSync 注册——本文件在测试 target 里，
                // 不能直引用只在 App target 的设置同步文件。
                BearySyncRouter.onICloudBecameAvailable?()
            }
        }
        transport.onAccountChange = {
            // Apple ID 变了：在途 iCloud 轮次作废，丢弃本 transport，
            // 下一轮 kick 重建（新账号的全量拉起）。
            invalidateICloudRuns()
            dropICloudTransport(for: accountId)
        }
        transportLock.lock()
        if let raced = iCloudTransports[accountId] {
            // Another thread created one first: keep the stored instance,
            // stop the duplicate (it never served a round).
            transportLock.unlock()
            transport.stop()
            return raced
        }
        iCloudTransports[accountId] = transport
        transportLock.unlock()
        transport.refreshAvailability()
        return transport
    }

    /// Stops and drops the cached iCloud transport (Apple-ID change path).
    /// The next kick recreates it. beary 登出不调——iCloud 不依赖 beary 登录。
    static func dropICloudTransport(for accountId: Int) {
        transportLock.lock()
        let transport = iCloudTransports.removeValue(forKey: accountId)
        transportLock.unlock()
        transport?.stop()
    }

    /// Stops every cached iCloud transport (同步页关 iCloud 开关时调：
    /// 开关是全局偏好、不分账号，全部缓存一并停，不留后台引擎）。
    static func dropAllICloudTransports() {
        transportLock.lock()
        let transports = Array(iCloudTransports.values)
        iCloudTransports.removeAll()
        transportLock.unlock()
        for transport in transports {
            transport.stop()
        }
    }

    // MARK: - Pairing revocation

    /// Called when a pairing is removed: in-flight LAN rounds die at once,
    /// a live socket to the revoked peer is closed now (not when it happens
    /// to drop), and the transport stops entirely when no pairings remain.
    static func notePairingRevoked(accountId: Int, peerDeviceId: String) {
        invalidateLANRuns()
        transportLock.lock()
        let transport = lanTransports[accountId]
        transportLock.unlock()
        guard let transport else { return }
        if transport.connectedPeerDeviceId == peerDeviceId {
            transport.disconnectCurrentPeer()
        }
        if BearyLANPairingManager.shared.pairedDevices(accountId: accountId).isEmpty {
            stopLANTransport(for: accountId)
        }
    }

    // 媒体迁移片6：lan 条目重发服务器的调和路已删（.cloud 路永不
    // 选、钩子永不触发，整路是死代码）；lan 条目留在本地、照常
    // 随 iCloud／局域网／WebDAV 同步，不再回服务器。
}

// MARK: - 只留本机远端副本删除

/// 「只留在这台手机」打开时，把这篇在各条已生效同步路上的已有副本
/// 删掉：iCloud 删 CKRecord、WebDAV 删 entries／trash 文件、局域网
/// 对端删帖并彻底删、服务端删篇并彻底删。只设本地标记不删远端，
/// 其他设备照常看得到、对端改了还会合并回来，开关承诺落空。
///
/// 每条路都是 deleteEntry（进回收站）＋ purgeTrash（彻底删）两步：
/// 只删第一步，回收站副本里仍有完整正文。每步的 notFound 算成功
/// （目标态已达成：那条路上本就没有这篇）。
///
/// 删不掉的路记进 pending 表（UserDefaults，按账号），隐私页明说
/// 哪条路上还有副本并给重试；局域网对端连上／iCloud 变可用时自动
/// 重试，iCloud／WebDAV 同步轮次另有兜底删除。关闭只留本机时
/// cancel 掉 pending，免得重新同步上去的副本又被删。
enum BearyDeviceOnlyRemotePurge {

    enum Road: String {
        case iCloud
        case webdav
        case dropbox
        case lan
        case server
    }

    private static let lock = NSLock()
    private static var inFlight: Set<String> = []
    /// 每篇的代次：cancel 时 +1，在途 attempt 发现代次变了即停手
    /// 且不回写 pending（关闭只留本机后不能继续删重新同步的副本；
    /// 关后立刻再开时 purge 重记的 pending 也不能被旧 attempt 覆盖）。
    private static var generations: [String: Int] = [:]

    private static func pendingKey(accountId: Int) -> String {
        "beary.deviceOnly.pendingRemotePurge.\(accountId)"
    }

    private static func loadPending(accountId: Int) -> [String: [String]] {
        UserDefaults.standard.dictionary(forKey: pendingKey(accountId: accountId)) as? [String: [String]] ?? [:]
    }

    private static func savePending(accountId: Int, _ pending: [String: [String]]) {
        if pending.isEmpty {
            UserDefaults.standard.removeObject(forKey: pendingKey(accountId: accountId))
        } else {
            UserDefaults.standard.set(pending, forKey: pendingKey(accountId: accountId))
        }
    }

    /// 某篇还没删掉副本的路（隐私页明说＋重试用）。
    static func pendingRoads(entryId: String, accountId: Int) -> [Road] {
        lock.lock()
        defer { lock.unlock() }
        return (loadPending(accountId: accountId)[entryId] ?? []).compactMap { Road(rawValue: $0) }
    }

    /// 关闭只留本机时取消待删：这篇将重新同步，旧 pending 不能再删。
    static func cancel(entryId: String, accountId: Int) {
        lock.lock()
        defer { lock.unlock() }
        let flightKey = "\(accountId)|\(entryId)"
        generations[flightKey, default: 0] += 1
        var pending = loadPending(accountId: accountId)
        pending.removeValue(forKey: entryId)
        savePending(accountId: accountId, pending)
    }

    private static func generation(flightKey: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return generations[flightKey] ?? 0
    }

    /// 已生效（可能留有副本）的路：iCloud 看账号 token（开关关了也
    /// 删——副本可能在关开关前同步上去的）；WebDAV 看是否配过；
    /// 局域网看是否有配对对端；服务端由调用方按登录态决定。
    private static func applicableRoads(accountId: Int, includeServer: Bool) -> [Road] {
        var roads: [Road] = []
        if FileManager.default.ubiquityIdentityToken != nil { roads.append(.iCloud) }
        if BearyWebDAVSettings.load() != nil { roads.append(.webdav) }
        if BearyDropboxAccount.isConnected { roads.append(.dropbox) }
        if !BearyLANPairingManager.shared.pairedDevices(accountId: accountId).isEmpty { roads.append(.lan) }
        if includeServer { roads.append(.server) }
        return roads
    }

    /// 打开只留本机时调用：对每条已生效的路发删除，删不掉的记
    /// pending 并经 completion 回报剩余的路。
    static func purge(entryId: String, accountId: Int, includeServer: Bool,
                      completion: (([Road]) -> Void)? = nil) {
        let roads = applicableRoads(accountId: accountId, includeServer: includeServer)
        lock.lock()
        var pending = loadPending(accountId: accountId)
        let merged = Array(Set((pending[entryId] ?? []) + roads.map { $0.rawValue }))
        pending[entryId] = merged
        savePending(accountId: accountId, pending)
        lock.unlock()
        attempt(entryId: entryId, accountId: accountId,
                roads: merged.compactMap { Road(rawValue: $0) },
                includeServer: includeServer, completion: completion)
    }

    /// 重试全部 pending（对端连上／iCloud 变可用／隐私页打开时）。
    /// includeServer 为 false 时服务端路保留 pending、不尝试
    /// （路由层回调不知道登录态，服务端路留给隐私页重试）。
    static func retryPending(accountId: Int, includeServer: Bool) {
        lock.lock()
        let pending = loadPending(accountId: accountId)
        lock.unlock()
        for (entryId, roadNames) in pending {
            attempt(entryId: entryId, accountId: accountId,
                    roads: roadNames.compactMap { Road(rawValue: $0) },
                    includeServer: includeServer, completion: nil)
        }
    }

    private static func attempt(entryId: String, accountId: Int, roads: [Road],
                                includeServer: Bool, completion: (([Road]) -> Void)?) {
        // 本机这篇已明确不是只留本机（关了开关）：取消待删，别把
        // 重新同步上去的副本删掉。篇已不在日记里（删进回收站／
        // 彻底删除）时仍删远端——删除意图不变。
        if let stored = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])?
            .first(where: { $0.id == entryId }), !stored.isDeviceOnly {
            cancel(entryId: entryId, accountId: accountId)
            completion?([])
            return
        }
        let flightKey = "\(accountId)|\(entryId)"
        lock.lock()
        if inFlight.contains(flightKey) {
            lock.unlock()
            completion?(pendingRoads(entryId: entryId, accountId: accountId))
            return
        }
        inFlight.insert(flightKey)
        let flightGeneration = generations[flightKey] ?? 0
        lock.unlock()
        let toTry = roads.filter { $0 != .server || includeServer }
        let kept = roads.filter { $0 == .server && !includeServer }
        attemptNext(entryId: entryId, accountId: accountId, roads: toTry, remaining: kept,
                    flightKey: flightKey, flightGeneration: flightGeneration) { remaining in
            lock.lock()
            inFlight.remove(flightKey)
            // 代次变了（中途 cancel）：不回写 pending——cancel 已清、
            // 或关后重开的 purge 已重记，都不能被本次旧 attempt 覆盖。
            if (generations[flightKey] ?? 0) == flightGeneration {
                var pending = loadPending(accountId: accountId)
                if remaining.isEmpty {
                    pending.removeValue(forKey: entryId)
                } else {
                    pending[entryId] = remaining.map { $0.rawValue }
                }
                savePending(accountId: accountId, pending)
            }
            lock.unlock()
            completion?(remaining)
        }
    }

    private static func attemptNext(entryId: String, accountId: Int, roads: [Road],
                                    remaining: [Road], flightKey: String, flightGeneration: Int,
                                    completion: @escaping ([Road]) -> Void) {
        guard let road = roads.first,
              generation(flightKey: flightKey) == flightGeneration else {
            completion(remaining + roads)
            return
        }
        purgeOnRoad(road, entryId: entryId, accountId: accountId) { success in
            attemptNext(entryId: entryId, accountId: accountId,
                        roads: Array(roads.dropFirst()),
                        remaining: success ? remaining : remaining + [road],
                        flightKey: flightKey, flightGeneration: flightGeneration,
                        completion: completion)
        }
    }

    private static func purgeOnRoad(_ road: Road, entryId: String, accountId: Int,
                                    completion: @escaping (Bool) -> Void) {
        switch road {
        case .iCloud:
            let transport = BearySyncRouter.iCloudTransport(for: accountId)
                ?? BearyCloudKitSync(accountId: accountId)
            deleteThenPurge(transport: transport, entryId: entryId, completion: completion)
        case .webdav:
            let transport = BearySyncRouter.webdavTransport(for: accountId)
                ?? BearyWebDAVSync(accountId: accountId)
            deleteThenPurge(transport: transport, entryId: entryId, completion: completion)
        case .dropbox:
            let transport = BearySyncRouter.dropboxTransport(for: accountId)
                ?? BearyWebDAVSync(accountId: accountId, backend: .dropbox)
            deleteThenPurge(transport: transport, entryId: entryId, completion: completion)
        case .lan:
            // 对端没连上（或局域网开关关着）删不了：记 pending，
            // 对端连上时路由层回调自动重试，隐私页也明说。
            guard let transport = BearySyncRouter.lanTransport(for: accountId),
                  transport.isAvailable else {
                completion(false)
                return
            }
            deleteThenPurge(transport: transport, entryId: entryId, completion: completion)
        case .server:
            BearyAPI.shared.deleteEntry(id: entryId) { result in
                switch result {
                case .success, .failure(.notFound):
                    BearyAPI.shared.purgeTrash(id: entryId) { purgeResult in
                        switch purgeResult {
                        case .success, .failure(.notFound): completion(true)
                        case .failure: completion(false)
                        }
                    }
                case .failure:
                    completion(false)
                }
            }
        }
    }

    private static func deleteThenPurge(transport: BearySyncTransport, entryId: String,
                                        completion: @escaping (Bool) -> Void) {
        transport.deleteEntry(id: entryId) { result in
            switch result {
            case .success, .failure(.notFound):
                transport.purgeTrash(id: entryId) { purgeResult in
                    switch purgeResult {
                    case .success, .failure(.notFound): completion(true)
                    case .failure: completion(false)
                    }
                }
            case .failure:
                completion(false)
            }
        }
    }
}

// MARK: - 本地墓碑传播（批1止血支3）

/// 删除／恢复／彻底删除统一本地先行：先写本地墓碑（回收站桶＋
/// 日文件摘篇，恢复反之，彻底删除清桶＋purge 墓碑记录），本地
/// 即唯一真相；传播随后——iCloud／WebDAV 靠同步轮次推阶段从
/// 本地态重新导出（每轮重试、被杀不丢），局域网靠显式 op
/// （对端离线时待办留表、连上重试）＋对端拉取 finalize。
/// 服务端不再参与：旧 PendingDelete 续传已废，遗留记录启动时
/// 迁移成本地墓碑（见 migrateLegacyPendingDeletes）。
enum BearyTombstonePropagation {

    /// 回收站保留天数口径（免费 30／Plus 90）：本文件编进单测
    /// target、BearyPlusGate 不在该 target 里，门控判断由 App
    /// 侧启动时注入（SceneDelegate）。未注入前旧记录迁移直接
    /// 跳过（旧文件留着、注入后的下一次重试再迁），不按免费档
    /// 猜天数——猜错会把 Plus 的 90 天快照写成 30 天且不可逆。
    static var trashRetentionDaysProvider: (() -> Int)?

    // MARK: 本地墓碑写（调用方投同步串行队列后同步执行）

    /// 删除墓碑：先入回收站（带完整快照，恢复靠它还原全字段；
    /// 入桶时日文件还在，prependDeleted 能读到本机真实标记），
    /// 再摘日文件。任一步失败整笔回滚（篇回日文件、桶条目清掉），
    /// 调用方据 false 回滚界面——界面与落盘永远一致。
    static func writeDeleteTombstone(accountId: Int, entry: Entry, retentionDays: Int) -> Bool {
        guard let entryId = entry.id, !entryId.isEmpty else { return false }
        let trashed = BearyTrashSyncStore.prependDeleted(
            accountId: accountId, entry: entry, retentionDays: retentionDays,
            createBucketIfMissing: true, forceLocalSnapshot: true)
        let removed = trashed && BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId)
        guard trashed && removed else {
            _ = BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry)
            _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId)
            return false
        }
        return true
    }

    /// 恢复：先把篇写回日文件，再清回收站条目。清桶失败整笔
    /// 回滚（摘篇、条目留桶），不留「活篇＋回收站条目」双份态。
    static func writeRestore(accountId: Int, entry: Entry) -> Bool {
        guard let entryId = entry.id, !entryId.isEmpty else { return false }
        guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else { return false }
        guard BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId) else {
            _ = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId)
            return false
        }
        return true
    }

    /// 彻底删除：先记 purge 墓碑（拦复活＋各路推阶段删远端副本），
    /// 再清回收站条目。清桶失败回滚 purge 记录（条目还在桶里，
    /// 用户可再点彻底删除），不留「条目在桶但被墓碑拦」的怪态。
    static func writePurge(accountId: Int, entryId: String) -> Bool {
        guard !entryId.isEmpty else { return false }
        let prior = BearyTombstoneStore.records(accountId: accountId)[entryId]
        BearyTombstoneStore.record(.purge, entryId: entryId, accountId: accountId)
        guard BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId) else {
            BearyTombstoneStore.remove(entryId: entryId, accountId: accountId)
            if let prior, prior != .purge {
                BearyTombstoneStore.record(prior, entryId: entryId, accountId: accountId)
            }
            return false
        }
        return true
    }

    // MARK: 意图登记＋传播触发

    /// 删除落盘成功后登记传播。propagate 为 false（只留本机／
    /// 本地独有篇从未出境）时只清旧待办、不触发同步轮次。
    static func noteDeleted(entryId: String, accountId: Int, propagate: Bool) {
        if propagate {
            BearyTombstoneStore.record(.delete, entryId: entryId, accountId: accountId)
            propagatePending(accountId: accountId)
        } else {
            BearyTombstoneStore.clear(.restore, entryId: entryId, accountId: accountId)
        }
    }

    static func noteRestored(entryId: String, accountId: Int, propagate: Bool) {
        if propagate {
            BearyTombstoneStore.record(.restore, entryId: entryId, accountId: accountId)
            propagatePending(accountId: accountId)
        } else {
            BearyTombstoneStore.clear(.delete, entryId: entryId, accountId: accountId)
        }
    }

    static func notePurged(entryId: String, accountId: Int, propagate: Bool) {
        if propagate {
            propagatePending(accountId: accountId)
        }
    }

    /// 传播一轮：强制同步轮次（iCloud／WebDAV 推阶段从本地墓碑
    /// 导出待删／待推，失败下轮重试）＋局域网显式 op。只对当前
    /// 账号触发轮次；旧账号待办留表，登录该账号时重试。
    static func propagatePending(accountId: Int) {
        let currentId = SessionManager.shared.currentUser?.id ?? SessionManager.localAccountId
        guard accountId == currentId else { return }
        BearyEntrySync.shared.kickForCurrentUser(force: true)
        attemptLANPending(accountId: accountId)
    }

    /// 启动／回前台／对端连上／iCloud 变可用时重试全部待办，
    /// 并迁移旧服务端 PendingDelete 遗留记录。
    static func retryPending(accountId: Int, cleanup: ((String) -> Void)? = nil) {
        migrateLegacyPendingDeletes(accountId: accountId, cleanup: cleanup)
        propagatePending(accountId: accountId)
    }

    // MARK: 局域网显式 op

    private static let flightLock = NSLock()
    private static var lanInFlight: Set<Int> = []
    /// purge 墓碑永久保留，局域网 op 确认成功后本启动不再重发
    /// （对端副本已删，重复发只是浪费；对端拉取 finalize 兜底）；
    /// 失败不记，下次触发继续重试。
    private static var lanPurgeAttempted: Set<String> = []

    private static func attemptLANPending(accountId: Int) {
        let records = BearyTombstoneStore.records(accountId: accountId)
        guard !records.isEmpty else { return }
        // 无配对对端：delete 待办无处可发，清掉（回收站桶本身
        // 仍是墓碑，日后配对新对端靠对端拉取传播）；restore／
        // purge 记录保留（收尾保留与拦复活还要靠它们）。
        guard !BearyLANPairingManager.shared.pairedDevices(accountId: accountId).isEmpty else {
            for (entryId, kind) in records where kind == .delete {
                BearyTombstoneStore.clear(.delete, entryId: entryId, accountId: accountId)
            }
            return
        }
        guard let transport = BearySyncRouter.lanTransport(for: accountId),
              transport.isAvailable else { return }
        flightLock.lock()
        guard !lanInFlight.contains(accountId) else {
            flightLock.unlock()
            return
        }
        lanInFlight.insert(accountId)
        flightLock.unlock()
        let pending = records.filter { entryId, kind in
            kind != .purge || !lanPurgeAttempted.contains("\(accountId)|\(entryId)")
        }
        attemptLANNext(Array(pending), accountId: accountId, transport: transport) {
            flightLock.lock()
            lanInFlight.remove(accountId)
            flightLock.unlock()
        }
    }

    private static func attemptLANNext(_ pending: [(String, BearyTombstoneStore.Kind)],
                                       accountId: Int, transport: BearySyncTransport,
                                       completion: @escaping () -> Void) {
        guard let (entryId, kind) = pending.first else {
            completion()
            return
        }
        let rest = Array(pending.dropFirst())
        let next: (Bool) -> Void = { confirmed in
            if confirmed {
                BearyTombstoneStore.clear(kind, entryId: entryId, accountId: accountId)
            }
            attemptLANNext(rest, accountId: accountId, transport: transport, completion: completion)
        }
        switch kind {
        case .delete:
            transport.deleteEntry(id: entryId) { result in
                next(Self.isConfirmed(result))
            }
        case .restore:
            transport.restoreTrash(id: entryId) { result in
                next(Self.isConfirmed(result))
            }
        case .purge:
            // 对端可能还留着活篇（删除没传播到就彻底删除了）：
            // 先删活篇再清回收站，两步都确认才算完成；确认后才记
            // 本启动已试（purge 记录不清、不记会每轮重发），失败
            // 不记，下次回前台／对端连上继续重试。
            transport.deleteEntry(id: entryId) { deleteResult in
                guard Self.isConfirmed(deleteResult) else {
                    next(false)
                    return
                }
                transport.purgeTrash(id: entryId) { purgeResult in
                    let confirmed = Self.isConfirmed(purgeResult)
                    if confirmed {
                        flightLock.lock()
                        lanPurgeAttempted.insert("\(accountId)|\(entryId)")
                        flightLock.unlock()
                    }
                    next(confirmed)
                }
            }
        }
    }

    /// 成功或对端查无此篇（404）都算目标态达成。
    private static func isConfirmed(_ result: Result<Void, APIError>) -> Bool {
        switch result {
        case .success, .failure(.notFound):
            return true
        case .failure:
            return false
        }
    }

    // MARK: 旧服务端 PendingDelete 迁移

    private struct LegacyPendingDelete: Decodable {
        var entryId: String
        var accountId: Int
    }

    /// 旧版在途删除记录（beary_pending_delete_<账号>.json）迁移：
    /// 删除意图不变——篇还在日文件里就补写本地墓碑（入桶＋摘篇），
    /// 已在回收站就只登记传播；两处都没有记 purge 墓碑拦复活。
    /// 迁移完删旧文件，之后再无服务端续传。
    private static func migrateLegacyPendingDeletes(accountId: Int, cleanup: ((String) -> Void)?) {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("beary_pending_delete_\(accountId).json")
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([LegacyPendingDelete].self, from: data),
              !records.isEmpty else { return }
        guard let trashRetentionDaysProvider else { return }
        let retentionDays = trashRetentionDaysProvider()
        BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
            // 任一条没迁移成（墓碑写盘失败／账号对不上）就留旧
            // 文件，下次启动／回前台再迁——删文件等于丢删除意图。
            var allMigrated = true
            for record in records {
                guard record.accountId == accountId else {
                    allMigrated = false
                    continue
                }
                let entryId = record.entryId
                if let entry = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])?
                    .first(where: { $0.id == entryId }) {
                    guard writeDeleteTombstone(accountId: accountId, entry: entry, retentionDays: retentionDays) else {
                        allMigrated = false
                        continue
                    }
                    BearyTombstoneStore.record(.delete, entryId: entryId, accountId: accountId)
                } else if (BearyTrashSyncStore.loadAll(accountId: accountId) ?? []).contains(where: { $0.id == entryId }) {
                    BearyTombstoneStore.record(.delete, entryId: entryId, accountId: accountId)
                } else {
                    BearyTombstoneStore.record(.purge, entryId: entryId, accountId: accountId)
                }
                DispatchQueue.main.async { cleanup?(entryId) }
            }
            if allMigrated {
                try? FileManager.default.removeItem(at: url)
            }
            DispatchQueue.main.async {
                propagatePending(accountId: accountId)
            }
        }
    }
}
