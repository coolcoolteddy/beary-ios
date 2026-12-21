import CryptoKit
import Foundation
import Network

// Same-account LAN discovery: while the LAN settings page is visible and
// the user is signed in, both devices fetch a short-lived per-account
// discovery key from the server, advertise an anonymous rotating Bonjour
// name derived from it, and list each other as same-account candidates.
// Tapping connect runs a TLS-PSK handshake keyed by that discovery key;
// both sides show a short authentication string (SAS) and must confirm
// before the listener mints the long-lived pairing PSK. Nothing here
// touches UIKit: the view controller owns sheets and toasts, this file
// owns keys, browsing, advertising and the handshake state machine.
// Discovery keys live in memory only and are cleared on stop.

/// One epoch of discovery key material (32 bytes, server-issued).
struct BearyLANDiscoveryKey: Equatable {
    var epoch: Int
    var key: Data
}

/// Validated key bundle: current epoch plus (when issued) the previous
/// epoch, so an epoch rotation does not break discovery mid-window.
struct BearyLANDiscoveryKeyBundle: Equatable {
    var epoch: Int
    var expiresAt: Date?
    var keys: [BearyLANDiscoveryKey]

    func key(forEpoch epoch: Int) -> BearyLANDiscoveryKey? {
        keys.first { $0.epoch == epoch }
    }

    var currentKey: BearyLANDiscoveryKey? {
        key(forEpoch: epoch)
    }
}

/// Wire shape of GET /api/account/lan-discovery. The global decoder
/// converts snake_case, so key_b64 / expires_at arrive as keyB64 /
/// expiresAt. expires_at is decoded flexibly (unix seconds or ISO-8601)
/// because only its rough value matters: it schedules a key refetch.
struct BearyLANDiscoveryResponse: Decodable {
    struct KeyEntry: Decodable {
        var epoch: Int?
        var keyB64: String?
    }

    var ok: Bool?
    var epoch: Int?
    var expiresAt: Date?
    var keys: [KeyEntry]?

    private enum CodingKeys: String, CodingKey {
        case ok, epoch, expiresAt, keys
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        ok = try container.decodeIfPresent(Bool.self, forKey: .ok)
        epoch = try container.decodeIfPresent(Int.self, forKey: .epoch)
        keys = try container.decodeIfPresent([KeyEntry].self, forKey: .keys)
        if let seconds = (try? container.decodeIfPresent(Double.self, forKey: .expiresAt)) ?? nil {
            // Milliseconds since epoch would land far in the future;
            // treat anything past year 2100 in seconds as milliseconds.
            let value = seconds > 4_102_444_800 ? seconds / 1000 : seconds
            expiresAt = Date(timeIntervalSince1970: value)
        } else if let text = (try? container.decodeIfPresent(String.self, forKey: .expiresAt)) ?? nil {
            if let seconds = Double(text) {
                expiresAt = Date(timeIntervalSince1970: seconds)
            } else {
                expiresAt = BearyFormatters.iso8601DefaultDate(from: text)
            }
        } else {
            expiresAt = nil
        }
    }

    /// Validates the payload: ok must not be false, the current epoch
    /// must be present, and every kept key must be exactly 32 bytes.
    /// Only the current and previous epochs are kept.
    func bundle() -> BearyLANDiscoveryKeyBundle? {
        guard ok != false, let epoch, epoch >= 1, let keys else { return nil }
        var byEpoch: [Int: Data] = [:]
        for entry in keys {
            guard let entryEpoch = entry.epoch,
                  entryEpoch == epoch || entryEpoch == epoch - 1,
                  let keyB64 = entry.keyB64,
                  let data = Data(base64Encoded: keyB64),
                  data.count == BearyLANDiscoveryCrypto.keyByteCount else {
                continue
            }
            byEpoch[entryEpoch] = data
        }
        guard byEpoch[epoch] != nil else { return nil }
        let validated = byEpoch
            .map { BearyLANDiscoveryKey(epoch: $0.key, key: $0.value) }
            .sorted { $0.epoch > $1.epoch }
        return BearyLANDiscoveryKeyBundle(epoch: epoch, expiresAt: expiresAt, keys: validated)
    }
}

/// Pure discovery crypto and name logic. Kept free of networking so the
/// unit tests can pin tags, SAS derivation and candidate filtering.
enum BearyLANDiscoveryCrypto {
    static let serviceType = "_beary-disc._tcp"
    static let keyByteCount = 32
    static let nonceByteCount = 16
    static let windowSeconds: Int64 = 600
    static let maxCandidates = 8
    static let handshakeTimeoutSeconds: TimeInterval = 60

