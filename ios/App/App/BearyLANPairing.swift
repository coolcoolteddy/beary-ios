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
// Wire shape (SPAKE2, RFC 9382; see BearyLANSPAKE2 below):
//   code -> SPAKE2 (P-256) over plain TCP -> mutual confirmation ->
//   identity + random 256-bit PSK exchanged inside the sealed channel
//   the SPAKE2 output keys -> stored per peer device ID.
// The code never keys a transport and is never sent: a captured
// handshake cannot be enumerated offline (the previous HKDF-to-TLS-PSK
// shape could -- fixed salt, 1,000,000 codes, seconds of work -- and
// yielded the long-lived PSK). Each guess now needs a fresh online
// run, bounded by the attempt cap and backoff below. The 6-digit
// typing/scanning experience is unchanged, and the sync transport
// keeps its TLS-PSK with the long-lived PSK.
//
// SPIKE-5 TIGHTENING (corrects DESIGN.md section 10 item 5, whose "risk
// acceptable" is wrong -- 5 minutes + one-time use bounds the window but not
// the number of guesses inside it):
//   1. At most 5 failed attempts per code, then the code is void and must be
//      regenerated (failure counts per code, not per peer -- an attacker can
//      reconnect under a new peer ID). With SPAKE2 this cap is the whole
//      guessing budget: there is no offline shortcut around it.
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
        return text.allSatisfy(isASCIIDigit)
    }

    // The displayed code and handshake use ASCII bytes. Keep typing, pasting,
    // QR decoding and the join preflight on the same format rule.
    static func isASCIIDigit(_ character: Character) -> Bool {
        guard let value = character.asciiValue else { return false }
        return (48...57).contains(value)
    }

    static func inputDigits(_ text: String) -> String {
        String(text.filter(isASCIIDigit).prefix(codeLength))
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
/// typing or picking by hand; scanning runs the same SPAKE2 handshake
/// as typing. No new secret and no protocol change -- the peer ID is
/// already broadcast in the Bonjour TXT record, and the code keeps its
/// 5-minute life, 5-attempt cap and backoff. Name and peer ID are only
/// selector hints (Bonjour records are not authenticated); the
/// handshake still proves the code. Payloads from older builds carry
/// no peer ID and fall back to name matching.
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
    /// Versioned with the SPAKE2 handshake: a build still speaking
    /// the old code-derived TLS-PSK simply never discovers this
    /// listener (and vice versa), so there is no downgrade path back
    /// to the offline-enumerable handshake. Declared in Info.plist
    /// NSBonjourServices alongside the sync/discovery types.
    static let pairingServiceType = "_beary-pair2._tcp"

    /// Pairing wire version advertised in the TXT record.
    static let pairingProtocolVersion = 2

    /// At most this many uncompleted pairing handshakes at once (spike-5
    /// item 3); extras are refused outright, not queued.
    static let maxConcurrentPairingHandshakes = 2

    /// Handshake timeout (SPAKE2 + confirmation + key exchange).
    static let pairingHandshakeTimeoutSeconds: TimeInterval = 30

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
    /// with the wrong code fails SPAKE2 confirmation, or vanishes before
    /// authenticating; the displaying side counts the dead connection).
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
    /// listener (SPAKE2 over plain TCP) and accepts handshakes. Returns nil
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
    /// endpoint, runs SPAKE2 with the code, and exchanges the real PSK
    /// inside the sealed channel. A wrong code fails confirmation and
    /// reports failure; the displaying side counts that attempt.
    func join(
        code: String,
        endpoint: NWEndpoint,
        accountId: Int,
        attempt: BearyLANJoinAttempt = BearyLANJoinAttempt(),
        completion: @escaping (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void
    ) {
        guard BearyLANPairingPolicy.isWellFormedCode(code) else {
            completion(.failure(.malformedCode))
            return
        }
        guard attempt.isPending else { completion(.failure(.handshakeFailed)); return }
        let session = BearyLANPairingSession(manager: self, accountId: accountId, code: code)
        lock.lock()
        activeSessions.append(session)
        lock.unlock()
        session.onFinished = { [weak self, weak session] in
            attempt.settle()
            guard let self, let session else { return }
            self.lock.lock()
            self.activeSessions.removeAll { $0 === session }
            self.lock.unlock()
        }
        // Cancellation revokes permission synchronously; network objects are
        // then closed on the same serial queue as the handshake callbacks.
        attempt.installCancellation { [weak session] in
            BearyLANSync.queue.async { [weak session] in session?.cancel() }
        }
        BearyLANSync.queue.async {
            session.join(endpoint: endpoint, attempt: attempt, completion: completion)
        }
    }
}

/// The UI can revoke admission immediately even while a network callback is
/// already queued. The durable store write and cancellation share this exact
/// gate: a completed write wins only if it preceded cancellation.
final class BearyLANJoinAttempt {
    private enum State: Equatable { case pending, cancelled, settled }
    private let lock = NSLock()
    private var state = State.pending
    private var cancellation: (() -> Void)?

    var isPending: Bool {
        lock.lock(); defer { lock.unlock() }
        return state == .pending
    }

    func installCancellation(_ action: @escaping () -> Void) {
        lock.lock()
        if state == .pending {
            cancellation = action
            lock.unlock()
        } else {
            let cancelled = state == .cancelled
            lock.unlock()
            if cancelled { action() }
        }
    }

    func cancel() {
        lock.lock()
        guard state == .pending else { lock.unlock(); return }
        state = .cancelled
        let action = cancellation
        cancellation = nil
        lock.unlock()
        action?()
    }

    func commit(_ write: () -> Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard state == .pending else { return false }
        let stored = write()
        state = .settled
        cancellation = nil
        return stored
    }

    func settle() {
        lock.lock(); defer { lock.unlock() }
        if state == .pending { state = .settled }
        cancellation = nil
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
    static func pskIdentityData(peerDeviceId: String) -> Data {
        return Data(peerDeviceId.utf8)
    }
}

// MARK: - SPAKE2 pairing handshake (RFC 9382)
//
// Why this exists: the 6-digit code used to be stretched with HKDF into a
// TLS-PSK. Anyone on the same Wi-Fi who captured that handshake could
// enumerate all 1,000,000 codes offline in seconds (fixed salt, no slow
// hash), recover the temporary PSK, decrypt the long-lived pairing PSK
// inside, and impersonate a paired device. SPAKE2 is a balanced PAKE:
// the code only masks ephemeral Diffie-Hellman shares, so a captured
// transcript gives an offline attacker nothing to test a guess against
// (each guess needs a fresh online run, which the 5-attempt cap and
// backoff above already bound). The long-lived PSK then travels inside
// an AES-GCM channel keyed from the SPAKE2 output, never under a
// code-derived key.
//
// Construction: SPAKE2-P256-SHA256-HKDF-HMAC exactly as RFC 9382
// specifies it -- the RFC's M/N points, transcript encoding, key
// schedule and HMAC confirmation, pinned by the RFC Appendix B test
// vector in BearyLANSyncTests. CryptoKit exposes ECDH only, not the
// point addition SPAKE2 needs, and the app carries no third-party
// crypto dependency, so the P-256 group arithmetic is implemented here
// (Montgomery multiplication, Jacobian coordinates, double-and-add-
// always scalar multiplication). Hashing, HKDF, HMAC and AES-GCM all
// come from CryptoKit. This is a standard construction, not a new
// protocol; the only application choices are the ones RFC 9382 leaves
// to the application: how w is derived from the code, the role
// identities, and the confirmation AAD (which binds the protocol
// version, so a future downgrade cannot reuse these confirmations).
//
// Roles: the joining device is A (goes first, uses M), the displaying
// device is B (uses N). Identities are fixed role strings: neither side
// knows the other's device ID before the handshake, and the real peer
// identity is exchanged inside the sealed channel afterwards, so a
// man-in-the-middle without the code cannot substitute it.

/// One SPAKE2 run for the pairing handshake, either role.
enum BearyLANSPAKE2 {

    /// Role identity of the joining device (party A).
    static let joinerIdentity = "beary-lan-pair-joiner"
    /// Role identity of the displaying device (party B).
    static let displayIdentity = "beary-lan-pair-display"
    /// Confirmation AAD: binds confirmations to this protocol version.
    static let confirmationAAD = Data("beary-lan-pairing-v2".utf8)

    /// What a finished run yields: the session key Ke plus both
    /// confirmation tags (send own, expect the peer's).
    struct Output {
        var ke: Data
        var ownConfirmation: Data
        var expectedPeerConfirmation: Data
        /// SHA-256 of the transcript; salts the sealed-channel keys.
        var transcriptHash: Data
    }

    /// One side's in-progress run. The ephemeral scalar and w never
    /// leave this value; only ownShare goes on the wire.
    struct Session {
        let isJoiner: Bool
        let ownShare: Data
        fileprivate let w: Data
        fileprivate let ephemeral: Data
        fileprivate let identityA: String
        fileprivate let identityB: String
        fileprivate let aad: Data

        /// Completes the run against the peer's share. Nil when the
        /// share is not a valid P-256 point or the shared element is
        /// the identity (RFC 9382 group-membership check).
        func finish(peerShare: Data) -> Output? {
            guard let peerPoint = BearyP256Point.decode(peerShare) else {
                return nil
            }
            // Unmask the peer share, then multiply by our ephemeral:
            // A computes x*(pB - w*N), B computes y*(pA - w*M).
            let mask = isJoiner ? BearyP256Point.n : BearyP256Point.m
            let unmasked = peerPoint.adding(
                BearyP256Point.scalarMultiply(w, mask).negated()
            )
            let shared = BearyP256Point.scalarMultiply(ephemeral, unmasked)
            guard let sharedEncoded = shared.encode() else { return nil }
            let shareA = isJoiner ? ownShare : peerShare
            let shareB = isJoiner ? peerShare : ownShare
            var transcript = Data()
            for field in [
                Data(identityA.utf8), Data(identityB.utf8),
                shareA, shareB, sharedEncoded, w,
            ] {
                var length = UInt64(field.count).littleEndian
                transcript.append(Data(bytes: &length, count: 8))
                transcript.append(field)
            }
            let digest = Data(SHA256.hash(data: transcript))
            let ke = Data(digest.prefix(16))
            let ka = Data(digest.suffix(16))
            var confirmationInfo = Data("ConfirmationKeys".utf8)
            confirmationInfo.append(aad)
            let confirmationKeys = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: ka),
                salt: Data(),
                info: confirmationInfo,
                outputByteCount: 32
            ).withUnsafeBytes { Data($0) }
            let confirmA = HMAC<SHA256>.authenticationCode(
                for: transcript,
                using: SymmetricKey(data: confirmationKeys.prefix(16))
            ).withUnsafeBytes { Data($0) }
            let confirmB = HMAC<SHA256>.authenticationCode(
                for: transcript,
                using: SymmetricKey(data: confirmationKeys.suffix(16))
            ).withUnsafeBytes { Data($0) }
            return Output(
                ke: ke,
                ownConfirmation: isJoiner ? confirmA : confirmB,
                expectedPeerConfirmation: isJoiner ? confirmB : confirmA,
                transcriptHash: digest
            )
        }
    }

    /// Derives the password scalar w from the 6-digit code: HKDF-SHA256
    /// expanded to 40 bytes (64 bits past the group order, per the
    /// bias guidance RFC 9382 cites) and reduced modulo the group
    /// order. Deterministic on both sides; the code itself is never
    /// sent or used as a key anywhere.
    static func passwordScalar(code: String) -> Data {
        let expanded = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: Data(code.utf8)),
            salt: Data("beary-lan-pair-spake2-v2".utf8),
            info: Data("w".utf8),
            outputByteCount: 40
        ).withUnsafeBytes { Data($0) }
        var scalar = BearyP256Scalar.reduceModuloOrder(expanded)
        if scalar.allSatisfy({ $0 == 0 }) {
            // Probability ~2^-256; w must not be zero (the share would
            // go out unmasked), and both sides derive the same fix-up.
            scalar[scalar.count - 1] = 1
        }
        return scalar
    }

    /// Starts a run for a typed/scanned code with a fresh ephemeral.
    static func start(code: String, isJoiner: Bool) -> Session? {
        start(
            w: passwordScalar(code: code),
            ephemeral: BearyP256Scalar.random(),
            isJoiner: isJoiner,
            identityA: joinerIdentity,
            identityB: displayIdentity,
            aad: confirmationAAD
        )
    }

    /// Starts a run from explicit w/ephemeral/identities. Production
    /// goes through start(code:isJoiner:); this seam exists so the RFC
    /// 9382 test vector can pin the construction byte for byte.
    static func start(
        w: Data, ephemeral: Data, isJoiner: Bool,
        identityA: String, identityB: String, aad: Data
    ) -> Session? {
        guard w.count == 32, ephemeral.count == 32,
              BearyP256Scalar.isValid(ephemeral) else {
            return nil
        }
        let mask = isJoiner ? BearyP256Point.m : BearyP256Point.n
        let share = BearyP256Point.scalarMultiply(w, mask).adding(
            BearyP256Point.scalarMultiply(ephemeral, .generator)
        )
        guard let ownShare = share.encode() else { return nil }
        return Session(
            isJoiner: isJoiner, ownShare: ownShare, w: w,
            ephemeral: ephemeral, identityA: identityA,
            identityB: identityB, aad: aad
        )
    }

    /// Constant-time equality for confirmation tags.
    static func confirmationsMatch(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for index in lhs.indices {
            difference |= lhs[index] ^ rhs[index]
        }
        return difference == 0
    }

    // MARK: Sealed channel (identity + long-lived PSK)

    /// Direction label bound into the channel key and AAD, so a sealed
    /// blob cannot be reflected back at its sender.
    private static func channelDirection(fromJoiner: Bool) -> String {
        fromJoiner ? "joiner-to-display" : "display-to-joiner"
    }

    private static func channelKey(
        ke: Data, transcriptHash: Data, fromJoiner: Bool
    ) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ke),
            salt: transcriptHash,
            info: Data("beary-lan-pair-channel-v2:\(channelDirection(fromJoiner: fromJoiner))".utf8),
            outputByteCount: 32
        )
    }

    /// Seals one payload for the peer. The nonce is fresh per message
    /// (AES.GCM default) and rides inside the combined representation.
    static func seal(
        _ plaintext: Data, output: Output, fromJoiner: Bool
    ) -> Data? {
        let key = channelKey(
            ke: output.ke, transcriptHash: output.transcriptHash,
            fromJoiner: fromJoiner
        )
        let aad = Data(channelDirection(fromJoiner: fromJoiner).utf8)
        guard let sealed = try? AES.GCM.seal(
            plaintext, using: key, authenticating: aad
        ) else {
            return nil
        }
        return sealed.combined
    }

    /// Opens a sealed payload from the peer; nil on any tampering, a
    /// wrong direction, or a key from a different run (wrong code).
    static func open(
        _ sealed: Data, output: Output, fromJoiner: Bool
    ) -> Data? {
        let key = channelKey(
            ke: output.ke, transcriptHash: output.transcriptHash,
            fromJoiner: fromJoiner
        )
        let aad = Data(channelDirection(fromJoiner: fromJoiner).utf8)
        guard let box = try? AES.GCM.SealedBox(combined: sealed) else {
            return nil
        }
        return try? AES.GCM.open(box, using: key, authenticating: aad)
    }
}

