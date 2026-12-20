import CryptoKit
import Foundation
import Network
import Security
import UIKit

// ===== LAN sync piece 1: pairing =====
//
// First-time pairing between two devices: one device shows a 6-digit code,
// the other types it. The code only authenticates the first handshake; after
// that both sides hold a random 256-bit PSK in the Keychain and recognise
// each other automatically. Pairing does not belong to an account (single
// bucket: diaries do not recognise accounts), so neither side checks the
// other's accountId; the uid is still sent during the transition so an
// older peer that does check it can pair with this build.
//
// Wire shape (WWDC 2019 Advances in Networking model):
//   code -> HKDF-SHA256 -> temporary TLS-PSK -> one encrypted handshake ->
//   random 256-bit PSK exchanged -> stored per peer device ID.
// The temporary PSK is derived from the code alone (fixed salt/info), so the
// joining side needs nothing but the code to connect.
//
// SPIKE-5 TIGHTENING (corrects DESIGN.md section 10 item 5, whose "risk
// acceptable" is wrong -- 5 minutes + one-time use bounds the window but not
// the number of guesses inside it):
//   1. At most 5 failed attempts per code, then the code is void and must be
//      regenerated (failure counts per code, not per peer -- an attacker can
//      reconnect under a new peer ID).
//   2. Failure backoff: each failed attempt delays the next one (1s, 2s, 4s,
//      8s, capped at 16s), enforced at the listener: connections arriving
//      inside the backoff (or after the code expired) are refused before
//      any handshake and do not count as attempts.
//   3. At most 2 concurrent uncompleted pairing handshakes; extras are
//      refused outright.
//   4. The code-displaying side surfaces the failure count (pairingFailureCount
//      + onPairingFailureCountChanged + log lines); at the limit it says the
//      code is void and a new one is needed -- never a bare "pairing failed".
//   5. Pairing NEVER starts a full sync by itself. The result carries
//      awaitingSyncConfirmation = true; the routing piece must ask the user
//      before the first full sync runs.
//
// Keychain storage follows BearyAccountVault.swift exactly: same service
// (com.teddyhn.beary.account-vault), kSecClassGenericPassword, JSON-encoded
// record, accessibleAfterFirstUnlockThisDeviceOnly, SecItemAdd with
// SecItemUpdate on duplicate. It uses its own account prefix ("beary.lan.")
// so the vault's loadAll (which only recognises "beary.acct.") never mistakes
// a pairing record for an account. Pairing records are keyed by peer device
// ID alone ("beary.lan.<peer>"); the pre-single-bucket key also carried the
// accountId ("beary.lan.<uid>.<peer>") and is migrated on read: a legacy
// record found under any uid is moved to the new key and the legacy item
// deleted. The record still stores both accountIds from pairing time for
// compatibility, but they gate nothing: switching accounts (or pairing as a
// guest) keeps the pairing. Unpairing deletes the local PSK (new and legacy
// keys alike); the other side can no longer connect.
//
// No user-visible strings live in this file (all copy is log-only); no new
// Localizable.xcstrings keys are needed.

/// One paired device: what the Keychain holds per pairing.
struct BearyLANPairedDevice: Codable {
    /// Account this pairing was made under (mine; 0 when guest). Kept for
    /// record compatibility only -- never a gate.
    var accountId: Int
    /// The other device's random peer ID.
    var peerDeviceId: String
    /// The other device's display name at pairing time.
    var peerDeviceName: String?
    /// The other side's accountId at pairing time (0 when guest or omitted).
    /// Kept for record compatibility only -- never checked.
    var peerAccountId: Int
    /// Base64 of the 256-bit PSK.
    var pskBase64: String
    /// Pairing time, milliseconds since epoch.
    var pairedAtMs: Double

    /// The PSK as bytes (nil when the stored base64 is malformed).
    var pskData: Data? { Data(base64Encoded: pskBase64) }
}

/// Storage for paired-device records. The production implementation is the
/// Keychain; tests substitute an in-memory store through this protocol.
/// The accountId parameters are retained for call-site compatibility (and
/// as a hint for finding a legacy key); implementations must not filter or
/// gate by them -- records are keyed by peer device ID alone.
protocol BearyLANPairingPSKStore: AnyObject {
    @discardableResult
    func save(_ device: BearyLANPairedDevice) -> Bool
    func load(accountId: Int, peerDeviceId: String) -> BearyLANPairedDevice?
    func loadAll(accountId: Int) -> [BearyLANPairedDevice]
    @discardableResult
    func remove(accountId: Int, peerDeviceId: String) -> Bool
}

/// Keychain-backed pairing store. Same service and access pattern as
/// BearyAccountVault; own account prefix so vault reads never see it.
/// Keys are "beary.lan.<peerDeviceId>" (single bucket). The legacy key
/// "beary.lan.<uid>.<peerDeviceId>" is read only to migrate: the first read
/// that finds a legacy record (under any uid -- the pairing may predate an
/// account switch) copies it to the new key and deletes the legacy item.
/// Migration is best-effort: if the copy fails the record is still returned
/// and the legacy item stays for the next read to retry.
final class BearyLANKeychainPSKStore: BearyLANPairingPSKStore {

    private let service = "com.teddyhn.beary.account-vault"
    private let prefix = "beary.lan."
    /// Serialises the public operations: migration is read-modify-delete,
    /// and a load racing a re-pair save must not write the old PSK back
    /// over the new one. No callbacks run under it, so it cannot deadlock.
    private let lock = NSLock()

    private func accountName(peerDeviceId: String) -> String {
        return prefix + peerDeviceId
    }

    private func legacyAccountName(accountId: Int, peerDeviceId: String) -> String {
        return prefix + String(accountId) + "." + peerDeviceId
    }