    /// Ten-minute tag window containing `date` (unix time; the server
    /// sends no clock, so both sides accept current and previous).
    static func window(for date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970) / windowSeconds
    }

    static func hex(_ data: Data) -> String {
        BearyCrypto.hex(data)
    }

    /// Rotating anonymous tag: first 8 bytes of
    /// HMAC-SHA256(key, "beary-lan-disc-tag-v1:<window>") as hex.
    static func tag(key: Data, window: Int64) -> String {
        let code = HMAC<SHA256>.authenticationCode(
            for: Data("beary-lan-disc-tag-v1:\(window)".utf8),
            using: SymmetricKey(data: key)
        )
        return hex(code.withUnsafeBytes { Data($0) }.prefix(8))
    }

    /// Advertised instance name carrying the current and previous
    /// window tags (so a window flip never hides the device) plus a
    /// per-start random suffix that only distinguishes instances.
    static func instanceName(key: Data, rand: String, date: Date) -> String {
        let current = window(for: date)
        let currentTag = tag(key: key, window: current)
        let previousTag = tag(key: key, window: current - 1)
        return "b-\(currentTag)-\(previousTag)-\(rand)"
    }

    struct ParsedName: Equatable {
        var currentTag: String
        var previousTag: String
        var rand: String
    }

    static func parseInstanceName(_ name: String) -> ParsedName? {
        let parts = name.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "b" else { return nil }
        let currentTag = String(parts[1])
        let previousTag = String(parts[2])
        let rand = String(parts[3])
        guard isHex(currentTag, length: 16),
              isHex(previousTag, length: 16),
              isHex(rand, length: 8) else {
            return nil
        }
        return ParsedName(currentTag: currentTag, previousTag: previousTag, rand: rand)
    }

    private static func isHex(_ text: String, length: Int) -> Bool {
        text.count == length && text.allSatisfy { $0.isHexDigit && !$0.isUppercase }
    }

    /// Returns the epoch whose key produced a tag in `name`, accepting
    /// current/previous window crossed with current/previous epoch.
    /// The device's own advertisement (same rand) never matches.
    static func matchedEpoch(
        name: String, ownRand: String, keys: [BearyLANDiscoveryKey], date: Date
    ) -> Int? {
        guard let parsed = parseInstanceName(name), parsed.rand != ownRand else {
            return nil
        }
        let current = window(for: date)
        let advertised: Set<String> = [parsed.currentTag, parsed.previousTag]
        for candidate in keys.sorted(by: { $0.epoch > $1.epoch }) {
            let expected: Set<String> = [
                tag(key: candidate.key, window: current),
                tag(key: candidate.key, window: current - 1),
            ]
            if !advertised.isDisjoint(with: expected) {
                return candidate.epoch
            }
        }
        return nil
    }

    struct FilteredCandidate: Equatable {
        var name: String
        var rand: String
        var epoch: Int
    }

    /// Filters browsed instance names to same-account candidates:
    /// deduped by rand, sorted for a stable list, capped.
    static func filterCandidates(
        names: [String], ownRand: String, keys: [BearyLANDiscoveryKey], date: Date,
        limit: Int = maxCandidates
    ) -> [FilteredCandidate] {
        var seen: Set<String> = []
        var matched: [FilteredCandidate] = []
        for name in names {
            guard let parsed = parseInstanceName(name),
                  !seen.contains(parsed.rand),
                  let epoch = matchedEpoch(
                      name: name, ownRand: ownRand, keys: keys, date: date
                  ) else {
                continue
            }
            seen.insert(parsed.rand)
            matched.append(FilteredCandidate(name: name, rand: parsed.rand, epoch: epoch))
        }
        return Array(matched.sorted { $0.rand < $1.rand }.prefix(limit))
    }

    /// TLS-PSK for the discovery handshake, derived from the epoch key
    /// so the raw discovery key never keys the transport directly.
    static func derivePSK(key: Data) -> Data {
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key),
            salt: Data("lan-discovery".utf8),
            info: Data("lan-discovery-v1".utf8),
            outputByteCount: keyByteCount
        )
        return derived.withUnsafeBytes { Data($0) }
    }

    /// PSK identity presented in the handshake. Per-epoch identities let
    /// the listener register current and previous epoch PSKs at once;
    /// the connecting side presents the epoch it matched.
    static func tlsIdentity(epoch: Int) -> Data {
        Data("lan-disc-v1-\(epoch)".utf8)
    }

    /// Fresh 16-byte nonce as 32 lowercase hex characters.
    static func randomNonceHex() -> String {
        hex(SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) })
    }

    /// Fresh per-start instance suffix (8 hex characters).
    static func randomRand() -> String {
        hex(SymmetricKey(size: SymmetricKeySize(bitCount: 32)).withUnsafeBytes { Data($0) })
    }

    /// Short authentication string both sides display for comparison.
    /// Domain-separated from the discovery tag, bound to the epoch and
    /// to both peer IDs, with initiator/listener order fixed so both
    /// sides derive the same code. Nonces are fixed-length hex, so the
    /// colon-joined message is unambiguous.
    static func sas(
        key: Data, epoch: Int,
        initiatorPeerId: String, listenerPeerId: String,
        initiatorNonceHex: String, listenerNonceHex: String
    ) -> String {
        let message = "beary-lan-disc-sas-v1:\(epoch):\(initiatorPeerId):\(listenerPeerId)"
            + ":\(initiatorNonceHex):\(listenerNonceHex)"
        let code = HMAC<SHA256>.authenticationCode(
            for: Data(message.utf8), using: SymmetricKey(data: key)
        )
        let bytes = [UInt8](code.withUnsafeBytes { Data($0) }.prefix(4))
        let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        return String(format: "%06d", value % 1_000_000)
    }

    /// Decodes a wire nonce (base64) to hex, rejecting anything that is
    /// not exactly 16 bytes.
    static func nonceHex(fromBase64 text: String?) -> String? {
        guard let text, let data = Data(base64Encoded: text),
              data.count == nonceByteCount else {
            return nil
        }
        return hex(data)
    }

    static func nonceBase64(fromHex text: String) -> String? {
        guard text.count == nonceByteCount * 2 else { return nil }
        var bytes: [UInt8] = []
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return Data(bytes).base64EncodedString()
    }
}

