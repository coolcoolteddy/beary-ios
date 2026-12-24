import CryptoKit
import Foundation
import Network
import Security
import UIKit

// ===== LAN sync piece 1: LAN transport =====
//
// Bonjour + Network.framework (NWListener / NWBrowser / NWConnection), the
// Apple-recommended route per TN3213. MultipeerConnectivity is deprecated;
// Wi-Fi Aware is a v2 candidate (see spikes).
//
// Shape:
//   * Both devices advertise and browse _beary-sync._tcp (TXT: random peer
//     ID, protocol version, device name -- never account or diary content).
//   * includePeerToPeer is on for listener, browser AND connection, so two
//     devices connect over AWDL even with no router or on client-isolated
//     public Wi-Fi.
//   * Every connection is TLS 1.2 + PSK. The listener registers one PSK per
//     paired device (identity = peer device ID); the connecting side tries
//     its stored PSKs in turn -- NWBrowser does not surface TXT records, so
//     peer identity is confirmed in the hello exchange after the handshake,
//     not before it.
//   * Messages are length-prefixed JSON frames; media rides the same
//     connection as chunked raw-byte frames (init -> part -> complete,
//     per-part offset + sha256, resume by offset -- copied from the landed
//     video-diary multipart protocol, BearyVideoDiary.swift).
//   * Either side can initiate requests over one connection; the listener
//     side answers from its local store through BearyLANPeerServing, so a
//     peer acts as a server for its own diary data.
//   * Foreground-only by design (iOS gives background sockets no home):
//     suspendForBackground finishes the in-flight request via
//     beginBackgroundTask (~30s) then pauses; the next foreground resumes
//     by offset.
//
// This file is transport + pairing-core only. It does not touch
// BearyEntrySync / BearyPublishCenter / Settings / Info.plist; the routing
// piece (later) picks this transport when a paired peer is connected and
// falls back to cloud otherwise.
//
// Known follow-up for the routing piece (not solved here): entries published
// over LAN get a "lan-<uuid>" id from the peer. The cloud has not assigned a
// canonical id yet, so the routing piece must reconcile LAN-published
// entries with the cloud on the next cloud sync instead of treating the
// LAN id as permanent.

// MARK: - BearyLANSync (BearySyncTransport over one framed connection)

/// LAN transport: Bonjour discovery + TLS-PSK connection + framed JSON +
/// chunked media. Owns the listener, the browser and at most one live
/// connection; either side may initiate requests over it.
///
/// Lifecycle (driven by the routing piece, later): start() in the foreground,
/// suspendForBackground() on backgrounding, resumeFromForeground() on return.
/// Discovery restarts on reconnect; browsing stops the moment a connection
/// is up (TN3213: an ongoing browse drags the live connection's performance).
final class BearyLANSync: BearySyncTransport {

    // MARK: Ops (request op names; responses carry no op)

    static let opFetchEntries = "fetchEntries"
    static let opFetchEntry = "fetchEntry"
    static let opFetchTrash = "fetchTrash"
    static let opPublishEntry = "publishEntry"
    static let opUpdateEntry = "updateEntry"
    static let opDeleteEntry = "deleteEntry"
    static let opPurgeTrash = "purgeTrash"
    static let opRevokeReplica = "revokeReplica"
    static let opRestoreTrash = "restoreTrash"
    static let opSyncBookmarks = "syncBookmarks"
    static let opSyncProfileAssets = "syncProfileAssets"
    static let opSyncSettings = "syncSettings"
    static let opSyncDrafts = "syncDrafts"
    static let opSyncBooks = "syncBooks"
    static let opSyncPurges = "syncPurges"
    static let opSyncAttachments = "syncAttachments"
    static let opSyncTemplates = "syncTemplates"
    static let opFetchMediaBytes = "fetchMediaBytes"
    static let opFetchAttachmentBytes = "fetchAttachmentBytes"
    static let opFetchProfileAsset = "fetchProfileAsset"
    static let opMediaInit = "media-init"
    static let opMediaComplete = "media-complete"
    static let opMediaAbort = "media-abort"
    static let opMediaPartAck = "media-part-ack"
    static let opHello = "hello"

