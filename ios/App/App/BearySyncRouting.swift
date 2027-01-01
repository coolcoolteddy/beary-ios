import Foundation
import Security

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
        BearySyncRouter.invalidateLANRuns()
        if !enabled { BearySyncRouter.stopAllLANTransports() }
        BearyBroadcast.post(name: didChangeNotification, object: nil)
    }
}

// ===== LAN sync piece 2: per-round transport selection =====
//
// One rule, decided once per sync round (never per page: switching roads
// mid-round would scramble cursors and the generation guards):
//   LAN when preferLAN is set (manual LAN sync / peer just connected),
//   a paired peer is connected AND the first full sync with that peer
//   has been explicitly confirmed; else iCloud when the iCloud account
//   is available; else LAN under the same pairing + confirmation gate;
//   otherwise local-only (nothing is fetched or pushed this round).
// The cloud road (BearyAPI.shared) is dormant — server sync is out
// (Li 2026-12-08) — and is never selected; iCloud and LAN are the only
// roads that go through a BearySyncTransport.
//
// First-sync gate: pairing alone never starts a full sync. The user
// confirms once per peer (markFirstSyncConfirmed, asked by the settings
// page; a user-tapped manual sync also counts as confirmation). The
// confirmation is persisted in UserDefaults — it is a preference, not a
// credential — so it survives restarts; unpairing clears it. Until it is
// confirmed, LAN stays silent and rounds use iCloud or stay local.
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
// connecting and the round would silently stay on iCloud.

enum BearySyncRouter {

    // MARK: - Pure selection (unit-tested, no I/O)

    /// The road for one round. iCloud when the account is available, then LAN
    /// (needs both a connected peer and an explicitly confirmed first
    /// sync), otherwise local-only. The server road (.cloud) is dormant
    /// and never returned.
    static func selectTransportKind(iCloudAvailable: Bool, lanAvailable: Bool, firstSyncConfirmed: Bool, preferLAN: Bool = false) -> BearySyncTransportKind {
        // preferLAN：局域网页手动同步、配对对端刚连上时置真。iCloud
        // 可用就恒选 iCloud 会把 LAN 整路饿死——安卓对端只能走 LAN，
        // 配对了却永远收不到一轮（流程断点 10-2）。普通自动轮次仍
        // iCloud 优先（默认路）。
        if preferLAN && lanAvailable && firstSyncConfirmed { return .lan }
        if iCloudAvailable { return .iCloud }
        if lanAvailable && firstSyncConfirmed { return .lan }
        return .local
    }