// MARK: - P-256 group arithmetic (for SPAKE2 only)
//
// Field elements are held in Montgomery form (value * 2^256 mod p) as
// four little-endian 64-bit limbs; multiplication is CIOS Montgomery
// reduction. Points are Jacobian (X, Y, Z) with the standard a = -3
// doubling and addition formulas. Scalar multiplication is
// double-and-add-always with masked selection, so the operation
// sequence does not branch on scalar bits. (Point addition still
// branches on the rare equal/infinity cases; pairing runs a handful
// of multiplications per attempt, rate-limited, on a local network --
// that residual is accepted and noted rather than hidden.)

private struct BearyP256Field: Equatable {
    var l0: UInt64
    var l1: UInt64
    var l2: UInt64
    var l3: UInt64

    static let zero = BearyP256Field(l0: 0, l1: 0, l2: 0, l3: 0)
    /// The field prime p, plain limbs.
    static let primeLimbs: [UInt64] = [
        0xffffffffffffffff, 0xffffffff, 0x0, 0xffffffff00000001,
    ]
    /// 2^512 mod p, for converting into Montgomery form.
    private static let rSquared = BearyP256Field(
        l0: 0x3, l1: 0xfffffffbffffffff,
        l2: 0xfffffffffffffffe, l3: 0x4fffffffd
    )
    /// 1 in Montgomery form (2^256 mod p).
    static let one = BearyP256Field(
        l0: 0x1, l1: 0xffffffff00000000,
        l2: 0xffffffffffffffff, l3: 0xfffffffe
    )
    /// The curve coefficient b in Montgomery form.
    static let b = BearyP256Field(
        l0: 0x3bce3c3e27d2604b, l1: 0x651d06b0cc53b0f6,
        l2: 0xb3ebbd55769886bc, l3: 0x5ac635d8aa3a93e7
    ).toMontgomery()

