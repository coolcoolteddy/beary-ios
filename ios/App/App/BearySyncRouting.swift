import Foundation

// ===== LAN sync piece 2: per-round transport selection =====
//
// One rule, decided once per sync round (never per page: switching roads
// mid-round would scramble cursors and the generation guards):
//   iCloud when enabled and usable (P1 skeleton, dormant by default);
//   LAN when a paired peer is connected AND the first full sync with that
//   peer has been explicitly confirmed; otherwise cloud.
// The cloud road is the existing BearyAPI.shared path, untouched — there is
// deliberately no cloud adapter in this piece (the transport protocol says
// the same); LAN is the only road that goes through a BearySyncTransport.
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

    /// The road for one round. iCloud first when it is available; LAN needs
    /// both a connected peer and an explicitly confirmed first sync;
    /// otherwise cloud. iCloudAvailable defaults to false so existing call
    /// sites keep the old LAN/cloud behaviour.
    static func selectTransportKind(iCloudAvailable: Bool = false, lanAvailable: Bool, firstSyncConfirmed: Bool) -> BearySyncTransportKind {
        if iCloudAvailable { return .iCloud }
        return (lanAvailable && firstSyncConfirmed) ? .lan : .cloud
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

    // MARK: - iCloud run identity (mirrors the LAN epoch)

    private static var _cloudKitEpoch = 0

    /// Current iCloud epoch. iCloud run identities capture this at kick; any
    /// invalidation bumps it and their callbacks are dropped.
    static var cloudKitEpoch: Int {
        epochLock.lock()
        defer { epochLock.unlock() }
        return _cloudKitEpoch
    }

    /// Drops every in-flight iCloud round: call on logout. The next kick
    /// captures the new epoch.
    static func invalidateCloudKitRuns() {
        epochLock.lock()
        _cloudKitEpoch += 1
        epochLock.unlock()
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

    // MARK: - iCloud transport lifecycle (one per account, dormant)

    private static var cloudKitTransports: [Int: BearyCloudKitSync] = [:]

    /// The iCloud transport for this account, or nil when iCloud sync is
    /// disabled (BearyCloudKitSync.isEnabled, off by default) — the road is
    /// dormant until a later slice fills in the engine. Creating the
    /// instance is cheap: no container probe, no listener; the accountStatus
    /// probe runs inside the transport and gates isAvailable.
    static func iCloudTransport(for accountId: Int) -> BearyCloudKitSync? {
        guard BearyCloudKitSync.isEnabled else { return nil }
        transportLock.lock()
        if let existing = cloudKitTransports[accountId] {
            transportLock.unlock()
            return existing
        }
        transportLock.unlock()
        let transport = BearyCloudKitSync(accountId: accountId)
        transportLock.lock()
        if let raced = cloudKitTransports[accountId] {
            // Another thread created one first: keep the stored instance,
            // drop the duplicate (it holds no engine or listener yet).
            transportLock.unlock()
            return raced
        }
        cloudKitTransports[accountId] = transport
        transportLock.unlock()
        return transport
    }

    /// Drops the cached iCloud transport (logout path). The skeleton holds
    /// no engine or listener yet, so there is nothing to stop — P1 adds
    /// teardown here when the engine lands.
    static func stopCloudKitTransport(for accountId: Int) {
        transportLock.lock()
        cloudKitTransports.removeValue(forKey: accountId)
        transportLock.unlock()
    }

    /// Drops every cached iCloud transport (logout path).
    static func stopAllCloudKitTransports() {
        transportLock.lock()
        cloudKitTransports.removeAll()
        transportLock.unlock()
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