    /// 路线门（本地化批3 A）：草稿／日记本／设置等旁路同步是否允许
    /// 直连 Beary 服务器。只有当前路线确为 Beary 云（.cloud）才放行；
    /// iCloud／LAN／仅本机一律禁止直连——选了非云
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
        BearyEntrySync.shared.queue.async {
            BearyEntrySync.shared.retireInvalidManualFallback()
        }
    }

    static func matchesRefetchOwner(accountId: Int, epoch: Int) -> Bool {
        SessionManager.shared.currentUser?.id == accountId && BearyAPI.shared.authAccountId == accountId
            && SessionManager.shared.currentAuthEpoch == epoch
    }

    // Final refetch rename only. Never resolve a transport or read an epoch under this lock.
    static func withRefetchEpochs(lan: Int, cloud: Int, commit: () -> Bool) -> Bool {
        guard epochLock.try() else { return false }
        defer { epochLock.unlock() }
        guard _lanEpoch == lan, _iCloudEpoch == cloud else { return false }
        return commit()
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

    /// A short photo-cache publication may only linearize in the same
    /// epoch as its authorized pull. Never wait for this lock while owning
    /// the media lock; contention simply leaves recovery pending.
    static func withPhotoRecoveryEpoch(_ expected: Int, commit: () -> Bool) -> Bool {
        guard epochLock.try() else { return false }
        defer { epochLock.unlock() }
        guard _iCloudEpoch == expected else { return false }
        return commit()
    }

    /// Setting the enable flag and the recovery gate use the same exclusion.
    /// Existing explicit epoch bumps retain their current lifecycle behavior.
    static func withICloudEnabledMutation(_ mutation: () -> Bool) -> Bool {
        epochLock.lock()
        defer { epochLock.unlock() }
        guard mutation() else { return false }
        _iCloudEpoch += 1
        return true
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
        case .webDAV: return BearyDAVTransport.epoch
        case .lan: return lanEpoch
        case .iCloud: return iCloudEpoch
        default: return BearyAPI.shared.authEpoch
        }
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
        let creationEpoch = lanEpoch
        let transport = BearyLANSync(
            accountId: accountId,
            peerServer: BearyLANLocalStoreServer(accountId: accountId),
            pairingManager: BearyLANPairingManager.shared,
            requiresEnabledPreference: true
        )
        transport.onAvailabilityChanged = { [weak transport] available in
            guard available else { return }
            DispatchQueue.main.async {
                guard transport?.isLifecycleActive == true else { return }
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
        guard BearyLANSyncEnabled.isEnabled, creationEpoch == lanEpoch else {
            transportLock.unlock()
            transport.stop()
            return nil
        }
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
        if let existing = iCloudTransports[accountId], existing.lifecycle?.isActive == true {
            transportLock.unlock()
            // 不可用时顺手重探（探针内节流）：离线／账号刚恢复时
            // 不必等 transport 重建才发现 iCloud 回来了；指纹门
            // 待确认时不重探，确认弹窗已挂着等用户选（D22）。
            if !existing.isAvailable && !BearyICloudAccountGate.isPending {
                existing.refreshAvailability()
            }
            return existing
        }
        let stale = iCloudTransports.removeValue(forKey: accountId)
        transportLock.unlock()
        stale?.stop()
        let creationEpoch = iCloudEpoch
        let transport = BearyCloudKitSync(accountId: accountId)
        transport.onAvailabilityChanged = { [weak transport] available in
            guard available else { return }
            DispatchQueue.main.async {
                guard transport?.isLifecycleActive == true else { return }
                BearyDeviceOnlyRemotePurge.retryPending(accountId: accountId, includeServer: false)
                BearyTombstonePropagation.retryPending(accountId: accountId)
                BearyEntrySync.shared.kickForCurrentUser()
            }
        }
        transport.onAccountChange = { [weak transport] in
            transportLock.lock()
            guard let transport, iCloudTransports[accountId] === transport else {
                transportLock.unlock()
                return
            }
            iCloudTransports.removeValue(forKey: accountId)
            invalidateICloudRuns()
            transportLock.unlock()
            transport.stop()
        }
        transportLock.lock()
        guard BearyCloudKitSync.isEnabled, creationEpoch == iCloudEpoch else {
            transportLock.unlock()
            transport.stop()
            return nil
        }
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

    /// Loader feedback must not construct a transport, kick a sync or scan
    /// the mirror. Only the already known exact photo-slot index is marked.
    static func notePhotoCacheMiss(key: String) {
        let transports = transportLock.withLock { Array(iCloudTransports.values) }
        for transport in transports { transport.noteScannedPhotoMiss(key: key) }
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

/// Side-leg data commit identity is independent of status/watchdog run IDs.
/// Capture before queueing work; validate before network initiation and again
/// inside every actual write callback.
struct BearyTransportCommitIdentity {
    let accountId: Int
    let kind: BearySyncTransportKind
    let routeEpoch: Int
    let authEpoch: Int
    let purgeGeneration: Int
    private let transportId: ObjectIdentifier?

    init(accountId: Int, transport: BearySyncTransport) {
        self.init(accountId: accountId, kind: transport.transportKind,
                  routeEpoch: BearySyncRouter.epoch(for: transport.transportKind),
                  authEpoch: BearyAPI.shared.authEpoch,
                  purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                  transportId: ObjectIdentifier(transport))
    }

    init(accountId: Int, kind: BearySyncTransportKind, routeEpoch: Int,
         authEpoch: Int, purgeGeneration: Int, transportId: ObjectIdentifier? = nil) {
        self.accountId = accountId
        self.kind = kind
        self.routeEpoch = routeEpoch
        self.authEpoch = authEpoch
        self.purgeGeneration = purgeGeneration
        self.transportId = transportId
    }

    static func captureLANPeer(accountId: Int) -> Self {
        Self(accountId: accountId, kind: .lan, routeEpoch: BearySyncRouter.lanEpoch,
             authEpoch: BearyAPI.shared.authEpoch,
             purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId))
    }

    func isCurrentLANPeer() -> Bool {
        let account = SessionManager.shared.currentUser?.id
            ?? (SessionManager.shared.identityResolved ? SessionManager.localAccountId : nil)
        return matches(accountId: account, kind: .lan, routeEpoch: BearySyncRouter.lanEpoch,
                       authEpoch: BearyAPI.shared.authEpoch,
                       purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                       transportActive: BearyLANSyncEnabled.isEnabled)
    }

    /// Pure gate used by tests and the actual callback path.
    func matches(accountId: Int?, kind: BearySyncTransportKind, routeEpoch: Int,
                 authEpoch: Int, purgeGeneration: Int, transportActive: Bool) -> Bool {
        self.accountId == accountId && self.kind == kind && self.routeEpoch == routeEpoch
            && self.authEpoch == authEpoch && self.purgeGeneration == purgeGeneration
            && transportActive
    }

    func isCurrent(transport: BearySyncTransport) -> Bool {
        guard transportId == ObjectIdentifier(transport) else { return false }
        let account = SessionManager.shared.currentUser?.id
            ?? (SessionManager.shared.identityResolved ? SessionManager.localAccountId : nil)
        return matches(accountId: account, kind: transport.transportKind,
                       routeEpoch: BearySyncRouter.epoch(for: kind), authEpoch: BearyAPI.shared.authEpoch,
                       purgeGeneration: BearyEntrySync.shared.purgeGeneration(forAccountId: accountId),
                       transportActive: transport.isLifecycleActive)
    }

    func commit(transport: BearySyncTransport, _ action: () -> Bool) -> Bool {
        if let lifetime = transport.lifecycle {
            return lifetime.performIfActive {
                guard isCurrent(transport: transport) else { return false }
                return action()
            } ?? false
        }
        guard isCurrent(transport: transport) else { return false }
        return action()
    }
}

// MARK: - 只留本机远端副本删除

/// 「只留在这台手机」打开时，把这篇在各条已生效同步路上的已有副本
/// 删掉：iCloud 删 CKRecord、WebDAV 删 entries／trash 文件、局域网
/// 对端撤销副本、服务端删篇并彻底删。只设本地标记不删远端，
/// 其他设备照常看得到、对端改了还会合并回来，开关承诺落空。
///
/// iCloud／兼容服务器路删除日记和回收站副本。LAN 用独立
/// revokeReplica：不经过全局 purge 墓碑，也不发附件永久删除墓碑。
/// 老对端不认识新 op 时保留 pending，不能回退到全局删除。
/// 每条路的 notFound 算成功（目标态已达成）。
///
/// 删不掉的路记进 pending 表（UserDefaults，按账号），隐私页明说
/// 哪条路上还有副本并给重试；局域网对端连上／iCloud 变可用时自动
/// 重试，iCloud／WebDAV 同步轮次另有兜底删除。关闭只留本机时
/// cancel 掉 pending，免得重新同步上去的副本又被删。
/// Read-only proof for an existing device-only replica withdrawal. Unreadable
/// or incomplete local state is never treated as permission to destroy a copy.
enum BearyPrivateReplicaSafety {
    enum Status: Equatable {
        case ordinary, incomplete, ready
    }

    // App-only legacy resolver hooks; no network access or state mutation.
    static var sharedInlineAsset: ((String, Entry) -> Bool)?
    static var legacyVoiceURL: ((String, Int) -> URL?)?

    static func verifiedFile(_ url: URL?, expectedHash: String?, expectedSize: Int64? = nil) -> Bool {
        guard let url,
              let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              bytes.int64Value > 0,
              expectedSize.map({ $0 == bytes.int64Value }) ?? true,
              let actualHash = BearyDiaryAttachmentStore.fileHash(at: url) else { return false }
        return expectedHash.map { $0.lowercased() == actualHash } ?? true
    }

    static func completeMedia(
        entry: Entry, accountId: Int,
        mediaURL: (String) -> URL?,
        inlineAsset: (String, Entry) -> Bool,
        voiceURL: (String, Int) -> URL?,
        attachments: () -> [BearyDiaryAttachment]?,
        attachmentURL: (BearyDiaryAttachment) -> URL?
    ) -> Bool {
        guard let entryId = entry.id else { return false }
        var keys = Set((entry.images ?? []).filter { !inlineAsset($0, entry) })
        keys.formUnion((entry.liveVideos ?? [:]).keys)
        keys.formUnion((entry.liveVideos ?? [:]).values)
        if let key = entry.videoKey { keys.insert(key) }
        if let key = entry.videoPosterKey { keys.insert(key) }
        for key in keys where !key.isEmpty {
            guard BearyCloudKitSync.isContentHash(key),
                  verifiedFile(mediaURL(key), expectedHash: key) else { return false }
        }
        if let key = entry.voiceKey, !key.isEmpty {
            guard BearyCloudKitSync.isContentHash(key),
                  verifiedFile(mediaURL(key), expectedHash: key)
                    || verifiedFile(voiceURL(entryId, accountId), expectedHash: key) else { return false }
        } else if (entry.voiceDuration ?? 0) > 0 {
            guard verifiedFile(voiceURL(entryId, accountId), expectedHash: nil) else { return false }
        }
        guard let records = attachments() else { return false }
        for item in records {
            guard verifiedFile(attachmentURL(item), expectedHash: item.contentHash,
                               expectedSize: Int64(item.size)) else { return false }
        }
        return true
    }

    static func localStatus(entryId: String, accountId: Int) -> Status {
        guard let live = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId]) else { return .incomplete }
        let entry: Entry
        if let candidate = live.first(where: { $0.id == entryId }) {
            guard let committed = BearyEntrySyncStore.readCommittedEntry(accountId: accountId, candidate: candidate)
            else { return .incomplete }
            entry = committed
        } else {
            guard let item = BearyTrashSyncStore.completeExportItems(accountId: accountId)?
                    .first(where: { $0.id == entryId }) else { return .incomplete }
            guard item.isDeviceOnly else { return .ordinary }
            guard var snapshot = item.entrySnapshot, snapshot.id == entryId else { return .incomplete }
            snapshot.deviceOnly = true
            entry = snapshot
        }
        guard entry.isDeviceOnly else { return .ordinary }
        // The persistent media directory is the authority; temporary/legacy files
        // may exist but cannot substitute for the final committed local bytes.
        guard BearyPaths.appSupport != nil,
              let capturedAttachments = BearyDiaryAttachmentStore.completeExportAttachments(entryId: entryId, accountId: accountId)
        else { return .incomplete }
        let ready = completeMedia(
            entry: entry, accountId: accountId,
            mediaURL: { BearyCloudKitSync.mediaCacheDirectory().appendingPathComponent($0) },
            inlineAsset: { sharedInlineAsset?($0, $1) ?? false },
            voiceURL: { legacyVoiceURL?($0, $1) },
            attachments: { capturedAttachments },
            attachmentURL: { BearyDiaryAttachmentStore.entryFileURL(for: $0, entryId: entryId, accountId: accountId) })
        guard ready,
              BearyDiaryAttachmentStore.completeExportAttachments(entryId: entryId, accountId: accountId) == capturedAttachments,
              let latestLive = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])
        else { return .incomplete }
        let latest: Entry
        if let candidate = latestLive.first(where: { $0.id == entryId }) {
            guard let committed = BearyEntrySyncStore.readCommittedEntry(accountId: accountId, candidate: candidate)
            else { return .incomplete }
            latest = committed
        } else {
            guard let item = BearyTrashSyncStore.completeExportItems(accountId: accountId)?
                    .first(where: { $0.id == entryId }),
                  item.isDeviceOnly, var snapshot = item.entrySnapshot, snapshot.id == entryId
            else { return .incomplete }
            snapshot.deviceOnly = true
            latest = snapshot
        }
        guard latest.isDeviceOnly, latest.updatedAt == entry.updatedAt,
              latest.voiceKey == entry.voiceKey,
              BearyEntrySyncStore.contentFingerprint(latest) == BearyEntrySyncStore.contentFingerprint(entry)
        else { return .incomplete }
        return .ready
    }
}