    /// Serial queue for all listener / browser / connection work.
    static let queue = DispatchQueue(label: BearyLANConstants.queueLabel)

    // MARK: TLS-PSK parameters

    /// Parameters for one PSK (client side, or a listener with a single peer).
    static func tlsParameters(psk: Data, identity: Data, includePeerToPeer: Bool = true) -> NWParameters {
        return tlsParameters(psks: [(psk: psk, identity: identity)], includePeerToPeer: includePeerToPeer)
    }

    /// Parameters registering every PSK (listener side: the handshake picks
    /// the PSK by the identity the client presents).
    static func tlsParameters(psks: [(psk: Data, identity: Data)], includePeerToPeer: Bool = true) -> NWParameters {
        let tlsOptions = NWProtocolTLS.Options()
        // PSK-only: pin TLS 1.2 and offer the PSK ciphersuite explicitly.
        // Without the ciphersuite the handshake has no PSK suite to agree
        // on and can stall until the connect timeout (CI: loopback connects
        // timed out at 10 s).
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv12)
        if let pskSuite = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256)) {
            sec_protocol_options_append_tls_ciphersuite(tlsOptions.securityProtocolOptions, pskSuite)
        }
        for pair in psks {
            // The C PSK call takes dispatch_data_t (__DispatchData). Build
            // it from a DispatchData struct (WWDC 2019 peer-to-peer sample
            // pattern): `Data as __DispatchData` does not coerce, and the
            // struct itself does not convert either — only the struct cast
            // through `as __DispatchData` works.
            let pskData = pair.psk.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                DispatchData(bytes: raw)
            } as __DispatchData
            let identityData = pair.identity.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                DispatchData(bytes: raw)
            } as __DispatchData
            sec_protocol_options_add_pre_shared_key(
                tlsOptions.securityProtocolOptions, pskData, identityData
            )
        }
        let parameters = NWParameters(tls: tlsOptions)
        parameters.includePeerToPeer = includePeerToPeer
        return parameters
    }

    // MARK: Error mapping (wire error codes <-> APIError)

    /// wire 错误码与统一分类互译（与 iCloud 共用
    /// BearySyncFailure）：此前对端什么错都只回 failed、
    /// 本端全归 network unknown，空间满／限流／附件缺失
    /// 与断网分不开。旧版本对端不认新码时走 default
    /// failed，本端旧码表也不变，向后兼容。
    static func apiError(for errorCode: String) -> APIError {
        switch errorCode {
        case "not-found": return .notFound
        case "unknown-upload": return .http(404, nil)
        case "mismatch", "unknown-op": return .http(400, nil)
        case "storage-full":
            return .syncFailure(BearySyncFailure(kind: .storageFull))
        case "rate-limited":
            return .syncFailure(BearySyncFailure(kind: .throttled))
        case "asset-missing":
            return .syncFailure(BearySyncFailure(kind: .assetMissing))
        case "partial":
            return .syncFailure(BearySyncFailure(kind: .partial))
        case "auth":
            return .authFailure(reason: "lan-pairing", message: nil)
        default: return .network(URLError(.unknown))
        }
    }

    static func errorCode(for error: APIError) -> String {
        if let failure = error.syncFailure {
            switch failure.kind {
            case .storageFull: return "storage-full"
            case .throttled: return "rate-limited"
            case .assetMissing: return "asset-missing"
            case .partial: return "partial"
            case .unreachable, .paused: return "failed"
            }
        }
        switch error {
        case .notFound: return "not-found"
        case .http(let status, _): return status == 404 ? "unknown-upload" : "failed"
        case .decoding: return "mismatch"
        case .unauthorized, .authFailure: return "auth"
        default: return "failed"
        }
    }

    // MARK: State

    struct PeerInfo {
        var peerDeviceId: String
        var peerDeviceName: String?
        var interfaceDescription: String?
    }

    var transportKind: BearySyncTransportKind { .lan }
    let transportLifetime = BearyTransportLifetime()
    var lifecycle: BearyTransportLifetime? { transportLifetime }
    var isLifecycleActive: Bool {
        transportLifetime.isActive && (!requiresEnabledPreference || BearyLANSyncEnabled.isEnabled)
    }

    var isAvailable: Bool {
        guard isLifecycleActive else { return false }
        lock.lock()
        defer { lock.unlock() }
        return currentConnection != nil
    }

    /// The device id of the currently connected peer (nil when not
    /// connected). Routing uses it for the first-sync gate and for
    /// unpair revocation.
    var connectedPeerDeviceId: String? {
        lock.lock()
        defer { lock.unlock() }
        return currentPeer?.peerDeviceId
    }

    /// Fires on connect / disconnect (routing + status display observe this).
    var onAvailabilityChanged: ((Bool) -> Void)?
    var onPeerConnected: ((PeerInfo) -> Void)?
    var onPeerDisconnected: ((String) -> Void)?

    let accountId: Int
    let peerServer: BearyLANPeerServing
    let pairingManager: BearyLANPairingManager
    private let requiresEnabledPreference: Bool
    let metrics = BearyLANMetrics()

    let mediaStore: BearyLANMediaStore?
    let uploadQueue = DispatchQueue(label: "com.teddyhn.beary.lan-sync.upload")
    var listener: NWListener?
    var browser: NWBrowser?
    var currentConnection: BearyLANConnection?
    var currentPeer: PeerInfo?
    /// Incoming connections awaiting hello validation (retained until
    /// adopted as currentConnection or closed).
    var pendingConnections: [ObjectIdentifier: BearyLANConnection] = [:]
    /// Outgoing connections awaiting hello completion (retained until the
    /// attempt resolves).
    var pendingOutgoing: [ObjectIdentifier: BearyLANConnection] = [:]
    var started = false
    var attemptedEndpoints: Set<String> = []
    var pendingHellos: [ObjectIdentifier: DispatchWorkItem] = [:]
    var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    var backgroundTeardown: DispatchWorkItem?
    let lock = NSLock()

    init(
        accountId: Int,
        peerServer: BearyLANPeerServing,
        pairingManager: BearyLANPairingManager = .shared,
        requiresEnabledPreference: Bool = false
    ) {
        self.accountId = accountId
        self.peerServer = peerServer
        self.pairingManager = pairingManager
        self.requiresEnabledPreference = requiresEnabledPreference
        self.mediaStore = BearyLANMediaStore()
    }

    // MARK: Listener

    /// Whether peer-to-peer (AWDL) link technologies are offered. True in
    /// production. Loopback tests set it false: the simulator has no AWDL
    /// interface, and with it on, loopback connects stall in .waiting
    /// (EADDRNOTAVAIL) or take seconds to fall back (CI-diagnosed).
    var peerToPeerEnabled = true

    /// Test seam: the port the listener bound (nil when not listening).
    var listeningPort: NWEndpoint.Port? {
        // Same 0-until-bound rule as BearyLANPairingSession.listeningEndpoint.
        guard let port = listener?.port, port.rawValue != 0 else { return nil }
        return port
    }

    // MARK: dataURL helpers (cloud uploadImage contract)

    static func dataFromDataURL(_ dataUrl: String) -> Data? {
        guard let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let base64 = String(dataUrl[dataUrl.index(after: comma)...])
        return Data(base64Encoded: base64)
    }

    static func mimeTypeFromDataURL(_ dataUrl: String) -> String? {
        guard dataUrl.hasPrefix("data:") else { return nil }
        let rest = dataUrl.dropFirst("data:".count)
        guard let semicolon = rest.firstIndex(of: ";") else { return nil }
        return String(rest[..<semicolon])
    }
}