    static let two = BearyP256Field(l0: 2, l1: 0, l2: 0, l3: 0).toMontgomery()
    static let three = BearyP256Field(l0: 3, l1: 0, l2: 0, l3: 0).toMontgomery()
    static let four = BearyP256Field(l0: 4, l1: 0, l2: 0, l3: 0).toMontgomery()
    static let eight = BearyP256Field(l0: 8, l1: 0, l2: 0, l3: 0).toMontgomery()

    var isZero: Bool { l0 == 0 && l1 == 0 && l2 == 0 && l3 == 0 }

    func toMontgomery() -> BearyP256Field {
        Self.montgomeryMultiply(self, Self.rSquared)
    }

    func fromMontgomery() -> BearyP256Field {
        Self.montgomeryMultiply(
            self, BearyP256Field(l0: 1, l1: 0, l2: 0, l3: 0)
        )
    }

    /// Plain (non-Montgomery) limbs from 32 big-endian bytes; nil when
    /// the value is not below p.
    static func plainLimbs(fromBytes bytes: Data) -> [UInt64]? {
        guard bytes.count == 32 else { return nil }
        var limbs: [UInt64] = [0, 0, 0, 0]
        for index in 0..<32 {
            let limb = 3 - index / 8
            limbs[limb] = (limbs[limb] << 8) | UInt64(bytes[index])
        }
        // Reject >= p (limb compare from the top).
        for index in stride(from: 3, through: 0, by: -1) {
            if limbs[index] != primeLimbs[index] {
                return limbs[index] < primeLimbs[index] ? limbs : nil
            }
        }
        return nil // exactly p
    }

    /// 32 big-endian bytes of the plain value.
    func plainBytes() -> Data {
        let plain = fromMontgomery()
        let limbs = [plain.l0, plain.l1, plain.l2, plain.l3]
        var bytes = Data(count: 32)
        for index in 0..<32 {
            let limb = 3 - index / 8
            let shift = UInt64(56 - (index % 8) * 8)
            bytes[index] = UInt8(truncatingIfNeeded: limbs[limb] >> shift)
        }
        return bytes
    }