enum BearyDeviceOnlyRemotePurge {

    enum Road: String {
        case iCloud
        case lan
        case server
    }

    private static let lock = NSLock()
    private static let verificationQueue = DispatchQueue(label: "beary.replica-withdrawal.verify", qos: .utility)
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
    private static func applicableRoads(accountId: Int, includeServer: Bool, discoverPeers: Bool) -> [Road] {
        var roads: [Road] = []
        if discoverPeers, FileManager.default.ubiquityIdentityToken != nil { roads.append(.iCloud) }
        if discoverPeers, !BearyLANPairingManager.shared.pairedDevices(accountId: accountId).isEmpty { roads.append(.lan) }
        if includeServer { roads.append(.server) }
        return roads
    }

    // Per-request test probe. It can hold the real verification job and observe
    // its result, but cannot supply proof, send a request or acknowledge deletion.
    struct VerificationProbe {
        let capture: ((@escaping () -> Void) -> Void)?
        let didVerify: (BearyPrivateReplicaSafety.Status) -> Void
        let wouldSend: (Road) -> Void
    }

    /// 打开只留本机时调用：对每条已生效的路发删除，删不掉的记
    /// pending 并经 completion 回报剩余的路。
    static func purge(entryId: String, accountId: Int, includeServer: Bool,
                      probe: VerificationProbe? = nil, completion: (([Road]) -> Void)? = nil) {
        let roads = applicableRoads(accountId: accountId, includeServer: includeServer,
                                    discoverPeers: probe == nil)
        lock.lock()
        var pending = loadPending(accountId: accountId)
        let merged = Array(Set((pending[entryId] ?? []) + roads.map { $0.rawValue }))
        pending[entryId] = merged
        savePending(accountId: accountId, pending)
        lock.unlock()
        attempt(entryId: entryId, accountId: accountId,
                roads: merged.compactMap { Road(rawValue: $0) },
                includeServer: includeServer, probe: probe, completion: completion)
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
                                includeServer: Bool, probe: VerificationProbe? = nil,
                                completion: (([Road]) -> Void)?) {
        let verify = {
            self.attemptVerified(entryId: entryId, accountId: accountId, roads: roads,
                                 includeServer: includeServer, probe: probe, completion: completion)
        }
        if let capture = probe?.capture {
            capture(verify)
        } else {
            verificationQueue.async { verify() }
        }
    }