/// A same-account device currently visible nearby. Anonymous until the
/// handshake exchanges device names.
struct BearyLANDiscoveryCandidate: Equatable {
    var rand: String
    var epoch: Int
    var endpoint: NWEndpoint

    static func == (lhs: BearyLANDiscoveryCandidate, rhs: BearyLANDiscoveryCandidate) -> Bool {
        lhs.rand == rhs.rand && lhs.epoch == rhs.epoch
            && lhs.endpoint.debugDescription == rhs.endpoint.debugDescription
    }
}

/// Fetches the discovery key bundle. Injected so this file never
/// references the API client or session state; the view controller
/// wires the real request and re-checks account and auth generation
/// before handing the bundle over.
typealias BearyLANDiscoveryKeyFetcher = (
    _ completion: @escaping (Result<BearyLANDiscoveryKeyBundle, Error>) -> Void
) -> Void

/// Owns discovery advertising/browsing and at most one discovery
/// handshake at a time. All state lives on BearyLANSync.queue (the same
/// queue connection callbacks arrive on); UI callbacks hop to main.
final class BearyLANDiscoveryService {

    struct ConfirmRequest {
        var peerDeviceName: String
        var sas: String
        var isInitiator: Bool
        /// Handshake timeout deadline, so the confirm sheet can say
        /// how long is left to answer (batch3 6E).
        var deadline: Date
    }

    enum Event {
        case paired(BearyLANPairingResult, isInitiator: Bool)
        case alreadyPaired(peerDeviceName: String?, isInitiator: Bool)
        case failed(isInitiator: Bool)
    }

    var onCandidatesChanged: (([BearyLANDiscoveryCandidate]) -> Void)?
    var onBusyChanged: ((Bool) -> Void)?
    /// The UI presents the SAS confirmation sheet and calls the
    /// completion exactly once with the user's answer. Dismissing the
    /// sheet without an action counts as a refusal.
    var onConfirmRequest: ((ConfirmRequest, @escaping (Bool) -> Void) -> Void)?
    /// The pending confirmation became moot (peer refused, timed out or
    /// disconnected before the user answered). The sheet may still be
    /// on screen; answering it afterwards is a no-op.
    var onConfirmInvalidated: (() -> Void)?
    var onEvent: ((Event) -> Void)?

    private let accountId: Int
    private let pairingManager: BearyLANPairingManager
    private let fetchKeys: BearyLANDiscoveryKeyFetcher
    private let queue = BearyLANSync.queue

    private var started = false
    private var generation = 0
    private var bundle: BearyLANDiscoveryKeyBundle?
    private var ownRand = ""
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var candidates: [BearyLANDiscoveryCandidate] = []
    private var refreshWorkItem: DispatchWorkItem?
    private var retryWorkItem: DispatchWorkItem?
    private var handshake: Handshake?

    init(
        accountId: Int,
        pairingManager: BearyLANPairingManager = .shared,
        fetchKeys: @escaping BearyLANDiscoveryKeyFetcher
    ) {
        self.accountId = accountId
        self.pairingManager = pairingManager
        self.fetchKeys = fetchKeys
    }

    // MARK: Lifecycle

    /// Starts discovery: fetch keys, then advertise and browse. A fresh
    /// rand is drawn on every start. Fetch failure stays silent (the
    /// empty list is the only signal) and retries while started; it
    /// never falls back to the pairing-code flow on its own.
    func start() {
        queue.async { [weak self] in
            guard let self, !self.started else { return }
            self.started = true
            self.generation += 1
            self.ownRand = BearyLANDiscoveryCrypto.randomRand()
            self.fetchAndAdvertise(generation: self.generation)
        }
    }