    static func add(_ a: BearyP256Field, _ b: BearyP256Field) -> BearyP256Field {
        var limbs: [UInt64] = [0, 0, 0, 0]
        let aLimbs = [a.l0, a.l1, a.l2, a.l3]
        let bLimbs = [b.l0, b.l1, b.l2, b.l3]
        var carry: UInt64 = 0
        for index in 0..<4 {
            let (sum1, overflow1) = aLimbs[index].addingReportingOverflow(bLimbs[index])
            let (sum2, overflow2) = sum1.addingReportingOverflow(carry)
            limbs[index] = sum2
            carry = (overflow1 || overflow2) ? 1 : 0
        }
        let (difference, borrow) = subtractLimbs(limbs, primeLimbs)
        if carry != 0 || borrow == 0 {
            return BearyP256Field(limbs: difference)
        }
        return BearyP256Field(limbs: limbs)
    }

    static func subtract(_ a: BearyP256Field, _ b: BearyP256Field) -> BearyP256Field {
        let (difference, borrow) = subtractLimbs(
            [a.l0, a.l1, a.l2, a.l3], [b.l0, b.l1, b.l2, b.l3]
        )
        guard borrow != 0 else { return BearyP256Field(limbs: difference) }
        var limbs: [UInt64] = [0, 0, 0, 0]
        var carry: UInt64 = 0
        for index in 0..<4 {
            let (sum1, overflow1) = difference[index].addingReportingOverflow(primeLimbs[index])
            let (sum2, overflow2) = sum1.addingReportingOverflow(carry)
            limbs[index] = sum2
            carry = (overflow1 || overflow2) ? 1 : 0
        }
        return BearyP256Field(limbs: limbs)
    }

    /// Limb subtraction returning the difference and final borrow (0/1).
    private static func subtractLimbs(
        _ a: [UInt64], _ b: [UInt64]
    ) -> (difference: [UInt64], borrow: UInt64) {
        var difference: [UInt64] = [0, 0, 0, 0]
        var borrow: UInt64 = 0
        for index in 0..<4 {
            let (diff1, borrow1) = a[index].subtractingReportingOverflow(b[index])
            let (diff2, borrow2) = diff1.subtractingReportingOverflow(borrow)
            difference[index] = diff2
            borrow = (borrow1 || borrow2) ? 1 : 0
        }
        return (difference, borrow)
    }

    static func multiply(_ a: BearyP256Field, _ b: BearyP256Field) -> BearyP256Field {
        montgomeryMultiply(a, b)
    }

    static func square(_ a: BearyP256Field) -> BearyP256Field {
        montgomeryMultiply(a, a)
    }

    func negated() -> BearyP256Field {
        Self.subtract(.zero, self)
    }

    /// Multiplicative inverse by Fermat (a^(p-2)), square-and-
    /// multiply-always over the fixed exponent.
    func inverted() -> BearyP256Field {
        // p - 2, little-endian limbs.
        let exponent: [UInt64] = [
            0xfffffffffffffffd, 0xffffffff, 0x0, 0xffffffff00000001,
        ]
        var result = Self.one
        for bitIndex in stride(from: 255, through: 0, by: -1) {
            result = Self.square(result)
            let candidate = Self.multiply(result, self)
            let bit = (exponent[bitIndex / 64] >> UInt64(bitIndex % 64)) & 1
            result = Self.select(candidate, result, mask: bit == 1 ? ~0 : 0)
        }
        return result
    }

    /// Masked selection: mask all-ones picks `a`, all-zero picks `b`.
    static func select(
        _ a: BearyP256Field, _ b: BearyP256Field, mask: UInt64
    ) -> BearyP256Field {
        BearyP256Field(
            l0: (a.l0 & mask) | (b.l0 & ~mask),
            l1: (a.l1 & mask) | (b.l1 & ~mask),
            l2: (a.l2 & mask) | (b.l2 & ~mask),
            l3: (a.l3 & mask) | (b.l3 & ~mask)
        )
    }

    init(l0: UInt64, l1: UInt64, l2: UInt64, l3: UInt64) {
        self.l0 = l0
        self.l1 = l1
        self.l2 = l2
        self.l3 = l3
    }

    init(limbs: [UInt64]) {
        self.init(l0: limbs[0], l1: limbs[1], l2: limbs[2], l3: limbs[3])
    }

    /// CIOS Montgomery multiplication: a*b*2^-256 mod p. For P-256
    /// the reduction constant -p^-1 mod 2^64 is exactly 1 (p ends in
    /// ...ffffffff), which the inner loop uses directly.
    private static func montgomeryMultiply(
        _ a: BearyP256Field, _ b: BearyP256Field
    ) -> BearyP256Field {
        let aLimbs = [a.l0, a.l1, a.l2, a.l3]
        let bLimbs = [b.l0, b.l1, b.l2, b.l3]
        var t: [UInt64] = [0, 0, 0, 0, 0, 0]
        for i in 0..<4 {
            var carry: UInt64 = 0
            for j in 0..<4 {
                let product = aLimbs[j].multipliedFullWidth(by: bLimbs[i])
                let (sum1, overflow1) = t[j].addingReportingOverflow(product.low)
                let (sum2, overflow2) = sum1.addingReportingOverflow(carry)
                t[j] = sum2
                carry = product.high &+ (overflow1 ? 1 : 0) &+ (overflow2 ? 1 : 0)
            }
            let (sum4, overflow4) = t[4].addingReportingOverflow(carry)
            t[4] = sum4
            t[5] = overflow4 ? 1 : 0
            let m = t[0]
            carry = 0
            for j in 0..<4 {
                let product = m.multipliedFullWidth(by: primeLimbs[j])
                let (sum1, overflow1) = t[j].addingReportingOverflow(product.low)
                let (sum2, overflow2) = sum1.addingReportingOverflow(carry)
                if j > 0 { t[j - 1] = sum2 }
                carry = product.high &+ (overflow1 ? 1 : 0) &+ (overflow2 ? 1 : 0)
            }
            let (sumTop, overflowTop) = t[4].addingReportingOverflow(carry)
            t[3] = sumTop
            t[4] = t[5] &+ (overflowTop ? 1 : 0)
            t[5] = 0
        }
        let (difference, borrow) = subtractLimbs(Array(t[0..<4]), primeLimbs)
        if t[4] != 0 || borrow == 0 {
            return BearyP256Field(limbs: difference)
        }
        return BearyP256Field(limbs: Array(t[0..<4]))
    }
}