    private static func attemptVerified(entryId: String, accountId: Int, roads: [Road],
                                        includeServer: Bool, probe: VerificationProbe?,
                                        completion: (([Road]) -> Void)?) {
        guard BearyEntrySync.accountMatchesCurrentUser(accountId) else {
            completion?(roads)
            return
        }
        // Only an explicitly committed ordinary state cancels intent.
        // Missing, corrupt or still-downloading state leaves pending intact.
        let status = BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId)
        probe?.didVerify(status)
        if status == .ordinary {
            cancel(entryId: entryId, accountId: accountId)
            completion?([])
            return
        }
        guard status == .ready else {
            completion?(roads)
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
                    flightKey: flightKey, flightGeneration: flightGeneration, probe: probe) { remaining in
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
                                    probe: VerificationProbe?, completion: @escaping ([Road]) -> Void) {
        guard let road = roads.first else {
            completion(remaining)
            return
        }
        let stillAuthorized = {
            guard generation(flightKey: flightKey) == flightGeneration,
                  BearyEntrySync.accountMatchesCurrentUser(accountId),
                  BearyPrivateReplicaSafety.localStatus(entryId: entryId, accountId: accountId) == .ready
            else { return false }
            // Hash verification can take time: cancellation/re-account during
            // the proof must also invalidate the immediately following send.
            return generation(flightKey: flightKey) == flightGeneration
                && BearyEntrySync.accountMatchesCurrentUser(accountId)
        }
        guard stillAuthorized() else {
            completion(remaining + roads)
            return
        }
        if let probe {
            probe.wouldSend(road)
            completion(remaining + roads)
            return
        }
        purgeOnRoad(road, entryId: entryId, accountId: accountId,
                    stillAuthorized: stillAuthorized) { success in
            verificationQueue.async {
                attemptNext(entryId: entryId, accountId: accountId,
                            roads: Array(roads.dropFirst()),
                            remaining: success ? remaining : remaining + [road],
                            flightKey: flightKey, flightGeneration: flightGeneration,
                            probe: probe, completion: completion)
            }
        }
    }

    private static func purgeOnRoad(_ road: Road, entryId: String, accountId: Int,
                                    stillAuthorized: @escaping () -> Bool,
                                    completion: @escaping (Bool) -> Void) {
        guard stillAuthorized() else { completion(false); return }
        switch road {
        case .iCloud:
            guard let transport = BearySyncRouter.iCloudTransport(for: accountId) else {
                completion(false)
                return
            }
            deleteThenPurge(transport: transport, entryId: entryId,
                            stillAuthorized: stillAuthorized, completion: completion)
        case .lan:
            // 对端没连上（或局域网开关关着）删不了：记 pending，
            // 对端连上时路由层回调自动重试，隐私页也明说。
            guard let transport = BearySyncRouter.lanTransport(for: accountId),
                  transport.isAvailable else {
                completion(false)
                return
            }
            transport.revokeReplica(id: entryId) { result in
                switch result {
                case .success, .failure(.notFound): completion(true)
                case .failure: completion(false)
                }
            }
        case .server:
            BearyAPI.shared.deleteEntry(id: entryId) { result in
                switch result {
                case .success, .failure(.notFound):
                    verificationQueue.async {
                        guard stillAuthorized() else { completion(false); return }
                        BearyAPI.shared.purgeTrash(id: entryId) { purgeResult in
                            switch purgeResult {
                            case .success, .failure(.notFound): completion(true)
                            case .failure: completion(false)
                            }
                        }
                    }
                case .failure:
                    completion(false)
                }
            }
        }
    }