    /// Stops discovery and clears key material. An in-flight handshake
    /// is refused towards the peer so the other side does not hang.
    func stop() {
        queue.async { [weak self] in
            guard let self, self.started else { return }
            self.started = false
            self.generation += 1
            self.refreshWorkItem?.cancel()
            self.refreshWorkItem = nil
            self.retryWorkItem?.cancel()
            self.retryWorkItem = nil
            self.listener?.cancel()
            self.listener = nil
            self.browser?.cancel()
            self.browser = nil
            self.bundle = nil
            self.ownRand = ""
            if !self.candidates.isEmpty {
                self.candidates = []
                self.emitCandidates()
            }
            if let handshake = self.handshake {
                self.finish(handshake, sendRejectReason: "cancelled", event: nil)
            }
        }
    }

    private func fetchAndAdvertise(generation: Int) {
        fetchKeys { [weak self] result in
            guard let self else { return }
            self.queue.async { [weak self] in
                guard let self, self.started, self.generation == generation else { return }
                switch result {
                case .success(let bundle):
                    self.bundle = bundle
                    self.restartAdvertiseAndBrowse()
                    self.scheduleRefresh(generation: generation)
                case .failure:
                    self.scheduleRetry(generation: generation)
                }
            }
        }
    }

    private func scheduleRetry(generation: Int) {
        retryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.started, self.generation == generation else { return }
            self.fetchAndAdvertise(generation: generation)
        }
        retryWorkItem = item
        queue.asyncAfter(deadline: .now() + 30, execute: item)
    }

    /// Re-advertises at each window flip so the broadcast tags stay
    /// current, and refetches keys before they expire. Deferred while
    /// a handshake is running so the listener is never torn down
    /// under it.
    private func scheduleRefresh(generation: Int) {
        refreshWorkItem?.cancel()
        let now = Date()
        let nextWindow = Date(
            timeIntervalSince1970: TimeInterval(
                (BearyLANDiscoveryCrypto.window(for: now) + 1)
                    * BearyLANDiscoveryCrypto.windowSeconds
            )
        ).addingTimeInterval(2)
        var fireAt = nextWindow
        if let expiresAt = bundle?.expiresAt {
            // Refetch a little before expiry; the epoch lasts 7 days,
            // so this only matters for a page left open across rotation.
            let refetchAt = expiresAt.addingTimeInterval(-300)
            if refetchAt < fireAt {
                fireAt = max(refetchAt, now.addingTimeInterval(5))
            }
        }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.started, self.generation == generation else { return }
            if self.handshake != nil {
                self.queue.asyncAfter(deadline: .now() + 30) { [weak self] in
                    guard let self, self.started, self.generation == generation else { return }
                    self.scheduleRefresh(generation: generation)
                }
                return
            }
            if let expiresAt = self.bundle?.expiresAt,
               expiresAt.timeIntervalSinceNow < 360 {
                self.fetchAndAdvertise(generation: generation)
            } else {
                self.restartAdvertiseAndBrowse()
                self.scheduleRefresh(generation: generation)
            }
        }
        refreshWorkItem = item
        queue.asyncAfter(deadline: .now() + max(fireAt.timeIntervalSinceNow, 1), execute: item)
    }

    private func restartAdvertiseAndBrowse() {
        guard let bundle, let current = bundle.currentKey else { return }
        listener?.cancel()
        browser?.cancel()

        let psks: [(psk: Data, identity: Data)] = bundle.keys.map { entry in
            (
                psk: BearyLANDiscoveryCrypto.derivePSK(key: entry.key),
                identity: BearyLANDiscoveryCrypto.tlsIdentity(epoch: entry.epoch)
            )
        }
        let parameters = BearyLANSync.tlsParameters(psks: psks)
        if let listener = try? NWListener(using: parameters) {
            let name = BearyLANDiscoveryCrypto.instanceName(
                key: current.key, rand: ownRand, date: Date()
            )
            listener.service = NWListener.Service(
                name: name,
                type: BearyLANDiscoveryCrypto.serviceType,
                txtRecord: NWTXTRecord([
                    BearyLANConstants.txtProtocolVersion: String(BearyLANConstants.protocolVersion),
                ])
            )
            listener.newConnectionHandler = { [weak self] newConnection in
                self?.handleIncoming(newConnection)
            }
            self.listener = listener
            listener.start(queue: queue)
        }

        let browseParameters = NWParameters()
        browseParameters.includePeerToPeer = true
        let browser = NWBrowser(
            for: .bonjour(type: BearyLANDiscoveryCrypto.serviceType, domain: nil),
            using: browseParameters
        )
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            self?.handleBrowseResults(results)
        }
        browser.stateUpdateHandler = { _ in }
        self.browser = browser
        browser.start(queue: queue)
    }

    private func handleBrowseResults(_ results: Set<NWBrowser.Result>) {
        guard started, let bundle else { return }
        var endpointsByName: [String: NWEndpoint] = [:]
        for result in results {
            if case .service(let name, _, _, _) = result.endpoint {
                if endpointsByName[name] == nil {
                    endpointsByName[name] = result.endpoint
                }
            }
        }
        let filtered = BearyLANDiscoveryCrypto.filterCandidates(
            names: Array(endpointsByName.keys),
            ownRand: ownRand, keys: bundle.keys, date: Date()
        )
        let next: [BearyLANDiscoveryCandidate] = filtered.compactMap { entry in
            guard let endpoint = endpointsByName[entry.name] else { return nil }
            return BearyLANDiscoveryCandidate(
                rand: entry.rand, epoch: entry.epoch, endpoint: endpoint
            )
        }
        if next != candidates {
            candidates = next
            emitCandidates()
        }
    }

    // MARK: Handshake

    private final class Handshake {
        var isInitiator: Bool
        var connection: BearyLANConnection
        var epoch: Int
        var key: Data
        var ownNonceHex: String
        var peerNonceHex: String?
        var peerDeviceId: String?
        var peerDeviceName: String?
        var peerAccountId: Int?
        var localConfirmed = false
        var receivedAccept = false
        var pairKeySent = false
        var confirmAnswered = false
        var confirmRequested = false
        var finished = false
        var timeoutWorkItem: DispatchWorkItem?
        var deadline = Date.distantFuture

        init(isInitiator: Bool, connection: BearyLANConnection, epoch: Int, key: Data) {
            self.isInitiator = isInitiator
            self.connection = connection
            self.epoch = epoch
            self.key = key
            self.ownNonceHex = BearyLANDiscoveryCrypto.randomNonceHex()
        }
    }

    /// Connects to a candidate as initiator. Ignored while another
    /// discovery handshake is running (concurrency is one).
    func connect(to candidate: BearyLANDiscoveryCandidate) {
        queue.async { [weak self] in
            guard let self, self.started, self.handshake == nil else { return }
            guard let entry = self.bundle?.key(forEpoch: candidate.epoch) else {
                self.emit(.failed(isInitiator: true))
                return
            }
            let parameters = BearyLANSync.tlsParameters(
                psk: BearyLANDiscoveryCrypto.derivePSK(key: entry.key),
                identity: BearyLANDiscoveryCrypto.tlsIdentity(epoch: entry.epoch)
            )
            let nwConnection = NWConnection(to: candidate.endpoint, using: parameters)
            let connection = BearyLANConnection(nwConnection: nwConnection, isServer: false)
            let handshake = Handshake(
                isInitiator: true, connection: connection, epoch: entry.epoch, key: entry.key
            )
            self.begin(handshake)
            connection.onReady = { [weak self, weak handshake] in
                guard let self, let handshake, !handshake.finished else { return }
                let hello = self.identityMessage(
                    kind: BearyLANMessage.Kind.pairDiscHello, handshake: handshake
                )
                connection.sendMessage(hello) { [weak self, weak handshake] ok in
                    guard let self, let handshake, !handshake.finished, !ok else { return }
                    self.finish(handshake, sendRejectReason: "failed", event: .failed(isInitiator: true))
                }
            }
            connection.start()
        }
    }

    private func handleIncoming(_ nwConnection: NWConnection) {
        // One discovery handshake at a time; extras are refused
        // outright rather than queued.
        guard started, handshake == nil, let bundle, let current = bundle.currentKey else {
            nwConnection.cancel()
            return
        }
        // The epoch is provisional until the hello arrives: the TLS
        // identity the peer presented already selected a registered
        // PSK, and the hello carries the epoch it matched. The SAS key
        // is corrected from the hello before any code is shown.
        let connection = BearyLANConnection(nwConnection: nwConnection, isServer: true)
        let handshake = Handshake(
            isInitiator: false, connection: connection, epoch: current.epoch, key: current.key
        )
        begin(handshake)
        connection.start()
    }

    private func begin(_ handshake: Handshake) {
        self.handshake = handshake
        emitBusy()
        let connection = handshake.connection
        connection.onMessage = { [weak self, weak handshake] message in
            guard let self, let handshake, !handshake.finished else { return }
            self.handle(message, handshake: handshake)
        }
        connection.onFailed = { [weak self, weak handshake] in
            guard let self, let handshake, !handshake.finished else { return }
            self.finish(
                handshake, sendRejectReason: nil,
                event: .failed(isInitiator: handshake.isInitiator)
            )
        }
        let timeout = DispatchWorkItem { [weak self, weak handshake] in
            guard let self, let handshake, !handshake.finished else { return }
            self.finish(
                handshake, sendRejectReason: "timeout",
                event: .failed(isInitiator: handshake.isInitiator)
            )
        }
        handshake.timeoutWorkItem = timeout
        handshake.deadline = Date().addingTimeInterval(
            BearyLANDiscoveryCrypto.handshakeTimeoutSeconds)
        queue.asyncAfter(
            deadline: .now() + BearyLANDiscoveryCrypto.handshakeTimeoutSeconds,
            execute: timeout
        )
    }

    private func identityMessage(kind: String, handshake: Handshake) -> BearyLANMessage {
        BearyLANMessage(
            id: UUID().uuidString, kind: kind, op: nil,
            payload: [
                "nonceB64": BearyLANDiscoveryCrypto.nonceBase64(fromHex: handshake.ownNonceHex) ?? "",
                "peerDeviceId": pairingManager.localPeerID,
                "peerDeviceName": pairingManager.localDeviceName,
                "accountId": accountId,
                "epoch": handshake.epoch,
            ]
        )
    }

    private func handle(_ message: BearyLANMessage, handshake: Handshake) {
        switch message.kind {
        case BearyLANMessage.Kind.pairDiscHello where !handshake.isInitiator:
            handleHello(message, handshake: handshake)
        case BearyLANMessage.Kind.pairDiscChallenge where handshake.isInitiator:
            handleChallenge(message, handshake: handshake)
        case BearyLANMessage.Kind.pairDiscAccept where !handshake.isInitiator:
            // Accept only counts after a validated hello and a shown
            // confirmation, and only once: an early or duplicate
            // accept must not mint or overwrite a pairing.
            guard handshake.peerDeviceId != nil, handshake.confirmRequested,
                  !handshake.receivedAccept else {
                return
            }
            handshake.receivedAccept = true
            maybeCompleteAsListener(handshake)
        case BearyLANMessage.Kind.pairDiscReject:
            if !handshake.isInitiator, handshake.pairKeySent,
               let peerDeviceId = handshake.peerDeviceId {
                pairingManager.unpair(accountId: accountId, peerDeviceId: peerDeviceId)
            }
            let reason = message.payload?["reason"] as? String
            if reason == "already-paired" {
                finish(
                    handshake, sendRejectReason: nil,
                    event: .alreadyPaired(
                        peerDeviceName: handshake.peerDeviceName,
                        isInitiator: handshake.isInitiator
                    )
                )
            } else {
                finish(
                    handshake, sendRejectReason: nil,
                    event: .failed(isInitiator: handshake.isInitiator)
                )
            }
        case BearyLANMessage.Kind.pairKey where handshake.isInitiator:
            handlePairKey(message, handshake: handshake)
        default:
            finish(
                handshake, sendRejectReason: "protocol",
                event: .failed(isInitiator: handshake.isInitiator)
            )
        }
    }

    /// Validates an identity payload (hello or challenge). Returns the
    /// peer fields, or nil after finishing the handshake with the
    /// appropriate event.
    private func validateIdentity(
        _ message: BearyLANMessage, handshake: Handshake
    ) -> (peerDeviceId: String, peerDeviceName: String?, peerAccountId: Int, nonceHex: String)? {
        guard let payload = message.payload,
              let peerDeviceId = payload["peerDeviceId"] as? String,
              !peerDeviceId.isEmpty,
              peerDeviceId != pairingManager.localPeerID,
              let peerAccountId = payload["accountId"] as? Int,
              peerAccountId == accountId,
              let nonceHex = BearyLANDiscoveryCrypto.nonceHex(
                  fromBase64: payload["nonceB64"] as? String
              ) else {
            finish(
                handshake, sendRejectReason: "protocol",
                event: .failed(isInitiator: handshake.isInitiator)
            )
            return nil
        }
        return (peerDeviceId, payload["peerDeviceName"] as? String, peerAccountId, nonceHex)
    }

    private func handleHello(_ message: BearyLANMessage, handshake: Handshake) {
        guard handshake.peerDeviceId == nil else {
            finish(handshake, sendRejectReason: "protocol", event: .failed(isInitiator: false))
            return
        }
        // Adopt the epoch the initiator matched; it must be one we hold
        // (the TLS handshake already proved the peer holds its PSK).
        guard let epoch = message.payload?["epoch"] as? Int,
              let entry = bundle?.key(forEpoch: epoch) else {
            finish(handshake, sendRejectReason: "protocol", event: .failed(isInitiator: false))
            return
        }
        handshake.epoch = entry.epoch
        handshake.key = entry.key
        guard let peer = validateIdentity(message, handshake: handshake) else { return }
        handshake.peerDeviceId = peer.peerDeviceId
        handshake.peerDeviceName = peer.peerDeviceName
        handshake.peerAccountId = peer.peerAccountId
        handshake.peerNonceHex = peer.nonceHex
        // An existing pairing is never silently overwritten.
        if pairingManager.isPairingValid(
            accountId: accountId, peerDeviceId: peer.peerDeviceId,
            peerAccountId: peer.peerAccountId
        ) {
            finish(
                handshake, sendRejectReason: "already-paired",
                event: .alreadyPaired(peerDeviceName: peer.peerDeviceName, isInitiator: false)
            )
            return
        }
        let challenge = identityMessage(
            kind: BearyLANMessage.Kind.pairDiscChallenge, handshake: handshake
        )
        handshake.connection.sendMessage(challenge) { [weak self, weak handshake] ok in
            guard let self, let handshake, !handshake.finished else { return }
            if !ok {
                self.finish(handshake, sendRejectReason: "failed", event: .failed(isInitiator: false))
            }
        }
        requestConfirmation(handshake)
    }

    private func handleChallenge(_ message: BearyLANMessage, handshake: Handshake) {
        guard handshake.peerDeviceId == nil else {
            finish(handshake, sendRejectReason: "protocol", event: .failed(isInitiator: true))
            return
        }
        guard message.payload?["epoch"] as? Int == handshake.epoch else {
            finish(handshake, sendRejectReason: "protocol", event: .failed(isInitiator: true))
            return
        }
        guard let peer = validateIdentity(message, handshake: handshake) else { return }
        handshake.peerDeviceId = peer.peerDeviceId
        handshake.peerDeviceName = peer.peerDeviceName
        handshake.peerAccountId = peer.peerAccountId
        handshake.peerNonceHex = peer.nonceHex
        if pairingManager.isPairingValid(
            accountId: accountId, peerDeviceId: peer.peerDeviceId,
            peerAccountId: peer.peerAccountId
        ) {
            finish(
                handshake, sendRejectReason: "already-paired",
                event: .alreadyPaired(peerDeviceName: peer.peerDeviceName, isInitiator: true)
            )
            return
        }
        requestConfirmation(handshake)
    }

    private func requestConfirmation(_ handshake: Handshake) {
        guard let peerDeviceId = handshake.peerDeviceId,
              let peerNonceHex = handshake.peerNonceHex else { return }
        let initiatorPeerId = handshake.isInitiator ? pairingManager.localPeerID : peerDeviceId
        let listenerPeerId = handshake.isInitiator ? peerDeviceId : pairingManager.localPeerID
        let initiatorNonce = handshake.isInitiator ? handshake.ownNonceHex : peerNonceHex
        let listenerNonce = handshake.isInitiator ? peerNonceHex : handshake.ownNonceHex
        let code = BearyLANDiscoveryCrypto.sas(
            key: handshake.key, epoch: handshake.epoch,
            initiatorPeerId: initiatorPeerId, listenerPeerId: listenerPeerId,
            initiatorNonceHex: initiatorNonce, listenerNonceHex: listenerNonce
        )
        handshake.confirmRequested = true
        let request = ConfirmRequest(
            peerDeviceName: handshake.peerDeviceName ?? "",
            sas: code,
            isInitiator: handshake.isInitiator,
            deadline: handshake.deadline
        )
        DispatchQueue.main.async { [weak self, weak handshake] in
            guard let self, let handshake else { return }
            self.onConfirmRequest?(request) { [weak self, weak handshake] confirmed in
                guard let self, let handshake else { return }
                self.queue.async { [weak self, weak handshake] in
                    guard let self, let handshake, !handshake.finished,
                          !handshake.confirmAnswered else { return }
                    handshake.confirmAnswered = true
                    if confirmed {
                        handshake.localConfirmed = true
                        if handshake.isInitiator {
                            let accept = BearyLANMessage(
                                id: UUID().uuidString,
                                kind: BearyLANMessage.Kind.pairDiscAccept
                            )
                            handshake.connection.sendMessage(accept) { [weak self, weak handshake] ok in
                                guard let self, let handshake, !handshake.finished, !ok else { return }
                                self.finish(
                                    handshake, sendRejectReason: "failed",
                                    event: .failed(isInitiator: true)
                                )
                            }
                        } else {
                            self.maybeCompleteAsListener(handshake)
                        }
                    } else {
                        // The user refused: propagate the refusal and
                        // store nothing. No failure event; cancelling
                        // your own confirmation is not an error.
                        self.finish(handshake, sendRejectReason: "refused", event: nil)
                    }
                }
            }
        }
    }

    /// The listener mints and stores the pairing PSK only after both
    /// sides confirmed: local confirmation plus the initiator's accept.
    private func maybeCompleteAsListener(_ handshake: Handshake) {
        guard !handshake.isInitiator, handshake.localConfirmed,
              handshake.receivedAccept, !handshake.pairKeySent, !handshake.finished,
              let peerDeviceId = handshake.peerDeviceId,
              let peerAccountId = handshake.peerAccountId else { return }
        let psk = BearyLANPairingManager.generatePSK()
        guard psk.count == BearyLANDiscoveryCrypto.keyByteCount,
              pairingManager.savePairing(
                  accountId: accountId, peerDeviceId: peerDeviceId,
                  peerDeviceName: handshake.peerDeviceName,
                  peerAccountId: peerAccountId, psk: psk
              ) else {
            finish(handshake, sendRejectReason: "failed", event: .failed(isInitiator: false))
            return
        }
        let reply = BearyLANMessage(
            id: UUID().uuidString, kind: BearyLANMessage.Kind.pairKey, op: nil,
            payload: [
                "pskBase64": psk.base64EncodedString(),
                "peerDeviceId": pairingManager.localPeerID,
                "peerDeviceName": pairingManager.localDeviceName,
                "accountId": accountId,
            ]
        )
        let result = BearyLANPairingResult(
            peerDeviceId: peerDeviceId, peerDeviceName: handshake.peerDeviceName,
            peerAccountId: peerAccountId, awaitingSyncConfirmation: true
        )
        handshake.pairKeySent = true
        handshake.connection.sendMessage(reply) { [weak self, weak handshake] ok in
            guard let self, let handshake, !handshake.finished else { return }
            if !ok {
                // Roll the save back: keeping it would make every
                // retry hit already-paired while the initiator holds
                // no PSK.
                self.pairingManager.unpair(
                    accountId: self.accountId, peerDeviceId: peerDeviceId
                )
            }
            self.finish(
                handshake, sendRejectReason: ok ? nil : "failed",
                event: ok ? .paired(result, isInitiator: false) : .failed(isInitiator: false)
            )
        }
    }

    /// The initiator stores the pairing only when the pair-key arrives,
    /// after both confirmations. The PSK must be exactly 32 bytes and
    /// come from the peer that was confirmed.
    private func handlePairKey(_ message: BearyLANMessage, handshake: Handshake) {
        guard handshake.localConfirmed,
              let payload = message.payload,
              let pskBase64 = payload["pskBase64"] as? String,
              let psk = Data(base64Encoded: pskBase64),
              psk.count == BearyLANDiscoveryCrypto.keyByteCount,
              let peerDeviceId = payload["peerDeviceId"] as? String,
              peerDeviceId == handshake.peerDeviceId,
              let peerAccountId = handshake.peerAccountId else {
            finish(handshake, sendRejectReason: "protocol", event: .failed(isInitiator: true))
            return
        }
        let peerDeviceName = payload["peerDeviceName"] as? String ?? handshake.peerDeviceName
        guard pairingManager.savePairing(
            accountId: accountId, peerDeviceId: peerDeviceId,
            peerDeviceName: peerDeviceName, peerAccountId: peerAccountId, psk: psk
        ) else {
            finish(handshake, sendRejectReason: "failed", event: .failed(isInitiator: true))
            return
        }
        let result = BearyLANPairingResult(
            peerDeviceId: peerDeviceId, peerDeviceName: peerDeviceName,
            peerAccountId: peerAccountId, awaitingSyncConfirmation: true
        )
        finish(handshake, sendRejectReason: nil, event: .paired(result, isInitiator: true))
    }

    /// Terminal path for every handshake outcome. A reject is sent
    /// before closing whenever the peer may still be waiting, so
    /// refusal and timeout propagate instead of leaving a half-open
    /// confirmation on the other device.
    private func finish(_ handshake: Handshake, sendRejectReason: String?, event: Event?) {
        guard !handshake.finished else { return }
        handshake.finished = true
        handshake.timeoutWorkItem?.cancel()
        handshake.timeoutWorkItem = nil
        if self.handshake === handshake {
            self.handshake = nil
        }
        let confirmStillPending = handshake.confirmRequested && !handshake.confirmAnswered
        let connection = handshake.connection
        if let sendRejectReason {
            let reject = BearyLANMessage(
                id: UUID().uuidString, kind: BearyLANMessage.Kind.pairDiscReject, op: nil,
                payload: ["reason": sendRejectReason]
            )
            connection.sendMessage(reject) { _ in
                connection.close()
            }
            // The send completion is not guaranteed on a dead socket;
            // make sure the connection still closes.
            queue.asyncAfter(deadline: .now() + 2) {
                connection.close()
            }
        } else {
            connection.close()
        }
        emitBusy()
        if confirmStillPending {
            DispatchQueue.main.async { [weak self] in
                self?.onConfirmInvalidated?()
            }
        }
        if let event {
            emit(event)
        }
    }

    // MARK: UI emission (main thread)

    private func emitCandidates() {
        let snapshot = candidates
        DispatchQueue.main.async { [weak self] in
            self?.onCandidatesChanged?(snapshot)
        }
    }

    private func emitBusy() {
        let busy = handshake != nil
        DispatchQueue.main.async { [weak self] in
            self?.onBusyChanged?(busy)
        }
    }

    private func emit(_ event: Event) {
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(event)
        }
    }
}