    /// The peer ID a legacy key name belongs to, or nil when the name is not
    /// legacy-shaped. Legacy is prefix + decimal uid + "." + peer; peer IDs
    /// are UUIDs (no "."), so the first "." separates the uid. A new-format
    /// name has no "." after the prefix and returns nil here.
    private func legacyPeerDeviceId(from accountName: String) -> String? {
        guard accountName.hasPrefix(prefix) else { return nil }
        let remainder = String(accountName.dropFirst(prefix.count))
        guard let dot = remainder.firstIndex(of: ".") else { return nil }
        let accountSegment = remainder[..<dot]
        let peer = String(remainder[remainder.index(after: dot)...])
        guard !accountSegment.isEmpty,
              accountSegment.allSatisfy({ $0.isNumber }),
              !peer.isEmpty else {
            return nil
        }
        return peer
    }

    // MARK: Item primitives

    private func readRecord(name: String) -> BearyLANPairedDevice? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let stored = try? JSONDecoder().decode(BearyLANPairedDevice.self, from: data) else {
            return nil
        }
        return stored
    }

    @discardableResult
    private func writeRecord(_ device: BearyLANPairedDevice, name: String) -> Bool {
        guard let data = try? JSONEncoder().encode(device) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let addStatus = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        if addStatus == errSecSuccess { return true }
        if addStatus == errSecDuplicateItem {
            return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
        }
        return false
    }

    /// True when the item is gone afterwards (deleted or never there).
    @discardableResult
    private func deleteItem(name: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name,
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Names of every item under our prefix (attributes only). The service
    /// is shared with the account vault, so foreign names are filtered out
    /// before anything reads their data.
    private func allNames() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else {
            return []
        }
        return list.compactMap { $0[kSecAttrAccount as String] as? String }
            .filter { $0.hasPrefix(prefix) }
    }

    /// Deletes every legacy item for one peer. Call only after the record
    /// is safely under the new key (or when unpairing).
    private func deleteLegacyItems(peerDeviceId: String) {
        for name in allNames() where legacyPeerDeviceId(from: name) == peerDeviceId {
            deleteItem(name: name)
        }
    }

    // MARK: BearyLANPairingPSKStore

    @discardableResult
    func save(_ device: BearyLANPairedDevice) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard writeRecord(device, name: accountName(peerDeviceId: device.peerDeviceId)) else {
            return false
        }
        // A re-pair supersedes any legacy copy of this peer; leaving it
        // would let a later read resurrect the old PSK.
        deleteLegacyItems(peerDeviceId: device.peerDeviceId)
        return true
    }

    func load(accountId: Int, peerDeviceId: String) -> BearyLANPairedDevice? {
        lock.lock()
        defer { lock.unlock() }
        if let current = readRecord(name: accountName(peerDeviceId: peerDeviceId)) {
            return current
        }
        // No new-format record: look for a legacy one, first under the
        // caller's account, then under any account (the pairing may have
        // been made before an account switch, or as a different guest).
        var legacyNames = [legacyAccountName(accountId: accountId, peerDeviceId: peerDeviceId)]
        for name in allNames()
        where legacyPeerDeviceId(from: name) == peerDeviceId && !legacyNames.contains(name) {
            legacyNames.append(name)
        }
        let candidates = legacyNames.compactMap { name -> (name: String, record: BearyLANPairedDevice)? in
            guard let record = readRecord(name: name) else { return nil }
            return (name, record)
        }
        // The same peer paired under two accounts holds two PSKs; the peer
        // side kept only the latest pairing, so the newest record wins.
        guard let winner = candidates.max(by: { $0.record.pairedAtMs < $1.record.pairedAtMs }) else {
            return nil
        }
        if writeRecord(winner.record, name: accountName(peerDeviceId: peerDeviceId)) {
            for candidate in candidates {
                deleteItem(name: candidate.name)
            }
        }
        return winner.record
    }

    func loadAll(accountId: Int) -> [BearyLANPairedDevice] {
        lock.lock()
        defer { lock.unlock() }
        // accountId is a compatibility parameter only: every pairing on
        // this device is listed, whichever account made it.
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let list = items as? [[String: Any]] else {
            return []
        }
        // One winner per peer: a new-format record beats any legacy copy;
        // among legacy copies the newest pairing wins (see load).
        var winners: [String: (record: BearyLANPairedDevice, isLegacy: Bool)] = [:]
        var legacyNamesByPeer: [String: [String]] = [:]
        for item in list {
            guard let name = item[kSecAttrAccount as String] as? String,
                  name.hasPrefix(prefix),
                  let data = item[kSecValueData as String] as? Data,
                  let stored = try? JSONDecoder().decode(BearyLANPairedDevice.self, from: data) else {
                continue
            }
            let peer = stored.peerDeviceId
            if name == accountName(peerDeviceId: peer) {
                winners[peer] = (stored, false)
            } else if legacyPeerDeviceId(from: name) == peer {
                legacyNamesByPeer[peer, default: []].append(name)
                if let existing = winners[peer],
                   !existing.isLegacy || existing.record.pairedAtMs >= stored.pairedAtMs {
                    continue
                }
                winners[peer] = (stored, true)
            }
            // A name matching neither shape for its record is left alone:
            // it is not ours to migrate or delete.
        }
        var devices: [BearyLANPairedDevice] = []
        for (peer, winner) in winners {
            if winner.isLegacy {
                if writeRecord(winner.record, name: accountName(peerDeviceId: peer)) {
                    for name in legacyNamesByPeer[peer] ?? [] {
                        deleteItem(name: name)
                    }
                }
            } else {
                // Superseded legacy copies of a migrated/re-paired peer.
                for name in legacyNamesByPeer[peer] ?? [] {
                    deleteItem(name: name)
                }
            }
            devices.append(winner.record)
        }
        devices.sort { $0.pairedAtMs < $1.pairedAtMs }
        return devices
    }

    @discardableResult
    func remove(accountId: Int, peerDeviceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        // New key, the caller's legacy key, and any other legacy copy:
        // unpair must not leave a record a later read would migrate back.
        var removed = deleteItem(name: accountName(peerDeviceId: peerDeviceId))
        removed = deleteItem(name: legacyAccountName(accountId: accountId, peerDeviceId: peerDeviceId)) && removed
        for name in allNames() where legacyPeerDeviceId(from: name) == peerDeviceId {
            removed = deleteItem(name: name) && removed
        }
        return removed
    }
}