/// Scalars modulo the P-256 group order, as 32 big-endian bytes.
private enum BearyP256Scalar {

    /// Group order n, little-endian limbs.
    static let orderLimbs: [UInt64] = [
        0xf3b9cac2fc632551, 0xbce6faada7179e84,
        0xffffffffffffffff, 0xffffffff00000000,
    ]

    /// True when 0 < scalar < n.
    static func isValid(_ scalar: Data) -> Bool {
        guard scalar.count == 32, !scalar.allSatisfy({ $0 == 0 }) else {
            return false
        }
        return compare(scalar, toLimbs: orderLimbs) < 0
    }

    /// Fresh uniform scalar in [1, n) by rejection sampling.
    static func random() -> Data {
        var candidate = SymmetricKey(size: .bits256)
            .withUnsafeBytes { Data($0) }
        while !isValid(candidate) {
            candidate = SymmetricKey(size: .bits256)
                .withUnsafeBytes { Data($0) }
        }
        return candidate
    }

    /// Reduces a big-endian value of any length modulo n, returning
    /// 32 big-endian bytes. Bit-by-bit long division; runs once per
    /// pairing attempt on 40 bytes, so clarity beats speed here.
    static func reduceModuloOrder(_ value: Data) -> Data {
        var remainder: [UInt64] = [0, 0, 0, 0]
        for byte in value {
            for bitIndex in stride(from: 7, through: 0, by: -1) {
                // remainder = remainder * 2 + bit, then subtract n
                // once if it reached n (it is below 2n by induction).
                var carry = UInt64((byte >> UInt8(bitIndex)) & 1)
                for index in 0..<4 {
                    let nextCarry = remainder[index] >> 63
                    remainder[index] = (remainder[index] << 1) | carry
                    carry = nextCarry
                }
                if compareLimbs(remainder, orderLimbs) >= 0 {
                    var borrow: UInt64 = 0
                    for index in 0..<4 {
                        let (diff1, borrow1) = remainder[index]
                            .subtractingReportingOverflow(orderLimbs[index])
                        let (diff2, borrow2) = diff1
                            .subtractingReportingOverflow(borrow)
                        remainder[index] = diff2
                        borrow = (borrow1 || borrow2) ? 1 : 0
                    }
                }
            }
        }
        var bytes = Data(count: 32)
        for index in 0..<32 {
            let limb = 3 - index / 8
            let shift = UInt64(56 - (index % 8) * 8)
            bytes[index] = UInt8(truncatingIfNeeded: remainder[limb] >> shift)
        }
        return bytes
    }

    /// Compares 32 big-endian bytes against little-endian limbs.
    private static func compare(_ bytes: Data, toLimbs limbs: [UInt64]) -> Int {
        var value: [UInt64] = [0, 0, 0, 0]
        for index in 0..<32 {
            let limb = 3 - index / 8
            value[limb] = (value[limb] << 8) | UInt64(bytes[index])
        }
        return compareLimbs(value, limbs)
    }

    private static func compareLimbs(_ a: [UInt64], _ b: [UInt64]) -> Int {
        for index in stride(from: 3, through: 0, by: -1) {
            if a[index] != b[index] { return a[index] < b[index] ? -1 : 1 }
        }
        return 0
    }
}

/// A P-256 point in Jacobian coordinates.
private struct BearyP256Point {
    var x: BearyP256Field
    var y: BearyP256Field
    var z: BearyP256Field

    static let infinity = BearyP256Point(x: .one, y: .one, z: .zero)

    /// The generator G.
    static let generator = BearyP256Point(
        x: BearyP256Field(
            l0: 0xf4a13945d898c296, l1: 0x77037d812deb33a0,
            l2: 0xf8bce6e563a440f2, l3: 0x6b17d1f2e12c4247
        ).toMontgomery(),
        y: BearyP256Field(
            l0: 0xcbb6406837bf51f5, l1: 0x2bce33576b315ece,
            l2: 0x8ee7eb4a7c0f9e16, l3: 0x4fe342e2fe1a7f9b
        ).toMontgomery(),
        z: .one
    )

    /// RFC 9382 point M for P-256 (compressed
    /// 02886e2f...d8fa12f, decompressed here to affine limbs).
    static let m = BearyP256Point(
        x: BearyP256Field(
            l0: 0xafd497333d8fa12f, l1: 0x3b64e16ef3dcab95,
            l2: 0xba9dd7242579f299, l3: 0x886e2f97ace46e55
        ).toMontgomery(),
        y: BearyP256Field(
            l0: 0xca547d55a12e2d20, l1: 0x5c7be09419c785e0,
            l2: 0x4e0b0e65ff02ac8e, l3: 0x5ff355163e43ce22
        ).toMontgomery(),
        z: .one
    )

    /// RFC 9382 point N for P-256 (compressed
    /// 03d8bbd6...292b49, decompressed here to affine limbs).
    static let n = BearyP256Point(
        x: BearyP256Field(
            l0: 0x4b4f98baa1292b49, l1: 0x19c629d7014d49a2,
            l2: 0xb04d997f38c37707, l3: 0xd8bbd6c639c62937
        ).toMontgomery(),
        y: BearyP256Field(
            l0: 0x64490b1e656edbe7, l1: 0x4d9bd36034808cd5,
            l2: 0x08a636337f5168c6, l3: 0x07d60aa6bfade450
        ).toMontgomery(),
        z: .one
    )

    var isInfinity: Bool { z.isZero }

    func negated() -> BearyP256Point {
        BearyP256Point(x: x, y: y.negated(), z: z)
    }

    func doubled() -> BearyP256Point {
        if isInfinity || y.isZero { return .infinity }
        let delta = BearyP256Field.square(z)
        let gamma = BearyP256Field.square(y)
        let beta = BearyP256Field.multiply(x, gamma)
        let alpha = BearyP256Field.multiply(
            .three,
            BearyP256Field.multiply(
                BearyP256Field.subtract(x, delta),
                BearyP256Field.add(x, delta)
            )
        )
        let x3 = BearyP256Field.subtract(
            BearyP256Field.square(alpha),
            BearyP256Field.multiply(.eight, beta)
        )
        let z3 = BearyP256Field.subtract(
            BearyP256Field.subtract(
                BearyP256Field.square(BearyP256Field.add(y, z)), gamma
            ),
            delta
        )
        let y3 = BearyP256Field.subtract(
            BearyP256Field.multiply(
                alpha,
                BearyP256Field.subtract(
                    BearyP256Field.multiply(.four, beta), x3
                )
            ),
            BearyP256Field.multiply(
                .eight, BearyP256Field.square(gamma)
            )
        )
        return BearyP256Point(x: x3, y: y3, z: z3)
    }

