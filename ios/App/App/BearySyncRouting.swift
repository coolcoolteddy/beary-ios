import Foundation

// ===== LAN sync piece 2: per-round transport selection =====
//
// One rule, decided once per sync round (never per page: switching roads
// mid-round would scramble cursors and the generation guards):
//   iCloud when the iCloud account is available; else LAN when a paired
//   peer is connected AND the first full sync with that peer has been
//   explicitly confirmed; otherwise local-only (nothing is fetched or
//   pushed this round).
// The cloud road (BearyAPI.shared) is dormant — server sync is out
// (Li 2026-12-08) — and is never selected; LAN and iCloud are the only
// roads that go through a BearySyncTransport.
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

    /// The road for one round. iCloud first when the account is available,
    /// then LAN (needs both a connected peer and an explicitly confirmed
    /// first sync), otherwise local-only. The server road (.cloud) is
    /// dormant and never returned.
    static func selectTransportKind(iCloudAvailable: Bool, lanAvailable: Bool, firstSyncConfirmed: Bool) -> BearySyncTransportKind {
        if iCloudAvailable { return .iCloud }
        if lanAvailable && firstSyncConfirmed { return .lan }
        return .local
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
                BearyEntrySync.shared.kickForCurrentUser()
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

    /// The iCloud transport for this account, creating it when iCloud sync
    /// is enabled. Nil when the user turned iCloud sync off (the kill
    /// switch in BearyCloudKitSync.isEnabled). Unlike LAN there is no
    /// pairing and no first-sync gate: iCloud is the 1.0 default road
    /// (Li 2026-12-09), so the transport exists from the first kick and
    /// its availability probe decides whether a round can run.
    /// The probe starts on first creation; when it flips to available, a
    /// fresh round is kicked (same shape as the LAN hook).
    static func iCloudTransport(for accountId: Int) -> BearyCloudKitSync? {
        transportLock.lock()
        if let existing = iCloudTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        guard BearyCloudKitSync.isEnabled else {
            return nil
        }
        let transport = BearyCloudKitSync(accountId: accountId)
        transport.onAvailabilityChanged = { available in
            guard available else { return }
            DispatchQueue.main.async {
                BearyEntrySync.shared.kickForCurrentUser()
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

    // MARK: - Reconciliation hook

    /// Fired (on the sync queue) after a CLOUD diary round finishes
    /// successfully. The app wires it at launch to
    /// BearyLANReconciler.reconcile; tests may set a recorder instead.
    /// Nil means no reconciliation runs (LAN entries stay lan-local and
    /// preserved, never silently dropped).
    static var onCloudDiaryRoundFinished: ((Int) -> Void)?
}