// MARK: - Pairing code policy (pure logic, unit-tested)

/// A displayed 6-digit code and its failure state. Value type so the policy
/// below stays a pure function of (code, now).
struct BearyLANPairingCode {
    /// Six digits, zero-padded (e.g. "004217").
    var code: String
    var createdAt: Date
    var failedAttempts: Int
    var isVoid: Bool

    init(code: String, createdAt: Date = Date(), failedAttempts: Int = 0, isVoid: Bool = false) {
        self.code = code
        self.createdAt = createdAt
        self.failedAttempts = failedAttempts
        self.isVoid = isVoid
    }

    /// Remaining guesses before the code is voided.
    var remainingAttempts: Int {
        max(BearyLANPairingPolicy.maxFailedAttempts - failedAttempts, 0)
    }
}

/// Outcome of checking a typed code against the displayed one.
enum BearyLANPairingVerification {
    /// Correct, in time, first use: the code is consumed.
    case success
    /// Past the 5-minute validity window.
    case expired
    /// Voided by too many failures (or already consumed).
    case voided
    /// Wrong code. Remaining guesses and the backoff before the next guess.
    case mismatch(remainingAttempts: Int, retryAfterSeconds: TimeInterval)
    /// Correct code, but the backoff from the previous failure has not elapsed.
    case tooSoon(retryAfterSeconds: TimeInterval)
}

/// The code policy: expiry, attempt cap, backoff. No I/O, no state.
enum BearyLANPairingPolicy {

    /// A code is six digits.
    static let codeLength = 6
    /// A code lives five minutes from display.
    static let codeValiditySeconds: TimeInterval = 300
    /// After this many failed attempts the code is void and must be regenerated.
    static let maxFailedAttempts = 5
    /// Backoff after a failure: 2^(n-1) seconds, capped here.
    static let backoffBaseSeconds: TimeInterval = 1
    static let backoffMaxSeconds: TimeInterval = 16

    /// Backoff owed after `failedAttempts` failures (0 when none).
    static func backoffAfter(failedAttempts: Int) -> TimeInterval {
        guard failedAttempts > 0 else { return 0 }
        var delay = backoffBaseSeconds
        for _ in 1..<failedAttempts {
            delay = min(delay * 2, backoffMaxSeconds)
        }
        return min(delay, backoffMaxSeconds)
    }

    /// Whether a typed string is a well-formed 6-digit code (format only;
    /// says nothing about whether it matches the displayed code).
    static func isWellFormedCode(_ text: String) -> Bool {
        guard text.count == codeLength else { return false }
        return text.allSatisfy { $0.isNumber }
    }

    /// Checks a typed code. `nextAllowedAttemptAt` is the backoff gate from
    /// the previous failure (nil when no backoff is owed). The caller owns
    /// mutation: on .success it consumes the code; on .mismatch it records
    /// a failure (which voids the code at the cap).
    static func verify(
        typed: String,
        against displayed: BearyLANPairingCode,
        now: Date,
        nextAllowedAttemptAt: Date?
    ) -> BearyLANPairingVerification {
        if displayed.isVoid { return .voided }
        if now.timeIntervalSince(displayed.createdAt) > codeValiditySeconds { return .expired }
        if let gate = nextAllowedAttemptAt, now < gate {
            return .tooSoon(retryAfterSeconds: gate.timeIntervalSince(now))
        }
        guard typed == displayed.code else {
            return .mismatch(
                remainingAttempts: max(displayed.remainingAttempts - 1, 0),
                retryAfterSeconds: backoffAfter(failedAttempts: displayed.failedAttempts + 1)
            )
        }
        return .success
    }
}

// MARK: - Pairing QR payload (pure logic, unit-tested)

/// What the display side's QR code carries: the same 6-digit code shown
/// under it, plus the display device's name and peer ID so the joiner
/// can pick the exact browsed endpoint and pair straight away, without
/// typing or picking by hand. No new secret and no protocol change --
/// the peer ID is already broadcast in the Bonjour TXT record, and the
/// code keeps its 5-minute life, 5-attempt cap and backoff. Name and
/// peer ID are only selector hints (Bonjour records are not
/// authenticated); the handshake still proves the code. Payloads from
/// older builds carry no peer ID and fall back to name matching.
struct BearyLANPairingQRPayload: Equatable {
    var code: String
    var deviceName: String?
    var peerID: String? = nil

    static let scheme = "beary-pair"
    static let host = "v1"

    var encoded: String {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.host
        var items = [URLQueryItem(name: "code", value: code)]
        if let deviceName, !deviceName.isEmpty {
            items.append(URLQueryItem(name: "name", value: deviceName))
        }
        if let peerID, !peerID.isEmpty {
            items.append(URLQueryItem(name: "peer", value: peerID))
        }
        components.queryItems = items
        return components.string ?? ""
    }