    func adding(_ other: BearyP256Point) -> BearyP256Point {
        if isInfinity { return other }
        if other.isInfinity { return self }
        let z1z1 = BearyP256Field.square(z)
        let z2z2 = BearyP256Field.square(other.z)
        let u1 = BearyP256Field.multiply(x, z2z2)
        let u2 = BearyP256Field.multiply(other.x, z1z1)
        let s1 = BearyP256Field.multiply(
            BearyP256Field.multiply(y, other.z), z2z2
        )
        let s2 = BearyP256Field.multiply(
            BearyP256Field.multiply(other.y, z), z1z1
        )
        if u1 == u2 {
            if s1 != s2 { return .infinity }
            return doubled()
        }
        let h = BearyP256Field.subtract(u2, u1)
        let i = BearyP256Field.square(BearyP256Field.multiply(.two, h))
        let j = BearyP256Field.multiply(h, i)
        let r = BearyP256Field.multiply(
            .two, BearyP256Field.subtract(s2, s1)
        )
        let v = BearyP256Field.multiply(u1, i)
        let x3 = BearyP256Field.subtract(
            BearyP256Field.subtract(BearyP256Field.square(r), j),
            BearyP256Field.multiply(.two, v)
        )
        let y3 = BearyP256Field.subtract(
            BearyP256Field.multiply(
                r, BearyP256Field.subtract(v, x3)
            ),
            BearyP256Field.multiply(
                .two, BearyP256Field.multiply(s1, j)
            )
        )
        let z3 = BearyP256Field.multiply(
            BearyP256Field.subtract(
                BearyP256Field.subtract(
                    BearyP256Field.square(BearyP256Field.add(z, other.z)),
                    z1z1
                ),
                z2z2
            ),
            h
        )
        return BearyP256Point(x: x3, y: y3, z: z3)
    }

    /// Scalar multiplication, double-and-add-always from the top bit
    /// with masked selection of the candidate sum.
    static func scalarMultiply(
        _ scalar: Data, _ point: BearyP256Point
    ) -> BearyP256Point {
        var result = BearyP256Point.infinity
        for bitIndex in 0..<256 {
            result = result.doubled()
            let candidate = result.adding(point)
            let byte = scalar[bitIndex / 8]
            let bit = (byte >> UInt8(7 - bitIndex % 8)) & 1
            let mask: UInt64 = bit == 1 ? ~0 : 0
            result = BearyP256Point(
                x: BearyP256Field.select(candidate.x, result.x, mask: mask),
                y: BearyP256Field.select(candidate.y, result.y, mask: mask),
                z: BearyP256Field.select(candidate.z, result.z, mask: mask)
            )
        }
        return result
    }

    /// SEC1 uncompressed encoding (0x04 || x || y); nil for infinity.
    func encode() -> Data? {
        guard !isInfinity else { return nil }
        let zInverse = z.inverted()
        let zInverseSquared = BearyP256Field.square(zInverse)
        let zInverseCubed = BearyP256Field.multiply(
            zInverseSquared, zInverse
        )
        var encoded = Data([0x04])
        encoded.append(
            BearyP256Field.multiply(x, zInverseSquared).plainBytes()
        )
        encoded.append(
            BearyP256Field.multiply(y, zInverseCubed).plainBytes()
        )
        return encoded
    }

    /// Decodes a SEC1 uncompressed point, rejecting anything off the
    /// curve or out of field range (RFC 9382 membership check; P-256
    /// has cofactor 1, so on-curve means in the prime-order group).
    static func decode(_ encoded: Data) -> BearyP256Point? {
        guard encoded.count == 65, encoded[0] == 0x04,
              let xLimbs = BearyP256Field.plainLimbs(
                  fromBytes: encoded.subdata(in: 1..<33)
              ),
              let yLimbs = BearyP256Field.plainLimbs(
                  fromBytes: encoded.subdata(in: 33..<65)
              ) else {
            return nil
        }
        let x = BearyP256Field(limbs: xLimbs).toMontgomery()
        let y = BearyP256Field(limbs: yLimbs).toMontgomery()
        let left = BearyP256Field.square(y)
        let right = BearyP256Field.add(
            BearyP256Field.subtract(
                BearyP256Field.multiply(BearyP256Field.square(x), x),
                BearyP256Field.multiply(.three, x)
            ),
            .b
        )
        guard left == right else { return nil }
        return BearyP256Point(x: x, y: y, z: .one)
    }
}

// MARK: - Pairing session (one handshake, either side)