    private static func deleteThenPurge(transport: BearySyncTransport, entryId: String,
                                        stillAuthorized: @escaping () -> Bool,
                                        completion: @escaping (Bool) -> Void) {
        transport.deleteEntry(id: entryId) { result in
            switch result {
            case .success, .failure(.notFound):
                verificationQueue.async {
                    guard stillAuthorized() else { completion(false); return }
                    transport.purgeTrash(id: entryId) { purgeResult in
                        switch purgeResult {
                        case .success, .failure(.notFound): completion(true)
                        case .failure: completion(false)
                        }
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
        guard let entryId = entry.id, !entryId.isEmpty,
              let barriers = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              barriers[entryId] != .purge,
              BearyTrashSyncStore.completeExportItems(accountId: accountId) != nil else { return false }
        let rollback = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])?
            .first(where: { $0.id == entryId }) ?? entry
        let trashed = BearyTrashSyncStore.prependDeleted(
            accountId: accountId, entry: entry, retentionDays: retentionDays,
            createBucketIfMissing: true, forceLocalSnapshot: true)
        guard trashed else { return false }
        guard BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId) else {
            // Never remove the verified trash snapshot unless its source was restored.
            if BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: rollback) {
                _ = BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId)
            }
            return false
        }
        return true
    }

    /// 恢复：先把篇写回日文件，再清回收站条目。清桶失败整笔
    /// 回滚（摘篇、条目留桶），不留「活篇＋回收站条目」双份态。
    static func writeRestore(accountId: Int, entry: Entry, didWrite: () -> Void = {}) -> Bool {
        guard let entryId = entry.id, !entryId.isEmpty,
              let barriers = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              barriers[entryId] != .purge,
              BearyTrashSyncStore.completeExportItems(accountId: accountId) != nil else { return false }
        guard let existing = BearyEntrySyncStore.loadEntries(accountId: accountId, byIds: [entryId])
        else { return false }
        if existing.contains(where: { $0.id == entryId }) {
            // An interrupted restore already published the active copy. Retain its
            // potentially newer content while retrying the trash cleanup.
            return BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId, didWrite: didWrite)
        }
        guard BearyEntrySyncStore.upsertEntry(accountId: accountId, entry: entry) else { return false }
        guard BearyTrashSyncStore.removeItem(accountId: accountId, entryId: entryId) else {
            _ = BearyEntrySyncStore.removeEntry(accountId: accountId, entryId: entryId)
            return false
        }
        didWrite()
        return true
    }

    // On the diary write queue. The existing permanent purge is the
    // recovery record. Absence of the trash row alone is never a receipt.
    enum CleanupScope {
        case local, transport

        // Only a network failure on the already bound request can preserve local authority.
        static func boundNetworkFailure(_ error: APIError, owner: Int?, requestToken: String?,
                                        confirmed: BearyMeConfirmedCredential?,
                                        restored: (accountId: Int, token: String)?) -> Bool {
            guard case .network = error, let owner, owner > 0, let requestToken,
                  !requestToken.isEmpty else { return false }
            if let confirmed { return confirmed.matches(accountId: owner, token: requestToken) }
            return restored?.accountId == owner && restored?.token == requestToken
        }

        func accepts(_ id: Int, installed: String?, confirmed: BearyMeConfirmedCredential?,
                     restored: (accountId: Int, token: String)?, resolved: Bool,
                     unknown: Bool, expired: Bool, networkOnly: Bool = false) -> Bool {
            guard id > 0, !unknown || (self == .local && networkOnly), !expired, let installed, !installed.isEmpty else { return false }
            if let confirmed {
                return resolved && confirmed.matches(accountId: id, token: installed)
            }
            guard self == .local, let restored else { return false }
            return restored.accountId == id && restored.token == installed
        }
    }

    struct CleanupAdmission {
        let scope: CleanupScope
        let account: Int
        let ticket: BearyLocalClearDurableState.LocalMutationTicket
        private let check: () -> Bool

        private init(_ account: Int, _ scope: CleanupScope, _ ticket: BearyLocalClearDurableState.LocalMutationTicket,
                     _ check: @escaping () -> Bool) {
            self.scope = scope
            self.account = account
            self.ticket = ticket
            self.check = check
        }

        func valid(_ id: Int) -> Bool {
            id == account && BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                !BearyLocalClearDurableState.hasUnresolved && check()
        }

        static func captureCurrent() -> Self? {
            if let id = SessionManager.shared.currentUser?.id { return capture(id) }
            // Only the explicit, checked empty-vault local authority can succeed.
            return capture(SessionManager.localAccountId)
        }

        static func capture(_ id: Int, scope: CleanupScope = .local) -> Self? {
            let session = SessionManager.shared
            guard let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
            let revision = session.mcpSessionRevision
            let generation = session.currentSessionGeneration
            let epoch = session.currentAuthEpoch
            let owner = BearyPeoplePublicationFence.shared.rowOwnerGeneration
            let bucket = BearyEntrySyncStore.localBucketAccountId
            let purge = BearyEntrySync.shared.purgeGeneration(forAccountId: bucket)
            let result = Self(id, scope, ticket) {
                session.confirmsCleanupOwner(id, revision: revision, scope: scope) &&
                    session.currentAuthEpoch == epoch && session.currentSessionGeneration == generation &&
                    BearyEntrySync.shared.purgeGeneration(forAccountId: bucket) == purge &&
                    BearyPeoplePublicationFence.shared.rowOwnerGeneration == owner
            }
            return result.valid(id) ? result : nil
        }

        #if DEBUG
        static func fixture(_ id: Int, scope: CleanupScope = .local, check: @escaping () -> Bool) -> Self? {
            guard NSClassFromString("XCTestCase") != nil,
                  let ticket = BearyLocalClearDurableState.captureLocalMutation() else { return nil }
            return Self(id, scope, ticket, check)
        }
        #endif
    }

    @discardableResult
    static func writePurge(accountId: Int, admission: CleanupAdmission?, item: TrashItem) -> Bool {
        writePurges(accountId: accountId, admission: admission, items: [item]).count == 1
    }

    static func writePurges(accountId: Int, admission: CleanupAdmission?, items: [TrashItem]) -> [TrashItem] {
        guard let admission, admission.scope == .local, admission.valid(accountId) else { return [] }
        let ids = Set(items.map { $0.id })
        guard !ids.isEmpty, ids.count == items.count,
              ids.allSatisfy({ BearyDiaryAttachmentStore.isValidSyncId($0) }),
              let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: ids),
              let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { return [] }
        guard let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId) else { return [] }
        let live = Set(owners.rows.compactMap { $0.id }).union(media.foreign)
        let present = Set(trash.map { $0.id })
        return items.filter { item in
            guard !live.contains(item.id), present.contains(item.id),
                  BearyLocalClearDurableState.withLocalMutation(admission.ticket, {
                      BearyTrashSyncStore.registerTerminalPurge(accountId: accountId, expected: item,
                          authorized: { admission.valid(accountId) })
                  }) == true else { return false }
            return finishTerminalPurge(item.id,accountId: accountId, ticket: admission.ticket, current: { admission.valid(accountId) })
        }
    }

    // Only after strict owner absence on the same serialized write.
    private static func finishTerminalPurge(_ id: String,accountId: Int, peer: Bool = false,
                                            ticket: BearyLocalClearDurableState.LocalMutationTicket, current: () -> Bool) -> Bool {
        guard current(), BearyTombstoneStore.pendingCleanup(accountId)?.contains(id) == true,
              BearyDiaryAttachmentStore.isValidSyncId(id),
              BearyLocalClearDurableState.acceptsLocalMutation(ticket),
              BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId)?[id] == .purge else { return false }
        func authorized() -> Bool {
            current() && BearyLocalClearDurableState.acceptsLocalMutation(ticket) &&
                BearyTombstoneStore.pendingCleanup(accountId)?.contains(id) == true && current()
        }
        return BearyLocalClearDurableState.withLocalMutation(ticket) {
            guard authorized(), let raw = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { return false }
            let matching = raw.filter { $0.id == id }
            let effectivePeer: Bool
            switch BearyTombstoneStore.liveSongCleanupProof(id, account: accountId) {
            case .absent: effectivePeer = peer
            case .invalid: return false
            case .verified(let createdAt):
                // A restarted local cleanup must retain the original peer's narrower authority.
                guard matching.count <= 1,
                      matching.allSatisfy({ $0.entrySnapshot?.createdAt == createdAt }) else { return false }
                effectivePeer = true
            }
            guard matching.allSatisfy({ BearyTrashSyncStore.ownsPurgeItem($0, account: accountId, peer: effectivePeer) }),
                BearyDiaryAttachmentStore.deleteEntryAttachmentsForVerifiedPurge(
                entryId: id,accountId: accountId,mayRemove: {
                    authorized()
                }), current(), BearyLocalClearDurableState.acceptsLocalMutation(ticket),
                BearyTrashSyncStore.removeItem(accountId: accountId,entryId: id, purgePeer: effectivePeer, authorized: authorized,
                    retireVerifiedSong: true, songCurrent: { current() && BearyLocalClearDurableState.acceptsLocalMutation(ticket) }),
                let rows = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { return false }
            return !rows.contains(where: { $0.id == id }) && current() &&
                BearyTombstoneStore.acknowledgeCleanup(id, account: accountId, authorized: { current() && BearyLocalClearDurableState.acceptsLocalMutation(ticket) })
        } ?? false
    }

    @discardableResult
    static func resumeTerminalPurges(accountId: Int, admission: CleanupAdmission?) -> Bool {
        guard let admission, admission.scope == .local, admission.valid(accountId) else { return false }
        guard let records = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId) else { return false }
        let terminal = Set(records.filter { $0.value == .purge }.keys)
        guard !terminal.isEmpty else { return true }
        guard let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId),
              let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { return false }
        guard let proven = BearyTombstoneStore.pendingCleanup(accountId) else { return false }
        let pending = terminal.intersection(media.residual.union(trash.map { $0.id }).union(proven))
        guard !pending.isEmpty else { return true }
        guard let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: pending) else { return false }
        let live = Set(owners.rows.compactMap { $0.id })
        let unproven = media.unproven(known: proven).intersection(pending).union(pending.subtracting(proven))
        var ok = live.isEmpty && unproven.isEmpty
        for id in pending.subtracting(live.union(unproven)) {
            if !finishTerminalPurge(id,accountId: accountId, ticket: admission.ticket, current: { admission.valid(accountId) }) { ok = false }
        }
        return ok
    }

    /// 回收站到期清理共享收尾（2026-12-20 严重1）：与手动
    /// 彻底删除同一条路——逐篇记 purge 墓碑（仅只留本机标
    /// local-only 永不外发）＋删附件目录，不再只摘
    /// 回收站条目（旧路附件目录残留、条目消失后附件转入
    /// 同步集外发）。调用方须在同步串行队列上（与日记写盘
    /// 互斥）；返回清理后整桶与本轮清掉的条目；损坏桶
    /// 回 nil，确认不存在按空桶。传播触发归调用方（有 syncable 篇才触发，
    /// 与一键清空同口径）。
    static func purgeExpiredTrash(
        admission: CleanupAdmission?,
        accountId: Int, retentionDays: Int, deviceOnlyOnly: Bool,
        nowMs: Int, protectedIds: Set<String> = []
    ) -> (kept: [TrashItem], purged: [TrashItem])? {
        guard let items = BearyTrashSyncStore.completeExportItems(accountId: accountId)
        else { return nil }
        let expired = items.filter {
            BearyTrashSyncStore.isExpiredLocalItem(
                $0, retentionDays: retentionDays,
                deviceOnlyOnly: deviceOnlyOnly, nowMs: nowMs,
                protectedIds: protectedIds)
        }
        guard !expired.isEmpty else { return (items, []) }
        let purged = writePurges(accountId: accountId, admission: admission, items: expired)
        let kept = BearyTrashSyncStore.completeExportItems(accountId: accountId)
            ?? items.filter { item in !purged.contains { $0.id == item.id } }
        return (kept, purged)
    }

    // MARK: 意图登记＋传播触发

    /// 删除落盘成功后登记传播。propagate 为 false（仅只留本机）
    /// 时只清旧待办、不触发同步轮次。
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
        // Local-only classification is already committed by writePurge.
    }

    /// Peer deletion authority is limited to syncable replicas. Both the
    /// distinct LAN withdrawal and the legacy purge exchange use this gate.
    /// Nil means the local scope is unreadable: do not perform destructive
    /// remote work based on an assumed empty store.
    static func nonRevocableReplicaIds(accountId: Int, entryIds: Set<String>) -> Set<String>? {
        guard let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: entryIds),
              let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
              let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId) else { return nil }
        return protectedReplicas(owners.rows, trash, entryIds, account: accountId, media: media)
    }

    static func protectedReplicas(_ live: [Entry], _ trash: [TrashItem], _ ids: Set<String>,
                                  account: Int, media: BearyDiaryAttachmentStore.PurgeMedia) -> Set<String> {
        guard let proofs = BearyTombstoneStore.pendingCleanup(account) else { return ids }
        let known = Set(live.compactMap { $0.id }).union(trash.map { $0.id }).union(proofs)
        var blocked = media.unproven(known: known).intersection(ids)
        for row in live {
            guard let id = row.id else { return ids }
            if !row.isSyncable || !BearyEntrySyncStore.ownsPurgeRow(row, id: id, account: account) {
                blocked.insert(id)
            }
        }
        var seen = Set<String>()
        for item in trash where ids.contains(item.id) {
            if !seen.insert(item.id).inserted || !BearyTrashSyncStore.ownsPurgeItem(item, account: account, peer: true) {
                blocked.insert(item.id)
            }
        }
        return blocked
    }

    /// 收到远端 purge 墓碑：并入本机墓碑表（永不清理），
    /// 合并集同步范围内 id 对应的本机活篇／回收站条目／附件
    /// 目录一并删掉——只留本机不接受对端删除，普通 purge 恒胜离线编辑，删掉的本机
    /// 副本不再推回任何一路。已在册墓碑也删：上轮删
    /// 副本失败／副本后到时残留仍在，只删新 id 会漏。
    /// 删除幂等（篇不在即无操作）。调用方须在推阶段
    /// 之前调（推前先拉墓碑），且在同步串行队列上
    /// 执行（与日记写盘互斥）。返回值仍是新入册 id 集。
    #if DEBUG
    @discardableResult
    static func applyRemotePurges(_ remote: [BearyPurgeSyncRecord],
                                  accountId: Int) -> Set<String> {
        applyRemotePurgesConfirmed(remote, accountId: accountId, admission: .fixture(accountId, scope: .transport, check: { true }), current: { true }) ?? []
    }
    #endif

    static func applyRemotePurgesConfirmed(_ remote: [BearyPurgeSyncRecord],
                                            accountId: Int, admission: CleanupAdmission?,
                                            willInvalidateDiary: () -> Void = {},
                                            current transportCurrent: () -> Bool) -> Set<String>? {
        guard let admission, admission.scope == .transport else { return nil }
        let ticket = admission.ticket
        func current() -> Bool { transportCurrent() && admission.valid(accountId) }
        guard current() else { return nil }
        guard !remote.isEmpty else { return [] }
        let candidateIds = Set(remote.map { $0.entryId })
        guard let snapshot = BearyEntrySyncStore.RowSnapshot.capture(),
              candidateIds.allSatisfy({ BearyDiaryAttachmentStore.isValidSyncId($0) }),
              let prior = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              let owners = BearyEntrySyncStore.strictPurgeOwners(accountId: accountId, matching: candidateIds),
              let trash = BearyTrashSyncStore.rawPurgeItems(accountId: accountId),
              let media = BearyDiaryAttachmentStore.purgeMedia(account: accountId) else { return nil }
        let retainedIds = protectedReplicas(owners.rows, trash, candidateIds, account: accountId, media: media)
        // Mixed-version peers may still send the old replica-purge tombstone.
        // Filter before recording, not merely before removing the diary.
        let accepted = remote.filter { !retainedIds.contains($0.entryId) }
        guard !accepted.isEmpty else { return [] }
        let targets = Set(accepted.map { $0.entryId })
        let expected = Set(trash.map { $0.id }).intersection(targets)
        func stillOwned() -> Bool {
            guard current(), let rows = BearyTrashSyncStore.rawPurgeItems(accountId: accountId) else { return false }
            let selected = rows.filter { targets.contains($0.id) }
            return selected.count == expected.count && Set(selected.map { $0.id }) == expected &&
                selected.allSatisfy { BearyTrashSyncStore.ownsPurgeItem($0, account: accountId, peer: true) }
        }
        guard stillOwned(), owners.unchanged(), current(), snapshot.current() else { return nil }
        let pending = targets.intersection(media.residual.union(expected).union(owners.rows.compactMap { $0.id }))
        // Fence new exclusions and residual cleanup even if a later write fails.
        // Settled echoes still go through the full receipt and ownership checks.
        if !pending.isEmpty || targets.contains(where: { prior[$0] != .purge }) {
            willInvalidateDiary()
        }
        guard let newIds = BearyLocalClearDurableState.withLocalMutation(ticket, { BearyTombstoneStore.applyRemotePurges(
            accepted, accountId: accountId, retaining: pending, authorized: current) }) else { return nil }
        let mergedIds = Set(accepted.map { $0.entryId }
            .filter { !$0.isEmpty }).union(newIds)
        guard UserDefaults.standard.synchronize(),
              let durable = BearyTombstoneStore.strictBackupVoiceTombstones(accountId: accountId),
              let proofs = BearyTombstoneStore.pendingCleanup(accountId), pending.isSubset(of: proofs),
              mergedIds.allSatisfy({ durable[$0] == .purge }),
              stillOwned(), BearyLocalClearDurableState.withLocalMutation(ticket, {
                  guard owners.unchanged() else { return false }
                  // Retain the only live owner witness before consuming the
                  // primary. No song bytes are removed until shared finish.
                  for row in owners.rows {
                      guard let id = row.id else { return false }
                      guard mergedIds.contains(id), !expected.contains(id) else { continue }
                      guard pending.contains(id), BearyTrashSyncStore.prepareLivePeerSongCleanup(
                          row, accountId: accountId, authorized: {
                              current() && BearyTrashSyncStore.currentWriteSequence() == snapshot.trash
                          }) else { return false }
                  }
                  return owners.removeSyncable(mergedIds, current: {
                      current() && BearyTrashSyncStore.currentWriteSequence() == snapshot.trash
                  })
              }) == true else { return nil }
        var completed = Set<String>()
        for entryId in pending {
            guard BearyDiaryAttachmentStore.isValidSyncId(entryId),
                  finishTerminalPurge(entryId,accountId: accountId, peer: true, ticket: ticket, current: current) else { continue }
            completed.insert(entryId)
        }
        guard current() else { return nil }
        return completed == pending ? newIds : nil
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

    private static func attemptLANPending(accountId: Int) {
        let records = BearyTombstoneStore.records(accountId: accountId)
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
        // purge 走全集交换（2026-12-20 严重2）：本机墓碑全集
        // 发给对端、对端并集回全集，接收端记墓碑删本地副本；
        // 逐条 delete+purge op 只删对端现存副本，对端离线
        // 编辑后仍会推回，故不再用。每次局域网轮次都交换、
        // 不做本启动跳过：对端有没有新墓碑只有交换了才知道，
        // 按本机墓碑数算的跳过键必然漏掉对端新增。本机记录
        // 为空也照样交换（收对端墓碑）。
        let admission = CleanupAdmission.capture(accountId, scope: .transport)
        let purgeSet = BearyTombstoneStore.purgeRecords(accountId: accountId)
        let finish = {
            flightLock.lock()
            lanInFlight.remove(accountId)
            flightLock.unlock()
        }
        // delete／restore 待办在交换合并删除完成之后重读再推：
        // 交换前算的旧 pending 会把已被对端墓碑覆盖的篇再
        // 发一遍 delete／restore，且不等磁盘写完成就推会与
        // 删副本竞态。
        let pushPending = {
            let pending = BearyTombstoneStore.records(accountId: accountId)
                .filter { $0.value != .purge }
            attemptLANNext(Array(pending), accountId: accountId,
                           transport: transport, completion: finish)
        }
        let identity = BearyTransportCommitIdentity(accountId: accountId, transport: transport)
        transport.syncPurges(purgeSet) { result in
            if case .success(let merged) = result {
                BearyEntrySync.shared.runDiaryDiskWrite(accountId: accountId) {
                    guard applyRemotePurgesConfirmed(merged, accountId: accountId, admission: admission, current: { identity.isCurrent(transport: transport) }) != nil else { finish(); return }
                    pushPending()
                }
            } else {
                pushPending()
            }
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
            // purge 待办已由全集交换覆盖，attemptLANPending
            // 不再把 purge 放进 pending；此分支只作防御：
            // 对端可能还留着活篇（删除没传播到就彻底删除
            // 了），先删活篇再清回收站，两步都确认才算完成。
            transport.deleteEntry(id: entryId) { deleteResult in
                guard Self.isConfirmed(deleteResult) else {
                    next(false)
                    return
                }
                transport.purgeTrash(id: entryId) { purgeResult in
                    next(Self.isConfirmed(purgeResult))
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
        guard let base = BearyPaths.appSupport else { return }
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


// MARK: - 已删第三方同步路的旧残留清理

/// WebDAV／Dropbox 已删（2026-12-19 Li 定，只留 iCloud 与局域网）。
/// 旧版本配过两路的设备：配置、开关、账号显示名、钥匙串凭据、
/// 加密迁移进度与只留本机待删表里的两路标记，启动时一次性清掉，
/// 不留无入口的凭据与死任务。本地日记不动；两路远端副本不删不迁
/// （无入口，用户自行在服务商处处理）；iCloud 开关原样保留，
/// 此前被两路顶替的 iCloud 恢复为默认路。dav id 映射保留
/// （BearyWebDAVIdMap，防旧 dav 副本与云端 id 重复）。
enum BearyLegacyThirdPartySyncCleanup {
    // v2：v1 版无条件置 done 且漏清 propfindWarning 动态键，跑过
    // v1 的设备须整段重跑一次（各步幂等），故换键不沿用旧标记。
    private static let doneKey = "beary.legacyThirdPartySync.cleaned.v2"

    static func runOnce() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: doneKey) else { return }
        for key in [
            "beary.webdav.provider", "beary.webdav.address",
            "beary.webdav.account", "beary.webdav.enabled",
            "beary.dropbox.enabled", "beary.dropbox.accountEmail",
            "beary.dropbox.accountName",
            "beary.sync.e2e.progress.done", "beary.sync.e2e.progress.total",
        ] {
            defaults.removeObject(forKey: key)
        }
        // PROPFIND 条数警告是按账号存的动态键（beary.webdav.
        // propfindWarning.<accountId>），固定键清单盖不住，按前缀清。
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("beary.webdav.propfindWarning.") {
            defaults.removeObject(forKey: key)
        }
        // 只留本机待删表：摘掉已删两路，余路照常重试。
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("beary.deviceOnly.pendingRemotePurge.") {
            guard var pending = defaults.dictionary(forKey: key) as? [String: [String]]
            else { continue }
            for entryId in Array(pending.keys) {
                let kept = (pending[entryId] ?? []).filter {
                    $0 != "webdav" && $0 != "dropbox"
                }
                if kept.isEmpty {
                    pending.removeValue(forKey: entryId)
                } else {
                    pending[entryId] = kept
                }
            }
            if pending.isEmpty {
                defaults.removeObject(forKey: key)
            } else {
                defaults.set(pending, forKey: key)
            }
        }
        // 钥匙串两项都删掉（或本就不存在）才算清完：任一项删除失败
        // 都不置 done，下次启动整段重跑（各步幂等），不留无入口凭据。
        var keychainCleared = true
        for account in ["beary.webdav.password", "beary.dropbox.refresh-token"] {
            let status = BearyKeychain.delete(
                service: "com.teddyhn.beary.account-vault", account: account)
            if status != errSecSuccess && status != errSecItemNotFound {
                keychainCleared = false
            }
        }
        if keychainCleared {
            defaults.set(true, forKey: doneKey)
        }
    }
}

/// 已删功能的本机存量清理（永久保留、每次启动幂等跑、不读正文）：
/// 降级再升级、整机备份恢复都可能把旧键带回，故不设 done 标记。
/// 清单：正文与墓碑台账键（单桶／旧账号桶／.bak）、通知开关键、
/// 解码隔离账、设置桶与记账 meta 里的通知开关残值（含隔离副本）。
enum BearyLegacyPastSelfCleanup {
    private static let notificationKey =
        "beary.localNotifications.pastSelfDelivery"

    static func run() {
        let defaults = UserDefaults.standard
        for key in Array(defaults.dictionaryRepresentation().keys) {
            if key.hasPrefix("beary.pastSelf.")
                || key == notificationKey
                || (key.hasPrefix("beary.sync.decodeQuarantine.")
                    && key.hasSuffix(".pastself")) {
                defaults.removeObject(forKey: key)
                continue
            }
            if key.hasPrefix("beary_settings_bucket_")
                || key.contains("beary_settings_sync_meta") {
                scrubSettingsValue(forKey: key, defaults: defaults)
            }
        }
    }

    /// 设置桶／meta 是嵌套字典：递归摘掉通知开关那一项，
    /// 其余原样写回；没摘到不动。
    private static func scrubSettingsValue(
        forKey key: String, defaults: UserDefaults
    ) {
        guard let value = defaults.object(forKey: key) else { return }
        var changed = false
        func scrub(_ any: Any) -> Any {
            if var dict = any as? [String: Any] {
                if dict.removeValue(forKey: notificationKey) != nil {
                    changed = true
                }
                for (childKey, child) in dict {
                    dict[childKey] = scrub(child)
                }
                return dict
            }
            if let array = any as? [Any] {
                return array.map(scrub)
            }
            return any
        }
        let cleaned = scrub(value)
        if changed {
            defaults.set(cleaned, forKey: key)
        }
    }
}