    /// Parses a scanned string; nil for anything that is not a Beary
    /// pairing code (other QR codes, malformed codes, future versions).
    static func decode(_ text: String) -> BearyLANPairingQRPayload? {
        guard let components = URLComponents(string: text),
              components.scheme == scheme,
              components.host == host,
              let items = components.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value,
              BearyLANPairingPolicy.isWellFormedCode(code) else {
            return nil
        }
        let name = items.first(where: { $0.name == "name" })?.value
        let peer = items.first(where: { $0.name == "peer" })?.value
        return BearyLANPairingQRPayload(
            code: code,
            deviceName: (name?.isEmpty == false) ? name : nil,
            peerID: (peer?.isEmpty == false) ? peer : nil
        )
    }
}

// MARK: - Pairing result

/// A completed pairing. awaitingSyncConfirmation is always true: pairing
/// never starts a sync by itself (spike-5 item 5). The routing piece asks
/// the user first, then records the answer with markFirstSyncConfirmed.
struct BearyLANPairingResult {
    var peerDeviceId: String
    var peerDeviceName: String?
    var peerAccountId: Int
    var awaitingSyncConfirmation: Bool = true
}

// MARK: - Pairing manager

/// Owns codes, PSKs and pairing sessions for one local device.
final class BearyLANPairingManager {

    /// Bonjour service type for the temporary pairing listener. Distinct from
    /// the sync service (_beary-sync._tcp) so pairing never disturbs it.
    static let pairingServiceType = "_beary-pair._tcp"

    /// At most this many uncompleted pairing handshakes at once (spike-5
    /// item 3); extras are refused outright, not queued.
    static let maxConcurrentPairingHandshakes = 2

    /// Handshake timeout (TLS + hello + key exchange).
    static let pairingHandshakeTimeoutSeconds: TimeInterval = 30

    /// HKDF salt/info for deriving the temporary pairing PSK from the code.
    /// Fixed strings: both sides know only the code, so the derivation must
    /// not depend on peer IDs (those are exchanged after the handshake).
    static let pairingHKDFSalt = "lan-pairing"
    static let pairingHKDFInfo = "lan-pairing-v1"

    /// UserDefaults key for this device's stable random peer ID (not a
    /// secret; the PSK is the secret).
    static let localPeerIDDefaultsKey = "beary.lan.peer-id"

    /// Shared instance for the app (Keychain store, persisted peer ID).
    static let shared: BearyLANPairingManager = {
        BearyLANPairingManager(
            store: BearyLANKeychainPSKStore(),
            localPeerID: persistedLocalPeerID(),
            localDeviceName: UIDevice.current.name
        )
    }()