/// One pairing handshake: SPAKE2 over a plain TCP connection, then the
/// identity exchange and long-lived PSK inside the sealed channel the
/// SPAKE2 output keys. The transport itself is unauthenticated by
/// design -- authentication comes from the PAKE confirmation, and
/// nothing secret crosses before it verifies. (The sync transport
/// keeps its TLS-PSK with the long-lived 256-bit PSK; only the
/// code-based first handshake changed.)
///
/// Display side: listens on the pairing service, answers a SPAKE2
/// share with its own share + confirmation, and only after the
/// joiner's confirmation verifies does it open the sealed hello,
/// consume the code, mint the real PSK and send it sealed. Join side:
/// connects, sends its share, verifies the display confirmation,
/// sends its confirmation + sealed hello, then stores the PSK from
/// the sealed pair-key. A wrong code fails confirmation on both sides
/// and the displaying side counts the attempt.
///
/// Message shapes (JSON, via BearyLANMessage):
///   pair-share   { pakeShareB64 }            joiner -> display
///   pair-share   { pakeShareB64, confirmB64 } display -> joiner
///   pair-confirm { confirmB64, sealedB64 }   joiner -> display
///                (sealed: { peerDeviceId, peerDeviceName, accountId })
///   pair-key     { sealedB64 }               display -> joiner
///                (sealed: { pskBase64, peerDeviceId, peerDeviceName,
///                           accountId })
/// accountId is the sender's current uid (0 as guest), sent only so an
/// older peer that still checks it can pair during the transition;
/// this build stores it on the record but never validates it, and
/// accepts its absence. Identity fields only ever travel sealed.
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

    /// Plain TCP parameters for the pairing handshake. No TLS: the
    /// code must not key the transport (that was the offline-
    /// enumeration hole); SPAKE2 + the sealed channel provide
    /// authentication and confidentiality instead.
    private static func pairingParameters(
        includePeerToPeer: Bool
    ) -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = includePeerToPeer
        return parameters
    }

    /// Seals a JSON payload dict for the peer; nil when encoding or
    /// sealing fails.
    private static func sealedPayload(
        _ payload: [String: Any],
        output: BearyLANSPAKE2.Output, fromJoiner: Bool
    ) -> String? {
        guard let plaintext = try? JSONSerialization.data(
                  withJSONObject: payload
              ),
              let sealed = BearyLANSPAKE2.seal(
                  plaintext, output: output, fromJoiner: fromJoiner
              ) else {
            return nil
        }
        return sealed.base64EncodedString()
    }

    /// Opens a sealed JSON payload dict from the peer; nil on any
    /// tampering or malformed content.
    private static func openedPayload(
        _ sealedBase64: String,
        output: BearyLANSPAKE2.Output, fromJoiner: Bool
    ) -> [String: Any]? {
        guard let sealed = Data(base64Encoded: sealedBase64),
              let plaintext = BearyLANSPAKE2.open(
                  sealed, output: output, fromJoiner: fromJoiner
              ),
              let object = try? JSONSerialization.jsonObject(with: plaintext),
              let payload = object as? [String: Any] else {
            return nil
        }
        return payload
    }

    // MARK: Display side

    /// Opens the pairing listener. Callers must already hold a code (see
    /// BearyLANPairingManager.startDisplaying, which enforces the cap).
    func startListening() {
        let parameters = Self.pairingParameters(
            includePeerToPeer: manager?.peerToPeerEnabled ?? true
        )
        guard let listener = try? NWListener(using: parameters) else { return }
        let txt = NWTXTRecord([
            BearyLANConstants.txtPeerID: manager?.localPeerID ?? "",
            BearyLANConstants.txtDeviceName: manager?.localDeviceName ?? "",
            BearyLANConstants.txtProtocolVersion: String(
                BearyLANPairingManager.pairingProtocolVersion
            ),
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

    /// Per-connection display state. The listener survives failed
    /// handshakes (only a voided code closes it), so SPAKE2 and
    /// accounting state must not live on the session.
    private final class DisplayConnectionState {
        var output: BearyLANSPAKE2.Output?
        var authenticated = false
        var failureCounted = false
    }

    private func handleIncoming(_ nwConnection: NWConnection) {
        guard let manager else {
            nwConnection.cancel()
            return
        }
        // Rate limit (spike-5 item 2, enforced at the door): during the
        // failure backoff -- or once the code is consumed, voided or
        // expired -- refuse the connection before any handshake, so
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
        let state = DisplayConnectionState()
        let accounting = BearyLANHandshakeAccounting(manager: manager)
        connection.onMessage = { [weak self, weak manager] message in
            guard let self, let manager else { return }
            self.handleDisplayMessage(
                message, manager: manager, state: state,
                accounting: accounting, on: connection
            )
        }
        connection.onFailed = { [weak self, weak manager] in
            guard let self, let manager else { return }
            // A peer that never authenticated (wrong code, garbage
            // share, vanished mid-handshake) counts against the
            // displayed code. The listener stays up for the next
            // attempt; only a voided code ends the session.
            if state.authenticated {
                accounting.end()
            } else {
                self.failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
            }
        }
        connections.append(connection)
        connection.start()
        // Handshake timeout: a peer that connects but never completes
        // confirmation still counts as a failed attempt when the
        // timer fires. The connection is closed, but the listener
        // stays up unless the code is voided.
        BearyLANSync.queue.asyncAfter(deadline: .now() + BearyLANPairingManager.pairingHandshakeTimeoutSeconds) { [weak self, weak manager, weak connection] in
            guard let self, let manager, let connection else { return }
            self.lock.lock()
            let done = self.finished || state.authenticated
            self.lock.unlock()
            if !done {
                self.failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
            }
        }
    }

    /// Counts one failed attempt for this connection (once), closes
    /// it, and ends the session when that failure voided the code.
    private func failDisplayConnection(
        state: DisplayConnectionState, manager: BearyLANPairingManager,
        accounting: BearyLANHandshakeAccounting,
        connection: BearyLANConnection
    ) {
        guard !state.authenticated, !state.failureCounted else { return }
        state.failureCounted = true
        let codeAlive = manager.recordFailedHandshake()
        accounting.end()
        connection.close()
        if !codeAlive {
            finish()
        }
    }

    private func handleDisplayMessage(
        _ message: BearyLANMessage, manager: BearyLANPairingManager,
        state: DisplayConnectionState,
        accounting: BearyLANHandshakeAccounting, on connection: BearyLANConnection
    ) {
        switch message.kind {
        case BearyLANMessage.Kind.pairShare where state.output == nil:
            // First flight: the joiner's SPAKE2 share. Answer with
            // our share + confirmation. Nothing secret is revealed
            // either way; a wrong code only shows up when the
            // joiner's confirmation fails to verify below.
            guard let shareBase64 = message.payload?["pakeShareB64"] as? String,
                  let peerShare = Data(base64Encoded: shareBase64),
                  let session = BearyLANSPAKE2.start(code: code, isJoiner: false),
                  let output = session.finish(peerShare: peerShare) else {
                failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
                return
            }
            state.output = output
            let reply = BearyLANMessage(
                id: message.id, kind: BearyLANMessage.Kind.pairShare, op: nil,
                payload: [
                    "pakeShareB64": session.ownShare.base64EncodedString(),
                    "confirmB64": output.ownConfirmation.base64EncodedString(),
                ]
            )
            connection.sendMessage(reply) { [weak self, weak manager] ok in
                guard let self, let manager, !ok else { return }
                self.failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
            }
        case BearyLANMessage.Kind.pairConfirm where state.output != nil && !state.authenticated:
            guard let output = state.output,
                  let confirmBase64 = message.payload?["confirmB64"] as? String,
                  let confirmation = Data(base64Encoded: confirmBase64),
                  BearyLANSPAKE2.confirmationsMatch(
                      confirmation, output.expectedPeerConfirmation
                  ),
                  let sealedBase64 = message.payload?["sealedB64"] as? String,
                  let payload = Self.openedPayload(
                      sealedBase64, output: output, fromJoiner: true
                  ),
                  let peerDeviceId = payload["peerDeviceId"] as? String,
                  !peerDeviceId.isEmpty else {
                // Wrong code (confirmation mismatch) or a tampered
                // hello: one counted failure, code stays alive for
                // the remaining attempts.
                failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
                return
            }
            // The confirmation proved the peer knows the code; the
            // sealed hello binds it to this peer. Consume the code
            // (one-time use). If the code has expired or been voided
            // since display, refuse instead of handing out a PSK.
            guard case .success = manager.verifyTypedCode(code) else {
                finish()
                return
            }
            // Not validated (single bucket); stored for record
            // compatibility. Absent or guest reads as 0.
            let peerAccountId = payload["accountId"] as? Int ?? 0
            let peerDeviceName = payload["peerDeviceName"] as? String
            let psk = BearyLANPairingManager.generatePSK()
            guard let sealedBase64 = Self.sealedPayload(
                [
                    "pskBase64": psk.base64EncodedString(),
                    "peerDeviceId": manager.localPeerID,
                    "peerDeviceName": manager.localDeviceName,
                    "accountId": accountId,
                ],
                output: output, fromJoiner: false
            ) else {
                finish()
                return
            }
            // 保存失败不发长期密钥、不报成功，避免假配对。
            guard manager.savePairing(
                accountId: accountId, peerDeviceId: peerDeviceId,
                peerDeviceName: peerDeviceName, peerAccountId: peerAccountId, psk: psk
            ) else {
                finish()
                return
            }
            state.authenticated = true
            let reply = BearyLANMessage(
                id: message.id, kind: BearyLANMessage.Kind.pairKey, op: nil,
                payload: ["sealedB64": sealedBase64]
            )
            connection.sendMessage(reply) { [weak self] _ in
                guard let self else { return }
                self.finish()
                accounting.end()
                let result = BearyLANPairingResult(
                    peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
                    peerAccountId: peerAccountId, awaitingSyncConfirmation: true
                )
                self.onPaired?(result)
            }
        default:
            // Out-of-order, duplicate or foreign message before
            // authentication: count it and drop the connection.
            // After authentication the session is already finishing.
            if !state.authenticated {
                failDisplayConnection(
                    state: state, manager: manager,
                    accounting: accounting, connection: connection
                )
            }
        }
    }

    /// Display-side completion (set by the caller driving startDisplaying).
    var onPaired: ((BearyLANPairingResult) -> Void)?

    // MARK: Join side

    /// Connects to the displaying device's pairing endpoint and runs the
    /// join half of the handshake.
    func join(
        endpoint: NWEndpoint,
        attempt: BearyLANJoinAttempt = BearyLANJoinAttempt(),
        completion: @escaping (Result<BearyLANPairingResult, BearyLANPairingError>) -> Void
    ) {
        guard let manager, attempt.isPending else {
            completion(.failure(.handshakeFailed))
            finish()
            return
        }
        let parameters = Self.pairingParameters(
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
        var spakeSession: BearyLANSPAKE2.Session?
        var output: BearyLANSPAKE2.Output?
        connection.onMessage = { [weak self, weak manager] message in
            guard let self, let manager, attempt.isPending else { return }
            switch message.kind {
            case BearyLANMessage.Kind.pairShare where output == nil:
                // The display share + confirmation. A wrong typed
                // code fails here: our expected confirmation will not
                // match, and we hang up without sending anything the
                // display side could test another guess against.
                guard let session = spakeSession,
                      let shareBase64 = message.payload?["pakeShareB64"] as? String,
                      let peerShare = Data(base64Encoded: shareBase64),
                      let finished = session.finish(peerShare: peerShare),
                      let confirmBase64 = message.payload?["confirmB64"] as? String,
                      let confirmation = Data(base64Encoded: confirmBase64),
                      BearyLANSPAKE2.confirmationsMatch(
                          confirmation, finished.expectedPeerConfirmation
                      ),
                      let sealedBase64 = Self.sealedPayload(
                          [
                              "peerDeviceId": manager.localPeerID,
                              "peerDeviceName": manager.localDeviceName,
                              "accountId": self.accountId,
                          ],
                          output: finished, fromJoiner: true
                      ) else {
                    completeOnce(.failure(.handshakeFailed))
                    self.finish()
                    return
                }
                output = finished
                let confirm = BearyLANMessage(
                    id: UUID().uuidString,
                    kind: BearyLANMessage.Kind.pairConfirm, op: nil,
                    payload: [
                        "confirmB64": finished.ownConfirmation.base64EncodedString(),
                        "sealedB64": sealedBase64,
                    ]
                )
                connection.sendMessage(confirm) { _ in }
            case BearyLANMessage.Kind.pairKey where output != nil:
                guard let finished = output,
                      let sealedBase64 = message.payload?["sealedB64"] as? String,
                      let payload = Self.openedPayload(
                          sealedBase64, output: finished, fromJoiner: false
                      ),
                      let pskBase64 = payload["pskBase64"] as? String,
                      let psk = Data(base64Encoded: pskBase64),
                      psk.count == BearyLANPairingConstants.pskByteCount,
                      let peerDeviceId = payload["peerDeviceId"] as? String,
                      !peerDeviceId.isEmpty else {
                    completeOnce(.failure(.handshakeFailed))
                    self.finish()
                    return
                }
                // Not validated (single bucket); stored for record
                // compatibility. Absent or guest reads as 0.
                let peerAccountId = payload["accountId"] as? Int ?? 0
                let peerDeviceName = payload["peerDeviceName"] as? String
                guard attempt.commit({
                    self.lock.lock(); defer { self.lock.unlock() }
                    guard !self.finished else { return false }
                    return manager.savePairing(
                        accountId: self.accountId, peerDeviceId: peerDeviceId,
                        peerDeviceName: peerDeviceName, peerAccountId: peerAccountId, psk: psk
                    )
                }) else {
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
            default:
                completeOnce(.failure(.handshakeFailed))
                self.finish()
            }
        }
        connection.onFailed = { [weak self] in
            completeOnce(.failure(.handshakeFailed))
            self?.finish()
        }
        connection.onReady = { [weak self] in
            guard let self, attempt.isPending else { return }
            guard let session = BearyLANSPAKE2.start(
                code: self.code, isJoiner: true
            ) else {
                completeOnce(.failure(.handshakeFailed))
                self.finish()
                return
            }
            spakeSession = session
            let share = BearyLANMessage(
                id: UUID().uuidString,
                kind: BearyLANMessage.Kind.pairShare, op: nil,
                payload: [
                    "pakeShareB64": session.ownShare.base64EncodedString(),
                ]
            )
            connection.sendMessage(share) { _ in }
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