    private static func persistedLocalPeerID() -> String {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: localPeerIDDefaultsKey), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: localPeerIDDefaultsKey)
        return fresh
    }

    private let store: BearyLANPairingPSKStore
    let localPeerID: String
    let localDeviceName: String

    /// The code currently on screen, if any. Nil once consumed, expired or voided.
    private(set) var currentCode: BearyLANPairingCode?
    /// Backoff gate from the last failure (nil when no backoff is owed).
    private(set) var nextAllowedAttemptAt: Date?

    /// Failure count for the code on screen. The displaying device reads this
    /// to show "N failed attempts" and the voided state (spike-5 item 4).
    var pairingFailureCount: Int { currentCode?.failedAttempts ?? 0 }

    /// Fires on every failure-count change (display side updates its UI).
    var onPairingFailureCountChanged: ((Int) -> Void)?

    /// Peer device IDs whose first full sync the user has explicitly confirmed.
    /// Persisted in UserDefaults (not the Keychain): confirmation is a
    /// preference, not a credential. Piece 1 kept this in-memory only, which
    /// re-armed the gate on every launch and silently left LAN auto-sync
    /// dead after a restart — the gate is per pairing, confirmed once, and
    /// cleared by unpair.
    private var firstSyncConfirmedPeerIDs: Set<String> = []

    /// UserDefaults key holding the confirmed first-sync peer IDs.
    private static let firstSyncConfirmedDefaultsKey = "beary.lan.first-sync-confirmed"

    /// Whether peer-to-peer (AWDL) link technologies are offered. True in
    /// production; loopback tests set it false (simulator has no AWDL —
    /// see BearyLANSync.peerToPeerEnabled).
    var peerToPeerEnabled = true

    /// Sessions currently handshaking (display side). Enforces the concurrency cap.
    private var activeSessions: [BearyLANPairingSession] = []
    /// In-flight handshakes (display side). Counted separately from sessions
    /// so a session that already finished its hello does not hold the cap.
    private var handshakeCount = 0
    private let lock = NSLock()

    init(store: BearyLANPairingPSKStore, localPeerID: String, localDeviceName: String) {
        self.store = store
        self.localPeerID = localPeerID
        self.localDeviceName = localDeviceName
        self.firstSyncConfirmedPeerIDs = Self.loadConfirmedPeerIDs()
    }

    /// Loads the persisted first-sync confirmations (tolerates a missing or
    /// malformed value: the gate simply re-arms for every peer).
    private static func loadConfirmedPeerIDs() -> Set<String> {
        guard let ids = UserDefaults.standard.array(forKey: firstSyncConfirmedDefaultsKey) as? [String] else {
            return []
        }
        return Set(ids)
    }

    /// Persists the confirmed set. Call with the lock held.
    private func persistConfirmedPeerIDsLocked() {
        UserDefaults.standard.set(Array(firstSyncConfirmedPeerIDs), forKey: Self.firstSyncConfirmedDefaultsKey)
    }

    // MARK: Code lifecycle

    /// Generates a fresh 6-digit code (system RNG, zero-padded) and puts it
    /// on screen, resetting failures and backoff. Any previous code is void.
    @discardableResult
    func generateCode(now: Date = Date()) -> BearyLANPairingCode {
        let number = Int.random(in: 0..<1_000_000)
        let code = String(format: "%06d", number)
        let fresh = BearyLANPairingCode(code: code, createdAt: now)
        currentCode = fresh
        nextAllowedAttemptAt = nil
        return fresh
    }

    /// Checks a typed code against the displayed one. Consumes the code on
    /// success; records a failure (possibly voiding it) on mismatch.
    func verifyTypedCode(_ typed: String, now: Date = Date()) -> BearyLANPairingVerification {
        guard var displayed = currentCode else { return .voided }
        var outcome = BearyLANPairingPolicy.verify(
            typed: typed, against: displayed, now: now,
            nextAllowedAttemptAt: nextAllowedAttemptAt
        )
        switch outcome {
        case .success:
            currentCode = nil
            nextAllowedAttemptAt = nil
        case .mismatch:
            displayed.failedAttempts += 1
            if displayed.failedAttempts >= BearyLANPairingPolicy.maxFailedAttempts {
                displayed.isVoid = true
                currentCode = nil
                nextAllowedAttemptAt = nil
                outcome = .voided
                BearyLog.debug(tag: "LANPairing", message: "code voided after max failed attempts")
            } else {
                let backoff = BearyLANPairingPolicy.backoffAfter(failedAttempts: displayed.failedAttempts)
                nextAllowedAttemptAt = now.addingTimeInterval(backoff)
                currentCode = displayed
            }
            onPairingFailureCountChanged?(pairingFailureCount)
            BearyLog.debug(tag: "LANPairing", message: "pairing failure count=\(pairingFailureCount)")
        case .expired:
            currentCode = nil
            nextAllowedAttemptAt = nil
        case .voided, .tooSoon:
            break
        }
        return outcome
    }

    /// Records a failed handshake attempt against the displayed code (a peer
    /// that connected with the wrong code-derived PSK fails the TLS handshake
    /// before any hello; the displaying side counts the dead connection).
    /// Returns false when the code was just voided by this failure.
    @discardableResult
    func recordFailedHandshake(now: Date = Date()) -> Bool {
        guard var displayed = currentCode else { return false }
        displayed.failedAttempts += 1
        if displayed.failedAttempts >= BearyLANPairingPolicy.maxFailedAttempts {
            currentCode = nil
            nextAllowedAttemptAt = nil
            onPairingFailureCountChanged?(0)
            BearyLog.debug(tag: "LANPairing", message: "code voided after max failed attempts")
            return false
        }
        let backoff = BearyLANPairingPolicy.backoffAfter(failedAttempts: displayed.failedAttempts)
        nextAllowedAttemptAt = now.addingTimeInterval(backoff)
        currentCode = displayed
        onPairingFailureCountChanged?(pairingFailureCount)
        BearyLog.debug(tag: "LANPairing", message: "pairing failure count=\(pairingFailureCount)")
        return true
    }

    /// Whether a new pairing handshake may start right now. The display
    /// listener checks this before accepting a connection, so the failure
    /// backoff above is enforced on the network path too -- not only when
    /// a hello arrives. A refused connection is not counted as a failed
    /// attempt: an attacker hammering during the backoff must not burn
    /// the remaining guesses, and the legitimate joiner can simply retry
    /// once the window passes. False also covers no live code (consumed,
    /// voided or expired): those handshakes are refused the same way.
    func pairingHandshakeAllowed(now: Date = Date()) -> Bool {
        guard let displayed = currentCode, !displayed.isVoid else { return false }
        if now.timeIntervalSince(displayed.createdAt) > BearyLANPairingPolicy.codeValiditySeconds {
            return false
        }
        if let gate = nextAllowedAttemptAt, now < gate { return false }
        return true
    }

    // MARK: Keys

    /// Derives the temporary pairing PSK from a code (HKDF-SHA256, 32 bytes).
    /// Deterministic: both sides derive the same PSK from the same code.
    static func derivePairingPSK(code: String) -> Data {
        let input = SymmetricKey(data: Data(code.utf8))
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: input,
            salt: Data(pairingHKDFSalt.utf8),
            info: Data(pairingHKDFInfo.utf8),
            outputByteCount: BearyLANPairingConstants.pskByteCount
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    /// Generates a fresh random 256-bit PSK (the long-lived pairing secret).
    static func generatePSK() -> Data {
        let key = SymmetricKey(size: .bits256)
        return key.withUnsafeBytes { Data($0) }
    }

    // MARK: Pairing records

    /// Stores a pairing (both sides call this after the handshake).
    @discardableResult
    func savePairing(accountId: Int, peerDeviceId: String, peerDeviceName: String?, peerAccountId: Int, psk: Data) -> Bool {
        let record = BearyLANPairedDevice(
            accountId: accountId,
            peerDeviceId: peerDeviceId,
            peerDeviceName: peerDeviceName,
            peerAccountId: peerAccountId,
            pskBase64: psk.base64EncodedString(),
            pairedAtMs: Date().timeIntervalSince1970 * 1000
        )
        return store.save(record)
    }

    /// Every pairing on this device. accountId is retained for call-site
    /// compatibility and no longer filters: pairings belong to the device,
    /// not to whichever account was signed in when they were made.
    func pairedDevices(accountId: Int) -> [BearyLANPairedDevice] {
        return store.loadAll(accountId: accountId)
    }

    /// True when a pairing exists for this peer with a usable PSK. The PSK
    /// is the whole credential: peerAccountId is accepted for call-site
    /// compatibility (and old peers still send their uid) but never
    /// compared, so a peer that switched accounts -- or paired as a guest
    /// -- stays paired instead of being forced to pair again.
    func isPairingValid(accountId: Int, peerDeviceId: String, peerAccountId: Int) -> Bool {
        guard let record = store.load(accountId: accountId, peerDeviceId: peerDeviceId) else {
            return false
        }
        return record.pskData != nil
    }

    /// Unpair: deletes the local PSK. The other side can no longer connect.
    /// Also kills in-flight LAN rounds and closes a live socket to the
    /// revoked peer (via BearySyncRouter), and clears its first-sync
    /// confirmation (a re-pair starts unconfirmed again).
    @discardableResult
    func unpair(accountId: Int, peerDeviceId: String) -> Bool {
        lock.lock()
        firstSyncConfirmedPeerIDs.remove(peerDeviceId)
        persistConfirmedPeerIDsLocked()
        lock.unlock()
        let removed = store.remove(accountId: accountId, peerDeviceId: peerDeviceId)
        if removed {
            BearySyncRouter.notePairingRevoked(accountId: accountId, peerDeviceId: peerDeviceId)
        }
        return removed
    }

    // MARK: First-sync confirmation (spike-5 item 5)

    /// Records the user's explicit confirmation for the first full sync with
    /// this peer. Pairing alone never calls this; the routing piece asks
    /// first and calls it only on yes (a user-tapped manual sync counts as
    /// confirmation). Persisted: confirmed once per pairing, not per launch.
    func markFirstSyncConfirmed(peerDeviceId: String) {
        lock.lock()
        firstSyncConfirmedPeerIDs.insert(peerDeviceId)
        persistConfirmedPeerIDsLocked()
        lock.unlock()
    }

    func isFirstSyncConfirmed(peerDeviceId: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return firstSyncConfirmedPeerIDs.contains(peerDeviceId)
    }

    // MARK: Sessions

    /// Starts displaying the current code: opens the temporary pairing
    /// listener (code-derived TLS-PSK) and accepts handshakes. Returns nil
    /// when no code is on screen or the concurrency cap is already hit.
    func startDisplaying(accountId: Int) -> BearyLANPairingSession? {
        guard let code = currentCode else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard activeSessions.count < Self.maxConcurrentPairingHandshakes else { return nil }
        let session = BearyLANPairingSession(
            manager: self, accountId: accountId, code: code.code
        )
        activeSessions.append(session)
        session.onFinished = { [weak self, weak session] in
            guard let self, let session else { return }
            self.lock.lock()
            self.activeSessions.removeAll { $0 === session }
            self.lock.unlock()
        }
        session.startListening()
        return session
    }

    /// Joins a displayed code: connects to the displaying device's pairing
    /// endpoint with the code-derived PSK and exchanges the real PSK.
    /// A wrong code fails the TLS handshake and reports failure; the
    /// displaying side counts that attempt.
    func join(
        code: String,
        endpoint: NWEndpoint,
        accountId: Int,
        completion: @escaping (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void
    ) {
        guard BearyLANPairingPolicy.isWellFormedCode(code) else {
            completion(.failure(.malformedCode))
            return
        }
        let session = BearyLANPairingSession(manager: self, accountId: accountId, code: code)
        lock.lock()
        activeSessions.append(session)
        lock.unlock()
        session.onFinished = { [weak self, weak session] in
            guard let self, let session else { return }
            self.lock.lock()
            self.activeSessions.removeAll { $0 === session }
            self.lock.unlock()
        }
        session.join(endpoint: endpoint, completion: completion)
    }
}

/// Errors from the joining side of a pairing attempt. No detail is ever
/// shown to the user beyond the display side's failure count.
enum BearyLANPairingError: Error {
    case malformedCode
    case handshakeFailed
    case timeout
    case codeVoided
}

/// Named constants shared by the pairing policy and the session.
enum BearyLANPairingConstants {
    /// Long-lived pairing PSK length in bytes (256 bits).
    static let pskByteCount = 32
    /// Identity bytes presented with a PSK in the TLS handshake (the peer
    /// device ID, UTF-8). The listener matches the identity to its PSK.
    /// Fixed TLS identity for the pairing handshake. Both sides register
    /// the code-derived PSK under this one identity: the display side cannot
    /// know the joiner's device ID in advance, and the joiner must present
    /// the identity the listener registered (a mismatch fails the TLS
    /// handshake outright). The real peer identity is confirmed in the
    /// pair-hello payload, not at TLS.
    static let pairingTLSIdentity = "lan-pair"

    static func pairingIdentityData() -> Data {
        return pairingTLSIdentity.data(using: .utf8) ?? Data()
    }

    static func pskIdentityData(peerDeviceId: String) -> Data {
        return Data(peerDeviceId.utf8)
    }
}

// MARK: - Pairing session (one handshake, either side)

/// One pairing handshake over a temporary TLS-PSK connection.
///
/// Display side: listens on the pairing service with the code-derived PSK,
/// expects a pair-hello, then generates the real PSK, sends it, and stores
/// the pairing. Join side: connects with the code-derived PSK, sends its
/// hello, stores the PSK it receives.
///
/// Message shapes (JSON, via BearyLANMessage):
///   pair-hello { peerDeviceId, peerDeviceName, accountId }
///   pair-key   { pskBase64, peerDeviceId, peerDeviceName, accountId }
///   pair-error { reason }  ("code-voided" when the display side voided the code)
/// accountId is the sender's current uid (0 as guest), sent only so an older
/// peer that still checks it can pair during the transition; this build
/// stores it on the record but never validates it, and accepts its absence.
final class BearyLANPairingSession {

    private weak var manager: BearyLANPairingManager?
    private let accountId: Int
    private let code: String

    private var listener: NWListener?
    private var connections: [BearyLANConnection] = []
    private var finished = false
    private let lock = NSLock()

    /// Fires once when the session ends (success or failure) so the manager
    /// can drop it from the active set.
    var onFinished: (() -> Void)?

    /// The endpoint the display side listens on (join side reads this in tests
    /// and in production via the pairing-service browse).
    var listeningEndpoint: NWEndpoint? {
        // NWListener.port is 0 (not nil) until the listener has bound, so
        // a nil check alone hands the joiner 127.0.0.1:0 — its connect then
        // stalls in .waiting (EADDRNOTAVAIL). Only expose a bound port.
        guard let port = listener?.port, port.rawValue != 0 else { return nil }
        return .hostPort(host: .ipv4(IPv4Address.loopback), port: port)
    }

    init(manager: BearyLANPairingManager, accountId: Int, code: String) {
        self.manager = manager
        self.accountId = accountId
        self.code = code
    }

    // MARK: Display side

    /// Opens the pairing listener. Callers must already hold a code (see
    /// BearyLANPairingManager.startDisplaying, which enforces the cap).
    func startListening() {
        let psk = BearyLANPairingManager.derivePairingPSK(code: code)
        let parameters = BearyLANSync.tlsParameters(
            psk: psk, identity: BearyLANPairingConstants.pairingIdentityData(),
            includePeerToPeer: manager?.peerToPeerEnabled ?? true
        )
        guard let listener = try? NWListener(using: parameters) else { return }
        let txt = NWTXTRecord([
            BearyLANConstants.txtPeerID: manager?.localPeerID ?? "",
            BearyLANConstants.txtDeviceName: manager?.localDeviceName ?? "",
            BearyLANConstants.txtProtocolVersion: String(BearyLANConstants.protocolVersion),
        ])
        listener.service = NWListener.Service(
            name: manager?.localDeviceName, type: Self.pairingServiceType, txtRecord: txt
        )
        self.listener = listener
        listener.newConnectionHandler = { [weak self] newConnection in
            self?.handleIncoming(newConnection)
        }
        listener.start(queue: BearyLANSync.queue)
    }

    private static var pairingServiceType: String { BearyLANPairingManager.pairingServiceType }

    private func handleIncoming(_ nwConnection: NWConnection) {
        guard let manager else {
            nwConnection.cancel()
            return
        }
        // Rate limit (spike-5 item 2, enforced at the door): during the
        // failure backoff -- or once the code is consumed, voided or
        // expired -- refuse the connection before any TLS handshake, so
        // guesses cannot be fired faster than the backoff allows. The
        // refusal is not a failed attempt and does not count against
        // the code; the listener stays up for a retry after the window.
        guard manager.pairingHandshakeAllowed() else {
            BearyLog.debug(tag: "LANPairing", message: "pairing handshake refused by rate limit")
            nwConnection.cancel()
            return
        }
        // Concurrency cap (spike-5 item 3): refuse extras outright.
        if manager.activeHandshakeCount >= BearyLANPairingManager.maxConcurrentPairingHandshakes {
            nwConnection.cancel()
            return
        }
        manager.noteHandshakeStarted()
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: true)
        // Per-connection state: the listener survives failed handshakes
        // (only a voided code closes it), so hello/accounting state must not
        // live on the session.
        var didHelloForThisConnection = false
        // One connection is one guess: the timeout path closes the
        // connection, which then also reports failure -- count it once.
        var didCountFailureForThisConnection = false
        let accounting = BearyLANHandshakeAccounting(manager: manager)
        connection.onMessage = { [weak self, weak manager] message in
            guard let self, let manager else { return }
            if message.kind == BearyLANMessage.Kind.pairHello {
                didHelloForThisConnection = true
            }
            self.handleDisplayMessage(message, manager: manager, accounting: accounting, on: connection)
        }
        connection.onFailed = { [weak self, weak manager] in
            guard let self, let manager else { return }
            // A peer that never got past the TLS handshake (wrong code) lands
            // here: count it against the displayed code. The listener stays
            // up for the next attempt; only a voided code ends the session.
            var codeAlive = true
            if !didHelloForThisConnection && !didCountFailureForThisConnection {
                didCountFailureForThisConnection = true
                codeAlive = manager.recordFailedHandshake()
            }
            accounting.end()
            if !codeAlive {
                self.finish()
            }
        }
        connections.append(connection)
        connection.start()
        // Handshake timeout: a peer that connects but never says hello still
        // counts as a failed attempt when the timer fires. The connection is
        // closed, but the listener stays up unless the code is voided.
        BearyLANSync.queue.asyncAfter(deadline: .now() + BearyLANPairingManager.pairingHandshakeTimeoutSeconds) { [weak self, weak manager, weak connection] in
            guard let self, let manager, let connection else { return }
            self.lock.lock()
            let done = self.finished || didHelloForThisConnection
            self.lock.unlock()
            if !done && !didCountFailureForThisConnection {
                didCountFailureForThisConnection = true
                let codeAlive = manager.recordFailedHandshake()
                accounting.end()
                connection.close()
                if !codeAlive {
                    self.finish()
                }
            }
        }
    }

    private func handleDisplayMessage(
        _ message: BearyLANMessage, manager: BearyLANPairingManager,
        accounting: BearyLANHandshakeAccounting, on connection: BearyLANConnection
    ) {
        guard message.kind == BearyLANMessage.Kind.pairHello,
              let payload = message.payload,
              let peerDeviceId = payload["peerDeviceId"] as? String,
              !peerDeviceId.isEmpty else {
            return
        }
        // Not validated (single bucket); stored for record compatibility.
        // Absent or guest reads as 0.
        let peerAccountId = payload["accountId"] as? Int ?? 0
        // The TLS handshake already proved the peer knows the code; the hello
        // binds the code to this peer. Consume the code (one-time use). If
        // the code has expired or been voided since display, refuse instead
        // of handing out a PSK.
        guard case .success = manager.verifyTypedCode(code) else {
            finish()
            return
        }
        let psk = BearyLANPairingManager.generatePSK()
        let peerDeviceName = payload["peerDeviceName"] as? String
        // 保存失败不发长期密钥、不报成功，避免假配对。
        guard manager.savePairing(
            accountId: accountId, peerDeviceId: peerDeviceId,
            peerDeviceName: peerDeviceName, peerAccountId: peerAccountId, psk: psk
        ) else {
            finish()
            return
        }
        let reply = BearyLANMessage(
            id: message.id, kind: BearyLANMessage.Kind.pairKey, op: nil,
            payload: [
                "pskBase64": psk.base64EncodedString(),
                "peerDeviceId": manager.localPeerID,
                "peerDeviceName": manager.localDeviceName,
                "accountId": accountId,
            ]
        )
        connection.sendMessage(reply) { [weak self, weak manager] _ in
            guard let self, let manager else { return }
            self.finish()
            accounting.end()
            let result = BearyLANPairingResult(
                peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
                peerAccountId: peerAccountId, awaitingSyncConfirmation: true
            )
            self.onPaired?(result)
        }
    }

    /// Display-side completion (set by the caller driving startDisplaying).
    var onPaired: ((BearyLANPairingResult) -> Void)?

    // MARK: Join side

    /// Connects to the displaying device's pairing endpoint and runs the
    /// join half of the handshake.
    func join(
        endpoint: NWEndpoint,
        completion: @escaping (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void
    ) {
        guard let manager else {
            completion(.failure(.handshakeFailed))
            return
        }
        let psk = BearyLANPairingManager.derivePairingPSK(code: code)
        let parameters = BearyLANSync.tlsParameters(
            psk: psk, identity: BearyLANPairingConstants.pairingIdentityData(),
            includePeerToPeer: manager.peerToPeerEnabled
        )
        let nwConnection = NWConnection(to: endpoint, using: parameters)
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: false)
        var completed = false
        let completeOnce: (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void = { result in
            guard !completed else { return }
            completed = true
            completion(result)
        }
        connection.onMessage = { [weak self, weak manager] message in
            guard let self, let manager else { return }
            guard message.kind == BearyLANMessage.Kind.pairKey,
                  let payload = message.payload,
                  let pskBase64 = payload["pskBase64"] as? String,
                  let psk = Data(base64Encoded: pskBase64),
                  let peerDeviceId = payload["peerDeviceId"] as? String else {
                completeOnce(.failure(.handshakeFailed))
                self.finish()
                return
            }
            // Not validated (single bucket); stored for record
            // compatibility. Absent or guest reads as 0.
            let peerAccountId = payload["accountId"] as? Int ?? 0
            let peerDeviceName = payload["peerDeviceName"] as? String
            guard manager.savePairing(
                accountId: self.accountId, peerDeviceId: peerDeviceId,
                peerDeviceName: peerDeviceName, peerAccountId: peerAccountId, psk: psk
            ) else {
                completeOnce(.failure(.handshakeFailed))
                self.finish()
                return
            }
            let result = BearyLANPairingResult(
                peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
                peerAccountId: peerAccountId, awaitingSyncConfirmation: true
            )
            completeOnce(.success(result))
            self.finish()
        }
        connection.onFailed = { [weak self] in
            completeOnce(.failure(.handshakeFailed))
            self?.finish()
        }
        connection.onReady = { [weak self, weak manager] in
            guard let self, let manager else { return }
            let hello = BearyLANMessage(
                id: UUID().uuidString, kind: BearyLANMessage.Kind.pairHello, op: nil,
                payload: [
                    "peerDeviceId": manager.localPeerID,
                    "peerDeviceName": manager.localDeviceName,
                    "accountId": self.accountId,
                ]
            )
            connection.sendMessage(hello) { _ in }
        }
        connections.append(connection)
        connection.start()
        BearyLANSync.queue.asyncAfter(deadline: .now() + BearyLANPairingManager.pairingHandshakeTimeoutSeconds) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let done = self.finished
            self.lock.unlock()
            if !done {
                completeOnce(.failure(.timeout))
                self.finish()
            }
        }
    }

    // MARK: Teardown

    /// Stops a displayed code early (the user dismissed the code sheet):
    /// cancels the listener and drops the session from the manager's active
    /// set, so the slot is free for the next code. Pairing that already
    /// finished is unaffected (finish is idempotent).
    func cancel() {
        finish()
    }

    private func finish() {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        lock.unlock()
        for held in connections {
            held.close()
        }
        connections.removeAll()
        listener?.cancel()
        listener = nil
        onFinished?()
    }
}

// MARK: - Manager handshake bookkeeping (display side)

extension BearyLANPairingManager {
    /// In-flight handshakes (display side).
    var activeHandshakeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return handshakeCount
    }

    fileprivate func noteHandshakeStarted() {
        lock.lock()
        handshakeCount += 1
        lock.unlock()
    }

    fileprivate func noteHandshakeEnded() {
        lock.lock()
        handshakeCount = max(handshakeCount - 1, 0)
        lock.unlock()
    }
}

// MARK: - Per-handshake accounting

/// Idempotent release of one handshake-accounting slot. One instance per
/// accepted connection (the display listener survives failed handshakes, so
/// the slot must not live on the session).
final class BearyLANHandshakeAccounting {
    private weak var manager: BearyLANPairingManager?
    private var done = false
    private let lock = NSLock()

    init(manager: BearyLANPairingManager) {
        self.manager = manager
    }

    func end() {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        manager?.noteHandshakeEnded()
    }
}
